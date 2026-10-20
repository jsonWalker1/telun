import Foundation

// PERSISTENT DIAGNOSTICS V1 (macOS)
//
// Append-only JSONL files in ~/Library/Application Support/Bridgey/Diagnostics, written on one
// serial background queue: a caller never waits for the disk, more than `queueLimit` pending lines
// are dropped (counted), and a write error is counted and never thrown. Two rotating channels:
// `events` (every diagnostic event) and `incidents` (connectivity, session, network, power and
// lifecycle events only), so an incident's summary outlives the busier full timeline.
// Every line is self-contained: a line torn by a crash is skipped on read and never hides older ones.

struct DiagnosticLogConfig {
    /// Rotate the current file once it would exceed this size.
    var eventFileBytes: Int = 200_000
    /// Files kept per channel, the current one included (the oldest is deleted on rotation).
    var eventFiles: Int = 4
    var incidentFileBytes: Int = 100_000
    var incidentFiles: Int = 2
    /// Lines waiting for the writer; more are dropped (counted), never queued without bound.
    var queueLimit: Int = 1_000

    var totalBytes: Int { eventFileBytes * eventFiles + incidentFileBytes * incidentFiles }
}

/// One channel's files: `<base>.jsonl` (current) and `<base>.1.jsonl` .. (older). Writer queue only.
final class JsonlRing {
    private let directory: URL
    private let base: String
    private let fileBytes: Int
    private let files: Int
    private var handle: FileHandle?
    private var size = 0
    private(set) var rotations = 0
    /// A rotation that failed part-way: no further rotation (each would delete another old file).
    private(set) var rotationFailed = false

    init(directory: URL, base: String, fileBytes: Int, files: Int) {
        self.directory = directory
        self.base = base
        self.fileBytes = fileBytes
        self.files = files
    }

    func file(_ index: Int) -> URL {
        directory.appendingPathComponent(index == 0 ? "\(base).jsonl" : "\(base).\(index).jsonl")
    }

