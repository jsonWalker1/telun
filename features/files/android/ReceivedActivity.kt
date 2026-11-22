package dev.bridgey.android

import android.app.RecoverableSecurityException
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.util.Size
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.text.DateFormat
import java.util.Calendar
import java.util.Date

/**
 * Received (ux 2026-11-22): every file from a Mac in batches, newest first. A tap opens the file
 * in its app; a long press selects; Share, Save to…, Delete act on the selection. Reached from a
 * batch's notification, the island and Home's "See All". Telun has no viewer of its own.
 */
class ReceivedActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val app = application as BridgeyApplication
        val focus = intent.getStringExtra(EXTRA_FILE)
        setContent { InkTheme { ReceivedScreen(app, focus, onBack = ::finish) } }
    }

    companion object {
        /** A file whose batch is shown first and highlighted (from a notification). */
        const val EXTRA_FILE = "dev.bridgey.android.extra.RECEIVED_FILE"

        fun intent(context: Context, fileUri: String? = null): Intent =
            Intent(context, ReceivedActivity::class.java)
                .apply { fileUri?.let { putExtra(EXTRA_FILE, it) } }
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
    }
}

/** A section shows this many tiles before "Show N more". */
private const val SECTION_TILES = 12

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
private fun ReceivedScreen(app: BridgeyApplication, focus: String?, onBack: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    val files by app.pairing.recentFiles.collectAsState()
    val settings by app.settings.state.collectAsState()
    val batches = remember(files) { RecentFiles.batches(files) }
    val selected = remember { mutableStateListOf<String>() }
    val expanded = remember { mutableStateListOf<String>() }
    var menu by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf<List<RecentFile>?>(null) }
    var confirmInstall by remember { mutableStateOf<RecentFile?>(null) }
    var highlight by remember { mutableStateOf(files.firstOrNull { it.uri == focus }?.batch) }
    /** The folder shown ("Holiday" or "Holiday/Day 1"); null: every batch. A notification about a
     *  sent folder opens it. */
    var openFolder by remember { mutableStateOf(files.firstOrNull { it.uri == focus }?.folder?.substringBefore('/')?.ifEmpty { null }) }
    val grid = rememberLazyGridState()

    fun message(text: String, action: String? = null, onAction: () -> Unit = {}) {
        scope.launch {
            val result = snackbar.showSnackbar(text, action, duration = if (action != null) SnackbarDuration.Long else SnackbarDuration.Short)
            if (result == SnackbarResult.ActionPerformed) onAction()
        }
    }

    // Save to…: one file to a chosen name, several into a chosen folder.
    var saving by remember { mutableStateOf<List<RecentFile>>(emptyList()) }
    val saveOne = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("*/*")) { target ->
        val file = saving.singleOrNull() ?: return@rememberLauncherForActivityResult
        saving = emptyList()
        if (target == null) return@rememberLauncherForActivityResult
        scope.launch {
            val ok = withContext(Dispatchers.IO) { ReceivedFileActions.copy(context, file, target) }
            message(if (ok) "Saved ${file.name}" else "Couldn't save ${file.name}")
        }
    }
    val saveMany = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { tree ->
        val list = saving
        saving = emptyList()
        if (tree == null || list.isEmpty()) return@rememberLauncherForActivityResult
        scope.launch {
            val saved = withContext(Dispatchers.IO) {
                val parent = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
                list.count { file ->
                    runCatching { DocumentsContract.createDocument(context.contentResolver, parent, file.mimeType, file.name) }
                        .getOrNull()?.let { ReceivedFileActions.copy(context, file, it) } == true
                }
            }
            message(if (saved == list.size) "Saved ${list.size} files" else "Saved $saved of ${list.size} files")
        }
    }
    fun save(list: List<RecentFile>) {
        saving = list
        runCatching { if (list.size == 1) saveOne.launch(list[0].name) else saveMany.launch(null) }
            .onFailure { saving = emptyList(); message("No app can save these files") }
    }

    // Delete: Telun's own files go at once; others need the system's confirmation (API 30+).
    var deleting by remember { mutableStateOf<List<RecentFile>>(emptyList()) }
    val confirmSystemDelete = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        if (result.resultCode == android.app.Activity.RESULT_OK) {
            app.pairing.removeRecentFiles(deleting.map { it.uri }.toSet())
            message("Deleted ${deleting.size} files")
        }
        deleting = emptyList()
    }
    fun delete(list: List<RecentFile>) {
        scope.launch {
            val failed = withContext(Dispatchers.IO) {
                list.filter { file ->
                    runCatching { context.contentResolver.delete(Uri.parse(file.uri), null, null) }
                        .let { it.isFailure && it.exceptionOrNull() is SecurityException }
                }
            }
            val done = list - failed.toSet()
            app.pairing.removeRecentFiles(done.map { it.uri }.toSet())
            selected.clear()
            if (failed.isNotEmpty() && Build.VERSION.SDK_INT >= 30) {
                deleting = failed
                val request = MediaStore.createDeleteRequest(context.contentResolver, failed.map { Uri.parse(it.uri) })
                confirmSystemDelete.launch(IntentSenderRequest.Builder(request.intentSender).build())
            } else {
                message(if (failed.isEmpty()) "Deleted ${done.size} files" else "Couldn't delete ${failed.size} files")
            }
        }
    }

    fun open(file: RecentFile, confirmed: Boolean = false) {
        val hadDefault = ReceivedFileActions.hasDefault(context, file)
        when (ReceivedFileActions.open(context, file, settings.openDocumentsInGoogleApps, confirmed)) {
            ReceivedFileActions.Opened.GONE ->
                message("${file.name} is no longer on this phone", "Remove from List") { app.pairing.removeRecentFiles(setOf(file.uri)) }
            ReceivedFileActions.Opened.NO_APP -> message("No app can open ${file.name}", "Save to…") { save(listOf(file)) }
            ReceivedFileActions.Opened.NEEDS_CONFIRM -> confirmInstall = file
            ReceivedFileActions.Opened.OPENED -> {
                // The picker appeared for a document Google's apps can open: offer them once.
                if (!hadDefault && !settings.openDocumentsInGoogleApps && !app.settings.googleAppsOffered &&
                    ReceivedFileActions.googleApp(context, file) != null) {
                    app.settings.googleAppsOffered = true
                    message("Always open documents in Google apps?", "Turn On") { app.settings.setOpenDocumentsInGoogleApps(true) }
                }
            }
        }
    }

    // Files deleted outside Telun leave the list when the screen opens.
    LaunchedEffect(Unit) {
        val missing = withContext(Dispatchers.IO) { files.filterNot { ReceivedFileActions.exists(context, it) }.map { it.uri }.toSet() }
        if (missing.isNotEmpty()) app.pairing.removeRecentFiles(missing)
    }
    // From a notification: its batch first in view, its header lit for a moment.
    LaunchedEffect(highlight) {
        val batch = highlight ?: return@LaunchedEffect
        var index = 0
        for (b in batches) {
            if (b.id == batch) break
            index += 1 + minOf(b.files.size, SECTION_TILES) + if (b.files.size > SECTION_TILES) 1 else 0
        }
        grid.scrollToItem(index)
        delay(1_000)
        highlight = null
    }

    val selecting = selected.isNotEmpty()
    val selectedFiles = files.filter { it.uri in selected }
    val FileTileFor: @Composable (RecentFile, Int, Int) -> Unit = { file, index, count ->
        val isSelected = file.uri in selected
        Tile(
            file = file,
            index = index,
            count = count,
            selected = isSelected,
            selecting = selecting,
            onClick = { if (selecting) { if (isSelected) selected.remove(file.uri) else selected.add(file.uri) } else open(file) },
            onLongClick = { if (!isSelected) selected.add(file.uri) },
            actions = listOf(
                CustomAccessibilityAction("Open with…") { ReceivedFileActions.openWith(context, file); true },
                CustomAccessibilityAction("Share") { ReceivedFileActions.share(context, listOf(file)); true },
                CustomAccessibilityAction("Save to…") { save(listOf(file)); true },
                CustomAccessibilityAction("Delete") { confirmDelete = listOf(file); true },
            ),
        )
    }
    // Back from a folder goes up a level, then out of folders.
    androidx.activity.compose.BackHandler(enabled = openFolder != null && !selecting) {
        openFolder = openFolder?.substringBeforeLast('/', "")?.ifEmpty { null }
    }
    Scaffold(
        containerColor = Ink.paper,
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            TopAppBar(
                colors = TopAppBarDefaults.topAppBarColors(containerColor = Ink.paper, titleContentColor = Ink.ink),
                title = {
                    Text(if (selecting) "${selected.size} selected" else openFolder?.substringAfterLast('/') ?: "Received",
                         fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                },
                navigationIcon = {
                    IconButton(onClick = {
                        when {
                            selecting -> selected.clear()
                            openFolder != null -> openFolder = openFolder?.substringBeforeLast('/', "")?.ifEmpty { null }
                            else -> onBack()
                        }
                    }) {
                        Icon(if (selecting) Icons.Filled.Close else Icons.AutoMirrored.Filled.ArrowBack,
                             contentDescription = if (selecting) "Cancel selection" else "Back", tint = Ink.ink)
                    }
                },
                actions = {
                    if (selecting && selectedFiles.size == 1) {
                        TextButton(onClick = { ReceivedFileActions.openWith(context, selectedFiles[0]) }) { Text("Open with…", color = Ink.ink) }
                    }
                    if (!selecting) Box {
                        IconButton(onClick = { menu = true }) { Icon(Icons.Filled.MoreVert, contentDescription = "More", tint = Ink.ink) }
                        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }, containerColor = Ink.panel) {
                            DropdownMenuItem(text = { Text("Show in Files") }, onClick = { menu = false; ReceivedFileActions.showInFiles(context, openFolder) })
                            DropdownMenuItem(text = { Text("Clear list") }, onClick = { menu = false; app.pairing.removeRecentFiles(null) })
                        }
                    }
                },
            )
        },
        bottomBar = {
            if (selecting) {
                Row(
                    Modifier.fillMaxWidth().background(Ink.panel).navigationBarsPadding().padding(vertical = 6.dp),
                    horizontalArrangement = Arrangement.SpaceEvenly,
                ) {
                    TextButton(onClick = { ReceivedFileActions.share(context, selectedFiles) }) { Text("Share", color = Ink.ink) }
                    TextButton(onClick = { save(selectedFiles) }) { Text("Save to…", color = Ink.ink) }
                    TextButton(onClick = { confirmDelete = selectedFiles }) { Text("Delete", color = Color(Ink.ERROR)) }
                }
            }
        },
    ) { padding ->
        if (batches.isEmpty()) {
            Column(Modifier.fillMaxSize().padding(padding).padding(32.dp), verticalArrangement = Arrangement.Center,
                   horizontalAlignment = Alignment.CenterHorizontally) {
                Text("No files yet", color = Ink.ink, fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.size(6.dp))
                Text("Files you send from your Mac appear here.", color = Ink.muted)
            }
            return@Scaffold
        }
        // A sent folder arrives as a folder (user 2026-11-22): one tile; inside, its subfolders and files.
        val folderPath = openFolder
        val folderFiles = folderPath?.let { path -> files.filter { it.folder == path || it.folder.startsWith("$path/") } }.orEmpty()
        LazyVerticalGrid(
            columns = GridCells.Adaptive(104.dp),
            state = grid,
            contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = padding.calculateTopPadding(), bottom = padding.calculateBottomPadding() + 12.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (folderPath != null) {
                val subfolders = folderFiles.map { it.folder }.filter { it.startsWith("$folderPath/") }
                    .map { "$folderPath/" + it.removePrefix("$folderPath/").substringBefore('/') }.distinct().sorted()
                val here = folderFiles.filter { it.folder == folderPath }
                items(subfolders, key = { "f:$it" }) { path ->
                    val inside = folderFiles.filter { it.folder == path || it.folder.startsWith("$path/") }
                    FolderTile(path.substringAfterLast('/'), inside.size, inside.all { it.uri in selected } && selecting,
                               onClick = { if (selecting) toggleAll(selected, inside) else openFolder = path },
                               onLongClick = { toggleAll(selected, inside) })
                }
                items(here, key = { it.uri }) { file -> FileTileFor(file, here.indexOf(file), here.size) }
                return@LazyVerticalGrid
            }
            batches.forEach { batch ->
                item(key = "h:${batch.id}", span = { GridItemSpan(maxLineSpan) }) {
                    val lit = highlight == batch.id
                    Row(
                        Modifier.fillMaxWidth().padding(top = 10.dp)
                            .background(if (lit) Ink.chip else Color.Transparent, RoundedCornerShape(10.dp))
                            .padding(horizontal = 8.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(header(context, batch), color = Ink.muted, fontSize = 13.sp, modifier = Modifier.weight(1f),
                             maxLines = 1, overflow = TextOverflow.Ellipsis)
                        TextButton(onClick = { toggleAll(selected, batch.files) }) {
                            Text(if (selected.containsAll(batch.files.map { it.uri })) "Deselect" else "Select", color = Ink.filament)
                        }
                    }
                }
                if (batch.folder.isNotEmpty()) {
                    item(key = "f:${batch.id}") {
                        FolderTile(batch.folder, batch.files.size, batch.files.all { it.uri in selected } && selecting,
                                   onClick = { if (selecting) toggleAll(selected, batch.files) else openFolder = batch.folder },
                                   onLongClick = { toggleAll(selected, batch.files) })
                    }
                    return@forEach
                }
                val open = batch.id in expanded
                val shown = if (open) batch.files else batch.files.take(SECTION_TILES)
                items(shown, key = { it.uri }) { file -> FileTileFor(file, batch.files.indexOf(file), batch.files.size) }
                if (!open && batch.files.size > SECTION_TILES) {
                    item(key = "m:${batch.id}", span = { GridItemSpan(maxLineSpan) }) {
                        TextButton(onClick = { expanded.add(batch.id) }) {
                            Text("Show ${batch.files.size - SECTION_TILES} more", color = Ink.filament)
                        }
                    }
                }
            }
        }
    }

    confirmDelete?.let { list ->
        AlertDialog(
            onDismissRequest = { confirmDelete = null },
            containerColor = Ink.panel,
            title = { Text(if (list.size == 1) "Delete ${list[0].name}?" else "Delete ${list.size} files?") },
            text = { Text("They'll be removed from this phone. Files on your Mac aren't affected.") },
            confirmButton = { TextButton(onClick = { confirmDelete = null; delete(list) }) { Text("Delete", color = Color(Ink.ERROR)) } },
            dismissButton = { TextButton(onClick = { confirmDelete = null }) { Text("Cancel") } },
        )
    }
    confirmInstall?.let { file ->
        AlertDialog(
            onDismissRequest = { confirmInstall = null },
            containerColor = Ink.panel,
            title = { Text("Install app?") },
            text = { Text("Installing apps from files can harm your phone. Only install apps you trust.") },
            confirmButton = { TextButton(onClick = { confirmInstall = null; open(file, confirmed = true) }) { Text("Install") } },
            dismissButton = { TextButton(onClick = { confirmInstall = null }) { Text("Cancel") } },
        )
    }
}

