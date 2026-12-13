import CryptoKit
import Foundation
import XCTest
@testable import BridgeyMac

/// C2.9: the tests that must run in RELEASE builds too (no DEBUG-only API): the main-thread boundary (F7), refresh against rotation (N3) and the wait cycle. The suites that use the
/// registry's DEBUG-only test seam are compiled out of release test runs (`#if DEBUG`).
final class MainThreadConfinementTests: XCTestCase {
    private let ownKey = P256.Signing.PrivateKey().publicKey.x963Representation

    // MARK: C2.9 N3 (macOS): refresh and rotate are serialized by the main-thread turn, so a read can never be overtaken by a rotation

    func testARefreshFromAnotherThreadDuringARotationReadsOnlyAfterTheRotationCommitted() {
        let old = ownKey, fresh = P256.Signing.PrivateKey().publicKey.x963Representation
        var current: IdentityRead = .present(old); var committed = false
        var readsSawCommitted: [Bool] = []
        let lifecycle = TlsIdentityLifecycle(read: { readsSawCommitted.append(committed); return current }, store: nil)
        let started = DispatchSemaphore(value: 0); let refreshed = expectation(description: "background refresh")
        var backgroundResult: TlsIdentityState?
        let result = lifecycle.rotate(abortSessions: {}, replace: {
            DispatchQueue.global().async { started.signal(); backgroundResult = lifecycle.refresh(); refreshed.fulfill() }
            started.wait()                                                    // the refresh is on its way to the main thread, which is busy with this rotation
            current = .present(fresh); return current
        }, prove: { _ in true }, publish: { _ in committed = true })
        XCTAssertEqual(result, .completed)
        wait(for: [refreshed], timeout: 10)
        XCTAssertEqual(readsSawCommitted, [false, true], "the only read of the refresh happened AFTER the commit: it cannot be a stale read")
        XCTAssertEqual(backgroundResult, .active); XCTAssertEqual(lifecycle.liveKeyIfActive(), fresh)
    }

    func testRefreshReadsNothingWhileARotationIsRunning() {
        var reads = 0; let key = ownKey
        let lifecycle = TlsIdentityLifecycle(read: { reads += 1; return .present(key) }, store: nil)
        let before = reads; var during: TlsIdentityState?; var readsDuring = -1
        _ = lifecycle.rotate(abortSessions: {}, replace: { during = lifecycle.refresh(); readsDuring = reads - before; return .present(P256.Signing.PrivateKey().publicKey.x963Representation) }, prove: { _ in true })
        XCTAssertEqual(during, .rotating); XCTAssertEqual(readsDuring, 0, "no identity read while ROTATING")
    }

    // MARK: C2.9 F7: MainThreadConfinement.read has no closure-lifetime trap and never runs a body after the caller took the fallback

    private final class RunLog {
        private let lock = NSLock(); private var runs: [Int: Int] = [:]
        func ran(_ id: Int) { lock.lock(); runs[id, default: 0] += 1; lock.unlock() }
        func count(_ id: Int) -> Int { lock.lock(); defer { lock.unlock() }; return runs[id] ?? 0 }
        var total: Int { lock.lock(); defer { lock.unlock() }; return runs.values.reduce(0, +) }
    }

    /// Runs `perThread` reads on each of `threads` background threads while the test's main thread spins its run loop in `wait(for:)`. Returns every result in call order per id.
    private func hammer(threads: Int, perThread: Int, log: RunLog, timeout: TimeInterval?) -> [Int: Int] {
        let saved = MainThreadConfinement.readTimeout; if let timeout { MainThreadConfinement.readTimeout = timeout }; defer { MainThreadConfinement.readTimeout = saved }
        let lock = NSLock(); var results: [Int: Int] = [:]
        let group = DispatchGroup()
        for t in 0..<threads {
            group.enter()
            Thread.detachNewThread {
                for i in 0..<perThread {
                    let id = t * perThread + i
                    let value = MainThreadConfinement.read(fallback: -1) { log.ran(id); return id }
                    lock.lock(); results[id] = value; lock.unlock()
                }
                group.leave()
            }
        }
        let done = expectation(description: "hammer"); group.notify(queue: .global()) { done.fulfill() }
        wait(for: [done], timeout: 120)
        let drained = expectation(description: "main drained"); DispatchQueue.main.async { drained.fulfill() }; wait(for: [drained], timeout: 30)
        lock.lock(); defer { lock.unlock() }; return results
    }

