import Foundation

/// Wire format: one JSON object per line over a Unix domain socket.
///
///   → {"id": 1, "method": "tabs.list", "params": {}}
///   ← {"id": 1, "result": [...]}
///   ← {"id": 1, "error": {"message": "..."}}
public enum KanRPC {
  /// `$KAN_SOCKET`, else <supportDirectory>/kan.sock
  public static var socketPath: String {
    if let path = ProcessInfo.processInfo.environment["KAN_SOCKET"], !path.isEmpty { return path }
    return supportDirectory.appendingPathComponent("kan.sock").path
  }

  /// Where Kan keeps its Chromium profile, session and socket.
  /// `$KAN_HOME` overrides it, so a development build can run next to the
  /// Kan you use every day without touching its tabs or logins.
  public static var supportDirectory: URL {
    if let home = ProcessInfo.processInfo.environment["KAN_HOME"], !home.isEmpty {
      return URL(fileURLWithPath: (home as NSString).expandingTildeInPath, isDirectory: true)
    }
    return FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/Kan", isDirectory: true)
  }

  /// Kan's settings: ~/.config/kan/config.json, or config.json in
  /// `$KAN_HOME` so a development instance keeps its own.
  public static var configPath: String {
    if let home = ProcessInfo.processInfo.environment["KAN_HOME"], !home.isEmpty {
      return supportDirectory.appendingPathComponent("config.json").path
    }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/kan/config.json").path
  }

  /// Empty for the everyday Kan; for a `$KAN_HOME` instance, a stable tag
  /// derived from that path. All builds share one bundle identifier, so this
  /// keeps a development instance's preferences apart.
  public static var instanceTag: String {
    guard let home = ProcessInfo.processInfo.environment["KAN_HOME"], !home.isEmpty else { return "" }
    return "-" + String(home.map { $0.isLetter || $0.isNumber ? $0 : "-" })
  }

  /// Kan's preferences (DevTools side and sizes), per instance.
  /// UserDefaults is thread-safe.
  nonisolated(unsafe) public static let defaults: UserDefaults =
    instanceTag.isEmpty ? .standard : UserDefaults(suiteName: "dev.kan.browser" + instanceTag) ?? .standard

  public static func encode(_ object: Any) -> Data {
    var data = (try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed])) ?? Data("null".utf8)
    data.append(0x0A)
    return data
  }

  public static func decode(_ line: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
  }

  public static func address(_ path: String) -> sockaddr_un? {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
      raw.copyBytes(from: bytes)
      raw[bytes.count] = 0
    }
    return addr
  }
}

/// Reads newline-delimited messages from a file descriptor.
public final class LineReader {
  private let fd: Int32
  private var buffer = Data()

  public init(fd: Int32) { self.fd = fd }

  /// Next line without the trailing newline, or nil at EOF.
  public func next() -> Data? {
    while true {
      if let nl = buffer.firstIndex(of: 0x0A) {
        let line = buffer[buffer.startIndex..<nl]
        buffer.removeSubrange(buffer.startIndex...nl)
        return Data(line)
      }
      var chunk = [UInt8](repeating: 0, count: 65536)
      let n = read(fd, &chunk, chunk.count)
      if n <= 0 { return buffer.isEmpty ? nil : { defer { buffer.removeAll() }; return buffer }() }
      buffer.append(contentsOf: chunk[0..<n])
    }
  }
}

public func writeAll(_ fd: Int32, _ data: Data) -> Bool {
  data.withUnsafeBytes { raw in
    var offset = 0
    while offset < raw.count {
      let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
      if n <= 0 { return false }
      offset += n
    }
    return true
  }
}