/** "MacBook Pro · Today 14:32 · 7 files". */
private fun header(context: Context, batch: RecentBatch): String {
    val at = Date(batch.startMillis)
    val clock = android.text.format.DateFormat.getTimeFormat(context).format(at)
    val today = Calendar.getInstance()
    val then = Calendar.getInstance().apply { time = at }
    val day = when {
        today.get(Calendar.YEAR) == then.get(Calendar.YEAR) && today.get(Calendar.DAY_OF_YEAR) == then.get(Calendar.DAY_OF_YEAR) -> "Today"
        today.get(Calendar.YEAR) == then.get(Calendar.YEAR) && today.get(Calendar.DAY_OF_YEAR) - 1 == then.get(Calendar.DAY_OF_YEAR) -> "Yesterday"
        else -> DateFormat.getDateInstance(DateFormat.MEDIUM).format(at)
    }
    val count = if (batch.files.size == 1) "1 file" else "${batch.files.size} files"
    // A folder send is titled with the folder ("Holiday · MacBook Pro · Today 14:32 · 12 files").
    return listOfNotNull(batch.folder.ifEmpty { null }, batch.from, "$day $clock", count).joinToString(" · ")
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Tile(
    file: RecentFile,
    index: Int,
    count: Int,
    selected: Boolean,
    selecting: Boolean,
    onClick: () -> Unit,
    onLongClick: () -> Unit,
    actions: List<CustomAccessibilityAction>,
) {
    val context = LocalContext.current
    val bitmap by produceState<Bitmap?>(null, file.uri) {
        value = withContext(Dispatchers.IO) {
            if (Build.VERSION.SDK_INT < 29) null
            else runCatching { context.contentResolver.loadThumbnail(Uri.parse(file.uri), Size(256, 256), null) }.getOrNull()
        }
    }
    Column(
        Modifier
            .clip(RoundedCornerShape(10.dp))
            .combinedClickable(onClick = onClick, onLongClick = onLongClick, onLongClickLabel = "Select")
            .semantics(mergeDescendants = true) {
                contentDescription = "${file.name}, ${index + 1} of $count, from ${file.from}"
                if (selecting) { this.selected = selected; stateDescription = if (selected) "selected" else "not selected" }
                customActions = actions
            },
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Box(Modifier.fillMaxWidth().aspectRatio(1f)) {
            val image = bitmap
            if (image != null) {
                Image(image.asImageBitmap(), contentDescription = null, contentScale = ContentScale.Crop,
                      modifier = Modifier.fillMaxSize().clip(RoundedCornerShape(10.dp)))
            } else {
                Box(Modifier.fillMaxSize().background(Ink.chip, RoundedCornerShape(10.dp)), contentAlignment = Alignment.Center) {
                    Text(extension(file.name), color = Ink.muted, fontWeight = FontWeight.Bold, fontSize = 15.sp)
                }
            }
            if (selected) Box(Modifier.fillMaxSize().border(3.dp, Ink.filament, RoundedCornerShape(10.dp)))
            if (selecting) {
                Box(
                    Modifier.align(Alignment.TopEnd).padding(6.dp).size(20.dp)
                        .background(if (selected) Ink.filament else Color.Black.copy(alpha = 0.35f), CircleShape)
                        .border(2.dp, if (selected) Ink.filament else Color.White, CircleShape),
                    contentAlignment = Alignment.Center,
                ) { if (selected) Text("✓", color = Ink.paper, fontSize = 12.sp, fontWeight = FontWeight.Bold) }
            }
        }
        // Photos and videos speak for themselves; other files need their name.
        if (bitmap == null) {
            Text(file.name, color = Ink.ink, fontSize = 11.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
}

private fun toggleAll(selected: MutableList<String>, files: List<RecentFile>) {
    val ids = files.map { it.uri }
    if (selected.containsAll(ids)) selected.removeAll(ids) else selected.addAll(ids.filterNot { it in selected })
}

/** A received folder: a folder glyph, its name and how many files are inside. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FolderTile(name: String, count: Int, selected: Boolean, onClick: () -> Unit, onLongClick: () -> Unit) {
    Column(
        Modifier
            .clip(RoundedCornerShape(10.dp))
            .combinedClickable(onClick = onClick, onLongClick = onLongClick, onLongClickLabel = "Select")
            .semantics(mergeDescendants = true) { contentDescription = "Folder $name, ${if (count == 1) "1 file" else "$count files"}" },
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Box(
            Modifier.fillMaxWidth().aspectRatio(1f).background(Ink.chip, RoundedCornerShape(10.dp))
                .then(if (selected) Modifier.border(3.dp, Ink.filament, RoundedCornerShape(10.dp)) else Modifier),
            contentAlignment = Alignment.Center,
        ) {
            androidx.compose.foundation.Canvas(Modifier.size(width = 44.dp, height = 34.dp)) {
                val tab = androidx.compose.ui.geometry.Size(size.width * 0.42f, size.height * 0.2f)
                drawRoundRect(Ink.muted, size = tab, cornerRadius = androidx.compose.ui.geometry.CornerRadius(4f, 4f))
                drawRoundRect(Ink.muted, topLeft = androidx.compose.ui.geometry.Offset(0f, size.height * 0.14f),
                              size = androidx.compose.ui.geometry.Size(size.width, size.height * 0.86f),
                              cornerRadius = androidx.compose.ui.geometry.CornerRadius(8f, 8f))
            }
        }
        Text(name, color = Ink.ink, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(if (count == 1) "1 file" else "$count files", color = Ink.muted, fontSize = 11.sp)
    }
}
