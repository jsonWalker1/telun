import Foundation

/// The line a running transfer shows: "42% · 3 MB / 7 MB · 1 MB/s · 5 sec left". Both directions use it.
/// The speed is smoothed (70 % history, 30 % the latest sample) and the line is rebuilt at most four times a second.
struct TransferProgress {
    let totalBytes: Int64
    private var lastAt: TimeInterval
    private var lastBytes: Int64 = 0
    private var smoothedBytesPerSecond = 0.0

    init(totalBytes: Int64, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.totalBytes = totalBytes
        lastAt = now
    }

    /// nil while it is too soon since the last line, unless `force` or the transfer is complete.
    mutating func status(transferred: Int64, force: Bool = false,
                         now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> String? {
        let elapsed = now - lastAt
        if !force && elapsed < 0.25 && transferred < totalBytes { return nil }
        if elapsed > 0 {
            let sample = Double(max(0, transferred - lastBytes)) / elapsed
            smoothedBytesPerSecond = smoothedBytesPerSecond == 0 ? sample : smoothedBytesPerSecond * 0.7 + sample * 0.3
        }
        lastAt = now
        lastBytes = transferred
        let percent = totalBytes == 0 ? 100 : min(100, Int(transferred * 100 / totalBytes))
        let remaining = max(0, totalBytes - transferred)
        let eta = smoothedBytesPerSecond >= 1 && remaining > 0
            ? Self.duration(Int64(Double(remaining) / smoothedBytesPerSecond))
            : "calculating…"
        return "\(percent)% · \(Self.bytes(transferred)) / \(Self.bytes(totalBytes)) · \(Self.bytes(Int64(smoothedBytesPerSecond)))/s · \(eta) left"
    }

    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    private static func duration(_ seconds: Int64) -> String {
        if seconds < 1 { return "<1 sec" }
        if seconds < 60 { return "\(seconds) sec" }
        if seconds < 3_600 { return "\(seconds / 60) min \(seconds % 60) sec" }
        return "\(seconds / 3_600) h \((seconds % 3_600) / 60) min"
    }
}
