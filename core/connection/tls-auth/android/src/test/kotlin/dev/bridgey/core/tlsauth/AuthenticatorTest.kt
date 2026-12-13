package dev.bridgey.core.tlsauth

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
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
        val ctx = TlsAuthContext.bytes(Role.ACCEPTOR, 1, TlsAuthLimits.PURPOSE_CONTROL, p.dialerId, p.acceptorId, p.dialerLeaf, p.acceptorLeaf, p.dialerSigner.publicKey, p.acceptorSigner.publicKey, p.exporter)
        a.write(TlsAuthCodec.encode(TlsAuthFrame.AuthAcceptor(p.acceptorSigner.key.sign(ctx))))
        a.write(TlsAuthCodec.encode(TlsAuthFrame.Ok) + "early".toByteArray())
        val channel = (outcome as? AuthOutcome.Authenticated)?.channel ?: return fail("$outcome")
        val got = mutableListOf<ByteArray>(); channel.setReceiver { got.add(it) }
        assertEquals(1, got.size); assertArrayEquals("early".toByteArray(), got[0])
    }

    // R1: a chunk and a close that raced the authentication through the callbacks installed BEFORE it (the reader thread had already read them) must reach the receiver, in order.
    @Test fun chunksAndACloseThatRacedTheAuthenticationAreDeliveredInOrderAfterTheLeftover() {
        val p = Pair2(); val timers = FakeTimers(p.clock); val (a, d) = FakeStream.pair(); var outcome: AuthOutcome? = null
        var oldBytes: ((ByteArray) -> Unit)? = null; var oldClosed: (() -> Unit)? = null
        TlsAuthenticator(p.dialerEnvironment, p.dialerSigner, timers).authenticateAsDialer(d, p.dialerFacts(), p.acceptorId) {
            outcome = it
            oldBytes!!("late-1".toByteArray()); oldBytes!!("late-2".toByteArray()); oldClosed!!()     // the reader delivers while the draining thread is still inside the completion
        }
        oldBytes = d.onBytes; oldClosed = d.onClosed
        val ctx = TlsAuthContext.bytes(Role.ACCEPTOR, 1, TlsAuthLimits.PURPOSE_CONTROL, p.dialerId, p.acceptorId, p.dialerLeaf, p.acceptorLeaf, p.dialerSigner.publicKey, p.acceptorSigner.publicKey, p.exporter)
        a.write(TlsAuthCodec.encode(TlsAuthFrame.AuthAcceptor(p.acceptorSigner.key.sign(ctx))))
        a.write(TlsAuthCodec.encode(TlsAuthFrame.Ok) + "early".toByteArray())
        val channel = (outcome as? AuthOutcome.Authenticated)?.channel ?: return fail("$outcome")
        val got = mutableListOf<String>(); var closes = 0
        channel.onClosed { closes++ }; channel.setReceiver { got.add(String(it)) }
        assertEquals(listOf("early", "late-1", "late-2"), got); assertEquals("the close is delivered exactly once", 1, closes)
    }

    @Test fun aChunkAfterTheAuthenticationStillArrivesAfterTheEarlierOnes() {
        val p = Pair2(); val r = run(p); val ac = (r.result.acceptor as AuthOutcome.Authenticated).channel
        val got = mutableListOf<String>(); ac.setReceiver { got.add(String(it)) }
        r.d.write("one".toByteArray()); r.d.write("two".toByteArray())
        assertEquals(listOf("one", "two"), got)
    }

    // R4: a stream whose write fails must not leave the attempt hanging.
    @Test fun aStreamWriteThatThrowsFailsTheHandshakeClosedInsteadOfHanging() {
        val p = Pair2(); val timers = FakeTimers(p.clock)
        val stream = object : ByteStream {
            override var onBytes: ((ByteArray) -> Unit)? = null
            override var onClosed: (() -> Unit)? = null
            var closed = false
            override fun write(bytes: ByteArray) { throw java.io.IOException("broken pipe") }
            override fun close() { closed = true }
        }
        var outcome: AuthOutcome? = null
        TlsAuthenticator(p.dialerEnvironment, p.dialerSigner, timers).authenticateAsDialer(stream, p.dialerFacts(), p.acceptorId) { outcome = it }
        assertEquals(TlsAuthFailure.Transient(TransientReason.NETWORK), (outcome as? AuthOutcome.Failed)?.failure); assertTrue(stream.closed)
    }

    // C2.2 (M3): a close that happens before the handler is installed is replayed exactly once; the real channel, over fake streams.
    private fun acceptorChannelAndPeerStream(): Pair<SecureChannel, FakeStream> {
        val p = Pair2(); val r = run(p)
        return ((r.result.acceptor as AuthOutcome.Authenticated).channel) to r.d
    }

    @Test fun aCloseBeforeTheHandlerIsInstalledIsReplayedExactlyOnce() {
        val (channel, peer) = acceptorChannelAndPeerStream()
        peer.close()                                              // the peer closes after authentication, before anyone listens
        var closes = 0
        channel.onClosed { closes += 1 }
        assertEquals("replayed at installation", 1, closes)
        channel.onClosed { closes += 10 }
        peer.close()
        assertEquals("never twice", 1, closes)
    }

    @Test fun aCloseAfterTheHandlerIsInstalledIsDeliveredOnceAndNothingIsCalledWithoutAClose() {
        val (channel, peer) = acceptorChannelAndPeerStream()
        var closes = 0
        channel.onClosed { closes += 1 }
        assertEquals(0, closes)
        peer.close(); peer.close()
        assertEquals(1, closes)
    }

    @Test fun aCloseRacingTheInstallationIsDeliveredExactlyOnce() {
        repeat(500) { i ->
            val (channel, peer) = acceptorChannelAndPeerStream()
            val closes = java.util.concurrent.atomic.AtomicInteger()
            val barrier = java.util.concurrent.CyclicBarrier(2)
            val install = Thread { barrier.await(); channel.onClosed { closes.incrementAndGet() } }
            val close = Thread { barrier.await(); peer.close() }
            install.start(); close.start(); install.join(10_000); close.join(10_000)
            assertEquals("iteration $i", 1, closes.get())
        }
    }

    // C2.6 (K1): a revocation fed from another thread (Forget) while the stream thread drives the handshake: the events are serialized by the mailbox, the handshake completes
    // exactly once, and nothing throws.
    @Test fun aRevocationFedFromAnotherThreadWhileTheStreamRunsCompletesExactlyOnce() {
        repeat(300) { i ->
            val p = Pair2(); val (a, d) = FakeStream.pair(); val completions = java.util.concurrent.atomic.AtomicInteger()
            val handle = TlsAuthenticator(p.acceptorEnvironment, p.acceptorSigner, FakeTimers(p.clock)).authenticateAsAcceptor(a, p.acceptorFacts()) { completions.incrementAndGet() }
            val barrier = java.util.concurrent.CyclicBarrier(2); val failure = java.util.concurrent.atomic.AtomicReference<Throwable?>(null)
            val revoke = Thread { try { barrier.await(); repeat(20) { handle.revocationChanged(p.dialerId) } } catch (t: Throwable) { failure.set(t) } }
            val stream = Thread { try { barrier.await(); TlsAuthenticator(p.dialerEnvironment, p.dialerSigner, FakeTimers(p.clock)).authenticateAsDialer(d, p.dialerFacts(), p.acceptorId) { } } catch (t: Throwable) { failure.set(t) } }
            revoke.start(); stream.start(); revoke.join(10_000); stream.join(10_000)
            assertFalse("iteration $i: deadlock?", revoke.isAlive || stream.isAlive)
            assertNull("iteration $i: ${failure.get()}", failure.get())
            assertEquals("iteration $i: the acceptor completes exactly once", 1, completions.get())
        }
    }

    // C2.7 (K11, K12): the delivery pump and the claim, on the REAL channel over fake streams.
    private fun chunk(n: Int) = byteArrayOf((n shr 8).toByte(), n.toByte())
    private fun seq(b: ByteArray) = ((b[0].toInt() and 0xff) shl 8) or (b[1].toInt() and 0xff)

    @Test fun aChunkBeforeTheReceiverIsDeliveredOnceAndInOrderWhenItIsInstalled() {
        val (channel, peer) = acceptorChannelAndPeerStream()
        (0 until 5).forEach { peer.write(chunk(it)) }
        val got = mutableListOf<Int>(); channel.setReceiver { got += seq(it) }
        peer.write(chunk(5))
        assertEquals(listOf(0, 1, 2, 3, 4, 5), got)
    }

    @Test fun aReceiverInstalledWhileChunksArriveSeesEveryChunkExactlyOnceInOrder() {
        repeat(150) { i ->
            val (channel, peer) = acceptorChannelAndPeerStream()
            val got = java.util.Collections.synchronizedList(mutableListOf<Int>())
            val barrier = java.util.concurrent.CyclicBarrier(2)
            val producer = Thread { barrier.await(); (0 until 200).forEach { peer.write(chunk(it)) } }
            val installer = Thread { barrier.await(); channel.setReceiver { got += seq(it) } }
            producer.start(); installer.start(); producer.join(10_000); installer.join(10_000)
            assertFalse("iteration $i: deadlock?", producer.isAlive || installer.isAlive)
            assertEquals("iteration $i: exactly once and in order", (0 until 200).toList(), got.toList())
        }
    }

    @Test fun twoConcurrentReceiverInstallationsLoseAndDuplicateNothing() {
        repeat(150) { i ->
            val (channel, peer) = acceptorChannelAndPeerStream()
            val a = java.util.Collections.synchronizedList(mutableListOf<Int>()); val b = java.util.Collections.synchronizedList(mutableListOf<Int>())
            val barrier = java.util.concurrent.CyclicBarrier(3)
            val producer = Thread { barrier.await(); (0 until 200).forEach { peer.write(chunk(it)) } }
            val first = Thread { barrier.await(); channel.setReceiver { a += seq(it) } }
            val second = Thread { barrier.await(); channel.setReceiver { b += seq(it) } }
            listOf(producer, first, second).forEach { it.start() }; listOf(producer, first, second).forEach { it.join(10_000) }
            val all = (a.toList() + b.toList()).sorted()
            assertEquals("iteration $i: every chunk once", (0 until 200).toList(), all)
            assertEquals("iteration $i: in order within each receiver", a.toList().sorted(), a.toList()); assertEquals(b.toList().sorted(), b.toList())
        }
    }

    @Test fun aReentrantReceiverCallbackKeepsTheOrderAndNeverDeadlocks() {
        val (channel, peer) = acceptorChannelAndPeerStream()
        val got = mutableListOf<Int>()
        channel.setReceiver { bytes -> got += seq(bytes); if (seq(bytes) == 0) { peer.write(chunk(1)); channel.setReceiver { got += 100 + seq(it) } } }
        peer.write(chunk(0)); peer.write(chunk(2))
        assertEquals(listOf(0, 101, 102), got)
    }

    @Test fun aCloseNeverDiscardsAcceptedChunksAndRejectsNewOnes() {
        val (channel, peer) = acceptorChannelAndPeerStream()
        (0 until 3).forEach { peer.write(chunk(it)) }
        var closes = 0; channel.onClosed { closes += 1 }
        peer.close()
        peer.write(chunk(9))                                              // after the close: not accepted
        val got = mutableListOf<Int>(); channel.setReceiver { got += seq(it) }
        assertEquals("the chunks accepted before the close stay deliverable", listOf(0, 1, 2), got)
        assertEquals(1, closes)
    }

    @Test fun aCloseRacingTheReceiverInstallationDeliversTheCloseOnceAndEveryAcceptedChunkOnce() {
        repeat(200) { i ->
            val (channel, peer) = acceptorChannelAndPeerStream()
            (0 until 10).forEach { peer.write(chunk(it)) }
            val got = java.util.Collections.synchronizedList(mutableListOf<Int>()); val closes = java.util.concurrent.atomic.AtomicInteger()
            channel.onClosed { closes.incrementAndGet() }
            val barrier = java.util.concurrent.CyclicBarrier(2)
            val install = Thread { barrier.await(); channel.setReceiver { got += seq(it) } }
            val close = Thread { barrier.await(); peer.close() }
            install.start(); close.start(); install.join(10_000); close.join(10_000)
            assertEquals("iteration $i", (0 until 10).toList(), got.toList()); assertEquals("iteration $i", 1, closes.get())
        }
    }

    @Test fun exhaustingThePendingQueueClosesTheChannelInsteadOfDroppingSilently() {
        val (channel, peer) = acceptorChannelAndPeerStream()
        var closes = 0; channel.onClosed { closes += 1 }
        repeat(PENDING_CHUNK_LIMIT) { peer.write(chunk(it)) }
        assertEquals("at the bound nothing is lost and nothing is closed", 0, closes)
        peer.write(chunk(PENDING_CHUNK_LIMIT))                            // one over the bound
        assertEquals("the overflow closes the channel and the handler hears it", 1, closes)
        val got = mutableListOf<Int>(); channel.setReceiver { got += seq(it) }
        assertTrue("the queue was discarded; no partial data is handed out", got.isEmpty())
        val (c2, p2) = acceptorChannelAndPeerStream()
        var closed2 = 0; c2.onClosed { closed2 += 1 }
        p2.write(ByteArray(PENDING_BYTE_LIMIT + 1))
        assertEquals("the byte bound is enforced too", 1, closed2)
    }

    @Test fun anAuthenticatedChannelCanBeClaimedOnceAndARouterOfAClaimedChannelIsInert() {
        val (channel, peer) = acceptorChannelAndPeerStream()
        assertNotNull(channel.claim())
        assertNull("the second claim fails: whoever claims first owns the channel", channel.claim())
        val (c2, p2) = acceptorChannelAndPeerStream()
        c2.claim()
        val router = ApplicationRouter(c2); val seen = mutableListOf<ByteArray>(); router.register { seen += it }
        p2.write(chunk(1))
        assertTrue("the router got nothing: the channel was claimed by someone else", seen.isEmpty())
        val (c3, p3) = acceptorChannelAndPeerStream()
        val live = ApplicationRouter(c3); val got = mutableListOf<ByteArray>(); live.register { got += it }
        p3.write(chunk(2))
        assertEquals(1, got.size)
        assertNull("a channel that a router owns cannot be claimed again", c3.claim())
    }

    // C2.8 (F5): a receiver that throws.
    @Test fun aReceiverThatThrowsOnTheFirstChunkClosesTheChannelAndLeavesNothingStuck() {
        val (channel, peer) = acceptorChannelAndPeerStream()
        var closes = 0; channel.onClosed { closes += 1 }
        val seen = mutableListOf<Int>()
        (0 until 4).forEach { peer.write(chunk(it)) }
        channel.setReceiver { seen += seq(it); throw IllegalStateException("consumer bug") }      // contained: nothing propagates
        assertEquals("the failing block was delivered once, the rest was discarded by the explicit policy", listOf(0), seen)
        assertEquals("the close handler heard it exactly once", 1, closes)
        peer.write(chunk(9))
        assertEquals("no later chunk is delivered or queued", listOf(0), seen)
        channel.setReceiver { seen += 100 + seq(it) }
        assertEquals("a replacement receiver gets nothing from the discarded queue", listOf(0), seen)
    }

    @Test fun aReceiverThatThrowsAfterSeveralSuccessesKeepsOrderAndDeliversNoDuplicate() {
        val (channel, peer) = acceptorChannelAndPeerStream()
        val seen = mutableListOf<Int>(); var closes = 0; channel.onClosed { closes += 1 }
        channel.setReceiver { seen += seq(it); if (seq(it) == 2) throw IllegalStateException("consumer bug") }
        (0 until 6).forEach { peer.write(chunk(it)) }
        assertEquals(listOf(0, 1, 2), seen); assertEquals(1, closes)
    }

    @Test fun aChunkArrivingWhileTheHandlerFailsAndACloseDuringItNeverStickThePump() {
        repeat(150) { i ->
            val (channel, peer) = acceptorChannelAndPeerStream()
            val seen = java.util.Collections.synchronizedList(mutableListOf<Int>()); val closes = java.util.concurrent.atomic.AtomicInteger()
            channel.onClosed { closes.incrementAndGet() }
            channel.setReceiver { seen += seq(it); if (seq(it) == 0) throw IllegalStateException("consumer bug") }
            val barrier = java.util.concurrent.CyclicBarrier(3)
            val a = Thread { barrier.await(); (0 until 50).forEach { peer.write(chunk(it)) } }
            val b = Thread { barrier.await(); peer.close() }
            val c = Thread { barrier.await(); channel.setReceiver { seen += seq(it) } }
            listOf(a, b, c).forEach { it.start() }; listOf(a, b, c).forEach { it.join(10_000) }
            assertFalse("iteration $i: stuck", listOf(a, b, c).any { it.isAlive })
            assertEquals("iteration $i: the close was reported once", 1, closes.get())
            assertEquals("iteration $i: no duplicate delivery", seen.toList().distinct(), seen.toList())
            assertEquals("iteration $i: in order", seen.toList().sorted(), seen.toList())
        }
    }

    @Test fun aThrowingCloseHandlerIsContainedAndRunsOnce() {
        val (channel, peer) = acceptorChannelAndPeerStream()
        var calls = 0
        channel.onClosed { calls += 1; throw IllegalStateException("consumer bug") }
        peer.close()
        assertEquals(1, calls)
        val (c2, p2) = acceptorChannelAndPeerStream()
        var overflow = 0; c2.onClosed { overflow += 1; throw IllegalStateException("consumer bug") }
        repeat(PENDING_CHUNK_LIMIT + 1) { p2.write(chunk(it)) }                              // the overflow path calls the handler from accept()
        assertEquals(1, overflow)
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
