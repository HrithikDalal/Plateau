import Foundation
import Darwin

/// How the app is getting on with the helper. Here, beside the client, because the client's errors use
/// its words.
public enum HelperConnection: Equatable, Sendable {
    case notInstalled
    case connected
    case error(String)
    /// The installed helper speaks another protocol version (nil: unknown). Nothing is sent to it.
    case incompatible(Int?)

    public var label: String {
        switch self {
        case .notInstalled: return "Helper not installed"
        case .connected: return "Helper connected"
        case .error(let e): return e
        case .incompatible: return "The helper is from another version of Plateau. Click Update helper… in Hardware & Safety."
        }
    }
}

/// Talks to the root helper over its Unix socket. One request per connection.
public enum HelperClient {
    /// The socket is root:admin 0660: the kernel refuses a standard account, however well the helper runs.
    public static let adminsOnly = "Plateau's helper only answers administrator accounts, and this account isn't one."
    /// How long the app waits for a reply, in seconds.
    public static let defaultTimeout = 2

    public enum ClientError: Error, CustomStringConvertible, Equatable {
        case notInstalled
        case connectFailed(Int32)
        case io(String)
        case badResponse
        /// The helper speaks another protocol version (nil: it didn't say).
        case incompatible(Int?)

        public var description: String {
            switch self {
            case .notInstalled: return "Helper not installed"
            case .connectFailed(EACCES): return HelperClient.adminsOnly
            case .connectFailed(let e): return "Can't reach helper (\(String(cString: strerror(e))))"
            case .io(let s): return s
            case .badResponse: return "Unreadable helper response"
            case .incompatible(let v): return HelperConnection.incompatible(v).label
            }
        }
    }

    /// Largest reply the client accepts.
    public static let responseLimit = 262_144

    public static func isInstalled(socketPath: String = HelperIPC.socketPath) -> Bool {
        FileManager.default.fileExists(atPath: socketPath)
    }

    public static func send(_ request: HelperRequest, socketPath: String = HelperIPC.socketPath,
                            timeout: Int = defaultTimeout) throws -> HelperResponse {
        guard isInstalled(socketPath: socketPath) else { throw ClientError.notInstalled }
        var addr: sockaddr_un
        do { addr = try UnixSocket.address(socketPath) } catch { throw ClientError.io("\(error)") }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ClientError.io("socket() failed") }
        defer { close(fd) }
        UnixSocket.noSigPipe(fd)
        UnixSocket.setTimeouts(fd, seconds: timeout)

        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { throw ClientError.connectFailed(errno) }

        // The helper may answer and close without reading (it refuses callers that aren't admins before
        // reading anything), so a failed write is not the end: read whatever reply is waiting first.
        let wrote = UnixSocket.writeMessage(fd, try JSONEncoder().encode(request))
        return try decodeReply(UnixSocket.readMessage(fd, limit: responseLimit), wrote: wrote)
    }

    /// The version first: a reply from another version may not decode as this one's response.
    public static func decodeReply(_ data: Data, wrote: Bool) throws -> HelperResponse {
        if let env = try? JSONDecoder().decode(ProtocolEnvelope.self, from: data), env.protocolVersion != HelperIPC.protocolVersion {
            throw ClientError.incompatible(env.protocolVersion)
        }
        guard let resp = try? JSONDecoder().decode(HelperResponse.self, from: data) else {
            throw wrote ? ClientError.badResponse : ClientError.io("write failed")
        }
        return resp
    }
}
