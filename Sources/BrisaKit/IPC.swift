import Foundation

/// Messages exchanged with `brisad` over its Unix socket.
/// One JSON object per line; one request per connection.
public enum IPCCommand: String, Codable, Sendable {
    case ping
    case status
    case getConfig
    case setConfig
    case setMode
    /// Return every fan to macOS control and switch to system mode.
    case releaseAll
    /// Re-scan the SMC for temperature sensors.
    case rediscoverSensors

    /// Commands that change fan behaviour require root or the console user.
    public var requiresAuthorization: Bool {
        switch self {
        case .ping, .status, .getConfig: return false
        case .setConfig, .setMode, .releaseAll, .rediscoverSensors: return true
        }
    }
}

public struct IPCRequest: Codable, Sendable {
    public var command: IPCCommand
    public var mode: ControlMode?
    public var config: BrisaConfig?

    public init(command: IPCCommand, mode: ControlMode? = nil, config: BrisaConfig? = nil) {
        self.command = command
        self.mode = mode
        self.config = config
    }
}

public struct IPCResponse: Codable, Sendable {
    public var ok: Bool
    public var error: String?
    public var version: String?
    public var status: DaemonStatus?
    public var config: BrisaConfig?

    public init(ok: Bool, error: String? = nil, version: String? = BrisaVersion.current,
                status: DaemonStatus? = nil, config: BrisaConfig? = nil) {
        self.ok = ok
        self.error = error
        self.version = version
        self.status = status
        self.config = config
    }

    public static func failure(_ message: String) -> IPCResponse { IPCResponse(ok: false, error: message) }
}

public enum IPCCodec {
    public static func makeEncoder(pretty: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    public static func encodeLine<T: Encodable>(_ value: T) throws -> Data {
        var data = try makeEncoder().encode(value)
        data.append(0x0A)
        return data
    }
}
