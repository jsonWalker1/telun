package dev.telun.core.tlsauth

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Limiter semantics of interfaces.md section 4.4: charge on signature, release on success, no persisted privilege. */
class LimiterTest {
    private fun ipv4(last: Int) = RemoteAddress.of(byteArrayOf(-64, -88, 0, last.toByte()))
    private fun ipv6(prefixLast: Int, host: Int) = RemoteAddress.of(byteArrayOf(0x2a, 0x02, -125, 0x08, 0x60, -110, 0x1c, prefixLast.toByte(), 0, 0, 0, 0, 0, 0, 0, host.toByte()))
    private class Env(limits: TlsAuthLimits = TlsAuthLimits()) {
        val clock = FakeClock(); val known = KnownSources(limits, clock)
        val budget = SigningBudget(limits, clock, known); val admission = ListenerAdmission(limits, clock, known); val limits = limits
    }

    @Test fun defaultsAreTheP9StartingValues() {
        val l = TlsAuthLimits()
        assertEquals(listOf(10, 5, 20, 10), listOf(l.knownPerSource, l.unknownPerSource, l.globalSignatures, l.reservedForKnown))
        assertEquals(listOf(20, 64, 8), listOf(l.admissionPerUnknownSource, l.maxPending, l.maxPendingPerSource))
        assertEquals(listOf(10.0, 2.0, 5.0, 0.3), listOf(l.windowSeconds, l.helloTimeoutSeconds, l.handshakeTimeoutSeconds, l.silentCloseDeadlineSeconds))
        assertEquals(600.0, l.knownSourceTtlSeconds, 0.0)
    }

    @Test fun natBurstOfEightSequentialSuccessfulDialsPassesAfterARestartWithNoPriorKnowledge() {
        val e = Env(); val address = ipv4(72)
        assertFalse(e.known.isKnown(address))
        for (dial in 1..8) { val permit = e.budget.reserve(address); assertNotNull("dial $dial of a legitimate burst was refused", permit); permit!!.settle(true) }
        assertTrue("the address becomes known only after a successful tls.auth", e.known.isKnown(address))
    }

    @Test fun successfulHandshakesDoNotConsumeTheBudgetEvenBeyondTheLimit() { val e = Env(); repeat(100) { e.budget.reserve(ipv4(72))!!.settle(true) } }

    @Test fun unresolvedAttemptsAboveTheUnknownLimitAreDeferred() {
        val e = Env(); val permits = (0 until 5).map { e.budget.reserve(ipv4(9)) }
        assertTrue(permits.all { it != null })
        assertNull(e.budget.reserve(ipv4(9)))
        permits[0]!!.settle(true)
        assertNotNull(e.budget.reserve(ipv4(9)))
    }

    @Test fun anAttackerThatNeverAuthenticatesOnlyAccumulatesChargesUntilTheWindowExpires() {
        val e = Env(); repeat(5) { e.budget.reserve(ipv4(9))!!.settle(false) }
        assertNull(e.budget.reserve(ipv4(9))); e.clock.advance(9.9); assertNull(e.budget.reserve(ipv4(9)))
        e.clock.advance(0.2); assertNotNull(e.budget.reserve(ipv4(9)))
    }

    @Test fun aDroppedPermitCountsAsFailed() { val e = Env(); repeat(5) { e.budget.reserve(ipv4(9)) }; assertNull(e.budget.reserve(ipv4(9))) }

    @Test fun settleIsIdempotent() {
        val e = Env(); val permit = e.budget.reserve(ipv4(9))!!
        permit.settle(true); permit.settle(false); permit.settle(true)
        repeat(5) { assertNotNull(e.budget.reserve(ipv4(9))) }
    }

    @Test fun knownSourceHasTheHigherLimit() {
        val e = Env(); e.known.markAuthenticated(ipv4(72))
        assertTrue((0 until 10).map { e.budget.reserve(ipv4(72)) }.all { it != null }); assertNull(e.budget.reserve(ipv4(72)))
    }

    @Test fun knownStateExpiresByTtlAndHasNoPersistenceApi() {
        val e = Env(); e.known.markAuthenticated(ipv4(72))
        e.clock.advance(599.0); assertTrue(e.known.isKnown(ipv4(72)))
        e.clock.advance(2.0); assertFalse(e.known.isKnown(ipv4(72)))
        assertFalse(KnownSources(TlsAuthLimits(), e.clock).isKnown(ipv4(72)))           // a restart starts empty
        val members = KnownSources::class.java.declaredMethods.map { it.name.lowercase() } + KnownSources::class.java.declaredFields.map { it.name.lowercase() }
        assertFalse(members.any { "persist" in it || "store" in it || "file" in it || "save" in it || "load" in it })
    }

    @Test fun claimingAKnownIdentityGrantsNothingToAnAddress() {
        val e = Env(); assertFalse(e.known.isKnown(ipv4(66)))
        assertEquals(5, (0 until 6).mapNotNull { e.budget.reserve(ipv4(66)) }.size)
    }

    @Test fun globalBudgetExhaustionAndTheReservedSliceOnlyForKnownSources() {
        val e = Env(); e.known.markAuthenticated(ipv4(1)); val held = mutableListOf<SigningPermit>()
        for (last in listOf(10, 11)) repeat(5) { held.add(e.budget.reserve(ipv4(last))!!) }
        assertNull("unknown sources cannot touch the reserved slice", e.budget.reserve(ipv4(12)))
        repeat(10) { held.add(e.budget.reserve(ipv4(1))!!) }
        assertNull(e.budget.reserve(ipv4(1))); assertNull(e.budget.reserve(ipv4(2)))
    }

