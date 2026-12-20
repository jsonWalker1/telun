import Foundation

/// The largest file the Mac accepts from a peer (files.v1).
let maximumIncomingFileBytes: Int64 = 10 * 1024 * 1024 * 1024

extension FileOfferPayload {
    /// Whether this offer names a transfer the Mac can even consider: a UUID transfer id, a name, a size in range and a
    /// SHA-256 digest of exactly 32 bytes.
    var isWellFormed: Bool {
        UUID(uuidString: transferId) != nil
            && !name.isEmpty
            && (0...maximumIncomingFileBytes).contains(size)
            && Data(base64Encoded: sha256)?.count == 32
    }
}

private extension Session {
    /// A files.* answer that carries only the transfer id (and, for a chunk acknowledgement, the sequence).
    func reply(_ kind: String, transfer: String, sequence: Int64? = nil) {
        send(PairingMessage(kind: kind, sessionId: id, transferId: transfer, sequence: sequence))
    }
}

/// MD-6: files.* is accepted from any connected peer, and every transfer belongs to the authenticated sender. It is looked
/// up as (sender deviceId, transferId), never by transferId alone and never through the routed peer.
extension PairingCoordinator {
    func registerFileRoutes(on router: FeatureRouter<Session>) {
        router.register("files.offer") { [weak self] in try self?.fileOffered($0) }
        router.register("files.chunk") { [weak self] in try self?.fileChunkArrived($0) }
        router.register("files.complete") { [weak self] in try self?.fileCompleted($0) }
        router.register("files.accept", delivery: .signal) { [weak self] in try self?.fileAccepted($0) }
        router.register("files.rejected", delivery: .signal) { [weak self] in self?.fileRejected($0) }
        router.register("files.complete.ack", delivery: .signal) { [weak self] in self?.fileDelivered($0) }
        router.register("files.cancel", delivery: .signal) { [weak self] in self?.fileCancelledByPeer($0) }
        router.register("files.cancel.ack", delivery: .signal) { [weak self] in self?.fileCancelAcknowledged($0) }
        router.register("files.chunk.ack", delivery: .signal) { [weak self] in self?.fileChunkAcknowledged($0) }
    }

    private typealias Inbound = FeatureRouter<Session>.Inbound

    private func transferKey(_ inbound: Inbound) -> FileTransferKey? {
        inbound.message.transferId.map { FileTransferKey(deviceID: inbound.sender, transferID: $0) }
    }

    // MARK: Receiving

    private func fileOffered(_ inbound: Inbound) throws {
        guard let offer = try? JSONDecoder().decode(FileOfferPayload.self, from: inbound.payload), offer.isWellFormed else {
            throw PairingError.invalidMessage
        }
        let (session, sender) = (inbound.session, inbound.sender)
        let syncing = offer.assetKey != nil
        // A Photo Sync send has its own feature flag and goes to the sync folder, not the general receive folder. Mac to Mac
        // also needs this Mac's opt-in, which is off by default.
        let senderAllowed = device(sender).map {
            FileTransferPolicy.allows(local: localProfile.platform, peer: $0.platform, macToMacEnabled: settings.macToMacFilesEnabled)
        } ?? false
        guard senderAllowed, featureEnabled(syncing ? .photoSync : .files, current: session) else {
            session.reply("files.rejected", transfer: offer.transferId)
            sendFeatureState()
            return
        }
        let key = FileTransferKey(deviceID: sender, transferID: offer.transferId)
        guard !incomingFiles.contains(key) else { throw PairingError.invalidMessage }
        let folder = syncing ? settings.syncDirectoryAccess() : settings.receiveDirectoryAccess()
        if let assetKey = offer.assetKey, settings.isAssetSynced(assetKey, directory: folder.url) {
            session.reply("files.rejected", transfer: offer.transferId)
            return
        }
        let transfer: IncomingFileTransfer
        do {
            transfer = try IncomingFileTransfer(offer: IncomingFileOffer(name: offer.name, size: offer.size, sha256: offer.sha256),
                                                directoryAccess: folder, origin: displayName(sender))
        } catch {
            // The folder is gone or the disk is full: this offer ends, the sender hears at once, the session goes on.
            session.reply("files.cancel", transfer: offer.transferId)
            diagnostics.record(category: "transfer", event: "receive_failed", outcome: "local_error")
            return
        }
        incomingFiles.insert(transfer, for: key)
        if let assetKey = offer.assetKey { incomingSyncAssets[key] = (assetKey, offer.mimeType.hasPrefix("video/")) }
        beginFileTransferUI()
        showReceiving(key, transfer, progress: transfer.progressStatus(force: true)!)
        session.reply("files.accept", transfer: offer.transferId)
        NSLog("PLUGIN file accepted name=%@ size=%lld from=%@", transfer.displayName, offer.size, String(inbound.sender.prefix(8)))
    }

