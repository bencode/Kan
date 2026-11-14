import AppKit
import CEFBridge

/// Every Kan feature an agent can use goes through here. `kan` CLI, and any
/// future MCP or panel bridge, are thin clients of these methods.
final class Commands {
  let window: BrowserWindowController
  static let defaultTimeout: TimeInterval = 30
  /// Timeout for CDP calls made while handling the current request. Requests are
  /// handled one at a time on the main thread and CDP calls are issued
  /// synchronously inside handle(), so a per-request value is safe here.
  private var timeout = Commands.defaultTimeout

  init(window: BrowserWindowController) { self.window = window }

  static let methods: [String: String] = [
    "app.info": "Version, CDP port, socket path",
    "app.key": "{keys} → press a shortcut in Kan as a keyboard would, e.g. cmd+t, cmd+shift+]",
    "tabs.list": "All tabs: id, url, title, loading, active",
    "tabs.open": "{url, background?} → open a tab next to the active one",
    "tabs.activate": "{tab} → show a tab to the user",
    "tabs.close": "{tab}",
    "tabs.discard": "{tab?} → free a background tab's renderer; it reloads when shown or used. Without tab: what memory pressure does — the least recently used tab not playing media, in a call or holding form input (null if none)",
    "page.navigate": "{tab?, url}",
    "page.back": "{tab?}",
    "page.forward": "{tab?}",
    "page.reload": "{tab?} — also recovers a crashed tab",
    "page.zoom": "{tab?, zoom: in | out | reset} → page zoom, per site as in Chrome",
    "devtools.open": "{tab?, side?} → open the tab's DevTools; side: right | bottom | left | window",
    "devtools.close": "{tab?}",
    "page.terminate": "{tab?} → end an unresponsive page (it becomes crashed; reload to recover)",
    "page.text": "{tab?} → url, title, visible text",
    "page.eval": "{tab?, expression} → JSON value (promises awaited)",
    "page.screenshot": "{tab?, path} → PNG of the page viewport (works for background tabs)",
    "window.screenshot": "{path} → PNG of the whole Kan window as the user sees it",
    "cdp": "{tab?, method, params?} → raw Chrome DevTools Protocol call",
    "history.search": "{query?, by?: human | agent | agent:<name>, how?, since?, until? (Unix ms), limit?} → visits, newest first",
    "history.stats": "→ page and visit counts per source",
    "history.import": "{profile?: Chrome profile directory, default Default} → import Chrome history (again: adds only new visits)",
  ]

