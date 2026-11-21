package dev.bridgey.android

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.util.Size
import android.widget.Toast
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Home's Recently Received (the Mac's twin, ux 2026-11-20): files from Macs as plain tiles, a
 * thumbnail and the name, no card. Tap opens it; long-press: Share…, Remove from List. "Clear"
 * empties the list; the files stay in Download/Telun.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun RecentFilesSection(files: List<RecentFile>, onRemove: (Set<String>?) -> Unit) {
    val context = LocalContext.current
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text("Recently Received", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.weight(1f))
            TextButton(onClick = { onRemove(null) }) { Text("Clear", color = Ink.muted) }
        }
        LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            items(files, key = { it.uri }) { file ->
                var menu by remember { mutableStateOf(false) }
                Box {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        modifier = Modifier
                            .width(88.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .combinedClickable(onClick = { open(context, file) { onRemove(setOf(file.uri)) } }, onLongClick = { menu = true })
                            .padding(6.dp)
                            .semantics(mergeDescendants = true) {
                                contentDescription = "${file.name}, from ${file.from}"
                                onClick(label = "Open") { open(context, file) { onRemove(setOf(file.uri)) }; true }
                            },
                    ) {
                        Thumbnail(file)
                        Spacer(Modifier.size(4.dp))
                        Text(
                            file.name,
                            style = MaterialTheme.typography.labelSmall,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            textAlign = TextAlign.Center,
                        )
                    }
                    DropdownMenu(expanded = menu, onDismissRequest = { menu = false }, containerColor = Ink.panel) {
                        DropdownMenuItem(text = { Text("Open") }, onClick = { menu = false; open(context, file) { onRemove(setOf(file.uri)) } })
                        DropdownMenuItem(text = { Text("Share…") }, onClick = { menu = false; share(context, file) })
                        DropdownMenuItem(text = { Text("Remove from List") }, onClick = { menu = false; onRemove(setOf(file.uri)) })
                    }
                }
            }
        }
    }
}

@Composable
private fun Thumbnail(file: RecentFile) {
    val context = LocalContext.current
    val bitmap by produceState<Bitmap?>(null, file.uri) {
        value = withContext(Dispatchers.IO) {
            if (Build.VERSION.SDK_INT < 29) null
            else runCatching { context.contentResolver.loadThumbnail(Uri.parse(file.uri), Size(168, 168), null) }.getOrNull()
        }
    }
    val image = bitmap
    if (image != null) {
        Image(image.asImageBitmap(), contentDescription = null, contentScale = ContentScale.Crop,
              modifier = Modifier.size(56.dp).clip(RoundedCornerShape(8.dp)))
    } else {
        Box(Modifier.size(56.dp).clip(RoundedCornerShape(8.dp)).background(Ink.chip), contentAlignment = Alignment.Center) {
            Text(extension(file.name), style = MaterialTheme.typography.labelMedium, color = Ink.muted, fontWeight = FontWeight.SemiBold)
        }
    }
}

internal fun extension(name: String): String =
    name.substringAfterLast('.', "").take(4).uppercase().ifEmpty { "FILE" }

private fun open(context: Context, file: RecentFile, onGone: () -> Unit) {
    val uri = Uri.parse(file.uri)
    // A file deleted or moved since: say so and take it off the list.
    if (runCatching { context.contentResolver.openFileDescriptor(uri, "r")?.close() }.isFailure) {
        Toast.makeText(context, "${file.name} is no longer on this phone", Toast.LENGTH_SHORT).show()
        onGone()
        return
    }
    val intent = Intent(Intent.ACTION_VIEW).setDataAndType(uri, file.mimeType)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
    try {
        context.startActivity(intent)
    } catch (_: ActivityNotFoundException) {
        Toast.makeText(context, "No app can open ${file.name}", Toast.LENGTH_SHORT).show()
    }
}

private fun share(context: Context, file: RecentFile) {
    val send = Intent(Intent.ACTION_SEND).setType(file.mimeType)
        .putExtra(Intent.EXTRA_STREAM, Uri.parse(file.uri))
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    context.startActivity(Intent.createChooser(send, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}
