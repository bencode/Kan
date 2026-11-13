import AppKit
import CEFBridge

final class Tab {
  private static var nextId = 1
  let id: Int
  let browser: KanBrowser
  init(browser: KanBrowser) {
    id = Tab.nextId
    Tab.nextId += 1
    self.browser = browser
  }
  var displayTitle: String {
    if !browser.title.isEmpty { return browser.title }
    return browser.url.isEmpty ? "New Tab" : browser.url
  }
}

enum AddressInput {
  /// Turn what the user typed into a URL: keep schemes, map paths to file://,
  /// add https:// to host-like input, search everything else.
  static func resolve(_ raw: String) -> String {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { return "about:blank" }
    if text.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) != nil,
       !text.contains(" "), !isHostPort(text) {
      return text
    }
    if text.hasPrefix("/") || text.hasPrefix("~/") {
      return URL(fileURLWithPath: (text as NSString).expandingTildeInPath).absoluteString
    }
    if !text.contains(" "), text.contains(".") || text.hasPrefix("localhost") || isHostPort(text) {
      let local = text.hasPrefix("localhost") || text.hasPrefix("127.") || text.hasPrefix("0.0.0.0")
      return (local ? "http://" : "https://") + text
    }
    var query = URLComponents(string: "https://www.google.com/search")!
    query.queryItems = [URLQueryItem(name: "q", value: text)]
    return query.url!.absoluteString
  }

  private static func isHostPort(_ text: String) -> Bool {
    text.range(of: #"^[a-zA-Z0-9.-]+:\d+(/.*)?$"#, options: .regularExpression) != nil
  }
}

