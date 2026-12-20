package dev.bridgey.android

/**
 * Camera ring (reskin §5.4, Labs, off by default): Telun's notch on the phone. A thin ring around
 * the punch-hole camera tells what happened; a tap opens the island. This file is the pure part:
 * where the ring sits and which signal an app-state change makes.
 */
internal enum class RingSignal {
    /** A Mac connected: a line runs once round the ring and fades. */
    CONNECT,
    /** A transfer finished: the ring closes and pulses twice. */
    DONE,
    /** The clipboard came from a Mac: the whole ring blinks twice. */
    CLIPBOARD,
    /** This phone's clipboard reached a Mac. */
    CLIPBOARD_SENT,
}

/** What the ring shows from app state (beside the one-off signals). */
internal data class RingInputs(
    val connectedIds: Set<String> = emptySet(),
    /** The running transfer's progress (null: none running; -1: running, size unknown). */
    val transferPercent: Int? = null,
    val activeTransferIds: Set<String> = emptySet(),
    val clipboardArrivals: Int = 0,
    val clipboardDeliveries: Int = 0,
    /** A Mac rings this phone (Find): the ring blinks while it does. */
    val phoneRinging: Boolean = false,
    /** The newest received file (a new one leaves a dot until the island is opened). */
    val newestFile: String? = null,
    /** Which way the running transfer goes (the pill's arrow). */
    val transferOutgoing: Boolean = true,
)

/**
 * The compact pill around the camera (user 2026-11-21: "like Spotify's island"): black, the camera
 * in the middle, a glyph or thumbnail left of it, progress or state right. Live while a transfer
 * runs or a Mac rings; a moment ([MOMENT_MS]) after connect, clipboard, sent, received.
 */
internal enum class PillKind { CONNECTED, CLIPBOARD, CLIPBOARD_SENT, SENT, RECEIVED, SENDING, RECEIVING, RINGING }

internal object RingPill {
    const val MOMENT_MS = 3_000L

    /** Ringing wins, then a running transfer, then the latest moment. */
    fun kind(inputs: RingInputs, moment: PillKind?): PillKind? = when {
        inputs.phoneRinging -> PillKind.RINGING
        inputs.transferPercent != null -> if (inputs.transferOutgoing) PillKind.SENDING else PillKind.RECEIVING
        else -> moment
    }

    /** The moment a signal makes; a finished transfer is "received" when a new file came with it. */
    fun moment(signal: RingSignal, fileArrived: Boolean): PillKind = when (signal) {
        RingSignal.CONNECT -> PillKind.CONNECTED
        RingSignal.CLIPBOARD -> PillKind.CLIPBOARD
        RingSignal.CLIPBOARD_SENT -> PillKind.CLIPBOARD_SENT
        RingSignal.DONE -> if (fileArrived) PillKind.RECEIVED else PillKind.SENT
    }
}

internal object RingEvents {
    fun diff(old: RingInputs?, new: RingInputs): List<RingSignal> {
        if (old == null) return emptyList()
        val signals = mutableListOf<RingSignal>()
        if ((new.connectedIds - old.connectedIds).isNotEmpty()) signals += RingSignal.CONNECT
        if ((old.activeTransferIds - new.activeTransferIds).isNotEmpty() && new.activeTransferIds.isEmpty()) signals += RingSignal.DONE
        if (new.clipboardArrivals > old.clipboardArrivals) signals += RingSignal.CLIPBOARD
        if (new.clipboardDeliveries > old.clipboardDeliveries) signals += RingSignal.CLIPBOARD_SENT
        return signals
    }

    /** A file arrived since the island was last opened: the static dot top-right. */
    fun pending(new: RingInputs, seenFile: String?): Boolean = new.newestFile != null && new.newestFile != seenFile
}

/**
 * Where the ring and the island sit, in pixels, from the display cutout's top bounding rect.
 * The ring hugs the camera ([ringPaddingPx] outside it); the touch window is at least [hitPx] square.
 */
internal data class RingGeometry(val centerX: Int, val centerY: Int, val ringRadiusPx: Int, val windowSizePx: Int) {
    val windowLeft: Int get() = centerX - windowSizePx / 2
    val windowTop: Int get() = centerY - windowSizePx / 2

    companion object {
        /** null when there is no punch hole near the top (no ring there; the notification does the job). */
        fun from(cutout: android.graphics.Rect?, screenWidthPx: Int, ringPaddingPx: Int, hitPx: Int): RingGeometry? =
            cutout?.let { from(it.left, it.top, it.right, it.bottom, screenWidthPx, ringPaddingPx, hitPx) }

        fun from(left: Int, top: Int, right: Int, bottom: Int, screenWidthPx: Int, ringPaddingPx: Int, hitPx: Int): RingGeometry? {
            val width = right - left
            val height = bottom - top
            // A punch hole is small; a wide notch or a waterfall edge is not one. Samsung reports the
            // hole as a strip from the top edge to the status bar's bottom (S23 Ultra: 72 × 125 px),
            // so the hole is the strip's width, centred in it.
            if (width <= 0 || height <= 0 || width > screenWidthPx / 4 || width > height * 2) return null
            val radius = minOf(width, height) / 2 + ringPaddingPx
            return RingGeometry((left + right) / 2, (top + bottom) / 2, radius, maxOf(hitPx, radius * 2 + ringPaddingPx * 2))
        }
    }
}
