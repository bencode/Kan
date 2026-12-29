import AppKit
import KanRPC

/// Kan plugins: a folder of static files (a built Svelte or React app works
/// as is) with `index.html` and a `manifest.json` shaped like a Chrome
/// extension's, shown at kan://<id>/ where the id is the folder's name. A
/// plugin page can run any Kan command with `kan.call(method, params)` (see
/// Commands.handlePluginCall); other pages cannot open it or load its files.
///
/// Everything is read when used, with nothing watching the folders: after
/// changing a plugin, reload its page. Called from CEF's IO thread too, so
/// this keeps no state.
enum Plugins {
  /// The person's (and their agents') plugins, next to config.json.
  static var userDirectory: URL {
    URL(fileURLWithPath: KanRPC.configPath).deletingLastPathComponent()
      .appendingPathComponent("plugins", isDirectory: true)
  }

  /// What Kan serves at kan://<id>/__kan/ for every plugin.
  static var kanDirectory: URL? {
    Bundle.main.resourceURL?.appendingPathComponent("kan-client", isDirectory: true)
  }

  /// Plugins that come with Kan; a user plugin with the same id wins.
  static var builtinDirectory: URL? {
    Bundle.main.resourceURL?.appendingPathComponent("plugins", isDirectory: true)
  }

  struct Manifest {
    let name: String
    let version: String
    let description: String?
    /// A path inside the plugin's folder.
    let icon: String?
    /// The page shown in the side panel, a path inside the folder
    /// (Chrome's `"side_panel": {"default_path": …}`).
    let sidePanel: String?
    /// The keys that show or hide its side panel (`"side_panel": {"shortcut":
    /// "cmd+shift+k"}`), read when Kan starts.
    let shortcut: String?
    /// Its toolbar button and popup (Chrome's `"action"`).
    let action: Popup?
    /// Local sockets its pages may reach with `socket.request` (`"sockets":
    /// ["~/.config/herdr/herdr.sock"]`), with `~` expanded.
    let sockets: [String]
    /// A function Kan runs on events (see Backgrounds).
    let background: Background?
    /// How agents use the plugin: a markdown file in the folder (`kan plugin skill`).
    let skill: String?
    /// Whether it is on unless config.json says otherwise (`"enabled": false`:
    /// off until listed in `plugins.enabled`).
    let enabledByDefault: Bool
  }

  /// `"action": {"default_popup": "popup.html", "default_icon": "icon.png",
  /// "shortcut": "cmd+shift+e", "width": 320, "height": 240}`; without
  /// `default_icon`, the plugin's icon.
  struct Popup {
    let page: String
    let icon: URL
    /// The keys that show or hide it, read when Kan starts.
    let shortcut: String?
    let size: NSSize
  }

  /// `"background": {"script": "background.js", "events": […]}`: an ES
  /// module whose default export Kan calls with each event named.
  struct Background {
    let script: String
    let events: [String]
  }

  /// Events a background can be woken by.
  static let backgroundEvents = ["tab.created", "tab.updated", "tab.loaded", "tab.grouped", "statement.changed"]

  /// Plugins with a background, enabled and loading, with their manifests'
  /// backgrounds.
  static func backgrounds() -> [(id: String, background: Background)] {
    all().compactMap { plugin in
      guard plugin.enabled, case .success(let manifest) = plugin.manifest,
            let background = manifest.background else { return nil }
      return (plugin.id, background)
    }
  }

  /// A plugin that offers a side panel.
  struct Panel {
    let id: String
    let name: String
    let url: String
    /// The icon file, if the manifest names one that exists.
    let icon: URL?
    /// Keys that show or hide it, as `app.key` takes them.
    let shortcut: String?
  }

  /// A plugin that offers a toolbar button.
  struct Action {
    let id: String
    let name: String
    let url: String
    let icon: URL
    let shortcut: String?
    let size: NSSize
  }

  /// Plugins with a toolbar button, enabled and loading, by id.
  static func actions() -> [Action] {
    all().compactMap { plugin in
      guard plugin.enabled, case .success(let manifest) = plugin.manifest, let popup = manifest.action else { return nil }
      return Action(id: plugin.id, name: manifest.name, url: "kan://\(plugin.id)/\(popup.page)", icon: popup.icon,
                    shortcut: popup.shortcut, size: popup.size)
    }
  }

