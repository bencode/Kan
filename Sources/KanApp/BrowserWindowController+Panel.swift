import AppKit
import CEFBridge
import KanRPC

/// The side panel and the `kan.on` events plugin pages listen to.
extension BrowserWindowController {
  /// The plugin in the side panel, nil while closed.
  var panelPlugin: String? { sidePanel.plugin }

  /// Whether the side panel is shown (with a plugin, or asking for one).
  var panelOpen: Bool { sidePanel.isOpen }

  /// Open the side panel with, in order: `plugin`; the one used last; the
  /// config's `side_panel`. Each must be enabled and offer a side panel.
  /// With none of them, `choose` shows the panel empty for the person to
  /// pick (returning nil); otherwise it is an error: Kan does not pick.
  @discardableResult
  func openPanel(_ plugin: String?, choose: Bool = false) throws -> String? {
    let panels = Plugins.panels()
    let named = { (id: String?) in id.flatMap { id in panels.first { $0.id == id } } }
    if let plugin {
      guard let panel = named(plugin) else {
        if !Plugins.isEnabled(plugin) { throw RPCError("plugin \"\(plugin)\" is disabled in config.json (plugins.disabled)") }
        throw RPCError("no side panel in plugin \"\(plugin)\"; see kan app plugins")
      }
      return show(panel)
    }
    if let panel = named(KanRPC.defaults.string(forKey: "SidePanelPlugin"))
      ?? named(Config.current().settings.sidePanel) {
      return show(panel)
    }
    if choose {
      sidePanel.openChooser()
      devTools.containerDidResize()
      return nil
    }
    let list = panels.isEmpty ? "none; a plugin offers one with \"side_panel\" in its manifest.json"
      : panels.map(\.id).joined(separator: ", ")
    throw RPCError("no side panel chosen: kan panel open <plugin> (with a side panel: \(list)), "
                     + "or set \"side_panel\" in config.json")
  }

  private func show(_ panel: Plugins.Panel) -> String {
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
    if let plugin = sidePanel.plugin, Plugins.isEnabled(plugin) { sidePanel.browser?.sendPluginEvent(message) }
    for tab in tabs {
      guard let id = Plugins.id(of: tab.browser.url), Plugins.isEnabled(id) else { continue }
      tab.browser.sendPluginEvent(message)
    }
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
