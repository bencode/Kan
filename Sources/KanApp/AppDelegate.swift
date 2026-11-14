import AppKit
import CEFBridge

final class AppDelegate: NSObject, NSApplicationDelegate, KanApplicationDelegate, NSMenuItemValidation {
  var window: BrowserWindowController!
  var server: RPCServer?
  /// Links macOS asked Kan to open before the window existed.
  private var pendingURLs: [String] = []

  func applicationDidFinishLaunching(_ notification: Notification) {
    window = BrowserWindowController()
    do {
      window.history = try History(db: KanDB())
    } catch {
      NSLog("[kan] history unavailable: \(error)")
    }
    NSApp.mainMenu = buildMenu()
    // Always restore the previous session first; URLs given on the command
    // line open as extra tabs, like links opened from another app.
    if let session = SessionStore.load() { window.restore(session) }
    let urls = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }.map(AddressInput.resolve)
    openLinks(urls + pendingURLs)  // from other apps or the command line
    pendingURLs = []
    if window.tabs.isEmpty { window.openTab(url: "about:blank", foreground: true) }
    window.startDiscarding()
    window.showWindow(nil)
    NSApp.activate(ignoringOtherApps: true)

    do {
      server = try RPCServer(commands: Commands(window: window))
    } catch {
      NSLog("[kan] rpc server failed: \(error)")
    }
  }

  /// Links and HTML files from other apps (Kan as the default browser). Each
  /// opens in a new tab and the last one is shown, as in Chrome.
  func application(_ application: NSApplication, open urls: [URL]) {
    let links = urls.map(\.absoluteString)
    guard window != nil else { pendingURLs += links; return }  // still launching
    openLinks(links)
    window.showWindow(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  private func openLinks(_ urls: [String]) {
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
  @objc func makeDefaultBrowser(_ sender: Any?) {
    claim(AppDelegate.schemesNotHandled)
  }

  /// One scheme at a time: each may bring up the confirmation, and macOS may
  /// already have switched the other along with the first.
  private func claim(_ schemes: [String]) {
    guard let scheme = schemes.first else { return }
    NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme) { error in
      DispatchQueue.main.async {
        if let error { NSLog("[kan] default browser (\(scheme)): \(error)"); return }
        self.claim(schemes.dropFirst().filter(AppDelegate.schemesNotHandled.contains))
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
    SessionStore.saveNow(window.session)
    window.closeAll()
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
              _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
      let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
      i.keyEquivalentModifierMask = mods
      i.target = target
      return i
    }
    /// Works by its shortcut without being listed, as in Chrome.
    func hidden(_ item: NSMenuItem) -> NSMenuItem {
      item.isHidden = true
      item.allowsKeyEquivalentWhenHidden = true
      return item
    }
    // Laid out like Chrome's menus (placement, grouping, names, shortcuts),
    // with only what Kan has.
    func indented(_ item: NSMenuItem) -> NSMenuItem {
      item.indentationLevel = 1
      return item
    }
    let w = window!
    submenu("Kan", [
      item("Make Kan the Default Browser", #selector(makeDefaultBrowser(_:)), "", target: self),
      .separator(),
      item("Hide Kan", #selector(NSApplication.hide(_:)), "h"),
      item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
      item("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""),
      .separator(),
      item("Quit Kan", #selector(NSApplication.terminate(_:)), "q"),
    ])
    submenu("File", [
      item("New Tab", #selector(BrowserWindowController.newTab(_:)), "t", target: w),
      item("Reopen Closed Tab", #selector(BrowserWindowController.reopenClosedTab(_:)), "T", target: w),
      item("Open Location…", #selector(BrowserWindowController.focusAddress(_:)), "l", target: w),
      .separator(),
      item("Close Tab", #selector(BrowserWindowController.closeTab(_:)), "w", target: w),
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
    [item("View Source", #selector(BrowserWindowController.viewSource(_:)), "u", [.command, .option], target: w),
     item("Developer Tools", #selector(BrowserWindowController.toggleDevTools(_:)), "i", [.command, .option], target: w),
     item("Inspect Elements", #selector(BrowserWindowController.inspectElements(_:)), "c", [.command, .option], target: w),
     item("JavaScript Console", #selector(BrowserWindowController.showJavaScriptConsole(_:)), "j", [.command, .option],
          target: w)].forEach { developer.submenu?.addItem($0) }
    submenu("View", [
      item("Stop", #selector(BrowserWindowController.stopLoading(_:)), ".", target: w),
      hidden(item("Reload This Page", #selector(BrowserWindowController.reload(_:)), "r", target: w)),
      item("Force Reload This Page", #selector(BrowserWindowController.forceReload(_:)), "R", target: w),
      .separator(),
      item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
      indented(item("Actual Size", #selector(BrowserWindowController.actualSize(_:)), "0", target: w)),
      indented(item("Zoom In", #selector(BrowserWindowController.zoomIn(_:)), "+", target: w)),
      hidden(item("Zoom In", #selector(BrowserWindowController.zoomIn(_:)), "=", target: w)),
      indented(item("Zoom Out", #selector(BrowserWindowController.zoomOut(_:)), "-", target: w)),
      .separator(),
      developer,
    ])
    submenu("History", [
      item("Back", #selector(BrowserWindowController.goBack(_:)), "[", target: w),
      item("Forward", #selector(BrowserWindowController.goForward(_:)), "]", target: w),
    ])
    var tabItems = [
      item("Select Next Tab", #selector(BrowserWindowController.nextTab(_:)), "\t", .control, target: w),
      item("Select Previous Tab", #selector(BrowserWindowController.previousTab(_:)), "\u{19}",
           [.control, .shift], target: w),
      // Chrome's other tab shortcuts, which it also does not list.
      hidden(item("Select Next Tab", #selector(BrowserWindowController.nextTab(_:)), "}", target: w)),
      hidden(item("Select Previous Tab", #selector(BrowserWindowController.previousTab(_:)), "{", target: w)),
      hidden(item("Select Next Tab", #selector(BrowserWindowController.nextTab(_:)),
                  String(UnicodeScalar(NSRightArrowFunctionKey)!), [.command, .option], target: w)),
      hidden(item("Select Previous Tab", #selector(BrowserWindowController.previousTab(_:)),
                  String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.command, .option], target: w)),
    ]
    // Cmd+1...9 work without being listed, as in Chrome.
    for n in 1...9 {
      let i = item("Tab \(n)", #selector(BrowserWindowController.selectNumberedTab(_:)), "\(n)", target: w)
      i.tag = n
      tabItems.append(hidden(i))
    }
    submenu("Tab", tabItems)
    let windowItems = [
      item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
      item("Zoom", #selector(NSWindow.performZoom(_:)), ""),
      .separator(),
      item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), ""),
    ]
    submenu("Window", windowItems)
    NSApp.windowsMenu = main.items.last?.submenu
    return main
  }

  /// "Make Kan the Default Browser" is greyed out once it is.
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    item.action == #selector(makeDefaultBrowser(_:)) ? !AppDelegate.isDefaultBrowser : true
  }
}
