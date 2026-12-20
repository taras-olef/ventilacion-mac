import Foundation

/// Four-character codes used by the SMC for key names and data types.
public enum FourCC {
    /// Encodes up to four ASCII characters big-endian, padding with spaces.
    public static func encode(_ string: String) -> UInt32 {
        var bytes = Array(string.utf8.prefix(4))
        while bytes.count < 4 { bytes.append(0x20) }
        return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    public static func decode(_ value: UInt32) -> String {
        let bytes: [UInt8] = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// Decoding/encoding of SMC value payloads.
///
/// Notes on formats:
/// - `flt ` is an IEEE-754 float stored little-endian on Apple Silicon.
/// - `fpXY` / `spXY` are big-endian fixed point (unsigned / signed) where the
///   last hex digit is the number of fractional bits (`fpe2` → 2, `sp78` → 8).
/// - `ui8 `, `ui16`, `ui32`, `si8 `, `si16` are big-endian integers.
public enum SMCCodec {
    public static func decode(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let raw = UInt32(bytes[0]) | (UInt32(bytes[1]) << 8) | (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
            let value = Float(bitPattern: raw)
            return value.isFinite ? Double(value) : nil
        case "ui8 ", "flag", "char":
            guard bytes.count >= 1 else { return nil }
            return Double(bytes[0])
        case "si8 ":
            guard bytes.count >= 1 else { return nil }
            return Double(Int8(bitPattern: bytes[0]))
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double(be16(bytes))
        case "si16":
            guard bytes.count >= 2 else { return nil }
            return Double(Int16(bitPattern: be16(bytes)))
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            return Double(be32(bytes))
        case "si32":
            guard bytes.count >= 4 else { return nil }
            return Double(Int32(bitPattern: be32(bytes)))
        default:
            guard let fixed = FixedPoint(type: type), bytes.count >= 2 else { return nil }
            let raw = be16(bytes)
            let scale = Double(1 << fixed.fractionBits)
            return fixed.signed ? Double(Int16(bitPattern: raw)) / scale : Double(raw) / scale
        }
    }

    /// Encodes a numeric value for writing into a key of the given type.
    /// Returns nil for unsupported types.
    public static func encode(type: String, value: Double) -> [UInt8]? {
        switch type {
        case "flt ":
            let raw = Float(value).bitPattern
            return [UInt8(raw & 0xFF), UInt8((raw >> 8) & 0xFF), UInt8((raw >> 16) & 0xFF), UInt8((raw >> 24) & 0xFF)]
        case "ui8 ", "flag":
            return [UInt8(clamping: Int(value.rounded()))]
        case "ui16":
            let raw = UInt16(clamping: Int(value.rounded()))
            return [UInt8(raw >> 8), UInt8(raw & 0xFF)]
        case "ui32":
            let raw = UInt32(clamping: Int(value.rounded()))
            return [UInt8((raw >> 24) & 0xFF), UInt8((raw >> 16) & 0xFF), UInt8((raw >> 8) & 0xFF), UInt8(raw & 0xFF)]
        default:
            guard let fixed = FixedPoint(type: type) else { return nil }
            let scaled = Int((value * Double(1 << fixed.fractionBits)).rounded())
            let raw: UInt16 = fixed.signed ? UInt16(bitPattern: Int16(clamping: scaled)) : UInt16(clamping: scaled)
            return [UInt8(raw >> 8), UInt8(raw & 0xFF)]
        }
    }

    struct FixedPoint {
        let signed: Bool
        let fractionBits: Int

        init?(type: String) {
            let chars = Array(type)
            guard chars.count == 4, chars[1] == "p", chars[0] == "s" || chars[0] == "f",
                  Int(String(chars[2]), radix: 16) != nil,
                  let fraction = Int(String(chars[3]), radix: 16) else { return nil }
            signed = chars[0] == "s"
            fractionBits = fraction
        }
    }

    private static func be16(_ b: [UInt8]) -> UInt16 { (UInt16(b[0]) << 8) | UInt16(b[1]) }
    private static func be32(_ b: [UInt8]) -> UInt32 {
        (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
    }
}
