package dev.bridgey.android

import android.content.ClipDescription
import android.os.Build

/** Passwords on the clipboard: Android 13+ apps mark them with [ClipDescription.EXTRA_IS_SENSITIVE]. */
object ClipboardSensitivity {
    const val REFUSAL = "Passwords aren't sent."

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
    }
}