final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate,
  NSSplitViewDelegate, KanBrowserDelegate {
  private(set) var tabs: [Tab] = []
  private(set) var activeIndex = -1
  var activeTab: Tab? { tabs.indices.contains(activeIndex) ? tabs[activeIndex] : nil }

  private let tabStrip = NSStackView()
  private let backButton = NSButton()
  private let forwardButton = NSButton()
  private let reloadButton = NSButton()
  private let address = NSTextField()
  private let split = NSSplitView()
  private let content = NSView()
  private let sidebar = NSView()
  private var sidebarWidth: CGFloat = 360

  init() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
    window.title = "Kan"
    window.setFrameAutosaveName("KanMainWindow")
    window.minSize = NSSize(width: 640, height: 400)
    super.init(window: window)
    window.delegate = self
    buildLayout(in: window.contentView!)
    if window.frame.origin == .zero { window.center() }
  }

  required init?(coder: NSCoder) { fatalError() }

  // MARK: Layout

  private func buildLayout(in root: NSView) {
    tabStrip.orientation = .horizontal
    tabStrip.spacing = 2
    tabStrip.distribution = .fillEqually
    tabStrip.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)

    let newTab = NSButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: "New Tab")!,
                          target: self, action: #selector(newTab(_:)))
    newTab.isBordered = false

    for (button, symbol, label, action) in [
      (backButton, "chevron.left", "Back", #selector(goBack(_:))),
      (forwardButton, "chevron.right", "Forward", #selector(goForward(_:))),
      (reloadButton, "arrow.clockwise", "Reload", #selector(reload(_:))),
    ] {
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
      button.isBordered = false
      button.target = self
      button.action = action
      button.toolTip = label
    }
    let sidebarButton = NSButton(
      image: NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Agent Panel")!,
      target: self, action: #selector(toggleSidebar(_:)))
    sidebarButton.isBordered = false

    address.placeholderString = "Search or enter address"
    address.delegate = self
    address.target = self
    address.action = #selector(addressSubmitted(_:))
    address.lineBreakMode = .byTruncatingTail
    address.cell?.isScrollable = true
    address.cell?.wraps = false

    let tabRow = NSStackView(views: [tabStrip, newTab])
    tabRow.orientation = .horizontal
    tabRow.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 8)
    let toolbar = NSStackView(views: [backButton, forwardButton, reloadButton, address, sidebarButton])
    toolbar.orientation = .horizontal
    toolbar.spacing = 8
    toolbar.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 6, right: 10)

    split.isVertical = true
    split.dividerStyle = .thin
    split.delegate = self
    split.autosaveName = "KanSidebarSplit"
    content.wantsLayer = true
    sidebar.wantsLayer = true
    sidebar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    let placeholder = NSTextField(labelWithString: "Agent panel")
    placeholder.textColor = .secondaryLabelColor
    placeholder.translatesAutoresizingMaskIntoConstraints = false
    sidebar.addSubview(placeholder)
    NSLayoutConstraint.activate([
      placeholder.centerXAnchor.constraint(equalTo: sidebar.centerXAnchor),
      placeholder.centerYAnchor.constraint(equalTo: sidebar.centerYAnchor),
    ])
    split.addArrangedSubview(content)
    split.addArrangedSubview(sidebar)
    split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
    split.setHoldingPriority(.defaultHigh, forSubviewAt: 1)

    let column = NSStackView(views: [tabRow, toolbar, split])
    column.orientation = .vertical
    column.spacing = 0
    column.alignment = .leading
    column.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(column)
    for view in [tabRow, toolbar, split] {
      view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
    }
    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: root.topAnchor),
      column.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      column.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      column.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      tabRow.heightAnchor.constraint(equalToConstant: 34),
      address.heightAnchor.constraint(equalToConstant: 26),
    ])
    root.layoutSubtreeIfNeeded()
    if split.subviews.count == 2, sidebar.frame.width < 1 || sidebar.frame.width == split.bounds.width / 2 {
      split.setPosition(split.bounds.width - sidebarWidth, ofDividerAt: 0)
    }
  }

  func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { subview === sidebar }

  func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
    max(proposed, 320)
  }

  func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
    min(proposed, splitView.bounds.width - 240)
  }

  func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool { false }

  // MARK: Tabs

  @discardableResult
  func openTab(url: String, foreground: Bool, after anchor: Tab? = nil) -> Tab {
    let browser = KanBrowser(parent: content, url: url)
    browser.delegate = self
    browser.setHidden(true)
    let tab = Tab(browser: browser)
    let insertAt = anchor.flatMap { a in tabs.firstIndex { $0 === a } }.map { $0 + 1 } ?? tabs.count
    tabs.insert(tab, at: insertAt)
    if activeIndex >= insertAt { activeIndex += 1 }
    if foreground || activeTab == nil {
      select(index: insertAt)
    } else {
      rebuildTabStrip()
    }
    return tab
  }

  func select(index: Int) {
    guard tabs.indices.contains(index) else { return }
    activeIndex = index
    for (i, tab) in tabs.enumerated() { tab.browser.setHidden(i != index) }
    rebuildTabStrip()
    updateToolbar()
    tabs[index].browser.focus()
  }

  func close(tab: Tab) {
    guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
    tab.browser.close()
    tabs.remove(at: index)
    if tabs.isEmpty {
      activeIndex = -1
      window?.close()
      return
    }
    if index < activeIndex || activeIndex >= tabs.count {
      activeIndex -= 1
    }
    select(index: max(0, min(activeIndex, tabs.count - 1)))
  }

  func closeAll() {
    tabs.forEach { $0.browser.close() }
  }

  func tab(id: Int) -> Tab? { tabs.first { $0.id == id } }

  private func rebuildTabStrip() {
    tabStrip.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for (i, tab) in tabs.enumerated() {
      let button = NSButton(title: tab.displayTitle, target: self, action: #selector(tabClicked(_:)))
      button.bezelStyle = .recessed
      button.setButtonType(.pushOnPushOff)
      button.state = i == activeIndex ? .on : .off
      button.tag = i
      button.lineBreakMode = .byTruncatingTail
      button.toolTip = tab.browser.url
      button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      button.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
      tabStrip.addArrangedSubview(button)
    }
  }

  private func updateToolbar() {
    guard let browser = activeTab?.browser else { return }
    backButton.isEnabled = browser.canGoBack
    forwardButton.isEnabled = browser.canGoForward
    reloadButton.image = NSImage(systemSymbolName: browser.loading ? "xmark" : "arrow.clockwise",
                                 accessibilityDescription: browser.loading ? "Stop" : "Reload")
    if window?.firstResponder !== address.currentEditor() {
      address.stringValue = browser.url == "about:blank" ? "" : browser.url
    }
    window?.title = activeTab?.displayTitle ?? "Kan"
  }

  // MARK: KanBrowserDelegate

  func browserDidChangeState(_ browser: KanBrowser) {
    guard let index = tabs.firstIndex(where: { $0.browser === browser }) else { return }
    if let button = tabStrip.arrangedSubviews[safe: index] as? NSButton {
      button.title = tabs[index].displayTitle
      button.toolTip = browser.url
    }
    if index == activeIndex { updateToolbar() }
  }

  func browser(_ browser: KanBrowser, wantsNewTabWithURL url: String, foreground: Bool) {
    let opener = tabs.first { $0.browser === browser }
    openTab(url: url, foreground: foreground, after: opener)
  }

  // MARK: Actions

  @objc func tabClicked(_ sender: NSButton) { select(index: sender.tag) }

  @objc func addressSubmitted(_ sender: NSTextField) {
    let url = AddressInput.resolve(sender.stringValue)
    if let tab = activeTab {
      tab.browser.loadURL(url)
      tab.browser.focus()
    } else {
      openTab(url: url, foreground: true)
    }
  }

  @objc func newTab(_ sender: Any?) {
    openTab(url: "about:blank", foreground: true)
    focusAddress(nil)
  }

  @objc func focusAddress(_ sender: Any?) {
    window?.makeFirstResponder(address)
    address.selectText(nil)
  }

  @objc func closeTab(_ sender: Any?) {
    if let tab = activeTab { close(tab: tab) }
  }

  @objc func reload(_ sender: Any?) {
    guard let browser = activeTab?.browser else { return }
    browser.loading ? browser.stop() : browser.reload()
  }

  @objc func goBack(_ sender: Any?) { activeTab?.browser.goBack() }
  @objc func goForward(_ sender: Any?) { activeTab?.browser.goForward() }
  @objc func showDevTools(_ sender: Any?) { activeTab?.browser.showDevTools() }

  @objc func nextTab(_ sender: Any?) {
    guard !tabs.isEmpty else { return }
    select(index: (activeIndex + 1) % tabs.count)
  }

  @objc func previousTab(_ sender: Any?) {
    guard !tabs.isEmpty else { return }
    select(index: (activeIndex - 1 + tabs.count) % tabs.count)
  }

  @objc func selectNumberedTab(_ sender: NSMenuItem) {
    select(index: sender.tag == 9 ? tabs.count - 1 : sender.tag - 1)
  }

  @objc func toggleSidebar(_ sender: Any?) {
    if split.isSubviewCollapsed(sidebar) {
      split.setPosition(split.bounds.width - sidebarWidth, ofDividerAt: 0)
    } else {
      sidebarWidth = sidebar.frame.width
      split.setPosition(split.bounds.width, ofDividerAt: 0)
    }
  }
}

extension Array {
  subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
