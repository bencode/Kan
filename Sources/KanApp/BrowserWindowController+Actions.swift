import AppKit
import CEFBridge
import KanRPC

/// Plugins' toolbar buttons and their popups.
extension BrowserWindowController {
  /// Match the buttons to the plugins that offer one now: nothing watches
  /// the plugins' folder or the settings.
  func refreshActions() {
    let actions = Plugins.actions()
    for popup in actionPopups where !actions.contains(where: { $0.id == popup.plugin }) { popup.close() }
    actionPopups = actions.map { action in
      if let popup = actionPopups.first(where: { $0.plugin == action.id }) {
        popup.update(action)
        return popup
      }
      let popup = ActionPopup(action)
      popup.onClick = { [weak self] in self?.run("action.toggle", ["plugin": action.id]) }
      popup.pluginCall = { [weak self] in self?.pluginCall($0, $1, $2) }
      // A link opens next to the tab the user sees, as from the side panel.
      popup.onOpenTab = { [weak self] url, foreground in
        guard let self else { return }
        openTab(url: url, foreground: foreground, after: activeTab, how: .link, group: activeTab?.group)
      }
      return popup
    }
    let buttons = actionPopups.map(\.button)
    if actionBar.arrangedSubviews != buttons { actionBar.setViews(buttons, in: .leading) }
  }

  /// Show or hide a plugin's popup; one is shown at a time.
  func toggleAction(_ plugin: String) throws -> ActionPopup {
    refreshActions()
    guard let popup = actionPopups.first(where: { $0.plugin == plugin }) else {
      if !Plugins.isEnabled(plugin) { throw RPCError(Plugins.offReason(plugin)) }
      throw RPCError("no \"action\" in plugin \"\(plugin)\"; see kan app plugins")
    }
    if popup.isShown {
      popup.hide()
    } else {
      hideActions()
      popup.show()
    }
    return popup
  }

  func setActionBusy(_ plugin: String, _ on: Bool) throws -> ActionPopup {
    guard let popup = actionPopups.first(where: { $0.plugin == plugin }), popup.browser != nil else {
      throw RPCError("plugin \"\(plugin)\" has no popup page in this window")
    }
    popup.setBusy(on)
    return popup
  }

  func hideActions() { actionPopups.forEach { $0.hide() } }

  func closeActions() { actionPopups.forEach { $0.close() } }
}
