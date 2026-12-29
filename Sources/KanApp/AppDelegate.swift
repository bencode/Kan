import AppKit
import CEFBridge
import KanRPC

final class AppDelegate: NSObject, NSApplicationDelegate, KanApplicationDelegate {
  let windows = Windows()
  private var launched = false
  var server: RPCServer?
  /// Every command, run by menus, shortcuts, buttons and agents alike.
  var commands: Commands!
  /// ~/.config/kan/config.json, read whenever a setting is used.
  let config = Config()
  private var menuTarget: CommandMenuTarget!
  /// Links macOS asked Kan to open before the window existed.
  private var pendingURLs: [String] = []

  func applicationDidFinishLaunching(_ notification: Notification) {
    do {
      let history = try History(db: KanDB())
      windows.history = history
      // Pages recorded before resources, or under another rule: class them
      // in the background, on a connection of its own.
      if history.classesAreStale() {
        let path = history.db.path
        DispatchQueue.global(qos: .utility).async {
          do { try History(db: KanDB(path: path)).classifyAll() } catch { NSLog("[kan] history: resources: \(error)") }
        }
      }
    } catch {
      NSLog("[kan] history unavailable: \(error)")
    }
    KanCEF.setDownloadDelegate(windows.downloads)
    commands = Commands(windows: windows, config: config)
    menuTarget = CommandMenuTarget(commands: commands)
    // A window's buttons and plugin pages act on that window.
    windows.configure = { [weak self] window in
      window.run = { [weak self, unowned window] name, params in self?.menuTarget.run(name, params, in: window) }
      window.shortcut = { [weak self] name, params in self?.menuTarget.shortcut(name, params) }
      window.pluginCall = { [weak self, unowned window] request, plugin, reply in
        guard let self else { return reply(false, "kan.call is unavailable") }
        commands.handlePluginCall(request, from: plugin, window: window, reply: reply)
      }
    }
    Backgrounds.shared.pluginCall = { [weak self] request, plugin, reply in
      guard let self else { return reply(false, "kan.call is unavailable") }
      commands.handlePluginCall(request, from: plugin, reply: reply)
    }
    NSApp.mainMenu = buildMenu()
    // Always restore the previous session first; URLs given on the command
    // line open as extra tabs, like links opened from another app.
    if let session = SessionStore.load() { windows.restore(session) }
    if windows.all.isEmpty { _ = windows.make() }
    launched = true
    let urls = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }.map(AddressInput.resolve)
    openLinks(urls + pendingURLs)  // from other apps or the command line
    pendingURLs = []
    if let first = windows.current, first.tabs.isEmpty { first.openTab(url: "about:blank", foreground: true) }
    windows.startDiscarding()
    // Behind to front, so the one used last is in front and key.
    windows.all.reversed().forEach { $0.showWindow(nil) }
    NSApp.activate(ignoringOtherApps: true)

