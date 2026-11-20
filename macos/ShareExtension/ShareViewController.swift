import AppKit

/// Share ▸ Telun (variant A): the Share Extension shows nothing itself. It collects the shared
/// file URLs and hands them to the containing Telun.app, which asks where to send them with the
/// same chooser as Services ▸ "Send with Telun…". No data is read, copied or sent from here.
@objc(ShareViewController)
final class ShareViewController: NSViewController {
    private static let fileURLType = "public.file-url"
    private static let maximumFiles = 20

    override func loadView() {
        view = NSView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
            .flatMap { $0.attachments ?? [] }
            .filter { $0.hasItemConformingToTypeIdentifier(Self.fileURLType) }
            .prefix(Self.maximumFiles)
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers {
            group.enter()
            provider.loadItem(forTypeIdentifier: Self.fileURLType, options: nil) { item, _ in
                defer { group.leave() }
                let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                guard let url, url.isFileURL else { return }
                lock.lock(); urls.append(url); lock.unlock()
            }
        }
        group.notify(queue: .main) { [weak self] in self?.handOff(urls) }
    }

    private func handOff(_ urls: [URL]) {
        // Telun.app/Contents/PlugIns/TelunShare.appex → Telun.app
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard !urls.isEmpty, app.pathExtension == "app" else {
            extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: configuration) { [weak self] _, _ in
            DispatchQueue.main.async { self?.extensionContext?.completeRequest(returningItems: nil) }
        }
    }
}
