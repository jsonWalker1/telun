package dev.bridgey.android

import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.SocketTimeoutException

// QR PAIRING V1 PHASE 2 - what the phone's QR screens show (docs/QR_PAIRING_V1.md §6.5, §10.3). The
// coordinator owns the state; the UI only renders it and calls the coordinator's local actions. Copy is
// the normative text of §10.3 (Android sentence case).

internal sealed interface QrPhoneState {
    data object Idle : QrPhoneState
    /** The camera is open. [repairName]: "Re-pair <Mac>" (null for a new pairing). [hint]: an inline message. */
    data class Scanning(val repairName: String?, val hint: QrScanHint? = null) : QrPhoneState
    data class Connecting(val repairName: String?) : QrPhoneState
    /** M4 sent: the check code, waiting for Accept on the Mac (AWAIT_DONE). */
    data class CheckCode(val code: Int, val macName: String, val repair: Boolean) : QrPhoneState
    /**
     * Repair with another key: the user confirms the replacement (R3-3). QR v1 asks after M5 (the Mac accepted); pair-v1 asks
     * [beforeAccept], when the Mac's new key is verified and before the Mac shows Accept (PV1-2).
     */
    data class ConfirmReplace(val code: Int, val macName: String, val beforeAccept: Boolean = false) : QrPhoneState
    data class Finishing(val macName: String) : QrPhoneState
    data class Paired(val macName: String) : QrPhoneState
    data class Failed(val outcome: QrPhoneOutcome, val macName: String? = null) : QrPhoneState
}

internal enum class QrScanHint { NOT_BRIDGEY, NEWER_VERSION, OTHER_MAC }

internal enum class QrPhoneOutcome {
    ALREADY_PAIRED, CANT_FIND, NO_REPLY, WRONG_MAC, DECLINED, EXPIRED, BUSY, STOPPED, SAVE_FAILED, DIDNT_FINISH,
    CANCELLED, IDENTITY_UNAVAILABLE,
}

internal data class QrPhoneCopy(val title: String, val detail: String? = null, val primary: String? = null, val secondary: String? = null) {
    companion object {
        fun shownCode(code: Int): String = "%06d".format(code).let { "${it.take(3)} ${it.takeLast(3)}" }

        /** "Check code 4 8 2, 9 1 3" for TalkBack (§10.6). */
        fun spokenCode(code: Int): String = "%06d".format(code).let {
            "Check code ${it.take(3).toList().joinToString(" ")}, ${it.takeLast(3).toList().joinToString(" ")}"
        }

        fun hint(hint: QrScanHint, repairName: String?): String = when (hint) {
            QrScanHint.NOT_BRIDGEY -> "This isn't a ${ProductName.DISPLAY} pairing code."
            QrScanHint.NEWER_VERSION -> "Update ${ProductName.DISPLAY} on this phone to use this code."
            QrScanHint.OTHER_MAC -> "This code is from another Mac. Scan the code on ${repairName ?: "your Mac"}."
        }

        fun make(state: QrPhoneState): QrPhoneCopy = when (state) {
            is QrPhoneState.Idle -> QrPhoneCopy("Scan pairing code")
            is QrPhoneState.Scanning -> QrPhoneCopy(
                if (state.repairName == null) "Point the camera at the code on your Mac." else "Point the camera at the code on ${state.repairName}.",
                state.hint?.let { hint(it, state.repairName) },
                secondary = "Cancel",
            )
            is QrPhoneState.Connecting -> QrPhoneCopy("Connecting to your Mac…", "Keep both devices on the same Wi‑Fi network.", secondary = "Cancel")
            // Variant B (review 7): this screen is the check ("my phone is the one asking"); the code is a label.
            is QrPhoneState.CheckCode -> QrPhoneCopy(
                "Click Accept on ${state.macName}",
                "${state.macName} is asking whether to pair with this phone.",
                secondary = "Cancel",
            )
            is QrPhoneState.ConfirmReplace -> QrPhoneCopy(
                "Replace pairing with ${state.macName}?",
                if (state.beforeAccept) {
                    "${state.macName} has a new identity. The earlier pairing is replaced, and settings for ${state.macName} on this phone " +
                        "start fresh. Then click Accept on ${state.macName}."
                } else {
                    "${state.macName} accepted. The earlier pairing is replaced, and settings for ${state.macName} on this phone start fresh."
                },
                primary = "Replace",
                secondary = "Cancel",
            )
            is QrPhoneState.Finishing -> QrPhoneCopy("Finishing…")
            is QrPhoneState.Paired -> QrPhoneCopy("Paired with ${state.macName}", primary = "Done")
            is QrPhoneState.Failed -> failed(state.outcome, state.macName ?: "your Mac")
        }

        private fun failed(outcome: QrPhoneOutcome, mac: String): QrPhoneCopy = when (outcome) {
            QrPhoneOutcome.ALREADY_PAIRED -> QrPhoneCopy("$mac is already paired with this phone",
                "Nothing was changed. If you started over on $mac, go back and tap Re-pair $mac.", secondary = "Close")
            QrPhoneOutcome.CANT_FIND -> QrPhoneCopy("Can't find your Mac",
                "Make sure your phone and Mac are on the same Wi‑Fi network, then scan again.", "Scan again", "Close")
            QrPhoneOutcome.NO_REPLY -> QrPhoneCopy("Your Mac didn't respond",
                "Make sure ${ProductName.DISPLAY} is open and up to date on your Mac, then scan again.", "Scan again", "Close")
            QrPhoneOutcome.WRONG_MAC -> QrPhoneCopy("Couldn't confirm it's the Mac you scanned",
                "Nothing was saved. Scan the code on your Mac again.", "Scan again", "Close")
            QrPhoneOutcome.DECLINED -> QrPhoneCopy("$mac declined the pairing", "Nothing was saved.", secondary = "Close")
            QrPhoneOutcome.EXPIRED -> QrPhoneCopy("This code has expired", "On your Mac, click New Code, then scan again.", "Scan again", "Close")
            QrPhoneOutcome.BUSY -> QrPhoneCopy("This code was already used",
                "If your Mac is asking you to accept a phone, click Decline there. Then click New Code and scan again.", "Scan again", "Close")
            QrPhoneOutcome.STOPPED -> QrPhoneCopy("Pairing stopped", "Nothing was saved. Follow the steps shown on your Mac.", "Scan again", "Close")
            QrPhoneOutcome.SAVE_FAILED -> QrPhoneCopy("Couldn't save the pairing", "Nothing was changed on this phone. Try again.", "Scan again", "Close")
            QrPhoneOutcome.DIDNT_FINISH -> QrPhoneCopy("$mac didn't finish pairing", "Check $mac, then scan a new code.", "Scan again", "Close")
            QrPhoneOutcome.CANCELLED -> QrPhoneCopy("Pairing cancelled", "Nothing was saved.", secondary = "Close")
            QrPhoneOutcome.IDENTITY_UNAVAILABLE -> QrPhoneCopy("This phone needs to be set up again",
                "Start over on this phone first, then scan the code.", secondary = "Close")
        }
    }
}

