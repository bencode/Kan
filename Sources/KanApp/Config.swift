import Foundation
import KanRPC

/// Kan's settings: a JSON file the person or their agent edits, with no
/// settings screen (`kan app config` shows where it is and whether it is
/// valid). It is read whenever a setting is used, so a saved file applies at
/// once with nothing watching it; a broken file keeps the last good values
/// and reports what is wrong.
final class Config {
  static let defaultLibrary = "~/Kan"

  let path = KanRPC.configPath
  private var library = Config.defaultLibrary
  private var error: String?

  /// Where files worth keeping go (agents' notes, guides): expanded, and
  /// created if missing.
  var libraryURL: URL {
    load()
    let url = URL(fileURLWithPath: (library as NSString).expandingTildeInPath).standardizedFileURL
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  /// For `app.config`: the file, the values in effect, any error.
  var json: [String: Any] {
    let library = libraryURL.path  // loads the file
    var info: [String: Any] = ["path": path, "values": ["library": self.library], "library": library]
    if let error { info["error"] = error }
    return info
  }

  /// Read the file. Missing: defaults. Invalid: keep the last good values.
  private func load() {
    guard let data = FileManager.default.contents(atPath: path) else {
      library = Config.defaultLibrary
      error = nil
      return
    }
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: data)
    } catch {
      self.error = "\(name): \(Config.describe(error, in: data))"
      return
    }
    guard let settings = object as? [String: Any] else {
      error = "\(name): expected an object, like {\"library\": \"~/Kan\"}"
      return
    }
    if let unknown = settings.keys.sorted().first(where: { $0 != "library" }) {
      error = "\(name): unknown setting \"\(unknown)\" (known: library)"
      return
    }
    if let value = settings["library"] {
      guard let text = value as? String, !text.isEmpty else {
        error = "\(name): expected a path string for \"library\""
        return
      }
      library = text
    } else {
      library = Config.defaultLibrary
    }
    error = nil
  }

  private var name: String { (path as NSString).lastPathComponent }

  /// JSONSerialization reports a character offset; people and agents
  /// need a line. Also used for plugin manifests.
  static func describe(_ error: Error, in data: Data) -> String {
    let info = (error as NSError).userInfo
    let reason = (info["NSDebugDescription"] as? String) ?? error.localizedDescription
    guard !reason.contains("line"), let offset = info["NSJSONSerializationErrorIndex"] as? Int else { return reason }
    let line = data.prefix(offset).filter { $0 == 0x0A }.count + 1
    return "line \(line): \(reason)"
  }
}
