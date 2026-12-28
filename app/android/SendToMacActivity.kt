package dev.telun.android

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * The "Send to Mac" Quick Settings tile's sheet (ux 2026-11-21): Clipboard · Files · Link for the
 * routed (else the first) connected Mac, the same actions as the island. Nothing connected: closes.
 */
class SendToMacActivity : ComponentActivity() {
    @OptIn(ExperimentalMaterial3Api::class)
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val app = application as TelunApplication
        val state = AppStateStore(app.pairing, app.discovery, app.settings).current()
        val device = SendToMac.target(state)
        if (device == null) {
            finish()
            return
        }
        val tiles = IslandTile.of(device).filter { it in SendToMac.TILES }
        setContent {
            InkTheme {
                ModalBottomSheet(
                    onDismissRequest = ::finish,
                    sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                    containerColor = Ink.panel,
                ) {
                    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 16.dp).navigationBarsPadding()) {
                        Text("Send to ${shownName(device.item.name)}", color = Ink.ink, fontSize = 17.sp,
                             fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Row(Modifier.padding(top = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            tiles.forEach { tile ->
                                Box(
                                    Modifier
                                        .weight(1f)
                                        .height(64.dp)
                                        .background(Ink.chip, RoundedCornerShape(16.dp))
                                        .clickable {
                                            RingActions.run(this@SendToMacActivity, app, tile, device.id)
                                            finish()
                                        }
                                        .semantics { contentDescription = RingActions.label(tile, shownName(device.item.name)) },
                                    contentAlignment = Alignment.Center,
                                ) { Text(tile.title, color = Ink.ink, fontSize = 14.sp, maxLines = 1, softWrap = false) }
                            }
                        }
                    }
                }
            }
        }
    }
}

internal object SendToMac {
    val TILES = setOf(IslandTile.CLIPBOARD, IslandTile.SEND_FILES, IslandTile.LINK)

    /**
     * The only connected Mac; with several, the one phone alerts go to (attention: chosen by the user or the one in use,
     * owner 2026-12-28), as a target-less clipboard send picks it (ClipboardTarget); else the routed one, else the first.
     */
    fun target(state: AppState): DeviceState? {
        val connected = state.connectedDevices
        return connected.singleOrNull() ?: connected.firstOrNull { it.item.alerts == PhoneAlerts.HERE }
            ?: connected.firstOrNull { it.isRouted } ?: connected.firstOrNull()
    }

    /**
     * Where a drop on the camera goes: the Mac the user chose, also while it is away (its files then
     * wait for it in the queue), never silently another Mac (user 2026-11-22: files chosen for the
     * private Mac went to the work Mac while the private one reconnected). No choice: as [target].
     */
    fun dropTarget(state: AppState, legacyFeaturesDeviceId: String?): DeviceState? =
        legacyFeaturesDeviceId?.let { id -> state.devices.firstOrNull { it.item.deviceId == id } } ?: target(state)
}
