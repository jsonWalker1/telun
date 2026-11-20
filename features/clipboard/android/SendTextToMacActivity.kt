package dev.bridgey.android

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.widget.Toast

/**
 * "Send to Mac" in the text-selection menu (ACTION_PROCESS_TEXT): the selected text goes to the Mac
 * without touching the clipboard. One Mac: sent at once; several: the share dialog asks which.
 */
class SendTextToMacActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val text = intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()?.trim()
        val app = application as BridgeyApplication
        if (text.isNullOrEmpty() || !app.isPrimaryUser) {
            finish()
            return
        }
        val appContext = applicationContext
        app.pairing.sendText(text) { result ->
            Handler(Looper.getMainLooper()).post {
                if (result == ClipboardSendResult.NO_TARGET) {
                    // Several Macs: the regular share dialog with its recipient choice.
                    appContext.startActivity(
                        Intent(Intent.ACTION_SEND).setClass(appContext, MainActivity::class.java)
                            .setType("text/plain").putExtra(Intent.EXTRA_TEXT, text)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    )
                } else {
                    Toast.makeText(appContext, ClipboardSensitivity.message(result, "Text"), Toast.LENGTH_SHORT).show()
                }
            }
        }
        finish()
        overridePendingTransition(0, 0)
    }
}
