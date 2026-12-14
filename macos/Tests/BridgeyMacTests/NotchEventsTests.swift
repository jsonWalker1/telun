import XCTest
@testable import BridgeyMac

/// Notch N2: which short moments two successive states produce, and what the wings show.
final class NotchEventsTests: XCTestCase {
    private func device(_ id: String, _ name: String, battery: Int? = nil) -> DeviceState {
        let item = DeviceListItem(deviceID: id, name: name, platform: .android, kind: .phone, isConnected: true)
        return DeviceState(item: item, canRepair: false, isRouted: false, transport: nil, bluetoothNote: nil,
                           battery: battery.map { .value(RemoteBatteryStatus(level: $0, isCharging: false)) } ?? .waiting,
                           storage: .off, memory: .off, cpu: .off, temperature: .off, carriesLegacyFeatures: false,
                           commands: [], quickActionsTurnedOff: false)
    }

    private func transfer(_ percent: Int?, id: String = "t1", outgoing: Bool = true) -> TransferSummary {
        TransferSummary(id: id, name: "a.pdf", peerName: "Galaxy S23", outgoing: outgoing, percent: percent)
    }

    func testLaunchIsNotAnArrivalButANewDeviceIs() {
        var state = AppState()
        state.devices = [device("p", "Galaxy S23")]
        XCTAssertEqual(NotchEvents.diff(from: nil, to: state), [])
        var next = state
        next.devices.append(device("q", "Pixel 8", battery: 80))
        XCTAssertEqual(NotchEvents.diff(from: state, to: next), [.arrive(name: "Pixel 8", battery: 80)])
        XCTAssertEqual(NotchEvents.diff(from: next, to: next), [])
    }

    func testEveryClipboardArrivalIsAMoment() {
        var old = AppState()
        old.clipboardArrival = ClipboardArrival(count: 1, deviceName: "Galaxy S23")
        var new = old
        XCTAssertEqual(NotchEvents.diff(from: old, to: new), [])
        new.clipboardArrival = ClipboardArrival(count: 2, deviceName: "Galaxy S23")
        XCTAssertEqual(NotchEvents.diff(from: old, to: new), [.clipboard(from: "Galaxy S23")])
    }

    func testEveryAlertingMessageIsAMomentWithAppAndSenderOnly() {
        var old = AppState()
        old.notificationArrival = NotificationArrival(count: 3, appName: "WhatsApp", sender: "Jana")
        var new = old
        XCTAssertEqual(NotchEvents.diff(from: old, to: new), [])
        new.notificationArrival = NotificationArrival(count: 4, appName: "WhatsApp", sender: "Petr")
        XCTAssertEqual(NotchEvents.diff(from: old, to: new), [.message(app: "WhatsApp", sender: "Petr")])
        XCTAssertEqual(NotchCompactContent(.message(app: "WhatsApp", sender: "Petr")).transient, .message)
        XCTAssertEqual(NotchTransient.message.duration, 2.4)
    }

    func testOnlyATransferThatReachedTheEndSaysSent() {
        var old = AppState()
        old.activeTransfer = transfer(100)
        XCTAssertEqual(NotchEvents.diff(from: old, to: AppState()), [.finished(outgoing: true, name: "a.pdf", peer: "Galaxy S23")])
        old.activeTransfer = transfer(40)
        XCTAssertEqual(NotchEvents.diff(from: old, to: AppState()), [], "a cancelled or failed transfer says nothing here")
        var still = AppState()
        still.activeTransfer = transfer(60)
        XCTAssertEqual(NotchEvents.diff(from: old, to: still), [], "progress is not an event")
    }

    func testThePercentIsReadFromTheStatusLine() {
        XCTAssertEqual(TransferSummary.percent(in: "Sending a.pdf → S23: 42% · 3 MB / 7 MB · 1 MB/s · 4 sec left"), 42)
        XCTAssertEqual(TransferSummary.percent(in: "Receiving a.pdf ← S23: 100% · 7 MB / 7 MB"), 100)
        XCTAssertNil(TransferSummary.percent(in: "Waiting for Galaxy S23…"))
        XCTAssertEqual(TransferSummary.percent(in: FileTransferText.verifying("a.pdf", on: "S23")), 100,
                       "the receiver's check comes after the last byte: a transfer ending there finished")
    }

