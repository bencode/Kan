import Foundation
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
    _ = try manifest(id, in: folder)  // a plugin without a valid manifest does not load
    let root = folder.standardizedFileURL
    var file = root.appendingPathComponent(String(path.drop { $0 == "/" })).standardizedFileURL
    if isDirectory(file) { file.appendPathComponent("index.html") }
    guard file.path.hasPrefix(root.path + "/") else {
      throw Failure("\(id): \(path) is outside the plugin's folder")
    }
    guard FileManager.default.isReadableFile(atPath: file.path) else {
      throw Failure("\(id): no file \(file.path.dropFirst(root.path.count + 1))")
    }
    return file
  }

  /// Every plugin, for `app.plugins`: id, name, version, description, icon,
  /// path, builtin; a plugin that cannot load says why in `error`.
  static func list() -> [[String: Any]] {
    let directories = [userDirectory] + (builtinDirectory.map { [$0] } ?? [])
    let ids = Set(directories.flatMap { directory in
      ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
        .filter { !$0.hasPrefix(".") && isDirectory(directory.appendingPathComponent($0)) }
    })
    return ids.sorted().compactMap { id in
      guard let (folder, builtin) = folder(id) else { return nil }
      var info: [String: Any] = ["id": id, "path": folder.path, "builtin": builtin]
      do {
        guard isValidId(id) else {
          throw Failure("\(id): a plugin's folder name is its id: lowercase letters, digits and -")
        }
        let manifest = try manifest(id, in: folder)
        info["name"] = manifest.name
        info["version"] = manifest.version
        if let description = manifest.description { info["description"] = description }
        if let icon = manifest.icon { info["icon"] = "kan://\(id)/\(icon)" }
      } catch {
        info["error"] = "\(error)"
      }
      return info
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
    // Other keys are left for later (permissions, for a plugin market).
    func text(_ key: String) throws -> String? {
      guard let value = fields[key] else { return nil }
      guard let text = value as? String, !text.isEmpty else {
        throw Failure("\(file): \"\(key)\" must be a non-empty string")
      }
      return text
    }
    guard let name = try text("name") else { throw Failure("\(file): \"name\" is required") }
    guard let version = try text("version") else { throw Failure("\(file): \"version\" is required") }
    return Manifest(name: name, version: version, description: try text("description"), icon: try text("icon"))
  }

  private static func isDirectory(_ url: URL) -> Bool {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
  }
}
