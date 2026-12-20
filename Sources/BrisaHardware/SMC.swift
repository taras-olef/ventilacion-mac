import Foundation
import IOKit
import CBrisa
import BrisaKit

public enum SMCError: Error, CustomStringConvertible {
    case serviceNotFound
    case openFailed(kern_return_t)
    case notPrivileged(String)
    case callFailed(String, kern_return_t)
    case keyNotFound(String)
    case smcResult(String, UInt8)
    case sizeMismatch(String, expected: Int, got: Int)
    case unsupportedType(String, String)

    public var description: String {
        switch self {
        case .serviceNotFound:
            return "AppleSMC service not found"
        case .openFailed(let kr):
            return String(format: "could not open AppleSMC (0x%08x)", UInt32(bitPattern: kr))
        case .notPrivileged(let key):
            return "writing \(key) requires root (run with sudo or install the brisad daemon)"
        case .callFailed(let key, let kr):
            return String(format: "SMC call for %@ failed (0x%08x)", key, UInt32(bitPattern: kr))
        case .keyNotFound(let key):
            return "SMC key \(key) does not exist on this Mac"
        case .smcResult(let key, let code):
            return String(format: "SMC rejected %@ (result 0x%02x)", key, code)
        case .sizeMismatch(let key, let expected, let got):
            return "SMC key \(key) expects \(expected) bytes, got \(got)"
        case .unsupportedType(let key, let type):
            return "SMC key \(key) has unsupported type '\(type)'"
        }
    }

    /// 0x82: firmware refuses the write in the current state (e.g. fan in "system mode").
    public var isRejectedInCurrentState: Bool {
        if case .smcResult(_, 0x82) = self { return true }
        return false
    }
}

public struct SMCKeyInfo: Sendable {
    public let size: Int
    public let type: String
    public let attributes: UInt8
}

public struct SMCValue: Sendable {
    public let key: String
    public let type: String
    public let bytes: [UInt8]

    public var number: Double? { SMCCodec.decode(type: type, bytes: bytes) }
    public var hex: String { bytes.map { String(format: "%02x", $0) }.joined(separator: " ") }
}

/// Minimal client for the AppleSMC kernel driver.
///
/// Reading works for any user. Writing (fan control) requires root.
public final class SMC: @unchecked Sendable {
    private var connection: io_connect_t = 0
    private var infoCache: [String: SMCKeyInfo] = [:]
    private let lock = NSRecursiveLock()

    private static let smcKeyNotFound: UInt8 = 0x84

    public init() throws {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw SMCError.serviceNotFound }
        defer { IOObjectRelease(service) }
        let kr = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard kr == kIOReturnSuccess else { throw SMCError.openFailed(kr) }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    // MARK: Public API

    public func keyInfo(_ key: String) throws -> SMCKeyInfo {
        lock.lock(); defer { lock.unlock() }
        if let cached = infoCache[key] { return cached }
        var input = BrisaSMCParam()
        input.key = FourCC.encode(key)
        input.data8 = UInt8(BRISA_SMC_READ_KEYINFO)
        let output = try call(&input, key: key)
        let info = SMCKeyInfo(size: Int(output.keyInfo.dataSize),
                              type: FourCC.decode(output.keyInfo.dataType),
                              attributes: output.keyInfo.dataAttributes)
        infoCache[key] = info
        return info
    }

    public func hasKey(_ key: String) -> Bool {
        (try? keyInfo(key)) != nil
    }

    public func read(_ key: String) throws -> SMCValue {
        lock.lock(); defer { lock.unlock() }
        let info = try keyInfo(key)
        var input = BrisaSMCParam()
        input.key = FourCC.encode(key)
        input.keyInfo.dataSize = UInt32(info.size)
        input.data8 = UInt8(BRISA_SMC_READ_BYTES)
        let output = try call(&input, key: key)
        let count = min(info.size, 32)
        let bytes = withUnsafeBytes(of: output.bytes) { Array($0.prefix(count)) }
        return SMCValue(key: key, type: info.type, bytes: bytes)
    }

    public func number(_ key: String) -> Double? {
        (try? read(key))?.number
    }

    /// Writes raw bytes. `bytes.count` must match the key's declared size.
    public func write(_ key: String, bytes: [UInt8]) throws {
        lock.lock(); defer { lock.unlock() }
        let info = try keyInfo(key)
        guard bytes.count == info.size else {
            throw SMCError.sizeMismatch(key, expected: info.size, got: bytes.count)
        }
        var input = BrisaSMCParam()
        input.key = FourCC.encode(key)
        input.keyInfo.dataSize = UInt32(info.size)
        input.data8 = UInt8(BRISA_SMC_WRITE_BYTES)
        withUnsafeMutableBytes(of: &input.bytes) { raw in
            for (i, b) in bytes.prefix(raw.count).enumerated() { raw[i] = b }
        }
        _ = try call(&input, key: key)
    }

    /// Writes a single-byte flag/mode value, zero-padding to the key size.
    public func writeByte(_ key: String, _ value: UInt8) throws {
        let info = try keyInfo(key)
        var bytes = [UInt8](repeating: 0, count: max(info.size, 1))
        bytes[0] = value
        try write(key, bytes: bytes)
    }

    /// Encodes `value` with the key's own data type and writes it.
    public func writeNumber(_ key: String, _ value: Double) throws {
        let info = try keyInfo(key)
        guard var bytes = SMCCodec.encode(type: info.type, value: value) else {
            throw SMCError.unsupportedType(key, info.type)
        }
        if bytes.count < info.size { bytes += [UInt8](repeating: 0, count: info.size - bytes.count) }
        try write(key, bytes: Array(bytes.prefix(info.size)))
    }

    /// Number of keys the SMC exposes.
    public func keyCount() -> Int {
        guard let value = try? read("#KEY"), value.bytes.count >= 4 else { return 0 }
        let b = value.bytes
        return Int((UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3]))
    }

    public func key(at index: Int) -> String? {
        lock.lock(); defer { lock.unlock() }
        var input = BrisaSMCParam()
        input.data8 = UInt8(BRISA_SMC_READ_INDEX)
        input.data32 = UInt32(index)
        guard let output = try? call(&input, key: "#\(index)") else { return nil }
        return FourCC.decode(output.key)
    }

    /// Every key name exposed by this Mac's SMC.
    public func allKeys() -> [String] {
        (0..<keyCount()).compactMap { key(at: $0) }
    }

    // MARK: Internals

    private func call(_ input: inout BrisaSMCParam, key: String) throws -> BrisaSMCParam {
        var output = BrisaSMCParam()
        var outputSize = MemoryLayout<BrisaSMCParam>.stride
        let kr = IOConnectCallStructMethod(connection, UInt32(BRISA_SMC_KERNEL_INDEX),
                                           &input, MemoryLayout<BrisaSMCParam>.stride,
                                           &output, &outputSize)
        if kr != kIOReturnSuccess {
            let code = UInt32(bitPattern: kr)
            // kIOReturnNotPrivileged / kIOReturnNotPermitted
            if code == 0xE00002C1 || code == 0xE00002E2 { throw SMCError.notPrivileged(key) }
            throw SMCError.callFailed(key, kr)
        }
        if output.result == SMC.smcKeyNotFound { throw SMCError.keyNotFound(key) }
        guard output.result == 0 else { throw SMCError.smcResult(key, output.result) }
        return output
    }
}
