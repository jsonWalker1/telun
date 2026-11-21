package dev.bridgey.android

import android.content.SharedPreferences
import org.json.JSONArray
import org.json.JSONObject

/**
 * Home's "Recently Received" (the Mac's twin): the last files that came from a Mac, newest first,
 * to open or share on. The files stay in Download/Telun; this is only the list.
 */
data class RecentFile(val uri: String, val name: String, val mimeType: String, val from: String, val atMillis: Long)

object RecentFiles {
    const val LIMIT = 8

    fun adding(file: RecentFile, to: List<RecentFile>): List<RecentFile> =
        (listOf(file) + to.filter { it.uri != file.uri }).take(LIMIT)

    fun removing(uris: Set<String>?, from: List<RecentFile>): List<RecentFile> =
        if (uris == null) emptyList() else from.filter { it.uri !in uris }

    fun encode(files: List<RecentFile>): String = JSONArray(files.map {
        JSONObject().put("uri", it.uri).put("name", it.name).put("mime", it.mimeType).put("from", it.from).put("at", it.atMillis)
    }).toString()

    fun decode(json: String?): List<RecentFile> = runCatching {
        val array = JSONArray(json ?: return emptyList())
        (0 until array.length()).map { i ->
            val o = array.getJSONObject(i)
            RecentFile(o.getString("uri"), o.getString("name"), o.optString("mime", "application/octet-stream"),
                       o.optString("from"), o.optLong("at"))
        }.filter { it.uri.startsWith("content://") }.take(LIMIT)
    }.getOrDefault(emptyList())

    /** Persisted list (UI convenience only: names and content URIs of files this app saved). */
    class Store(private val preferences: SharedPreferences) {
        fun load(): List<RecentFile> = decode(preferences.getString(KEY, null))
        fun save(files: List<RecentFile>) { preferences.edit().putString(KEY, encode(files)).apply() }
        private companion object { const val KEY = "recent_files.v1" }
    }
}
