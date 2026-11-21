package dev.bridgey.android

import android.app.Activity
import android.net.Uri
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.draganddrop.dragAndDropTarget
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draganddrop.DragAndDropEvent
import androidx.compose.ui.draganddrop.DragAndDropTarget
import androidx.compose.ui.draganddrop.mimeTypes
import androidx.compose.ui.draganddrop.toAndroidDragEvent
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

/**
 * Home takes files dragged in from another app (split screen, DeX; ux 2026-11-21) and sends them to
 * [targetName]'s Mac via [onDrop]. While a file is over it: "Drop to send to MacBook Pro".
 * No Mac to send to ([targetName] null): not a drop target at all.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun FileDropBox(targetName: String?, onDrop: (List<Uri>) -> Unit, modifier: Modifier = Modifier, content: @Composable BoxScope.() -> Unit) {
    val activity = LocalContext.current as? Activity
    var over by remember { mutableStateOf(false) }
    val target = remember(targetName, onDrop) {
        object : DragAndDropTarget {
            override fun onEntered(event: DragAndDropEvent) { over = true }
            override fun onExited(event: DragAndDropEvent) { over = false }
            override fun onEnded(event: DragAndDropEvent) { over = false }
            override fun onDrop(event: DragAndDropEvent): Boolean {
                over = false
                val drag = event.toAndroidDragEvent()
                // Another app's content: read access for this drop (kept until this activity goes).
                activity?.requestDragAndDropPermissions(drag)
                val clip = drag.clipData ?: return false
                val uris = (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
                if (uris.isEmpty()) return false
                onDrop(uris)
                return true
            }
        }
    }
    val dropModifier = if (targetName == null) Modifier else Modifier.dragAndDropTarget(
        shouldStartDragAndDrop = { event -> event.mimeTypes().isNotEmpty() && event.toAndroidDragEvent().clipDescription?.let { d ->
            (0 until d.mimeTypeCount).none { d.getMimeType(it).startsWith("text/") }
        } != false },
        target = target,
    )
    Box(modifier.then(dropModifier)) {
        content()
        if (over && targetName != null) {
            Box(
                Modifier.fillMaxSize().padding(8.dp)
                    .background(Ink.panel.copy(alpha = 0.92f), RoundedCornerShape(24.dp))
                    .border(2.dp, Ink.filament, RoundedCornerShape(24.dp)),
                contentAlignment = Alignment.Center,
            ) {
                Text("Drop to send to $targetName", style = MaterialTheme.typography.titleMedium,
                     fontWeight = FontWeight.SemiBold, color = Ink.ink)
            }
        }
    }
}
