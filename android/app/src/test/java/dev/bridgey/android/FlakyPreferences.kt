package dev.bridgey.android

import android.content.SharedPreferences

/**
 * Like the real SharedPreferences: commit() changes the in-memory values first, then reports whether the
 * disk write worked. [failCommits] makes every commit report a failed write; [onCommit] runs inside the
 * commit, after the values changed (a test hook to hold a writer while it is inside its storage call).
 */
internal class FlakyPreferences(private val backing: InMemoryPreferences = InMemoryPreferences()) : SharedPreferences by backing {
    @Volatile var failCommits = false
    @Volatile var onCommit: (() -> Unit)? = null

    override fun edit(): SharedPreferences.Editor = FlakyEditor(backing.edit())

    /** Chained put/remove calls must stay on this editor, so that the commit() below is the one called. */
    private inner class FlakyEditor(private val delegate: SharedPreferences.Editor) : SharedPreferences.Editor {
        override fun putString(key: String, value: String?) = apply { delegate.putString(key, value) }
        override fun putStringSet(key: String, values: MutableSet<String>?) = apply { delegate.putStringSet(key, values) }
        override fun putInt(key: String, value: Int) = apply { delegate.putInt(key, value) }
        override fun putLong(key: String, value: Long) = apply { delegate.putLong(key, value) }
        override fun putFloat(key: String, value: Float) = apply { delegate.putFloat(key, value) }
        override fun putBoolean(key: String, value: Boolean) = apply { delegate.putBoolean(key, value) }
        override fun remove(key: String) = apply { delegate.remove(key) }
        override fun clear() = apply { delegate.clear() }
        override fun apply() = delegate.apply()
        override fun commit(): Boolean {
            val fails = failCommits // read before the hook, so a hook can change the result of the next commit only
            delegate.commit()
            onCommit?.invoke()
            return !fails
        }
    }
}
