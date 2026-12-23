import Foundation

/// Keeps the helper's log (launchd's stderr file, /var/log/com.plateau.helper.log) under a size limit,
/// so a process looping requests can't fill the disk (security audit L2). launchd holds the file open,
/// so newsyslog's rename-and-recreate wouldn't take effect; the daemon trims the open file in place,
/// keeping its newest part.
enum LogCap {
    static let limit = 2_000_000
    static let keep = 500_000
    /// The daemon checks the size every this many lines.
    static let checkEvery = 200

    /// Trims the file `fd` writes to (open for writing only) once it's over `limit`, keeping its newest
    /// `keep` bytes, read through `reader` (or one opened now, as `reader(for:)` does). Without a way to
    /// read that file, nothing of it is kept, but the cap still holds.
    static func trim(_ fd: Int32, limit: Int = LogCap.limit, keep: Int = LogCap.keep, reader: Int32? = nil) {
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, Int(st.st_size) > limit else { return }
        let size = Int(st.st_size)
        let rfd = reader ?? Self.reader(for: fd)
        var kept: [UInt8] = []
        if let rfd {
            var tail = [UInt8](repeating: 0, count: keep)
            let n = pread(rfd, &tail, keep, off_t(size - keep))
            if reader == nil { close(rfd) }
            if n > 0 {
                kept = Array(tail[0..<n])
                if let nl = kept.firstIndex(of: 0x0A) { kept.removeFirst(nl + 1) }   // start at a whole line
            }
        }
        guard ftruncate(fd, 0) == 0 else { return }
        lseek(fd, 0, SEEK_SET)
        let header = Array((rfd != nil
            ? "[plateau-helper] log trimmed to its newest part (over \(limit / 1_000_000) MB)\n"
            : "[plateau-helper] log trimmed (over \(limit / 1_000_000) MB); its file was removed or replaced, so nothing of it could be kept\n").utf8)
        for chunk in [header, kept] {
            _ = chunk.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        }
        lseek(fd, 0, SEEK_END)
    }

    /// A descriptor that reads the file `fd` writes to (stderr is open for writing only), opened through
    /// the file's path. Nil unless that path still names the same regular file: since launchd opened it,
    /// the log may have been removed, or something else put at its path, and that must never be read
    /// into the log (nor waited on, as opening a named pipe would).
    static func reader(for fd: Int32) -> Int32? {
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &pathBuf) == 0 else { return nil }
        let rfd = open(pathBuf, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard rfd >= 0 else { return nil }
        var written = stat(), opened = stat()
        guard fstat(fd, &written) == 0, fstat(rfd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
              opened.st_dev == written.st_dev, opened.st_ino == written.st_ino else { close(rfd); return nil }
        return rfd
    }
}

/// The helper's one log writer. The daemon logs from several queues (requests, the watchdog, a check's
/// thread, the controller), and a trim rewrites the file: each line and each trim goes through one
/// lock, so a line is never written into the middle of a trim, and the line count is counted safely.
final class HelperLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines = 0
    private let fd: Int32
    /// Reads the log's own file, opened at the start while its path still names it: a trim keeps the
    /// newest part of that file even after it was removed or replaced at its path.
    private let reader: Int32?
    private let limit: Int, keep: Int, checkEvery: Int

    init(fd: Int32 = STDERR_FILENO, limit: Int = LogCap.limit, keep: Int = LogCap.keep, checkEvery: Int = LogCap.checkEvery) {
        self.fd = fd
        self.reader = LogCap.reader(for: fd)
        self.limit = limit
        self.keep = keep
        self.checkEvery = checkEvery
    }

    deinit { if let reader { close(reader) } }

    /// Writes one line, with the helper's prefix. The size is checked every `checkEvery` lines.
    func line(_ s: String) {
        let bytes = Array("[plateau-helper] \(s)\n".utf8)
        lock.lock()
        defer { lock.unlock() }
        lines &+= 1
        if lines % checkEvery == 1 { LogCap.trim(fd, limit: limit, keep: keep, reader: reader) }
        var sent = 0
        while sent < bytes.count {
            let n = bytes[sent...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return }
            sent += n
        }
    }
}