    @Test fun twoFloodingSourcesCannotBlockAKnownPeer() {
        val e = Env(); e.known.markAuthenticated(ipv4(72))
        for (flooder in listOf(200, 201, 202, 203)) repeat(5) { e.budget.reserve(ipv4(flooder)) }
        assertNotNull(e.budget.reserve(ipv4(72)))
    }

    @Test fun anUnknownLegitimateDeviceDuringAFloodSucceedsOnlyWhileTheUnknownShareHasRoom() {
        val e = Env(); for (flooder in listOf(200, 201)) repeat(5) { e.budget.reserve(ipv4(flooder)) }
        assertNull(e.budget.reserve(ipv4(72)))
    }

    @Test fun unknownIPv6SourcesInOneSlash64ShareOneBudget() {
        val e = Env(); var granted = 0
        for (host in 1..12) if (e.budget.reserve(ipv6(0, host)) != null) granted++
        assertEquals(5, granted); assertNotNull(e.budget.reserve(ipv6(1, 1)))
    }

    @Test fun knownIPv6SourceIsKeyedByItsFullAddressAndIsNotBlockedByAFloodInTheSame64() {
        val e = Env(); val phone = ipv6(0, 72); e.known.markAuthenticated(phone)
        for (host in 100..120) e.budget.reserve(ipv6(0, host))
        assertNotNull(e.budget.reserve(phone))
    }

    @Test fun admissionRefusesAnUnknownSourceAboveTwentyNewConnectionsPerWindow() {
        val e = Env()
        repeat(20) { (e.admission.admit(ipv4(9)) as AdmissionDecision.Admit).ticket.release() }
        assertEquals(AdmissionDecision.Refuse(AdmissionRefusal.RATE), e.admission.admit(ipv4(9)))
        e.clock.advance(10.1)
        assertTrue(e.admission.admit(ipv4(9)) is AdmissionDecision.Admit)
    }

    @Test fun pendingConnectionCapsPerSourceAndInTotal() {
        val e = Env(); val held = mutableListOf<AdmissionTicket>()
        repeat(8) { (e.admission.admit(ipv4(9)) as? AdmissionDecision.Admit)?.let { held.add(it.ticket) } }
        assertEquals(AdmissionDecision.Refuse(AdmissionRefusal.PENDING_PER_SOURCE), e.admission.admit(ipv4(9)))
        for (last in 10..16) repeat(8) { (e.admission.admit(ipv4(last)) as? AdmissionDecision.Admit)?.let { held.add(it.ticket) } }
        assertEquals(56, held.size) // review L-1: unknown sources get maxPending - reservedPendingForKnown
        assertEquals(AdmissionDecision.Refuse(AdmissionRefusal.PENDING_TOTAL), e.admission.admit(ipv4(30)))
        held[0].release()
        if (e.admission.admit(ipv4(30)) !is AdmissionDecision.Admit) fail("a released slot is reusable")
    }

    /** Review L-1: a flood of unknown sources cannot keep a source that authenticated before out. */
    @Test fun aKnownSourceIsAdmittedWhileUnknownSourcesHoldTheirShare() {
        val e = Env(); e.known.markAuthenticated(ipv4(72))
        for (last in 10..20) repeat(8) { e.admission.admit(ipv4(last)) }
        assertEquals(AdmissionDecision.Refuse(AdmissionRefusal.PENDING_TOTAL), e.admission.admit(ipv4(30)))
        assertTrue(e.admission.admit(ipv4(72)) is AdmissionDecision.Admit)
    }

    /** Review L-2: sources seen once are forgotten after their window; the map does not grow with every new address. */
    @Test fun sourcesSeenOnceAreForgottenAfterTheirWindow() {
        val e = Env()
        for (i in 0 until 600) (e.admission.admit(RemoteAddress.of(byteArrayOf(10, 0, (i / 256).toByte(), (i % 256).toByte()))) as? AdmissionDecision.Admit)?.ticket?.release()
        e.clock.advance(10.1)
        (e.admission.admit(ipv4(1)) as AdmissionDecision.Admit).ticket.release()
        assertTrue(e.admission.rememberedSources <= 2)
    }

    @Test fun knownSourceAdmissionLimitIsFiniteNotAnExemption() {
        val e = Env(); e.known.markAuthenticated(ipv4(72)); var admitted = 0
        repeat(60) { val d = e.admission.admit(ipv4(72)); if (d is AdmissionDecision.Admit) { admitted++; d.ticket.release() } }
        assertEquals(40, admitted)
    }

    @Test fun admissionAndBudgetUseTheSameSourceKey() {
        val e = Env(); val a = ipv6(0, 1); val b = ipv6(0, 2)
        assertEquals(SourceKey.make(a, e.known), SourceKey.make(b, e.known))
        e.known.markAuthenticated(a)
        assertNotEquals(SourceKey.make(a, e.known), SourceKey.make(b, e.known))
    }

    @Test fun ipChangeStartsUnknownAndTheOldAddressAgesOut() {
        val e = Env(); e.known.markAuthenticated(ipv4(72))
        assertEquals(5, (0 until 8).mapNotNull { e.budget.reserve(ipv4(73)) }.size)
        e.clock.advance(601.0); assertFalse(e.known.isKnown(ipv4(72)))
    }
}
