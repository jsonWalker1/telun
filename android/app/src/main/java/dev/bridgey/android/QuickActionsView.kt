package dev.bridgey.android

import android.content.ClipboardManager
import android.content.Context
import android.graphics.BitmapFactory
import android.util.Base64
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.unit.dp
import androidx.compose.foundation.background
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.Alignment
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow

@Composable
@OptIn(ExperimentalLayoutApi::class)
internal fun QuickActionsCard(actions: QuickActions, linkTarget: DeviceListItem?, mediaEnabled: Boolean) {
    val status by actions.status.collectAsState()
    val media by actions.media.collectAsState()
    val context = LocalContext.current
    Card(shape = RoundedCornerShape(16.dp), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (linkTarget != null) {
                Text("Web links", style = MaterialTheme.typography.titleMedium)
                Button(onClick = {
                    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    val text = clipboard.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString().orEmpty()
                    actions.sendLink(linkTarget.deviceId, text)
                }) { Text("Send copied link to ${linkTarget.name}") }
            }
            if (mediaEnabled) {
                // The Mac's player, laid out like the Mac's own (artwork, title / artist, controls).
                val artwork = remember(media.artwork) {
                    runCatching {
                        val bytes = Base64.decode(media.artwork ?: return@runCatching null, Base64.DEFAULT)
                        if (bytes.size > 16384) return@runCatching null
                        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                        if (bounds.outWidth !in 1..128 || bounds.outHeight !in 1..128) return@runCatching null
                        BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
                    }.getOrNull()
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Box(Modifier.size(56.dp).clip(RoundedCornerShape(10.dp)).background(Ink.chip), contentAlignment = Alignment.Center) {
                        artwork?.let { Image(it, contentDescription = "Album artwork", contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize()) }
                            ?: Text("♪", color = Ink.muted, style = MaterialTheme.typography.titleLarge)
                    }
                    Column(Modifier.weight(1f)) {
                        Text(media.title.ifEmpty { "Mac · ${media.player}" }, style = MaterialTheme.typography.titleMedium,
                             fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(media.detail.ifEmpty { media.artist.ifEmpty { media.player } }, style = MaterialTheme.typography.bodySmall,
                             color = Ink.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
                val ready = media.player in setOf("Music", "Spotify") && media.detail.isEmpty()
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    InkMediaButton("Previous", ready, Modifier.weight(1f)) { actions.request(BridgeyFeature.MEDIA, "previous") }
                    InkMediaButton(if (media.playing) "Pause" else "Play", ready, Modifier.weight(1f), primary = true) {
                        actions.request(BridgeyFeature.MEDIA, "toggle")
                    }
                    InkMediaButton("Next", ready, Modifier.weight(1f)) { actions.request(BridgeyFeature.MEDIA, "next") }
                }
                if (media.duration > 0) {
                    var position by remember(media.position, media.duration) { mutableFloatStateOf(media.position.coerceAtMost(media.duration).toFloat()) }
                    Slider(value = position, enabled = ready, onValueChange = { position = it },
                        valueRange = 0f..media.duration.toFloat(),
                        onValueChangeFinished = { actions.request(BridgeyFeature.MEDIA, "seek", position.toInt().toString()) })
                    Row(Modifier.fillMaxWidth()) {
                        Text(clock(position.toLong()), style = MaterialTheme.typography.labelSmall, color = Ink.muted)
                        Spacer(Modifier.weight(1f))
                        Text(clock(media.duration.toLong()), style = MaterialTheme.typography.labelSmall, color = Ink.muted)
                    }
                }
                var volume by remember(media.volume) { mutableFloatStateOf(media.volume.toFloat()) }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Volume", style = MaterialTheme.typography.labelMedium, color = Ink.muted)
                    Slider(value = volume, enabled = ready, onValueChange = { volume = it }, valueRange = 0f..100f, modifier = Modifier.weight(1f),
                        onValueChangeFinished = { actions.request(BridgeyFeature.MEDIA, "volume", volume.toInt().toString()) })
                }
            }
            status?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Ink.muted) }
        }
    }
}

private fun clock(seconds: Long): String = "${seconds / 60}:${(seconds % 60).toString().padStart(2, '0')}"

/** A transport control in Ink: a chip, the middle one (play / pause) filled with the filament. */
@Composable
private fun InkMediaButton(title: String, enabled: Boolean, modifier: Modifier, primary: Boolean = false, onClick: () -> Unit) {
    Surface(
        onClick = onClick,
        enabled = enabled,
        shape = RoundedCornerShape(12.dp),
        color = if (primary) Ink.filament else Ink.chip,
        contentColor = if (primary) Ink.paper else Ink.ink,
        modifier = modifier.height(44.dp),
    ) {
        Box(contentAlignment = Alignment.Center) {
            Text(title, style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold,
                 modifier = Modifier.alpha(if (enabled) 1f else 0.4f))
        }
    }
}

/** MD-7: links received from every Mac, each naming its sender - also after it disconnected. */
@Composable
internal fun ReceivedLinksCard(actions: QuickActions) {
    val links by actions.receivedLinks.collectAsState()
    if (links.isEmpty()) return
    Card(shape = RoundedCornerShape(16.dp), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            links.values.forEach { link ->
                Text("Link from ${link.peerName}", style = MaterialTheme.typography.titleMedium)
                Text(link.url, maxLines = 4, color = Ink.muted, style = MaterialTheme.typography.bodySmall)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = { actions.openLink(link.deviceId) }) { Text("Open link") }
                    TextButton(onClick = { actions.dismissLink(link.deviceId) }) { Text("Dismiss") }
                }
            }
        }
    }
}