    private func showReceiving(_ key: FileTransferKey, _ transfer: IncomingFileTransfer, progress: String) {
        let status = FileTransferText.receiving(transfer.displayName, from: displayName(key.deviceID), progress: progress)
        fileTransferStatus = status
        updateFileTransfer(key, name: transfer.displayName, status: status, active: true, outgoing: false)
    }

    private func fileChunkArrived(_ inbound: Inbound) throws {
        guard let key = transferKey(inbound) else { throw PairingError.invalidMessage }
        guard let transfer = incomingFiles[key] else {
            if cancelledFileTransfers.contains(key) { return }   // a chunk already in flight when the transfer was cancelled
            throw PairingError.invalidMessage
        }
        do {
            guard let sequence = inbound.message.sequence else { throw PairingError.invalidMessage }
            try transfer.append(inbound.payload, sequence: sequence)
            // Cumulative acknowledgement (files.v1 flow control): a Mac sender keeps at most 64 chunks unacknowledged.
            inbound.session.reply("files.chunk.ack", transfer: key.transferID, sequence: sequence)
            if let progress = transfer.progressStatus() { showReceiving(key, transfer, progress: progress) }
        } catch {
            // A chunk that cannot be applied ends this transfer only; the caller counts the message and the session stays.
            cancelFileTransfer(key)
            markFileTransferFinished(key, status: "File could not be received")
            throw error
        }
    }

    private func fileCompleted(_ inbound: Inbound) throws {
        guard let completion = try? JSONDecoder().decode(FileCompletePayload.self, from: inbound.payload) else {
            throw PairingError.invalidMessage
        }
        let key = FileTransferKey(deviceID: inbound.sender, transferID: completion.transferId)
        guard let transfer = incomingFiles.remove(key) else {
            if cancelledFileTransfers.contains(key) { return }
            throw PairingError.invalidMessage
        }
        let syncAsset = incomingSyncAssets.removeValue(forKey: key)
        let destination: URL
        do {
            destination = try transfer.finish(expectedHash: completion.sha256)
        } catch {
            transfer.cancel()
            markTransferCancelled(key)
            inbound.session.reply("files.cancel", transfer: completion.transferId)
            fileTransferStatus = "File verification failed"
            markFileTransferFinished(key, status: "File verification failed")
            throw error
        }
        // From here the file is saved under its final name: nothing below cancels it.
        if let syncAsset { filePlacedBySync(syncAsset, at: destination) }
        let status = FileTransferText.received(transfer.displayName, from: displayName(inbound.sender),
                                               folder: destination.deletingLastPathComponent().path)
        fileTransferStatus = status
        updateFileTransfer(key, name: transfer.displayName, status: status, active: false, outgoing: false)
        inbound.session.reply("files.complete.ack", transfer: completion.transferId)
        if syncAsset == nil { notifyReceivedFile(destination, from: inbound.sender) }
        NSLog("PLUGIN file received name=%@ from=%@", transfer.displayName, String(inbound.sender.prefix(8)))
    }

    /// A Photo Sync file is on disk: remember it in the sync index, and add it to Photos when that is the destination.
    private func filePlacedBySync(_ asset: (assetKey: String, isVideo: Bool), at destination: URL) {
        settings.markAssetSynced(asset.assetKey, directory: destination.deletingLastPathComponent())
        let mode = settings.syncDestination
        guard mode.savesToPhotosLibrary else { return }
        PhotosImport.importAsset(at: destination, isVideo: asset.isVideo) { added in
            if !added {
                NSLog("PLUGIN photo sync: %@ was not added to Photos", destination.lastPathComponent)
            } else if !mode.savesToFolder {
                try? FileManager.default.removeItem(at: destination)
            }
        }
    }

    // MARK: Sending

