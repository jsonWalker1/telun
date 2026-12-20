import AppKit
import Foundation

/// Controls the Mac's Music or Spotify for the phone's media card and reports what is playing. One AppleScript at a
/// time; an answer that belongs to an older player choice or an older generation is dropped.
@MainActor
final class MediaController: ObservableObject {
    @Published var player: MediaPlayer {
        didSet {
            UserDefaults.standard.set(player.rawValue, forKey: "media.player")
            generation += 1
            refresh()
        }
    }
    @Published var pauseForCalls: Bool {
        didSet { UserDefaults.standard.set(pauseForCalls, forKey: "media.pauseForCalls") }
    }
    @Published private(set) var snapshot = MediaSnapshot()
    var onState: ([String: Any]) -> Void = { _ in }
    var allowed: () -> Bool = { false }

    private var busy = false
    /// Bumped whenever an answer in flight stops being wanted (another player, a reset).
    private var generation = 0
    private var callActive = false
    private var pausePending = false
    private let queue = DispatchQueue(label: "dev.bridgey.media")

    init() {
        player = MediaPlayer(rawValue: UserDefaults.standard.string(forKey: "media.player") ?? "") ?? .off
        pauseForCalls = UserDefaults.standard.bool(forKey: "media.pauseForCalls")
    }

    func refresh() {
        run(nil) { _ in }
    }

    func command(action: String, value: String, completion: @escaping (Bool) -> Void) {
        guard let script = MediaScript.command(action, value: value) else { return completion(false) }
        run(script, completion: completion)
    }

    /// A call began or ended: with "pause for calls" on, the music pauses once per call.
    func callChanged(active: Bool) {
        let pauseNow = active && !callActive && pauseForCalls
        callActive = active
        if !active { pausePending = false }
        guard pauseNow else { return }
        if busy { pausePending = true } else { pause() }
    }

    func reset() {
        generation += 1
        pausePending = false
        snapshot = MediaSnapshot()
    }

    private func pause() {
        command(action: "pause", value: "") { _ in }
    }

    /// Runs `script` (if any), then reads the player's state. `completion` says whether the command went through, or
    /// for a plain refresh whether the player answered.
    private func run(_ script: String?, completion: @escaping (Bool) -> Void) {
        guard allowed() else {
            snapshot = MediaSnapshot()
            return completion(false)
        }
        guard player != .off else {
            show(MediaSnapshot(detail: "Select Music or Spotify in Mac Settings → Media"), for: .off)
            return completion(false)
        }
        guard !busy else { return completion(false) }
        let selected = player
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: selected.bundleID).isEmpty else {
            show(MediaSnapshot(detail: "Open \(selected.title) on your Mac"), for: selected)
            return completion(false)
        }
        busy = true
        let epoch = generation
        let before = snapshot
        queue.async { [weak self] in
            if let script {
                let done = OsaScript.run(MediaScript.tell(selected, script)) != nil
                DispatchQueue.main.async {
                    guard let self else { return }
                    completion(done && self.isCurrent(epoch, selected))
                }
            }
            let output = OsaScript.run(MediaScript.statusQuery(for: selected))
            let result = Self.readState(of: selected, output: output, before: before)
            DispatchQueue.main.async {
                guard let self else { return }
                self.finish(result, answered: output != nil, for: selected, epoch: epoch, hadCommand: script != nil, completion: completion)
            }
        }
    }

    /// The snapshot for a status answer; cover art is fetched only when the track changed (and only Music has it).
    private nonisolated static func readState(of player: MediaPlayer, output: String?, before: MediaSnapshot) -> MediaSnapshot {
        guard let output, var state = MediaScript.snapshot(fromStatus: output) else {
            return MediaSnapshot(detail: "Allow \(ProductName.display) in System Settings → Privacy & Security → Automation")
        }
        guard player == .music, !state.title.isEmpty else { return state }
        if before.title == state.title && before.artist == state.artist {
            state.artwork = before.artwork
        } else if let descriptor = OsaScript.run(MediaScript.artworkQuery(for: player), limit: MediaArtwork.maxDescriptorBytes) {
            state.artwork = MediaArtwork.thumbnail(fromDescriptor: descriptor)
        }
        return state
    }

    private func isCurrent(_ epoch: Int, _ selected: MediaPlayer) -> Bool {
        epoch == generation && allowed() && player == selected
    }

    private func finish(_ result: MediaSnapshot, answered: Bool, for selected: MediaPlayer, epoch: Int, hadCommand: Bool,
                        completion: (Bool) -> Void) {
        busy = false
        defer {
            if pausePending && callActive && pauseForCalls {
                pausePending = false
                pause()
            }
        }
        guard isCurrent(epoch, selected) else {
            if !hadCommand { completion(false) }
            return
        }
        show(result, for: selected)
        if !hadCommand { completion(answered) }
    }

    private func show(_ state: MediaSnapshot, for selected: MediaPlayer) {
        snapshot = state
        onState(state.payload(player: selected))
    }
}
