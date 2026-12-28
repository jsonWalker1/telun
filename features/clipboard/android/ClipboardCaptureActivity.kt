package dev.telun.android

import android.app.Activity
import android.content.ClipboardManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.widget.Toast

class ClipboardCaptureActivity : Activity() {
    companion object {
        /** Send the copied link (not the clipboard) to this device id. */
        const val EXTRA_LINK_TO = "dev.telun.android.extra.LINK_TO"
        /** Send the clipboard to this device id (the camera ring's tile); without it, the target-less choice. */
        const val EXTRA_CLIPBOARD_TO = "dev.telun.android.extra.CLIPBOARD_TO"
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
            val pairing = (application as TelunApplication).pairing
            val text = clip?.getItemAt(0)?.coerceToText(this@ClipboardCaptureActivity)?.toString()
            val linkTo = intent.getStringExtra(EXTRA_LINK_TO)
            if (linkTo != null) {
                // The camera ring's "Link to Mac": the copied http(s) link goes to that Mac.
                val sent = text != null && pairing.quickActions.sendLink(linkTo, text)
                Toast.makeText(this@ClipboardCaptureActivity, if (sent) "Link sent to Mac" else "Copy a web link first", Toast.LENGTH_SHORT).show()
            } else if (text.isNullOrEmpty()) {
                Toast.makeText(this@ClipboardCaptureActivity, "Clipboard is empty", Toast.LENGTH_SHORT).show()
            } else {
                val appContext = applicationContext
                val decision = pairing.clipboardDecision(clip.description, text)
                val sensitive = (decision as? ClipboardDecision.Send)?.sensitive
                pairing.sendClipboardText(decision, intent.getStringExtra(EXTRA_CLIPBOARD_TO)) { result, mac ->
                    val message = ClipboardSensitivity.tileMessage(result, sensitive, mac)
                    Handler(Looper.getMainLooper()).post { Toast.makeText(appContext, message, Toast.LENGTH_SHORT).show() }
                }
            }
            finishAndRemoveTask()
            overridePendingTransition(0, 0)
        }, 150)
    }
}
