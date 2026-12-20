import XCTest
@testable import BridgeyMac

final class NotificationHistoryRulesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000)

    private func item(_ id: String, age: TimeInterval = 0, device: String? = nil, title: String = "t") -> NotificationHistoryItem {
        NotificationHistoryItem(id: id, packageName: "p", applicationName: "A", title: title, text: "x",
                                receivedAt: now.addingTimeInterval(-age), deviceId: device)
    }

    func testTheNewestComeFirst() {
        let items = NotificationHistoryRules.pruned([item("old", age: 50), item("new", age: 1), item("mid", age: 10)], now: now)
        XCTAssertEqual(items.map(\.id), ["new", "mid", "old"])
    }

    func testAWeekOldItemsGo() {
        let items = NotificationHistoryRules.pruned([item("stale", age: NotificationHistoryRules.maximumAge + 1),
                                                     item("edge", age: NotificationHistoryRules.maximumAge)], now: now)
        XCTAssertEqual(items.map(\.id), ["edge"])
    }

    func testOnlyTheLatestTwoHundredStay() {
        let many = (0..<(NotificationHistoryRules.maximumItems + 5)).map { item("n\($0)", age: TimeInterval($0)) }
        let kept = NotificationHistoryRules.pruned(many, now: now)
        XCTAssertEqual(kept.count, NotificationHistoryRules.maximumItems)
        XCTAssertEqual(kept.first?.id, "n0")
        XCTAssertEqual(kept.last?.id, "n\(NotificationHistoryRules.maximumItems - 1)")
    }

    func testAnUpdatedNotificationReplacesItsEarlierSelf() {
        let updated = item("same", age: 0, title: "Updated")
        let items = NotificationHistoryRules.adding(updated, to: [item("same", age: 10, title: "Original"), item("other", age: 5)], now: now)
        XCTAssertEqual(items.map(\.id), ["same", "other"])
        XCTAssertEqual(items.first?.title, "Updated")
    }

    func testForgettingAPhoneKeepsOthersAndUnattributedItems() {
        let items = NotificationHistoryRules.removing(device: "a", from: [item("1", device: "a"), item("2", device: "b"), item("3")])
        XCTAssertEqual(items.map(\.id), ["2", "3"])
    }
}

final class NotificationHistoryStoreTests: XCTestCase {
    private var directory: URL!
    private var file: URL { directory.appendingPathComponent("history.json") }
    private let now = Date(timeIntervalSince1970: 3_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func item(_ id: String, device: String? = nil) -> NotificationHistoryItem {
        NotificationHistoryItem(id: id, packageName: "p", applicationName: "A", title: "t", text: "x", receivedAt: now, deviceId: device)
    }

    func testWhatIsRecordedIsThereAfterARestart() {
        _ = NotificationHistoryStore(fileURL: file).record(item("a"), in: [], now: now)
        XCTAssertEqual(NotificationHistoryStore(fileURL: file).load(now: now).map(\.id), ["a"])
    }

    func testTheFileIsPrivate() throws {
        _ = NotificationHistoryStore(fileURL: file).record(item("a"), in: [], now: now)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testClearingLeavesNothing() {
        let store = NotificationHistoryStore(fileURL: file)
        _ = store.record(item("a"), in: [], now: now)
        store.clear()
        XCTAssertTrue(store.load(now: now).isEmpty)
    }

    func testAMissingOrBrokenFileIsAnEmptyHistory() throws {
        XCTAssertTrue(NotificationHistoryStore(fileURL: file).load(now: now).isEmpty)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        XCTAssertTrue(NotificationHistoryStore(fileURL: file).load(now: now).isEmpty)
    }

    func testLoadingDropsWhatExpiredAndRewritesTheFile() throws {
        let store = NotificationHistoryStore(fileURL: file)
        _ = store.record(item("a"), in: [], now: now)
        let later = now.addingTimeInterval(NotificationHistoryRules.maximumAge + 1)
        XCTAssertTrue(store.load(now: later).isEmpty)
        XCTAssertEqual(try JSONDecoder().decode([NotificationHistoryItem].self, from: Data(contentsOf: file)).count, 0)
    }

    func testItemsSavedBeforeTheDeviceFieldStillDecodeAndSurviveAForget() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = #"[{"id":"old","packageName":"p","applicationName":"A","title":"t","text":"x","receivedAt":\#(now.timeIntervalSinceReferenceDate)}]"#
        try Data(legacy.utf8).write(to: file)
        let store = NotificationHistoryStore(fileURL: file)
        var items = store.load(now: now)
        XCTAssertNil(items.first?.deviceId)
        items = store.record(item("a", device: "samsung"), in: items, now: now)
        items = store.record(item("b", device: "pixel"), in: items, now: now)
        items = store.removeDevice("samsung", in: items)
        XCTAssertEqual(Set(items.map(\.id)), ["old", "b"])
        XCTAssertEqual(Set(store.load(now: now).map(\.id)), ["old", "b"])
    }

    func testForgettingAPhoneWithNoItemsWritesNothing() {
        let store = NotificationHistoryStore(fileURL: file)
        _ = store.removeDevice("nobody", in: [item("a")])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}
