package dev.bridgey.android

import java.security.MessageDigest
import java.security.SecureRandom

// The phone side (scanner) of QR pairing as a state machine without socket or UI: the scan of docs/QR_PAIRING_V1.md §6.0, §6.4 and
// §6.5 (mode, PRECHECK, trust rules) carried by pair-v1 over TLS (docs/architecture/security/tls13/pairing-tls.md). PairingCoordinator
// runs it on its pairing connection and sends what it returns. The QR v1 SIGMA-I handshake is gone (TLS step 5).

/** The mode of a scan, chosen by the local user before the camera opens (§6.0). Never from the network. */
internal sealed interface QrScanMode {
    data object New : QrScanMode
    /** "Re-pair <Mac>" on that Mac's row: the pin, its stored name and its key at that moment. */
    data class Repair(val target: String, val storedName: String, val pinnedKey: String) : QrScanMode
}

/** A pinned device as the phone sees it (found by UUID value, §4.3 E3). */
internal data class QrPinned(val deviceId: String, val name: String, val identityKey: String)

/** The phone's one pin write (§6.4): `expected` is the state observed when the scan was checked. */
internal data class QrPhonePinWrite(
    val deviceId: String,
    /** Null = absent; otherwise the key that must still be pinned. */
    val expectedKey: String?,
    val identityKey: String,
    val name: String,
    val replaces: Boolean,
)

