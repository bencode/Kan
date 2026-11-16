import AppKit
import CEFBridge
import KanRPC

/// Who runs a command: the person (menus, shortcuts), an agent (the RPC
/// socket, e.g. the `kan` CLI) or a plugin page (`kan.call`). Pages an agent
/// or plugin opens are recorded in history as opened by it.
enum Caller {
  case human
  case agent(String?)
  case plugin(String)
  /// The person, through a plugin page: a call made right after they
  /// clicked or typed in it.
  case person(via: String)

  /// visits.actor: human, agent, agent:<name> or plugin:<id>.
  var actor: String {
    switch self {
    case .human, .person: return "human"
    case .agent(let name): return name.map { "agent:" + $0 } ?? "agent"
    case .plugin(let id): return "plugin:" + id
    }
  }

  /// Who is acting right now: the caller of the command being handled, or
  /// the person (clicks, drags, menus outside a command). Main thread only.
  nonisolated(unsafe) static var current: Caller = .human

  /// How a page this caller opens or navigates to came about.
  var how: History.How {
    switch self {
    case .human: return .typed
    // As in Chrome, where a page opened from chrome://history is a link.
    case .person: return .link
    case .agent, .plugin: return .agent
    }
  }
}

/// Runs the commands of `CommandTable` (Sources/KanRPC/CommandTable.swift).
/// Menus, shortcuts and agents all come through `handle`, so anything a
/// person can do in Kan, an agent can do, and the other way round.
final class Commands {
  let window: BrowserWindowController
  let config: Config
  static let defaultTimeout: TimeInterval = 30
  /// Timeout for CDP calls made while handling the current request. Requests
  /// are handled one at a time on the main thread and CDP calls are issued
  /// synchronously inside a handler, so a per-request value is safe here.
  private var timeout = Commands.defaultTimeout

  /// One command's implementation. `enabled` greys out its menu items and
  /// `checked` puts a checkmark on them (for on/off settings).
  private struct Handler {
    let enabled: ([String: Any]) -> Bool
    let checked: ([String: Any]) -> Bool
    let run: (Call) throws -> Void
  }

  struct Call {
    let params: [String: Any]
    let caller: Caller
    let reply: Reply

    func string(_ key: String) -> String? { params[key] as? String }
    func int(_ key: String) -> Int? { params[key] as? Int }
    func flag(_ key: String) -> Bool { params[key] as? Bool ?? false }
    /// For required parameters; validation has already checked they are there.
    func required(_ key: String) -> String { string(key) ?? "" }
  }

  private var handlers: [String: Handler] = [:]

  init(window: BrowserWindowController, config: Config) {
    self.window = window
    self.config = config
    register()
    assert(Set(handlers.keys) == Set(CommandTable.byName.keys),
           "commands without handler: \(Set(CommandTable.byName.keys).subtracting(handlers.keys)); "
             + "handlers without command: \(Set(handlers.keys).subtracting(CommandTable.byName.keys))")
  }

  // MARK: Dispatch

  func handle(method: String, params: [String: Any], caller: Caller, reply: @escaping Reply) {
    guard let spec = CommandTable.byName[method], let handler = handlers[method] else {
      return reply(.failure(RPCError("unknown command \(method); see kan help")))
    }
    let checked: [String: Any]
    switch CommandTable.validate(spec, params) {
    case .success(let values): checked = values
    case .failure(let error): return reply(.failure(RPCError(error.message)))
    }
    timeout = (checked["timeout"] as? Int).map { max(0.1, Double($0) / 1000) } ?? Commands.defaultTimeout
    Caller.current = caller
    defer { Caller.current = .human }
    do {
      try handler.run(Call(params: checked, caller: caller, reply: reply))
    } catch let error as RPCError {
      reply(.failure(error))
    } catch let error as KeyInput.ParseError {
      reply(.failure(RPCError(error.message)))
    } catch {
      reply(.failure(RPCError("\(error)")))
    }
  }

