package dev.telun.android

/**
 * REL-29 (owner 2026-12-20): KVM (Control from Mac, the accessibility service, the keyboard) and screen share (Remote Start,
 * MediaProjection) are not part of the official release. They stay in the code and in the debug builds (BuildConfig.LABS), and the
 * release APK neither declares their components (they live in src/debug/AndroidManifest.xml) nor offers them: [offers] is the one
 * place that says so, and TelunSettings, the UI and the message routes ask it.
 */
internal object LabsBuild {
    /** True in debug builds, false in release; a constant, so R8 drops what only a Labs build reaches. */
    const val ENABLED: Boolean = BuildConfig.LABS

    private val LABS_ONLY = setOf(TelunFeature.REMOTE_SCREEN_SHARE, TelunFeature.KVM_INPUT)

    /** Whether this build offers [feature] at all; a Labs-only feature is never on, never advertised, never accepted in release. */
    fun offers(feature: TelunFeature, labs: Boolean = ENABLED): Boolean = labs || feature !in LABS_ONLY
}
