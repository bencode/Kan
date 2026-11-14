import Foundation
import KanRPC

/// Remembers open tabs across launches. Cookies and site data already persist
/// in the Chromium profile; this only restores which pages were open.
enum SessionStore {
  private static var file: URL { KanRPC.supportDirectory.appendingPathComponent("session.json") }
  private static var pending: DispatchWorkItem?

  struct Session {
    var urls: [String]
    var titles: [String] = []
    var active: Int
    /// Per tab: index into `groups`, or nil.
    var tabGroups: [Int?] = []
    var groups: [Group] = []
  }

  struct Group {
    var name: String
    var color: String
    var collapsed: Bool
  }

  static func load() -> Session? {
    guard let data = try? Data(contentsOf: file),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let tabs = object["tabs"] as? [Any], !tabs.isEmpty else { return nil }
    // Entries are {"url", "title", "group"?}; older sessions stored bare URL strings.
    let entries: [(String, String, Int?)] = tabs.compactMap { entry in
      if let url = entry as? String { return (url, "", nil) }
      guard let dict = entry as? [String: Any], let url = dict["url"] as? String else { return nil }
      return (url, dict["title"] as? String ?? "", dict["group"] as? Int)
    }
    guard !entries.isEmpty else { return nil }
    let groups = (object["groups"] as? [[String: Any]] ?? []).map { g in
      Group(name: g["name"] as? String ?? "", color: g["color"] as? String ?? "grey",
            collapsed: g["collapsed"] as? Bool ?? false)
    }
    return Session(urls: entries.map(\.0), titles: entries.map(\.1), active: object["active"] as? Int ?? 0,
                   tabGroups: entries.map(\.2), groups: groups)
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
    let tabs = session.urls.enumerated().map { i, url -> [String: Any] in
      var entry: [String: Any] = ["url": url, "title": i < session.titles.count ? session.titles[i] : ""]
      if i < session.tabGroups.count, let group = session.tabGroups[i] { entry["group"] = group }
      return entry
    }
    let groups = session.groups.map { ["name": $0.name, "color": $0.color, "collapsed": $0.collapsed] as [String: Any] }
    let object: [String: Any] = ["tabs": tabs, "active": session.active, "groups": groups]
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted]) else { return }
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: file, options: .atomic)
  }
}
