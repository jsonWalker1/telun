import AppKit
import Foundation

func phoneNumberFromTelURL(_ value: String) -> String? {
    guard value.lowercased().hasPrefix("tel:") else { return nil }
    var number = String(value.dropFirst(4))
    if number.hasPrefix("//") { number.removeFirst(2) }
    guard let decoded = number.removingPercentEncoding else { return nil }
    return normalizedPhoneNumber(decoded)
}

final class PendingPhoneCallRouter {
    private var onCall: ((String) -> Void)?
    private var pendingNumbers: [String] = []

    func configure(onCall: @escaping (String) -> Void) {
        self.onCall = onCall
        let queued = pendingNumbers
        pendingNumbers.removeAll()
        queued.forEach(onCall)
    }

    func receive(_ value: String) {
        guard let number = phoneNumberFromTelURL(value) else { return }
        if let onCall {
            onCall(number)
        } else if pendingNumbers.count < 8 {
            pendingNumbers.append(number)
        }
    }
}

@MainActor
final class PhoneURLHandler: NSObject, NSApplicationDelegate {
    private let router = PendingPhoneCallRouter()
    /// Share ▸ Telun: files handed over by the Share Extension (or any "open with Telun").
    private var onFiles: (([URL]) -> Void)?
    private var pendingFiles: [URL] = []
    /// telun://phone, telun://messages: the Telun Phone and Telun Messages launchers.
    private var onAppLink: ((TelunAppLink) -> Void)?
    private var pendingAppLink: TelunAppLink?

    func configure(onCall: @escaping (String) -> Void, onFiles: @escaping ([URL]) -> Void,
                   onAppLink: @escaping (TelunAppLink) -> Void) {
        router.configure(onCall: onCall)
        self.onFiles = onFiles
        if !pendingFiles.isEmpty { onFiles(pendingFiles); pendingFiles = [] }
        self.onAppLink = onAppLink
        if let pendingAppLink { onAppLink(pendingAppLink); self.pendingAppLink = nil }
    }

    func application(_: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        for url in urls where !url.isFileURL {
            if let link = TelunAppLink(url) {
                // Before startup finishes, the latest one waits.
                if let onAppLink { onAppLink(link) } else { pendingAppLink = link }
            } else {
                router.receive(url.absoluteString)
            }
        }
        guard !files.isEmpty else { return }
        // Only Telun's own Share Extension may hand over files (a plain `open -a Telun` may not).
        guard ShareSender.currentEventIsFromShareExtension() else {
            NSLog("FILES share request ignored: not from the Telun Share Extension")
            return
        }
        let capped = Array(files.prefix(ShareSender.maximumFiles))
        // Before startup finishes, one request waits (the latest); never an unbounded queue.
        if let onFiles { onFiles(capped) } else { pendingFiles = capped }
    }

    // Single-instance enforcement: two BridgeyMac processes (e.g. one launched from Xcode/an old
    // build output, one from /Applications) both listening on the same pairing port and both
    // dialing the phone independently caused real, confusing double-connection behavior in
    // practice - not a hypothetical. applicationWillFinishLaunching runs as early as the app
    // delegate lifecycle allows, before the rest of app startup (Pairing/discovery) does
    // meaningful work, to minimize the window where a duplicate launch could still bind the port.
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let myPid = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != myPid }
        guard let existing = others.first else { return }
        NSLog("Bridgey: another instance (pid %d) is already running - activating it and quitting this one", existing.processIdentifier)
        existing.activate()
        NSApp.terminate(nil)
    }
}
