package dev.telun.android

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp

// "How Telun keeps you safe" (UX 2026-12-25): what the product does, in plain words, and what it does not cover.
// Every sentence traces to something the code does; no "safe" or "secure" without the mechanism beside it. The Mac has the
// same text (ui/macos/setup/SecurityInfo.swift).

internal data class SecuritySection(val title: String, val body: String, val expandedByDefault: Boolean = false)

internal object SecurityInfoCopy {
    val link = "How ${ProductName.DISPLAY} keeps you safe"
    val welcomeLine = "${ProductName.DISPLAY} talks directly between your devices, with no server."
    val bluetoothLine = "Bluetooth is off until you turn it on. Only devices you have already paired can connect."

    val summary = "${ProductName.DISPLAY} connects your phone and Mac directly. Nothing goes through a ${ProductName.DISPLAY} server. " +
        "Your devices prove who they are with a private key that never leaves them, and everything they send is encrypted. " +
        "Below is how that works, and what it does not cover."

    val sections = listOf(
        SecuritySection(
            "Your private key",
            "Each device makes a private key that works like its signature. On a Mac the key is created inside the Secure Enclave, a protected chip, when the Mac has one; " +
                "that key cannot be copied out and is useless on any other Mac. Keys made earlier, and Macs without the chip, keep the key in software in the Keychain. " +
                "On Android the key is kept in the Android Keystore, in secure hardware when the phone has it, and Android keys are never backed up.",
        ),
        SecuritySection(
            "Pairing and the check code",
            "To pair, your Mac shows a QR code. It holds a one-time secret that exists only in memory. It works for 120 seconds, and sleep or a locked screen cancels it. " +
                "Pairing needs that code: the phone has to scan it. Your phone and Mac then each show a 6-digit check code. If the codes match, select Accept on the Mac. " +
                "${ProductName.DISPLAY} then saves each device's key, and from then on it accepts only that device.",
        ),
        SecuritySection(
            "On your network",
            "Devices talk over TLS 1.3, a standard way to encrypt a connection. The certificates are throw-away ones with no outside authority behind them. " +
                "Who you are talking to is decided by the saved keys from pairing. A device that is not paired is disconnected without a reply.",
        ),
        SecuritySection(
            "Bluetooth",
            "Bluetooth is a second way to reach a device you have already paired. The two devices agree a fresh secret key, check each other's signatures, then encrypt every message. " +
                "Replayed or out-of-order messages close the link. A device that is not paired never gets past the first message. " +
                "Bluetooth is off until you turn it on. It is still one more way for a device in radio range to try to reach ${ProductName.DISPLAY}.",
        ),
        SecuritySection(
            "Good to know",
            "Not yet independently reviewed. The new pairing design still needs a review by an outside cryptography expert. That has not happened yet.\n\n" +
                "Still visible on your network. Encryption does not hide that ${ProductName.DISPLAY} traffic exists, which devices are talking, or roughly how much. " +
                "And it cannot protect anything on a device that is already compromised.",
            expandedByDefault = true,
        ),
    )

    /** What this phone's key protection is, as Android reports it (never assumed). */
    fun keyStatus(level: IdentitySecurityLevel?): String = when {
        level == null -> "This phone: no key yet."
        level.hardwareBacked -> "This phone: your key is in secure hardware."
        level == IdentitySecurityLevel.SOFTWARE -> "This phone: your key is protected by Android, but not by a separate hardware chip."
        else -> "This phone: Android could not say where your key is kept."
    }

    const val keyNote = "A hardware key is stronger; a software key works the same way."
}

@Composable
internal fun SecurityInfoScreen(level: IdentitySecurityLevel?, onClose: () -> Unit) {
    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 24.dp, vertical = 24.dp)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) { TextButton(onClick = onClose) { Text("Close") } }
            Text(SecurityInfoCopy.link, style = MaterialTheme.typography.headlineMedium)
            Text(SecurityInfoCopy.summary, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.padding(top = 12.dp))
            Column(Modifier.padding(top = 20.dp, bottom = 8.dp)) {
                Text("Your devices", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(SecurityInfoCopy.keyStatus(level), style = MaterialTheme.typography.bodyLarge, modifier = Modifier.padding(top = 4.dp))
                Text(SecurityInfoCopy.keyNote, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 2.dp))
            }
            SecurityInfoCopy.sections.forEach { section ->
                HorizontalDivider(Modifier.padding(top = 12.dp))
                var expanded by remember { mutableStateOf(section.expandedByDefault) }
                Column(
                    Modifier.fillMaxWidth().clickable { expanded = !expanded }.padding(vertical = 14.dp)
                        .semantics { role = Role.Button; stateDescription = if (expanded) "Expanded" else "Collapsed" },
                ) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text(section.title, style = MaterialTheme.typography.titleMedium)
                        Text(if (expanded) "−" else "+", style = MaterialTheme.typography.titleMedium)
                    }
                    if (expanded) Text(section.body, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.padding(top = 8.dp))
                }
            }
        }
    }
}
