import AppKit
import KanRPC

/// Remembers open tabs across launches. Cookies and site data already persist
/// in the Chromium profile; this only restores which pages were open.
enum SessionStore {
  private static var file: URL { KanRPC.supportDirectory.appendingPathComponent("session.json") }
  private static var pending: DispatchWorkItem?

  /// Every window, the one used last first.
  struct Session {
    var windows: [Window]
  }

  struct Window {
    var tabs: [Entry]
    var active: Int
    var groups: [Group] = []
    /// Where the window was; nil in sessions from before windows.
    var frame: NSRect?
  }

  struct Entry {
    var url: String
    var title = ""
    /// Index into the window's `groups`.
    var group: Int?
    /// Who last changed its group (Tab.groupedBy), kept even out of a group.
    var groupedBy: String?
  }

  struct Group {
    var name: String
    var color: String
    var collapsed: Bool
  }

  /// `{"windows": [window]}`; sessions from before windows are one window
  /// (`{"tabs", "active", "groups"}`).
  static func load() -> Session? {
    guard let data = try? Data(contentsOf: file),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    let windows = (object["windows"] as? [[String: Any]] ?? [object]).compactMap(window)
    return windows.isEmpty ? nil : Session(windows: windows)
  }

  private static func window(_ object: [String: Any]) -> Window? {
    guard let tabs = object["tabs"] as? [Any] else { return nil }
    // Entries are {"url", "title", "group"?, "groupedBy"?}; older sessions stored bare URL strings.
    let entries: [Entry] = tabs.compactMap { entry in
      if let url = entry as? String { return Entry(url: url) }
      guard let dict = entry as? [String: Any], let url = dict["url"] as? String else { return nil }
      return Entry(url: url, title: dict["title"] as? String ?? "", group: dict["group"] as? Int,
                   groupedBy: dict["groupedBy"] as? String)
    }
    guard !entries.isEmpty else { return nil }
    let groups = (object["groups"] as? [[String: Any]] ?? []).map { g in
      Group(name: g["name"] as? String ?? "", color: g["color"] as? String ?? "grey",
            collapsed: g["collapsed"] as? Bool ?? false)
    }
    let frame = (object["frame"] as? String).map(NSRectFromString).flatMap { $0.isEmpty ? nil : $0 }
    return Window(tabs: entries, active: object["active"] as? Int ?? 0, groups: groups, frame: frame)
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
    let windows = session.windows.map { window -> [String: Any] in
      let tabs = window.tabs.map { tab -> [String: Any] in
        var entry: [String: Any] = ["url": tab.url, "title": tab.title]
        if let group = tab.group { entry["group"] = group }
        if let by = tab.groupedBy { entry["groupedBy"] = by }
        return entry
      }
      let groups = window.groups.map {
        ["name": $0.name, "color": $0.color, "collapsed": $0.collapsed] as [String: Any]
      }
      var object: [String: Any] = ["tabs": tabs, "active": window.active, "groups": groups]
      if let frame = window.frame { object["frame"] = NSStringFromRect(frame) }
      return object
    }
    guard let data = try? JSONSerialization.data(withJSONObject: ["windows": windows], options: [.prettyPrinted])
    else { return }
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: file, options: .atomic)
  }
}
