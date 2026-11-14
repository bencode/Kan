import AppKit
import CEFBridge
import KanRPC

func argValue(_ name: String) -> String? {
  CommandLine.arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
}

// `--home=DIR` is the same as KAN_HOME=DIR (separate profile, session, socket).
if let home = argValue("home") { setenv("KAN_HOME", home, 1) }

// CEF must see KanApplication as NSApp before anything touches NSApplication.shared.
let app = KanApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)

let profile = argValue("profile").map { URL(fileURLWithPath: $0) }
  ?? KanRPC.supportDirectory.appendingPathComponent("Profile", isDirectory: true)
try? FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)

let cdpPort = Int32(argValue("cdp-port") ?? "9333") ?? 9333

// `kill` (SIGTERM) should save the session like Cmd+Q does.
signal(SIGTERM, SIG_IGN)
let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termSource.setEventHandler { NSApp.terminate(nil) }
termSource.resume()
// kan://<plugin>/<path>: a file in the plugin's folder, or why there is none.
KanCEF.setPluginResolver { plugin, path, found in
  do {
    let file = try Plugins.resolve(plugin, path)
    found.pointee = true
    return file.path
  } catch {
    found.pointee = false
    return "\(error)"
  }
}
guard KanCEF.start(withRemoteDebuggingPort: cdpPort, cachePath: profile.path) else {
  exit(1)
}
app.run()
