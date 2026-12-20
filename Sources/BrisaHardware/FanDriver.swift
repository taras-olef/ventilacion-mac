import Foundation
import BrisaKit

/// Reads and drives the fans through the SMC.
///
/// How manual control works on Apple Silicon (public community research, see CREDITS.md):
/// - `FNum` = fan count; `F<n>Ac/Mn/Mx/Tg` = actual/min/max/target RPM (`flt `).
/// - Writing `F<n>Tg` alone does not stick: `thermalmonitord` re-asserts its own target.
///   The fan must first be switched to manual by writing 1 to its mode key.
/// - The mode key is `F<n>md` (M5 and later) or `F<n>Md` (M1–M4, Intel).
/// - Some generations (M1–M4) refuse the mode write (SMC result 0x82) until the
///   diagnostic unlock `Ftst = 1` is set; then the mode write succeeds after a few seconds.
/// - Releasing: mode back to 0, and `Ftst` back to 0 if we set it.
/// - Older Intel Macs without per-fan mode keys use the `FS! ` bitmask.
public final class FanDriver: @unchecked Sendable {
    public let smc: SMC

    private enum ModeStrategy: Equatable {
        case modeKey(format: String)   // "F%dmd" or "F%dMd"
        case forceBitmask              // Intel "FS! "
        case targetOnly                // nothing to unlock (unknown hardware)
    }

    private var strategy: ModeStrategy?
    private var usedTestUnlock = false
    public private(set) var unlockMethod: String?

    public init(smc: SMC) {
        self.smc = smc
    }

    // MARK: Reading

    public func fanCount() -> Int {
        Int(smc.number("FNum") ?? 0)
    }

    public func readFans() -> [FanInfo] {
        (0..<fanCount()).map { i in
            FanInfo(index: i,
                    actualRPM: max(smc.number("F\(i)Ac") ?? 0, 0),
                    minRPM: max(smc.number("F\(i)Mn") ?? 0, 0),
                    maxRPM: max(smc.number("F\(i)Mx") ?? 0, 0),
                    targetRPM: max(smc.number("F\(i)Tg") ?? 0, 0),
                    manual: isManual(fan: i))
        }
    }

    public func isManual(fan: Int) -> Bool {
        switch resolveStrategy() {
        case .modeKey(let format):
            return smc.number(String(format: format, fan)) == 1
        case .forceBitmask:
            guard let mask = smc.number("FS! ") else { return false }
            return (Int(mask) >> fan) & 1 == 1
        case .targetOnly:
            return false
        }
    }

    /// Human-readable description of what this Mac exposes (for `brisa debug`).
    public var strategyDescription: String {
        switch resolveStrategy() {
        case .modeKey(let format): return "mode key \(format.replacingOccurrences(of: "%d", with: "N"))" + (smc.hasKey("Ftst") ? " + Ftst available" : "")
        case .forceBitmask: return "FS! bitmask (Intel)"
        case .targetOnly: return "no mode key found (target-only)"
        }
    }

    // MARK: Writing (root)

    /// Puts the fan under manual control and sets its target RPM.
    public func setTarget(fan: Int, rpm: Int) throws {
        try ensureManual(fan: fan)
        try retrying(attempts: 5, delay: 0.05) {
            try smc.writeNumber("F\(fan)Tg", Double(rpm))
        }
    }

    /// Returns one fan to macOS control.
    public func release(fan: Int) throws {
        switch resolveStrategy() {
        case .modeKey(let format):
            let key = String(format: format, fan)
            // Only touch fans we put in manual (1). Other values (0, 3 = system) are left alone.
            if smc.number(key) == 1 {
                try retrying(attempts: 10, delay: 0.05) { try smc.writeByte(key, 0) }
            }
        case .forceBitmask:
            guard let info = try? smc.keyInfo("FS! "), let mask = smc.number("FS! ") else { return }
            let newMask = Int(mask) & ~(1 << fan)
            if newMask != Int(mask) {
                var bytes = [UInt8](repeating: 0, count: info.size)
                if info.size >= 2 {
                    bytes[0] = UInt8((newMask >> 8) & 0xFF)
                    bytes[1] = UInt8(newMask & 0xFF)
                } else if info.size == 1 {
                    bytes[0] = UInt8(newMask & 0xFF)
                }
                try smc.write("FS! ", bytes: bytes)
            }
        case .targetOnly:
            break
        }
    }

