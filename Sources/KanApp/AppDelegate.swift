import AppKit
import CEFBridge

final class AppDelegate: NSObject, NSApplicationDelegate, KanApplicationDelegate {
  var window: BrowserWindowController!
  var server: RPCServer?

  func applicationDidFinishLaunching(_ notification: Notification) {
    window = BrowserWindowController()
    NSApp.mainMenu = buildMenu()
    // Always restore the previous session first; URLs given on the command
    // line open as extra tabs, like links opened from another app.
    if let session = SessionStore.load() { window.restore(session) }
    let urls = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
    for (i, url) in urls.enumerated() {
      window.openTab(url: AddressInput.resolve(url), foreground: i == urls.count - 1)
    }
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
    let w = window!
    submenu("Kan", [
      item("Hide Kan", #selector(NSApplication.hide(_:)), "h"),
      .separator(),
      item("Quit Kan", #selector(NSApplication.terminate(_:)), "q"),
    ])
    submenu("File", [
      item("New Tab", #selector(BrowserWindowController.newTab(_:)), "t", target: w),
      item("Reopen Closed Tab", #selector(BrowserWindowController.reopenClosedTab(_:)), "T", target: w),
      item("Open Location…", #selector(BrowserWindowController.focusAddress(_:)), "l", target: w),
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
    submenu("View", [
      item("Reload", #selector(BrowserWindowController.reload(_:)), "r", target: w),
      .separator(),
      item("Developer Tools", #selector(BrowserWindowController.toggleDevTools(_:)), "i", [.command, .option], target: w),
      item("Dock DevTools Right", #selector(BrowserWindowController.dockDevToolsRight(_:)), "", target: w),
      item("Dock DevTools Bottom", #selector(BrowserWindowController.dockDevToolsBottom(_:)), "", target: w),
      item("Dock DevTools Left", #selector(BrowserWindowController.dockDevToolsLeft(_:)), "", target: w),
      item("DevTools in Separate Window", #selector(BrowserWindowController.undockDevTools(_:)), "", target: w),
      item("Switch DevTools Dock Side", #selector(BrowserWindowController.toggleDevToolsDockSide(_:)), "D", target: w),
    ])
    submenu("History", [
      item("Back", #selector(BrowserWindowController.goBack(_:)), "[", target: w),
      item("Forward", #selector(BrowserWindowController.goForward(_:)), "]", target: w),
    ])
    var tabItems = [
      item("Next Tab", #selector(BrowserWindowController.nextTab(_:)), "}", target: w),
      item("Previous Tab", #selector(BrowserWindowController.previousTab(_:)), "{", target: w),
      .separator(),
    ]
    for n in 1...9 {
      let i = item("Tab \(n)", #selector(BrowserWindowController.selectNumberedTab(_:)), "\(n)", target: w)
      i.tag = n
      tabItems.append(i)
    }
    submenu("Tab", tabItems)
    return main
  }
}
