import Foundation
import Darwin

/// Who may talk to the helper: root and members of the admin group (gid 80).
enum PeerAuth {
    /// No user ID means no access.
    static func isAuthorized(_ uid: uid_t?) -> Bool { uid.map { isAuthorized(uid: $0) } ?? false }

    static func peerUID(_ fd: Int32) -> uid_t? {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    static func isAuthorized(uid: uid_t) -> Bool {
        if uid == 0 { return true }
        guard let pw = getpwuid(uid) else { return false }
        // Past this many, getgrouplist fails: an account managed by a company directory can be in hundreds.
        var count: Int32 = 4096
        var groups = [Int32](repeating: 0, count: Int(count))
        guard getgrouplist(pw.pointee.pw_name, Int32(bitPattern: pw.pointee.pw_gid), &groups, &count) != -1 else { return false }
        return groups.prefix(Int(count)).contains(80)
    }
}

/// The helper's Unix-socket front end: one JSON request and one JSON reply per connection.
///
/// The caller is checked before anything is read, and every connection is served on its own, so a
/// client that connects and then says nothing can't hold up anyone else (it times out on its own).
/// Path, authorisation and request handling are injected so tests can run it in a temp directory.
/// Sendable by hand: `stopping` and `active` are guarded by `stateLock`, `listenFD` is set by `bind()` before
/// `serve()` starts and is then used only by the thread running `serve()`, and the rest is immutable.
final class HelperSocketServer: @unchecked Sendable {
    static let requestLimit = 65_536
    static let readTimeoutSeconds = 2
    /// Connections served at once. More are closed unanswered, so a flood can't pile up threads.
    static let maxConcurrent = 8

    let path: String
    /// Decides from the caller's user ID (nil if the system couldn't say).
    private let authorize: (uid_t?) -> Bool
    /// Handles one request; also given the caller's user ID (from the socket), if known.
    private let handle: (HelperRequest, uid_t?) -> HelperResponse
    private let mode: mode_t
    private let group: UInt32?
    private var listenFD: Int32 = -1
    private let stateLock = NSLock()
    private var stopping = false
    private var active = 0

    init(path: String, mode: mode_t = 0o666, group: UInt32? = nil, authorize: @escaping (uid_t?) -> Bool,
         handle: @escaping (HelperRequest, uid_t?) -> HelperResponse) {
        self.path = path
        self.mode = mode
        self.group = group
        self.authorize = authorize
        self.handle = handle
    }

    /// Creates the socket file and starts listening. With `group`, the file is root:group and the
    /// kernel lets only that group connect; every connection is still checked on its own.
    func bind() throws {
        var addr = try UnixSocket.address(path)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw UnixSocket.Failure.system("socket()", errno) }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, len) } }
        guard bound == 0 else { let e = errno; close(fd); throw UnixSocket.Failure.system("bind()", e) }
        if let group {
            guard chown(path, 0, gid_t(group)) == 0 else { let e = errno; close(fd); unlink(path); throw UnixSocket.Failure.system("chown()", e) }
        }
        guard chmod(path, mode) == 0 else { let e = errno; close(fd); unlink(path); throw UnixSocket.Failure.system("chmod()", e) }
        guard listen(fd, 16) == 0 else { let e = errno; close(fd); throw UnixSocket.Failure.system("listen()", e) }
        listenFD = fd
    }

    /// Accepts connections until `stop()`. Blocks the calling thread; closes the socket on return.
    func serve() {
        defer {
            close(listenFD)
            listenFD = -1
            unlink(path)
        }
        while true {
            let client = accept(listenFD, nil, nil)
            if isStopping {
                if client >= 0 { close(client) }
                return
            }
            if client < 0 { continue }
            // A caller that already hung up can't be protected from SIGPIPE; it gets no reply.
            guard UnixSocket.noSigPipe(client) else { close(client); continue }
            guard takeSlot() else { close(client); continue }
            // One thread per connection (at most `maxConcurrent`): each blocks on reads with a time
            // limit, which belongs on a thread of its own rather than in Dispatch's shared pool.
            let worker = Thread { [self] in
                serveOne(client)
                close(client)
                releaseSlot()
            }
            worker.name = "com.plateau.helper.connection"
            worker.start()
        }
    }

    private var isStopping: Bool { stateLock.lock(); defer { stateLock.unlock() }; return stopping }

    private func takeSlot() -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        guard active < Self.maxConcurrent else { return false }
        active += 1
        return true
    }

    private func releaseSlot() { stateLock.lock(); active -= 1; stateLock.unlock() }

    /// Stops accepting: sets the flag, then connects once so a blocked `accept` returns and sees it.
    /// Connections already being served finish.
    func stop() {
        stateLock.lock(); stopping = true; stateLock.unlock()
        guard var addr = try? UnixSocket.address(path) else { return }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        _ = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        close(fd)
    }

    private func serveOne(_ fd: Int32) {
        let response: HelperResponse
        let uid = PeerAuth.peerUID(fd)   // asked once; the same answer decides access and control
        if !authorize(uid) {
            // Refused before reading anything from an unauthorised caller.
            response = HelperResponse(ok: false, error: HelperError.forbidden.description)
        } else {
            UnixSocket.setTimeouts(fd, seconds: Self.readTimeoutSeconds)
            let data = UnixSocket.readMessage(fd, limit: Self.requestLimit, within: Double(Self.readTimeoutSeconds))
            switch IncomingRequest.decode(data) {
            case .request(let req):
                response = handle(req, uid)
            case .resetFromOtherVersion(let app):
                var r = handle(HelperRequest(command: .reset), uid)
                r.error = [r.error, ProtocolEnvelope.mismatchMessage(app: app, helper: HelperIPC.protocolVersion) + " Its reset was carried out."]
                    .compactMap { $0 }.joined(separator: " ")
                response = r
            case .otherVersion(let app):
                response = HelperResponse(ok: false, error: ProtocolEnvelope.mismatchMessage(app: app, helper: HelperIPC.protocolVersion))
            case .malformed:
                response = HelperResponse(ok: false, error: "Malformed request")
            }
        }
        UnixSocket.setTimeouts(fd, seconds: Self.readTimeoutSeconds)
        if let out = try? JSONEncoder().encode(response) {
            UnixSocket.writeMessage(fd, out, within: Double(Self.readTimeoutSeconds))
        }
    }
}
