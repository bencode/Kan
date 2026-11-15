import AppKit
import CEFBridge

/// What plugins hear about the window: built here from what happened, and
/// delivered to plugin pages that listen with `kan.on` (the side panel and
/// plugin pages in tabs). Disabled plugins hear nothing.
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
    tab.reported = now
    guard !changes.isEmpty else { return }
    changes["tab"] = tab.id
    toPages("tab.updated", changes)
  }

  private func toPages(_ event: String, _ data: [String: Any]) {
    guard let json = try? JSONSerialization.data(withJSONObject: ["event": event, "data": data]) else { return }
    let message = String(decoding: json, as: UTF8.self)
    if let plugin = window.sidePanel.plugin, Plugins.isEnabled(plugin) {
      window.sidePanel.browser?.sendPluginEvent(message)
    }
    for tab in window.tabs {
      guard let id = Plugins.id(of: tab.browser.url), Plugins.isEnabled(id) else { continue }
      tab.browser.sendPluginEvent(message)
    }
  }
}
