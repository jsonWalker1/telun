import Foundation

/// TLN-0027: where work that may open a modal dialog (NSAlert / NSOpenPanel `runModal`) is scheduled.
///
/// Sessions run on the main dispatch queue (NWConnection `.main`). That queue is serial: a modal loop
/// started inside one of its blocks (`DispatchQueue.main.async`, `asyncAfter`, a `Task { @MainActor }`
/// job) keeps it busy until the dialog closes, so no session reads anything and every peer is dropped
/// on heartbeat after ~30 s (seen: the "Send N files to:" chooser open ~55 s ended all sessions).
/// A block performed by the main run loop is not a dispatch-queue block: during its modal loop the
/// main queue is still drained (it runs in the common modes), and sessions keep going.
enum MainRunLoop {
    /// Runs [body] on the main thread from the run loop, after [delay] seconds (0: on the next pass).
    static func perform(after delay: TimeInterval = 0, _ body: @escaping @MainActor () -> Void) {
        let run: () -> Void = { MainActor.assumeIsolated { body() } }
        if delay <= 0 {
            RunLoop.main.perform(inModes: [.default], block: run)
        } else {
            RunLoop.main.add(Timer(timeInterval: delay, repeats: false) { _ in run() }, forMode: .default)
        }
    }
}