internal class QrPairingInitiator(
    private val payload: QrPairingV1.Payload,
    private val mode: QrScanMode,
    private val localDeviceId: String,
    private val localName: String,
    /** This phone's identity key, X9.63 (65 bytes). */
    private val identityKey: ByteArray,
    /** DER ECDSA-SHA256 by this phone's identity key, or null when it is unavailable. */
    private val sign: (ByteArray) -> ByteArray?,
    /** A pin looked up by UUID value. */
    private val pinned: (String) -> QrPinned?,
    random: SecureRandom = SecureRandom(),
) {
    sealed interface Precheck {
        /** Dial the Mac whose deviceId has these 16 bytes. */
        data object Ok : Precheck
        /** Mode `new`: this Mac is pinned with another key, or under another spelling (R3, E3). */
        data class AlreadyPaired(val storedName: String) : Precheck
        /** Mode `repair`: the code of another Mac; keep scanning (R4). */
        data object OtherMac : Precheck
    }

    enum class Failure { WRONG_MAC, DECLINED, EXPIRED, BUSY, REJECTED, UNSUPPORTED, PROTOCOL }

    private var expected: QrPinned? = null
    /** The nonce of pair.bind (32 bytes, fresh per scan). */
    private val nonce = ByteArray(32).also(random::nextBytes)

    /** The Mac's deviceId as UUID text (lowercase), from `mid`. */
    val macDeviceId: String = uuidText(payload.macId)

    /** PRECHECK (§6.5): no network traffic before this passes. */
    fun precheck(): Precheck {
        val pin = pinned(macDeviceId)
        return when (mode) {
            is QrScanMode.New -> when {
                pin == null -> Precheck.Ok.also { expected = null }
                // The same UUID under another spelling: never a second pin (E3).
                pin.deviceId != macDeviceId -> Precheck.AlreadyPaired(pin.name)
                // Pinned with another key: mode `new` never replaces (R3).
                !MessageDigest.isEqual(sha256(QrPairingV1.decodeBase64(pin.identityKey, 65..65) ?: ByteArray(0)), payload.macFingerprint) ->
                    Precheck.AlreadyPaired(pin.name)
                else -> Precheck.Ok.also { expected = pin }
            }
            is QrScanMode.Repair ->
                if (!sameUuid(mode.target, macDeviceId)) Precheck.OtherMac
                else Precheck.Ok.also { expected = QrPinned(mode.target, mode.storedName, mode.pinnedKey) }
        }
    }

    // region pair-v1 (docs/architecture/security/tls13/pairing-tls.md)

    sealed interface TlsStep {
        /**
         * pair.offerer verified: send [message] (pair.scanner) and show the check code. [confirmReplace]: a repair with another key; the
         * user confirms the replacement (R3-3) before pair.scanner goes out, so before the Mac shows Accept and writes its pin (PV1-2).
         */
        data class ShowCode(val message: PairTls.Message, val checkCode: Int, val macName: String, val confirmReplace: Boolean = false) : TlsStep
        /** pair.accept verified: write [write], then send [tlsDone]. A replacement was already confirmed at [ShowCode]. */
        data class Write(val write: QrPhonePinWrite) : TlsStep
        data class Fail(val reason: Failure) : TlsStep
    }

    private enum class TlsState { NEW, AWAIT_OFFERER, AWAIT_ACCEPT, DONE, FAILED }
    private var tlsState = TlsState.NEW
    private var tlsExporter = ByteArray(0)
    private var tlsScannerLeaf = ByteArray(0)
    private var tlsOffererLeaf = ByteArray(0)
    private var tlsBinder = ByteArray(0)
    private var tlsTranscript = ByteArray(0)
    private var tlsDoneKey = ByteArray(0)
    private var tlsOfferer: PairTls.Message.Offerer? = null

    private fun tlsInputs(offererKey: ByteArray) = PairTls.Inputs(
        ps = payload.secret, pid = payload.pid, nonce = nonce, exporter = tlsExporter, offererId = macDeviceId, scannerId = localDeviceId.lowercase(),
        offererIdentityKey = offererKey, scannerIdentityKey = identityKey, offererLeaf = tlsOffererLeaf, scannerLeaf = tlsScannerLeaf,
    )

    /** pair.bind (§4 row 1), on a TLS connection whose exporter and leaves are known. The binder does not cover the Mac's identity. */
    fun tlsBind(exporter: ByteArray, scannerLeaf: ByteArray, offererLeaf: ByteArray): PairTls.Message.Bind {
        check(tlsState == TlsState.NEW)
        tlsExporter = exporter; tlsScannerLeaf = scannerLeaf; tlsOffererLeaf = offererLeaf
        tlsBinder = PairTls.binder(tlsInputs(offererKey = ByteArray(0)))
        tlsState = TlsState.AWAIT_OFFERER
        return PairTls.Message.Bind(payload.pid, nonce, localDeviceId.lowercase(), identityKey, shortName(), "android", tlsBinder)
    }

    /** Every pair-v1 message from the Mac, in order. Anything unexpected fails. */
    fun receiveTls(message: PairTls.Message): TlsStep? {
        if (message is PairTls.Message.Reject) {
            return tlsFail(when (message.reason) { "declined" -> Failure.DECLINED; "expired" -> Failure.EXPIRED; "busy" -> Failure.BUSY; else -> Failure.REJECTED })
        }
        return when {
            tlsState == TlsState.AWAIT_OFFERER && message is PairTls.Message.Offerer -> tlsOfferer(message)
            tlsState == TlsState.AWAIT_ACCEPT && message is PairTls.Message.Accept -> tlsAccept(message)
            else -> tlsFail(Failure.PROTOCOL)
        }
    }

    /** pair.done, sent only after the pin write succeeded. */
    fun tlsDone(): PairTls.Message.Done {
        check(tlsState == TlsState.DONE)
        return PairTls.Message.Done(PairTls.scannerMac(tlsDoneKey, tlsTranscript))
    }

    private fun tlsOfferer(message: PairTls.Message.Offerer): TlsStep {
        // §4 row 2: idO = mid in its canonical form (lowercase UUID text, PV1-5), SHA-256(IK_O) = mfp, a valid point, SIG_O over this
        // connection's transcript.
        val idOk = message.offererId == macDeviceId
        if (!idOk || !MessageDigest.isEqual(sha256(message.offererKey), payload.macFingerprint) || !PairTls.isValidPoint(message.offererKey)) {
            return tlsFail(Failure.WRONG_MAC)
        }
        tlsTranscript = PairTls.transcript(tlsInputs(message.offererKey), tlsBinder)
        if (!PairTls.verify(message.offererKey, PairTls.context(PairTls.Role.OFFERER, tlsTranscript), message.signature)) return tlsFail(Failure.WRONG_MAC)
        val signature = sign(PairTls.context(PairTls.Role.SCANNER, tlsTranscript)) ?: return tlsFail(Failure.PROTOCOL)
        tlsDoneKey = PairTls.doneKey(payload.secret, tlsExporter)
        tlsOfferer = message
        tlsState = TlsState.AWAIT_ACCEPT
        val shownName = expected?.name ?: QrPairingNames.display(message.offererName)
        val replaces = mode is QrScanMode.Repair && tlsNewKey(message) != mode.pinnedKey
        return TlsStep.ShowCode(PairTls.Message.Scanner(signature), PairTls.code(tlsDoneKey, tlsTranscript).toInt(), shownName, replaces)
    }

    private fun tlsAccept(message: PairTls.Message.Accept): TlsStep {
        val offerer = tlsOfferer ?: return tlsFail(Failure.PROTOCOL)
        if (!PairTls.equal(PairTls.offererMac(tlsDoneKey, tlsTranscript), message.mac)) return tlsFail(Failure.WRONG_MAC)
        val newKey = tlsNewKey(offerer)
        val pin = expected
        val result = when (mode) {
            is QrScanMode.New ->
                QrPhonePinWrite(pin?.deviceId ?: macDeviceId, pin?.identityKey, newKey, pin?.name ?: QrPairingNames.display(offerer.offererName), replaces = false)
            is QrScanMode.Repair ->
                QrPhonePinWrite(mode.target, mode.pinnedKey, newKey, mode.storedName, replaces = newKey != mode.pinnedKey)
        }
        tlsState = TlsState.DONE
        return TlsStep.Write(result)
    }

    private fun tlsNewKey(offerer: PairTls.Message.Offerer): String = java.util.Base64.getEncoder().encodeToString(offerer.offererKey)

    private fun tlsFail(reason: Failure): TlsStep {
        tlsState = TlsState.FAILED
        return TlsStep.Fail(reason)
    }

    /** 1..64 bytes of valid UTF-8 of the local name. */
    private fun shortName(): String {
        var text = localName.take(64).ifEmpty { "Android" }
        while (text.toByteArray(Charsets.UTF_8).size > 64) text = text.dropLast(1)
        return text
    }

    // endregion

    companion object {
        fun sha256(data: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(data)

        fun sameUuid(a: String, b: String): Boolean =
            QrPairingV1.isUuid(a) && QrPairingV1.isUuid(b) && a.lowercase() == b.lowercase()

        fun uuidText(bytes: ByteArray): String {
            val hex = bytes.joinToString("") { "%02x".format(it) }
            return "${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}"
        }
    }
}

/** Names from ID_M are shown only for a new pairing (R7), without control, format or bidi characters (N11). */
internal object QrPairingNames {
    fun display(name: String, limit: Int = 40): String {
        val cleaned = buildString {
            var i = 0
            while (i < name.length) {
                val cp = name.codePointAt(i)
                when (Character.getType(cp)) {
                    Character.CONTROL.toInt(), Character.FORMAT.toInt(), Character.LINE_SEPARATOR.toInt(), Character.PARAGRAPH_SEPARATOR.toInt() -> Unit
                    else -> appendCodePoint(cp)
                }
                i += Character.charCount(cp)
            }
        }.trim()
        val limited = if (cleaned.codePointCount(0, cleaned.length) > limit) {
            cleaned.substring(0, cleaned.offsetByCodePoints(0, limit - 1)) + "…"
        } else cleaned
        return limited.ifEmpty { "Mac" }
    }
}
