package dev.bridgey.android

import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.UUID

// QR PAIRING V1 PHASE 2 - the phone side (initiator) of docs/QR_PAIRING_V1.md §6.0, §6.4 and §6.5 as a
// state machine without socket or UI. PairingCoordinator runs it on its QR dial: it hands it every
// strictly decoded qrpair.* message and sends what it returns. All cryptography is the phase 1 core
// (QrPairingV1); nothing here derives anything of its own.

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

/** What the phone needs to continue as the v1 session after M6 (§5.5, decision B). */
internal class QrHandOver(val macDeviceId: String, val macName: String, val identityKey: String, val sessionId: String, val sessionKey: ByteArray)

/**
 * The values one handshake takes fresh: its id, the phone's ephemeral ECDH key pair and its nonce. Production
 * always uses [generate]; a test may supply fixed values.
 */
internal class QrInitiatorValues(val handshakeId: String, val ephemeral: KeyPair, val nonce: ByteArray) {
    companion object {
        fun generate(random: SecureRandom): QrInitiatorValues = QrInitiatorValues(
            UUID.randomUUID().toString().lowercase(),
            KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1"), random) }.generateKeyPair(),
            ByteArray(32).also(random::nextBytes),
        )
    }
}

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
    private val random: SecureRandom = SecureRandom(),
    private val fresh: QrInitiatorValues = QrInitiatorValues.generate(random),
) {
    sealed interface Precheck {
        /** Dial the Mac whose deviceId has these 16 bytes. */
        data object Ok : Precheck
        /** Mode `new`: this Mac is pinned with another key, or under another spelling (R3, E3). */
        data class AlreadyPaired(val storedName: String) : Precheck
        /** Mode `repair`: the code of another Mac; keep scanning (R4). */
        data object OtherMac : Precheck
    }

    sealed interface Step {
        data class Send(val message: QrPairingMessage) : Step
        /** M3 verified, M4 sent: show the check code (AWAIT_DONE). */
        data class ShowCode(val message: QrPairingMessage, val checkCode: Int, val macName: String) : Step
        /** M5 verified: write [write], then send [m6]. `confirm` = ask the user first (CONFIRM_REPLACE, R3-3). */
        data class Write(val write: QrPhonePinWrite, val confirm: Boolean) : Step
        data class Fail(val reason: Failure) : Step
    }

    enum class Failure { WRONG_MAC, DECLINED, EXPIRED, BUSY, REJECTED, UNSUPPORTED, PROTOCOL }

    private enum class State { NEW, AWAIT_RESP, AWAIT_MAC_AUTH, AWAIT_DONE, DONE, FAILED }

    val handshakeId: String = fresh.handshakeId
    private var state = State.NEW
    private var expected: QrPinned? = null
    private val ephemeral = fresh.ephemeral
    private val nonce = fresh.nonce
    private val context = QrPairingV1.context(payload.pid, payload.macId, payload.macFingerprint, handshakeId)
    private val early = QrPairingV1.EarlySecret(payload.secret)
    private var t1 = ByteArray(0)
    private var t2 = ByteArray(0)
    private var t3 = ByteArray(0)
    private var t4 = ByteArray(0)
    private var th4 = ByteArray(0)
    private var keys: QrPairingV1.Handshake? = null
    private var mac: QrPairingV1.Authentication? = null
    private var write: QrPhonePinWrite? = null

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

    /** M1 (computed before connecting, N4). */
    fun m1(): QrPairingMessage {
        check(state == State.NEW)
        val eP = ephemeralPublic()
        val binder = early.binder(context, eP, nonce)
        t1 = QrPairingV1.item(0x10, eP) + QrPairingV1.item(0x11, nonce) + QrPairingV1.item(0x12, binder)
        state = State.AWAIT_RESP
        return QrPairingMessage.Initiate(handshakeId, payload.pid, eP, nonce, binder)
    }

    /** Every message from the Mac, in order (§6.5). Anything unexpected fails. */
    fun receive(message: QrPairingMessage): Step? {
        if (message.handshakeId != handshakeId) return fail(Failure.PROTOCOL)
        if (message is QrPairingMessage.Reject) {
            return fail(
                when (message.reason) {
                    QrPairingMessage.RejectReason.DECLINED -> Failure.DECLINED
                    QrPairingMessage.RejectReason.EXPIRED_OR_UNKNOWN -> Failure.EXPIRED
                    QrPairingMessage.RejectReason.BUSY -> Failure.BUSY
                    QrPairingMessage.RejectReason.UNSUPPORTED -> Failure.UNSUPPORTED
                    QrPairingMessage.RejectReason.FAILED -> Failure.REJECTED
                },
            )
        }
        return when {
            state == State.AWAIT_RESP && message is QrPairingMessage.Response -> {
                val z = QrPairingV1.sharedSecret(ephemeral.private, message.ephemeralKey) ?: return fail(Failure.WRONG_MAC)
                t2 = QrPairingV1.item(0x20, message.ephemeralKey) + QrPairingV1.item(0x21, message.nonce)
                keys = early.handshake(z, QrPairingV1.transcriptHash(context, t1, t2))
                state = State.AWAIT_MAC_AUTH
                null
            }
            state == State.AWAIT_MAC_AUTH && message is QrPairingMessage.MacAuth -> macAuth(message)
            state == State.AWAIT_DONE && message is QrPairingMessage.Done -> done(message)
            else -> fail(Failure.PROTOCOL)
        }
    }

    /** M6, sent only after the pin write succeeded. */
    fun m6(): QrPairingMessage {
        val keys = checkNotNull(keys)
        check(state == State.DONE)
        val doneM = keys.doneMac(th4)
        val th5 = QrPairingV1.transcriptHash(context, t1, t2, t3, t4, QrPairingV1.item(0x50, doneM))
        return QrPairingMessage.Done(handshakeId, keys.donePhone(th4, th5))
    }

    fun handOver(): QrHandOver {
        val keys = checkNotNull(keys)
        val write = checkNotNull(write)
        return QrHandOver(write.deviceId, write.name, write.identityKey, keys.sessionId(th4), keys.sessionKey(th4))
    }

    private fun macAuth(message: QrPairingMessage.MacAuth): Step {
        val keys = keys ?: return fail(Failure.PROTOCOL)
        val plaintext = QrPairingV1.open(message.record, keys.macToPhone, QrPairingV1.macAuthAad(payload.pid)) ?: return fail(Failure.WRONG_MAC)
        val auth = QrPairingV1.parseAuthentication(plaintext, mac = true) ?: return fail(Failure.WRONG_MAC)
        // §4.3: ID_M = mid by UUID value, SHA-256(IK_M) = mfp, SIG_M, FIN_M.
        val idOk = QrPairingV1.uuidBytes(auth.deviceId)?.let { MessageDigest.isEqual(it, payload.macId) } == true
        val keyOk = MessageDigest.isEqual(sha256(auth.identityKey), payload.macFingerprint)
        val signed = QrPairingV1.signatureInput(mac = true, QrPairingV1.transcriptHash(context, t1, t2, auth.identityItems))
        val finOk = QrPairingV1.macEquals(
            QrPairingV1.mac(keys.macToPhone.finishedKey, QrPairingV1.transcriptHash(context, t1, t2, auth.identityItems, auth.signatureItem)),
            auth.finished,
        )
        if (!idOk || !keyOk || !QrPairingV1.verifySignature(auth.identityKey, signed, auth.signature) || !finOk) return fail(Failure.WRONG_MAC)
        mac = auth
        t3 = plaintext
        val name = localName.take(64).ifEmpty { "Android" }.toByteArray(Charsets.UTF_8).let { bytes ->
            // 1..64 bytes of valid UTF-8: shorten by characters until it fits.
            var text = String(bytes, Charsets.UTF_8)
            while (text.toByteArray(Charsets.UTF_8).size > 64) text = text.dropLast(1)
            text.toByteArray(Charsets.UTF_8)
        }
        val idP = QrPairingV1.item(0x40, localDeviceId.lowercase().toByteArray(Charsets.US_ASCII)) + QrPairingV1.item(0x41, name) +
            QrPairingV1.item(0x42, identityKey) + QrPairingV1.item(0x45, "android".toByteArray(Charsets.US_ASCII))
        val signature = sign(QrPairingV1.signatureInput(mac = false, QrPairingV1.transcriptHash(context, t1, t2, t3, idP)))
            ?: return fail(Failure.PROTOCOL)
        val sigP = QrPairingV1.item(0x43, signature)
        val finP = QrPairingV1.item(0x44, QrPairingV1.mac(keys.phoneToMac.finishedKey, QrPairingV1.transcriptHash(context, t1, t2, t3, idP, sigP)))
        t4 = idP + sigP + finP
        th4 = QrPairingV1.transcriptHash(context, t1, t2, t3, t4)
        val record = QrPairingV1.OneShotSealer(keys.phoneToMac).seal(t4, QrPairingV1.phoneAuthAad(payload.pid))
        state = State.AWAIT_DONE
        val shownName = expected?.name ?: QrPairingNames.display(auth.name)
        return Step.ShowCode(QrPairingMessage.PhoneAuth(handshakeId, record), keys.checkCode(th4), shownName)
    }

    private fun done(message: QrPairingMessage.Done): Step {
        val keys = keys ?: return fail(Failure.PROTOCOL)
        val auth = mac ?: return fail(Failure.PROTOCOL)
        if (!QrPairingV1.macEquals(keys.doneMac(th4), message.mac)) return fail(Failure.WRONG_MAC)
        val newKey = java.util.Base64.getEncoder().encodeToString(auth.identityKey)
        val pin = expected
        val result = when (mode) {
            is QrScanMode.New ->
                // Absent, or the pinned key that equals mfp (PRECHECK): a refresh, never a replacement (R3).
                QrPhonePinWrite(pin?.deviceId ?: auth.deviceId, pin?.identityKey, newKey, pin?.name ?: QrPairingNames.display(auth.name), replaces = false)
            is QrScanMode.Repair ->
                QrPhonePinWrite(mode.target, mode.pinnedKey, newKey, mode.storedName, replaces = newKey != mode.pinnedKey)
        }
        write = result
        state = State.DONE
        return Step.Write(result, confirm = result.replaces)
    }

    private fun fail(reason: Failure): Step {
        state = State.FAILED
        return Step.Fail(reason)
    }

    // region pair-v1: the same scan over TLS (docs/architecture/security/tls13/pairing-tls.md)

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
        // §4 row 2: idO = mid by UUID value, SHA-256(IK_O) = mfp, a valid point, SIG_O over this connection's transcript.
        val idOk = QrPairingV1.uuidBytes(message.offererId)?.let { MessageDigest.isEqual(it, payload.macId) } == true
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
        write = result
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

    private fun ephemeralPublic(): ByteArray {
        val point = (ephemeral.public as ECPublicKey).w
        return byteArrayOf(4) + fixed(point.affineX) + fixed(point.affineY)
    }

    companion object {
        fun sha256(data: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(data)

        fun sameUuid(a: String, b: String): Boolean =
            QrPairingV1.isUuid(a) && QrPairingV1.isUuid(b) && a.lowercase() == b.lowercase()

        fun uuidText(bytes: ByteArray): String {
            val hex = bytes.joinToString("") { "%02x".format(it) }
            return "${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}"
        }

        private fun fixed(value: java.math.BigInteger): ByteArray {
            val raw = value.toByteArray()
            return when {
                raw.size == 32 -> raw
                raw.size > 32 -> raw.copyOfRange(raw.size - 32, raw.size)
                else -> ByteArray(32 - raw.size) + raw
            }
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
