import Foundation
import KanRPC

/// Kan's settings: a JSON file the person or their agent edits, with no
/// settings screen (`kan app config` shows where it is and whether it is
/// valid). It is read whenever a setting is used, so a saved file applies at
/// once with nothing watching it; a broken file keeps the last good values
/// and reports what is wrong.
final class Config {
  static let defaultLibrary = "~/Kan"

  /// The plugin the side panel shows when none is named or was used last:
  /// Kan's own, in the open, one line to change.
  static let defaultSidePanel = "navigation"

  /// The settings in effect. Missing keys have their defaults.
  struct Settings {
    var library = Config.defaultLibrary
    /// Plugins that do not load (`plugins.disabled`), even if listed in
    /// `plugins.enabled`.
    var disabledPlugins: [String] = []
    /// Plugins on although their manifests say `"enabled": false`
    /// (`plugins.enabled`).
    var enabledPlugins: [String] = []
    /// The side panel's default plugin; nil: none, the person chooses.
    var sidePanel: String? = Config.defaultSidePanel
    /// Each plugin's own settings, by id (`plugins.settings`): objects Kan
    /// keeps as written and never reads; the plugin does, from app.config.
    var pluginSettings: [String: Any] = [:]

    var json: [String: Any] {
      var plugins: [String: Any] = ["enabled": enabledPlugins, "disabled": disabledPlugins]
      if !pluginSettings.isEmpty { plugins["settings"] = pluginSettings }
      return ["library": library, "plugins": plugins, "side_panel": sidePanel.map { $0 as Any } ?? NSNull()]
    }
  }

  /// A setting: its key, and how a value from the file sets it (nil: the
  /// key is absent). Returns an error message for a bad value.
  private struct Key {
    let name: String
    let apply: (Any?, inout Settings) -> String?
  }

  private static let keys: [Key] = [
    Key(name: "library") { value, settings in
      guard let value else { return nil }
      guard let text = value as? String, !text.isEmpty else { return "expected a path string for \"library\"" }
      settings.library = text
      return nil
    },
    Key(name: "plugins") { value, settings in
      guard let value else { return nil }
      guard let plugins = value as? [String: Any] else { return "expected an object for \"plugins\", like {\"disabled\": []}" }
      if let unknown = plugins.keys.sorted().first(where: { !["enabled", "disabled", "settings"].contains($0) }) {
        return "unknown setting \"plugins.\(unknown)\" (known: plugins.enabled, plugins.disabled, plugins.settings)"
      }
      if let value = plugins["settings"] {
        guard let each = value as? [String: Any], each.values.allSatisfy({ $0 is [String: Any] }) else {
          return "plugins.settings must be an object of each plugin's settings, like {\"agents\": {…}}"
        }
        settings.pluginSettings = each
      }
      for (key, list) in [("enabled", \Settings.enabledPlugins), ("disabled", \Settings.disabledPlugins)] {
        guard let value = plugins[key] else { continue }
        guard let ids = value as? [String] else { return "plugins.\(key) must be a list of plugin ids" }
        settings[keyPath: list] = ids
      }
      return nil
    },
    Key(name: "side_panel") { value, settings in
      guard let value else { return nil }
      if value is NSNull { settings.sidePanel = nil; return nil }
      guard let id = value as? String, !id.isEmpty else { return "side_panel must be a plugin id or null" }
      settings.sidePanel = id
      return nil
    },
  ]

  let path = KanRPC.configPath
  private var settings = Settings()
  private var error: String?

  /// The settings in effect now, from any thread: the file's, or the last
  /// good ones when it is broken (with what is wrong). A file broken since
  /// launch has no good values yet: the defaults apply until it is fixed.
  static func current(_ path: String = KanRPC.configPath) -> (settings: Settings, error: String?) {
    lock.lock()
    defer { lock.unlock() }
    switch read(path) {
    case .success(let read):
      lastGood = read
      return (read, nil)
    case .failure(let failure):
      return (lastGood, failure.message)
    }
  }
  private static let lock = NSLock()
  nonisolated(unsafe) private static var lastGood = Settings()

  /// Where files worth keeping go (agents' notes, guides): expanded, and
  /// created if missing.
  var libraryURL: URL {
    load()
    let url = URL(fileURLWithPath: (settings.library as NSString).expandingTildeInPath).standardizedFileURL
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  /// For `app.config`: the file, the values in effect, any error.
  var json: [String: Any] {
    let library = libraryURL.path  // loads the file
    var info: [String: Any] = ["path": path, "values": settings.json, "library": library]
    if let error { info["error"] = error }
    return info
  }

  /// Read the file. Missing: defaults. Invalid: keep the last good values.
  private func load() {
    (settings, error) = Config.current(path)
  }

  struct Failure: Error {
    let message: String
  }

  /// The settings in a file: defaults when it is missing, or what is wrong
  /// with it. Keeps no state, so any thread may call it.
  static func read(_ path: String) -> Result<Settings, Failure> {
    let name = (path as NSString).lastPathComponent
    guard let data = FileManager.default.contents(atPath: path) else { return .success(Settings()) }
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: data)
    } catch {
      return .failure(Failure(message: "\(name): \(describe(error, in: data))"))
    }
    guard let values = object as? [String: Any] else {
      return .failure(Failure(message: "\(name): expected an object, like {\"library\": \"~/Kan\"}"))
    }
    let known = keys.map(\.name)
    if let unknown = values.keys.sorted().first(where: { !known.contains($0) }) {
      return .failure(Failure(message: "\(name): unknown setting \"\(unknown)\" (known: \(known.joined(separator: ", ")))"))
    }
    var settings = Settings()
    for key in keys {
      if let problem = key.apply(values[key.name], &settings) { return .failure(Failure(message: "\(name): \(problem)")) }
    }
    return .success(settings)
  }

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
