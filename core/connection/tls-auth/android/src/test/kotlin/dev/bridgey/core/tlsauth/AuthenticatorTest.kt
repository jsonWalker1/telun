package dev.bridgey.core.tlsauth

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** The driver connects the pure machines to byte streams, a signer and timers. Everything here is deterministic. */
class AuthenticatorTest {
    private class Result { var acceptor: AuthOutcome? = null; var dialer: AuthOutcome? = null }
    private class Run(val result: Result, val a: FakeStream, val d: FakeStream, val timers: FakeTimers)

    private fun run(p: Pair2, acceptorSigner: IdentitySigner? = null, dialerSigner: IdentitySigner? = null): Run {
        val timers = FakeTimers(p.clock); val (a, d) = FakeStream.pair(); val result = Result()
        TlsAuthenticator(p.acceptorEnvironment, acceptorSigner ?: p.acceptorSigner, timers).authenticateAsAcceptor(a, p.acceptorFacts()) { result.acceptor = it }
        TlsAuthenticator(p.dialerEnvironment, dialerSigner ?: p.dialerSigner, timers).authenticateAsDialer(d, p.dialerFacts(), p.acceptorId) { result.dialer = it }
        return Run(result, a, d, timers)
    }

    @Test fun bothSidesAuthenticateAndExchangeApplicationBytesOnlyAfterwards() {
        val p = Pair2(); val r = run(p).result
        val ac = (r.acceptor as? AuthOutcome.Authenticated)?.channel ?: return fail("${r.acceptor} ${r.dialer}")
        val dc = (r.dialer as? AuthOutcome.Authenticated)?.channel ?: return fail("${r.dialer}")
        assertEquals(p.dialerId, ac.peerDeviceId); assertArrayEquals(p.dialerSigner.publicKey, ac.peerIdentityKey); assertEquals(p.acceptorId, dc.peerDeviceId)
        val received = mutableListOf<ByteArray>(); ac.setReceiver { received.add(it) }
        dc.send("hello application".toByteArray())
        assertEquals(1, received.size); assertArrayEquals("hello application".toByteArray(), received[0])
        assertEquals(1, p.acceptorSigner.calls); assertEquals(1, p.dialerSigner.calls)
        assertEquals(listOf(SignInteraction.FORBIDDEN), p.acceptorSigner.interactions); assertEquals(listOf(SignInteraction.FORBIDDEN), p.dialerSigner.interactions)
    }

    @Test fun noHandlerRunsBeforeTheOkEvenIfApplicationBytesArrive() {
        val p = Pair2(); val timers = FakeTimers(p.clock); val (a, d) = FakeStream.pair(); var outcome: AuthOutcome? = null
        TlsAuthenticator(p.acceptorEnvironment, p.acceptorSigner, timers).authenticateAsAcceptor(a, p.acceptorFacts()) { outcome = it }
        d.write("{\"kind\":\"clipboard\"}\n".toByteArray())
        assertTrue("${outcome}", outcome is AuthOutcome.ClosedSilently)
        assertTrue("nothing is ever written back to an unauthenticated client", a.written.isEmpty())
    }

    @Test fun bytesPipelinedWithOkReachTheReceiverAsLeftover() {
        val p = Pair2(); val timers = FakeTimers(p.clock); val (a, d) = FakeStream.pair(); var outcome: AuthOutcome? = null
        TlsAuthenticator(p.dialerEnvironment, p.dialerSigner, timers).authenticateAsDialer(d, p.dialerFacts(), p.acceptorId) { outcome = it }
        assertFalse(d.written.isEmpty())
        val ctx = TlsAuthContext.bytes(Role.ACCEPTOR, 1, p.dialerId, p.acceptorId, p.dialerLeaf, p.acceptorLeaf, p.dialerSigner.publicKey, p.acceptorSigner.publicKey, p.exporter)
        a.write(TlsAuthCodec.encode(TlsAuthFrame.AuthAcceptor(p.acceptorSigner.key.sign(ctx))))
        a.write(TlsAuthCodec.encode(TlsAuthFrame.Ok) + "early".toByteArray())
        val channel = (outcome as? AuthOutcome.Authenticated)?.channel ?: return fail("$outcome")
        val got = mutableListOf<ByteArray>(); channel.setReceiver { got.add(it) }
        assertEquals(1, got.size); assertArrayEquals("early".toByteArray(), got[0])
    }

