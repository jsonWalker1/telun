import AppKit
import AVFoundation
import AVKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// PHONE & MESSAGES, MMS (Labs, 2026-11-24): photos, GIFs, voice notes and videos in a conversation,
// and what this Mac sends as an MMS. The bytes come from the phone over Wi-Fi when a bubble appears
// and stay in memory only (PhoneAppsStore.media); a video plays from a temporary file deleted when
// its bubble goes.

/// An attachment ready to go: bytes the carrier takes, its MMS type and a file name.
struct OutgoingAttachment: Equatable {
    let data: Data
    let type: String
    let name: String
}

enum MessagesMedia {
    /// A file, a pasted or dropped image, or a recording, made fit for an MMS of [limit] bytes; or why not.
    static func prepare(data: Data, type: UTType, limit: Int) -> Result<OutgoingAttachment, PrepareError> {
        let budget = max(20_000, limit - 2_048) // the SMIL, headers and text
        if type.conforms(to: .gif) {
            return data.count <= budget ? .success(OutgoingAttachment(data: data, type: "image/gif", name: "image.gif")) : .failure(.tooLarge(limit))
        }
        if type.conforms(to: .image) {
            guard let jpeg = jpeg(data, budget: budget) else { return .failure(.unreadable) }
            return .success(OutgoingAttachment(data: jpeg, type: "image/jpeg", name: "image.jpg"))
        }
        let known: [(UTType, String, String)] = [
            (.mpeg4Audio, "audio/mp4", "audio.m4a"), (.mp3, "audio/mpeg", "audio.mp3"),
            (UTType("org.3gpp.adaptive-multi-rate-audio") ?? .audio, "audio/amr", "audio.amr"),
            (.mpeg4Movie, "video/mp4", "video.mp4"), (UTType("public.3gpp") ?? .movie, "video/3gpp", "video.3gp"),
        ]
        guard let (_, mime, name) = known.first(where: { type.conforms(to: $0.0) }) else { return .failure(.unsupported) }
        return data.count <= budget ? .success(OutgoingAttachment(data: data, type: mime, name: name)) : .failure(.tooLarge(limit))
    }

    enum PrepareError: Error, Equatable {
        case tooLarge(Int), unreadable, unsupported

        var message: String {
            switch self {
            case let .tooLarge(limit): "Too large for an MMS. Your carrier allows \(limit / 1_024) kB."
            case .unreadable: "This image can't be read."
            case .unsupported: "MMS can carry photos, GIFs, voice messages and short videos (MP4)."
            }
        }
    }

    /// Smaller and smaller JPEGs until one fits [budget] (MMS photos are small on every phone).
    static func jpeg(_ data: Data, budget: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        for side in [1_600, 1_280, 1_024, 800, 640, 480] {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: side]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            for quality in [0.8, 0.65, 0.5, 0.35] {
                let out = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
                CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { return nil }
                if out.length <= budget { return out as Data }
            }
        }
        return nil
    }

    /// What was pasted or dropped: a file's bytes and type, or an image's.
    static func read(_ providers: [NSItemProvider], completion: @escaping (Data, UTType) -> Void) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.canLoadObject(ofClass: URL.self) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, let data = try? Data(contentsOf: url), data.count <= 50_000_000 else { return }
                let type = UTType(filenameExtension: url.pathExtension) ?? .data
                DispatchQueue.main.async { completion(data, type) }
            }
            return true
        }
        for type in [UTType.gif, .png, .jpeg, .tiff, .image] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                guard let data else { return }
                DispatchQueue.main.async { completion(data, type) }
            }
            return true
        }
        return false
    }
}

/// One attachment in a bubble: loads itself when it appears.
struct AttachmentView: View {
    let attachment: PhoneAttachment
    @ObservedObject var store: PhoneAppsStore

    var body: some View {
        Group {
            if let data = store.media[attachment.part] {
                switch attachment.kind {
                case .image: AnimatedImage(data: data).frame(maxWidth: 260, maxHeight: 260)
                case .audio: AudioAttachmentView(data: data, type: attachment.type)
                case .video: VideoAttachmentView(data: data, type: attachment.type).frame(width: 260, height: 180)
                case .other: placeholder(nil)
                }
            } else {
                placeholder(store.mediaStatus[attachment.part])
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contextMenu {
            if let data = store.media[attachment.part] {
                Button("Save \(attachment.label)…") { save(data) }
                if attachment.kind == .image { Button("Copy") { copy(data) } }
            }
        }
        .onAppear { store.loadMedia(attachment.part) }
        .accessibilityLabel(attachment.label)
    }

    private func placeholder(_ status: PhoneAppsStore.Status?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.title2)
            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.label).font(.body)
                switch status {
                case .loading?: ProgressView().controlSize(.small)
                case .wifiOnly?: Text("Shows over Wi‑Fi").font(.caption).foregroundStyle(PhoneAppsStyle.secondary)
                case .failed?, .noAnswer?, .unavailable?:
                    Button("Try Again") { store.retryMedia(attachment.part) }.buttonStyle(.link).font(.caption)
                default: EmptyView()
                }
            }
        }
        .padding(12)
        .frame(minWidth: 160, alignment: .leading)
        .background(Color(nsColor: .quaternaryLabelColor).opacity(0.4))
    }

    private var symbol: String {
        switch attachment.kind {
        case .image: "photo"
        case .audio: "waveform"
        case .video: "video"
        case .other: "paperclip"
        }
    }

    private func save(_ data: Data) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = attachment.name.isEmpty ? attachment.label : attachment.name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? data.write(to: url)
    }

    private func copy(_ data: Data) {
        NSPasteboard.general.clearContents()
        if let image = NSImage(data: data) { NSPasteboard.general.writeObjects([image]) }
    }
}

