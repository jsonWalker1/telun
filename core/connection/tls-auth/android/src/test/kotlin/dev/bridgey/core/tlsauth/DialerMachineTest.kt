package dev.bridgey.core.tlsauth

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DialerMachineTest {
    private fun context(p: Pair2, role: Role, exporter: ByteArray? = null) = TlsAuthContext.bytes(role, 1, TlsAuthLimits.PURPOSE_CONTROL, p.dialerId, p.acceptorId, p.dialerLeaf, p.acceptorLeaf,
        p.dialerSigner.publicKey, p.acceptorSigner.publicKey, exporter ?: p.exporter)
    private fun start(p: Pair2): Pair<DialerMachine, List<MachineAction>> { val m = DialerMachine(p.dialerEnvironment, p.acceptorId); return m to m.handle(MachineEvent.TlsReady(p.dialerFacts())) }
    private fun acceptorFrame(p: Pair2, key: TestKey? = null, exporter: ByteArray? = null) =
        TlsAuthCodec.encode(TlsAuthFrame.AuthAcceptor((key ?: p.acceptorSigner.key).sign(context(p, Role.ACCEPTOR, exporter))))
    private fun requested(a: List<MachineAction>) = a.filterIsInstance<MachineAction.RequestSignature>().firstOrNull()
    private fun failure(a: List<MachineAction>): TlsAuthFailure? = a.filterIsInstance<MachineAction.Close>().firstOrNull()?.failure
    private fun noSend(a: List<MachineAction>) = a.none { it is MachineAction.Send }
    private fun bytes(d: ByteArray) = MachineEvent.Bytes(d)
    private fun signedState(p: Pair2): DialerMachine {
        val (m, _) = start(p)
        val ctx = requested(m.handle(bytes(acceptorFrame(p))))!!.context
        m.handle(MachineEvent.Signature(SignOutcome.Signed(p.dialerSigner.key.sign(ctx)))); return m
    }
    private val endpoint = Endpoint(RemoteAddress.of(byteArrayOf(-64, -88, 0, -35)), 42900)

    @Test fun tlsReadySendsHelloNamingBothIdsAndRequestsNoSignature() {
        val p = Pair2(); val (_, r) = start(p)
        assertTrue(r.any { it is MachineAction.Send && it.bytes.contentEquals(hello(dialer = p.dialerId, acceptor = p.acceptorId)) })
        assertNull("the dialer never signs before the acceptor has proven itself", requested(r))
    }

    @Test fun acceptorFirstThenTheDialerSignsOnceWithAForbiddenInteraction() {
        val p = Pair2(); val (m, _) = start(p)
        val req = requested(m.handle(bytes(acceptorFrame(p))))!!
        assertArrayEquals(context(p, Role.DIALER), req.context); assertEquals(SignInteraction.FORBIDDEN, req.interaction)
        val sig = p.dialerSigner.key.sign(req.context)
        val r2 = m.handle(MachineEvent.Signature(SignOutcome.Signed(sig)))
        assertTrue(r2.any { it is MachineAction.Send && it.bytes.contentEquals(TlsAuthCodec.encode(TlsAuthFrame.AuthDialer(sig))) })
        val r3 = m.handle(bytes(TlsAuthCodec.encode(TlsAuthFrame.Ok)))
        assertTrue(r3.any { it is MachineAction.Authenticated && it.peer.deviceId == p.acceptorId && it.leftover.isEmpty() })
    }

    @Test fun anInvalidAcceptorSignatureIsRefusedAtThatEndpointAndTheDialerNeverSigns() {
        val p = Pair2()
        val cases = listOf("a rogue key" to acceptorFrame(p, key = TestKey()), "a relayed exporter" to acceptorFrame(p, exporter = ByteArray(32) { 1 }),
            "a dialer-role signature" to TlsAuthCodec.encode(TlsAuthFrame.AuthAcceptor(p.acceptorSigner.key.sign(context(p, Role.DIALER)))))
        for ((name, frame) in cases) {
            val (m, _) = start(p); val r = m.handle(bytes(frame))
            assertEquals(name, TlsAuthFailure.EndpointRefused(endpoint), failure(r)); assertNull(requested(r)); assertTrue(noSend(r))
        }
        assertEquals(0, p.dialerSigner.calls)
    }

    @Test fun noPinIsPermanentAndRevocationIsPermanentAndNeverSigns() {
        val p = Pair2(); p.dialerPins.peers.remove(p.acceptorId)
        assertEquals(TlsAuthFailure.Permanent(PermanentReason.NO_PIN), failure(start(p).first.handle(bytes(acceptorFrame(p)))))
        val q = Pair2(); q.dialerRevocations.pending.add(q.acceptorId)
        val (n, r0) = start(q)
        assertEquals(TlsAuthFailure.Permanent(PermanentReason.REVOCATION_PENDING), failure(r0) ?: failure(n.handle(bytes(acceptorFrame(q)))))
        assertEquals(0, q.dialerSigner.calls)
    }

    @Test fun revocationBeforeDialingNeverSendsHello() {
        val p = Pair2(); p.dialerRevocations.pending.add(p.acceptorId); val (_, r) = start(p)
        assertEquals(TlsAuthFailure.Permanent(PermanentReason.REVOCATION_PENDING), failure(r)); assertTrue(noSend(r))
    }

    @Test fun acceptorClosingSilentlyIsTransient() {
        val p = Pair2()
        assertEquals(TlsAuthFailure.Transient(TransientReason.ACCEPTOR_CLOSED_SILENTLY), failure(start(p).first.handle(MachineEvent.PeerClosed)))
        assertEquals(TlsAuthFailure.Transient(TransientReason.NETWORK), failure(start(p).first.handle(MachineEvent.Timer(TimerKind.HANDSHAKE_TIMEOUT))))
    }

    @Test fun pipelinedBytesBehindAuthAcceptorAreAProtocolViolation() {
        val p = Pair2(); val r = start(p).first.handle(bytes(acceptorFrame(p) + byteArrayOf(0x10, 0x00)))
        assertNotNull(failure(r)); assertNull(requested(r))
    }

    @Test fun anOkBeforeTheDialerSignedIsRefused() {
        val p = Pair2(); val r = start(p).first.handle(bytes(TlsAuthCodec.encode(TlsAuthFrame.Ok)))
        assertNotNull(failure(r)); assertFalse("a forged ok from a party that never authenticated must not be believed", r.any { it is MachineAction.Authenticated })
    }

    @Test fun signerOutcomesMapToFailureClassesAndTheSignerIsNotAskedAgain() {
        val cases = listOf(SignOutcome.UserInteractionRequired to TlsAuthFailure.KeyNeedsUserInteraction,
            SignOutcome.TemporarilyUnavailable(TemporaryKeyReason.KEY_STORE_LOCKED) to TlsAuthFailure.Transient(TransientReason.KEY_TEMPORARILY_UNAVAILABLE),
            SignOutcome.TemporarilyUnavailable(TemporaryKeyReason.HARDWARE_BUSY) to TlsAuthFailure.Transient(TransientReason.KEY_TEMPORARILY_UNAVAILABLE),
            SignOutcome.PermanentFailure(PermanentKeyReason.KEY_INVALIDATED) to TlsAuthFailure.KeyFailed(PermanentKeyReason.KEY_INVALIDATED))
        for ((outcome, expected) in cases) {
            val p = Pair2(); val (m, _) = start(p); m.handle(bytes(acceptorFrame(p)))
            val r = m.handle(MachineEvent.Signature(outcome))
            assertEquals(expected, failure(r)); assertTrue(noSend(r)); assertNull(requested(r))
            assertTrue(m.handle(MachineEvent.Signature(SignOutcome.Signed(byteArrayOf(1)))).isEmpty())
        }
    }

    @Test fun revocationAppearingWhileTheSignerWorksStopsAuthDialer() {
        val p = Pair2(); val (m, _) = start(p); val ctx = requested(m.handle(bytes(acceptorFrame(p))))!!.context
        p.dialerRevocations.pending.add(p.acceptorId)
        val r = m.handle(MachineEvent.Signature(SignOutcome.Signed(p.dialerSigner.key.sign(ctx))))
        assertEquals(TlsAuthFailure.Permanent(PermanentReason.REVOCATION_PENDING), failure(r)); assertTrue(noSend(r))
    }

    // TA-2: the last look before Authenticated.
    @Test fun aRevocationAppearingBetweenTheSignatureAndOkNeverAuthenticates() {
        val p = Pair2(); val m = signedState(p); p.dialerRevocations.pending.add(p.acceptorId)
        val r = m.handle(bytes(TlsAuthCodec.encode(TlsAuthFrame.Ok)))
        assertEquals(TlsAuthFailure.Permanent(PermanentReason.REVOCATION_PENDING), failure(r)); assertTrue(r.none { it is MachineAction.Authenticated })
    }

    @Test fun aPinRemovedOrReplacedBetweenTheSignatureAndOkNeverAuthenticates() {
        val removed = Pair2(); val m1 = signedState(removed); removed.dialerPins.peers.remove(removed.acceptorId)
        val r1 = m1.handle(bytes(TlsAuthCodec.encode(TlsAuthFrame.Ok)))
        assertEquals(TlsAuthFailure.Permanent(PermanentReason.NO_PIN), failure(r1)); assertTrue(r1.none { it is MachineAction.Authenticated })
        val replaced = Pair2(); val m2 = signedState(replaced); replaced.dialerPins.peers[replaced.acceptorId] = PinnedPeer(replaced.acceptorId, TestKey().publicKey)
        val r2 = m2.handle(bytes(TlsAuthCodec.encode(TlsAuthFrame.Ok)))
        assertEquals(TlsAuthFailure.Permanent(PermanentReason.NO_PIN), failure(r2)); assertTrue(r2.none { it is MachineAction.Authenticated })
    }

    // CR-2: an unavailable store fails CLOSED (nothing is sent, signed or authenticated) but is TRANSIENT; only Absent and Pending are permanent.
    private val storeUnavailable = TlsAuthFailure.Transient(TransientReason.STORE_UNAVAILABLE)
    private fun assertFailedClosed(name: String, expected: TlsAuthFailure, r: List<MachineAction>) {
        assertEquals(name, expected, failure(r))
        assertTrue("$name: nothing is sent, signed or authenticated", r.none { it is MachineAction.Send || it is MachineAction.RequestSignature || it is MachineAction.Authenticated })
    }

    @Test fun anUnavailableStoreFailsClosedAsTransientAtEveryDecisionPoint() {
        // (1) before dialing: the revocation record
        run { val p = Pair2(); p.dialerRevocations.unavailable = true
            assertFailedClosed("tls ready", storeUnavailable, DialerMachine(p.dialerEnvironment, p.acceptorId).handle(MachineEvent.TlsReady(p.dialerFacts()))) }
        // (2) on auth_acceptor: the pin, then the revocation record
        run { val p = Pair2(); val (m, _) = start(p); p.dialerPins.unavailable = true
            assertFailedClosed("acceptor, pin", storeUnavailable, m.handle(bytes(acceptorFrame(p)))) }
        run { val p = Pair2(); val (m, _) = start(p); p.dialerRevocations.unavailable = true
            assertFailedClosed("acceptor, revocation", storeUnavailable, m.handle(bytes(acceptorFrame(p)))) }
        // (3) after the signature: the revocation record, then the pin
        for (which in listOf("revocation", "pin")) {
            val p = Pair2(); val (m, _) = start(p); val ctx = requested(m.handle(bytes(acceptorFrame(p))))!!.context
            if (which == "pin") p.dialerPins.unavailable = true else p.dialerRevocations.unavailable = true
            assertFailedClosed("signature, $which", storeUnavailable, m.handle(MachineEvent.Signature(SignOutcome.Signed(p.dialerSigner.key.sign(ctx)))))
        }
        // (4) at ok (TA-2): the last look before Authenticated
        for (which in listOf("revocation", "pin")) {
            val p = Pair2(); val m = signedState(p)
            if (which == "pin") p.dialerPins.unavailable = true else p.dialerRevocations.unavailable = true
            assertFailedClosed("ok, $which", storeUnavailable, m.handle(bytes(TlsAuthCodec.encode(TlsAuthFrame.Ok))))
        }
    }

    @Test fun anAbsentPinAndAPendingRevocationRemainPermanentAtEveryDecisionPoint() {
        val noPin = TlsAuthFailure.Permanent(PermanentReason.NO_PIN); val pending = TlsAuthFailure.Permanent(PermanentReason.REVOCATION_PENDING)
        run { val p = Pair2(); p.dialerRevocations.pending.add(p.acceptorId)
            assertFailedClosed("tls ready", pending, DialerMachine(p.dialerEnvironment, p.acceptorId).handle(MachineEvent.TlsReady(p.dialerFacts()))) }
        run { val p = Pair2(); val (m, _) = start(p); p.dialerPins.peers.remove(p.acceptorId); assertFailedClosed("acceptor, absent", noPin, m.handle(bytes(acceptorFrame(p)))) }
        run { val p = Pair2(); val (m, _) = start(p); p.dialerRevocations.pending.add(p.acceptorId); assertFailedClosed("acceptor, pending", pending, m.handle(bytes(acceptorFrame(p)))) }
        run { val p = Pair2(); val (m, _) = start(p); val ctx = requested(m.handle(bytes(acceptorFrame(p))))!!.context
            p.dialerPins.peers.remove(p.acceptorId)
            assertFailedClosed("signature, absent", noPin, m.handle(MachineEvent.Signature(SignOutcome.Signed(p.dialerSigner.key.sign(ctx))))) }
        run { val p = Pair2(); val m = signedState(p); p.dialerPins.peers.remove(p.acceptorId); assertFailedClosed("ok, absent", noPin, m.handle(bytes(TlsAuthCodec.encode(TlsAuthFrame.Ok)))) }
        run { val p = Pair2(); val m = signedState(p); p.dialerRevocations.pending.add(p.acceptorId); assertFailedClosed("ok, pending", pending, m.handle(bytes(TlsAuthCodec.encode(TlsAuthFrame.Ok)))) }
    }

    @Test fun revocationChangedEventClosesTheHandshake() {
        val p = Pair2(); assertEquals(TlsAuthFailure.Permanent(PermanentReason.REVOCATION_PENDING), failure(start(p).first.handle(MachineEvent.RevocationChanged(p.acceptorId))))
    }

    @Test fun bytesInTheSameReadAfterOkAreLeftoverForTheApplication() {
        val p = Pair2(); val r = signedState(p).handle(bytes(TlsAuthCodec.encode(TlsAuthFrame.Ok) + byteArrayOf(1, 2, 3)))
        assertTrue(r.any { it is MachineAction.Authenticated && it.leftover.contentEquals(byteArrayOf(1, 2, 3)) })
    }

    @Test fun eofOrHalfCloseBeforeOkFailsTheHandshake() {
        val p = Pair2(); assertNotNull(failure(signedState(p).handle(MachineEvent.PeerClosed)))
        assertFalse(signedState(p).handle(MachineEvent.PeerClosed).any { it is MachineAction.Authenticated })
    }

    @Test fun anApplicationFrameWhereOkIsExpectedFails() {
        val p = Pair2(); assertNotNull(failure(signedState(p).handle(bytes(byteArrayOf(0, 0, 0, 5, 0x10, 1, 2, 3, 4)))))
    }
}
