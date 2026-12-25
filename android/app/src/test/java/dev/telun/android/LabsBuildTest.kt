package dev.telun.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** REL-29: a release build (labs = false) never offers KVM or Remote Start; everything else is the same in both builds. */
class LabsBuildTest {
    private val labsOnly = setOf(TelunFeature.REMOTE_SCREEN_SHARE, TelunFeature.KVM_INPUT)

    @Test fun releaseDoesNotOfferLabsOnlyFeatures() {
        labsOnly.forEach { assertFalse(it.name, LabsBuild.offers(it, labs = false)) }
    }

    @Test fun releaseOffersEveryOtherFeature() {
        TelunFeature.entries.filterNot { it in labsOnly }.forEach { assertTrue(it.name, LabsBuild.offers(it, labs = false)) }
    }

    @Test fun labsBuildOffersEverything() {
        TelunFeature.entries.forEach { assertTrue(it.name, LabsBuild.offers(it, labs = true)) }
    }

    @Test fun onlyADebugBuildIsALabsBuild() {
        assertEquals(BuildConfig.DEBUG, LabsBuild.ENABLED)
    }
}
