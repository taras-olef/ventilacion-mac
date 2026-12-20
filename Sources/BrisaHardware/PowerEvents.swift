import Foundation
import IOKit
import IOKit.pwr_mgt

/// Sleep / wake notifications. The handler for `.willSleep` runs synchronously
/// before the system is allowed to sleep, so fans can be handed back to macOS.
public final class PowerEvents {
    public enum Event { case willSleep, didWake }

    // iokit_common_msg(...) values; the C macros are not imported into Swift.
    private static let canSystemSleep: UInt32 = 0xE000_0270
    private static let systemWillSleep: UInt32 = 0xE000_0280
    private static let systemHasPoweredOn: UInt32 = 0xE000_0300

    private var rootPort: io_connect_t = 0
    private var notifyPort: IONotificationPortRef?
    private var notifier: io_object_t = 0
    private let handler: (Event) -> Void

    public init(handler: @escaping (Event) -> Void) {
        self.handler = handler
    }

    /// Registers on the main run loop. Returns false if registration failed.
    @discardableResult
    public func start() -> Bool {
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        rootPort = IORegisterForSystemPower(refcon, &notifyPort, { refcon, _, messageType, argument in
            guard let refcon else { return }
            let me = Unmanaged<PowerEvents>.fromOpaque(refcon).takeUnretainedValue()
            me.handle(messageType: messageType, argument: argument)
        }, &notifier)
        guard rootPort != 0, let notifyPort else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(),
                           IONotificationPortGetRunLoopSource(notifyPort).takeUnretainedValue(),
                           .defaultMode)
        return true
    }

    private func handle(messageType: UInt32, argument: UnsafeMutableRawPointer?) {
        switch messageType {
        case PowerEvents.canSystemSleep:
            IOAllowPowerChange(rootPort, Int(bitPattern: argument))
        case PowerEvents.systemWillSleep:
            handler(.willSleep)
            IOAllowPowerChange(rootPort, Int(bitPattern: argument))
        case PowerEvents.systemHasPoweredOn:
            handler(.didWake)
        default:
            break
        }
    }
}
