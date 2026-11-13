import Foundation
import KanRPC

/// Remembers open tabs across launches. Cookies and site data already persist
/// in the Chromium profile; this only restores which pages were open.
enum SessionStore {
  private static var file: URL { KanRPC.supportDirectory.appendingPathComponent("session.json") }
  private static var pending: DispatchWorkItem?

  struct Session {
    var urls: [String]
    var active: Int
  }

  static func load() -> Session? {
    guard let data = try? Data(contentsOf: file),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let urls = object["tabs"] as? [String], !urls.isEmpty else { return nil }
    return Session(urls: urls, active: object["active"] as? Int ?? 0)
  }

  /// Debounced so a burst of navigations writes once.
  static func save(_ session: Session) {
    pending?.cancel()
    let work = DispatchWorkItem { write(session) }
    pending = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
  }

  static func saveNow(_ session: Session) {
    pending?.cancel()
    write(session)
  }

  private static func write(_ session: Session) {
    let object: [String: Any] = ["tabs": session.urls, "active": session.active]
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted]) else { return }
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: file, options: .atomic)
  }
}
