package dev.bridgey.core.tlsauth

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * Audit of charge-and-release (interfaces.md section 4.4). What these tests PROVE: the accounting rules of the pure limiter and of the machines, with a fake
 * clock, including parallel callers. What they do NOT prove: behaviour under real network load, real timing, NAT, IPv6 /64 in the field, or P9-scale floods (TLS-27).
 */
class LimiterAuditTest {
    private fun ipv4(last: Int) = RemoteAddress.of(byteArrayOf(-64, -88, 0, last.toByte()))
    private fun parallel(iterations: Int, body: (Int) -> Unit) {
        val pool = Executors.newFixedThreadPool(8); val start = CountDownLatch(1); val done = CountDownLatch(iterations)
        repeat(iterations) { i -> pool.execute { start.await(); try { body(i) } finally { done.countDown() } } }
        start.countDown(); check(done.await(30, TimeUnit.SECONDS)); pool.shutdown()
    }
    private fun requestsSignature(a: List<MachineAction>) = a.any { it is MachineAction.RequestSignature }

    @Test fun parallelReservationsFromOneUnknownSourceNeverExceedTheLimit() {
        val p = Pair2(); val granted = AtomicInteger()
        parallel(400) { if (p.budget.reserve(p.address) != null) granted.incrementAndGet() }
        assertEquals("exactly the unknown per-source limit, however many callers race", 5, granted.get())
    }

    @Test fun parallelReservationsAcrossManySourcesNeverExceedTheGlobalUnknownShare() {
        val p = Pair2(); val count = AtomicInteger()
        parallel(200) { i -> if (p.budget.reserve(ipv4(10 + i % 150)) != null) count.incrementAndGet() }
        assertEquals("G - R = 10 global charges for unknown sources", 10, count.get())
    }

    @Test fun parallelReserveAndSettleLeavesNoLeakAndNoNegativeCount() {
        val p = Pair2()
        parallel(2000) { p.budget.reserve(p.address)?.settle(true) }
        assertEquals("every successful handshake released its own charge exactly once", 10, (0 until 12).mapNotNull { p.budget.reserve(p.address) }.size)
    }

    @Test fun chargeIsTakenBeforeTheSignatureIsRequested() {
        val p = Pair2(); val m = AcceptorMachine(p.acceptorEnvironment); m.handle(MachineEvent.TlsReady(p.acceptorFacts()))
        assertEquals(true, requestsSignature(m.handle(MachineEvent.Bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId)))))
        assertEquals(4, (0 until 8).mapNotNull { p.budget.reserve(p.address) }.size)
    }

    @Test fun settlingTwiceNeverReleasesAnotherPermitsCharge() {
        val p = Pair2(); val first = p.budget.reserve(p.address)!!; p.budget.reserve(p.address)!!
        first.settle(true); first.settle(true); first.settle(false)
        assertEquals(9, (0 until 12).mapNotNull { p.budget.reserve(p.address) }.size)
    }

    @Test fun aChargeThatExpiredIsNotReleasedAgainBySuccessOfItsOldPermit() {
        val p = Pair2(); val old = p.budget.reserve(p.address)!!
        p.clock.advance(10.1)
        assertEquals(5, (0 until 5).mapNotNull { p.budget.reserve(p.address) }.size)
        old.settle(true)
        assertEquals("the address is known after the late success (limit 10), so five more fit", 5, (0 until 8).mapNotNull { p.budget.reserve(p.address) }.size)
    }

    @Test fun anAbandonedHandshakeLeavesItsChargeUntilTheWindowExpires() {
        val p = Pair2(); run { val m = AcceptorMachine(p.acceptorEnvironment); m.handle(MachineEvent.TlsReady(p.acceptorFacts())); m.handle(MachineEvent.Bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId))) }
        assertEquals(4, (0 until 8).mapNotNull { p.budget.reserve(p.address) }.size)
        p.clock.advance(10.1); assertEquals(5, (0 until 8).mapNotNull { p.budget.reserve(p.address) }.size)
    }

    @Test fun everyTerminationPathAfterTheChargeSettlesItAsFailed() {
        val terminations = listOf<Pair<String, (AcceptorMachine, Pair2) -> Unit>>(
            "handshake timeout" to { m, _ -> m.handle(MachineEvent.Timer(TimerKind.HANDSHAKE_TIMEOUT)) },
            "peer closed" to { m, _ -> m.handle(MachineEvent.PeerClosed) },
            "revocation" to { m, p -> m.handle(MachineEvent.RevocationChanged(p.dialerId)) },
            "signer refused" to { m, _ -> m.handle(MachineEvent.Signature(SignOutcome.UserInteractionRequired)) })
        for ((name, terminate) in terminations) {
            val p = Pair2(); val m = AcceptorMachine(p.acceptorEnvironment)
            m.handle(MachineEvent.TlsReady(p.acceptorFacts())); m.handle(MachineEvent.Bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId)))
            terminate(m, p)
            assertEquals(name, 4, (0 until 8).mapNotNull { p.budget.reserve(p.address) }.size); assertFalse(name, p.known.isKnown(p.address))
        }
    }

    @Test fun anAuthenticatedSourceStillOnlyGetsItsFiniteKnownAllowanceOfUnresolvedSignatures() {
        val p = Pair2(); p.known.markAuthenticated(p.address); var requested = 0
        repeat(30) { val m = AcceptorMachine(p.acceptorEnvironment); m.handle(MachineEvent.TlsReady(p.acceptorFacts())); if (requestsSignature(m.handle(MachineEvent.Bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId))))) requested++ }
        assertEquals(10, requested)
    }

    @Test fun aValidPinnedIdentityClaimFromUnknownAddressesCannotReachTheReservedSlice() {
        val p = Pair2(); var requested = 0
        for (last in 1..14) {
            val m = AcceptorMachine(p.acceptorEnvironment)
            m.handle(MachineEvent.TlsReady(TlsFacts(p.exporter, p.acceptorLeaf, p.dialerLeaf, Endpoint(ipv4(100 + last), 1))))
            if (requestsSignature(m.handle(MachineEvent.Bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId))))) requested++
        }
        assertEquals("claiming a pinned id gives an unknown address only the general share of the global budget (G - R)", 10, requested)
    }

    @Test fun residualRiskAnAttackerBehindTheLegitimatePeersAddressCanExhaustItsPerSourceBudget() {
        val p = Pair2(); p.known.markAuthenticated(p.address); repeat(10) { p.budget.reserve(p.address) }
        val m = AcceptorMachine(p.acceptorEnvironment); m.handle(MachineEvent.TlsReady(p.acceptorFacts()))
        assertFalse("KNOWN LIMITATION: the legitimate peer is refused until the window passes", requestsSignature(m.handle(MachineEvent.Bytes(hello(dialer = p.dialerId, acceptor = p.acceptorId)))))
        assertNull(p.budget.reserve(p.address))
    }
}
