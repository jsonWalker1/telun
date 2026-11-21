package dev.bridgey.android

import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts

/** The camera ring's "Send Files": the system picker, then the files go to that Mac; nothing else shown. */
class PickAndSendActivity : ComponentActivity() {
    private val picker = registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris: List<Uri> ->
        val deviceId = intent.getStringExtra(EXTRA_DEVICE_ID)
        val pairing = (application as BridgeyApplication).pairing
        if (deviceId != null) uris.forEach { pairing.sendFile(deviceId, it) }
        finish()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) picker.launch(arrayOf("*/*"))
    }

    companion object {
        const val EXTRA_DEVICE_ID = "dev.bridgey.android.extra.DEVICE_ID"
    }
}
