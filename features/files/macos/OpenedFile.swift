import Foundation

/// A file opened for sending: never through a symlink (O_NOFOLLOW) and only a regular file.
enum OpenedFile {
    static func regular(_ url: URL) throws -> FileHandle {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw PairingError.invalidMessage }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            throw PairingError.invalidMessage
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}
