package dev.bridgey.android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import java.security.KeyStore

/**
 * DEBUG-ONLY hardware test hook for identity recovery: deletes this phone's identity key from Android
 * Keystore and ends the process, as a lost Keystore alias would leave it. Started from adb only (the
 * receiver requires DUMP, held by the shell). A release build has no such receiver.
 *
 *   adb shell am broadcast -a dev.bridgey.identity.TEST_DELETE_KEY -n dev.bridgey.android/.IdentityTestReceiver
 */
class IdentityTestReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION) return
        // Same alias as AndroidKeystoreIdentityKey.
        KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry("bridgey.identity.p256.v1")
        android.util.Log.w("Bridgey", "IDENTITY test hook: identity key deleted; ending the process")
        android.os.Process.killProcess(android.os.Process.myPid())
    }

    private companion object {
        const val ACTION = "dev.bridgey.identity.TEST_DELETE_KEY"
    }
}