    /// Oldest first.
    func existingFiles() -> [URL] {
        stride(from: files - 1, through: 0, by: -1).map(file).filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func write(_ line: Data) throws {
        if rotationFailed { throw CocoaError(.fileWriteUnknown) }
        let handle = try self.handle ?? open()
        if size > 0 && size + line.count > fileBytes {
            try rotate()
            return try write(line)
        }
        try handle.write(contentsOf: line)
        size += line.count
    }

    func close() {
        try? handle?.close()
        handle = nil
    }

    private func open() throws -> FileHandle {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let current = file(0)
        if !FileManager.default.fileExists(atPath: current.path) {
            guard FileManager.default.createFile(atPath: current.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let handle = try FileHandle(forWritingTo: current)
        let end = try handle.seekToEnd()
        // A crash can leave a last line without its newline: terminate it so the next line stays whole.
        if end > 0, let reader = try? FileHandle(forReadingFrom: current) {
            defer { try? reader.close() }
            try reader.seek(toOffset: end - 1)
            if let last = try reader.read(upToCount: 1), last != Data([0x0A]) {
                try handle.write(contentsOf: Data([0x0A]))
            }
        }
        self.handle = handle
        size = Int(try handle.offset())
        return handle
    }

    private func rotate() throws {
        close()
        let manager = FileManager.default
        try? manager.removeItem(at: file(files - 1))
        do {
            for index in stride(from: files - 2, through: 0, by: -1) where manager.fileExists(atPath: file(index).path) {
                try manager.moveItem(at: file(index), to: file(index + 1))
            }
        } catch {
            rotationFailed = true
            throw error
        }
        rotations += 1
        _ = try open()
    }
}

struct DiagnosticLogRead {
    var events: [[String: Any]]
    var incidents: [[String: Any]]
    var corruptLines: Int
    var unreadable: Bool
}

final class DiagnosticLog {
    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bridgey/Diagnostics", isDirectory: true)
    }

    let config: DiagnosticLogConfig
    let directory: URL
    private let events: JsonlRing
    private let incidents: JsonlRing
    private let queue = DispatchQueue(label: "dev.bridgey.diagnostics", qos: .utility)
    private let lock = NSLock()
    private var pending = 0
    private var dropped: Int64 = 0
    private var writeErrors: Int64 = 0
    private var written: Int64 = 0
    private var lastError: String?
    /// Called once per run, on the writer queue, when the first write error happens.
    var onFirstError: ((String) -> Void)?
    /// The last valid event of the previous run (read once, before this run writes; at most 16 KB).
    let previousRun: [String: Any]?

    init(directory: URL = DiagnosticLog.defaultDirectory, config: DiagnosticLogConfig = DiagnosticLogConfig()) {
        self.directory = directory
        self.config = config
        events = JsonlRing(directory: directory, base: "events", fileBytes: config.eventFileBytes, files: config.eventFiles)
        incidents = JsonlRing(directory: directory, base: "incidents", fileBytes: config.incidentFileBytes, files: config.incidentFiles)
        previousRun = Self.lastValidLine(events.file(0))
    }

    /// Never blocks on the disk and never throws; more than `queueLimit` pending lines are dropped.
    func append(_ line: [String: Any], incident: Bool) {
        guard JSONSerialization.isValidJSONObject(line),
              var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        lock.lock()
        guard pending < config.queueLimit else {
            dropped += 1
            lock.unlock()
            return
        }
        pending += 1
        lock.unlock()
        queue.async { [self] in
            write(events, data)
            if incident { write(incidents, data) }
            lock.lock()
            pending -= 1
            lock.unlock()
        }
    }

    /// Waits (bounded) until every line queued so far is written. False on timeout.
    @discardableResult
    func flush(timeout: TimeInterval = 2) -> Bool {
        let done = DispatchSemaphore(value: 0)
        queue.async { done.signal() }
        return done.wait(timeout: .now() + timeout) == .success
    }

    /// Reads both channels on the writer queue (after everything queued so far).
    func read(timeout: TimeInterval = 5) -> DiagnosticLogRead {
        let done = DispatchSemaphore(value: 0)
        var result = DiagnosticLogRead(events: [], incidents: [], corruptLines: 0, unreadable: true)
        queue.async { [self] in
            var corrupt = 0
            func readRing(_ ring: JsonlRing) -> [[String: Any]] {
                ring.existingFiles().flatMap { url -> [[String: Any]] in
                    guard let data = try? Data(contentsOf: url) else { corrupt += 1; return [] }
                    return data.split(separator: 0x0A).compactMap { line in
                        guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else {
                            corrupt += 1
                            return nil
                        }
                        return object
                    }
                }
            }
            let read = DiagnosticLogRead(events: readRing(events), incidents: readRing(incidents), corruptLines: corrupt, unreadable: false)
            lock.lock()
            result = read
            lock.unlock()
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else {
            return DiagnosticLogRead(events: [], incidents: [], corruptLines: 0, unreadable: true)
        }
        lock.lock()
        defer { lock.unlock() }
        return result
    }

    /// Export metadata: sizes, limits and every way data may be missing.
    func status(_ read: DiagnosticLogRead? = nil) -> [String: Any] {
        let manager = FileManager.default
        let files = (events.existingFiles() + incidents.existingFiles()).map { url -> [String: Any] in
            ["name": url.lastPathComponent, "bytes": (try? manager.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0]
        }
        lock.lock()
        var status: [String: Any] = [
            "schema": 1,
            "location": "~/Library/Application Support/Bridgey/Diagnostics",
            "limits": [
                "eventFileBytes": config.eventFileBytes, "eventFiles": config.eventFiles,
                "incidentFileBytes": config.incidentFileBytes, "incidentFiles": config.incidentFiles,
                "totalBytes": config.totalBytes, "queueLimit": config.queueLimit,
            ],
            "files": files,
            "linesWrittenThisRun": written,
            "droppedThisRun": dropped,
            "writeErrorsThisRun": writeErrors,
            "rotationsThisRun": events.rotations + incidents.rotations,
            "rotationFailed": events.rotationFailed || incidents.rotationFailed,
            // The oldest file of a full ring is deleted on the next rotation: older history is gone.
            "olderEventsMayBeDiscarded": manager.fileExists(atPath: events.file(config.eventFiles - 1).path),
            "olderIncidentsMayBeDiscarded": manager.fileExists(atPath: incidents.file(config.incidentFiles - 1).path),
        ]
        if let lastError { status["lastWriteError"] = lastError }
        lock.unlock()
        if let read {
            status["corruptLinesSkipped"] = read.corruptLines
            if read.unreadable { status["readError"] = "timeout_or_io" }
        }
        return status
    }

    private func write(_ ring: JsonlRing, _ data: Data) {
        do {
            try ring.write(data)
            if ring === events {
                lock.lock()
                written += 1
                lock.unlock()
            }
        } catch {
            ring.close()
            let name = String(describing: type(of: error))
            lock.lock()
            writeErrors += 1
            let first = writeErrors == 1
            lastError = name
            lock.unlock()
            if first { onFirstError?(name) }
        }
    }

    private static func lastValidLine(_ url: URL) -> [String: Any]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end > 0 else { return nil }
        let start = end > 16_384 ? end - 16_384 : 0
        guard (try? handle.seek(toOffset: start)) != nil, let tail = try? handle.readToEnd() else { return nil }
        for line in tail.split(separator: 0x0A).reversed() {
            if let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] { return object }
        }
        return nil
    }
}