    do {
      server = try RPCServer(commands: commands)
    } catch {
      NSLog("[kan] rpc server failed: \(error)")
    }
  }

  /// Links and HTML files from other apps (Kan as the default browser). Each
  /// opens in a new tab of the window used last and the last one is shown,
  /// as in Chrome.
  func application(_ application: NSApplication, open urls: [URL]) {
    let links = urls.map(\.absoluteString)
    guard launched else { pendingURLs += links; return }
    openLinks(links)
    windows.current?.showWindow(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  private func openLinks(_ urls: [String]) {
    guard let window = windows.current else { return }
    for (i, url) in urls.enumerated() {
      window.openTab(url: url, foreground: i == urls.count - 1, how: .external)
    }
  }

  // MARK: Default browser

  /// Schemes whose links macOS does not send to Kan yet.
  private static var schemesNotHandled: [String] {
    ["http", "https"].filter { scheme in
      guard let url = URL(string: "\(scheme)://kan.invalid"),
            let handler = NSWorkspace.shared.urlForApplication(toOpen: url) else { return true }
      return Bundle(url: handler)?.bundleIdentifier != Bundle.main.bundleIdentifier
    }
  }

  static var isDefaultBrowser: Bool { schemesNotHandled.isEmpty }

  /// Ask macOS to make Kan the default browser. macOS asks the user to
  /// confirm ("Use Kan" / "Keep <current>"), as it does for Chrome.
  static func makeDefaultBrowser() {
    claim(schemesNotHandled)
  }

  /// One scheme at a time: each may bring up the confirmation, and macOS may
  /// already have switched the other along with the first.
  private static func claim(_ schemes: [String]) {
    guard let scheme = schemes.first else { return }
    NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme) { error in
      DispatchQueue.main.async {
        if let error { NSLog("[kan] default browser (\(scheme)): \(error)"); return }
        claim(schemes.dropFirst().filter(schemesNotHandled.contains))
      }
    }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  private var quitting = false

  /// Called by KanApplication.terminate: outside any event handler (see the
  /// note in KanCEF.h). Save, close every browser, and terminate for real once
  /// they are gone, so CefShutdown runs with no browser alive.
  func applicationRequestQuit(_ application: NSApplication) {
    guard !quitting else { return }
    quitting = true
    server?.stop()
    SessionStore.saveNow(windows.session)
    Backgrounds.shared.closeAll()
    windows.all.forEach { $0.closeAll() }
    let deadline = Date().addingTimeInterval(3)
    let timer = Timer(timeInterval: 0.02, repeats: true) { timer in
      guard KanCEF.liveBrowserCount() == 0 || Date() > deadline else { return }
      timer.invalidate()
      (NSApp as? KanApplication)?.readyToTerminate = true
      NSApp.terminate(nil)
    }
    RunLoop.main.add(timer, forMode: .common)
  }

  func applicationWillTerminate(_ notification: Notification) {
    KanCEF.shutdown()
  }

  private func buildMenu() -> NSMenu {
    let main = NSMenu()
    func submenu(_ title: String, _ items: [NSMenuItem]) {
      let item = NSMenuItem()
      let menu = NSMenu(title: title)
      items.forEach(menu.addItem)
      item.submenu = menu
      main.addItem(item)
    }
    // Shifted shortcuts follow the AppKit convention: the key equivalent is the
    // shifted character ("T", "}") with .command only; Shift is implied.
    func item(_ title: String, _ action: Selector, _ key: String,
              _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
      let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
      i.keyEquivalentModifierMask = mods
      return i
    }
    /// A menu item that runs a command; its title defaults to the command's.
    func command(_ name: String, _ args: [String: Any] = [:], _ key: String = "",
                 _ mods: NSEvent.ModifierFlags = .command, title: String? = nil) -> NSMenuItem {
      menuTarget.item(name, args, title: title, key: key, mods: mods)
    }
    /// Works by its shortcut without being listed, as in Chrome.
    func hidden(_ item: NSMenuItem) -> NSMenuItem {
      item.isHidden = true
      item.allowsKeyEquivalentWhenHidden = true
      return item
    }
    func indented(_ item: NSMenuItem) -> NSMenuItem {
      item.indentationLevel = 1
      return item
    }
    let optCmd: NSEvent.ModifierFlags = [.command, .option]
    // Laid out like Chrome's menus (placement, grouping, names, shortcuts),
    // with only what Kan has. Standard macOS items stay with AppKit.
    submenu("Kan", [
      command("app.default-browser"),
      .separator(),
      item("Hide Kan", #selector(NSApplication.hide(_:)), "h"),
      item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", optCmd),
      item("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""),
      .separator(),
      item("Quit Kan", #selector(NSApplication.terminate(_:)), "q"),
    ])
    submenu("File", [
      command("tab.open", [:], "t"),
      command("window.new", [:], "n"),
      command("tab.reopen", [:], "T"),
      command("window.address", [:], "l"),
      .separator(),
      command("window.close", [:], "W"),
      command("tab.close", [:], "w"),
    ])
    submenu("Edit", [
      item("Undo", Selector(("undo:")), "z"),
      item("Redo", Selector(("redo:")), "Z"),
      .separator(),
      item("Cut", #selector(NSText.cut(_:)), "x"),
      item("Copy", #selector(NSText.copy(_:)), "c"),
      item("Paste", #selector(NSText.paste(_:)), "v"),
      item("Select All", #selector(NSText.selectAll(_:)), "a"),
    ])
    let developer = NSMenuItem(title: "Developer", action: nil, keyEquivalent: "")
    developer.submenu = NSMenu(title: "Developer")
    [command("page.source", [:], "u", optCmd),
     command("devtools.toggle", [:], "i", optCmd),
     command("devtools.inspect", [:], "c", optCmd),
     command("devtools.console", [:], "j", optCmd)].forEach { developer.submenu?.addItem($0) }
    submenu("View", [
      command("window.tabs-vertical"),
      command("window.tabs-collapse", [:], "L"),
      command("panel.toggle"),
      .separator(),
      command("page.stop", [:], "."),
      hidden(command("page.reload", [:], "r")),
      command("page.reload", ["hard": true], "R", title: "Force Reload This Page"),
      .separator(),
      item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
      indented(command("page.zoom", ["zoom": "reset"], "0", title: "Actual Size")),
      indented(command("page.zoom", ["zoom": "in"], "+", title: "Zoom In")),
      hidden(command("page.zoom", ["zoom": "in"], "=", title: "Zoom In")),
      indented(command("page.zoom", ["zoom": "out"], "-", title: "Zoom Out")),
      .separator(),
      developer,
    ])
    submenu("History", [
      command("page.back", [:], "["),
      command("page.forward", [:], "]"),
    ])
    var tabItems = [
      command("tab.search", [:], "A"),
      .separator(),
      command("tab.next", [:], "\t", .control),
      command("tab.previous", [:], "\u{19}", [.control, .shift]),  // Shift+Tab reports back-tab
      // Chrome's other tab shortcuts, which it also does not list.
      hidden(command("tab.next", [:], "}")),
      hidden(command("tab.previous", [:], "{")),
      hidden(command("tab.next", [:], String(UnicodeScalar(NSRightArrowFunctionKey)!), optCmd)),
      hidden(command("tab.previous", [:], String(UnicodeScalar(NSLeftArrowFunctionKey)!), optCmd)),
    ]
    // Cmd+1…9 work without being listed, as in Chrome.
    for n in 1...9 { tabItems.append(hidden(command("tab.select", ["index": n], "\(n)", title: "Tab \(n)"))) }
    submenu("Tab", tabItems)
    submenu("Window", [
      item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
      item("Zoom", #selector(NSWindow.performZoom(_:)), ""),
      .separator(),
      item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), ""),
    ])
    NSApp.windowsMenu = main.items.last?.submenu
    // Plugins' shortcuts, under Show Side Panel, once Kan's own are all known.
    if let view = main.items.first(where: { $0.submenu?.title == "View" })?.submenu,
       let toggle = view.items.firstIndex(where: { $0.title == CommandTable.byName["panel.toggle"]?.title }) {
      for (offset, item) in pluginShortcuts(taken: keyEquivalents(in: main)).enumerated() {
        view.insertItem(indented(item), at: toggle + 1 + offset)
      }
    }
    return main
  }

  /// Every key combination the menus already answer, as `pluginShortcuts` compares them.
  private func keyEquivalents(in menu: NSMenu) -> Set<String> {
    var taken = Set<String>()
    for item in menu.items {
      if !item.keyEquivalent.isEmpty { taken.insert(Self.combo(item.keyEquivalent, item.keyEquivalentModifierMask)) }
      if let submenu = item.submenu { taken.formUnion(keyEquivalents(in: submenu)) }
    }
    return taken
  }

  private static func combo(_ key: String, _ mods: NSEvent.ModifierFlags) -> String {
    "\(mods.intersection([.command, .option, .control, .shift]).rawValue) \(key)"
  }

  /// A menu item for each side panel and popup whose manifest gives it a
  /// shortcut (`"shortcut": "cmd+shift+k"` in `side_panel` or `action`): it
  /// shows or hides it. Read once, when Kan starts; a shortcut in `taken`
  /// (Kan's own, or an earlier plugin's) stays as it is, and the plugin's is
  /// left out.
  private func pluginShortcuts(taken: Set<String>) -> [NSMenuItem] {
    var taken = taken
    let panels = Plugins.panels().map { ("panel.toggle", "side_panel", $0.id, $0.name, $0.shortcut) }
    let actions = Plugins.actions().map { ("action.toggle", "action", $0.id, $0.name, $0.shortcut) }
    return (panels + actions).compactMap { command, field, id, name, shortcut in
      guard let keys = shortcut else { return nil }
      guard let event = try? KeyInput.events(for: keys, window: nil).first,
            let key = event.charactersIgnoringModifiers else {
        NSLog("[kan] plugin \(id): \(field).shortcut \"\(keys)\" is not a key combination")
        return nil
      }
      var mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
      // AppKit's convention: a character Shift changed ("K", "}") implies it;
      // a key it does not change (Return, arrows, back-tab) keeps it.
      if key != key.lowercased() || "~!@#$%^&*()_+{}|:\"<>?".contains(key) { mods.remove(.shift) }
      guard taken.insert(Self.combo(key, mods)).inserted else {
        NSLog("[kan] plugin \(id): \(field).shortcut \"\(keys)\" is taken; it stays as it was")
        return nil
      }
      return menuTarget.item(command, ["plugin": id], title: name, key: key, mods: mods)
    }
  }
}

/// Menu items and buttons that run commands as the person. Each item carries
/// its command and arguments; validation asks the command whether it can run.
final class CommandMenuTarget: NSObject, NSMenuItemValidation {
  private struct Binding {
    let name: String
    let args: [String: Any]
  }

  private let commands: Commands
  private var items: [NSMenuItem] = []

  init(commands: Commands) { self.commands = commands }

  /// The key that runs a command with these arguments, as menus show it.
  func shortcut(_ name: String, _ args: [String: Any]) -> String? {
    let item = items.first { item in
      guard let binding = item.representedObject as? Binding, binding.name == name, !item.keyEquivalent.isEmpty
      else { return false }
      return NSDictionary(dictionary: binding.args).isEqual(to: args)
    }
    guard let item else { return nil }
    let mods = item.keyEquivalentModifierMask
    var text = ""
    if mods.contains(.control) { text += "⌃" }
    if mods.contains(.option) { text += "⌥" }
    if mods.contains(.shift) || item.keyEquivalent != item.keyEquivalent.lowercased() { text += "⇧" }
    if mods.contains(.command) { text += "⌘" }
    let names = ["\t": "⇥", "\u{19}": "⇥", " ": "Space"]
    return text + (names[item.keyEquivalent] ?? item.keyEquivalent.uppercased())
  }

  func item(_ name: String, _ args: [String: Any], title: String?, key: String,
            mods: NSEvent.ModifierFlags) -> NSMenuItem {
    let item = NSMenuItem(title: title ?? CommandTable.byName[name]?.title ?? name,
                          action: #selector(runItem(_:)), keyEquivalent: key)
    item.keyEquivalentModifierMask = mods
    item.target = self
    item.representedObject = Binding(name: name, args: args)
    items.append(item)
    return item
  }

  /// Run a command, in a window's buttons on that window (menus: the window
  /// used last); failures beep, as a menu command that cannot run would.
  func run(_ name: String, _ args: [String: Any], in window: BrowserWindowController? = nil) {
    commands.handle(method: name, params: args, caller: .human, window: window) { result in
      if case .failure(let error) = result {
        NSLog("[kan] \(name): \(error.message)")
        NSSound.beep()
      }
    }
  }

  @objc private func runItem(_ sender: NSMenuItem) {
    guard let binding = sender.representedObject as? Binding else { return }
    run(binding.name, binding.args)
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    guard let binding = item.representedObject as? Binding else { return true }
    item.state = commands.isChecked(binding.name, binding.args) ? .on : .off
    return commands.isEnabled(binding.name, binding.args)
  }
}
