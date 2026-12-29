import AppKit
import CEFBridge

/// A plugin's toolbar button and the popup under it (Chrome's `"action"`):
/// a page of the plugin's own. The popup hides at a click elsewhere, and its
/// page closes with it, unless the plugin said it is busy (`action.busy`):
/// then the page works on, a dot on the button says so, and opening the
/// popup shows the same page again.
final class ActionPopup: NSObject, NSPopoverDelegate, KanBrowserDelegate {
  let plugin: String
  let button: IconButton
  /// The popup's page; nil while there is none.
  private(set) var browser: KanBrowser?
  /// Set only while there is a page.
  private(set) var busy = false { didSet { dot.isHidden = !busy } }
  var isShown: Bool { popover.isShown }
  /// No page, and those closed are really gone.
  var isGone: Bool { browser == nil && closing == 0 }

  /// The person clicked the button.
  var onClick: () -> Void = {}
  var onOpenTab: (_ url: String, _ foreground: Bool) -> Void = { _, _ in }
  /// Runs the page's `kan.call`.
  var pluginCall: (_ request: String, _ plugin: String, _ reply: @escaping (Bool, String) -> Void) -> Void = {
    $2(false, "kan.call is unavailable")
  }

  private var action: Plugins.Action
  private let popover = NSPopover()
  private let dot = FillView()
  /// Pages told to close that have not finished.
  private var closing = 0
  /// The page takes the keyboard once it exists.
  private var wantsFocus = false

  init(_ action: Plugins.Action) {
    plugin = action.id
    self.action = action
    button = IconButton(symbol: "puzzlepiece", label: action.name, target: nil, action: nil)
    super.init()
    button.target = self
    button.action = #selector(clicked)
    dot.fill = .systemBlue
    dot.cornerRadius = 3
    dot.isHidden = true
    dot.translatesAutoresizingMaskIntoConstraints = false
    button.addSubview(dot)
    NSLayoutConstraint.activate([
      dot.widthAnchor.constraint(equalToConstant: 6),
      dot.heightAnchor.constraint(equalToConstant: 6),
      dot.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -3),
      dot.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -3),
    ])
    popover.animates = false
    popover.behavior = .transient
    popover.delegate = self
    update(action)
  }

  /// The manifest as it is now; a page already open keeps its address.
  func update(_ action: Plugins.Action) {
    self.action = action
    button.toolTip = action.name
    button.setAccessibilityLabel(action.name)
    if let icon = NSImage(contentsOf: action.icon) {
      icon.size = NSSize(width: 16, height: 16)
      button.image = icon
    }
  }

  func show() {
    guard !isShown else { return }
    if browser == nil {
      let host = FillView(frame: NSRect(origin: .zero, size: action.size))
      host.fill = Theme.page  // the popover's own material would tint the page
      let controller = NSViewController()
      controller.view = host
      popover.contentViewController = controller
      popover.contentSize = action.size
      let browser = KanBrowser(parent: host, url: action.url)
      browser.delegate = self
      browser.opensLinksInNewTab = true
      self.browser = browser
    }
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    guard isShown else { return hide() }  // the window is in the Dock
    wantsFocus = true
    focusPage()
  }

  /// Out of sight; `popoverDidClose` decides about the page.
  func hide() {
    popover.close()
    if !busy { closePage() }
  }

  func setBusy(_ on: Bool) {
    busy = on && browser != nil
    if !busy, !isShown { closePage() }
  }

  /// Hide and close the page, busy or not.
  func close() {
    busy = false
    hide()
    closePage()
  }

  /// A page still being created is closed when it exists, and CEF takes a
  /// page's view out before the page is gone: until then, keep them all.
  private func closePage() {
    guard let browser else { return }
    let host = popover.contentViewController
    self.browser = nil
    busy = false
    closing += 1
    browser.close()
    Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { timer in
      guard !browser.loaded else { return }
      timer.invalidate()
      withExtendedLifetime(host) { self.closing -= 1 }
    }
  }

  private func focusPage() {
    guard wantsFocus, isShown, let browser, browser.view != nil else { return }
    wantsFocus = false
    browser.focus()
  }

  @objc private func clicked() { onClick() }

  // MARK: NSPopoverDelegate

  /// Pressing the button would hide the popup and, on release, open it
  /// again: leave that press to the button.
  func popoverShouldClose(_ popover: NSPopover) -> Bool {
    guard let event = NSApp.currentEvent, event.type == .leftMouseDown, event.window === button.window else { return true }
    return !button.bounds.contains(button.convert(event.locationInWindow, from: nil))
  }

  func popoverDidClose(_ notification: Notification) {
    wantsFocus = false
    if !busy { closePage() }
  }

  // MARK: KanBrowserDelegate

  func browserDidChangeState(_ browser: KanBrowser) {
    if browser === self.browser { focusPage() }
  }

  /// `window.close()` in the page, as Chrome's popups do when done.
  func browserDidCloseItself(_ browser: KanBrowser) {
    if browser === self.browser { close() }
  }

  func browserDidChangePageState(_ browser: KanBrowser) {
    if browser === self.browser, browser.pageState == .crashed { close() }
  }

  func browser(_ browser: KanBrowser, wantsNewTabWithURL url: String, foreground: Bool) {
    onOpenTab(url, foreground)
  }

  func browser(_ browser: KanBrowser, pluginCall request: String, from plugin: String,
               reply: @escaping (Bool, String) -> Void) {
    pluginCall(request, plugin, reply)
  }
}
