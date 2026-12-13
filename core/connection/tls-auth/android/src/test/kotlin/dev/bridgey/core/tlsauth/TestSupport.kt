package dev.bridgey.core.tlsauth

import java.io.File
import java.security.KeyPairGenerator
import java.security.PrivateKey
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec

// Deterministic test doubles: no network, no real timers, no hardware keys.

class FakeClock : MonotonicClock {
    var current = 1000.0
    override fun nowSeconds() = current
    fun advance(seconds: Double) { current += seconds }
}

class FakeTimerHandle : TimerHandle {
    var cancelled = false
    override fun cancel() { cancelled = true }
}

/** Timers fire only when the test advances time; they never use a thread or the wall clock. */
class FakeTimers(private val clock: FakeClock) : TimerPort {
    private class Pending(val due: Double, val handle: FakeTimerHandle, val fire: () -> Unit)
    private val pending = mutableListOf<Pending>()
    override fun schedule(afterSeconds: Double, fire: () -> Unit): TimerHandle {
        val handle = FakeTimerHandle(); pending.add(Pending(clock.nowSeconds() + afterSeconds, handle, fire)); return handle
    }
    fun advance(seconds: Double) {
        clock.advance(seconds)
        while (true) {
            val next = pending.filter { it.due <= clock.nowSeconds() && !it.handle.cancelled }.minByOrNull { it.due } ?: break
            pending.remove(next); next.fire()
        }
    }
}

/** One end of an in-memory byte pipe. */
class FakeStream : ByteStream {
    override var onBytes: ((ByteArray) -> Unit)? = null
    override var onClosed: (() -> Unit)? = null
    val written = mutableListOf<ByteArray>()
    var closed = false
        private set
    var peer: FakeStream? = null
    override fun write(bytes: ByteArray) { written.add(bytes); peer?.receive(bytes) }
    override fun close() { if (closed) return; closed = true; peer?.remoteClosed() }
    fun receive(bytes: ByteArray) { if (!closed) onBytes?.invoke(bytes) }
    fun remoteClosed() { if (!closed) onClosed?.invoke() }
    companion object { fun pair(): Pair<FakeStream, FakeStream> { val a = FakeStream(); val b = FakeStream(); a.peer = b; b.peer = a; return a to b } }
}

private fun pad32(b: java.math.BigInteger): ByteArray { val r = b.toByteArray().dropWhile { it.toInt() == 0 }.toByteArray(); return ByteArray(32 - r.size) + r }
fun x963(k: ECPublicKey): ByteArray = byteArrayOf(4) + pad32(k.w.affineX) + pad32(k.w.affineY)

class TestKey {
    private val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
    val publicKey: ByteArray = x963(pair.public as ECPublicKey)
    val private: PrivateKey = pair.private
    fun sign(message: ByteArray): ByteArray = Signature.getInstance("SHA256withECDSA").apply { initSign(private); update(message) }.sign()
}

/** A signer with a real P-256 key and a scripted outcome; counts calls and records the interaction mode. */
class TestSigner : IdentitySigner {
    val key = TestKey()
    override val publicKey: ByteArray get() = key.publicKey
    var outcome: SignOutcome? = null
    var calls = 0
        private set
    val interactions = mutableListOf<SignInteraction>()
    override fun sign(message: ByteArray, interaction: SignInteraction): SignOutcome {
        calls++; interactions.add(interaction)
        return outcome ?: SignOutcome.Signed(key.sign(message))
    }
}

class TestPins : PinDirectory {
    val peers = mutableMapOf<String, PinnedPeer>()
    /** The store cannot answer now (CR-2): `lookup` says Unavailable, as a production adapter does. */
    var unavailable = false
    override fun pinnedPeer(deviceId: String): PinnedPeer? = peers[deviceId]
    override fun lookup(deviceId: String): PinLookup = if (unavailable) PinLookup.Unavailable else peers[deviceId]?.let { PinLookup.Pinned(it) } ?: PinLookup.Absent
}

class TestRevocations : RevocationView {
    val pending = mutableSetOf<String>()
    var unavailable = false
    override fun isRevocationPending(deviceId: String) = deviceId in pending
    override fun status(deviceId: String): RevocationStatus = if (unavailable) RevocationStatus.Unavailable else if (deviceId in pending) RevocationStatus.Pending else RevocationStatus.Clear
}