  /// `kan.call(method, params)` from a plugin page: the request is
  /// `{"method", "params"}`; the reply is the result as JSON, or the error
  /// message the CLI would print.
  func handlePluginCall(_ request: String, from plugin: String, reply: @escaping (Bool, String) -> Void) {
    guard let object = (try? JSONSerialization.jsonObject(with: Data(request.utf8))) as? [String: Any],
          let method = object["method"] as? String else {
      return reply(false, "kan.call(method, params): bad request")
    }
    // A plugin turned off while its page was open stops acting until it is on again.
    guard Plugins.isEnabled(plugin) else {
      return reply(false, Plugins.offReason(plugin))
    }
    let params = object["params"] as? [String: Any] ?? [:]
    let caller: Caller = object["gesture"] as? Bool == true ? .person(via: plugin) : .plugin(plugin)
    handle(method: method, params: params, caller: caller) { result in
      switch result {
      case .success(let value):
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]) else {
          return reply(false, "\(method): result is not JSON")
        }
        reply(true, String(decoding: data, as: UTF8.self))
      case .failure(let error):
        reply(false, error.message)
      }
    }
  }

  /// Whether a menu item running the command with these arguments is enabled.
  func isEnabled(_ method: String, _ params: [String: Any]) -> Bool {
    handlers[method]?.enabled(params) ?? false
  }

  /// Whether a menu item running the command shows a checkmark.
  func isChecked(_ method: String, _ params: [String: Any]) -> Bool {
    handlers[method]?.checked(params) ?? false
  }

  private func on(_ name: String, enabled: @escaping ([String: Any]) -> Bool = { _ in true },
                  checked: @escaping ([String: Any]) -> Bool = { _ in false },
                  _ run: @escaping (Call) throws -> Void) {
    handlers[name] = Handler(enabled: enabled, checked: checked, run: run)
  }

  // MARK: Commands

  private func register() {
    let window = self.window, config = self.config
    let active = { window.activeTab }

    // app
    on("app.info") { call in
      call.reply(.success(["version": "0.0.1", "cdpPort": Int(cdpPort),
                           "defaultBrowser": AppDelegate.isDefaultBrowser,
                           "tabsVertical": window.tabsVertical, "tabsCollapsed": window.tabsCollapsed,
                           "library": config.libraryURL.path, "panel": window.panelPlugin.map { $0 as Any } ?? NSNull(),
                           "panelOpen": window.panelOpen,
                           "attention": window.activeTime.attention]))
    }
    on("app.config") { call in call.reply(.success(config.json)) }
    on("app.commands") { call in call.reply(.success(CommandTable.json)) }
    on("app.plugins") { call in
      call.reply(.success(["directory": Plugins.userDirectory.path, "plugins": Plugins.list()]))
    }
    on("app.key") { call in
      let events = try KeyInput.events(for: call.required("keys"), window: window.window)
      // Reply first: the shortcut may close tabs or quit the app.
      call.reply(.success(true))
      DispatchQueue.main.async { events.forEach { NSApp.sendEvent($0) } }
    }
    on("app.default-browser", enabled: { _ in !AppDelegate.isDefaultBrowser }) { call in
      AppDelegate.makeDefaultBrowser()
      call.reply(.success(true))
    }

    // tab
    on("tab.list") { [unowned self] call in call.reply(.success(window.tabs.map(self.describe))) }
    on("tab.open") { [unowned self] call in
      guard let text = call.string("url") else {
        // A blank tab, cursor in the address bar (in a group: New Tab in Group).
        let group = try call.int("group").map { try self.group($0) }
        return call.reply(.success(self.describe(window.newTab(in: group))))
      }
      let group = try call.int("group").map { try self.group($0) }
      let tab = window.openTab(url: AddressInput.resolve(text), foreground: !call.flag("background"), after: active(),
                               how: call.caller.how, actor: call.caller.actor, group: group)
      call.reply(.success(self.describe(tab)))
    }
    on("tab.show") { [unowned self] call in
      let tab = try self.target(call)
      window.show(tab)
      call.reply(.success(self.describe(tab)))
    }
    on("tab.close", enabled: { _ in active() != nil }) { [unowned self] call in
      let tab = try self.target(call)
      window.close(tab: tab)
      call.reply(.success(["closed": tab.id]))
    }
    on("tab.reopen", enabled: { _ in window.canReopenClosedTab }) { [unowned self] call in
      guard let tab = window.reopenClosedTab() else { throw RPCError("no closed tab") }
      call.reply(.success(self.describe(tab)))
    }
    on("tab.next", enabled: { _ in window.tabs.count > 1 }) { [unowned self] call in
      window.selectTab(offset: 1)
      call.reply(.success(active().map(self.describe) ?? NSNull()))
    }
    on("tab.previous", enabled: { _ in window.tabs.count > 1 }) { [unowned self] call in
      window.selectTab(offset: -1)
      call.reply(.success(active().map(self.describe) ?? NSNull()))
    }
    on("tab.select") { [unowned self] call in
      let index = call.int("index") ?? 1
      guard !window.tabs.isEmpty, index >= 1 else { throw RPCError("no tab at \(index)") }
      // As Cmd+1…9 in Chrome: 9 is always the last tab.
      window.select(index: index == 9 ? window.tabs.count - 1 : min(index, window.tabs.count) - 1)
      call.reply(.success(active().map(self.describe) ?? NSNull()))
    }
    on("tab.move") { [unowned self] call in
      let tab = try self.target(call)
      let choice: BrowserWindowController.GroupChoice =
        try call.int("group").map { .group(try self.group($0)) } ?? (call.flag("ungroup") ? .none : .auto)
      window.moveTab(tab, to: call.int("index") ?? 0, group: choice)
      call.reply(.success(self.describe(tab)))
    }
    on("tab.search") { [unowned self] call in
      let matches = window.searchTabs(call.string("query") ?? "")
      if case .human = call.caller { window.showTabSearch() }
      call.reply(.success(matches.map(self.describe)))
    }
    on("tab.discard") { [unowned self] call in
      guard call.int("tab") != nil else {
        return window.discardOne { tab in call.reply(.success(tab.map(self.describe) ?? NSNull())) }
      }
      let tab = try self.target(call)
      guard tab.devtools == nil else { throw RPCError("tab \(tab.id) has DevTools open") }
      guard tab.browser.discard() else {
        throw RPCError(tab === active() ? "cannot discard the visible tab" : "tab \(tab.id) is not loaded")
      }
      call.reply(.success(self.describe(tab)))
    }

    // page
    on("page.goto") { [unowned self] call in
      let tab = try self.target(call)
      let text = call.required("url")
      let url = AddressInput.resolve(text)
      // Words typed by a person that became a search are a search visit.
      let searched = History.searchTerms(in: url) != nil && !text.contains("://")
      tab.intent = (searched && call.caller.how == .typed ? .search : call.caller.how, call.caller.actor)
      tab.browser.loadURL(url)
      if case .human = call.caller, tab === active() { tab.browser.focus() }  // out of the address bar
      call.reply(.success(self.describe(tab)))
    }
    on("page.back", enabled: { _ in active()?.browser.canGoBack == true }) { [unowned self] call in
      let tab = try self.target(call)
      tab.intent = (.backForward, call.caller.actor)
      tab.browser.goBack()
      call.reply(.success(self.describe(tab)))
    }
    on("page.forward", enabled: { _ in active()?.browser.canGoForward == true }) { [unowned self] call in
      let tab = try self.target(call)
      tab.intent = (.backForward, call.caller.actor)
      tab.browser.goForward()
      call.reply(.success(self.describe(tab)))
    }
    on("page.reload", enabled: { _ in active() != nil }) { [unowned self] call in
      let tab = try self.target(call)
      call.flag("hard") ? tab.browser.reloadIgnoringCache() : tab.browser.reload()
      call.reply(.success(self.describe(tab)))
    }
    on("page.stop", enabled: { _ in active()?.browser.loading == true }) { [unowned self] call in
      let tab = try self.target(call)
      tab.browser.stop()
      call.reply(.success(self.describe(tab)))
    }
    on("page.zoom", enabled: { params in
      guard let browser = active()?.browser, browser.loaded else { return false }
      switch params["zoom"] as? String {
      case "in": return browser.canZoom(.in)
      case "out": return browser.canZoom(.out)
      default: return !browser.zoomIsDefault  // Actual Size: only when zoomed
      }
    }) { [unowned self] call in
      let tab = try self.target(call)
      guard tab.browser.loaded else { throw RPCError("tab \(tab.id) is not loaded; show it first") }
      let steps: [String: KanZoom] = ["in": .in, "out": .out, "reset": .reset]
      window.zoom(tab, steps[call.required("zoom")] ?? .reset)
      call.reply(.success(self.describe(tab)))
    }
    on("page.text") { [unowned self] call in
      let tab = try self.target(call)
      self.evaluate(tab, "document.body ? document.body.innerText : ''") { result in
        call.reply(result.map { ["tab": tab.id, "url": tab.browser.url, "title": tab.browser.title, "text": $0] })
      }
    }
    on("page.eval") { [unowned self] call in
      self.evaluate(try self.target(call), call.required("expression"), reply: call.reply)
    }
    on("page.shot") { [unowned self] call in
      let tab = try self.target(call)
      let path = (call.required("path") as NSString).expandingTildeInPath
      self.cdp(tab, "Page.captureScreenshot", ["format": "png"]) { result in
        call.reply(result.flatMap { value in
          guard let base64 = (value as? [String: Any])?["data"] as? String,
                let data = Data(base64Encoded: base64) else { return .failure(RPCError("no image data")) }
          return Commands.write(data, to: path)
        })
      }
    }
    on("page.wait") { [unowned self] call in
      let tab = try self.target(call)
      window.waitForPage(tab)
      call.reply(.success(self.describe(tab)))
    }
    on("page.kill") { [unowned self] call in
      let tab = try self.target(call)
      guard window.terminatePage(tab) else {
        throw RPCError("tab \(tab.id) is not unresponsive (state: \(Commands.stateName(tab)))")
      }
      call.reply(.success(self.describe(tab)))
    }
    on("page.source", enabled: { _ in active().map(BrowserWindowController.canViewSource) ?? false }) {
      [unowned self] call in
      let tab = try self.target(call)
      guard let source = window.viewSource(of: tab) else { throw RPCError("tab \(tab.id) has no source to show") }
      call.reply(.success(self.describe(source)))
    }

    // devtools
    on("devtools.open") { [unowned self] call in
      let tab = try self.target(call)
      if let side = call.string("side").flatMap(DevToolsDock.Side.init(rawValue:)) { window.setDevToolsSide(side) }
      window.setDevTools(tab, open: true)
      call.reply(.success(["tab": tab.id, "side": window.devToolsSide.rawValue]))
    }
    on("devtools.close") { [unowned self] call in
      let tab = try self.target(call)
      window.setDevTools(tab, open: false)
      call.reply(.success(["tab": tab.id]))
    }
    on("devtools.toggle", enabled: { _ in active() != nil }) { [unowned self] call in
      let tab = try self.target(call)
      let open = tab.devtools == nil
      window.setDevTools(tab, open: open)
      call.reply(.success(["tab": tab.id, "open": open]))
    }
    on("devtools.inspect", enabled: { _ in active() != nil }) { [unowned self] call in
      let tab = try self.target(call)
      window.inspectElements(in: tab)
      call.reply(.success(["tab": tab.id]))
    }
    on("devtools.console", enabled: { _ in active() != nil }) { [unowned self] call in
      let tab = try self.target(call)
      window.showConsole(in: tab)
      call.reply(.success(["tab": tab.id]))
    }

    // group
    on("group.list") { [unowned self] call in call.reply(.success(window.groups.map(self.describe))) }
    on("group.create", enabled: { _ in active() != nil }) { [unowned self] call in
      let group = window.createGroup(try self.tabs(call), name: call.string("name") ?? "",
                                     color: call.string("color").flatMap(GroupColor.init(rawValue:)))
      call.reply(.success(self.describe(group)))
    }
    on("group.add") { [unowned self] call in
      let group = try self.group(call)
      window.addTabs(try self.tabs(call), to: group)
      call.reply(.success(self.describe(group)))
    }
    on("group.remove", enabled: { _ in active()?.group != nil }) { [unowned self] call in
      let tabs = try self.tabs(call)
      window.removeFromGroup(tabs)
      call.reply(.success(tabs.map(self.describe)))
    }
    on("group.move") { [unowned self] call in
      let group = try self.group(call)
      window.moveGroup(group, to: call.int("index") ?? 0)
      call.reply(.success(self.describe(group)))
    }
    on("group.rename") { [unowned self] call in
      let group = try self.group(call)
      window.renameGroup(group, call.string("name") ?? "")
      call.reply(.success(self.describe(group)))
    }
    on("group.color") { [unowned self] call in
      let group = try self.group(call)
      window.setColor(group, GroupColor(rawValue: call.required("color")) ?? group.color)
      call.reply(.success(self.describe(group)))
    }
    on("group.collapse") { [unowned self] call in
      let group = try self.group(call)
      window.setCollapsed(group, true)
      call.reply(.success(self.describe(group)))
    }
    on("group.expand") { [unowned self] call in
      let group = try self.group(call)
      window.setCollapsed(group, false)
      call.reply(.success(self.describe(group)))
    }
    on("group.ungroup") { [unowned self] call in
      let group = try self.group(call)
      window.ungroup(group)
      call.reply(.success(["ungrouped": group.id]))
    }
    on("group.close") { [unowned self] call in
      let group = try self.group(call)
      window.closeGroup(group)
      call.reply(.success(["closed": group.id]))
    }

    // history
    on("history.search") { [unowned self] call in
      let history = try self.history()
      call.reply(.success(try history.search(
        query: call.string("query"), url: call.string("url"), resource: call.int("resource").map(Int64.init),
        actor: call.string("by"), how: call.string("how"),
        since: call.int("since").map(Int64.init), until: call.int("until").map(Int64.init),
        limit: call.int("limit") ?? 50)))
    }
    on("history.graph") { [unowned self] call in
      let history = try self.history()
      var center = call.string("url")
      if call.int("tab") != nil {
        guard center == nil else { throw RPCError("give --url or --tab, not both") }
        center = try target(call).browser.url
      }
      let today = Int64(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970 * 1000)
      var graph = try history.graph(center: center, depth: call.int("depth") ?? 2,
                                    since: call.int("since").map(Int64.init) ?? today,
                                    until: call.int("until").map(Int64.init), actor: call.string("by"))
      // Pages already open, so a view or agent can show the tab instead,
      // and what each page is part of.
      let nodes = graph["nodes"] as? [[String: Any]] ?? []
      let resources = try history.resources(ofPages: nodes.compactMap { $0["id"] as? Int64 })
      graph["nodes"] = nodes.map { node in
        var node = node
        node["tabs"] = window.tabs.filter { $0.browser.url == node["url"] as? String }.map(\.id)
        node["resources"] = (node["id"] as? Int64).flatMap { resources[$0] } ?? []
        return node
      }
      call.reply(.success(graph))
    }
    on("history.time") { [unowned self] call in
      let history = try self.history()
      let name = call.string("per") ?? "page"
      guard let per = History.TimePer(rawValue: name) else {
        throw RPCError("--per is page, host or resource, not \"\(name)\"")
      }
      let limit = call.int("limit") ?? 20
      guard limit > 0 else { throw RPCError("--limit must be at least 1") }
      let today = Int64(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970 * 1000)
      call.reply(.success(try history.time(since: call.int("since").map(Int64.init) ?? today,
                                           until: call.int("until").map(Int64.init), actor: call.string("by"),
                                           per: per, limit: limit)))
    }
    on("history.resources") { [unowned self] call in
      let history = try self.history()
      var url = call.string("url")
      if call.int("tab") != nil {
        guard url == nil else { throw RPCError("give --url or --tab, not both") }
        url = try target(call).browser.url
      }
      call.reply(.success(try history.listResources(
        query: call.string("query"), url: url,
        since: call.int("since").map(Int64.init), limit: call.int("limit") ?? 50)))
    }
    on("history.delete") { [unowned self] call in
      let history = try self.history()
      call.reply(.success(["deleted": try history.delete(url: call.required("url"))]))
    }
    on("omnibox.suggest") { call in
      call.reply(.success(window.omnibox.suggest(call.required("text")).json))
    }
    on("history.stats") { [unowned self] call in
      let history = try self.history()
      call.reply(.success(try history.stats()))
    }
    on("history.import") { [unowned self] call in
      let history = try self.history()
      let profile = call.string("profile") ?? "Default"
      guard !profile.contains("/"), !profile.hasPrefix(".") else { throw RPCError("bad profile name") }
      // Tens of thousands of rows: off the main thread, on its own connection.
      let path = history.db.path
      DispatchQueue.global(qos: .userInitiated).async {
        let result = Result { try ChromeImport.run(profile: profile, into: try KanDB(path: path)) }
        DispatchQueue.main.async {
          call.reply(result.map { ["source": "chrome:\(profile)", "visits": $0.visits, "pages": $0.pages,
                                   "skipped": $0.skipped] as Any }
            .mapError { RPCError("\($0)") })
        }
      }
    }

    // window
    on("window.shot") { call in
      let path = (call.required("path") as NSString).expandingTildeInPath
      // The window and what floats on it (the address bar's dropdown).
      guard let nsWindow = window.window else { throw RPCError("no window") }
      // CGWindowListCreateImageFromArray takes the window ids themselves as
      // the array's values, front to back.
      var ids = ((nsWindow.childWindows ?? []).filter(\.isVisible) + [nsWindow])
        .map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
      guard let array = CFArrayCreate(nil, &ids, ids.count, nil),
            let image = CGImage(windowListFromArrayScreenBounds: .null, windowArray: array,
                                imageOption: [.boundsIgnoreFraming, .bestResolution]),
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
      else { throw RPCError("window capture failed") }
      call.reply(Commands.write(data, to: path))
    }
    on("window.address") { call in
      window.focusAddress()
      call.reply(.success(true))
    }

    on("window.tabs-vertical", checked: { _ in window.tabsVertical }) { call in
      window.setTabsVertical(call.params["on"] as? Bool ?? !window.tabsVertical)
      call.reply(.success(["tabsVertical": window.tabsVertical]))
    }
    on("panel.open") { call in
      call.reply(.success(["panel": try window.openPanel(call.string("plugin")).map { $0 as Any } ?? NSNull()]))
    }
    on("panel.close") { call in
      window.closePanel()
      call.reply(.success(["panel": NSNull()]))
    }
    on("panel.toggle", checked: { _ in window.panelOpen }) { call in
      if window.panelOpen {
        window.closePanel()
      } else {
        // Showing the panel: with nothing chosen, it asks the person to pick.
        try window.openPanel(nil, choose: true)
      }
      call.reply(.success(["panel": window.panelPlugin.map { $0 as Any } ?? NSNull(), "panelOpen": window.panelOpen]))
    }
    on("plugin.run") { call in
      guard let event = call.params["event"] as? [String: Any] else { throw RPCError("the event must be a JSON object") }
      try Backgrounds.shared.run(call.required("plugin"), event: event) { ms, error in
        var result: [String: Any] = ["ms": ms]
        if let error { result["error"] = error }
        call.reply(.success(result))
      }
    }
    on("window.tabs-collapse", enabled: { _ in window.tabsVertical }, checked: { _ in window.tabsCollapsed }) { call in
      window.setTabsCollapsed(call.params["on"] as? Bool ?? !window.tabsCollapsed)
      call.reply(.success(["tabsCollapsed": window.tabsCollapsed]))
    }

    // cdp
    on("cdp.call") { [unowned self] call in
      let params = call.params["params"] as? [String: Any] ?? [:]
      self.cdp(try self.target(call), call.required("method"), params, reply: call.reply)
    }
  }

  // MARK: Helpers

  private static func write(_ data: Data, to path: String) -> Result<Any, RPCError> {
    do {
      let url = URL(fileURLWithPath: path)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url)
      return .success(["path": path, "bytes": data.count])
    } catch {
      return .failure(RPCError("write \(path): \(error.localizedDescription)"))
    }
  }

  static func stateName(_ tab: Tab) -> String {
    switch tab.browser.pageState {
    case .crashed: return "crashed"
    case .unresponsive: return "unresponsive"
    default: return "ok"
    }
  }

  private func describe(_ tab: Tab) -> [String: Any] { window.describe(tab) }

  private func describe(_ group: TabGroup) -> [String: Any] {
    ["id": group.id, "name": group.name, "color": group.color.rawValue, "collapsed": group.collapsed,
     "tabs": window.tabs.filter { $0.group === group }.map(\.id)]
  }

  private func history() throws -> History {
    guard let history = window.history else { throw RPCError("history is unavailable") }
    return history
  }

  private func group(_ id: Int) throws -> TabGroup {
    guard let group = window.group(id: id) else { throw RPCError("no group \(id)") }
    return group
  }

  private func group(_ call: Call) throws -> TabGroup { try group(call.int("group") ?? 0) }

  /// The `tabs` parameter, or the tab the user sees.
  private func tabs(_ call: Call) throws -> [Tab] {
    guard let ids = call.params["tabs"] as? [Int], !ids.isEmpty else { return [try target(call)] }
    return try ids.map { id in
      guard let tab = window.tab(id: id) else { throw RPCError("no tab \(id)") }
      return tab
    }
  }

  /// The `tab` parameter, or the tab the user sees. Naming a tab counts as
  /// using it, so a tab an agent works in is the last to be discarded.
  private func target(_ call: Call) throws -> Tab {
    if let id = call.int("tab") {
      guard let tab = window.tab(id: id) else { throw RPCError("no tab \(id)") }
      tab.lastActive = Date()
      return tab
    }
    guard let tab = window.activeTab else { throw RPCError("no open tab") }
    return tab
  }

  private func cdp(_ tab: Tab, _ method: String, _ params: [String: Any], reply: @escaping Reply) {
    let json = (try? JSONSerialization.data(withJSONObject: params)).flatMap { String(data: $0, encoding: .utf8) }
    tab.browser.devToolsMethod(method, params: json, timeout: timeout) { success, result in
      let value = (try? JSONSerialization.jsonObject(with: Data(result.utf8), options: [.fragmentsAllowed])) ?? result
      if success {
        reply(.success(value))
      } else {
        let message = (value as? [String: Any])?["message"] as? String ?? result
        reply(.failure(RPCError("\(method): \(message)")))
      }
    }
  }

  private func evaluate(_ tab: Tab, _ expression: String, reply: @escaping Reply) {
    let params: [String: Any] = ["expression": expression, "returnByValue": true, "awaitPromise": true]
    cdp(tab, "Runtime.evaluate", params) { result in
      reply(result.flatMap { value in
        let object = value as? [String: Any] ?? [:]
        if let exception = object["exceptionDetails"] as? [String: Any] {
          let description = (exception["exception"] as? [String: Any])?["description"] as? String
          return .failure(RPCError(description ?? exception["text"] as? String ?? "evaluation failed"))
        }
        return .success((object["result"] as? [String: Any])?["value"] ?? NSNull())
      })
    }
  }
}
