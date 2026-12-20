package dev.bridgey.android

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.telecom.PhoneAccountHandle
import android.telecom.TelecomManager
import android.widget.Toast

/** Only an explicit user tap on this app's own immutable notification can enter here: it opens the dialer with the number. */
class ConfirmCallActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        intent.getStringExtra("number")?.let(::normalizedPhoneNumber)?.let(::openDialer)
        finish()
    }

    private fun openDialer(number: String) {
        val dial = Intent(Intent.ACTION_DIAL, Uri.fromParts("tel", number, null))
        // The SIM chosen on the Mac, when there was one (the dialer may still ask).
        @Suppress("DEPRECATION")
        intent.getParcelableExtra<PhoneAccountHandle>(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE)
            ?.let { dial.putExtra(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, it) }
        try {
            startActivity(dial)
        } catch (failure: Exception) {
            Toast.makeText(this, "No dialer available", Toast.LENGTH_SHORT).show()
        }
    }
}
