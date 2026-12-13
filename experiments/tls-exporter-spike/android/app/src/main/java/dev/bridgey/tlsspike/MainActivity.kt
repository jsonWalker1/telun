package dev.bridgey.tlsspike

import android.app.Activity
import android.net.ssl.SSLSockets
import android.os.Bundle
import android.util.Log
import android.view.ViewGroup
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import java.net.ServerSocket
import java.security.KeyStore
import java.security.MessageDigest
import java.security.cert.X509Certificate
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509TrustManager
import kotlin.concurrent.thread

/**
 * Throwaway spike S3 (not Telun): mutual TLS 1.3 with a throw-away P-256 identity from assets/phone.p12; prints the TLS
 * exporter (RFC 8446 7.5) so it can be compared with macOS and OpenSSL. Dial a Mac, or listen as the acceptor.
 */
class MainActivity : Activity() {
    private val tag = "TlsSpike"
    private val label = "EXPORTER-telun-auth-v1"
    private lateinit var logView: TextView
    private lateinit var scroll: ScrollView
    private lateinit var host: EditText
    private lateinit var port: EditText

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(24, 48, 24, 24) }
        host = EditText(this).apply { setText(intent.getStringExtra("host") ?: "192.168.0.16"); hint = "Mac host" }
        port = EditText(this).apply { setText("42900"); hint = "port" }
        root.addView(host); root.addView(port)
        fun button(text: String, action: () -> Unit) = root.addView(Button(this).apply { this.text = text; isAllCaps = false; setOnClickListener { action() } })
        button("Dial the Mac (this phone = dialer)") { thread { dial() } }
        button("Listen on 42901 (this phone = acceptor)") { thread { listen() } }
        button("Clear log") { logView.text = "" }
        logView = TextView(this).apply { textSize = 12f; setTextIsSelectable(true) }
        scroll = ScrollView(this).apply { addView(logView) }
        root.addView(scroll, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        setContentView(root)
        intent.getStringExtra("macpin")?.let { getSharedPreferences("auth", MODE_PRIVATE).edit().putString("macpin", it).apply(); log("provisioned the Mac pin ${it.take(16)}…") }
        intent.getStringExtra("revoked")?.let { getSharedPreferences("auth", MODE_PRIVATE).edit().putString("revoked", it).apply(); log("pending revocation set for: $it") }
        if (intent.getStringExtra("mode") == "burst") { thread { Thread.sleep(500); runBurst(intent.getIntExtra("n", 8), intent.getLongExtra("gap", 1000)) }; return }
        if (intent.getStringExtra("mode") == "bench") { thread { Thread.sleep(500); runBench() }; return }
        if (intent.getStringExtra("mode") == "vectors") { thread { runVectors() }; return }
        if (intent.getStringExtra("mode") == "showkey") { log("IK_PUB=${hex(myIk())}"); return }
        quiet = intent.getBooleanExtra("quiet", false)
        if (intent.hasExtra("bsrc")) budgetPerSource = intent.getIntExtra("bsrc", 3)
        if (intent.hasExtra("bglob")) budgetGlobal = intent.getIntExtra("bglob", 6)
        preRate = intent.getIntExtra("prerate", 0); prePending = intent.getIntExtra("prepending", 0)
        if (intent.getBooleanExtra("listen", false)) thread { listen(true, intent.getBooleanExtra("loop", false)) }
        intent.getStringExtra("mode")?.let { m -> thread { Thread.sleep(500); dial(m) } }
        log("API ${android.os.Build.VERSION.SDK_INT}; exporter supported by platform: ${android.os.Build.VERSION.SDK_INT >= 31}")
    }

    @Volatile private var quiet = false
    private val cAccepted = java.util.concurrent.atomic.AtomicInteger(); private val cSigned = java.util.concurrent.atomic.AtomicInteger()
    private val cSilent = java.util.concurrent.atomic.AtomicInteger(); private val cOk = java.util.concurrent.atomic.AtomicInteger()

    private fun log(message: String) {
        if (quiet && !message.startsWith("BENCH")) return
        Log.i(tag, message)
        runOnUiThread { logView.append(message + "\n"); scroll.post { scroll.fullScroll(ScrollView.FOCUS_DOWN) } }
    }

    private fun der(tag: Int, body: ByteArray): ByteArray {
        val n = body.size
        val len = if (n < 128) byteArrayOf(n.toByte()) else if (n < 256) byteArrayOf(0x81.toByte(), n.toByte()) else byteArrayOf(0x82.toByte(), (n shr 8).toByte(), n.toByte())
        return byteArrayOf(tag.toByte()) + len + body
    }

    private var ownLeafX963 = ByteArray(0)

    private fun selfSigned(kp: java.security.KeyPair): X509Certificate {
        val ecdsaSha256 = der(0x30, byteArrayOf(0x06, 0x08, 0x2A, 0x86.toByte(), 0x48, 0xCE.toByte(), 0x3D, 0x04, 0x03, 0x02))
        val name = der(0x30, der(0x31, der(0x30, byteArrayOf(0x06, 0x03, 0x55, 0x04, 0x03) + der(0x0C, "telun-ephemeral".toByteArray()))))
        val validity = der(0x30, der(0x17, "261201000000Z".toByteArray()) + der(0x17, "271201000000Z".toByteArray()))
        val serial = ByteArray(8).also { java.security.SecureRandom().nextBytes(it); it[0] = (it[0].toInt() and 0x7F).toByte() }
        ownLeafX963 = x963(kp.public as java.security.interfaces.ECPublicKey)
        val tbs = der(0x30, byteArrayOf(0xA0.toByte(), 0x03, 0x02, 0x01, 0x02) + der(0x02, serial) + ecdsaSha256 + name + validity + name + kp.public.encoded)
        val sig = java.security.Signature.getInstance("SHA256withECDSA").apply { initSign(kp.private); update(tbs) }.sign()
        val cert = der(0x30, tbs + ecdsaSha256 + der(0x03, byteArrayOf(0) + sig))
        return java.security.cert.CertificateFactory.getInstance("X.509").generateCertificate(cert.inputStream()) as X509Certificate
    }

    private fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }

    private fun context(): SSLContext {
        val pass = "spike".toCharArray()
        val ks = KeyStore.getInstance("PKCS12").apply { load(null, null) }
        // S4b: a fresh software P-256 key and a self-signed X.509 built here; the identity lives only in this in-memory KeyStore.
        val kp = java.security.KeyPairGenerator.getInstance("EC").apply { initialize(java.security.spec.ECGenParameterSpec("secp256r1")) }.generateKeyPair()
        ks.setKeyEntry("leaf", kp.private, pass, arrayOf(selfSigned(kp)))
        log("ephemeral leaf generated in app; private key class=${kp.private.javaClass.simpleName}")
        val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(ks, pass) }
        // Trust is NOT in TLS (design I-B): accept any certificate; authentication is done by the application message.
        val trustAll = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        return SSLContext.getInstance("TLSv1.3").apply { init(kmf.keyManagers, arrayOf(trustAll), null) }
    }

    private fun report(role: String, socket: SSLSocket) {
        val session = socket.session
        log("$role: protocol=${session.protocol} cipher=${session.cipherSuite}")
        runCatching {
            val peer = session.peerCertificates
            val spki = MessageDigest.getInstance("SHA-256").digest(peer[0].publicKey.encoded)
            log("$role: peer certificates=${peer.size}; peer leaf SPKI(DER) SHA-256=${hex(spki)}")
        }.onFailure { log("$role: peer certificate: ${it.javaClass.simpleName}: ${it.message}") }
        runCatching {
            log("$role: EXPORTER(label, null context, 32) = ${hex(SSLSockets.exportKeyingMaterial(socket, label, null, 32)!!)}")
        }.onFailure { log("$role: EXPORTER(null) FAILED ${it.javaClass.simpleName}: ${it.message}") }
        runCatching {
            log("$role: EXPORTER(label, empty context, 32) = ${hex(SSLSockets.exportKeyingMaterial(socket, label, ByteArray(0), 32)!!)}")
        }.onFailure { log("$role: EXPORTER(empty) FAILED ${it.javaClass.simpleName}: ${it.message}") }
    }


    // ---- tls.auth spike (I-B): the long-lived Keystore identity key signs a context bound to THIS TLS session ----
    private val spkiHeader = byteArrayOf(0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86.toByte(), 0x48, 0xCE.toByte(), 0x3D, 0x02, 0x01, 0x06, 0x08, 0x2A, 0x86.toByte(), 0x48, 0xCE.toByte(), 0x3D, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00)
    private fun pad32(b: java.math.BigInteger): ByteArray { val r = b.toByteArray().dropWhile { it.toInt() == 0 }.toByteArray(); return ByteArray(32 - r.size) + r }
    private fun x963(k: java.security.interfaces.ECPublicKey) = byteArrayOf(4) + pad32(k.w.affineX) + pad32(k.w.affineY)
    private fun pubFromX963(p: ByteArray): java.security.PublicKey = java.security.KeyFactory.getInstance("EC").generatePublic(java.security.spec.X509EncodedKeySpec(spkiHeader + p))
    private fun lp(b: ByteArray) = java.nio.ByteBuffer.allocate(4).putInt(b.size).array() + b
    private fun sha(b: ByteArray) = MessageDigest.getInstance("SHA-256").digest(b)
    private fun unhex(s: String) = ByteArray(s.length / 2) { s.substring(2 * it, 2 * it + 2).toInt(16).toByte() }
    private fun authContext(role: String, dialerId: String, acceptorId: String, dialerLeaf: ByteArray, acceptorLeaf: ByteArray, ikDialer: ByteArray, ikAcceptor: ByteArray, exporter: ByteArray, version: Int? = null, purpose: Int? = null) =
        lp("telun-tls-auth-v1".toByteArray()) + (version?.let { lp(byteArrayOf(it.toByte())) } ?: ByteArray(0)) +
            (purpose?.let { lp(byteArrayOf(it.toByte())) } ?: ByteArray(0)) + lp(role.toByteArray()) + lp(dialerId.toByteArray()) + lp(acceptorId.toByteArray()) +
            lp(sha(dialerLeaf)) + lp(sha(acceptorLeaf)) + lp(sha(ikDialer)) + lp(sha(ikAcceptor)) + lp(exporter)

    private fun identityKey(): java.security.KeyStore.PrivateKeyEntry {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (!ks.containsAlias("tlsspike-id")) {
            java.security.KeyPairGenerator.getInstance("EC", "AndroidKeyStore").apply {
                initialize(android.security.keystore.KeyGenParameterSpec.Builder("tlsspike-id", android.security.keystore.KeyProperties.PURPOSE_SIGN)
                    .setAlgorithmParameterSpec(java.security.spec.ECGenParameterSpec("secp256r1"))
                    .setDigests(android.security.keystore.KeyProperties.DIGEST_SHA256).build())
            }.generateKeyPair()
        }
        return ks.getEntry("tlsspike-id", null) as java.security.KeyStore.PrivateKeyEntry
    }

    // ---- tls.auth v2 (wire.md draft 1): hello -> acceptor checks -> auth_acceptor -> dialer verifies -> auth_dialer -> ok ----
    // frame: [u32 length of (type+body)][u8 type][body]; 1 hello, 2 auth_acceptor, 3 auth_dialer, 4 ok. Spike constants (placeholders for P9 numbers).
    private val preAuthCap = 1024; private val silentDelayMs = 500L
    private var budgetPerSource = 3; private var budgetGlobal = 6; private var budgetWindowMs = 10_000L
    private val sourceLog = HashMap<String, MutableList<Long>>(); private val globalLog = mutableListOf<Long>()
    private var signatures = 0
    private var preRate = 0; private var prePending = 0 // pre-handshake admission: new connections per source per window / total in flight (0 = off)
    private val cPreDenied = java.util.concurrent.atomic.AtomicInteger(); private val inflight = java.util.concurrent.atomic.AtomicInteger()
    private val preLog = HashMap<String, MutableList<Long>>(); private val knownSources = java.util.concurrent.ConcurrentHashMap<String, Long>()
    private fun admit(source: String): Boolean {
        if (preRate == 0 && prePending == 0) return true
        val now = System.currentTimeMillis(); val known = (knownSources[source] ?: 0L) > now - 600_000
        if (known) return true // a source that completed tls.auth recently is not limited here
        if (prePending > 0 && inflight.get() >= prePending) return false
        synchronized(preLog) {
            val l = preLog.getOrPut(source) { mutableListOf() }; l.removeAll { it < now - budgetWindowMs }
            if (preRate > 0 && l.size >= preRate) return false
            l.add(now)
        }
        return true
    }

    private fun lp16(b: ByteArray) = byteArrayOf((b.size shr 8).toByte(), b.size.toByte()) + b
    private fun sendFrame(socket: SSLSocket, type: Int, body: ByteArray) {
        val f = java.nio.ByteBuffer.allocate(5 + body.size).putInt(body.size + 1).put(type.toByte()).put(body).array()
        socket.outputStream.apply { write(f); flush() }
    }
    /** null = closed, timed out, or oversize (pre-auth cap). */
    private fun readFrame(inp: java.io.DataInputStream): Pair<Int, ByteArray>? = runCatching {
        val len = inp.readInt(); if (len < 1 || len - 1 > preAuthCap) return null
        val type = inp.readUnsignedByte(); val body = ByteArray(len - 1); inp.readFully(body); type to body
    }.getOrNull()
    private fun readId(b: ByteArray, off: IntArray): String? {
        if (b.size < off[0] + 2) return null
        val n = ((b[off[0]].toInt() and 0xFF) shl 8) or (b[off[0] + 1].toInt() and 0xFF); off[0] += 2
        if (b.size < off[0] + n) return null
        return String(b, off[0], n).also { off[0] += n }
    }
    private fun verify(pub: ByteArray, data: ByteArray, sig: ByteArray) = runCatching {
        java.security.Signature.getInstance("SHA256withECDSA").apply { initVerify(pubFromX963(pub)); update(data) }.verify(sig)
    }.getOrDefault(false)
    private fun myIk(): ByteArray = x963(identityKey().certificate.publicKey as java.security.interfaces.ECPublicKey)
    private fun signCtx(ctx: ByteArray) = java.security.Signature.getInstance("SHA256withECDSA").apply { initSign(identityKey().privateKey); update(ctx) }.sign()

    private fun authDial(socket: SSLSocket, mode: String) {
        val prefs = getSharedPreferences("auth", MODE_PRIVATE)
        val ex = SSLSockets.exportKeyingMaterial(socket, label, null, 32)!!
        val acceptorLeaf = x963(socket.session.peerCertificates[0].publicKey as java.security.interfaces.ECPublicKey)
        val pin = prefs.getString("macpin", null)?.let { unhex(it) } ?: return log("auth[$mode]: no pin for the Mac (provision it first)")
        val ik = myIk(); val t0 = System.nanoTime()
        val claim = intent.getStringExtra("claim") ?: "phone"; val intended = intent.getStringExtra("acceptorId") ?: "mac"
        socket.soTimeout = 3000
        if (mode == "garbage") { socket.outputStream.write("GET / HTTP/1.1\r\n\r\n".toByteArray()); socket.outputStream.flush() }
        else sendFrame(socket, 1, byteArrayOf(1) + lp16(claim.toByteArray()) + lp16(intended.toByteArray()))
        val inp = java.io.DataInputStream(socket.inputStream.buffered(8192))
        val first = readFrame(inp)
        fun ms() = (System.nanoTime() - t0) / 1_000_000
        if (first == null || first.first != 2) return log("auth[$mode]: acceptor closed without a reply after ${ms()} ms")
        if (!verify(pin, authContext("acceptor", claim, intended, ownLeafX963, acceptorLeaf, ik, pin, ex), first.second)) return log("auth[$mode]: REJECT acceptor signature does not verify against the pin; NOT signing, closing")
        val exSigned = if (mode == "tamper") ex.copyOf().also { it[0] = (it[0].toInt() xor 1).toByte() } else ex
        val ctx = authContext("dialer", claim, intended, ownLeafX963, acceptorLeaf, ik, pin, exSigned)
        val sig = when (mode) {
            "forged" -> java.security.Signature.getInstance("SHA256withECDSA").apply { initSign(java.security.KeyPairGenerator.getInstance("EC").apply { initialize(256) }.generateKeyPair().private); update(ctx) }.sign()
            "replay" -> unhex(prefs.getString("lastsig", "") ?: "")
            else -> signCtx(ctx).also { if (mode == "normal") prefs.edit().putString("lastsig", hex(it)).apply() }
        }
        sendFrame(socket, 3, sig)
        val ok = readFrame(inp)
        if (ok?.first == 4) { log("auth[$mode]: OK acceptor verified against the pin, ok received"); authOk = true }
        else log("auth[$mode]: no ok (acceptor refused) after ${ms()} ms")
    }

    private fun authAccept(socket: SSLSocket) {
        val prefs = getSharedPreferences("auth", MODE_PRIVATE)
        val ex = SSLSockets.exportKeyingMaterial(socket, label, null, 32)!!
        val dialerLeaf = x963(socket.session.peerCertificates[0].publicKey as java.security.interfaces.ECPublicKey)
        val source = (socket.remoteSocketAddress as java.net.InetSocketAddress).address.hostAddress ?: "?"
        val inp = java.io.DataInputStream(socket.inputStream.buffered(8192))
        fun silent(why: String) { cSilent.incrementAndGet(); log("auth[acceptor]: SILENT CLOSE after $silentDelayMs ms, nothing sent ($why)"); Thread.sleep(silentDelayMs) }
        val first = readFrame(inp)
        if (first == null || first.first != 1) return silent("first frame is not hello (or oversize/closed)")
        val b = first.second; if (b.isEmpty() || b[0].toInt() != 1) return silent("malformed hello")
        val off = intArrayOf(1)
        val dialerId = readId(b, off) ?: return silent("malformed hello"); val acceptorId = readId(b, off) ?: return silent("malformed hello")
        if (acceptorId != "phone") return silent("hello names another acceptor")
        val pin = prefs.getString("macpin", null)?.let { unhex(it) }
        if (dialerId != "mac" || pin == null) return silent("claimed dialer is not a pinned peer")
        if ((prefs.getString("revoked", "") ?: "").contains(dialerId)) return silent("pending revocation")
        val now = System.currentTimeMillis()
        val allowed = synchronized(this) {
            val l = sourceLog.getOrPut(source) { mutableListOf() }; l.removeAll { it < now - budgetWindowMs }; globalLog.removeAll { it < now - budgetWindowMs }
            if (l.size >= budgetPerSource || globalLog.size >= budgetGlobal) false else { l.add(now); globalLog.add(now); true }
        }
        if (!allowed) return silent("signing budget exhausted for $source")
        val ik = myIk()
        signatures++; cSigned.incrementAndGet()
        sendFrame(socket, 2, signCtx(authContext("acceptor", dialerId, "phone", dialerLeaf, ownLeafX963, pin, ik, ex)))
        log("auth[acceptor]: acceptor signed (signature #$signatures, Keystore TEE)")
        val second = readFrame(inp)
        if (second == null || second.first != 3) return silent("no auth_dialer (dialer refused or closed)")
        if (!verify(pin, authContext("dialer", dialerId, "phone", dialerLeaf, ownLeafX963, pin, ik, ex), second.second)) return silent("dialer signature invalid for this session")
        sendFrame(socket, 4, ByteArray(0)); cOk.incrementAndGet(); knownSources[source] = System.currentTimeMillis()
        log("auth[acceptor]: OK dialer verified against the pin, ok sent (no public key was sent by either side)")
    }

    // ---- data-transfer spike: file bytes and heartbeat share ONE tls.auth-authenticated connection ----
    // frame: [u32 length of (type+payload)][u8 type][payload]; 1 chunk, 2 ping, 3 pong, 4 done(sha256), 5 ack(1 ok / 0 bad)
    @Volatile private var authOk = false

    private fun xferDial(socket: SSLSocket, mb: Int) {
        val out = socket.outputStream
        val inp = java.io.DataInputStream(socket.inputStream.buffered(65536))
        val lock = Any()
        fun send(type: Int, payload: ByteArray) {
            val b = java.nio.ByteBuffer.allocate(5 + payload.size).putInt(payload.size + 1).put(type.toByte()).put(payload).array()
            synchronized(lock) { out.write(b); out.flush() }
        }
        val total = mb.toLong() * 1024 * 1024
        val chunk = ByteArray(24 * 1024).also { java.security.SecureRandom().nextBytes(it) }
        val phaseRef = java.util.concurrent.atomic.AtomicReference("idle")
        val pingStart = java.util.concurrent.ConcurrentHashMap<Long, Long>()
        val rtts = java.util.Collections.synchronizedList(mutableListOf<Pair<String, Double>>())
        val ackA = java.util.concurrent.CountDownLatch(1); var ackAOk = false
        val doneB = java.util.concurrent.CountDownLatch(1)
        val shaB = MessageDigest.getInstance("SHA-256"); var recvB = 0L; var startB = 0L; var endB = 0L; var bOk = false
        val reader = thread {
            runCatching {
                while (true) {
                    val len = inp.readInt(); val type = inp.readUnsignedByte(); val payload = ByteArray(len - 1); inp.readFully(payload)
                    when (type) {
                        3 -> pingStart.remove(java.nio.ByteBuffer.wrap(payload).long)?.let { rtts.add(phaseRef.get() to (System.nanoTime() - it) / 1e6) }
                        1 -> { if (recvB == 0L) startB = System.nanoTime(); shaB.update(payload); recvB += payload.size }
                        4 -> { endB = System.nanoTime(); bOk = shaB.digest().contentEquals(payload); send(5, byteArrayOf(if (bOk) 1 else 0)); doneB.countDown() }
                        5 -> { ackAOk = payload[0].toInt() == 1; ackA.countDown() }
                    }
                }
            }
        }
        val stop = java.util.concurrent.atomic.AtomicBoolean(false)
        val pinger = thread {
            var id = 0L
            while (!stop.get()) {
                id++; pingStart[id] = System.nanoTime()
                runCatching { send(2, java.nio.ByteBuffer.allocate(8).putLong(id).array()) }
                Thread.sleep(500)
            }
        }
        Thread.sleep(3000)
        phaseRef.set("A-up")
        val shaA = MessageDigest.getInstance("SHA-256"); var sent = 0L; var n = 0L; val tA = System.nanoTime()
        while (sent < total) {
            n++; java.nio.ByteBuffer.wrap(chunk).putLong(0, n); shaA.update(chunk); send(1, chunk); sent += chunk.size
        }
        val sendEnd = System.nanoTime()
        send(4, shaA.digest()); ackA.await(120, java.util.concurrent.TimeUnit.SECONDS)
        val tAEnd = System.nanoTime()
        log("xfer: A (phone -> Mac) sent ${sent / 1048576} MiB; write done in ${"%.2f".format((sendEnd - tA) / 1e9)} s, acknowledged after ${"%.2f".format((tAEnd - tA) / 1e9)} s, Mac SHA-256 ${if (ackAOk) "OK" else "MISMATCH"}")
        phaseRef.set("B-down")
        doneB.await(120, java.util.concurrent.TimeUnit.SECONDS)
        log("xfer: B (Mac -> phone) received ${recvB / 1048576} MiB in ${"%.2f".format((endB - startB) / 1e9)} s, SHA-256 ${if (bOk) "OK" else "MISMATCH"}")
        phaseRef.set("end"); Thread.sleep(1500); stop.set(true); pinger.join(); reader.interrupt()
        fun pct(l: List<Double>, q: Double) = if (l.isEmpty()) Double.NaN else l.sorted()[((l.size - 1) * q).toInt()]
        for (ph in listOf("idle", "A-up", "B-down")) {
            val l = rtts.filter { it.first == ph }.map { it.second }
            log("xfer: heartbeat RTT during $ph: n=${l.size} p50=${"%.1f".format(pct(l, .5))} ms p95=${"%.1f".format(pct(l, .95))} ms max=${"%.1f".format(l.maxOrNull() ?: Double.NaN)} ms")
        }
    }

    // ---- shared test vectors (docs/architecture/security/tls13/vectors/tls-auth-v3.json, wire draft 3 with the purpose byte), run on the device with the platform providers ----
    private fun runVectors() {
        val doc = org.json.JSONObject(assets.open("tls-auth-v3.json").bufferedReader().readText())
        val inp = doc.getJSONObject("inputs")
        val base = mutableMapOf("exporter" to unhex(inp.getString("exporter_hex")), "leaf_d" to unhex(inp.getString("leaf_dialer_pub_hex")),
            "leaf_a" to unhex(inp.getString("leaf_acceptor_pub_hex")), "ik_d" to unhex(inp.getString("ik_dialer_pub_hex")), "ik_a" to unhex(inp.getString("ik_acceptor_pub_hex")))
        var total = 0; var failures = 0
        fun check(c: org.json.JSONObject, checkedRole: String) {
            total++
            val v = base.toMutableMap(); var dId = inp.getString("dialer_id"); var aId = inp.getString("acceptor_id"); var ver = 1; var purpose = 1
            c.optJSONObject("overrides")?.let { o -> o.keys().forEach { k -> when (k) { "dialer_id" -> dId = o.getString(k); "acceptor_id" -> aId = o.getString(k); "version" -> ver = o.getString(k).toInt(); "purpose" -> purpose = o.getString(k).toInt(); else -> v[k] = unhex(o.getString(k)) } } }
            val ctx = authContext(checkedRole, dId, aId, v["leaf_d"]!!, v["leaf_a"]!!, v["ik_d"]!!, v["ik_a"]!!, v["exporter"]!!, ver, purpose)
            val expectedCtx = unhex(c.getString("ctx_hex"))
            val signerPub = if (c.getString("signer_role") == "acceptor") base["ik_a"]!! else base["ik_d"]!!
            val valid = verify(signerPub, expectedCtx, unhex(c.getString("signature_hex")))
            val ok = ctx.contentEquals(expectedCtx) && valid == c.getBoolean("expected_valid")
            if (!ok) failures++
            log("vectors: ${if (ok) "PASS" else "FAIL"} ${c.getString("name")} ctxMatches=${ctx.contentEquals(expectedCtx)} signatureValid=$valid expected=${c.getBoolean("expected_valid")}")
        }
        val pos = doc.getJSONArray("positive"); for (i in 0 until pos.length()) pos.getJSONObject(i).let { check(it, it.getString("signer_role")) }
        val neg = doc.getJSONArray("negative"); for (i in 0 until neg.length()) neg.getJSONObject(i).let { check(it, it.getString("checked_role")) }
        log("vectors: ${total - failures}/$total passed (platform verifier: ${java.security.Signature.getInstance("SHA256withECDSA").provider.name})")
    }

    // ---- P9 measurements on the phone: Keystore TEE signing cost, throw-away leaf cost, whole connection time ----
    private fun runBench() {
        fun pct(l: List<Double>, q: Double) = if (l.isEmpty()) Double.NaN else l.sorted()[((l.size - 1) * q).toInt()]
        fun sum(l: List<Double>) = "n=${l.size} p50=${"%.1f".format(pct(l, .5))} ms p95=${"%.1f".format(pct(l, .95))} ms max=${"%.1f".format(l.maxOrNull() ?: Double.NaN)} ms"
        val data = ByteArray(200) { 7 }
        val entry = identityKey()
        val ks = java.security.KeyFactory.getInstance(entry.privateKey.algorithm, "AndroidKeyStore").getKeySpec(entry.privateKey, android.security.keystore.KeyInfo::class.java)
        val lat = mutableListOf<Double>(); val t0 = System.nanoTime()
        repeat(200) { val t = System.nanoTime(); java.security.Signature.getInstance("SHA256withECDSA").apply { initSign(entry.privateKey); update(data) }.sign(); lat.add((System.nanoTime() - t) / 1e6) }
        log("bench: sign (Keystore, secureHardware=${ks.isInsideSecureHardware}) sequential: ${sum(lat)}, throughput ${"%.1f".format(200 / ((System.nanoTime() - t0) / 1e9))} signatures/s")
        val gen = mutableListOf<Double>(); repeat(20) { val t = System.nanoTime(); context(); gen.add((System.nanoTime() - t) / 1e6) }
        log("bench: throw-away leaf + KeyStore + SSLContext: ${sum(gen)}")
        val conn = mutableListOf<Double>()
        repeat(10) { authOk = false; val t = System.nanoTime(); dial("normal"); conn.add((System.nanoTime() - t) / 1e6); if (!authOk) log("bench: dial ${it + 1} did not authenticate") }
        log("bench: whole connection (leaf, TCP, TLS 1.3, hello, 2 hardware signatures, ok) phone->Mac: ${sum(conn)}")
    }

    // NAT simulation: a burst of sequential dials from one source address (what two devices behind one NAT do in a worst-case reconnect)
    private fun runBurst(n: Int, gapMs: Long) {
        var ok = 0
        for (i in 1..n) { authOk = false; dial("normal"); if (authOk) ok++; log("BENCH burst dial $i/$n: ${if (authOk) "OK" else "refused"}"); Thread.sleep(gapMs) }
        log("BENCH burst result: $ok of $n dials authenticated (gap $gapMs ms)")
    }

    /** ALPN spike (2026-12-13): `--es alpn a,b` sets the offered (dialer) or accepted (acceptor) application protocols. */
    private fun applyAlpn(socket: SSLSocket) {
        val alpn = intent.getStringExtra("alpn") ?: return
        val p = socket.sslParameters
        p.applicationProtocols = if (alpn.isEmpty()) emptyArray() else alpn.split(",").toTypedArray()
        socket.sslParameters = p
    }

    private fun dial(mode: String? = null) {
        runCatching {
            val socket = context().socketFactory.createSocket(host.text.toString(), port.text.toString().toInt()) as SSLSocket
            socket.enabledProtocols = arrayOf("TLSv1.3")
            socket.soTimeout = 8000
            applyAlpn(socket)
            socket.startHandshake()
            log("phone-dialer: handshake done, ALPN negotiated = ${socket.applicationProtocol ?: "(none)"}")
            report("phone-dialer", socket)
            if (mode != null) { authOk = false; authDial(socket, mode); if (authOk && mode == "xfer") xferDial(socket, intent.getIntExtra("mb", 64)); socket.close(); return@runCatching }
            socket.outputStream.apply { write("hello-from-phone\n".toByteArray()); flush() }
            val buf = ByteArray(64); val n = socket.inputStream.read(buf)
            log("phone-dialer: received ${if (n > 0) String(buf, 0, n).trim() else "nothing"}")
            socket.close()
        }.onFailure { log("phone-dialer: FAILED ${it.javaClass.simpleName}: ${it.message}") }
    }

    private fun listen(auth: Boolean = false, loop: Boolean = false) {
        runCatching {
            val server = context().serverSocketFactory.createServerSocket(42901) as SSLServerSocket
            server.enabledProtocols = arrayOf("TLSv1.3")
            server.needClientAuth = true
            if (loop) {
                log("BENCH acceptor loop on 42901 (per source $budgetPerSource, global $budgetGlobal per ${budgetWindowMs / 1000} s)")
                thread { while (true) { Thread.sleep(5000); log("BENCH stats accepted=${cAccepted.get()} signed=${cSigned.get()} silent=${cSilent.get()} ok=${cOk.get()} preDenied=${cPreDenied.get()}") } }
                while (true) {
                    val sock = server.accept() as SSLSocket
                    val src = (sock.remoteSocketAddress as java.net.InetSocketAddress).address.hostAddress ?: "?"
                    if (!admit(src)) { cPreDenied.incrementAndGet(); runCatching { sock.close() }; continue } // refused before any TLS work
                    cAccepted.incrementAndGet(); inflight.incrementAndGet()
                    thread { runCatching { sock.soTimeout = 3000; sock.startHandshake(); authAccept(sock) }; runCatching { sock.close() }; inflight.decrementAndGet() }
                }
            }
            log("phone-acceptor: listening on 42901 (one connection, 60 s)")
            server.soTimeout = 60000
            val socket = server.accept() as SSLSocket
            socket.soTimeout = 8000
            applyAlpn(socket)
            socket.startHandshake()
            log("phone-acceptor: handshake done from ${socket.remoteSocketAddress}, ALPN negotiated = ${socket.applicationProtocol ?: "(none)"}")
            report("phone-acceptor", socket)
            if (auth) { authAccept(socket); socket.close(); server.close(); return@runCatching }
            val buf = ByteArray(64); val n = socket.inputStream.read(buf)
            log("phone-acceptor: received ${if (n > 0) String(buf, 0, n).trim() else "nothing"}")
            socket.outputStream.apply { write("hello-from-phone-acceptor\n".toByteArray()); flush() }
            socket.close(); server.close()
        }.onFailure { log("phone-acceptor: FAILED ${it.javaClass.simpleName}: ${it.message}") }
    }
}