    func testATransferShowsUnderATransientAndAboveMedia() {
        var inputs = NotchInputs(transferring: true, mediaPlaying: true)
        XCTAssertEqual(inputs.resolve, .transfer)
        inputs.transient = .clipboard
        XCTAssertEqual(inputs.resolve, .clipboard)
        inputs.transient = nil
        inputs.call = .active
        XCTAssertEqual(inputs.resolve, .call, "a transfer never hides a call")
        XCTAssertEqual(NotchTransient.sent.duration, 1.6)
        XCTAssertEqual(NotchTransient.arrive.duration, 2.4)
        XCTAssertEqual(NotchTransient.clipboard.duration, 60, "the clipboard moment stays a minute")
    }

    func testEveryMomentHasWordsForVoiceOver() {
        XCTAssertEqual(NotchCompactContent(.arrive(name: "Galaxy S23", battery: nil)).announcement, "Galaxy S23 connected")
        XCTAssertEqual(NotchCompactContent(.finished(outgoing: false, name: "a.pdf", peer: "S23")).announcement, "a.pdf received from S23")
    }

    func testASavedFileIsReceivedEvenWithoutSeenProgressAndOnlyOnce() {
        let old = AppState()
        var new = AppState()
        new.recentFiles = [RecentFile(url: URL(fileURLWithPath: "/tmp/a.pdf"), from: "S23", at: Date())]
        XCTAssertEqual(NotchEvents.diff(from: old, to: new), [.finished(outgoing: false, name: "a.pdf", peer: "S23")])
        XCTAssertEqual(NotchEvents.diff(from: new, to: new), [])
        XCTAssertEqual(NotchEvents.diff(from: new, to: old), [], "a file that went away is no arrival")
    }

    @MainActor
    func testTheLatchMarksArrivalsNotProgressOrEndings() {
        XCTAssertTrue(NotchCompactModel.latches(.message(app: "WhatsApp", sender: "Jana")))
        XCTAssertTrue(NotchCompactModel.latches(.clipboard(from: "S23")))
        XCTAssertTrue(NotchCompactModel.latches(.finished(outgoing: false, name: "a.pdf", peer: "S23")))
        XCTAssertFalse(NotchCompactModel.latches(.finished(outgoing: true, name: "a.pdf", peer: "S23")))
        XCTAssertFalse(NotchCompactModel.latches(.transfer(name: "a.pdf", outgoing: false, percent: 40)))
        XCTAssertFalse(NotchCompactModel.latches(.callEnded(title: "Call ended", who: "Jana")))
    }

    func testAReceivedFileStaysLongEnoughToDragIt() {
        XCTAssertEqual(NotchCompactContent.finished(outgoing: false, name: "a", peer: "b").transient, .received)
        XCTAssertEqual(NotchTransient.received.duration, 4)
        XCTAssertEqual(NotchTransient.received.state, .sent)
    }

    @MainActor
    func testMusicIsAQuietStateNotAMoment() {
        let media = NotchCompactContent.media(artwork: nil, title: "Song")
        XCTAssertNil(media.transient, "music stays while it plays, it doesn't time out")
        XCTAssertFalse(NotchCompactModel.latches(media))
        XCTAssertEqual(media.announcement, "Playing Song")
        var inputs = NotchInputs()
        inputs.mediaPlaying = true
        XCTAssertEqual(inputs.resolve, .media)
        inputs.transient = .message
        XCTAssertEqual(inputs.resolve, .message, "a moment shows over the music, then the music comes back")
    }

    @MainActor
    func testUnreadDotIsTheQuietestState() {
        XCTAssertNil(NotchCompactContent.unread.transient)
        XCTAssertFalse(NotchCompactModel.latches(.unread))
        var inputs = NotchInputs()
        inputs.unread = true
        XCTAssertEqual(inputs.resolve, .unread)
        // TLS-30: a device that forgot this Mac is shown over the unread dot, never over music, a call or the overview.
        inputs.attention = true
        XCTAssertEqual(inputs.resolve, .attention)
        inputs.mediaPlaying = true
        XCTAssertEqual(inputs.resolve, .media)
        inputs.mediaPlaying = false
        inputs.attention = false
        inputs.mediaPlaying = true
        XCTAssertEqual(inputs.resolve, .media, "music wins over the dot")
        inputs.mediaPlaying = false
        inputs.overviewOpen = true
        XCTAssertEqual(inputs.resolve, .overview)
    }
}