    private func fileAccepted(_ inbound: Inbound) throws {
        guard let key = transferKey(inbound) else { throw PairingError.invalidMessage }
        if !outgoingFiles.contains(key), cancelledFileTransfers.contains(key) { return }
        guard let transfer = outgoingFiles[key], transfer.beginSending() else { throw PairingError.invalidMessage }
        let (session, sender) = (inbound.session, inbound.sender)
        let peerName = displayName(sender)
        updateFileTransfer(key, name: transfer.displayName, status: FileTransferText.sending(transfer.displayName, to: peerName),
                           active: true, outgoing: true)
        streamFile(
            transfer,
            through: session,
            peerName: peerName,
            status: { [weak self] value in
                guard let self, isStillSending(key, transfer) else { return }
                fileTransferStatus = value
                updateFileTransfer(key, name: transfer.displayName, status: value, active: true, outgoing: true)
            },
            completion: { [weak self, weak session] result in
                // Only this peer's own session counts, the routed peer is irrelevant.
                guard let self, let session, peers.connectedSession(for: sender) === session else { return }
                switch result {
                case let .success(completion):
                    if isStillSending(key, transfer) { session.send(completion) }
                case .failure:
                    guard outgoingFiles[key] === transfer else { return }
                    outgoingFiles.remove(key)
                    let status = transfer.isCancelled ? "Transfer cancelled" : "File transfer to \(peerName) failed"
                    fileTransferStatus = status
                    markFileTransferFinished(key, status: status)
                    if !transfer.isCancelled { fileSendFailed("\(transfer.displayName) was not sent to \(peerName)", to: sender) }
                }
            }
        )
    }

    /// Whether `transfer` is still the live send under `key`: not replaced, not cancelled here, not cancelled by the peer.
    private func isStillSending(_ key: FileTransferKey, _ transfer: OutgoingFileTransfer) -> Bool {
        outgoingFiles[key] === transfer && !transfer.isCancelled && !cancelledFileTransfers.contains(key)
    }

    private func fileRejected(_ inbound: Inbound) {
        guard let key = transferKey(inbound), let transfer = outgoingFiles.remove(key) else { return }
        transfer.cancel()
        markTransferCancelled(key)
        let status = FileTransferText.turnedOff(on: displayName(inbound.sender))
        markFileTransferFinished(key, status: status)
        fileSendFailed(status, to: inbound.sender)
    }

    private func fileDelivered(_ inbound: Inbound) {
        guard let key = transferKey(inbound), let transfer = outgoingFiles.remove(key) else { return }
        outgoingFileSources.removeValue(forKey: key)
        let status = FileTransferText.saved(transfer.displayName, on: displayName(inbound.sender))
        fileTransferStatus = status
        updateFileTransfer(key, name: transfer.displayName, status: status, active: false, outgoing: true)
        NSLog("PLUGIN file sent name=%@ to=%@", transfer.displayName, String(inbound.sender.prefix(8)))
    }

    private func fileChunkAcknowledged(_ inbound: Inbound) {
        guard let key = transferKey(inbound), let sequence = inbound.message.sequence else { return }
        outgoingFiles[key]?.acknowledge(sequence: sequence)
    }

    // MARK: Cancelling

    private func fileCancelledByPeer(_ inbound: Inbound) {
        guard let key = transferKey(inbound) else { return }
        // Only a transfer that exists is remembered as cancelled, so a peer cannot flush the list.
        if incomingFiles.contains(key) || outgoingFiles.contains(key) { markTransferCancelled(key) }
        incomingFiles.remove(key)?.cancel()
        incomingSyncAssets.removeValue(forKey: key)
        let wasSending = outgoingFiles.remove(key).map { $0.cancel(); return true } ?? false
        let status = FileTransferText.cancelled(by: displayName(inbound.sender))
        markFileTransferFinished(key, status: status)
        fileTransferStatus = status
        if wasSending { fileSendFailed(status, to: inbound.sender) }
        inbound.session.reply("files.cancel.ack", transfer: key.transferID)
        NSLog("PLUGIN file cancellation received transfer=%@", String(key.transferID.prefix(8)))
    }

    private func fileCancelAcknowledged(_ inbound: Inbound) {
        guard let key = transferKey(inbound) else { return }
        markFileTransferFinished(key, status: "Transfer cancelled")
    }
}
