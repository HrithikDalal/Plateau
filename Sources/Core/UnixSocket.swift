import Foundation
import Darwin

/// Small, shared pieces of the app↔helper socket: one newline-terminated JSON message each way.
/// Used by both ends so they agree on framing, limits and error handling.
public enum UnixSocket {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case pathTooLong(String)
        case system(String, Int32)

        public var description: String {
            switch self {
            case .pathTooLong(let p): return "Socket path too long: \(p)"
            case .system(let call, let e): return "\(call) failed (\(String(cString: strerror(e))))"
            }
        }
    }

    /// Builds the address, refusing a path that doesn't fit (instead of silently cutting it short,
    /// which would connect to or bind a different path).
    public static func address(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard !bytes.isEmpty, bytes.count < capacity else { throw Failure.pathTooLong(path) }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        return addr
    }

    /// A write to a peer that has gone away returns EPIPE instead of killing the whole process with
    /// SIGPIPE (which, in the helper, would skip its rollback handler). Returns false if the option
    /// couldn't be set: macOS refuses it (EINVAL) once the peer has already hung up, so a caller must
    /// then not write to that socket at all.
    @discardableResult
    public static func noSigPipe(_ fd: Int32) -> Bool {
        var one: Int32 = 1
        return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    public static func setTimeouts(_ fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Reads until a newline, end of stream, a timeout, or `limit` bytes. With `within`, the whole read
    /// must finish in that many seconds (a caller trickling one byte at a time can't keep it going).
    public static func readMessage(_ fd: Int32, limit: Int, within: Double? = nil) -> Data {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let end = within.map { DispatchTime.now().uptimeNanoseconds + UInt64($0 * 1e9) }
        while data.count < limit {
            if let end {
                let now = DispatchTime.now().uptimeNanoseconds
                guard now < end else { break }
                let left = end - now
                var tv = timeval(tv_sec: Int(left / 1_000_000_000), tv_usec: Int32((left % 1_000_000_000) / 1_000))
                if tv.tv_sec == 0 && tv.tv_usec == 0 { tv.tv_usec = 1 }
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            }
            let n = read(fd, &buf, min(buf.count, limit - data.count))
            if n <= 0 { break }
            data.append(buf, count: n)
            if buf[..<n].contains(0x0A) { break }
        }
        return data
    }

    /// Writes all of `data` plus a newline. Returns false if the peer went away or timed out. With
    /// `within`, the whole write must finish in that many seconds (a caller reading one byte at a time
    /// can't keep a connection slot for long).
    @discardableResult
    public static func writeMessage(_ fd: Int32, _ data: Data, within: Double? = nil) -> Bool {
        var out = data
        out.append(0x0A)
        var sent = 0
        guard let within else {
            while sent < out.count {
                let n = out.withUnsafeBytes { write(fd, $0.baseAddress! + sent, out.count - sent) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
        // No call may wait past the deadline. A blocking write would: its send timeout starts again each
        // time the peer takes a byte, so a peer that keeps reading slowly keeps one write going. So the
        // socket doesn't block while this runs: wait for room only as long as is left, then write what fits.
        let end = DispatchTime.now().uptimeNanoseconds + UInt64(within * 1e9)
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return false }
        defer { _ = fcntl(fd, F_SETFL, flags) }
        while sent < out.count {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < end else { return false }
            var room = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&room, 1, Int32(min((end - now + 999_999) / 1_000_000, 60_000)))
            if ready < 0 && errno == EINTR { continue }
            if ready <= 0 { return false }
            let n = out.withUnsafeBytes { write(fd, $0.baseAddress! + sent, out.count - sent) }
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
}
