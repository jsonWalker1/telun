package dev.bridgey.keyspike

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.security.keystore.UserNotAuthenticatedException
import android.util.Log
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Throwaway spike for the Android unknowns of KEY_USE_LIMITATION_DESIGN.md. Own alias, no pairing, no network.
 * Everything it does is logged on screen and in logcat (tag KeySpike).
 */
class MainActivity : Activity() {
    private val alias = "telun.spike.auth.v1"
    private val tag = "KeySpike"
    private val clock = SimpleDateFormat("HH:mm:ss", Locale.US)
    private val main = Handler(Looper.getMainLooper())
    private lateinit var logView: TextView
    private lateinit var scroll: ScrollView
    private var lastOk: Long? = null
    private var timerOn = false
    private var timerButton: Button? = null

    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            log("EVENT ${intent.action?.substringAfterLast('.')}")
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(24, 48, 24, 24) }
        fun button(text: String, action: () -> Unit): Button = Button(this).apply {
            this.text = text; isAllCaps = false; setOnClickListener { action() }
            root.addView(this, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        button("Vytvořit klíč: okno 60 s") { createKey(60) }
        button("Vytvořit klíč: okno 12 h (43200 s)") { createKey(43200) }
        button("Info o klíči (KeyInfo)") { info() }
        button("Podepsat teď") { sign("manual") }
        button("Ověřit (systémový prompt)") { authenticate() }
        timerButton = button("Podepisovat každých 5 s: VYP") { toggleTimer() }
        button("Smazat jen spike klíč") { deleteKey() }
        button("Vymazat log") { logView.text = "" }
        logView = TextView(this).apply { textSize = 12f; setTextIsSelectable(true) }
        scroll = ScrollView(this).apply { addView(logView) }
        root.addView(scroll, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        setContentView(root)
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF); addAction(Intent.ACTION_SCREEN_ON); addAction(Intent.ACTION_USER_PRESENT)
        }
        registerReceiver(screenReceiver, filter)
        log("Spike start; API ${android.os.Build.VERSION.SDK_INT}; alias $alias; key exists=${keyExists()}")
        runCatching {
            val bm = getSystemService(BiometricManager::class.java)
            log("canAuthenticate STRONG|CREDENTIAL = ${bm.canAuthenticate(strongOrCredential)} (0 = SUCCESS)")
            log("canAuthenticate STRONG = ${bm.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG)}")
            log("canAuthenticate WEAK = ${bm.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_WEAK)}")
        }.onFailure { log("canAuthenticate FAILED: ${it.javaClass.simpleName}: ${it.message}") }
    }

    override fun onDestroy() {
        timerOn = false
        runCatching { unregisterReceiver(screenReceiver) }
        super.onDestroy()
    }

    private val strongOrCredential =
        BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL

    private fun log(message: String) {
        val line = "${clock.format(Date())}  $message"
        Log.i(tag, message)
        runOnUiThread { logView.append(line + "\n"); scroll.post { scroll.fullScroll(ScrollView.FOCUS_DOWN) } }
    }

    private fun store(): KeyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    private fun keyExists() = runCatching { store().containsAlias(alias) }.getOrDefault(false)

    private fun createKey(seconds: Int) {
        runCatching {
            store().deleteEntry(alias)
            val spec = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
                .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                .setDigests(KeyProperties.DIGEST_SHA256)
                .setUserAuthenticationRequired(true)
                .setUserAuthenticationParameters(
                    seconds, KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL
                )
                .setInvalidatedByBiometricEnrollment(false)
                .build()
            KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore").apply { initialize(spec) }.generateKeyPair()
            lastOk = null
            log("KEY created, window=$seconds s")
            info()
        }.onFailure { log("KEY create FAILED: ${it.javaClass.simpleName}: ${it.message}") }
    }

    private fun info() {
        runCatching {
            val key = store().getKey(alias, null) as? PrivateKey ?: return log("INFO: no key")
            val factory = KeyFactory.getInstance(key.algorithm, "AndroidKeyStore")
            val ki = factory.getKeySpec(key, KeyInfo::class.java)
            log(
                "KeyInfo: securityLevel=${ki.securityLevel} insideSecureHardware=${ki.isInsideSecureHardware}\n" +
                    "  userAuthRequired=${ki.isUserAuthenticationRequired} enforcedBySecureHardware=${ki.isUserAuthenticationRequirementEnforcedBySecureHardware}\n" +
                    "  validitySeconds=${ki.userAuthenticationValidityDurationSeconds} authType=${ki.userAuthenticationType} " +
                    "invalidatedByEnrollment=${ki.isInvalidatedByBiometricEnrollment}"
            )
        }.onFailure { log("INFO FAILED: ${it.javaClass.simpleName}: ${it.message}") }
    }

    private fun sign(why: String) {
        val key = runCatching { store().getKey(alias, null) as? PrivateKey }.getOrNull()
            ?: return log("SIGN($why): no key")
        try {
            val sig = Signature.getInstance("SHA256withECDSA")
            sig.initSign(key)
            sig.update("spike".toByteArray())
            sig.sign()
            val now = System.currentTimeMillis()
            lastOk = now
            log("SIGN($why): OK")
        } catch (e: UserNotAuthenticatedException) {
            log("SIGN($why): UserNotAuthenticatedException (need unlock/prompt)${sinceOk()}")
        } catch (e: KeyPermanentlyInvalidatedException) {
            log("SIGN($why): KeyPermanentlyInvalidatedException")
        } catch (e: Exception) {
            log("SIGN($why): ${e.javaClass.simpleName}: ${e.message}")
        }
    }

    private fun sinceOk(): String = lastOk?.let { " (last OK ${(System.currentTimeMillis() - it) / 1000} s ago)" } ?: " (no OK yet)"

    private fun authenticate() {
        val prompt = BiometricPrompt.Builder(this)
            .setTitle("Spike: ověření pro klíč")
            .setAllowedAuthenticators(strongOrCredential)
            .build()
        prompt.authenticate(CancellationSignal(), mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                log("PROMPT: succeeded (type=${result.authenticationType})")
            }
            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                log("PROMPT: error $errorCode $errString")
            }
            override fun onAuthenticationFailed() { log("PROMPT: attempt failed") }
        })
    }

    private fun toggleTimer() {
        timerOn = !timerOn
        timerButton?.text = "Podepisovat každých 5 s: ${if (timerOn) "ZAP" else "VYP"}"
        log("TIMER ${if (timerOn) "on" else "off"}")
        if (timerOn) tick()
    }

    private fun tick() {
        if (!timerOn) return
        sign("timer")
        main.postDelayed({ tick() }, 5000)
    }

    private fun deleteKey() {
        runCatching { store().deleteEntry(alias) }
            .onSuccess { log("KEY deleted (only $alias)") }
            .onFailure { log("KEY delete FAILED: ${it.message}") }
    }
}