/// An image that plays when it is a GIF.
struct AnimatedImage: NSViewRepresentable {
    let data: Data

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.image = NSImage(data: data)
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSImageView, context: Context) -> CGSize? {
        guard let size = nsView.image?.size, size.width > 0, size.height > 0 else { return CGSize(width: 160, height: 120) }
        let scale = min(260 / size.width, 260 / size.height, 1)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}

/// A voice note: play / pause and its length. AMR (common on older phones) does not play on a Mac.
struct AudioAttachmentView: View {
    let data: Data
    let type: String
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var timer: Timer?

    var body: some View {
        HStack(spacing: 10) {
            if let player {
                Button { toggle(player) } label: { Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 28)) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(playing ? "Pause" : "Play voice message")
                Image(systemName: "waveform").foregroundStyle(PhoneAppsStyle.secondary)
                Text(PhoneAppsFormat.duration(player.duration)).monospacedDigit().foregroundStyle(PhoneAppsStyle.secondary)
            } else {
                Image(systemName: "waveform")
                Text("Voice Message · plays on your phone").font(.caption).foregroundStyle(PhoneAppsStyle.secondary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(nsColor: .quaternaryLabelColor).opacity(0.4))
        .onAppear { player = try? AVAudioPlayer(data: data) }
        .onDisappear { player?.stop(); timer?.invalidate() }
    }

    private func toggle(_ player: AVAudioPlayer) {
        if player.isPlaying { player.pause(); playing = false; return }
        player.play()
        playing = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { t in
            if !player.isPlaying { playing = false; t.invalidate() }
        }
    }
}

/// A video plays from a temporary file, deleted when the bubble goes.
struct VideoAttachmentView: View {
    let data: Data
    let type: String
    @State private var player: AVPlayer?
    @State private var file: URL?

    var body: some View {
        Group {
            if let player { VideoPlayer(player: player) } else { Color.black.opacity(0.1) }
        }
        .onAppear {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("telun-\(UUID().uuidString).\(type.contains("3gpp") ? "3gp" : "mp4")")
            guard (try? data.write(to: url, options: .completeFileProtection)) != nil else { return }
            file = url
            player = AVPlayer(url: url)
        }
        .onDisappear {
            player?.pause()
            player = nil
            if let file { try? FileManager.default.removeItem(at: file) }
        }
    }
}

/// Records a voice message (AAC, mono, small enough for an MMS) into memory.
@MainActor
final class VoiceRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
    @Published private(set) var recording = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published var problem: String?
    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var file: URL?
    /// At 24 kbit/s, 90 seconds stay under 300 kB.
    static let maxSeconds: TimeInterval = 90

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: begin()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor in granted ? self.begin() : (self.problem = Self.deniedMessage) }
            }
        default: problem = Self.deniedMessage
        }
    }

    private static let deniedMessage = "Telun can't use the microphone. Turn it on in System Settings ▸ Privacy & Security ▸ Microphone."

    private func begin() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("telun-voice-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22_050, AVNumberOfChannelsKey: 1,
                                       AVEncoderBitRateKey: 24_000]
        guard let recorder = try? AVAudioRecorder(url: url, settings: settings), recorder.record(forDuration: Self.maxSeconds) else {
            problem = "Recording didn't start."
            return
        }
        recorder.delegate = self
        self.recorder = recorder
        file = url
        recording = true
        elapsed = 0
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.elapsed = self?.recorder?.currentTime ?? 0 }
        }
    }

    /// Stops; the recording when it is long enough to mean something, else nothing.
    func stop() -> Data? {
        recorder?.stop()
        timer?.invalidate()
        recording = false
        defer { if let file { try? FileManager.default.removeItem(at: file) }; file = nil; recorder = nil }
        guard elapsed >= 0.8, let file else { return nil }
        return try? Data(contentsOf: file)
    }

    func cancel() { _ = stop() }

    deinit {
        recorder?.stop()
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in if self.recording { self.timer?.invalidate(); self.recording = false } }
    }
}