    func testManyConcurrentBackgroundReadsRunEachBodyExactlyOnceWithTheRightResult() {
        let log = RunLog(); let results = hammer(threads: 8, perThread: 4000, log: log, timeout: nil)
        XCTAssertEqual(results.count, 32_000)
        for (id, value) in results { XCTAssertEqual(value, id); XCTAssertEqual(log.count(id), 1, "body \(id) ran exactly once") }
        XCTAssertEqual(log.total, 32_000)
    }

    func testAtTheTimeoutBoundaryABodyNeverRunsAfterTheFallbackAndNeverRunsTwice() {
        // A busy main thread and a tiny timeout: some reads time out (fallback), some win the claim just as the timeout fires. Both must be consistent.
        let busy = expectation(description: "busy main work"); busy.expectedFulfillmentCount = 1
        let blocks = 3000
        for i in 0..<blocks { DispatchQueue.main.async { let until = DispatchTime.now().uptimeNanoseconds + 300_000; while DispatchTime.now().uptimeNanoseconds < until {}; if i == blocks - 1 { busy.fulfill() } } }
        let log = RunLog(); let results = hammer(threads: 6, perThread: 1500, log: log, timeout: 0.0002)
        wait(for: [busy], timeout: 60)
        var fallbacks = 0, answers = 0
        for (id, value) in results {
            if value == -1 { fallbacks += 1; XCTAssertEqual(log.count(id), 0, "call \(id) took the fallback but its body ran") }
            else { answers += 1; XCTAssertEqual(value, id); XCTAssertEqual(log.count(id), 1, "call \(id) answered: its body ran exactly once") }
        }
        XCTAssertEqual(fallbacks + answers, 9000)
        XCTAssertEqual(log.total, answers, "no body ran for a call that returned the fallback, none ran twice")
        XCTAssertGreaterThan(fallbacks, 0, "the scenario really produced timeouts (otherwise it proves nothing)")
    }

    func testTheClosureIsNotRetainedByTheCallerAfterAnAbandonedRead() {
        // An abandoned body is dropped with its box: nothing the body captured stays alive.
        final class Probe {}
        weak var weakProbe: Probe?
        let saved = MainThreadConfinement.readTimeout; MainThreadConfinement.readTimeout = 0.2; defer { MainThreadConfinement.readTimeout = saved }
        let gate = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let probe = Probe(); weakProbe = probe
            _ = MainThreadConfinement.read(fallback: 0) { _ = probe; return 1 }              // the main thread is blocked below: this times out
            gate.signal()
        }
        XCTAssertEqual(gate.wait(timeout: .now() + 10), .success)                         // the XCTest main thread is blocked here, so the read abandoned
        let drained = expectation(description: "drained"); DispatchQueue.main.async { drained.fulfill() }; wait(for: [drained], timeout: 10)
        XCTAssertNil(weakProbe, "the abandoned closure and what it captured are released")
    }

    func testALifecycleOperationFromAnyThreadReturnsTheRealAnswerWhenTheMainThreadIsFree() {
        let key = ownKey; let lifecycle = TlsIdentityLifecycle(read: { .present(key) }, store: nil)
        var fromMain: TlsIdentityAuthorization?, fromBackground: TlsIdentityAuthorization?
        fromMain = lifecycle.authorization()
        let done = expectation(description: "background")
        DispatchQueue.global().async { fromBackground = lifecycle.authorization(); done.fulfill() }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(fromMain, .active(key: key, epoch: 1)); XCTAssertEqual(fromBackground, fromMain)
    }

    func testAMainToBackgroundToMainWaitCycleEndsInAFailClosedAnswerInsteadOfHanging() {
        let key = ownKey; let lifecycle = TlsIdentityLifecycle(read: { .present(key) }, store: nil)
        let saved = MainThreadConfinement.readTimeout; MainThreadConfinement.readTimeout = 0.3; defer { MainThreadConfinement.readTimeout = saved }
        let gate = DispatchSemaphore(value: 0); var answer: TlsIdentityAuthorization?
        DispatchQueue.global().async { answer = lifecycle.authorization(); gate.signal() }     // the background work needs the main thread...
        XCTAssertEqual(gate.wait(timeout: .now() + 10), .success, "...while the main thread blocks on it: the cycle must end")
        XCTAssertEqual(answer, .unavailable, "no answer in time: a refusal, never a stale success")
        // The abandoned body never runs late: the lifecycle is unchanged and still answers on the main thread.
        XCTAssertEqual(lifecycle.snapshot().state, .active)
    }
}
