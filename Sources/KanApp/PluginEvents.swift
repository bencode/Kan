import AppKit
import CEFBridge

/// What plugins hear about a window: built here from what happened, and
/// delivered to plugin pages that listen with `kan.on` (the side panel,
/// popups and plugin pages in tabs) and to backgrounds whose manifests name the event
/// (with the whole tab, as tab.list shows it). Disabled plugins hear nothing.
final class PluginEvents {
  private unowned let window: BrowserWindowController

  init(window: BrowserWindowController) {
    self.window = window
  }

  /// The tab the person sees changed (Chrome's tabs.onActivated).
  func tabActivated(_ tab: Tab) {
    toPages("tab.activated", ["tab": tab.id])
  }

  /// A tab's address, title or loading changed: tab.updated with what
  /// changed since plugins last heard (Chrome's tabs.onUpdated changeInfo).
  func tabUpdated(_ tab: Tab) {
    let now = (url: tab.browser.url, title: tab.browser.title, loading: tab.browser.loading)
    var changes: [String: Any] = [:]
    if now.url != tab.reported?.url { changes["url"] = now.url }
    if now.title != tab.reported?.title { changes["title"] = now.title }
    if now.loading != tab.reported?.loading { changes["loading"] = now.loading }
    let loaded = tab.reported?.loading == true && !now.loading
    tab.reported = now
    if !changes.isEmpty {
      changes["tab"] = tab.id
      toPages("tab.updated", changes)
    }
    // Backgrounds hear when a page has finished loading, reloads included
    // (Chrome's tabs.onUpdated status "complete").
    if loaded { toBackgrounds("tab.loaded", ["tab": window.describe(tab)]) }
    // Backgrounds hear of a new address or title, not of loading.
    var address: [String: Any] = [:]
    if now.url != tab.reportedAddress?.url { address["url"] = now.url }
    if now.title != tab.reportedAddress?.title { address["title"] = now.title }
    tab.reportedAddress = (now.url, now.title)
    if !address.isEmpty { toBackgrounds("tab.updated", ["tab": window.describe(tab), "changed": address]) }
  }

  /// A tab opened (not restored with the session).
  func tabCreated(_ tab: Tab, opener: Tab?) {
    var data: [String: Any] = ["tab": window.describe(tab)]
    if let opener { data["opener"] = opener.id }
    toBackgrounds("tab.created", data)
  }

  /// After tabs or groups changed: for each tab whose group is not the one
  /// backgrounds last heard, who changed it (`groupedBy`) and tab.grouped.
  func groupsChanged() {
    for tab in window.tabs where tab.group?.id != tab.reportedGroup {
      tab.groupedBy = Caller.current.actor
      var data: [String: Any] = ["tab": window.describe(tab), "by": Caller.current.actor]
      if let from = tab.reportedGroup { data["from"] = from }
      if let to = tab.group?.id { data["to"] = to }
      tab.reportedGroup = tab.group?.id
      toBackgrounds("tab.grouped", data)
    }
  }

  /// A statement was added, changed or deleted (backgrounds hear it once,
  /// from Commands).
  func statementChanged(_ change: Statements.Change) {
    toPages("statement.changed", change.event)
  }

  private func toBackgrounds(_ type: String, _ data: [String: Any]) {
    var event = data
    event["type"] = type
    event["time"] = Int64(Date().timeIntervalSince1970 * 1000)
    Backgrounds.shared.dispatch(event)
  }

  private func toPages(_ event: String, _ data: [String: Any]) {
    guard let json = try? JSONSerialization.data(withJSONObject: ["event": event, "data": data]) else { return }
    let message = String(decoding: json, as: UTF8.self)
    if let plugin = window.sidePanel.plugin, Plugins.isEnabled(plugin) {
      window.sidePanel.browser?.sendPluginEvent(message)
    }
    for popup in window.actionPopups {
      guard let browser = popup.browser, Plugins.isEnabled(popup.plugin) else { continue }
      browser.sendPluginEvent(message)
    }
    for tab in window.tabs {
      guard let id = Plugins.id(of: tab.browser.url), Plugins.isEnabled(id) else { continue }
      tab.browser.sendPluginEvent(message)
    }
  }
}

extension BrowserWindowController {
  /// A tab as commands and plugin events report it (tab.list's shape), with
  /// the window it is in and whether it is the one that window shows.
  func describe(_ tab: Tab) -> [String: Any] {
    var info: [String: Any] = [
      "id": tab.id,
      "url": tab.browser.url,
      "title": tab.browser.title,
      "loading": tab.browser.loading,
      "active": tab === activeTab,
      "window": id,
    ]
    info["state"] = Commands.stateName(tab)
    info["loaded"] = tab.browser.loaded
    info["devtools"] = tab.devtools != nil
    info["zoom"] = tab.browser.zoomPercent
    if let group = tab.group { info["group"] = group.id }
    if let by = tab.groupedBy { info["groupedBy"] = by }
    if let opener = tab.opener { info["opener"] = opener.id }
    if let reason = tab.browser.crashReason { info["crashReason"] = reason }
    return info
  }
}