  func handle(method: String, params: [String: Any], reply: @escaping Reply) {
    timeout = (params["timeout"] as? NSNumber).map { max(0.1, $0.doubleValue / 1000) } ?? Commands.defaultTimeout
    do {
      switch method {
      case "app.info":
        reply(.success([
          "version": "0.0.1",
          "cdpPort": Int(cdpPort),
          "defaultBrowser": AppDelegate.isDefaultBrowser,
          "methods": Commands.methods,
        ]))
      case "app.key":
        let events = try KeyInput.events(for: try string(params, "keys"), window: window.window)
        // Reply first: the shortcut may close tabs or quit the app.
        reply(.success(true))
        DispatchQueue.main.async { events.forEach { NSApp.sendEvent($0) } }
      case "tabs.list":
        reply(.success(window.tabs.map(describe)))
      case "tabs.open":
        let url = AddressInput.resolve(try string(params, "url"))
        let background = params["background"] as? Bool ?? false
        let tab = window.openTab(url: url, foreground: !background, after: window.activeTab,
                                 how: .agent, actor: actor(params))
        reply(.success(describe(tab)))
      case "tabs.activate":
        let tab = try target(params, required: true)
        window.select(index: window.tabs.firstIndex { $0 === tab }!)
        reply(.success(describe(tab)))
      case "tabs.discard" where params["tab"] == nil:
        window.discardOne { [weak self] tab in
          reply(.success(tab.map { self?.describe($0) ?? [:] } ?? NSNull()))
        }
      case "tabs.discard":
        let tab = try target(params, required: true)
        guard tab.devtools == nil else { throw RPCError("tab \(tab.id) has DevTools open") }
        guard tab.browser.discard() else {
          throw RPCError(tab === window.activeTab ? "cannot discard the visible tab" : "tab \(tab.id) is not loaded")
        }
        reply(.success(describe(tab)))
      case "tabs.close":
        window.close(tab: try target(params, required: true))
        reply(.success(true))
      case "page.navigate":
        let tab = try target(params)
        tab.intent = (.agent, actor(params))
        tab.browser.loadURL(AddressInput.resolve(try string(params, "url")))
        reply(.success(describe(tab)))
      case "page.back":
        let tab = try target(params)
        tab.intent = (.backForward, actor(params))
        tab.browser.goBack()
        reply(.success(describe(tab)))
      case "page.forward":
        let tab = try target(params)
        tab.intent = (.backForward, actor(params))
        tab.browser.goForward()
        reply(.success(describe(tab)))
      case "page.reload":
        let tab = try target(params); tab.browser.reload(); reply(.success(describe(tab)))
      case "page.zoom":
        let tab = try target(params)
        guard tab.browser.loaded else { throw RPCError("tab \(tab.id) is not loaded; activate it first") }
        let steps: [String: KanZoom] = ["in": .in, "out": .out, "reset": .reset]
        guard let name = params["zoom"] as? String, let step = steps[name] else {
          throw RPCError("zoom must be in, out or reset")
        }
        window.zoom(tab, step)
        reply(.success(describe(tab)))
      case "devtools.open", "devtools.close":
        let tab = try target(params)
        if let name = params["side"] as? String {
          guard let side = DevToolsDock.Side(rawValue: name) else { throw RPCError("side must be right, bottom, left or window") }
          window.setDevToolsSide(side)
        }
        window.setDevTools(tab, open: method == "devtools.open")
        reply(.success(["tab": tab.id, "side": window.devToolsSide.rawValue]))
      case "history.search":
        guard let history = window.history else { throw RPCError("history is unavailable") }
        let number = { (key: String) in (params[key] as? NSNumber)?.int64Value }
        reply(.success(try history.search(
          query: params["query"] as? String, actor: params["by"] as? String, how: params["how"] as? String,
          since: number("since"), until: number("until"), limit: Int(number("limit") ?? 50))))
      case "history.stats":
        guard let history = window.history else { throw RPCError("history is unavailable") }
        reply(.success(try history.stats()))
      case "history.import":
        guard let history = window.history else { throw RPCError("history is unavailable") }
        let profile = params["profile"] as? String ?? "Default"
        guard !profile.contains("/"), !profile.hasPrefix(".") else { throw RPCError("bad profile name") }
        // Tens of thousands of rows: off the main thread, on its own connection.
        let path = history.db.path
        DispatchQueue.global(qos: .userInitiated).async {
          let result = Result { try ChromeImport.run(profile: profile, into: try KanDB(path: path)) }
          DispatchQueue.main.async {
            reply(result.map { ["source": "chrome:\(profile)", "visits": $0.visits, "pages": $0.pages,
                                "skipped": $0.skipped] as Any }
                    .mapError { RPCError("\($0)") })
          }
        }
      case "page.terminate":
        let tab = try target(params)
        guard window.terminatePage(tab) else {
          throw RPCError("tab \(tab.id) is not unresponsive (state: \(Commands.stateName(tab)))")
        }
        reply(.success(describe(tab)))
      case "page.text":
        let tab = try target(params)
        evaluate(tab, "document.body ? document.body.innerText : ''") { result in
          reply(result.map { ["tab": tab.id, "url": tab.browser.url, "title": tab.browser.title, "text": $0] })
        }
      case "page.eval":
        evaluate(try target(params), try string(params, "expression"), reply: reply)
      case "page.screenshot":
        let tab = try target(params)
        let path = (try string(params, "path") as NSString).expandingTildeInPath
        cdp(tab, "Page.captureScreenshot", ["format": "png"]) { result in
          reply(result.flatMap { value in
            guard let base64 = (value as? [String: Any])?["data"] as? String,
                  let data = Data(base64Encoded: base64) else { return .failure(RPCError("no image data")) }
            return Commands.write(data, to: path)
          })
        }
      case "window.screenshot":
        let path = (try string(params, "path") as NSString).expandingTildeInPath
        guard let window = window.window,
              let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber),
                                                  [.boundsIgnoreFraming, .bestResolution]),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw RPCError("window capture failed") }
        reply(Commands.write(data, to: path))
      case "cdp":
        cdp(try target(params), try string(params, "method"), params["params"] as? [String: Any] ?? [:], reply: reply)
      default:
        reply(.failure(RPCError("unknown method: \(method)")))
      }
    } catch let error as RPCError {
      reply(.failure(error))
    } catch let error as KeyInput.ParseError {
      reply(.failure(RPCError(error.message)))
    } catch {
      reply(.failure(RPCError("\(error)")))
    }
  }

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

  private func describe(_ tab: Tab) -> [String: Any] {
    var info: [String: Any] = [
      "id": tab.id,
      "url": tab.browser.url,
      "title": tab.browser.title,
      "loading": tab.browser.loading,
      "active": tab === window.activeTab,
    ]
    info["state"] = Commands.stateName(tab)
    info["loaded"] = tab.browser.loaded
    info["devtools"] = tab.devtools != nil
    info["zoom"] = tab.browser.zoomPercent
    if let reason = tab.browser.crashReason { info["crashReason"] = reason }
    return info
  }

  private func string(_ params: [String: Any], _ key: String) throws -> String {
    guard let value = params[key] as? String, !value.isEmpty else { throw RPCError("missing \(key)") }
    return value
  }

  /// `tab` param, or the active tab when omitted (unless required).
  /// An agent using a tab counts as activity, so it is not discarded mid-task.
  /// Who is calling, for history. Pages opened or navigated through these
  /// methods are recorded as opened by an agent: agent:<name> when the request
  /// names itself in `actor` (the CLI passes $KAN_AGENT), else "agent".
  private func actor(_ params: [String: Any]) -> String {
    guard let name = params["actor"] as? String, !name.isEmpty else { return "agent" }
    return "agent:" + name
  }

  private func target(_ params: [String: Any], required: Bool = false) throws -> Tab {
    if let id = (params["tab"] as? NSNumber)?.intValue {
      guard let tab = window.tab(id: id) else { throw RPCError("no tab \(id)") }
      tab.lastActive = Date()
      return tab
    }
    if required { throw RPCError("missing tab") }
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
