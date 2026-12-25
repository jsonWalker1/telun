import AppKit
import Darwin
import Foundation

/// Global single-instance guard of Telun (Phase 2 spec 6.2, OD-18..OD-23): one exclusive `flock` on a
/// fixed file, per user, independent of Bundle ID, build, install path and version. The kernel releases
/// it when the process ends, so a crash or `kill -9` leaves nothing to clean up.
///
/// The lock path is a contract (`contractPath`) and is never derived from the Bundle ID, the Device ID, a
/// version or `HOME`: renaming it would break exclusivity between versions (TSI-18). Callers pass the
/// path in so tests do not touch the real file.
enum InstanceLock {
    enum Outcome: Equatable {
        /// The lock is held; the descriptor stays open for the life of the process.
        case held(Int32)
        /// Another process holds it ("Telun is already running").
        case busy
        /// The lock could not be acquired safely (fail-closed, OD-20). The reason carries no path.
        case failed(Failure)
    }

    enum Failure: Equatable {
        case noHome
        case directory(errno: Int32)
        case directoryUnsafe
        case file(errno: Int32)
        case fileUnsafe
        case lock(errno: Int32)
        case restartTimeout

        /// What the user sees: what happened and how to fix it, without a path (spec 6.2, F6).
        var message: String {
            switch self {
            case .noHome:
                return "Telun could not find your home folder, so it cannot make sure only one copy is running."
            case .directory, .directoryUnsafe:
                return "Telun cannot use the folder ~/Library/Application Support/Bridgey. Check that you own it and that nobody else can write to it, then start Telun again."
            case .file, .fileUnsafe:
                return "Telun cannot use its lock file in ~/Library/Application Support/Bridgey. Check that you own the folder and its files (the file must not be a link), then start Telun again."
            case .lock:
                return "Telun cannot lock its single-copy file. The disk may not support file locks. Move your home folder to a disk that does, then start Telun again."
            case .restartTimeout:
                return "The previous Telun did not quit in time. Quit it, then start Telun again."
            }
        }
    }

    static let directoryName = "Bridgey"
    static let fileName = "instance.lock"

    /// How long a restart waits for the old instance to release the lock (T_RESTART, OD-18).
    static let restartWait: TimeInterval = 30

    /// `<home from the uid>/Library/Application Support/Bridgey/instance.lock`. The home comes from
    /// `getpwuid(getuid())`, never from `HOME` or `NSHomeDirectory()`: a build started with another
    /// `HOME` must still take the same lock. Nil when the password database has no entry (FAILED).
    static func contractPath() -> String? {
        guard let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir else { return nil }
        let home = String(cString: dir)
        guard !home.isEmpty else { return nil }
        return "\(home)/Library/Application Support/\(directoryName)/\(fileName)"
    }

    /// Takes the lock at [path]. [restartWait]: wait up to this long for another instance to release it
    /// (a restart, R-SI14); 0 refuses at once. The wait only changes patience, never exclusivity.
    static func acquire(at path: String, restartWait: TimeInterval = 0) -> Outcome {
        let url = URL(fileURLWithPath: path)
        let directory = url.deletingLastPathComponent().path
        let name = url.lastPathComponent
        let uid = getuid()

        if let failure = ensureDirectory(directory) { return .failed(failure) }
        let dirFd = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFd >= 0 else { return .failed(.directory(errno: errno)) }
        defer { close(dirFd) }
        var dirStat = stat()
        guard fstat(dirFd, &dirStat) == 0 else { return .failed(.directory(errno: errno)) }
        guard dirStat.st_uid == uid, dirStat.st_mode & (S_IWGRP | S_IWOTH) == 0 else { return .failed(.directoryUnsafe) }

        let fd = openat(dirFd, name, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return .failed(errno == ELOOP ? .fileUnsafe : .file(errno: errno)) }
        var fileStat = stat()
        guard fstat(fd, &fileStat) == 0 else {
            let code = errno
            close(fd)
            return .failed(.file(errno: code))
        }
        guard fileStat.st_mode & S_IFMT == S_IFREG, fileStat.st_uid == uid else {
            close(fd)
            return .failed(.fileUnsafe)
        }

        let deadline = Date().addingTimeInterval(restartWait)
        var interrupted = 0
        while true {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                writeInfo(to: fd)
                return .held(fd)
            }
            let code = errno
            if code == EINTR, interrupted < 3 {
                interrupted += 1
                continue
            }
            guard code == EWOULDBLOCK else {
                close(fd)
                return .failed(.lock(errno: code))
            }
            guard Date() < deadline else {
                close(fd)
                return restartWait > 0 ? .failed(.restartTimeout) : .busy
            }
            usleep(100_000)
        }
    }

    /// Informational only (R-SI1): nothing is ever decided from the content, and it is never shown.
    private static func writeInfo(to fd: Int32) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let line = "pid=\(getpid()) version=\(version) started=\(Int(Date().timeIntervalSince1970))\n"
        guard ftruncate(fd, 0) == 0 else { return }
        _ = line.withCString { pwrite(fd, $0, strlen($0), 0) }
    }

    /// Creates the folder (0700) when it is missing. Parents are created like `mkdir -p`. An existing folder
    /// is checked after it is opened, not here.
    private static func ensureDirectory(_ path: String) -> Failure? {
        var info = stat()
        if lstat(path, &info) == 0 { return nil }
        guard errno == ENOENT else { return .directory(errno: errno) }
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
        do {
            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        } catch {
            return .directory(errno: EACCES)
        }
        guard mkdir(path, 0o700) == 0 || errno == EEXIST else { return .directory(errno: errno) }
        return nil
    }

    /// The process-level entry: the contract path, a restart wait when the process was started to restart.
    static func acquireForProcess(arguments: [String] = CommandLine.arguments) -> Outcome {
        guard let path = contractPath() else { return .failed(.noHome) }
        return acquire(at: path, restartWait: arguments.contains(restartArgument) ? restartWait : 0)
    }

    /// The flag a restarting process is started with (OD-18). It changes only the patience, nothing else.
    static let restartArgument = "--telun-restart"
}

/// The message of a refused start. Shown before the app exists, so it is a plain modal alert.
enum InstanceLockAlert {
    static func show(title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
