import Foundation
import KanRPC

/// Kan's settings: a JSON file the person or their agent edits, with no
/// settings screen (`kan app config` shows where it is and whether it is
/// valid). Saving it applies it; a broken file keeps the last good values
/// and reports what is wrong.
final class Config {
  static let defaultLibrary = "~/Kan"

  let path = KanRPC.configPath
  /// Where files worth keeping go (agents' notes, guides), expanded.
  private(set) var library = URL(fileURLWithPath: (Config.defaultLibrary as NSString).expandingTildeInPath)
  /// What is wrong with the file, if anything.
  private(set) var error: String?
  /// The values as written, for `app.config`.
  private(set) var values: [String: Any] = ["library": Config.defaultLibrary]

  /// The folder (a new or replaced file) and the file (saved in place).
  private var folderWatcher: DispatchSourceFileSystemObject?
  private var fileWatcher: FileWatcher?
  private var pending: DispatchWorkItem?

  init() {
    load()
    watch()
  }

  /// Read the file. Missing: defaults. Invalid: keep what we have.
  func load() {
    defer { ensureLibrary() }
    if fileWatcher?.gaveUp ?? true, FileManager.default.fileExists(atPath: path) {
      fileWatcher = FileWatcher(path: path) { [weak self] in self?.changed() }
    }
    guard let data = FileManager.default.contents(atPath: path) else {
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
    var library = Config.defaultLibrary
    if let value = settings["library"] {
      guard let text = value as? String, !text.isEmpty else {
        error = "\(name): expected a path string for \"library\""
        return
      }
      library = text
    }
    self.library = URL(fileURLWithPath: (library as NSString).expandingTildeInPath).standardizedFileURL
    values = ["library": library]
    error = nil
  }

  private var name: String { (path as NSString).lastPathComponent }

  /// JSONSerialization reports a character offset; people and agents
  /// need a line.
  private static func describe(_ error: Error, in data: Data) -> String {
    let info = (error as NSError).userInfo
    let reason = (info["NSDebugDescription"] as? String) ?? error.localizedDescription
    guard !reason.contains("line"), let offset = info["NSJSONSerializationErrorIndex"] as? Int else { return reason }
    let line = data.prefix(offset).filter { $0 == 0x0A }.count + 1
    return "line \(line): \(reason)"
  }

  private func ensureLibrary() {
    try? FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
  }

  /// Editors save by replacing the file, so watch its folder.
  private func watch() {
    let folder = (path as NSString).deletingLastPathComponent
    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    let fd = open(folder, O_EVTONLY)
    guard fd >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
    source.setEventHandler { [weak self] in self?.changed() }
    source.setCancelHandler { close(fd) }
    source.resume()
    folderWatcher = source
  }

  private func changed() {
    pending?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.load() }
    pending = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
  }

  /// For `app.config`.
  var json: [String: Any] {
    var info: [String: Any] = ["path": path, "values": values, "library": library.path]
    if let error { info["error"] = error }
    return info
  }
}
