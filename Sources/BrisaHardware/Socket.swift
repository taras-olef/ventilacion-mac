import Foundation
import Darwin
import BrisaKit

public enum SocketError: Error, CustomStringConvertible {
    case system(String, Int32)
    case timeout
    case tooLarge
    case pathTooLong

    public var description: String {
        switch self {
        case .system(let op, let code): return "\(op): \(String(cString: strerror(code)))"
        case .timeout: return "timed out"
        case .tooLarge: return "message too large"
        case .pathTooLong: return "socket path too long"
        }
    }
}

enum SocketIO {
    static func address(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { throw SocketError.pathTooLong }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        return addr
    }

    static func configure(_ fd: Int32, timeoutSeconds: Int) {
        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, base + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN { throw SocketError.timeout }
                    throw SocketError.system("write", errno)
                }
                offset += n
            }
        }
    }

    /// Reads until newline or EOF.
    static func readLine(_ fd: Int32, limit: Int = 8 << 20) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN { throw SocketError.timeout }
                throw SocketError.system("read", errno)
            }
            if n == 0 { break }
            if let newline = buffer[0..<n].firstIndex(of: 0x0A) {
                result.append(contentsOf: buffer[0..<newline])
                break
            }
            result.append(contentsOf: buffer[0..<n])
            if result.count > limit { throw SocketError.tooLarge }
        }
        return result
    }

    static func peerUID(_ fd: Int32) -> uid_t? {
        var cred = xucred()
        var length = socklen_t(MemoryLayout<xucred>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERCRED, &cred, &length) == 0,
              cred.cr_version == UInt32(XUCRED_VERSION) else { return nil }
        return cred.cr_uid
    }
}

public enum SystemInfo {
    /// UID of the user logged in at the console (owner of /dev/console).
    public static func consoleUID() -> uid_t {
        var st = stat()
        guard stat("/dev/console", &st) == 0 else { return 0 }
        return st.st_uid
    }

    public static var isRoot: Bool { geteuid() == 0 }

    public static func thermalStateName() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    /// e.g. "Mac16,7" — useful for hardware reports.
    public static func modelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }

    /// e.g. "Apple M6 Pro".
    public static func cpuBrand() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }
}

/// Accepts one JSON request per connection on a Unix socket.
public final class UnixSocketServer: @unchecked Sendable {
    public typealias Handler = (_ request: Data, _ peerUID: uid_t?) -> Data

    private let path: String
    private let handler: Handler
    private var listenFD: Int32 = -1
    private let connectionSlots = DispatchSemaphore(value: 16)

    public init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    public func start() throws {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system("socket", errno) }
        var addr = try SocketIO.address(path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw SocketError.system("bind \(path)", code)
        }
        // Everyone may connect (read-only commands); writes are authorized per request.
        chmod(path, 0o666)
        guard listen(fd, 16) == 0 else {
            let code = errno
            close(fd)
            throw SocketError.system("listen", code)
        }
        listenFD = fd
        let thread = Thread { [weak self] in self?.acceptLoop(fd) }
        thread.name = "brisad.ipc"
        thread.start()
    }

    public func stop() {
        let fd = listenFD
        listenFD = -1
        if fd >= 0 { close(fd) }
        unlink(path)
    }

    private func acceptLoop(_ fd: Int32) {
        while listenFD == fd {
            connectionSlots.wait()
            let client = accept(fd, nil, nil)
            if client < 0 {
                connectionSlots.signal()
                if errno == EINTR { continue }
                if listenFD != fd { return }
                usleep(50_000)
                continue
            }
            DispatchQueue.global(qos: .userInitiated).async { [handler, connectionSlots] in
                defer {
                    close(client)
                    connectionSlots.signal()
                }
                // Generous timeout: enabling manual mode on M1–M4 can take a few seconds.
                SocketIO.configure(client, timeoutSeconds: 30)
                let uid = SocketIO.peerUID(client)
                guard let request = try? SocketIO.readLine(client), !request.isEmpty else { return }
                var response = handler(request, uid)
                response.append(0x0A)
                try? SocketIO.writeAll(client, response)
            }
        }
    }
}

/// Talks to brisad.
public enum DaemonClient {
    public static func send(_ request: IPCRequest, socketPath: String = BrisaPaths.socket,
                            timeoutSeconds: Int = 30) throws -> IPCResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system("socket", errno) }
        defer { close(fd) }
        SocketIO.configure(fd, timeoutSeconds: timeoutSeconds)
        var addr = try SocketIO.address(socketPath)
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw SocketError.system("connect \(socketPath)", errno) }
        try SocketIO.writeAll(fd, try IPCCodec.encodeLine(request))
        let line = try SocketIO.readLine(fd)
        return try IPCCodec.makeDecoder().decode(IPCResponse.self, from: line)
    }

    /// Sends and converts `ok == false` into a thrown error.
    public static func call(_ request: IPCRequest, timeoutSeconds: Int = 30) throws -> IPCResponse {
        let response = try send(request, timeoutSeconds: timeoutSeconds)
        guard response.ok else { throw BrisaError(response.error ?? "brisad rejected the request") }
        return response
    }

    public static var isRunning: Bool {
        (try? send(IPCRequest(command: .ping), timeoutSeconds: 2))?.ok == true
    }
}
