package dev.telun.android

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp

/**
 * One screen per step. The primary button asks the system (via [onPrimary]); the screen then follows the live
 * [status] and moves on by itself once the permission is in place. "Not now" moves on without asking again.
 */
@Composable
internal fun SetupWizard(
    step: SetupStep,
    status: SetupStatus,
    onPrimary: (SetupStep, Boolean) -> Unit,
    onStep: (SetupStep) -> Unit,
    onFinish: () -> Unit,
    onSecurityInfo: () -> Unit = {},
    /** The 2FA codes step: the user's answer (both are a choice; the step moves on once it is saved). */
    onTwoFactorCodes: (Boolean) -> Unit = {},
) {
    val copy = SetupSteps.copy(step, status)
    var acted by remember(step) { mutableStateOf(false) }
    var protection by remember(step) { mutableStateOf(false) }
    val satisfied = SetupSteps.isSatisfied(step, status)
    // Back from the system dialog or settings page with the permission granted: carry on.
    LaunchedEffect(step, satisfied) { if (SetupSteps.movesOnBySelf(step, status)) onStep(SetupSteps.next(step, status)) }

    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 24.dp, vertical = 32.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            SetupSteps.position(step, status)?.let { (i, n) ->
                Text("Step $i of $n", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Text(copy.title, style = MaterialTheme.typography.headlineMedium)
            Text(copy.body, style = MaterialTheme.typography.bodyLarge)
            if (step == SetupStep.WELCOME) {
                Text(SecurityInfoCopy.welcomeLine, style = MaterialTheme.typography.bodyLarge)
                TextButton(onClick = onSecurityInfo) { Text(SecurityInfoCopy.link) }
            }
            if (step == SetupStep.BLUETOOTH) Text(SecurityInfoCopy.bluetoothLine, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Spacer(Modifier.height(8.dp))
            if (step == SetupStep.CLIPBOARD_CODES) {
                // ux 2026-12-28: no preselection, so no switch and no primary button: two equal answers, after the explanation.
                SetupSteps.codesNote(status)?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                TextButton(onClick = { protection = true }) { Text(ClipboardProtectionCopy.LINK) }
                OutlinedButton(modifier = Modifier.fillMaxWidth(), onClick = { onTwoFactorCodes(true) }) { Text(copy.primary) }
                copy.secondary?.let { label -> OutlinedButton(modifier = Modifier.fillMaxWidth(), onClick = { onTwoFactorCodes(false) }) { Text(label) } }
                if (protection) ClipboardProtectionDialog { protection = false }
                return@Column
            }
            Button(
                modifier = Modifier.fillMaxWidth(),
                onClick = {
                    when (step) {
                        SetupStep.WELCOME -> onStep(SetupSteps.next(step, status))
                        SetupStep.PHONE_APPS -> if (status.pairedCount == 1) { onPrimary(step, acted); acted = true } else onStep(SetupSteps.next(step, status))
                        SetupStep.DONE -> onFinish()
                        else -> { onPrimary(step, acted); acted = true }
                    }
                },
            ) {
                // After a refused system dialog the button would repeat a dialog Android no longer shows.
                val again = acted && !satisfied && (step == SetupStep.NOTIFICATIONS || step == SetupStep.BLUETOOTH || step == SetupStep.PHOTOS || step == SetupStep.CALLS)
                Text(if (again) "Open Android settings" else copy.primary)
            }
            copy.secondary?.let { label ->
                TextButton(modifier = Modifier.fillMaxWidth(), onClick = { onStep(SetupSteps.next(step, status)) }) { Text(label) }
            }
        }
    }
}
