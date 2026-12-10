package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BridgeySettingsTest {
    @Test
    fun globalSwitchOverridesPerDeviceSwitch() {
        assertFalse(effectiveFeatureEnabled(globalEnabled = false, deviceEnabled = true))
        assertFalse(effectiveFeatureEnabled(globalEnabled = false, deviceEnabled = null))
    }

    @Test
    fun deviceSwitchOverridesEnabledGlobalDefault() {
        assertFalse(effectiveFeatureEnabled(globalEnabled = true, deviceEnabled = false))
        assertTrue(effectiveFeatureEnabled(globalEnabled = true, deviceEnabled = true))
        assertTrue(effectiveFeatureEnabled(globalEnabled = true, deviceEnabled = null))
    }

    @Test
    fun featureRequiresBothDevicesToOfferIt() {
        assertTrue(effectiveFeatureAvailable(localEnabled = true, remoteEnabled = true))
        assertFalse(effectiveFeatureAvailable(localEnabled = true, remoteEnabled = false))
        assertFalse(effectiveFeatureAvailable(localEnabled = false, remoteEnabled = true))
    }

    @Test
    fun newerFeaturesAreOffForLegacyPeers() {
        assertFalse(featureEnabledByLegacyPeer(BridgeyFeature.CALLS))
        assertFalse(featureEnabledByLegacyPeer(BridgeyFeature.PING))
        assertFalse(featureEnabledByLegacyPeer(BridgeyFeature.REMOTE_SCREEN_SHARE))
        assertFalse(featureEnabledByLegacyPeer(BridgeyFeature.STORAGE))
        assertFalse(featureEnabledByLegacyPeer(BridgeyFeature.MEMORY))
        assertFalse(featureEnabledByLegacyPeer(BridgeyFeature.CPU))
        assertFalse(featureEnabledByLegacyPeer(BridgeyFeature.TEMPERATURE))
        assertTrue(featureEnabledByLegacyPeer(BridgeyFeature.BATTERY))
    }

    @Test
    fun telemetryMetricsAreIndependentEntriesNotOneSharedSwitch() {
        // Each telemetry metric is its own BridgeyFeature key, so toggling one in the settings map
        // structurally cannot affect the others - there is no shared "telemetry" flag left to entangle them.
        val allOn = BridgeyFeature.entries.associateWith { true }
        val storageOffOnly = allOn + (BridgeyFeature.STORAGE to false)
        assertFalse(effectiveFeatureEnabled(globalEnabled = storageOffOnly.getValue(BridgeyFeature.STORAGE), deviceEnabled = null))
        assertTrue(effectiveFeatureEnabled(globalEnabled = storageOffOnly.getValue(BridgeyFeature.MEMORY), deviceEnabled = null))
        assertTrue(effectiveFeatureEnabled(globalEnabled = storageOffOnly.getValue(BridgeyFeature.CPU), deviceEnabled = null))
        assertTrue(effectiveFeatureEnabled(globalEnabled = storageOffOnly.getValue(BridgeyFeature.TEMPERATURE), deviceEnabled = null))
    }

    // Multi-Mac attention (2026-11-30): the former preferred Mac routes nothing any more.

    @Test
    fun theFormerPreferredMacSurvivesOnlyAsTheDirectCallMac() {
        val preferences = InMemoryPreferences()
        preferences.edit().putString("routing.preferred_device_id", "mac-home").putBoolean("routing.preferred_migrated", true).apply()
        val state = BridgeySettings(preferences, "Phone").state.value
        assertEquals("mac-home", state.directCallDeviceId)
        assertNull("legacy features start with no choice", state.legacyFeaturesDeviceId)
        assertFalse(preferences.contains("routing.preferred_device_id"))
        assertFalse(preferences.contains("routing.preferred_migrated"))
        assertEquals("mac-home", BridgeySettings(preferences, "Phone").state.value.directCallDeviceId)
    }

    @Test
    fun theMigrationNeverOverwritesADirectCallMac() {
        val preferences = InMemoryPreferences()
        preferences.edit().putString("calls.direct_call_device_id", "mac-work").putString("routing.preferred_device_id", "mac-home").apply()
        assertEquals("mac-work", BridgeySettings(preferences, "Phone").state.value.directCallDeviceId)
    }

    @Test
    fun forgetClearsTheDirectCallAndLegacyFeaturesMac() {
        val home = "11111111-1111-4111-8111-111111111111"
        val settings = BridgeySettings(InMemoryPreferences(), "Phone")
        settings.setDirectCallDevice(home)
        settings.setLegacyFeaturesDevice(home)
        assertTrue(settings.removeDevice(home))
        assertNull(settings.state.value.directCallDeviceId)
        assertNull(settings.state.value.legacyFeaturesDeviceId)
        assertFalse(settings.hasDeviceState(home))
    }

    @Test
    fun forgetLeavesNoStoredRoutingReferenceAndSurvivesARestart() {
        val home = "11111111-1111-4111-8111-111111111111"
        val other = "22222222-2222-4222-8222-222222222222"
        val prefs = InMemoryPreferences()
        val settings = BridgeySettings(prefs, "Phone")
        settings.setDirectCallDevice(home)
        settings.setLegacyFeaturesDevice(home)
        assertTrue(settings.removeDevice(home))
        val reloaded = BridgeySettings(prefs, "Phone").state.value
        assertNull(reloaded.directCallDeviceId)
        assertNull(reloaded.legacyFeaturesDeviceId)
        assertTrue("no stored value still names the device", prefs.all.values.none { it == home })
        // Another Mac's references are never touched.
        settings.setDirectCallDevice(other)
        settings.setLegacyFeaturesDevice(other)
        assertTrue(settings.removeDevice(home))
        assertEquals(other, settings.state.value.directCallDeviceId)
        assertEquals(other, settings.state.value.legacyFeaturesDeviceId)
    }

    @Test
    fun hasDeviceStateReportsEachRoutingReferenceSoForgetIsNotCompleteWhileOneRemains() {
        val home = "11111111-1111-4111-8111-111111111111"
        val upper = home.uppercase() // another spelling of the same device
        for (setter in listOf<(BridgeySettings) -> Unit>(
            { it.setDirectCallDevice(home) },
            { it.setLegacyFeaturesDevice(home) },
        )) {
            val settings = BridgeySettings(InMemoryPreferences(), "Phone")
            assertFalse(settings.hasDeviceState(home))
            setter(settings)
            assertTrue("a remaining reference must keep Forget unfinished", settings.hasDeviceState(home))
            assertTrue("also by another spelling of the UUID", settings.hasDeviceState(upper))
        }
        // The pre-attention preferred-Mac key is still a reference while the migration can read it.
        val old = InMemoryPreferences().apply { edit().putString("routing.preferred_device_id", home).commit() }
        assertTrue(BridgeySettings(old, "Phone").hasDeviceState(home))
    }

    @Test
    fun removeDeviceRefusesAnIdItCannotParseBackAndChangesNothing() {
        val settings = BridgeySettings(InMemoryPreferences(), "Phone")
        settings.setDirectCallDevice("mac-home")
        assertFalse(settings.removeDevice("mac-home"))
        assertEquals("mac-home", settings.state.value.directCallDeviceId)
    }
}
