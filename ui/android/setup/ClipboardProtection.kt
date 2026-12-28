package dev.telun.android

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp

// "How is this protected?" for 2FA codes and passwords (ux + security review 2026-12-28): what leaves the phone, where it
// goes, what the Mac does with it, and the limits. Every sentence traces to the code: ClipboardSensitivity.kt (phone),
// features/clipboard/macos/SensitiveClipboard.swift (Mac). Shared by the setup guide and Settings → Privacy.
internal object ClipboardProtectionCopy {
    const val LINK = "How is this protected?"

    const val CODES_TITLE = "Allow 2FA codes"
    const val CODES_SUBTITLE = "Sends 6 to 8 digit sign-in codes even when passwords stay on this phone. Cleared from your Mac after 1 minute."
    const val CODES_FOLLOW_PASSWORDS = "Passwords are sent, so codes are too."
    const val PASSWORDS_TITLE = "Don't send passwords"
    const val PASSWORDS_SUBTITLE = "Passwords copied from a password manager stay on this phone."

    val sections = listOf(
        SecuritySection("What leaves this phone", "Only what you send, when you send it. Copying alone sends nothing."),
        SecuritySection(
            "Where it goes",
            "Straight to your paired Mac over Wi-Fi or Bluetooth, whichever connects them, encrypted. No server, no account. " +
                "${ProductName.DISPLAY} does not store or log what you copy; diagnostics files leave clipboard text out.",
        ),
        SecuritySection(
            "On your Mac",
            "${ProductName.DISPLAY} marks the code or password as private, so clipboard history apps that respect this don't keep it. " +
                "It isn't passed on to your iPhone or iPad. After 1 minute ${ProductName.DISPLAY} clears it from the Mac clipboard, unless you've copied something else.",
        ),
        SecuritySection(
            "Limits",
            "While it's on the Mac clipboard, any app on that Mac can read it. That's how the macOS clipboard works, and ${ProductName.DISPLAY} can't prevent it.\n\n" +
                "Clipboard history apps that ignore the private mark may keep it.\n\n" +
                "${ProductName.DISPLAY} recognises a code by its shape. A PIN of 6 to 8 digits copied from a password manager is treated as a code.\n\n" +
                "On Android 12 and older, only some apps mark what they copy as private. ${ProductName.DISPLAY} can't tell unmarked codes and passwords from other text, " +
                "so they're sent like any other text, without this protection.",
        ),
    )
}

@Composable
internal fun ClipboardProtectionDialog(onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(ClipboardProtectionCopy.LINK) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                ClipboardProtectionCopy.sections.forEach { section ->
                    Text(section.title, style = MaterialTheme.typography.titleSmall, modifier = Modifier.semantics { heading() })
                    Text(section.body, style = MaterialTheme.typography.bodyMedium)
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Close") } },
    )
}
