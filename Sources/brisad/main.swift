import Foundation
import BrisaKit
import BrisaHardware

setvbuf(stdout, nil, _IOLBF, 0)

let arguments = CommandLine.arguments

func value(after flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

if arguments.contains("--version") {
    print("brisad \(BrisaVersion.current)")
    exit(0)
}

if arguments.contains("--help") || arguments.contains("-h") {
    print("""
    brisad — Brisa fan control daemon (runs as root, normally started by launchd)

      --config PATH   configuration file (default \(BrisaPaths.configFile))
      --socket PATH   control socket (default \(BrisaPaths.socket))
      --version
    """)
    exit(0)
}

guard SystemInfo.isRoot else {
    FileHandle.standardError.write(Data("brisad must run as root (sudo brisad, or install the launchd daemon).\n".utf8))
    exit(1)
}

let daemon: Daemon
do {
    daemon = try Daemon(configPath: value(after: "--config") ?? BrisaPaths.configFile,
                        socketPath: value(after: "--socket") ?? BrisaPaths.socket)
    try daemon.start()
} catch {
    FileHandle.standardError.write(Data("brisad: \(error)\n".utf8))
    exit(1)
}

// Always give the fans back to macOS when we are stopped.
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGQUIT] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler {
        daemon.shutdown()
        exit(0)
    }
    source.resume()
    signalSources.append(source)
}
signal(SIGHUP, SIG_IGN)
let hup = DispatchSource.makeSignalSource(signal: SIGHUP, queue: .main)
hup.setEventHandler { daemon.reloadFromDisk() }
hup.resume()

RunLoop.main.run()