/**
 * One raw qrpair line before [deadline] (on [now]'s clock), exactly as received: no CR stripping, so the
 * strict decoder sees every byte (N5). Each read gets only the time that is left, so a peer that drips
 * bytes cannot stretch a step (§6.5). Null on timeout, end of stream or an oversized line.
 */
internal fun readQrLine(input: InputStream, deadline: Long, now: () -> Long, setTimeout: (Int) -> Unit): String? =
    readQrLineBytes(input, deadline, now, setTimeout)?.toString(Charsets.US_ASCII)

/**
 * The raw bytes of one line (without the newline), for pair-v1, whose JSON carries UTF-8 names (hardware 2026-12-13: an ASCII decode
 * garbled "Tomáš – MacBook Air"). Same deadline and size rules as [readQrLine].
 */
internal fun readQrLineBytes(input: InputStream, deadline: Long, now: () -> Long, setTimeout: (Int) -> Unit): ByteArray? {
    val bytes = ByteArrayOutputStream()
    while (true) {
        val remaining = deadline - now()
        if (remaining <= 0) return null
        setTimeout(remaining.coerceIn(1L, Int.MAX_VALUE.toLong()).toInt())
        val byte = try {
            input.read()
        } catch (_: SocketTimeoutException) {
            return null
        }
        if (byte == -1) return null
        if (byte == '\n'.code) return bytes.toByteArray()
        if (bytes.size() >= MAX_PROTOCOL_FRAME_BYTES) return null
        bytes.write(byte)
    }
}

/** §7.3 (N4) on the phone: which idle incoming session to evict before admitting one more. */
internal object QrIncomingAdmission {
    /** Index into [idleHosts] (oldest first) to evict before admitting a session from [host], or null. */
    fun victim(idleHosts: List<String?>, host: String?, maxTotal: Int, maxPerAddress: Int): Int? {
        val sameHost = idleHosts.indices.filter { idleHosts[it] == host }
        if (sameHost.size >= maxPerAddress) return sameHost.first()
        if (idleHosts.size < maxTotal) return null
        val busiest = idleHosts.groupingBy { it }.eachCount().maxByOrNull { it.value }?.key
        return idleHosts.indexOfFirst { it == busiest }
    }
}
