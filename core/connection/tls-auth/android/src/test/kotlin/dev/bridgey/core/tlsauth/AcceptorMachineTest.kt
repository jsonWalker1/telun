package dev.bridgey.core.tlsauth

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AcceptorMachineTest {
    private fun context(p: Pair2, role: Role, exporter: ByteArray? = null, dialerId: String? = null) = TlsAuthContext.bytes(role, 1, TlsAuthLimits.PURPOSE_CONTROL, dialerId ?: p.dialerId, p.acceptorId,
        p.dialerLeaf, p.acceptorLeaf, p.dialerSigner.publicKey, p.acceptorSigner.publicKey, exporter ?: p.exporter)
    private fun start(p: Pair2): AcceptorMachine = AcceptorMachine(p.acceptorEnvironment).also { it.handle(MachineEvent.TlsReady(p.acceptorFacts())) }
    private fun isSilentClose(a: List<MachineAction>) = a.size == 1 && a[0] is MachineAction.CloseSilently
    private fun noSend(a: List<MachineAction>) = a.none { it is MachineAction.Send }
    private fun requested(a: List<MachineAction>): MachineAction.RequestSignature? = a.filterIsInstance<MachineAction.RequestSignature>().firstOrNull()
    private fun dialerFrame(p: Pair2, exporter: ByteArray? = null, key: TestKey? = null) =
        TlsAuthCodec.encode(TlsAuthFrame.AuthDialer((key ?: p.dialerSigner.key).sign(context(p, Role.DIALER, exporter))))
    private fun signed(p: Pair2): Pair<AcceptorMachine, List<MachineAction>> {
        val m = start(p)
        val ctx = requested(m.handle(MachineEvent.Bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId))))!!.context
        return m to m.handle(MachineEvent.Signature(SignOutcome.Signed(p.acceptorSigner.key.sign(ctx))))
    }
    private fun bytes(d: ByteArray) = MachineEvent.Bytes(d)

    // CR-2: the acceptor stays fail-closed; an unavailable store is refused silently with its own (transient) reason, never as UNPINNED_DIALER or REVOKED.
    private fun silentReason(a: List<MachineAction>) = (a.single() as MachineAction.CloseSilently).reason

    @Test fun anUnavailableStoreIsRefusedSilentlyBeforeAnythingIsSigned() {
        for (which in listOf("pin", "revocation")) {
            val p = Pair2(); val m = start(p)
            if (which == "pin") p.acceptorPins.unavailable = true else p.acceptorRevocations.unavailable = true
            val r = m.handle(bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId)))
            assertTrue(which, isSilentClose(r)); assertEquals(which, LocalReason.STORE_UNAVAILABLE, silentReason(r)); assertEquals("nothing was signed", 0, p.acceptorSigner.calls)
        }
        val absent = Pair2(); absent.acceptorPins.peers.remove(absent.dialerId)
        assertEquals(LocalReason.UNPINNED_DIALER, silentReason(start(absent).handle(bytes(hello(dialer = absent.dialerId, acceptor = absent.acceptorId)))))
        val pending = Pair2(); pending.acceptorRevocations.pending.add(pending.dialerId)
        assertEquals(LocalReason.REVOKED, silentReason(start(pending).handle(bytes(hello(dialer = pending.dialerId, acceptor = pending.acceptorId)))))
    }

    @Test fun anUnavailableStoreBeforeOkNeverSendsOkOrAuthenticates() {
        for (which in listOf("pin", "revocation")) {
            val p = Pair2(); val (m, _) = signed(p)
            if (which == "pin") p.acceptorPins.unavailable = true else p.acceptorRevocations.unavailable = true
            val r = m.handle(bytes(dialerFrame(p)))
            assertTrue(which, isSilentClose(r)); assertEquals(which, LocalReason.STORE_UNAVAILABLE, silentReason(r)); assertTrue(noSend(r))
        }
    }

    @Test fun happyPathSendsExactlyTheExpectedFramesAndAuthenticates() {
        val p = Pair2(); val m = start(p)
        val r1 = m.handle(bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId)))
        val req = requested(r1)!!
        assertArrayEquals(context(p, Role.ACCEPTOR), req.context)
        assertEquals("an inbound-triggered signature must never be allowed to prompt", SignInteraction.FORBIDDEN, req.interaction)
        assertTrue("nothing is sent before the acceptor decided to sign", noSend(r1))
        val sig = p.acceptorSigner.key.sign(req.context)
        val r2 = m.handle(MachineEvent.Signature(SignOutcome.Signed(sig)))
        assertTrue(r2.any { it is MachineAction.Send && it.bytes.contentEquals(TlsAuthCodec.encode(TlsAuthFrame.AuthAcceptor(sig))) })
        val r3 = m.handle(bytes(dialerFrame(p)))
        assertTrue(r3.any { it is MachineAction.Send && it.bytes.contentEquals(TlsAuthCodec.encode(TlsAuthFrame.Ok)) })
        assertTrue(r3.any { it is MachineAction.Authenticated && it.peer.deviceId == p.dialerId && it.leftover.isEmpty() })
        assertTrue(p.known.isKnown(p.address))
    }

    @Test fun theSuccessReleasesTheChargeSoAnUnlimitedNumberOfSequentialDialsPass() {
        val p = Pair2()
        repeat(12) { val (m, _) = signed(p); assertTrue(m.handle(bytes(dialerFrame(p))).any { it is MachineAction.Authenticated }) }
    }

    @Test fun everyRefusalBeforeSigningIsASilentCloseWithNoReplyAndNoSignatureRequest() {
        val p = Pair2()
        val cases = listOf("another acceptor id" to hello(dialer = p.dialerId, acceptor = "someone-else"), "unpinned dialer" to hello(dialer = "stranger", acceptor = p.acceptorId),
            "equal ids" to hello(dialer = p.acceptorId, acceptor = p.acceptorId), "unsupported version 2" to hello(2, p.dialerId, p.acceptorId), "version 0" to hello(0, p.dialerId, p.acceptorId),
            "not a frame" to "GET / HTTP/1.1\r\n\r\n".toByteArray(), "auth_dialer first" to TlsAuthCodec.encode(TlsAuthFrame.AuthDialer(byteArrayOf(1, 2))),
            "ok first" to TlsAuthCodec.encode(TlsAuthFrame.Ok), "oversize" to byteArrayOf(0, 0, -1, -1, 1))
        for ((name, data) in cases) { val m = start(p); val r = m.handle(bytes(data)); assertTrue(name, isSilentClose(r)); assertNull("$name: no signature may be requested", requested(r)) }
        assertEquals("refusals before the signing decision must not charge the budget", 5, (0 until 5).mapNotNull { p.budget.reserve(p.address) }.size)
    }

    @Test fun pendingRevocationAtHelloIsASilentCloseAndNeverSigns() {
        val p = Pair2(); p.acceptorRevocations.pending.add(p.dialerId)
        val r = start(p).handle(bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId))); assertTrue(isSilentClose(r)); assertNull(requested(r))
    }

    @Test fun blockedPeerIsNotPinned() {
        val p = Pair2(); p.acceptorPins.peers.remove(p.dialerId)
        assertTrue(isSilentClose(start(p).handle(bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId)))))
    }

    @Test fun budgetExhaustionIsASilentCloseWithoutASignature() {
        val p = Pair2(); assertEquals(5, (0 until 5).mapNotNull { p.budget.reserve(p.address) }.size)
        val r = start(p).handle(bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId))); assertTrue(isSilentClose(r)); assertNull(requested(r))
    }

    @Test fun silentCloseCarriesTheDeadlineFromConfiguration() {
        val p = Pair2(); val r = start(p).handle(bytes(byteArrayOf(0, 0, -1, -1, 1)))
        assertEquals(p.limits.silentCloseDeadlineSeconds, (r[0] as MachineAction.CloseSilently).minimumDeadlineSeconds, 0.0)
    }

    @Test fun bytesBeforeTlsReadyAreRefused() {
        val p = Pair2(); assertTrue(isSilentClose(AcceptorMachine(p.acceptorEnvironment).handle(bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId)))))
    }

    @Test fun tlsReadyStartsTheHelloAndHandshakeTimers() {
        val p = Pair2(); val r = AcceptorMachine(p.acceptorEnvironment).handle(MachineEvent.TlsReady(p.acceptorFacts()))
        val timers = r.filterIsInstance<MachineAction.StartTimer>().associate { it.kind to it.afterSeconds }
        assertEquals(mapOf(TimerKind.HELLO_TIMEOUT to 2.0, TimerKind.HANDSHAKE_TIMEOUT to 5.0), timers)
    }

    @Test fun helloTimeoutAndHandshakeTimeoutAreSilentCloses() {
        val p = Pair2(); assertTrue(isSilentClose(start(p).handle(MachineEvent.Timer(TimerKind.HELLO_TIMEOUT))))
        assertTrue(isSilentClose(signed(p).first.handle(MachineEvent.Timer(TimerKind.HANDSHAKE_TIMEOUT))))
    }

    @Test fun aStaleHelloTimerAfterHelloWasReceivedIsIgnored() {
        val p = Pair2(); val m = start(p); m.handle(bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId)))
        assertTrue(m.handle(MachineEvent.Timer(TimerKind.HELLO_TIMEOUT)).isEmpty())
    }

    @Test fun pipelinedBytesBehindHelloAreAProtocolViolation() {
        val p = Pair2(); val r = start(p).handle(bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId) + byteArrayOf(0x10, 0x20, 0x30)))
        assertTrue(isSilentClose(r)); assertNull(requested(r))
    }

    @Test fun applicationBytesBeforeOkNeverAuthenticate() {
        val p = Pair2(); val r = signed(p).first.handle(bytes(byteArrayOf(0, 0, 0, 5, 0x10, 1, 2, 3, 4)))
        assertTrue(isSilentClose(r)); assertFalse(r.any { it is MachineAction.Authenticated })
    }

    @Test fun bytesBehindAuthDialerAreAViolationAndNoOkIsSent() {
        val p = Pair2(); val r = signed(p).first.handle(bytes(dialerFrame(p) + byteArrayOf(0x99.toByte())))
        assertTrue(isSilentClose(r)); assertTrue(noSend(r))
    }

    @Test fun aSecondHelloAfterSigningIsRefusedAndTheSignerIsNotAskedAgain() {
        val p = Pair2(); val r = signed(p).first.handle(bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId)))
        assertTrue(isSilentClose(r)); assertNull(requested(r))
    }

    @Test fun anEventAfterTheMachineClosedProducesNothing() {
        val p = Pair2(); val m = start(p); m.handle(bytes(byteArrayOf(0, 0, -1, -1, 1)))
        assertTrue(m.handle(bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId))).isEmpty()); assertTrue(m.handle(MachineEvent.Timer(TimerKind.HANDSHAKE_TIMEOUT)).isEmpty())
    }

    @Test fun fragmentedHelloIsReassembled() {
        val p = Pair2(); val m = start(p); var request: MachineAction.RequestSignature? = null
        for (b in hello(dialer = p.dialerId, acceptor = p.acceptorId)) request = request ?: requested(m.handle(bytes(byteArrayOf(b))))
        assertNotNull(request)
    }

    @Test fun forgedReplayedAndRelayedDialerSignaturesAreSilentClosesAndKeepTheCharge() {
        val p = Pair2(); val other = TestKey()
        for ((name, frame) in listOf("forged" to dialerFrame(p, key = other), "replayed or relayed" to dialerFrame(p, exporter = ByteArray(32) { 9 }))) {
            val r = signed(p).first.handle(bytes(frame)); assertTrue(name, isSilentClose(r)); assertTrue(name, noSend(r))
        }
        assertEquals("two failed handshakes keep two of the five charges", 3, (0 until 8).mapNotNull { p.budget.reserve(p.address) }.size)
        assertFalse("a failed handshake never makes an address known", p.known.isKnown(p.address))
    }

    @Test fun aSignatureForAnotherDeviceIdDoesNotVerify() {
        val p = Pair2(); val sig = p.dialerSigner.key.sign(context(p, Role.DIALER, dialerId = "phone-0002"))
        assertTrue(isSilentClose(signed(p).first.handle(bytes(TlsAuthCodec.encode(TlsAuthFrame.AuthDialer(sig))))))
    }

    @Test fun anAcceptorSignatureReflectedBackAsTheDialersIsRejected() {
        val p = Pair2(); val (m, actions) = signed(p)
        val sent = (actions.first { it is MachineAction.Send } as MachineAction.Send).bytes
        val sig = (TlsAuthCodec.decode(sent, 1024)!!.frame as TlsAuthFrame.AuthAcceptor).signature
        assertTrue(isSilentClose(m.handle(bytes(TlsAuthCodec.encode(TlsAuthFrame.AuthDialer(sig))))))
    }

    @Test fun revocationAppearingBetweenTheCheckAndTheSignatureStopsTheSignature() {
        val p = Pair2(); val m = start(p)
        val ctx = requested(m.handle(bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId))))!!.context
        p.acceptorRevocations.pending.add(p.dialerId)
        val r = m.handle(MachineEvent.Signature(SignOutcome.Signed(p.acceptorSigner.key.sign(ctx))))
        assertTrue(isSilentClose(r)); assertTrue("no auth_acceptor may be sent for a revoked peer", noSend(r))
    }

    @Test fun revocationAppearingBeforeOkStopsTheOk() {
        val p = Pair2(); val (m, _) = signed(p); p.acceptorRevocations.pending.add(p.dialerId)
        val r = m.handle(bytes(dialerFrame(p))); assertTrue(isSilentClose(r)); assertTrue(noSend(r)); assertFalse(p.known.isKnown(p.address))
    }

    @Test fun pinRemovedBeforeOkStopsTheOk() {
        val p = Pair2(); val (m, _) = signed(p); p.acceptorPins.peers.remove(p.dialerId)
        assertTrue(noSend(m.handle(bytes(dialerFrame(p)))))
    }

    @Test fun revocationChangedEventAbortsTheHandshakeInEveryWaitingState() {
        val p = Pair2(); val a = start(p); a.handle(bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId)))
        assertTrue(isSilentClose(a.handle(MachineEvent.RevocationChanged(p.dialerId))))
        assertTrue(isSilentClose(signed(p).first.handle(MachineEvent.RevocationChanged(p.dialerId))))
        assertTrue(start(p).handle(MachineEvent.RevocationChanged("someone-else")).isEmpty())
    }

    @Test fun everySignerRefusalIsASilentCloseAndTheSignerIsAskedOnlyOnce() {
        val outcomes = listOf(SignOutcome.UserInteractionRequired, SignOutcome.TemporarilyUnavailable(TemporaryKeyReason.KEY_STORE_LOCKED), SignOutcome.TemporarilyUnavailable(TemporaryKeyReason.HARDWARE_BUSY),
            SignOutcome.PermanentFailure(PermanentKeyReason.KEY_MISSING), SignOutcome.PermanentFailure(PermanentKeyReason.SIGNATURE_ERROR))
        for (outcome in outcomes) {
            val p = Pair2(); val m = start(p); m.handle(bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId)))
            val r = m.handle(MachineEvent.Signature(outcome))
            assertTrue("$outcome", isSilentClose(r)); assertTrue(noSend(r)); assertNull(requested(r))
            assertTrue(m.handle(MachineEvent.Signature(SignOutcome.Signed(byteArrayOf(1)))).isEmpty())
        }
    }

    @Test fun closingTheConnectionBeforeOkIsASilentCloseAndLeavesTheChargeInPlace() {
        val p = Pair2(); val (m, _) = signed(p)
        assertTrue(isSilentClose(m.handle(MachineEvent.PeerClosed)))
        assertEquals(4, (0 until 8).mapNotNull { p.budget.reserve(p.address) }.size); assertFalse(p.known.isKnown(p.address))
    }
}
