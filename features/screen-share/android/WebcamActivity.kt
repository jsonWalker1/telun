package dev.bridgey.android

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay

/**
 * The phone while it is the Mac's webcam (ux 2026-11-22): a black screen (OLED: nothing lit) with
 * the lens chips, Pause and Stop; the controls fade after 5 s and come back on a tap. Closes itself
 * when the webcam ends.
 */
class WebcamActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val webcam = (application as BridgeyApplication).pairing.webcam
        val lenses = webcam.lenses()
        // From the Mac's request notification: this screen is in the foreground, so the camera may start.
        if (savedInstanceState == null && intent.getBooleanExtra(EXTRA_START, false) && !webcam.isActive.value) {
            WebcamService.start(this, fromScreen = true, fromRequest = true)
        }
        setContent { InkTheme { WebcamScreen(webcam, lenses, onDone = ::finish) } }
    }

    companion object {
        private const val EXTRA_START = "start"
        fun startIntent(context: Context): Intent = Intent(context, WebcamActivity::class.java)
            .putExtra(EXTRA_START, true)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
    }
}

@Composable
private fun WebcamScreen(webcam: CameraStreamManager, lenses: List<CameraStreamManager.Lens>, onDone: () -> Unit) {
    val active by webcam.isActive.collectAsState()
    val lens by webcam.lens.collectAsState()
    val paused by webcam.paused.collectAsState()
    val notice by webcam.notice.collectAsState()
    var touched by remember { mutableIntStateOf(0) }
    var visible by remember { androidx.compose.runtime.mutableStateOf(true) }
    // Started from here, the camera needs a moment: close only once it ran and ended (or never came).
    var seenActive by remember { androidx.compose.runtime.mutableStateOf(false) }
    LaunchedEffect(active) {
        if (active) seenActive = true
        else { delay(if (seenActive) 400 else 4_000); if (!webcam.isActive.value) onDone() }
    }
    LaunchedEffect(touched) { visible = true; delay(5_000); visible = false }
    Box(
        Modifier.fillMaxSize().background(Color.Black)
            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { touched++ },
        contentAlignment = Alignment.Center,
    ) {
        if (!visible) return@Box
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(22.dp)) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text("Webcam", color = Ink.ink, fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
                Text(notice ?: if (paused) "Paused" else "Your Mac is using this phone's camera", color = Ink.muted, fontSize = 13.sp)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                lenses.forEach { option ->
                    val on = option == lens
                    Text(
                        option.label,
                        color = if (on) Ink.paper else Ink.ink,
                        fontSize = 14.sp,
                        fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal,
                        modifier = Modifier
                            .background(if (on) Ink.filament else Ink.chip, RoundedCornerShape(18.dp))
                            .clickable { touched++; webcam.switchTo(option) }
                            .semantics { role = Role.RadioButton; selected = on; contentDescription = "Lens ${option.label}" }
                            .padding(horizontal = 16.dp, vertical = 9.dp),
                    )
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(
                    if (paused) "Resume" else "Pause",
                    color = Ink.ink, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.background(Ink.chip, RoundedCornerShape(24.dp))
                        .clickable { touched++; webcam.setPaused(!paused) }.padding(horizontal = 26.dp, vertical = 12.dp),
                )
                Text(
                    "Stop",
                    color = Color(Ink.ERROR), fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.background(Color(Ink.ERROR_CONTAINER), RoundedCornerShape(24.dp))
                        .clickable { webcam.stop() }.padding(horizontal = 26.dp, vertical = 12.dp),
                )
            }
        }
    }
}
