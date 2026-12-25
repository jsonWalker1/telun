package dev.telun.android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

// BLE TRANSPORT (Phase B1) - the explicit test path, DEBUG builds only. Turns the transport flag on or
// off at runtime; nothing else. A release build has neither this receiver nor the Bluetooth permissions,
// so the transport cannot be enabled there until a later phase adds a deliberate UI and permission flow.
//
//   adb shell pm grant dev.telun.android android.permission.BLUETOOTH_ADVERTISE
//   adb shell pm grant dev.telun.android android.permission.BLUETOOTH_CONNECT
//   adb shell am broadcast -n dev.telun.android/.BleTransportTestReceiver -a dev.telun.ble.ENABLE   # .DISABLE

class BleTransportTestReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val application = context.applicationContext as? TelunApplication ?: return
        when (intent.action) {
            "dev.telun.ble.ENABLE" -> application.settings.setBleTransportEnabled(true)
            "dev.telun.ble.DISABLE" -> application.settings.setBleTransportEnabled(false)
        }
    }
}
