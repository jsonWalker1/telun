package dev.telun.android

// FIRST-RUN SETUP (UX 2026-12-25): one screen per permission, each explained before the system dialog.
// Pure logic and copy here (tested); the screen is SetupWizard.kt. Every step except pairing can be skipped
// ("Not now"), a skipped step is never asked again by itself, and the wizard can be reopened from Settings.

internal enum class SetupStep { WELCOME, NOTIFICATIONS, BLUETOOTH, BACKGROUND, PHOTOS, PAIR, CALLS, PHONE_APPS, NOTIFICATION_FORWARDING, CLIPBOARD_CODES, CAMERA_RING, DONE }

/** What is true now, read live (never cached): a permission can be revoked at any time. */
internal data class SetupStatus(
    val notifications: Boolean,
    val bluetooth: Boolean,
    val paired: Boolean,
    val background: Boolean,
    val forwarding: Boolean,
    /** A Mac is allowed to use Phone & Messages on this phone. */
    val phoneApps: Boolean = false,
    /** Call status and controls are on, with the Phone and call-control permissions they need (HW 2026-12-27: without them
     *  the Mac had no Answer and its Decline did nothing). */
    val calls: Boolean = false,
    /** Telun may read all photos and videos (dropping from a gallery, Photo sync). */
    val photos: Boolean = false,
    /** This build has the camera ring at all (a Labs feature: debug builds only after REL-29). */
    val cameraRingOffered: Boolean = false,
    /** The ring is switched on and Telun's accessibility service, which draws it, is on. */
    val cameraRing: Boolean = false,
    /** Paired Macs, and the name of the only one (null with none or several). */
    val pairedCount: Int = if (paired) 1 else 0,
    val onlyMacName: String? = null,
    /** The user answered whether 2FA codes go to the Mac (either way): a choice, not a permission, asked once. */
    val twoFactorCodesChosen: Boolean = false,
    /** The only paired Mac said it does not protect codes yet (an older Telun): the step says so; the choice still saves. */
    val codesMacTooOld: Boolean = false,
)

internal data class SetupCopy(val title: String, val body: String, val primary: String, val secondary: String?)

internal object SetupSteps {
    private val order = SetupStep.entries

    fun isSatisfied(step: SetupStep, status: SetupStatus): Boolean = when (step) {
        SetupStep.WELCOME, SetupStep.DONE -> false
        SetupStep.NOTIFICATIONS -> status.notifications
        SetupStep.BLUETOOTH -> status.bluetooth
        SetupStep.PAIR -> status.paired
        SetupStep.BACKGROUND -> status.background
        SetupStep.NOTIFICATION_FORWARDING -> status.forwarding
        SetupStep.PHONE_APPS -> status.phoneApps
        SetupStep.CALLS -> status.calls
        SetupStep.CAMERA_RING -> status.cameraRing
        SetupStep.PHOTOS -> status.photos
        SetupStep.CLIPBOARD_CODES -> status.twoFactorCodesChosen
    }

    /**
     * These are about a paired Mac, so they are not asked before it (a phone opened first stops at pairing). Background running
     * is asked BEFORE pairing on purpose: while the user looks at the Mac to finish pairing this app is in the background, and
     * without the exemption Android may pause it and the new connection drops (seen on hardware 2026-12-25).
     */
    private fun applies(step: SetupStep, status: SetupStatus) = when (step) {
        SetupStep.CAMERA_RING -> status.paired && status.cameraRingOffered
        SetupStep.CALLS, SetupStep.PHONE_APPS, SetupStep.NOTIFICATION_FORWARDING, SetupStep.CLIPBOARD_CODES -> status.paired
        else -> true
    }

    /**
     * A step that is satisfied while it is on screen moves on by itself, whether or not its button was tapped here: the
     * screen can be gone meanwhile (the QR scanner covers it) and must not ask again for what just happened.
     */
    fun movesOnBySelf(step: SetupStep, status: SetupStatus): Boolean =
        step != SetupStep.WELCOME && step != SetupStep.DONE && isSatisfied(step, status)

    /** The step after [from]; a step whose permission is already in place is not shown again. */
    fun next(from: SetupStep, status: SetupStatus): SetupStep {
        var i = order.indexOf(from) + 1
        while (i < order.lastIndex && (isSatisfied(order[i], status) || !applies(order[i], status))) i++
        return order[i.coerceAtMost(order.lastIndex)]
    }

