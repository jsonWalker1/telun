package dev.telun.android

import android.content.ClipDescription
import android.os.Build
import org.json.JSONObject

/**
 * Passwords and 2FA codes on the clipboard: Android 13+ apps (password managers, authenticators) mark them with
 * [ClipDescription.EXTRA_IS_SENSITIVE]. Both carry the same mark, so a code is told by its shape alone ([TwoFactorCode]).
 * Owner + security review 2026-12-28: a code may go while passwords stay ("Allow 2FA codes", off by default); whatever
 * sensitive goes is sent as `clipboard.rich` version 2, only to a Mac that protects it ([MAC_CAPABILITY]).
 */
object ClipboardSensitivity {
    /** The Mac's `features.update` key: it conceals a sensitive clipboard, keeps it off Universal Clipboard, clears it in a minute. */
    const val MAC_CAPABILITY = "clipboard_sensitive"

    fun isSensitive(description: ClipDescription?): Boolean {
        val extras = description?.extras ?: return false
        val key = if (Build.VERSION.SDK_INT >= 33) ClipDescription.EXTRA_IS_SENSITIVE else "android.content.extra.IS_SENSITIVE"
        return extras.getBoolean(key, false)
    }

    /** What the user sees after a target-less text or clipboard send ([what]: "Clipboard", "Text"). */
    fun message(result: ClipboardSendResult, what: String): String = when (result) {
        ClipboardSendResult.DELIVERED -> "$what sent to Mac"
        ClipboardSendResult.EMPTY -> "$what is empty"
        ClipboardSendResult.DISABLED -> "Clipboard is turned off on one of your devices"
        ClipboardSendResult.NOT_CONNECTED -> "Not connected — ${what.lowercase()} not sent"
        ClipboardSendResult.CONNECTION_LOST -> "Send failed — connection lost"
        ClipboardSendResult.NO_ACKNOWLEDGEMENT -> "Mac did not confirm delivery"
        ClipboardSendResult.TOO_LARGE -> "$what exceeds 32 KiB. Send it as a file."
        ClipboardSendResult.NO_TARGET -> "Open ${ProductName.DISPLAY} and choose a device"
        ClipboardSendResult.REFUSED_PASSWORD -> PASSWORD_REFUSED
        ClipboardSendResult.REFUSED_CODE -> CODE_REFUSED
        ClipboardSendResult.MAC_TOO_OLD -> macTooOld("your Mac")
    }

    /** The toast after a tile or notification send, naming the Mac it went to ([mac]; code review 2026-12-28). */
    fun tileMessage(result: ClipboardSendResult, sensitive: SensitiveKind?, mac: String?): String {
        val name = mac ?: "your Mac"
        return when {
            result == ClipboardSendResult.DELIVERED && sensitive != null -> delivered(sensitive, name)
            result == ClipboardSendResult.DELIVERED -> "Clipboard sent to $name"
            result == ClipboardSendResult.MAC_TOO_OLD -> macTooOld(name)
            else -> message(result, "Clipboard")
        }
    }

    const val PASSWORD_REFUSED = "Password not sent. \"Don't send passwords\" is on in Settings → Privacy."
    const val CODE_REFUSED = "2FA code not sent. Turn on \"Allow 2FA codes\" in Settings → Privacy."
    fun macTooOld(mac: String) = "Not sent. Update ${ProductName.DISPLAY} on $mac to receive codes and passwords safely."
    fun delivered(kind: SensitiveKind, mac: String) = when (kind) {
        SensitiveKind.CODE -> "Code sent to $mac. It clears from the Mac in 1 minute."
        SensitiveKind.PASSWORD -> "Password sent to $mac. It clears from the Mac in 1 minute."
    }
}

/** What the source app marked private: told apart by [TwoFactorCode]. The wire value of `clipboard.rich` version 2. */
enum class SensitiveKind(val wire: String) { CODE("code"), PASSWORD("password") }

/**
 * A 2FA code: 6 to 8 ASCII digits, at most one space or dash between two groups of digits, surrounding whitespace
 * ignored (security review 2026-12-28). Shorter numbers are left out on purpose: they are mostly PINs.
 */
internal object TwoFactorCode {
    private val shape = Regex("^[0-9]{3,4}[ -]?[0-9]{3,4}$")

    /** The digits alone, ready to paste, or null when [text] is not a code. */
    fun normalize(text: String): String? {
        val trimmed = text.trim()
        if (!shape.matches(trimmed)) return null
        return trimmed.filter { it in '0'..'9' }.takeIf { it.length in 6..8 }
    }
}

/** What a clipboard send does with a clip, from its sensitive mark, its text and the two settings. Pure. */
internal sealed interface ClipboardDecision {
    data class Send(val text: String, val sensitive: SensitiveKind?) : ClipboardDecision
    data object RefusePassword : ClipboardDecision
    data object RefuseCode : ClipboardDecision

    companion object {
        fun of(sensitive: Boolean, text: String, refusePasswords: Boolean, allowCodes: Boolean): ClipboardDecision {
            if (!sensitive) return Send(text, null)
            val code = TwoFactorCode.normalize(text)
            return when {
                code != null && (!refusePasswords || allowCodes) -> Send(code, SensitiveKind.CODE)
                code != null -> RefuseCode
                !refusePasswords -> Send(text, SensitiveKind.PASSWORD)
                else -> RefusePassword
            }
        }
    }
}

/** `clipboard.rich` version 2: plain text the source app marked sensitive, never HTML. */
internal fun encodeSensitiveClipboard(text: String, kind: SensitiveKind): ByteArray = JSONObject()
    .put("version", 2)
    .put("text", text)
    .put("sensitive", kind.wire)
    .toString()
    .toByteArray(Charsets.UTF_8)
