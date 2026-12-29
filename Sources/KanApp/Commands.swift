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
  let windows: Windows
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
    /// The caller's window: a plugin page's own, a window's buttons'; nil
    /// for agents, menus and backgrounds (the window used last).
    let window: BrowserWindowController?
    let reply: Reply

    func string(_ key: String) -> String? { params[key] as? String }
    func int(_ key: String) -> Int? { params[key] as? Int }
    func flag(_ key: String) -> Bool { params[key] as? Bool ?? false }
    /// For required parameters; validation has already checked they are there.
    func required(_ key: String) -> String { string(key) ?? "" }
  }

  private var handlers: [String: Handler] = [:]

  init(windows: Windows, config: Config) {
    self.windows = windows
    self.config = config
    register()
    assert(Set(handlers.keys) == Set(CommandTable.byName.keys),
           "commands without handler: \(Set(CommandTable.byName.keys).subtracting(handlers.keys)); "
             + "handlers without command: \(Set(handlers.keys).subtracting(CommandTable.byName.keys))")
  }

  // MARK: Dispatch

  func handle(method: String, params: [String: Any], caller: Caller, window: BrowserWindowController? = nil,
              reply: @escaping Reply) {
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
      try handler.run(Call(params: checked, caller: caller, window: window, reply: reply))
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
  func handlePluginCall(_ request: String, from plugin: String, window: BrowserWindowController? = nil,
                        reply: @escaping (Bool, String) -> Void) {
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
    handle(method: method, params: params, caller: caller, window: window) { result in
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
    let windows = self.windows, config = self.config
    // For menu items: the window the person uses.
    let current = { windows.current }
    let active = { windows.current?.activeTab }

    // app
    on("app.info") { [unowned self] call in
      let window = try self.window(call)
      call.reply(.success(["version": "0.0.1", "cdpPort": Int(cdpPort),
                           "defaultBrowser": AppDelegate.isDefaultBrowser,
                           "tabsVertical": window.tabsVertical, "tabsCollapsed": window.tabsCollapsed,
                           "library": config.libraryURL.path, "window": window.id,
                           "panel": window.panelPlugin.map { $0 as Any } ?? NSNull(),
                           "panelOpen": window.panelOpen,
                           "tab": window.activeTab.map { window.describe($0) as Any } ?? NSNull(),
                           "attention": window.activeTime.attention]))
    }
    on("app.status") { call in call.reply(.success(AppStatus.read(windows: windows))) }
    on("app.config") { call in call.reply(.success(config.json)) }
    on("app.commands") { call in call.reply(.success(CommandTable.json)) }
    on("app.plugins") { call in
      call.reply(.success(["directory": Plugins.userDirectory.path, "plugins": Plugins.list()]))
    }
    on("app.key") { [unowned self] call in
      let events = try KeyInput.events(for: call.required("keys"), window: try self.window(call).window)
      // Reply first: the shortcut may close tabs or quit the app.
      call.reply(.success(true))
      DispatchQueue.main.async { events.forEach { NSApp.sendEvent($0) } }
    }
    on("app.default-browser", enabled: { _ in !AppDelegate.isDefaultBrowser }) { call in
      AppDelegate.makeDefaultBrowser()
      call.reply(.success(true))
    }

    // tab
    on("tab.list") { [unowned self] call in
      call.reply(.success(try self.listed(call).flatMap { window in window.tabs.map(window.describe) }))
    }
    on("tab.open") { [unowned self] call in
      // In a group: the group's window. Blank: cursor in the address bar.
      let found = try call.int("group").map { try self.group($0) }
      let window = try found?.window ?? self.window(call)
      guard let text = call.string("url") else {
        return call.reply(.success(self.describe(window.newTab(in: found?.group))))
      }
      let tab = window.openTab(url: AddressInput.resolve(text), foreground: !call.flag("background"),
                               after: window.activeTab, how: call.caller.how, actor: call.caller.actor,
                               group: found?.group)
      call.reply(.success(self.describe(tab)))
    }
    on("tab.show") { [unowned self] call in
      let tab = try self.target(call)
      let window = try self.owner(tab)
      window.show(tab)
      if window !== windows.current { self.bringToFront(window) }
      call.reply(.success(self.describe(tab)))
    }
    on("tab.close", enabled: { _ in active() != nil }) { [unowned self] call in
      let tab = try self.target(call)
      try self.owner(tab).close(tab: tab)
      call.reply(.success(["closed": tab.id]))
    }
    on("tab.reopen", enabled: { _ in current()?.canReopenClosedTab == true }) { [unowned self] call in
      guard let tab = try self.window(call).reopenClosedTab() else { throw RPCError("no closed tab") }
      call.reply(.success(self.describe(tab)))
    }
    on("tab.next", enabled: { _ in (current()?.tabs.count ?? 0) > 1 }) { [unowned self] call in
      let window = try self.window(call)
      window.selectTab(offset: 1)
      call.reply(.success(window.activeTab.map(self.describe) ?? NSNull()))
    }
    on("tab.previous", enabled: { _ in (current()?.tabs.count ?? 0) > 1 }) { [unowned self] call in
      let window = try self.window(call)
      window.selectTab(offset: -1)
      call.reply(.success(window.activeTab.map(self.describe) ?? NSNull()))
    }
    on("tab.select") { [unowned self] call in
      let window = try self.window(call)
      let index = call.int("index") ?? 1
      guard !window.tabs.isEmpty, index >= 1 else { throw RPCError("no tab at \(index)") }
      // As Cmd+1…9 in Chrome: 9 is always the last tab.
      window.select(index: index == 9 ? window.tabs.count - 1 : min(index, window.tabs.count) - 1)
      call.reply(.success(window.activeTab.map(self.describe) ?? NSNull()))
    }
    on("tab.move") { [unowned self] call in
      let tab = try self.target(call)
      let found = try call.int("group").map { try self.group($0) }
      let named = try call.int("window").map { id in
        guard let window = windows.window(id: id) else { throw RPCError("no window \(id)") }
        return window
      }
      guard named != nil || call.int("index") != nil else {
        throw RPCError("give the new position, or --window to move it to another window")
      }
      if let found, let named, found.window !== named {
        throw RPCError("group \(found.group.id) is in window \(found.window.id), not \(named.id)")
      }
      // Into another window first (a group's tabs are all in its window),
      // at the end; an index then places it there, as within a window.
      if let window = named ?? found?.window { windows.move([tab], to: window) }
      let window = try self.owner(tab)
      let choice: BrowserWindowController.GroupChoice =
        found.map { .group($0.group) } ?? (call.flag("ungroup") ? .none : .auto)
      if let index = call.int("index") {
        window.moveTab(tab, to: index, group: choice)
      } else if let group = found?.group {
        window.addTabs([tab], to: group)
      }
      call.reply(.success(self.describe(tab)))
    }
    on("tab.search") { [unowned self] call in
      let window = try self.window(call)
      let matches = window.searchTabs(call.string("query") ?? "")
      if case .human = call.caller { window.showTabSearch() }
      call.reply(.success(matches.map(self.describe)))
    }
    on("tab.discard") { [unowned self] call in
      guard call.int("tab") != nil else {
        return windows.discardOne { tab in call.reply(.success(tab.map(self.describe) ?? NSNull())) }
      }
      let tab = try self.target(call)
      guard tab.devtools == nil else { throw RPCError("tab \(tab.id) has DevTools open") }
      guard tab.browser.discard() else {
        throw RPCError(tab === windows.owner(of: tab)?.activeTab ? "cannot discard the visible tab"
                         : "tab \(tab.id) is not loaded")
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
      if case .human = call.caller, tab === windows.owner(of: tab)?.activeTab { tab.browser.focus() }  // out of the address bar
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
      try self.owner(tab).zoom(tab, steps[call.required("zoom")] ?? .reset)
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
      try self.owner(tab).waitForPage(tab)
      call.reply(.success(self.describe(tab)))
    }
    on("page.kill") { [unowned self] call in
      let tab = try self.target(call)
      guard try self.owner(tab).terminatePage(tab) else {
        throw RPCError("tab \(tab.id) is not unresponsive (state: \(Commands.stateName(tab)))")
      }
      call.reply(.success(self.describe(tab)))
    }
    on("page.source", enabled: { _ in active().map(BrowserWindowController.canViewSource) ?? false }) {
      [unowned self] call in
      let tab = try self.target(call)
      guard let source = try self.owner(tab).viewSource(of: tab) else {
        throw RPCError("tab \(tab.id) has no source to show")
      }
      call.reply(.success(self.describe(source)))
    }

    // devtools
    on("devtools.open") { [unowned self] call in
      let tab = try self.target(call)
      let window = try self.owner(tab)
      if let side = call.string("side").flatMap(DevToolsDock.Side.init(rawValue:)) { window.setDevToolsSide(side) }
      window.setDevTools(tab, open: true)
      call.reply(.success(["tab": tab.id, "side": window.devToolsSide.rawValue]))
    }
    on("devtools.close") { [unowned self] call in
      let tab = try self.target(call)
      try self.owner(tab).setDevTools(tab, open: false)
      call.reply(.success(["tab": tab.id]))
    }
    on("devtools.toggle", enabled: { _ in active() != nil }) { [unowned self] call in
      let tab = try self.target(call)
      let open = tab.devtools == nil
      try self.owner(tab).setDevTools(tab, open: open)
      call.reply(.success(["tab": tab.id, "open": open]))
    }
    on("devtools.inspect", enabled: { _ in active() != nil }) { [unowned self] call in
      let tab = try self.target(call)
      try self.owner(tab).inspectElements(in: tab)
      call.reply(.success(["tab": tab.id]))
    }
    on("devtools.console", enabled: { _ in active() != nil }) { [unowned self] call in
      let tab = try self.target(call)
      try self.owner(tab).showConsole(in: tab)
      call.reply(.success(["tab": tab.id]))
    }

    // group
    on("group.list") { [unowned self] call in
      call.reply(.success(try self.listed(call).flatMap { window in window.groups.map { self.describe($0, in: window) } }))
    }
    on("group.create", enabled: { _ in active() != nil }) { [unowned self] call in
      let tabs = try self.tabs(call)
      let window = try self.gather(tabs)
      let group = window.createGroup(tabs, name: call.string("name") ?? "",
                                     color: call.string("color").flatMap(GroupColor.init(rawValue:)))
      call.reply(.success(self.describe(group, in: window)))
    }
    on("group.add") { [unowned self] call in
      let (group, window) = try self.group(call)
      let tabs = try self.tabs(call)
      windows.move(tabs, to: window)
      window.addTabs(tabs, to: group)
      call.reply(.success(self.describe(group, in: window)))
    }
    on("group.remove", enabled: { _ in active()?.group != nil }) { [unowned self] call in
      let tabs = try self.tabs(call)
      for window in windows.all {
        let here = tabs.filter { tab in window.tabs.contains { $0 === tab } }
        if !here.isEmpty { window.removeFromGroup(here) }
      }
      call.reply(.success(tabs.map(self.describe)))
    }
    on("group.move") { [unowned self] call in
      let (group, owner) = try self.group(call)
      let window = try call.int("window").map { id in
        guard let window = windows.window(id: id) else { throw RPCError("no window \(id)") }
        return window
      } ?? owner
      windows.move(owner.tabs.filter { $0.group === group }, to: window, keepGroups: true)
      window.moveGroup(group, to: call.int("index") ?? 0)
      call.reply(.success(self.describe(group, in: window)))
    }
    on("group.rename") { [unowned self] call in
      let (group, window) = try self.group(call)
      window.renameGroup(group, call.string("name") ?? "")
      call.reply(.success(self.describe(group, in: window)))
    }
    on("group.color") { [unowned self] call in
      let (group, window) = try self.group(call)
      window.setColor(group, GroupColor(rawValue: call.required("color")) ?? group.color)
      call.reply(.success(self.describe(group, in: window)))
    }
    on("group.collapse") { [unowned self] call in
      let (group, window) = try self.group(call)
      window.setCollapsed(group, true)
      call.reply(.success(self.describe(group, in: window)))
    }
    on("group.expand") { [unowned self] call in
      let (group, window) = try self.group(call)
      window.setCollapsed(group, false)
      call.reply(.success(self.describe(group, in: window)))
    }
    on("group.ungroup") { [unowned self] call in
      let (group, window) = try self.group(call)
      window.ungroup(group)
      call.reply(.success(["ungrouped": group.id]))
    }
    on("group.close") { [unowned self] call in
      let (group, window) = try self.group(call)
      window.closeGroup(group)
      call.reply(.success(["closed": group.id]))
    }

    // download
    on("download.list") { call in call.reply(.success(windows.downloads.entries.map(\.json))) }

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
      // Pages already open (in any window), so a view or agent can show the
      // tab instead, and what each page is part of.
      let nodes = graph["nodes"] as? [[String: Any]] ?? []
      let resources = try history.resources(ofPages: nodes.compactMap { $0["id"] as? Int64 })
      let open = windows.all.flatMap(\.tabs)
      graph["nodes"] = nodes.map { node in
        var node = node
        node["tabs"] = open.filter { $0.browser.url == node["url"] as? String }.map(\.id)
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

    // statement: what people and agents say about pages; the body is the writer's
    on("statement.add") { [unowned self] call in
      guard let body = call.params["body"] as? [String: Any] else { throw RPCError("the body must be a JSON object") }
      var anchor: [String: Any]?
      if let given = call.params["anchor"] {
        guard let object = given as? [String: Any] else { throw RPCError("the anchor must be a JSON object") }
        anchor = object
      }
      let url = try self.page(call)
      let (info, change) = try self.statements().add(kind: call.required("kind"), author: Caller.current.actor,
                                                     body: body, target: .init(url: url, anchor: anchor))
      self.statementChanged(change)
      call.reply(.success(info))
    }
    on("statement.list") { [unowned self] call in
      let url = call.string("url") != nil || call.int("tab") != nil ? try self.page(call) : nil
      call.reply(.success(try self.statements().list(kind: call.string("kind"), url: url, by: call.string("by"),
                                                     limit: call.int("limit") ?? 100)))
    }
    on("statement.update") { [unowned self] call in
      guard let body = call.params["body"] as? [String: Any] else { throw RPCError("the body must be a JSON object") }
      let (info, change) = try self.statements().update(id: Int64(call.int("id") ?? 0), body: body)
      self.statementChanged(change)
      call.reply(.success(info))
    }
    on("statement.delete") { [unowned self] call in
      let change = try self.statements().delete(id: Int64(call.int("id") ?? 0))
      self.statementChanged(change)
      call.reply(.success(["deleted": 1]))
    }

    on("omnibox.suggest") { [unowned self] call in
      call.reply(.success(try self.window(call).omnibox.suggest(call.required("text")).json))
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
    on("window.list") { [unowned self] call in call.reply(.success(windows.all.map(self.describe))) }
    on("window.new") { [unowned self] call in
      let found = try call.int("group").map { try self.group($0) }
      let tabs = try (call.params["tabs"] as? [Int]).map { ids in try ids.map(self.tab) } ?? []
      guard [call.string("url") != nil, found != nil, !tabs.isEmpty].filter({ $0 }).count <= 1 else {
        throw RPCError("give a url, --tabs or --group, not more than one")
      }
      let window = windows.make()
      if let found {
        windows.move(found.window.tabs.filter { $0.group === found.group }, to: window, keepGroups: true)
      } else if !tabs.isEmpty {
        windows.move(tabs, to: window)
      } else if let text = call.string("url") {
        window.openTab(url: AddressInput.resolve(text), foreground: true, how: call.caller.how, actor: call.caller.actor)
      } else {
        window.newTab()
      }
      self.bringToFront(window)
      call.reply(.success(self.describe(window)))
    }
    on("window.close", enabled: { _ in current() != nil }) { [unowned self] call in
      let window = try self.window(call)
      // Reply first: the last window quits Kan.
      call.reply(.success(["closed": window.id]))
      DispatchQueue.main.async { window.closeWindow() }
    }
    on("window.show") { [unowned self] call in
      let id = call.int("window") ?? 0
      guard let window = windows.window(id: id) else { throw RPCError("no window \(id)") }
      self.bringToFront(window)
      call.reply(.success(self.describe(window)))
    }
    on("window.shot") { [unowned self] call in
      let path = (call.required("path") as NSString).expandingTildeInPath
      // The window and what floats on it (the address bar's dropdown).
      guard let nsWindow = try self.window(call).window else { throw RPCError("no window") }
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
    on("window.address") { [unowned self] call in
      try self.window(call).focusAddress()
      call.reply(.success(true))
    }

    on("window.tabs-vertical", checked: { _ in current()?.tabsVertical == true }) { call in
      let on = call.params["on"] as? Bool ?? !(current()?.tabsVertical ?? false)
      windows.setTabsVertical(on)
      call.reply(.success(["tabsVertical": on]))
    }
    on("panel.open") { [unowned self] call in
      let window = try self.window(call)
      call.reply(.success(["panel": try window.openPanel(call.string("plugin")).map { $0 as Any } ?? NSNull()]))
    }
    on("panel.close") { [unowned self] call in
      try self.window(call).closePanel()
      call.reply(.success(["panel": NSNull()]))
    }
    on("panel.toggle", checked: { args in
      guard let plugin = args["plugin"] as? String else { return current()?.panelOpen == true }
      return current()?.panelPlugin == plugin
    }) { [unowned self] call in
      let window = try self.window(call)
      if let plugin = call.string("plugin") {
        // A plugin's shortcut: away if it is the one shown, else to it, with
        // the keyboard in its page so the person can type at once.
        if window.panelPlugin == plugin {
          window.closePanel()
        } else {
          try window.openPanel(plugin)
          window.focusPanel()
        }
      } else if window.panelOpen {
        window.closePanel()
      } else {
        // Showing the panel: with nothing chosen, it asks the person to pick.
        try window.openPanel(nil, choose: true)
      }
      call.reply(.success(["panel": window.panelPlugin.map { $0 as Any } ?? NSNull(), "panelOpen": window.panelOpen]))
    }
    on("action.toggle") { [unowned self] call in
      let popup = try self.window(call).toggleAction(call.required("plugin"))
      call.reply(.success(["popup": popup.isShown ? popup.plugin as Any : NSNull(), "busy": popup.busy]))
    }
    on("action.busy") { call in
      switch call.caller {
      case .plugin(let id), .person(via: let id):
        // Of the window its page is in, never the one used last: a
        // background has none, and would stop another window's work.
        guard let window = call.window else { throw RPCError("only a page in a window says whether it is busy") }
        let on = call.params["on"] as? Bool ?? false
        call.reply(.success(["busy": try window.setActionBusy(id, on).busy]))
      case .human, .agent: throw RPCError("only a plugin says whether it is busy")
      }
    }
    on("socket.request") { [unowned self] call in
      let path = call.required("path")
      // A plugin page reaches only the sockets its manifest lists; agents and
      // the person (who have a shell anyway) reach any.
      switch call.caller {
      case .plugin(let id), .person(via: let id):
        guard Plugins.allowsSocket(id, path) else {
          throw RPCError("plugin \"\(id)\" may not reach \(path): list it in its manifest.json's \"sockets\"")
        }
      case .human, .agent: break
      }
      let message = call.params["message"] ?? NSNull()
      guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.fragmentsAllowed]) else {
        throw RPCError("message must be JSON")
      }
      let line = String(decoding: data, as: UTF8.self)
      let timeout = self.timeout
      let reply = call.reply
      DispatchQueue.global(qos: .userInitiated).async {
        let result: Result<Any, RPCError>
        do {
          let answer = try LocalSocket.request(path: path, line: line, timeout: timeout)
          let json = try? JSONSerialization.jsonObject(with: Data(answer.utf8), options: [.fragmentsAllowed])
          result = .success(json ?? answer)
        } catch {
          result = .failure(RPCError("\(error)"))
        }
        DispatchQueue.main.async { reply(result) }
      }
    }
    on("plugin.skill") { call in call.reply(.success(try Plugins.skill(call.required("plugin")))) }
    on("plugin.run") { call in
      guard let event = call.params["event"] as? [String: Any] else { throw RPCError("the event must be a JSON object") }
      try Backgrounds.shared.run(call.required("plugin"), event: event) { ms, error in
        var result: [String: Any] = ["ms": ms]
        if let error { result["error"] = error }
        call.reply(.success(result))
      }
    }
    on("window.tabs-collapse", enabled: { _ in current()?.tabsVertical == true },
       checked: { _ in current()?.tabsCollapsed == true }) { call in
      let on = call.params["on"] as? Bool ?? !(current()?.tabsCollapsed ?? false)
      windows.setTabsCollapsed(on)
      call.reply(.success(["tabsCollapsed": on]))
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

  /// `--window`, else the caller's window, else the one used last.
  private func window(_ call: Call) throws -> BrowserWindowController {
    if let id = call.int("window") {
      guard let window = windows.window(id: id) else { throw RPCError("no window \(id)") }
      return window
    }
    guard let window = call.window ?? windows.current else { throw RPCError("no window") }
    return window
  }

  /// `--window`'s window, or every window.
  private func listed(_ call: Call) throws -> [BrowserWindowController] {
    call.int("window") == nil ? windows.all : [try window(call)]
  }

  private func owner(_ tab: Tab) throws -> BrowserWindowController {
    guard let window = windows.owner(of: tab) else { throw RPCError("tab \(tab.id) is closed") }
    return window
  }

  /// Bring a window in front; it becomes the one commands act on.
  private func bringToFront(_ window: BrowserWindowController) {
    window.showWindow(nil)
    windows.use(window)
  }

  /// Tabs in different windows join the first one's window.
  private func gather(_ tabs: [Tab]) throws -> BrowserWindowController {
    guard let first = tabs.first else { throw RPCError("no tabs") }
    let window = try owner(first)
    windows.move(tabs, to: window)
    return window
  }

  private func describe(_ tab: Tab) -> [String: Any] { windows.owner(of: tab)?.describe(tab) ?? ["id": tab.id] }

  private func describe(_ group: TabGroup, in window: BrowserWindowController) -> [String: Any] {
    ["id": group.id, "name": group.name, "color": group.color.rawValue, "collapsed": group.collapsed,
     "tabs": window.tabs.filter { $0.group === group }.map(\.id), "window": window.id]
  }

  private func describe(_ window: BrowserWindowController) -> [String: Any] {
    ["id": window.id, "current": window === windows.current,
     "active": window.activeTab.map { $0.id as Any } ?? NSNull(),
     "tabs": window.tabs.map(\.id), "groups": window.groups.map(\.id)]
  }

  private func history() throws -> History {
    guard let history = windows.history else { throw RPCError("history is unavailable") }
    return history
  }

  private func statements() throws -> Statements { Statements(db: try history().db) }

  /// The page a statement is about: --url, or the address of --tab (or of
  /// the tab the user sees).
  private func page(_ call: Call) throws -> String {
    if let url = call.string("url") {
      guard call.int("tab") == nil else { throw RPCError("give --url or --tab, not both") }
      return url
    }
    return try target(call).browser.url
  }

  /// Tell backgrounds once, and every window's plugin pages.
  private func statementChanged(_ change: Statements.Change) {
    var event = change.event
    event["type"] = "statement.changed"
    event["time"] = Int64(Date().timeIntervalSince1970 * 1000)
    Backgrounds.shared.dispatch(event)
    windows.all.forEach { $0.pluginEvents.statementChanged(change) }
  }

  private func group(_ id: Int) throws -> (group: TabGroup, window: BrowserWindowController) {
    guard let found = windows.group(id: id) else { throw RPCError("no group \(id)") }
    return found
  }

  private func group(_ call: Call) throws -> (group: TabGroup, window: BrowserWindowController) {
    try group(call.int("group") ?? 0)
  }

  private func tab(_ id: Int) throws -> Tab {
    guard let tab = windows.tab(id: id) else { throw RPCError("no tab \(id)") }
    return tab
  }

  /// The `tabs` parameter, or the tab the user sees.
  private func tabs(_ call: Call) throws -> [Tab] {
    guard let ids = call.params["tabs"] as? [Int], !ids.isEmpty else { return [try target(call)] }
    return try ids.map(tab)
  }

  /// The `tab` parameter (in any window), or the tab the caller's window
  /// shows. Naming a tab counts as using it, so a tab an agent works in is
  /// the last to be discarded.
  private func target(_ call: Call) throws -> Tab {
    if let id = call.int("tab") {
      let tab = try tab(id)
      tab.lastActive = Date()
      return tab
    }
    guard let tab = try window(call).activeTab else { throw RPCError("no open tab") }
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
