package dev.bridgey.android

/**
 * A received file's folder path from a Mac's folder send ("Holiday/Day 1"). It comes from the
 * peer, so it is checked before it names anything on this phone: plain names only, no "." or
 * "..", no separators or control characters, bounded depth and length. Anything else and the
 * file is saved directly in Download/Telun, never somewhere else.
 */
object FolderPaths {
    const val MAX_DEPTH = 8
    const val MAX_NAME = 100
    const val MAX_TOTAL = 240

    fun safe(raw: String?): List<String>? {
        if (raw.isNullOrBlank() || raw.length > MAX_TOTAL) return null
        val parts = raw.split('/')
        if (parts.size > MAX_DEPTH) return null
        val bad = parts.any { part ->
            part.isBlank() || part != part.trim() || part == "." || part == ".." || part.startsWith(".") ||
                part.length > MAX_NAME || part.any { it < ' ' || it == '\\' || it == ':' || it == '\u007f' }
        }
        return if (bad) null else parts
    }

    /** "Holiday", then "Holiday (2)", "Holiday (3)"… while [taken] says the name is in use. */
    fun unique(top: String, taken: (String) -> Boolean): String {
        if (!taken(top)) return top
        for (n in 2..99) "$top ($n)".let { if (!taken(it)) return it }
        return "$top (${System.currentTimeMillis()})"
    }
}
