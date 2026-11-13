import AppKit
import CEFBridge
import KanRPC

func argValue(_ name: String) -> String? {
  CommandLine.arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
}

// CEF must see KanApplication as NSApp before anything touches NSApplication.shared.
let app = KanApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)

let profile = argValue("profile").map { URL(fileURLWithPath: $0) }
  ?? KanRPC.supportDirectory.appendingPathComponent("Profile", isDirectory: true)
try? FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)

let cdpPort = Int32(argValue("cdp-port") ?? "9333") ?? 9333
guard KanCEF.start(withRemoteDebuggingPort: cdpPort, cachePath: profile.path) else {
  exit(1)
}
app.run()