/** A scenario: one acceptor device and one dialer device that have pinned each other. */
class Pair2(val limits: TlsAuthLimits = TlsAuthLimits()) {
    val clock = FakeClock()
    val acceptorSigner = TestSigner(); val dialerSigner = TestSigner()
    val acceptorPins = TestPins(); val dialerPins = TestPins()
    val acceptorRevocations = TestRevocations(); val dialerRevocations = TestRevocations()
    val acceptorId = "mac-0001"; val dialerId = "phone-0001"
    val known = KnownSources(limits, clock)
    val budget = SigningBudget(limits, clock, known)
    val admission = ListenerAdmission(limits, clock, known)
    val address = RemoteAddress.of(byteArrayOf(-64, -88, 0, 72))   // 192.168.0.72
    val exporter = ByteArray(32) { it.toByte() }
    val acceptorLeaf = TestKey().publicKey
    val dialerLeaf = TestKey().publicKey

    init {
        acceptorPins.peers[dialerId] = PinnedPeer(dialerId, dialerSigner.publicKey)
        dialerPins.peers[acceptorId] = PinnedPeer(acceptorId, acceptorSigner.publicKey)
    }

    val acceptorEnvironment get() = TlsAuthEnvironment(acceptorId, acceptorSigner.publicKey, acceptorPins, acceptorRevocations, budget, limits, clock)
    val dialerEnvironment get() = TlsAuthEnvironment(dialerId, dialerSigner.publicKey, dialerPins, dialerRevocations,
        SigningBudget(limits, clock, KnownSources(limits, clock)), limits, clock)
    fun acceptorFacts(port: Int = 50001) = TlsFacts(exporter, acceptorLeaf, dialerLeaf, Endpoint(address, port))
    fun dialerFacts(port: Int = 42900) = TlsFacts(exporter, dialerLeaf, acceptorLeaf, Endpoint(RemoteAddress.of(byteArrayOf(-64, -88, 0, -35)), port))
}

fun hello(version: Int = 1, dialer: String, acceptor: String): ByteArray = TlsAuthCodec.encode(TlsAuthFrame.Hello(version, dialer, acceptor))

fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
fun String.unhex() = ByteArray(length / 2) { substring(2 * it, 2 * it + 2).toInt(16).toByte() }

/** Locates a file of the repository by walking up from the module's working directory. */
fun repositoryFile(relative: String): File {
    var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
    while (dir != null) { val f = File(dir, relative); if (f.exists()) return f; dir = dir.parentFile }
    error("repository file not found: $relative")
}

/** A minimal JSON reader for the shared vector file (objects, arrays, strings, numbers, booleans). */
object Json {
    fun parse(text: String): Any? = Parser(text).run { val v = value(); ws(); check(i == s.length); v }
    private class Parser(val s: String) {
        var i = 0
        fun ws() { while (i < s.length && s[i].isWhitespace()) i++ }
        fun value(): Any? {
            ws()
            return when (val c = s[i]) {
                '{' -> { i++; val m = linkedMapOf<String, Any?>(); ws(); if (s[i] == '}') { i++; return m }
                    while (true) { ws(); val k = string(); ws(); check(s[i++] == ':'); m[k] = value(); ws(); if (s[i] == ',') i++ else { check(s[i++] == '}'); return m } }
                    @Suppress("UNREACHABLE_CODE") m }
                '[' -> { i++; val l = mutableListOf<Any?>(); ws(); if (s[i] == ']') { i++; return l }
                    while (true) { l.add(value()); ws(); if (s[i] == ',') i++ else { check(s[i++] == ']'); return l } }
                    @Suppress("UNREACHABLE_CODE") l }
                '"' -> string()
                't' -> { i += 4; true }
                'f' -> { i += 5; false }
                'n' -> { i += 4; null }
                else -> { val st = i; while (i < s.length && (s[i].isDigit() || s[i] == '-' || s[i] == '.')) i++; check(i > st) { "bad json at $st ($c)" }; s.substring(st, i).toLong() }
            }
        }
        fun string(): String {
            check(s[i++] == '"'); val sb = StringBuilder()
            while (s[i] != '"') { if (s[i] == '\\') { i++; when (s[i]) { 'n' -> sb.append('\n'); 'u' -> { sb.append(s.substring(i + 1, i + 5).toInt(16).toChar()); i += 4 } else -> sb.append(s[i]) } } else sb.append(s[i]); i++ }
            i++; return sb.toString()
        }
    }
}