    @Test fun aRogueAcceptorNeverReceivesTheDialersSignature() {
        val p = Pair2(); val r = run(p, acceptorSigner = TestSigner())
        assertTrue("${r.result.dialer}", (r.result.dialer as? AuthOutcome.Failed)?.failure is TlsAuthFailure.EndpointRefused)
        assertEquals(0, p.dialerSigner.calls); assertTrue(r.d.closed)
        assertTrue("the rogue acceptor must see the dialer give up without auth_dialer", r.result.acceptor is AuthOutcome.ClosedSilently)
    }

    @Test fun aForgedDialerIsClosedSilentlyAndNeverGetsAnOk() {
        val p = Pair2(); val r = run(p, dialerSigner = TestSigner())
        assertTrue("${r.result.acceptor}", r.result.acceptor is AuthOutcome.ClosedSilently)
        assertFalse(r.a.written.any { it.contentEquals(TlsAuthCodec.encode(TlsAuthFrame.Ok)) })
    }

    @Test fun silentCloseHappensAtTheConfiguredDeadlineNotBefore() {
        val p = Pair2(); val timers = FakeTimers(p.clock); val (a, d) = FakeStream.pair(); var outcome: AuthOutcome? = null
        TlsAuthenticator(p.acceptorEnvironment, p.acceptorSigner, timers).authenticateAsAcceptor(a, p.acceptorFacts()) { outcome = it }
        d.write(hello(dialer = "stranger", acceptor = p.acceptorId))
        assertFalse("the refusal is held until the deadline from accept", a.closed)
        timers.advance(0.29); assertFalse(a.closed); timers.advance(0.02); assertTrue(a.closed)
        assertTrue(outcome is AuthOutcome.ClosedSilently)
    }

    @Test fun helloTimeoutClosesAnIdleConnection() {
        val p = Pair2(); val timers = FakeTimers(p.clock); val (a, _) = FakeStream.pair(); var outcome: AuthOutcome? = null
        TlsAuthenticator(p.acceptorEnvironment, p.acceptorSigner, timers).authenticateAsAcceptor(a, p.acceptorFacts()) { outcome = it }
        timers.advance(1.9); assertNull(outcome); timers.advance(0.2); timers.advance(0.4)
        assertTrue(a.closed); assertTrue("$outcome", outcome is AuthOutcome.ClosedSilently)
    }

    @Test fun completionIsCalledExactlyOnce() {
        val p = Pair2(); val timers = FakeTimers(p.clock); val (a, d) = FakeStream.pair(); var count = 0
        TlsAuthenticator(p.acceptorEnvironment, p.acceptorSigner, timers).authenticateAsAcceptor(a, p.acceptorFacts()) { count++ }
        d.write(byteArrayOf(0, 0, -1, -1, 1)); d.close(); timers.advance(30.0); assertEquals(1, count)
    }

    @Test fun theSignerIsAskedExactlyOncePerHandshakeEvenWhenItFails() {
        val p = Pair2(); p.acceptorSigner.outcome = SignOutcome.TemporarilyUnavailable(TemporaryKeyReason.KEY_STORE_LOCKED); run(p)
        assertEquals("no retry loop of signing requests", 1, p.acceptorSigner.calls)
    }

    @Test fun anApplicationRouterExistsOnlyForAnAuthenticatedChannel() {
        val p = Pair2(); val r = run(p).result
        val ac = (r.acceptor as? AuthOutcome.Authenticated)?.channel ?: return fail()
        val dc = (r.dialer as? AuthOutcome.Authenticated)?.channel ?: return fail()
        val router = ApplicationRouter(ac); val handled = mutableListOf<ByteArray>(); router.register { handled.add(it) }
        dc.send("after auth".toByteArray()); assertEquals(1, handled.size)
    }

    @Test fun aForgetDuringTheHandshakeAbortsIt() {
        val p = Pair2(); val timers = FakeTimers(p.clock); val (a, d) = FakeStream.pair(); var outcome: AuthOutcome? = null
        val handle = TlsAuthenticator(p.acceptorEnvironment, p.acceptorSigner, timers).authenticateAsAcceptor(a, p.acceptorFacts()) { outcome = it }
        d.write(hello(dialer = p.dialerId, acceptor = p.acceptorId))
        handle.revocationChanged(p.dialerId); timers.advance(1.0)
        assertTrue("$outcome", outcome is AuthOutcome.ClosedSilently); assertFalse(a.written.any { it.contentEquals(TlsAuthCodec.encode(TlsAuthFrame.Ok)) })
    }
}