  /// Whether a plugin's manifest lists this socket (`"sockets"`).
  static func allowsSocket(_ id: String, _ path: String) -> Bool {
    guard let manifest = folder(id).flatMap({ try? self.manifest(id, in: $0.0) }) else { return false }
    return manifest.sockets.contains(LocalSocket.expand(path))
  }

  struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
  }

  /// The file kan://<id>/<path> shows. An empty path or a folder means its
  /// index.html.
  static func resolve(_ id: String, _ path: String) throws -> URL {
    guard isValidId(id), let (folder, _) = folder(id) else {
      throw Failure("no plugin \"\(id)\" in \(userDirectory.path)")
    }
    let loaded = try manifest(id, in: folder)  // a plugin without a valid manifest does not load
    guard enabled(id, loaded, Config.current().settings) else { throw Failure(offReason(id, loaded)) }
    // kan://<id>/__kan/… is Kan's, the same for every plugin: the page that
    // runs a background, and the client it uses (Resources/kan-client).
    let relative = String(path.drop { $0 == "/" })
    let kanFiles = relative.hasPrefix("__kan/")
    guard let base = kanFiles ? kanDirectory : folder else { throw Failure("\(id): no \(relative) in this build of Kan") }
    let root = base.standardizedFileURL
    var file = root.appendingPathComponent(kanFiles ? String(relative.dropFirst("__kan/".count)) : relative)
      .standardizedFileURL
    if isDirectory(file) { file.appendPathComponent("index.html") }
    guard file.path.hasPrefix(root.path + "/") else {
      throw Failure("\(id): \(path) is outside the plugin's folder")
    }
    guard FileManager.default.isReadableFile(atPath: file.path) else {
      throw Failure("\(id): no file \(file.path.dropFirst(root.path.count + 1))")
    }
    return file
  }

  /// The plugin a kan:// address belongs to, nil for any other address.
  static func id(of url: String) -> String? {
    guard url.hasPrefix("kan://") else { return nil }
    return url.dropFirst("kan://".count).split(whereSeparator: { "/?#".contains($0) }).first.map(String.init)
  }

  /// Whether the plugin is on (see `enabled`). Read when used, from any thread.
  static func isEnabled(_ id: String) -> Bool {
    let manifest = folder(id).flatMap { try? self.manifest(id, in: $0.0) }
    return enabled(id, manifest, Config.current().settings)
  }

  /// The one rule for whether a plugin is on: off in `plugins.disabled`,
  /// else on in `plugins.enabled`, else as its manifest says (on unless
  /// `"enabled": false`; `manifest` nil: it has none that loads).
  private static func enabled(_ id: String, _ manifest: Manifest?, _ settings: Config.Settings) -> Bool {
    if settings.disabledPlugins.contains(id) { return false }
    if settings.enabledPlugins.contains(id) { return true }
    return manifest?.enabledByDefault ?? true
  }

  /// Why a plugin that is off is off, for the person reading the error.
  static func offReason(_ id: String, _ manifest: Manifest?) -> String {
    manifest?.enabledByDefault == false && !Config.current().settings.disabledPlugins.contains(id)
      ? "plugin \"\(id)\" is off by default; list it in config.json's plugins.enabled to turn it on"
      : "plugin \"\(id)\" is disabled in config.json (plugins.disabled)"
  }

  /// `offReason` for a plugin by id.
  static func offReason(_ id: String) -> String {
    offReason(id, folder(id).flatMap { try? manifest(id, in: $0.0) })
  }

  /// Every plugin, for `app.plugins`: id, name, version, description, icon,
  /// path, builtin, enabled; a plugin that cannot load says why in `error`.
  static func list() -> [[String: Any]] {
    all().map { plugin in
      var info: [String: Any] = ["id": plugin.id, "path": plugin.folder.path, "builtin": plugin.builtin,
                                 "enabled": plugin.enabled]
      switch plugin.manifest {
      case .success(let manifest):
        info["name"] = manifest.name
        info["version"] = manifest.version
        if let description = manifest.description { info["description"] = description }
        if !manifest.enabledByDefault { info["default"] = false }
        if let icon = manifest.icon { info["icon"] = "kan://\(plugin.id)/\(icon)" }
        if let panel = manifest.sidePanel { info["sidePanel"] = "kan://\(plugin.id)/\(panel)" }
        if let shortcut = manifest.shortcut { info["shortcut"] = shortcut }
        if let popup = manifest.action {
          info["popup"] = ["url": "kan://\(plugin.id)/\(popup.page)"]
            .merging(popup.shortcut.map { ["shortcut": $0] } ?? [:]) { $1 }
        }
        if !manifest.sockets.isEmpty { info["sockets"] = manifest.sockets }
        if manifest.skill != nil { info["skill"] = "kan plugin skill \(plugin.id)" }
        if let background = manifest.background {
          var state = Backgrounds.shared.state(of: plugin.id)
          state["script"] = background.script
          state["events"] = background.events
          info["background"] = state
        }
      case .failure(let error):
        info["error"] = "\(error)"
      }
      return info
    }
  }

  /// How agents use a plugin: the markdown its manifest's "skill" names.
  static func skill(_ id: String) throws -> String {
    guard isValidId(id), let (folder, _) = folder(id) else {
      throw Failure("no plugin \"\(id)\" in \(userDirectory.path)")
    }
    guard let path = try manifest(id, in: folder).skill else {
      throw Failure("plugin \"\(id)\" has no skill: its manifest.json names none (\"skill\": \"SKILL.md\")")
    }
    return try String(contentsOf: resolve(id, path), encoding: .utf8)
  }

  /// Plugins with a side panel, by id; those that are disabled or do not
  /// load are left out.
  static func panels() -> [Panel] {
    all().compactMap { plugin in
      guard plugin.enabled, case .success(let manifest) = plugin.manifest,
            let path = manifest.sidePanel else { return nil }
      return Panel(id: plugin.id, name: manifest.name, url: "kan://\(plugin.id)/\(path)",
                   icon: manifest.icon.flatMap { try? resolve(plugin.id, $0) }, shortcut: manifest.shortcut)
    }
  }

  /// Every plugin folder, user first, with its manifest or why it does not
  /// load, and whether it is on.
  private static func all()
    -> [(id: String, folder: URL, builtin: Bool, manifest: Result<Manifest, Error>, enabled: Bool)] {
    let settings = Config.current().settings
    let directories = [userDirectory] + (builtinDirectory.map { [$0] } ?? [])
    let ids = Set(directories.flatMap { directory in
      ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
        .filter { !$0.hasPrefix(".") && isDirectory(directory.appendingPathComponent($0)) }
    })
    return ids.sorted().compactMap { id in
      guard let (folder, builtin) = folder(id) else { return nil }
      let manifest = Result<Manifest, Error> {
        guard isValidId(id) else {
          throw Failure("\(id): a plugin's folder name is its id: lowercase letters, digits and -")
        }
        return try self.manifest(id, in: folder)
      }
      return (id, folder, builtin, manifest, enabled(id, try? manifest.get(), settings))
    }
  }

  // MARK: Helpers

  static func isValidId(_ id: String) -> Bool {
    id.range(of: #"^[a-z0-9-]+$"#, options: .regularExpression) != nil
  }

  /// The plugin's folder, the user's before Kan's own.
  private static func folder(_ id: String) -> (URL, builtin: Bool)? {
    let user = userDirectory.appendingPathComponent(id, isDirectory: true)
    if isDirectory(user) { return (user, false) }
    if let builtin = builtinDirectory?.appendingPathComponent(id, isDirectory: true), isDirectory(builtin) {
      return (builtin, true)
    }
    return nil
  }

  private static func manifest(_ id: String, in folder: URL) throws -> Manifest {
    let file = "\(id)/manifest.json"
    guard let data = FileManager.default.contents(atPath: folder.appendingPathComponent("manifest.json").path) else {
      throw Failure("\(file) is missing; it needs at least {\"name\": …, \"version\": …}")
    }
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: data)
    } catch {
      throw Failure("\(file): \(Config.describe(error, in: data))")
    }
    guard let fields = object as? [String: Any] else {
      throw Failure("\(file): expected an object, like {\"name\": …, \"version\": …}")
    }
    // Other keys are ignored.
    func text(_ key: String) throws -> String? {
      guard let value = fields[key] else { return nil }
      guard let text = value as? String, !text.isEmpty else {
        throw Failure("\(file): \"\(key)\" must be a non-empty string")
      }
      return text
    }
    guard let name = try text("name") else { throw Failure("\(file): \"name\" is required") }
    guard let version = try text("version") else { throw Failure("\(file): \"version\" is required") }
    var sidePanel: String?
    var shortcut: String?
    if let value = fields["side_panel"] {
      let shape = "\"side_panel\" must be like {\"default_path\": \"panel.html\", \"shortcut\": \"cmd+shift+k\"}"
      guard let panel = value as? [String: Any], let path = panel["default_path"] as? String, !path.isEmpty else {
        throw Failure("\(file): \(shape)")
      }
      sidePanel = path
      if let keys = panel["shortcut"] {
        guard let keys = keys as? String, !keys.isEmpty else { throw Failure("\(file): \(shape)") }
        shortcut = keys
      }
    }
    var action: Popup?
    if let value = fields["action"] {
      let shape = "\"action\" must be like {\"default_popup\": \"popup.html\", \"default_icon\": \"icon.png\", "
        + "\"shortcut\": \"cmd+shift+e\", \"width\": 320, \"height\": 240}, 200 to 800 wide and 100 to 600 high"
      guard let object = value as? [String: Any], let page = object["default_popup"] as? String, !page.isEmpty,
            let width = object["width", default: 320] as? Int, (200...800).contains(width),
            let height = object["height", default: 240] as? Int, (100...600).contains(height) else {
        throw Failure("\(file): \(shape)")
      }
      for key in ["default_icon", "shortcut"] where object[key] != nil {
        guard let text = object[key] as? String, !text.isEmpty else { throw Failure("\(file): \(shape)") }
      }
      guard let name = try object["default_icon"] as? String ?? text("icon") else {
        throw Failure("\(file): \"action\" needs an icon: \"default_icon\" in it, or the plugin's \"icon\"")
      }
      let icon = folder.appendingPathComponent(name).standardizedFileURL
      guard icon.path.hasPrefix(folder.standardizedFileURL.path + "/"), !isDirectory(icon),
            FileManager.default.isReadableFile(atPath: icon.path) else {
        throw Failure("\(file): no icon file \(name)")
      }
      action = Popup(page: page, icon: icon, shortcut: object["shortcut"] as? String,
                     size: NSSize(width: width, height: height))
    }
    var sockets: [String] = []
    if let value = fields["sockets"] {
      guard let paths = value as? [String], paths.allSatisfy({ LocalSocket.expand($0).hasPrefix("/") }) else {
        throw Failure("\(file): \"sockets\" must be paths, absolute or ~/…, like [\"~/.config/herdr/herdr.sock\"]")
      }
      sockets = paths.map(LocalSocket.expand)
    }
    var background: Background?
    if let value = fields["background"] {
      let shape = "\"background\" must be like {\"script\": \"background.js\", \"events\": [\"tab.created\"]}"
      guard let object = value as? [String: Any], let script = object["script"] as? String, !script.isEmpty,
            let events = object["events"] as? [String], !events.isEmpty else { throw Failure("\(file): \(shape)") }
      if let unknown = events.first(where: { !backgroundEvents.contains($0) }) {
        throw Failure("\(file): no background event \"\(unknown)\" (known: \(backgroundEvents.joined(separator: ", ")))")
      }
      background = Background(script: script, events: events)
    }
    let enabled = fields["enabled"] ?? kCFBooleanTrue as Any
    guard CFGetTypeID(enabled as CFTypeRef) == CFBooleanGetTypeID(), let enabled = enabled as? Bool else {
      throw Failure("\(file): \"enabled\" must be true or false")
    }
    return Manifest(name: name, version: version, description: try text("description"), icon: try text("icon"),
                    sidePanel: sidePanel, shortcut: shortcut, action: action, sockets: sockets, background: background, skill: try text("skill"), enabledByDefault: enabled)
  }

  private static func isDirectory(_ url: URL) -> Bool {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
  }
}