    /** "Step 2 of 5" for the steps between Welcome and Done; null on those two. */
    fun position(step: SetupStep, status: SetupStatus? = null): Pair<Int, Int>? {
        val middle = order.filter {
            it != SetupStep.WELCOME && it != SetupStep.DONE && (it != SetupStep.CAMERA_RING || status?.cameraRingOffered == true)
        }
        val i = middle.indexOf(step)
        return if (i < 0) null else (i + 1) to middle.size
    }

    /** Steps the user skipped or that are still open, for the Done screen. The 2FA codes step is a choice: never "still off". */
    fun open(status: SetupStatus): List<SetupStep> =
        order.filter { it != SetupStep.WELCOME && it != SetupStep.DONE && it != SetupStep.CLIPBOARD_CODES && applies(it, status) && !isSatisfied(it, status) }

    fun copy(step: SetupStep, status: SetupStatus): SetupCopy = when (step) {
        SetupStep.WELCOME -> SetupCopy(
            "Welcome to ${ProductName.DISPLAY}",
            "${ProductName.DISPLAY} connects this phone to your Mac over your own network: notifications, clipboard, files, calls. " +
                "Nothing goes through a server. The next steps explain each permission before Android asks for it. " +
                "You can skip any step and change your mind later in Settings. Pairing is needed before anything works.",
            "Start", null,
        )
        SetupStep.NOTIFICATIONS -> SetupCopy(
            "Let ${ProductName.DISPLAY} alert you",
            "Without this, ${ProductName.DISPLAY} cannot show you anything: not a pairing request, not an incoming call, " +
                "not a message from your Mac. Requests simply pass by silently.",
            "Allow notifications", "Not now",
        )
        SetupStep.BLUETOOTH -> SetupCopy(
            "Let ${ProductName.DISPLAY} use Bluetooth",
            "Keep your phone's Bluetooth on as usual: this only lets ${ProductName.DISPLAY} use it to stay connected to your Mac when there is no shared Wi-Fi, so notifications and controls keep working. " +
                "The link is authenticated with the same pairing as Wi-Fi. It is still one more way for a device within a few metres to try to reach ${ProductName.DISPLAY}. " +
                "If you only use ${ProductName.DISPLAY} at home on Wi-Fi, you may not need it. It is your choice, and you can change it any time in Settings.",
            "Allow ${ProductName.DISPLAY} to use Bluetooth", "Not now",
        )
        SetupStep.PAIR -> SetupCopy(
            "Pair with your Mac",
            "On the Mac, open ${ProductName.DISPLAY} and choose Pair New Phone to show a QR code, then scan it here. " +
                "Android will ask to use the camera, only for this scan. Pairing is what makes the two devices trust each other. " +
                "If ${ProductName.DISPLAY} is not on your Mac yet, install it there first.",
            "Scan QR code", "Pair later",
        )
        SetupStep.CALLS -> SetupCopy(
            "Calls on ${status.onlyMacName ?: "your Mac"}",
            "See who is calling on your Mac, and answer, decline or end a call there. " +
                "The call itself stays on this phone: the Mac cannot carry its sound. With a Bluetooth headset connected to the phone, " +
                "a call you answer on the Mac goes to the headset by itself. Without one you talk on the phone, and ${ProductName.DISPLAY} cannot switch the call to the speaker: Android does not let other apps do that. " +
                "Android will ask to let ${ProductName.DISPLAY} see the call state and control calls. Without it the Mac shows a call but cannot answer or end it. " +
                "You can turn it off any time in Settings \u2192 Calls.",
            "Allow calls", "Not now",
        )
        SetupStep.PHONE_APPS -> if (status.pairedCount == 1) SetupCopy(
            "Phone & Messages on ${status.onlyMacName ?: "your Mac"}",
            "Lets ${status.onlyMacName ?: "your Mac"} show this phone's contacts, recent calls and texts, and send texts through this phone, in the Phone and Messages windows on the Mac. " +
                "Android will ask for access to contacts, the call log and texts. Only the Mac you allow here can use it, and you can turn it off any time. " +
                "You can also switch it on from the Mac later: this phone then asks you.",
            "Allow for ${status.onlyMacName ?: "this Mac"}", "Not now",
        ) else SetupCopy(
            "Phone & Messages on your Macs",
            "A Mac can show this phone's contacts, recent calls and texts, and send texts through this phone. " +
                "You have several Macs paired, so you choose which ones in Settings \u2192 Phone & Messages. Android asks for contacts, the call log and texts when you allow the first one.",
            "Continue", null,
        )
        SetupStep.PHOTOS -> SetupCopy(
            "Let ${ProductName.DISPLAY} read your photos",
            "Needed to send a photo you drag from your gallery and for Photo sync. Without it, ${ProductName.DISPLAY} cannot read what you drop and says so. " +
                "Choose \"Allow all\" in Android's dialog: \"Select photos\" is not enough. Photos are only sent to your paired Mac, and only when you drop them or turn Photo sync on.",
            "Allow photos and videos", "Not now",
        )
        SetupStep.BACKGROUND -> SetupCopy(
            "Stay connected with the screen off",
            "Android stops apps it thinks are idle. When you look at your Mac to finish pairing, this app is in the background, and if Android stops it the connection drops. " +
                "Allowing ${ProductName.DISPLAY} to run in the background prevents that. It may use some extra battery. You can undo it in Android settings.",
            "Allow", "Not now",
        )
        SetupStep.NOTIFICATION_FORWARDING -> SetupCopy(
            "Show your phone's notifications on the Mac",
            "This sends the notifications of your other apps to your Mac so you can read and dismiss them there. " +
                "Android shows a settings page where you switch ${ProductName.DISPLAY} on yourself. It reads notifications to forward them to your paired Mac.",
            "Open settings", "Not now",
        )
        // ux 2026-12-28: a real choice, nothing preselected; both answers are equal buttons (SetupWizard).
        SetupStep.CLIPBOARD_CODES -> SetupCopy(
            "2FA codes",
            "Copying on this phone never sends anything by itself. When you send your clipboard to your Mac and it holds a sign-in code from an authenticator app, " +
                "should ${ProductName.DISPLAY} send it? Passwords from a password manager stay on this phone either way; you can change that in Settings.",
            "Send codes to my Mac", "Keep codes on this phone",
        )
        SetupStep.CAMERA_RING -> SetupCopy(
            "A ring around your camera",
            "A thin ring around the front camera shows what your Mac sends to this phone; tap it for your Mac, the last file and quick actions. " +
                "Android draws over the status bar only for an accessibility service, so ${ProductName.DISPLAY} asks you to switch its service on in Android settings. " +
                "It draws the ring and does not read your screen. Beta: you can turn it off any time in Settings.",
            "Open Android settings", "Not now",
        )
        SetupStep.DONE -> {
            val open = open(status)
            val mac = status.onlyMacName ?: "your Mac"
            val still = if (open.isEmpty()) "" else " Still off on this phone: " + open.joinToString(", ") { label(it) } +
                ". Nothing will ask you again; turn them on in Settings whenever you like."
            if (status.paired) SetupCopy(
                "Back to your Mac",
                "Your phone is set. Two steps are left on $mac: look for the ${ProductName.DISPLAY} window.$still",
                "Done on phone", null,
            ) else SetupCopy(
                "You're set",
                "Pair with your Mac whenever you are ready: open ${ProductName.DISPLAY} on the Mac and choose Pair New Phone. This guide is in Settings.$still",
                "Done", null,
            )
        }
    }

    /** The 2FA codes step's note for an older Mac, or null. */
    fun codesNote(status: SetupStatus): String? = if (!status.codesMacTooOld) null else
        "Update ${ProductName.DISPLAY} on ${status.onlyMacName ?: "your Mac"} first. Until then, codes and passwords stay on this phone."

    fun label(step: SetupStep): String = when (step) {
        SetupStep.NOTIFICATIONS -> "notifications"
        SetupStep.BLUETOOTH -> "Bluetooth"
        SetupStep.PAIR -> "pairing"
        SetupStep.PHONE_APPS -> "Phone & Messages"
        SetupStep.CALLS -> "calls"
        SetupStep.BACKGROUND -> "background running"
        SetupStep.NOTIFICATION_FORWARDING -> "notification forwarding"
        SetupStep.CAMERA_RING -> "camera ring"
        SetupStep.PHOTOS -> "photos and videos"
        SetupStep.CLIPBOARD_CODES -> "2FA codes"
        else -> ""
    }
}