    /// Returns every fan to macOS control and clears the diagnostic unlock. Never throws.
    @discardableResult
    public func releaseAll() -> [String] {
        var errors: [String] = []
        for fan in 0..<fanCount() {
            do { try release(fan: fan) } catch { errors.append("fan \(fan): \(error)") }
        }
        resetTestUnlockIfNeeded()
        return errors
    }

    /// Clears `Ftst` if it is set (we may have set it in a previous run that crashed).
    public func resetTestUnlockIfNeeded() {
        guard smc.hasKey("Ftst"), let value = smc.number("Ftst"), value != 0 else {
            usedTestUnlock = false
            return
        }
        try? retrying(attempts: 10, delay: 0.05) { try smc.writeByte("Ftst", 0) }
        usedTestUnlock = false
    }

    /// Call after wake from sleep: firmware resets the unlock state.
    public func invalidateUnlockState() {
        usedTestUnlock = false
    }

    // MARK: Internals

    private func resolveStrategy() -> ModeStrategy {
        if let strategy { return strategy }
        let resolved: ModeStrategy
        if smc.hasKey("F0md") {
            resolved = .modeKey(format: "F%dmd")
        } else if smc.hasKey("F0Md") {
            resolved = .modeKey(format: "F%dMd")
        } else if smc.hasKey("FS! ") {
            resolved = .forceBitmask
        } else {
            resolved = .targetOnly
        }
        strategy = resolved
        return resolved
    }

    private func ensureManual(fan: Int) throws {
        switch resolveStrategy() {
        case .targetOnly:
            unlockMethod = "target-only"
        case .forceBitmask:
            guard let info = try? smc.keyInfo("FS! "), let mask = smc.number("FS! ") else { return }
            let newMask = Int(mask) | (1 << fan)
            guard newMask != Int(mask) else { return }
            var bytes = [UInt8](repeating: 0, count: info.size)
            if info.size >= 2 {
                bytes[0] = UInt8((newMask >> 8) & 0xFF)
                bytes[1] = UInt8(newMask & 0xFF)
            } else if info.size == 1 {
                bytes[0] = UInt8(newMask & 0xFF)
            }
            try smc.write("FS! ", bytes: bytes)
            unlockMethod = "FS! bitmask"
        case .modeKey(let format):
            let key = String(format: format, fan)
            if smc.number(key) == 1 { return }

            // 1. Direct write (M5+, M1 on some firmware).
            do {
                try retrying(attempts: 3, delay: 0.05) { try smc.writeByte(key, 1) }
                unlockMethod = "direct \(key)"
                return
            } catch let error as SMCError where error.isRejectedInCurrentState {
                // fall through to Ftst
            } catch let error as SMCError {
                if case .notPrivileged = error { throw error }
                if !smc.hasKey("Ftst") { throw error }
            }

            // 2. Diagnostic unlock (M1–M4): Ftst = 1, wait for thermalmonitord to yield, retry.
            guard smc.hasKey("Ftst") else {
                throw BrisaError("El firmware rechazó el modo manual en \(key) y este Mac no tiene Ftst.")
            }
            if smc.number("Ftst") != 1 {
                try retrying(attempts: 50, delay: 0.05) { try smc.writeByte("Ftst", 1) }
                usedTestUnlock = true
                Thread.sleep(forTimeInterval: 2.5)
            }
            usedTestUnlock = true
            try retrying(attempts: 100, delay: 0.1) { try smc.writeByte(key, 1) }
            unlockMethod = "Ftst + \(key)"
        }
    }

    private func retrying(attempts: Int, delay: TimeInterval, _ body: () throws -> Void) throws {
        var lastError: Error?
        for attempt in 0..<max(attempts, 1) {
            do {
                try body()
                return
            } catch let error as SMCError {
                if case .notPrivileged = error { throw error }
                if case .keyNotFound = error { throw error }
                lastError = error
            } catch {
                lastError = error
            }
            if attempt < attempts - 1 { Thread.sleep(forTimeInterval: delay) }
        }
        throw lastError ?? BrisaError("SMC write failed")
    }
}
