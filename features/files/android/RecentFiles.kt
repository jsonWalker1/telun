package dev.bridgey.android

import android.content.SharedPreferences
import org.json.JSONArray
import org.json.JSONObject

/**
 * Home's "Recently Received" (the Mac's twin): the last files that came from a Mac, newest first,
 * to open or share on. The files stay in Download/Telun; this is only the list.
 */
data class RecentFile(
    val uri: String,
    val name: String,
    val mimeType: String,
    val from: String,
    val atMillis: Long,
    /** Files from one Mac that arrive together share a batch (ux 2026-11-22: the Received screen). */
    val batch: String = "",
    /** The file's folder on this phone for a folder send ("Holiday (2)/Day 1"), else empty. */
    val folder: String = "",
)

/** One batch, newest file first. */
data class RecentBatch(val id: String, val files: List<RecentFile>) {
    val from: String get() = files.first().from
    /** The folder a folder send came as ("Holiday (2)"), else empty. */
    val folder: String get() = files.first().folder.substringBefore('/')
    val startMillis: Long get() = files.minOf { it.atMillis }
}

object RecentFiles {
    /** Kept for the Received screen; Home shows the newest [HOME_LIMIT]. */
    const val LIMIT = 200
    const val HOME_LIMIT = 8
    /** A Mac's next file within this joins its batch, as on the Mac. */
    const val BATCH_WINDOW_MS = 10_000L

    /** [continuing]: the Mac's previous file finished while more of its files were still coming. */
    fun adding(file: RecentFile, to: List<RecentFile>, continuing: Boolean = false): List<RecentFile> {
        val rest = to.filter { it.uri != file.uri }
        val last = rest.firstOrNull { it.from == file.from }
        // A folder send names its own batch.
        val batch = if (file.batch.isNotEmpty() && file.folder.isNotEmpty()) file.batch
        else if (last != null && last.batch.isNotEmpty() && file.atMillis >= last.atMillis &&
            (continuing || file.atMillis - last.atMillis <= BATCH_WINDOW_MS)) last.batch
        else file.batch.ifEmpty { java.util.UUID.randomUUID().toString() }
        val kept = (listOf(file.copy(batch = batch)) + rest).toMutableList()
        // Over the limit the oldest whole batch goes, never part of one while another remains.
        while (kept.size > LIMIT && kept.any { it.batch != kept.last().batch }) {
            val oldest = kept.last().batch
            kept.removeAll { it.batch == oldest }
        }
        return kept.take(LIMIT)
    }

    /** Batches, newest first by when they started. */
    fun batches(files: List<RecentFile>): List<RecentBatch> =
        files.groupBy { it.batch.ifEmpty { it.uri } }.map { (id, list) -> RecentBatch(id, list) }
            .sortedByDescending { it.startMillis }

    fun removing(uris: Set<String>?, from: List<RecentFile>): List<RecentFile> =
        if (uris == null) emptyList() else from.filter { it.uri !in uris }

    fun encode(files: List<RecentFile>): String = JSONArray(files.map {
        JSONObject().put("uri", it.uri).put("name", it.name).put("mime", it.mimeType).put("from", it.from).put("at", it.atMillis)
            .put("batch", it.batch).put("folder", it.folder)
    }).toString()

    fun decode(json: String?): List<RecentFile> = runCatching {
        val array = JSONArray(json ?: return emptyList())
        (0 until array.length()).map { i ->
            val o = array.getJSONObject(i)
            RecentFile(o.getString("uri"), o.getString("name"), o.optString("mime", "application/octet-stream"),
                       o.optString("from"), o.optLong("at"), o.optString("batch"), o.optString("folder"))
        }.filter { it.uri.startsWith("content://") }.take(LIMIT)
    }.getOrDefault(emptyList())

    /** Persisted list (UI convenience only: names and content URIs of files this app saved). */
    class Store(private val preferences: SharedPreferences) {
        fun load(): List<RecentFile> = decode(preferences.getString(KEY, null))
        fun save(files: List<RecentFile>) { preferences.edit().putString(KEY, encode(files)).apply() }
        private companion object { const val KEY = "recent_files.v1" }
    }
}
