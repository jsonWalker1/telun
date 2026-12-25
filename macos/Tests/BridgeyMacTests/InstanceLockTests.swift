import Darwin
import Foundation
import XCTest
@testable import BridgeyMac

/// Single-instance lock (Phase 2 spec 6.2: R-SI1..R-SI14, F6).
final class InstanceLockTests: XCTestCase {
    private var root: String!

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "instance-lock-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: root)
    }

    private var lockPath: String { root + "/Bridgey/instance.lock" }

    private func heldDescriptor(_ outcome: InstanceLock.Outcome, file: StaticString = #filePath, line: UInt = #line) -> Int32 {
        guard case .held(let fd) = outcome else {
            XCTFail("expected held, got \(outcome)", file: file, line: line)
            return -1
        }
        return fd
    }

    // TSI-1..3: one instance holds the lock, the next is refused, and the lock is free after the holder ends

    func testSecondAcquireIsBusyWhileTheFirstHolds() {
        let first = heldDescriptor(InstanceLock.acquire(at: lockPath))
        XCTAssertEqual(InstanceLock.acquire(at: lockPath), .busy)
        XCTAssertEqual(InstanceLock.acquire(at: lockPath), .busy, "still exactly one holder")
        close(first)
    }

    func testTheLockIsFreeAgainWhenTheHolderEnds() {
        let first = heldDescriptor(InstanceLock.acquire(at: lockPath))
        close(first) // what the kernel does when the process ends, crash or kill -9 included
        let second = heldDescriptor(InstanceLock.acquire(at: lockPath))
        close(second)
    }

    func testTheFolderIsCreatedWithTheOwnerOnlyMode() throws {
        close(heldDescriptor(InstanceLock.acquire(at: lockPath)))
        let attributes = try FileManager.default.attributesOfItem(atPath: root + "/Bridgey")
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        let file = try FileManager.default.attributesOfItem(atPath: lockPath)
        XCTAssertEqual((file[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    // TSI-10: fail-closed

    func testALockFileThatIsASymlinkFails() throws {
        try FileManager.default.createDirectory(atPath: root + "/Bridgey", withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let target = root + "/elsewhere"
        FileManager.default.createFile(atPath: target, contents: nil)
        try FileManager.default.createSymbolicLink(atPath: lockPath, withDestinationPath: target)
        XCTAssertEqual(InstanceLock.acquire(at: lockPath), .failed(.fileUnsafe))
    }

    func testAFolderThatIsASymlinkFails() throws {
        let real = root + "/real"
        try FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(atPath: root + "/Bridgey", withDestinationPath: real)
        guard case .failed = InstanceLock.acquire(at: lockPath) else { return XCTFail("a symlinked folder must fail") }
    }

    func testAFolderOthersCanWriteToFails() throws {
        try FileManager.default.createDirectory(atPath: root + "/Bridgey", withIntermediateDirectories: false, attributes: [.posixPermissions: 0o702])
        chmod(root + "/Bridgey", 0o702)
        XCTAssertEqual(InstanceLock.acquire(at: lockPath), .failed(.directoryUnsafe))
        chmod(root + "/Bridgey", 0o720)
        XCTAssertEqual(InstanceLock.acquire(at: lockPath), .failed(.directoryUnsafe), "group write counts too")
    }

    func testANonRegularLockFileFails() throws {
        try FileManager.default.createDirectory(atPath: root + "/Bridgey", withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(atPath: lockPath, withIntermediateDirectories: false)
        guard case .failed = InstanceLock.acquire(at: lockPath) else { return XCTFail("a directory in place of the file must fail") }
    }

    func testAFailureMessageNamesNoPathAndNoErrno() {
        let failures: [InstanceLock.Failure] = [.noHome, .directory(errno: EACCES), .directoryUnsafe, .file(errno: EACCES), .fileUnsafe, .lock(errno: ENOLCK), .restartTimeout]
        for failure in failures {
            XCTAssertFalse(failure.message.contains(root))
            XCTAssertFalse(failure.message.contains("errno"))
            XCTAssertFalse(failure.message.isEmpty)
        }
    }

    // TSI-23/24: restart

    func testARestartGivesUpAfterTheWaitAndNeverTakesTheLockFromAHolder() {
        let holder = heldDescriptor(InstanceLock.acquire(at: lockPath))
        let started = Date()
        XCTAssertEqual(InstanceLock.acquire(at: lockPath, restartWait: 0.3), .failed(.restartTimeout))
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.3)
        XCTAssertEqual(InstanceLock.acquire(at: lockPath), .busy, "the holder kept it")
        close(holder)
    }

    func testARestartTakesTheLockOnceTheOldInstanceReleasesIt() {
        let holder = heldDescriptor(InstanceLock.acquire(at: lockPath))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { close(holder) }
        let next = heldDescriptor(InstanceLock.acquire(at: lockPath, restartWait: 5))
        close(next)
    }

    // TSI-18: the contract path

    func testTheContractPathIsFixedAndIgnoresHome() throws {
        let original = getenv("HOME").map { String(cString: $0) }
        defer { if let original { setenv("HOME", original, 1) } }
        let expected = try XCTUnwrap(InstanceLock.contractPath())
        setenv("HOME", "/tmp/not-the-home", 1)
        XCTAssertEqual(InstanceLock.contractPath(), expected)
        XCTAssertTrue(expected.hasSuffix("/Library/Application Support/Bridgey/instance.lock"))
        XCTAssertFalse(expected.contains("not-the-home"))
    }

    func testTheLockFileIsInformativeOnly() throws {
        close(heldDescriptor(InstanceLock.acquire(at: lockPath)))
        let text = try String(contentsOfFile: lockPath, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("pid="))
        // garbage content must not change the decision
        try "garbage\u{0}\u{1b}[31m".write(toFile: lockPath, atomically: false, encoding: .utf8)
        close(heldDescriptor(InstanceLock.acquire(at: lockPath)))
    }
}
