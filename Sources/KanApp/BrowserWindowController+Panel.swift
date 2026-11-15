import AppKit
import CEFBridge
import KanRPC

/// The side panel and the `kan.on` events plugin pages listen to.
extension BrowserWindowController {
  /// The plugin in the side panel, nil while closed.
  var panelPlugin: String? { sidePanel.plugin }

  /// Open the side panel with `plugin`, or the one used last, or the first
  /// plugin that has a side panel. Returns the plugin shown.
  @discardableResult
  func openPanel(_ plugin: String?) throws -> String {
    let panels = Plugins.panels()
    let last = KanRPC.defaults.string(forKey: "SidePanelPlugin")
    guard let panel = plugin.map({ id in panels.first { $0.id == id } })
      ?? panels.first(where: { $0.id == last }) ?? panels.first else {
      if let plugin { throw RPCError("no side panel in plugin \"\(plugin)\"; see kan app plugins") }
      throw RPCError("no plugin has a side panel; add \"side_panel\": {\"default_path\": \"panel.html\"} to its manifest.json")
    }
    sidePanel.open(panel, delegate: self)
    KanRPC.defaults.set(panel.id, forKey: "SidePanelPlugin")
    devTools.containerDidResize()
    return panel.id
  }

  func closePanel() {
    sidePanel.close()
    devTools.containerDidResize()
  }

  /// `kan.on` events, to every plugin page that listens: the side panel and
  /// plugin pages in tabs.
  func sendPluginEvent(_ event: String, _ data: [String: Any]) {
    guard let json = try? JSONSerialization.data(withJSONObject: ["event": event, "data": data]) else { return }
    let message = String(decoding: json, as: UTF8.self)
    sidePanel.browser?.sendPluginEvent(message)
    for tab in tabs where tab.browser.url.hasPrefix("kan://") { tab.browser.sendPluginEvent(message) }
  }

  /// tab.updated with what changed since plugins last heard (Chrome's
  /// tabs.onUpdated changeInfo).
  func reportUpdate(_ tab: Tab) {
    let now = (url: tab.browser.url, title: tab.browser.title, loading: tab.browser.loading)
    var changes: [String: Any] = [:]
    if now.url != tab.reported?.url { changes["url"] = now.url }
    if now.title != tab.reported?.title { changes["title"] = now.title }
    if now.loading != tab.reported?.loading { changes["loading"] = now.loading }
    tab.reported = now
    guard !changes.isEmpty else { return }
    changes["tab"] = tab.id
    sendPluginEvent("tab.updated", changes)
  }
}
