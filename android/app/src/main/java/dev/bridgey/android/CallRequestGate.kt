package dev.bridgey.android

// CALL REQUESTS FROM A MAC (S1, security review 2026-11-25; attention review 2026-11-30, A1)
//
// Who may have this phone place a call, and whether the phone asks first. Decided only by values
// the phone holds - never by the attention Mac, which a Mac can move with a user action (Attention.kt):
//   - the direct-call Mac (settings: directCallDeviceId) may call as set (directly, when the user
//     turned direct calls on);
//   - the Mac legacy single-peer features use (activePeer) may call, and the phone asks;
//   - any other Mac only from its Phone window, so only while allowed for Phone & Messages, and the
//     phone asks.

internal enum class CallGate { REFUSE, ASK, AS_SET }

internal fun callRequestGate(sender: String, legacyPeerId: String?, directCallDeviceId: String?, servesPhoneApps: Boolean): CallGate = when {
    sender == directCallDeviceId -> CallGate.AS_SET
    sender == legacyPeerId || servesPhoneApps -> CallGate.ASK
    else -> CallGate.REFUSE
}
