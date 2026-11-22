package dev.bridgey.android

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.util.Size
import android.content.ClipData
import android.view.View
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.draganddrop.dragAndDropSource
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitLongPressOrCancellation
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.draganddrop.DragAndDropTransferData
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import kotlinx.coroutines.launch
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
 * thumbnail and the name, no card. Tap opens it; long-press: Open, Share…, Save to…, Remove from
 * List; long-press and move drags the file into another app (split screen, DeX). "Clear list"
 * empties the list; the files stay in Download/Telun.
 */

/** Short messages for the screen's snackbar (ux 2026-11-21: snackbars, not toasts). */
val LocalMessages = compositionLocalOf<(String) -> Unit> { {} }
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun RecentFilesSection(files: List<RecentFile>, onRemove: (Set<String>?) -> Unit) {
    val context = LocalContext.current
    val message = LocalMessages.current
    val scope = rememberCoroutineScope()
    var saving by remember { mutableStateOf<RecentFile?>(null) }
    val saveTo = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("*/*")) { target ->
        val file = saving ?: return@rememberLauncherForActivityResult
        saving = null
        if (target == null) return@rememberLauncherForActivityResult
        scope.launch {
            val ok = withContext(Dispatchers.IO) {
                runCatching {
                    context.contentResolver.openInputStream(Uri.parse(file.uri))!!.use { input ->
                        context.contentResolver.openOutputStream(target)!!.use { input.copyTo(it) }
                    }
                }.isSuccess
            }
            message(if (ok) "Saved ${file.name}" else "Couldn't save ${file.name}")
        }
    }
    fun save(file: RecentFile) {
        saving = file
        runCatching { saveTo.launch(file.name) }.onFailure { saving = null; message("No app can save ${file.name}") }
    }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text("Recently Received", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.weight(1f))
            TextButton(onClick = { onRemove(null) }) { Text("Clear list", color = Ink.muted) }
            TextButton(onClick = { context.startActivity(ReceivedActivity.intent(context)) }) { Text("See All", color = Ink.filament) }
        }
        // A sent folder is one tile (user 2026-11-22); the newest plain files after it.
        val folders = files.filter { it.folder.isNotEmpty() }.groupBy { it.batch }.values.toList()
        val plain = files.filter { it.folder.isEmpty() }.take(RecentFiles.HOME_LIMIT)
        LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            items(folders, key = { "folder:" + it.first().batch }) { batch ->
                val name = batch.first().folder.substringBefore('/')
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    modifier = Modifier
                        .width(88.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .clickable(onClickLabel = "Open folder $name") { context.startActivity(ReceivedActivity.intent(context, batch.first().uri)) }
                        .padding(6.dp)
                        .semantics(mergeDescendants = true) { contentDescription = "Folder $name, ${batch.size} files, from ${batch.first().from}" },
                ) {
                    Box(Modifier.size(56.dp).clip(RoundedCornerShape(8.dp)).background(Ink.chip), contentAlignment = Alignment.Center) {
                        Text("${batch.size}", style = MaterialTheme.typography.labelMedium, color = Ink.muted, fontWeight = FontWeight.SemiBold)
                    }
                    Spacer(Modifier.size(4.dp))
                    Text(name, style = MaterialTheme.typography.labelSmall, maxLines = 2, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center)
                }
            }
            items(plain, key = { it.uri }) { file ->
                var menu by remember { mutableStateOf(false) }
                Box {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        modifier = Modifier
                            .width(88.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .dragAndDropSource {
                                // Tap opens; a long press shows the menu, or drags the file out once it moves.
                                awaitEachGesture {
                                    val down = awaitFirstDown()
                                    val long = awaitLongPressOrCancellation(down.id)
                                    if (long == null) {
                                        val up = currentEvent.changes.firstOrNull { it.id == down.id }
                                        if (up != null && !up.pressed && !up.isConsumed) open(context, file, message) { onRemove(setOf(file.uri)) }
                                        return@awaitEachGesture
                                    }
                                    val slop = viewConfiguration.touchSlop
                                    while (true) {
                                        val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
                                        if (!change.pressed) { menu = true; break }
                                        if ((change.position - long.position).getDistance() > slop) {
                                            startTransfer(dragData(context, file))
                                            break
                                        }
                                    }
                                }
                            }
                            .padding(6.dp)
                            .semantics(mergeDescendants = true) {
                                contentDescription = "${file.name}, from ${file.from}"
                                onClick(label = "Open") { open(context, file, message) { onRemove(setOf(file.uri)) }; true }
                                customActions = listOf(
                                    CustomAccessibilityAction("Share") { share(context, file); true },
                                    CustomAccessibilityAction("Save to…") { save(file); true },
                                    CustomAccessibilityAction("Remove from List") { onRemove(setOf(file.uri)); true },
                                )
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
                        DropdownMenuItem(text = { Text("Open") }, onClick = { menu = false; open(context, file, message) { onRemove(setOf(file.uri)) } })
                        DropdownMenuItem(text = { Text("Open with…") }, onClick = { menu = false; ReceivedFileActions.openWith(context, file) })
                        DropdownMenuItem(text = { Text("Share") }, onClick = { menu = false; share(context, file) })
                        DropdownMenuItem(text = { Text("Save to…") }, onClick = { menu = false; save(file) })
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

/** The file for another app: a global drag that lets the receiver read it (split screen, DeX). */
@OptIn(ExperimentalFoundationApi::class)
private fun dragData(context: Context, file: RecentFile) = DragAndDropTransferData(
    clipData = ClipData.newUri(context.contentResolver, file.name, Uri.parse(file.uri)),
    flags = View.DRAG_FLAG_GLOBAL or View.DRAG_FLAG_GLOBAL_URI_READ,
)

private fun open(context: Context, file: RecentFile, message: (String) -> Unit, onGone: () -> Unit) {
    val googleApps = (context.applicationContext as BridgeyApplication).settings.state.value.openDocumentsInGoogleApps
    when (ReceivedFileActions.open(context, file, googleApps)) {
        // A file deleted or moved since: say so and take it off the list.
        ReceivedFileActions.Opened.GONE -> { message("${file.name} is no longer on this phone"); onGone() }
        ReceivedFileActions.Opened.NO_APP -> message("No app can open ${file.name}")
        // An app to install: Received asks first.
        ReceivedFileActions.Opened.NEEDS_CONFIRM -> context.startActivity(ReceivedActivity.intent(context, file.uri))
        ReceivedFileActions.Opened.OPENED -> Unit
    }
}

private fun share(context: Context, file: RecentFile) {
    val send = Intent(Intent.ACTION_SEND).setType(file.mimeType)
        .putExtra(Intent.EXTRA_STREAM, Uri.parse(file.uri))
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    context.startActivity(Intent.createChooser(send, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}
