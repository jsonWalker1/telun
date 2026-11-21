package dev.bridgey.android

import android.app.Activity
import android.content.ClipboardManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.widget.Toast

class ClipboardCaptureActivity : Activity() {
    companion object {
        /** Send the copied link (not the clipboard) to this device id. */
        const val EXTRA_LINK_TO = "dev.bridgey.android.extra.LINK_TO"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.setDimAmount(0f)
    }

    override fun onResume() {
        super.onResume()
        Handler(Looper.getMainLooper()).postDelayed({
            // Clipboard access is allowed only once this user-initiated activity is foreground.
            val clipboard = getSystemService(ClipboardManager::class.java)
            val clip = clipboard.primaryClip
            val pairing = (application as BridgeyApplication).pairing
            val text = clip?.getItemAt(0)?.coerceToText(this@ClipboardCaptureActivity)?.toString()
            val linkTo = intent.getStringExtra(EXTRA_LINK_TO)
            if (linkTo != null) {
                // The camera ring's "Link to Mac": the copied http(s) link goes to that Mac.
                val sent = text != null && pairing.quickActions.sendLink(linkTo, text)
                Toast.makeText(this@ClipboardCaptureActivity, if (sent) "Link sent to Mac" else "Copy a web link first", Toast.LENGTH_SHORT).show()
            } else if (pairing.refusesSensitive(clip?.description)) {
                Toast.makeText(this@ClipboardCaptureActivity, ClipboardSensitivity.REFUSAL, Toast.LENGTH_SHORT).show()
            } else if (text.isNullOrEmpty()) {
                Toast.makeText(this@ClipboardCaptureActivity, "Clipboard is empty", Toast.LENGTH_SHORT).show()
            } else {
                val appContext = applicationContext
                pairing.sendText(text) { result ->
                    Handler(Looper.getMainLooper()).post {
                        Toast.makeText(appContext, ClipboardSensitivity.message(result, "Clipboard"), Toast.LENGTH_SHORT).show()
                    }
                }
            }
            finishAndRemoveTask()
            overridePendingTransition(0, 0)
        }, 150)
    }
}
