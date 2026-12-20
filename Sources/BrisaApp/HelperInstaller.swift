import Foundation
import AppKit
import BrisaKit

/// Installs / removes the privileged daemon using the scripts bundled in the app.
/// Uses the standard macOS administrator password prompt.
enum HelperInstaller {
    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: BrisaPaths.launchdPlist)
    }

    static func install() throws { try runPrivileged(script: "install-helper.sh") }
    static func uninstall() throws { try runPrivileged(script: "uninstall-helper.sh") }

    private static func runPrivileged(script: String) throws {
        guard let scriptPath = Bundle.main.path(forResource: script.replacingOccurrences(of: ".sh", with: ""), ofType: "sh") else {
            throw BrisaError("No encuentro \(script) dentro de la app. ¿La has compilado con scripts/build-app.sh?")
        }
        guard let binariesDirectory = Bundle.main.executableURL?.deletingLastPathComponent().path else {
            throw BrisaError("No encuentro los binarios de la app.")
        }
        let command = "/bin/bash \(shellQuote(scriptPath)) \(shellQuote(binariesDirectory))"
        let source = "do shell script \"\(appleScriptEscape(command))\" with administrator privileges"
        var errorInfo: NSDictionary?
        guard let appleScript = NSAppleScript(source: source) else { throw BrisaError("AppleScript no válido") }
        appleScript.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "\(errorInfo)"
            throw BrisaError(message)
        }
    }

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
