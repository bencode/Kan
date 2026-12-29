import AppKit
import KanRPC
import CEFBridge

final class Tab {
  private static var nextId = 1
  let id: Int
  let browser: KanBrowser
  /// Last time the tab was shown or used by an agent; under memory pressure
  /// the least recently used tabs are discarded first.
  var lastActive = Date()
  /// This tab's DevTools: the DevTools frontend in a browser of its own,
  /// connected to the page over the CDP port (see setDevTools).
  var devtools: KanBrowser?
  private(set) var devtoolsPending = false
  func setDevtoolsPending(_ pending: Bool) { devtoolsPending = pending }

  // History bookkeeping (see browser(_:didNavigateTo:transition:)).
  /// Why the next navigation happens, when Kan starts it (typed, restore,
  /// agent…); nil means the page did it (a link, a form, a redirect).
  var intent: (how: History.How, actor: String)?
  /// The visit this tab shows, and its URL.
  var visit: Int64?
  var visitURL: String?
  var visitTitle = ""
  var visitTime = Date.distantPast
  /// When `visit` started (Unix ms).
  var visitStart: Int64 = 0
  /// For a tab opened from another tab: the opener's visit at that moment.
  var openerVisit: Int64?
  /// The tab whose page opened this one (a link opened in a new tab).
  weak var opener: Tab?
  /// Still part of the opener's run of new tabs, so the opener's next one
  /// goes after it (Chrome's order; forgotten when the user moves on, see
  /// select(index:)).
  var inOpenerRun = false
  /// What plugins last heard about this tab (tab.updated sends changes only).
  var reported: (url: String, title: String, loading: Bool)?
  /// The address and title backgrounds last heard (tab.updated), from the
  /// tab's opening: a restored or new tab's first load is not a change.
  var reportedAddress: (url: String, title: String)?
  /// The group backgrounds last heard this tab was in (tab.grouped).
  var reportedGroup: Int?
  /// Who last moved this tab into, out of or between groups ("human",
  /// "agent" or "agent:<name>", "plugin:<id>"); nil if nobody has since it
  /// opened (also when it opened into a group).
  var groupedBy: String?
  /// The tab group it belongs to (BrowserWindowController keeps a group's
  /// tabs next to each other).
  var group: TabGroup?
  init(browser: KanBrowser) {
    id = Tab.nextId
    Tab.nextId += 1
    self.browser = browser
  }
  var displayTitle: String {
    if !browser.title.isEmpty, browser.title != browser.url { return browser.title }
    if browser.url.isEmpty || browser.url == "about:blank" { return "New Tab" }
    return browser.url
  }

  var model: TabItemModel {
    TabItemModel(id: id, title: displayTitle, url: browser.url,
                 favicon: browser.favicon ?? (browser.loaded ? nil : FaviconCache.image(for: browser.url)),
                 loading: browser.loading && browser.url != "about:blank", state: browser.pageState,
                 group: group?.id, groupColor: group?.color.color)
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

/// A browser window: tab strip in the title bar, toolbar, and the page area.
/// Each tab is a CEF browser view stacked inside `content`; only the active one
/// is visible. Kan can have several (see Windows); a tab moves between them
/// as it is.
final class BrowserWindowController: NSWindowController, NSWindowDelegate, KanBrowserDelegate {
  private static var nextId = 1
  let id: Int
  unowned let windows: Windows
  private(set) var tabs: [Tab] = []
  private(set) var activeIndex = -1
  var activeTab: Tab? { tabs.indices.contains(activeIndex) ? tabs[activeIndex] : nil }

  private let strip = TabStripView()
  private let toolbar = TitleBarFillView()
  private let content = NSView()
  let devTools = DevToolsDock()
  /// Plugins beside the page (Chrome's side panel).
  let sidePanel = SidePanel()
  /// Plugins' toolbar buttons, right of the address bar, each with its popup.
  let actionBar = NSStackView()
  var actionPopups: [ActionPopup] = []
  /// The page with its docked DevTools, left of the side panel.
  private let pageArea = NSView()
  /// Runs a command from the command table as the person (set by
  /// AppDelegate). Toolbar, tab strip and page buttons go through it, like
  /// the menus, so every action they take is a named command.
  var run: (_ command: String, _ params: [String: Any]) -> Void = { _, _ in }
  /// The shortcut that runs a command, as the menus show it (set by AppDelegate).
  var shortcut: (_ command: String, _ params: [String: Any]) -> String? = { _, _ in nil }
  /// Runs `kan.call` from a plugin page (set by AppDelegate).
  var pluginCall: (_ request: String, _ plugin: String, _ reply: @escaping (Bool, String) -> Void) -> Void = {
    $2(false, "kan.call is unavailable")
  }

  private lazy var backButton = IconButton(symbol: "arrow.left", label: "Back", pointSize: 15, target: self,
                                           action: #selector(backClicked))
  private lazy var forwardButton = IconButton(symbol: "arrow.right", label: "Forward", pointSize: 15, target: self,
                                              action: #selector(forwardClicked))
  private lazy var reloadButton = IconButton(symbol: "arrow.clockwise", label: "Reload", pointSize: 15, target: self,
                                             action: #selector(reloadClicked))
  private lazy var panelButton = IconButton(symbol: "sidebar.right", label: "Show Side Panel", pointSize: 15,
                                            target: self, action: #selector(panelClicked))
  private let address = AddressBar()
  private let zoomBubble = ZoomBubble()
  private let microphoneBubble = MicrophoneBubble()
  private let downloadBubble = DownloadBubble()
  private let groupEditor = GroupEditorBubble()
  private let tabSearch = TabSearchPanel()
  /// Chrome's vertical tabs (View > Show Tabs Vertically).
  private let sidebar = VerticalTabsView()
  /// The page column: toolbar, page and DevTools. Tabs sit above it
  /// (horizontal) or left of it (vertical).
  private let mainArea = NSView()
  private var horizontalLayout: [NSLayoutConstraint] = []
  private var verticalLayout: [NSLayoutConstraint] = []
  private var sidebarWidth: NSLayoutConstraint!
  /// The toolbar's buttons move right while the collapsed sidebar is
  /// narrower than the traffic lights that share its row.
  private var toolbarLeading: NSLayoutConstraint!
  private var fullScreen = false
  private(set) var tabsVertical = KanRPC.defaults.bool(forKey: "TabsVertical")
  private(set) var tabsCollapsed = KanRPC.defaults.bool(forKey: "TabsCollapsed")
  private var expandedSidebarWidth: CGFloat = {
    let saved = KanRPC.defaults.double(forKey: "TabsSidebarWidth")
    return saved > 0 ? CGFloat(saved) : 240
  }()
  /// kan.db history; nil if the database could not be opened.
  var history: History?

  /// Address-bar suggestions over history and the open tabs.
  var omnibox: Omnibox {
    Omnibox(history: history, tabs: tabs.map { ($0.id, $0.browser.title, $0.browser.url) }, activeTab: activeTab?.id)
  }
  private let crashedView = CrashedView()
  private let unresponsiveBar = UnresponsiveBar()
  /// What plugins hear (see PluginEvents).
  private(set) lazy var pluginEvents = PluginEvents(window: self)
  /// Time the person looks at each visit (see ActiveTime).
  private(set) lazy var activeTime = ActiveTime(window: self)

  /// At `frame` (a restored window), else the first window where it was
  /// last, a later one a step below and right of `cascadingFrom`.
  init(windows: Windows, frame: NSRect? = nil, cascadingFrom other: NSWindow? = nil) {
    id = Self.nextId
    Self.nextId += 1
    self.windows = windows
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    window.isMovable = false  // moved only from empty title-bar space (TitleBar)
    window.titleVisibility = .hidden
    window.backgroundColor = Theme.chrome
    window.title = "Kan"
    window.minSize = NSSize(width: 560, height: 360)
    window.isReleasedWhenClosed = false  // Windows owns its controller
    if let frame {
      window.setFrame(frame, display: false)
    } else if let other {
      window.setFrame(other.frame.offsetBy(dx: 24, dy: -24), display: false)
    } else {
      window.setFrameAutosaveName("KanMainWindow" + KanRPC.instanceTag)
    }
    super.init(window: window)
    window.delegate = self
    buildLayout(in: window.contentView!)
    if window.frame.origin == .zero { window.center() }
    alignTrafficLights()
    _ = activeTime  // starts watching the app, window, screen and input
  }

  required init?(coder: NSCoder) { fatalError() }

  // MARK: Layout

  private func buildLayout(in root: NSView) {
    strip.onSelect = { [weak self] id in self?.run("tab.show", ["tab": id]) }
    strip.onClose = { [weak self] id in self?.run("tab.close", ["tab": id]) }
    strip.onMoveTab = { [weak self] id, index, group in
      self?.run("tab.move", ["tab": id, "index": index].merging(group.map { ["group": $0] } ?? ["ungroup": true]) { $1 })
    }
    strip.onMoveGroup = { [weak self] id, index in self?.run("group.move", ["group": id, "index": index]) }
    strip.onNewTab = { [weak self] in self?.run("tab.open", [:]) }
    strip.tabMenu = { [weak self] id in self?.tabMenu(for: id) }
    strip.onToggleGroup = { [weak self] id in
      guard let group = self?.group(id: id) else { return }
      self?.run(group.collapsed ? "group.expand" : "group.collapse", ["group": id])
    }
    strip.onEditGroup = { [weak self] id, chip in self?.editGroup(id, anchor: chip) }
    groupEditor.run = { [weak self] name, params in self?.run(name, params) }
    tabSearch.search = { [weak self] query in
      (self?.searchTabs(query) ?? []).map {
        TabSearchPanel.Entry(id: $0.id, title: $0.displayTitle, url: $0.browser.url == "about:blank" ? "" : $0.browser.url,
                             favicon: $0.browser.favicon)
      }
    }
    tabSearch.onChoose = { [weak self] id in self?.run("tab.show", ["tab": id]) }
    sidebar.onSelect = strip.onSelect
    sidebar.onClose = strip.onClose
    sidebar.onNewTab = strip.onNewTab
    sidebar.tabMenu = strip.tabMenu
    sidebar.onToggleGroup = strip.onToggleGroup
    sidebar.onEditGroup = strip.onEditGroup
    sidebar.onCollapse = { [weak self] in self?.run("window.tabs-collapse", [:]) }
    sidebar.onResize = { [weak self] width in self?.resizeSidebar(to: width) }
    sidebar.onSearch = { [weak self] in self?.run("tab.search", [:]) }
    sidebar.onMoveTab = strip.onMoveTab
    sidebar.onMoveGroup = strip.onMoveGroup
    strip.onTearOff = { [weak self] item, point in self?.tearOff(item, at: point) }
    sidebar.onTearOff = strip.onTearOff

    toolbar.fill = Theme.page
    let line = FillView()
    line.fill = Theme.line

    address.suggest = { [weak self] text in self?.omnibox.suggest(text) ?? Omnibox.Result() }
    address.onChoose = { [weak self] row in
      guard let self else { return }
      self.run(row.command, row.args)
      // A command that leaves the page as is still ends the typing.
      if self.address.isEditing { self.activeTab?.browser.focus() }
    }
    address.popup.shortcut = { [weak self] row in
      row.kind == .command ? self?.shortcut(row.command, row.args) : nil
    }
    address.onForget = { [weak self] row in
      if let url = row.args["url"] as? String { self?.run("history.delete", ["url": url]) }
    }
    address.onCancel = { [weak self] in self?.activeTab?.browser.focus() }
    address.onZoomIcon = { [weak self] in self?.showZoomBubble(autoClose: false) }
    zoomBubble.onZoom = { [weak self] step in
      self?.run("page.zoom", ["zoom": step == .in ? "in" : step == .out ? "out" : "reset"])
    }
    zoomBubble.onClose = { [weak self] in self?.updateToolbar() }
    address.onMicrophoneIcon = { [weak self] in self?.showMicrophoneBubble() }
    microphoneBubble.onChoose = { [weak self] in self?.activeTab?.browser.setMicrophonePermission($0, forSite: $1) }

    crashedView.onReload = { [weak self] in self?.run("page.reload", [:]) }
    unresponsiveBar.onWait = { [weak self] in self?.run("page.wait", [:]) }
    unresponsiveBar.onEnd = { [weak self] in self?.run("page.kill", [:]) }
    crashedView.isHidden = true
    unresponsiveBar.isHidden = true
    sidePanel.onClose = { [weak self] in self?.run("panel.close", [:]) }
    sidePanel.onChoose = { [weak self] id in self?.run("panel.open", ["plugin": id]) }

    let buttons = NSStackView(views: [backButton, forwardButton, reloadButton])
    buttons.spacing = 6  // arrows and spacing as in Chrome's toolbar
    actionBar.spacing = 2
    actionBar.setHuggingPriority(.required, for: .horizontal)
    for view in [strip, sidebar, mainArea, toolbar, line, pageArea, content, buttons, address, actionBar, panelButton,
                 crashedView, unresponsiveBar] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
    }
    root.addSubview(strip)
    root.addSubview(sidebar)
    root.addSubview(mainArea)
    mainArea.addSubview(toolbar)
    mainArea.addSubview(line)
    mainArea.addSubview(pageArea)
    mainArea.addSubview(sidePanel.view)
    pageArea.addSubview(content)
    // Page status overlays sit above the CEF views and follow the active tab.
    pageArea.addSubview(crashedView)
    pageArea.addSubview(unresponsiveBar)
    toolbar.addSubview(buttons)
    toolbar.addSubview(address)
    toolbar.addSubview(actionBar)
    toolbar.addSubview(panelButton)

    sidebarWidth = sidebar.widthAnchor.constraint(equalToConstant: expandedSidebarWidth)
    toolbarLeading = buttons.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 10)
    horizontalLayout = [
      strip.topAnchor.constraint(equalTo: root.topAnchor),
      strip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      strip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      strip.heightAnchor.constraint(equalToConstant: TabStripView.height),
      mainArea.topAnchor.constraint(equalTo: strip.bottomAnchor),
      mainArea.leadingAnchor.constraint(equalTo: root.leadingAnchor),
    ]
    verticalLayout = [
      sidebar.topAnchor.constraint(equalTo: root.topAnchor),
      sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      sidebarWidth,
      mainArea.topAnchor.constraint(equalTo: root.topAnchor),
      mainArea.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
    ]
    NSLayoutConstraint.activate([
      mainArea.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      mainArea.bottomAnchor.constraint(equalTo: root.bottomAnchor),

      toolbar.topAnchor.constraint(equalTo: mainArea.topAnchor),
      toolbar.leadingAnchor.constraint(equalTo: mainArea.leadingAnchor),
      toolbar.trailingAnchor.constraint(equalTo: mainArea.trailingAnchor),
      toolbar.heightAnchor.constraint(equalToConstant: VerticalTabsView.headerHeight),

      toolbarLeading,
      buttons.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
      address.leadingAnchor.constraint(equalTo: buttons.trailingAnchor, constant: 8),
      address.trailingAnchor.constraint(equalTo: actionBar.leadingAnchor, constant: -8),
      actionBar.trailingAnchor.constraint(equalTo: panelButton.leadingAnchor),
      actionBar.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
      panelButton.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -10),
      panelButton.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
      address.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
      address.heightAnchor.constraint(equalToConstant: 30),

      line.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
      line.leadingAnchor.constraint(equalTo: mainArea.leadingAnchor),
      line.trailingAnchor.constraint(equalTo: mainArea.trailingAnchor),
      line.heightAnchor.constraint(equalToConstant: 1),

      pageArea.topAnchor.constraint(equalTo: line.bottomAnchor),
      pageArea.leadingAnchor.constraint(equalTo: mainArea.leadingAnchor),
      pageArea.bottomAnchor.constraint(equalTo: mainArea.bottomAnchor),
      pageArea.trailingAnchor.constraint(equalTo: sidePanel.view.leadingAnchor),
      sidePanel.view.topAnchor.constraint(equalTo: line.bottomAnchor),
      sidePanel.view.bottomAnchor.constraint(equalTo: mainArea.bottomAnchor),
      sidePanel.view.trailingAnchor.constraint(equalTo: mainArea.trailingAnchor),

      content.topAnchor.constraint(equalTo: pageArea.topAnchor),

      crashedView.topAnchor.constraint(equalTo: content.topAnchor),
      crashedView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      crashedView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      crashedView.bottomAnchor.constraint(equalTo: content.bottomAnchor),

      unresponsiveBar.topAnchor.constraint(equalTo: content.topAnchor),
      unresponsiveBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      unresponsiveBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      unresponsiveBar.heightAnchor.constraint(equalToConstant: UnresponsiveBar.height),
    ])
    devTools.install(page: content, in: pageArea, below: pageArea.topAnchor)
    applyTabsLayout()
    devTools.onWindowClosed = { [weak self] in
      if let tab = self?.activeTab { self?.setDevTools(tab, open: false) }
    }
    refreshActions()
    root.layoutSubtreeIfNeeded()
  }

  // MARK: Vertical tabs (as in Chrome)

  /// Horizontal tab strip or the vertical sidebar (View > Show Tabs Vertically).
  func setTabsVertical(_ on: Bool) {
    guard on != tabsVertical else { return }
    tabsVertical = on
    KanRPC.defaults.set(on, forKey: "TabsVertical")
    applyTabsLayout()
  }

  /// The sidebar as a narrow column of icons, or full width (Cmd+Shift+L).
  func setTabsCollapsed(_ on: Bool) {
    guard on != tabsCollapsed else { return }
    tabsCollapsed = on
    KanRPC.defaults.set(on, forKey: "TabsCollapsed")
    applyTabsLayout()
  }

  private func applyTabsLayout() {
    NSLayoutConstraint.deactivate(tabsVertical ? horizontalLayout : verticalLayout)
    NSLayoutConstraint.activate(tabsVertical ? verticalLayout : horizontalLayout)
    strip.isHidden = tabsVertical
    sidebar.isHidden = !tabsVertical
    sidebar.collapsed = tabsCollapsed
    sidebarWidth.constant = tabsCollapsed ? VerticalTabsView.collapsedWidth : expandedSidebarWidth
    let lights: CGFloat = fullScreen ? 0 : 84  // traffic lights and their margin
    toolbarLeading.constant = tabsVertical && tabsCollapsed ? max(10, lights - VerticalTabsView.collapsedWidth + 4) : 10
    window?.contentView?.layoutSubtreeIfNeeded()
    alignTrafficLights()
    devTools.containerDidResize()
    sidebar.revealActiveRow()
  }

  /// Dragging the sidebar's edge; the width is kept for next time, and
  /// every window takes it.
  private func resizeSidebar(to width: CGFloat) {
    guard !tabsCollapsed else { return }
    let width = min(max(width, 160), 420)
    KanRPC.defaults.set(Double(width), forKey: "TabsSidebarWidth")
    windows.setSidebarWidth(width)
  }

  func setSidebarWidth(_ width: CGFloat) {
    expandedSidebarWidth = width
    if !tabsCollapsed { sidebarWidth.constant = width }
  }

  /// Center the traffic lights on the tab row, or on the toolbar row when
  /// tabs are vertical (Chrome puts them in the sidebar's header). AppKit
  /// re-lays out the title bar on resize and fullscreen changes, so this runs
  /// again from those hooks.
  private func alignTrafficLights() {
    guard let window else { return }
    let targetCenterFromTop: CGFloat = tabsVertical
      ? VerticalTabsView.headerHeight / 2
      : TabStripView.height - 15  // middle of a 30pt tab
    for (i, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
      guard let button = window.standardWindowButton(kind), let bar = button.superview else { continue }
      let h = button.frame.height
      let fromTop = targetCenterFromTop - h / 2
      let y = bar.isFlipped ? fromTop : bar.bounds.height - fromTop - h
      button.setFrameOrigin(NSPoint(x: 14 + CGFloat(i) * (h + 6), y: y))
    }
  }

  func windowDidResize(_ notification: Notification) {
    alignTrafficLights()
    sidePanel.containerDidResize()
    devTools.containerDidResize()
  }
  func windowDidBecomeKey(_ notification: Notification) {
    alignTrafficLights()
    windows.use(self)
    refreshActions()
  }

  /// The window came on screen, or left it: new, out of the Dock, Kan no
  /// longer hidden. A page may have asked meanwhile.
  func windowDidChangeOcclusionState(_ notification: Notification) {
    if let browser = activeTab?.browser { updateMicrophone(browser) }
  }

  /// The close button and Close Window.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    closeWindow()
    return false
  }
  func windowDidResignKey(_ notification: Notification) { alignTrafficLights() }
  func windowWillEnterFullScreen(_ notification: Notification) {
    fullScreen = true
    strip.leadingInset = 10
    sidebar.headerInset = 10
    applyTabsLayout()
  }
  func windowDidExitFullScreen(_ notification: Notification) {
    fullScreen = false
    strip.leadingInset = 84
    sidebar.headerInset = 84
    applyTabsLayout()
    alignTrafficLights()
  }

  // MARK: Tabs

  @discardableResult
  func openTab(url: String, foreground: Bool, after anchor: Tab? = nil,
               title: String? = nil, deferred: Bool = false,
               how: History.How? = nil, actor: String = "human", group: TabGroup? = nil,
               opener: Tab? = nil) -> Tab {
    let browser = KanBrowser(parent: content, url: url, title: title, deferred: deferred)
    browser.delegate = self  // creation is asynchronous: set before anything commits
    browser.setHidden(true)
    let tab = Tab(browser: browser)
    tab.intent = how.map { ($0, actor) }
    tab.group = group
    tab.reportedGroup = group?.id
    tab.reportedAddress = (browser.url, browser.title)
    tab.opener = opener
    tab.inOpenerRun = opener != nil
    tab.openerVisit = opener?.visit
    // In a group: after its last tab. Otherwise next to the anchor; a tab
    // that lands inside a group's run moves after the group.
    let anchorIndex = anchor.flatMap { a in a.group === group ? tabs.firstIndex { $0 === a } : nil }
      ?? group.flatMap { g in tabs.lastIndex { $0.group === g } }
      ?? anchor.flatMap { a in tabs.firstIndex { $0 === a } }
    let active = activeTab
    tabs.insert(tab, at: anchorIndex.map { $0 + 1 } ?? tabs.count)
    normalizeGroups()
    activeIndex = active.flatMap { a in tabs.firstIndex { $0 === a } } ?? activeIndex
    // A deferred tab is never auto-selected: selecting would load it.
    if foreground || (activeTab == nil && !deferred) {
      select(index: tabs.firstIndex { $0 === tab }!)
    } else {
      syncStrip()
    }
    if !restoring { pluginEvents.tabCreated(tab, opener: opener) }
    return tab
  }

  /// Restoring the session: its tabs were opened before, not created now.
  private var restoring = false

  func select(index: Int) {
    guard tabs.indices.contains(index) else { return }
    // As in Chrome: moving to a tab outside the current family (the
    // opener, its new tabs) ends every opener's run, so later link tabs
    // go right after their opener again.
    let shown = tabs[index], previous = activeTab
    let related = shown === previous || shown.opener === previous || previous?.opener === shown
      || (shown.opener != nil && shown.opener === previous?.opener)
    if !related { for tab in tabs { tab.inOpenerRun = false } }
    tabs[index].group?.collapsed = false  // showing a tab opens its group
    activeTab?.lastActive = Date()
    activeIndex = index
    tabs[index].lastActive = Date()
    for (i, tab) in tabs.enumerated() { tab.browser.setHidden(i != index) }
    syncStrip()
    updateToolbar()
    updatePageStatus()
    updateDevTools()
    if shown !== previous {
      hideActions()
      pluginEvents.tabActivated(shown)
    }
    activeTime.update()
    let tab = tabs[index]
    if tab.browser.url == "about:blank" || tab.browser.url.isEmpty {
      address.focus()
    } else {
      tab.browser.focus()
    }
  }

  /// `remember: false` keeps it out of Reopen Closed Tab.
  func close(tab: Tab, remember: Bool = true) {
    guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
    if tab === activeTab { hideActions() }
    let views = [tab.devtools?.view, tab.browser.view].compactMap { $0 }
    if remember, tab.browser.url != "about:blank" { windows.closed.append(tab.browser.url) }
    tab.devtools?.close()
    tab.devtools = nil
    tab.browser.close()
    tabs.remove(at: index)
    if tabs.isEmpty {
      activeIndex = -1
      syncStrip()
      // The last tab of the last window quits Kan, as it always has.
      windows.all.count > 1 ? dismiss(closing: views) : window?.close()
      return
    }
    if index < activeIndex || activeIndex >= tabs.count { activeIndex -= 1 }
    select(index: max(0, min(activeIndex, tabs.count - 1)))
  }

  /// Close the window with its tabs (they can be reopened, as closed tabs).
  /// The last window quits Kan instead, which keeps its tabs for next time.
  func closeWindow() {
    guard windows.all.count > 1 else { return NSApp.terminate(nil) }
    // DevTools before their page, as when a tab closes.
    let browsers = tabs.flatMap { [$0.devtools].compactMap { $0 } + [$0.browser] }
    windows.closed += tabs.map(\.browser.url).filter { $0 != "about:blank" }
    let views = browsers.compactMap(\.view)
    browsers.forEach { $0.close() }
    tabs = []
    activeIndex = -1
    dismiss(closing: views)
  }

  /// A window with no tabs left goes at once from Windows. CEF finishes
  /// closing a page by taking its view out of the window (DoClose); the
  /// window, which holds those views, is closed only after that: freed
  /// earlier, Chromium crashes.
  private func dismiss(closing views: [NSView] = [], creating: [KanBrowser] = []) {
    let views = views + [sidePanel.browser?.view].compactMap { $0 }
    activeTime.stop()
    microphoneBubble.hide()
    sidePanel.close()
    closeActions()
    devTools.setShown(false)  // DevTools in a separate window go with it
    windows.remove(self)
    window?.orderOut(nil)
    let deadline = Date().addingTimeInterval(3)
    Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { timer in
      let done = views.allSatisfy { $0.superview == nil } && creating.allSatisfy { $0.view != nil || !$0.loaded }
        && self.actionPopups.allSatisfy(\.isGone)
      guard done || Date() > deadline else { return }
      timer.invalidate()
      self.window?.close()  // the timer kept self until now
    }
  }

  // MARK: Tearing off (dragging tabs out of the window)

  /// A tab or group dragged out of the tab area and released at `point` (on
  /// screen): onto another window's tabs, it moves there; elsewhere, into a
  /// new window there, or if it was all this window had, the window moves.
  private func tearOff(_ item: TearOff.Item, at point: NSPoint) {
    let moving: [Tab], newWindow: [String: Any]
    let moveThere: (BrowserWindowController, Int) -> Void
    switch item {
    case .tab(let id):
      (moving, newWindow) = (tabs.filter { $0.id == id }, ["tabs": [id]])
      moveThere = { [unowned self] target, index in
        run("tab.move", ["tab": id, "index": index, "window": target.id])
      }
    case .group(let id):
      (moving, newWindow) = (tabs.filter { $0.group?.id == id }, ["group": id])
      moveThere = { [unowned self] target, index in
        // group.move counts groups and ungrouped tabs, not tabs.
        run("group.move", ["group": id, "index": target.unitIndex(beforeTab: index), "window": target.id])
      }
    }
    guard !moving.isEmpty else { return }
    if let (target, index) = windows.dropTarget(at: point, except: self) {
      moveThere(target, index)
      run("window.show", ["window": target.id])
    } else if moving.count == tabs.count {
      place(at: point)  // nothing would stay behind: the window itself moves
    } else {
      run("window.new", newWindow)
      windows.current?.place(at: point)
    }
  }

  /// Put the window with the pointer (`point`, on screen) over its tabs.
  private func place(at point: NSPoint) {
    window?.setFrameTopLeftPoint(NSPoint(x: point.x - 100, y: point.y + 18))
  }

  /// Where a tab dropped at this screen point would go among this window's
  /// tabs, if over them.
  func dropIndex(atScreen point: NSPoint) -> Int? {
    tabsVertical ? sidebar.dropIndex(atScreen: point) : strip.dropIndex(atScreen: point)
  }

  /// The unit index (ungrouped tabs and groups, as group.move counts them)
  /// of the place before tab `index`.
  private func unitIndex(beforeTab index: Int) -> Int {
    let before = tabs.prefix(index)
    return before.indices.filter { i in
      guard let group = before[i].group else { return true }
      return i == before.startIndex || before[i - 1].group !== group
    }.count
  }

  /// Take tabs out of this window, to show them in another (Windows.move):
  /// their browsers stay as they are. A window left empty closes.
  func detach(_ leaving: [Tab]) {
    let active = activeTab
    let index = activeIndex
    tabs.removeAll { tab in leaving.contains { $0 === tab } }
    guard !tabs.isEmpty else {
      activeIndex = -1
      // A page still being created is made in this window first (didCreate
      // then moves it); the window waits for that.
      return dismiss(creating: leaving.map(\.browser).filter { $0.loaded && $0.view == nil })
    }
    if let active, let kept = tabs.firstIndex(where: { $0 === active }) {
      activeIndex = kept
      syncStrip()
    } else {
      activeIndex = -1
      select(index: min(index, tabs.count - 1))
    }
  }

  /// Show tabs from another window here, after this window's tabs. They
  /// leave their groups unless `keepGroups`; links they open start a new
  /// run. The last of them is shown, except a group joining tabs already
  /// here, which stays as it was (collapsed, say), as in Chrome.
  func attach(_ arriving: [Tab], keepGroups: Bool) {
    for tab in arriving {
      tab.browser.setHidden(true)
      tab.browser.move(toParent: content)
      tab.browser.delegate = self
      if let devtools = tab.devtools {
        devtools.move(toParent: devTools.host)
        devtools.delegate = self
      }
      if !keepGroups { tab.group = nil }
      tab.opener = nil
      tab.inOpenerRun = false
    }
    let joining = keepGroups && !tabs.isEmpty
    rearrange { place(arriving) { rest in rest.count } }
    if !joining, let last = arriving.last, let shown = tabs.firstIndex(where: { $0 === last }) { select(index: shown) }
    // Their DevTools show this window's dock side.
    if arriving.contains(where: { $0.devtools != nil }) { syncFrontendDockSide() }
  }

  func closeAll() {
    activeTime.stop()
    sidePanel.close()
    closeActions()
    for tab in tabs {
      tab.devtools?.close()
      tab.browser.close()
    }
  }

  func tab(id: Int) -> Tab? { tabs.first { $0.id == id } }

  private func syncStrip() {
    let models = tabs.map(\.model), groupModels = groups.map(\.model)
    strip.setTabs(models, groups: groupModels, activeId: activeTab?.id)
    sidebar.setTabs(models, groups: groupModels, activeId: activeTab?.id)
    pluginEvents.groupsChanged()  // first: it sets groupedBy, which the session keeps
    windows.save()
  }

  private func updateToolbar() {
    guard let browser = activeTab?.browser else { return }
    backButton.isEnabled = browser.canGoBack
    forwardButton.isEnabled = browser.canGoForward
    reloadButton.setSymbol(browser.loading ? "xmark" : "arrow.clockwise", label: browser.loading ? "Stop" : "Reload",
                           pointSize: 15)
    address.show(url: browser.url)
    // As in Chrome, the icon stays while the bubble is open, even at 100%.
    address.showZoom(percent: browser.zoomIsDefault && !zoomBubble.isShown ? nil : browser.zoomPercent)
    if zoomBubble.isShown {
      zoomBubble.update(percent: browser.zoomPercent, canZoomIn: browser.canZoom(.in), canZoomOut: browser.canZoom(.out))
    }
    updateMicrophone(browser)
    window?.title = activeTab?.displayTitle ?? "Kan"
    devTools.setWindowTitle(activeTab?.displayTitle ?? "")
  }

  // MARK: Session

  var session: SessionStore.Window {
    let kept = tabs.filter { !$0.browser.url.isEmpty }
    let active = activeTab.flatMap { a in kept.firstIndex { $0 === a } } ?? 0
    let groups = self.groups
    return SessionStore.Window(
      tabs: kept.map { tab in
        SessionStore.Entry(url: tab.browser.url, title: tab.browser.title,
                           group: tab.group.flatMap { g in groups.firstIndex { $0 === g } },
                           groupedBy: tab.groupedBy)
      },
      active: active,
      groups: groups.map { SessionStore.Group(name: $0.name, color: $0.color.rawValue, collapsed: $0.collapsed) },
      frame: window?.frame)
  }

  /// Only the active tab loads; the others start their renderer when first
  /// shown, so a large session opens instantly and uses little memory.
  func restore(_ session: SessionStore.Window) {
    restoring = true
    defer { restoring = false }
    let active = min(max(session.active, 0), session.tabs.count - 1)
    let groups = session.groups.map { saved -> TabGroup in
      let group = TabGroup(name: saved.name, color: GroupColor(rawValue: saved.color) ?? .grey)
      group.collapsed = saved.collapsed
      return group
    }
    for (i, entry) in session.tabs.enumerated() {
      let group = entry.group.flatMap { groups.indices.contains($0) ? groups[$0] : nil }
      openTab(url: entry.url, foreground: false, title: entry.title, deferred: i != active, how: .restore, group: group)
        .groupedBy = entry.groupedBy
    }
    select(index: tabs.count - session.tabs.count + active)
  }

  // MARK: Groups (as in Chrome)

  /// Groups in strip order. A group lives as long as one of its tabs.
  var groups: [TabGroup] {
    var seen = Set<Int>()
    return tabs.compactMap(\.group).filter { seen.insert($0.id).inserted }
  }

  func group(id: Int) -> TabGroup? { groups.first { $0.id == id } }

  private func tabs(in group: TabGroup) -> [Tab] { tabs.filter { $0.group === group } }

  /// Reorder `tabs` and keep groups whole, the visible tab visible.
  private func rearrange(_ change: () -> Void) {
    let active = activeTab
    change()
    normalizeGroups()
    activeIndex = active.flatMap { a in tabs.firstIndex { $0 === a } } ?? activeIndex
    activeTab?.group?.collapsed = false  // the visible tab is never folded away, as in select
    syncStrip()
  }

  /// Put `moving` (in their current order) right before `index` of the
  /// array without them.
  private func place(_ moving: [Tab], at index: (_ rest: [Tab]) -> Int) {
    let rest = tabs.filter { tab in !moving.contains { $0 === tab } }
    let at = min(max(index(rest), 0), rest.count)
    tabs = Array(rest[..<at]) + moving + Array(rest[at...])
  }

  /// A new group of `members` where the first of them is, as Chrome's
  /// Add Tab to New Group. Its color is the next one not in use.
  @discardableResult
  func createGroup(_ members: [Tab], name: String = "", color: GroupColor? = nil) -> TabGroup {
    let group = TabGroup(name: name, color: color ?? GroupColor.next(avoiding: groups.map(\.color)))
    let ordered = tabs.filter { tab in members.contains { $0 === tab } }
    rearrange {
      let first = ordered.first.flatMap { f in tabs.firstIndex { $0 === f } } ?? tabs.count
      let before = tabs[..<first].filter { tab in !ordered.contains { $0 === tab } }.count
      ordered.forEach { $0.group = group }
      place(ordered) { _ in before }
    }
    return group
  }

  /// Move tabs into a group, after its last tab.
  func addTabs(_ members: [Tab], to group: TabGroup) {
    let ordered = tabs.filter { tab in members.contains { $0 === tab } && tab.group !== group }
    rearrange {
      ordered.forEach { $0.group = nil }
      place(ordered) { rest in (rest.lastIndex { $0.group === group } ?? rest.count - 1) + 1 }
      ordered.forEach { $0.group = group }
    }
  }

  /// Take tabs out of their groups; each lands just after its old group.
  func removeFromGroup(_ members: [Tab]) {
    rearrange {
      for tab in members {
        guard let group = tab.group else { continue }
        tab.group = nil
        place([tab]) { rest in (rest.lastIndex { $0.group === group } ?? (rest.count - 1)) + 1 }
      }
    }
  }

  /// Where a moved tab belongs: the group the view decided (a drag knows
  /// where the pointer is), no group, or Chrome's rule from its neighbors.
  enum GroupChoice {
    case auto
    case none
    case group(TabGroup)
  }

  /// Move a tab to `index` among the other tabs (a drag in either layout,
  /// or tab.move). Between two tabs of a group it joins the group; next to
  /// the group it came from it stays; anywhere else it is ungrouped.
  func moveTab(_ tab: Tab, to index: Int, group choice: GroupChoice = .auto) {
    rearrange {
      place([tab]) { _ in index }
      guard let i = tabs.firstIndex(where: { $0 === tab }) else { return }
      let before = i > 0 ? tabs[i - 1].group : nil
      let after = i + 1 < tabs.count ? tabs[i + 1].group : nil
      switch choice {
      case .group(let group): tab.group = group
      case .none: tab.group = nil
      case .auto:
        if let before, before === after { tab.group = before }
        else if let old = tab.group, old === before || old === after { tab.group = old }
        else { tab.group = nil }
      }
      // Told to join a group it is not next to: go to the group's end.
      if let group = tab.group, before !== group, after !== group {
        tab.group = nil
        place([tab]) { rest in (rest.lastIndex { $0.group === group } ?? rest.count - 1) + 1 }
        tab.group = group
      }
    }
  }

  /// Open tabs whose title or address has every word of `query` (all tabs
  /// for an empty query), in strip order: Search Tabs and tab.search.
  func searchTabs(_ query: String) -> [Tab] {
    tabs.filter { tab in
      let url = tab.browser.url == "about:blank" ? "" : tab.browser.url  // a blank tab is "New Tab"
      return Omnibox.tabMatches(query, title: tab.displayTitle, url: url)
    }
  }

  /// Chrome's Search Tabs popover, at the end of the strip or the top of
  /// the sidebar.
  func showTabSearch() {
    tabSearch.show(below: tabsVertical ? sidebar.searchAnchor : strip.searchAnchor)
  }

  /// Units of the strip, for moving groups: each ungrouped tab, each group.
  private func units(of list: [Tab]) -> [[Tab]] {
    var units: [[Tab]] = []
    for tab in list {
      if let group = tab.group, let last = units.last?.last, last.group === group {
        units[units.count - 1].append(tab)
      } else {
        units.append([tab])
      }
    }
    return units
  }

  /// Move a whole group before unit `index` (ungrouped tabs and groups,
  /// counted without this group). A group never lands inside another.
  func moveGroup(_ group: TabGroup, to index: Int) {
    let members = tabs(in: group)
    rearrange {
      place(members) { rest in
        let units = self.units(of: rest)
        guard index < units.count, let first = units[max(index, 0)].first else { return rest.count }
        return rest.firstIndex { $0 === first } ?? rest.count
      }
    }
  }

  func renameGroup(_ group: TabGroup, _ name: String) {
    group.name = name
    syncStrip()
  }

  func setColor(_ group: TabGroup, _ color: GroupColor) {
    group.color = color
    syncStrip()
  }

  /// Collapse or expand. Collapsing the group of the visible tab shows the
  /// nearest tab outside it, or a new tab if there is none, as in Chrome.
  func setCollapsed(_ group: TabGroup, _ collapsed: Bool) {
    group.collapsed = collapsed
    if collapsed, let active = activeTab, active.group === group {
      let index = activeIndex
      let outside = tabs.indices.filter { tabs[$0].group?.collapsed != true }
      if let next = outside.first(where: { $0 > index }) ?? outside.last(where: { $0 < index }) {
        select(index: next)
      } else {
        openTab(url: "about:blank", foreground: true)
      }
    }
    syncStrip()
  }

  /// Dissolve a group; its tabs stay where they are.
  func ungroup(_ group: TabGroup) {
    tabs(in: group).forEach { $0.group = nil }
    syncStrip()
  }

  func closeGroup(_ group: TabGroup) {
    tabs(in: group).forEach { close(tab: $0) }
  }

  /// Chrome's editor for a group, under its chip. A new group from the tab
  /// menu opens it too, so the person can name the group right away.
  func editGroup(_ id: Int, anchor: NSView? = nil) {
    let row = tabsVertical ? sidebar.groupRow(for: id) : strip.chip(for: id)
    guard let group = group(id: id), let chip = anchor ?? row else { return }
    groupEditor.show(group: group.model, colorName: group.color.rawValue, below: chip)
  }

  /// The tab's right-click menu, as Chrome's group items: each runs a command.
  private func tabMenu(for id: Int) -> NSMenu? {
    guard let tab = tab(id: id) else { return nil }
    let menu = NSMenu()
    let item = ClosureMenuItem.init(title:_:)
    menu.addItem(item("Add Tab to New Group") { [weak self] in
      self?.run("group.create", ["tabs": [id]])
      if let group = self?.tab(id: id)?.group { DispatchQueue.main.async { self?.editGroup(group.id) } }
    })
    let others = groups.filter { $0 !== tab.group }
    if !others.isEmpty {
      let submenu = NSMenu()
      for group in others {
        let entry = item(group.name.isEmpty ? "Unnamed group" : group.name) { [weak self] in
          self?.run("group.add", ["group": group.id, "tabs": [id]])
        }
        entry.image = GroupColorDot.image(group.color.color)
        submenu.addItem(entry)
      }
      let parent = NSMenuItem(title: "Add Tab to Group", action: nil, keyEquivalent: "")
      parent.submenu = submenu
      menu.addItem(parent)
    }
    if tab.group != nil {
      menu.addItem(item("Remove from Group") { [weak self] in self?.run("group.remove", ["tabs": [id]]) })
    }
    menu.addItem(.separator())
    menu.addItem(item("Close Tab") { [weak self] in self?.run("tab.close", ["tab": id]) })
    return menu
  }

  /// Keep every group's tabs next to each other: a tab sitting inside
  /// another group's run moves after it, and the parts of a group that got
  /// separated (by a drag) leave it, except the largest.
  private func normalizeGroups() {
    var changed = true
    while changed {
      changed = false
      for i in tabs.indices.dropFirst().dropLast() {
        guard let group = tabs[i - 1].group, tabs[i + 1].group === group, tabs[i].group !== group else { continue }
        let intruder = tabs[i]
        place([intruder]) { rest in (rest.lastIndex { $0.group === group } ?? i) + 1 }
        changed = true
        break
      }
    }
    for group in groups {
      var runs: [[Tab]] = []
      for (i, tab) in tabs.enumerated() where tab.group === group {
        if i > 0, tabs[i - 1].group === group { runs[runs.count - 1].append(tab) } else { runs.append([tab]) }
      }
      guard runs.count > 1, let keep = runs.max(by: { $0.count < $1.count }) else { continue }
      for run in runs where run.first !== keep.first { run.forEach { $0.group = nil } }
    }
  }

  // MARK: Memory (Windows discards under pressure)

  /// A visit belongs to the day it started. Looking again on a later day at
  /// a page a tab kept (left open overnight, restored at launch) starts a
  /// visit of today that continues the old one, so today's time and paths
  /// include it. Returns whether the tab's visit changed.
  func renewVisitIfFromEarlierDay(_ tab: Tab) -> Bool {
    guard let old = tab.visit, let url = tab.visitURL else { return false }
    let today = Int64(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970 * 1000)
    guard tab.visitStart < today,
          let visit = history?.record(url: url, how: .restore, actor: "human", fromVisit: old, openerVisit: nil,
                                      tab: tab.id) else { return false }
    tab.visit = visit
    tab.visitStart = Int64(Date().timeIntervalSince1970 * 1000)
    return true
  }

  /// JavaScript: whether the page plays audible media.
  static let playingMedia = "[...document.querySelectorAll('video, audio')]"
    + ".some(m => !m.paused && !m.ended && !m.muted && m.volume > 0)"

  /// Chrome keeps a tab loaded when discarding would lose something: media
  /// playing, a call (camera or microphone), or a form being filled in. A
  /// page that cannot answer in time is kept too.
  static func canDiscard(_ tab: Tab, _ done: @escaping (Bool) -> Void) {
    guard !tab.browser.capturingMedia else { return done(false) }
    let check = """
      (() => {
        const playing = \(Self.playingMedia);
        const edited = [...document.querySelectorAll('input, textarea, select')].some(e =>
          e.type === 'checkbox' || e.type === 'radio' ? e.checked !== e.defaultChecked
            : e.tagName === 'SELECT' ? [...e.options].some(o => o.selected !== o.defaultSelected)
            : e.type !== 'hidden' && e.value !== e.defaultValue);
        return !playing && !edited;
      })()
      """
    tab.browser.devToolsMethod("Runtime.evaluate",
                               params: "{\"expression\": \(Self.jsonString(check)), \"returnByValue\": true}",
                               timeout: 2) { ok, json in
      let result = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
      done(ok && (result?["result"] as? [String: Any])?["value"] as? Bool == true)
    }
  }

  // MARK: KanBrowserDelegate

  func browserDidChangeState(_ browser: KanBrowser) {
    guard let tab = tabs.first(where: { $0.browser === browser }) else { return }
    // The title is final once loading stops; earlier it may still be the
    // previous page's. Later changes (single-page apps) are picked up too.
    if let url = tab.visitURL, !browser.loading, History.samePage(url, browser.url), !browser.title.isEmpty,
       browser.title != tab.visitTitle, browser.title != browser.url {
      tab.visitTitle = browser.title
      history?.setTitle(browser.title, for: url)
    }
    strip.update(tab.model)
    sidebar.update(tab.model)
    if tab === activeTab { updateToolbar() }
    windows.save()
    pluginEvents.tabUpdated(tab)
  }

  /// Record a visit when a tab's page changes (priv/design/history.md).
  /// Reloads, subframes and repeats of the same URL (a discarded tab coming
  /// back, same-document updates) are not new visits.
  func browser(_ browser: KanBrowser, didNavigateTo url: String, transition: UInt32) {
    guard let tab = tabs.first(where: { $0.browser === browser }) else { return }  // not DevTools
    let intent = tab.intent
    tab.intent = nil
    let core = transition & 0xFF
    let backForward = transition & 0x0100_0000 != 0
    // A page history does not keep (about:, kan://, view-source…): the tab
    // shows no visit, so no time is counted and no link starts here.
    guard History.isRecorded(url) else {
      tab.visit = nil
      tab.visitURL = nil
      activeTime.update()
      return
    }
    guard core != 8, core != 3, core != 4,
          intent != nil || backForward || url != tab.visitURL else { return }
    // A page rewriting its own address right after loading (tracking
    // parameters, history.replaceState) is the same visit.
    if intent == nil, !backForward, let current = tab.visitURL, Date().timeIntervalSince(tab.visitTime) < 2,
       History.samePage(current, url) {
      return
    }
    // A restored tab (relaunch, Reopen Closed Tab) shows a page already
    // visited; as in Chrome, that is not a new visit.
    // Its time and the links followed from it go to the page's latest visit.
    if intent?.how == .restore {
      let latest = history?.latestVisit(url: url)
      tab.visit = latest?.id
      tab.visitStart = latest?.time ?? 0
      tab.visitURL = url
      tab.visitTime = Date()
      activeTime.update()
      return
    }
    let how: History.How
    if let intent {
      how = intent.how
    } else if backForward {
      how = .backForward
    } else {
      how = History.How(transition: Int64(transition)) ?? .link
    }
    // Followed from the page the tab showed: a link, a form, back/forward.
    let fromPage = [.link, .form, .backForward].contains(how) && tab.visitURL != nil
    let visit = history?.record(url: url, how: how,
                                actor: intent?.actor ?? "human", fromVisit: fromPage ? tab.visit : nil,
                                openerVisit: tab.visit == nil ? tab.openerVisit : nil, tab: tab.id)
    tab.visit = visit
    tab.visitStart = Int64(Date().timeIntervalSince1970 * 1000)
    tab.visitURL = url
    tab.visitTitle = ""
    tab.visitTime = Date()
    activeTime.update()
  }

  func browserDidChangePageState(_ browser: KanBrowser) {
    guard let tab = tabs.first(where: { $0.browser === browser }) else { return }
    strip.update(tab.model)
    sidebar.update(tab.model)
    if tab === activeTab { updatePageStatus() }
  }

  func browser(_ browser: KanBrowser, devToolsEvent method: String, params json: String) {
    guard method == "Runtime.bindingCalled",
          let params = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
          params["name"] as? String == "kanDevTools", let payload = params["payload"] as? String else { return }
    devToolsFrontendMessage(from: browser, payload: payload)
  }

  func browser(_ browser: KanBrowser, pluginCall request: String, from plugin: String,
               reply: @escaping (Bool, String) -> Void) {
    pluginCall(request, plugin, reply)
  }

  private func updatePageStatus() {
    let state = activeTab?.browser.pageState ?? .OK
    crashedView.isHidden = state != .crashed
    unresponsiveBar.isHidden = state != .unresponsive
    if state == .crashed { crashedView.show(reason: activeTab?.browser.crashReason) }
  }

  /// End an unresponsive page. Shared by the End Page button and the
  /// page.terminate command, so people and agents take the same path.
  @discardableResult
  func terminatePage(_ tab: Tab) -> Bool { tab.browser.terminateUnresponsive() }

  func waitForPage(_ tab: Tab) { tab.browser.keepWaiting() }

  func browser(_ browser: KanBrowser, didChangeFavicon favicon: NSImage?) {
    guard let tab = tabs.first(where: { $0.browser === browser }) else { return }
    if let favicon { FaviconCache.store(favicon, for: browser.url) }
    strip.update(tab.model)
    sidebar.update(tab.model)
  }

  func browser(_ browser: KanBrowser, wantsNewTabWithURL url: String, foreground: Bool) {
    // A link out of the side panel opens next to the tab the user sees.
    if browser === sidePanel.browser {
      openTab(url: url, foreground: foreground, after: activeTab, how: .link, group: activeTab?.group)
      return
    }
    let opener = tabs.first { $0.browser === browser }
    // As in Chrome: a tab opened in the background goes after the ones its
    // opener already opened (so A, B, C stay in that order); one opened in
    // the foreground goes right next to its opener. A link opened from a
    // tab in a group joins the group.
    var anchor = opener
    if !foreground, let opener, var i = tabs.firstIndex(where: { $0 === opener }) {
      while i + 1 < tabs.count, tabs[i + 1].opener === opener, tabs[i + 1].inOpenerRun { i += 1 }
      anchor = tabs[i]
    }
    openTab(url: url, foreground: foreground, after: anchor, how: .link, group: opener?.group, opener: opener)
  }

  // MARK: Actions (run through Commands)

  @objc private func backClicked() { run("page.back", [:]) }
  @objc private func panelClicked() { run("panel.toggle", [:]) }
  @objc private func forwardClicked() { run("page.forward", [:]) }
  /// The toolbar button is Stop while loading, else Reload.
  @objc private func reloadClicked() { run(activeTab?.browser.loading == true ? "page.stop" : "page.reload", [:]) }

  /// A blank tab with the cursor in the address bar (File > New Tab, or New
  /// Tab in Group).
  @discardableResult
  func newTab(in group: TabGroup? = nil) -> Tab {
    openTab(url: "about:blank", foreground: true, after: activeTab, group: group)
  }

  var canReopenClosedTab: Bool { !windows.closed.isEmpty }

  /// The most recently closed tab, in any window, opened again here.
  @discardableResult
  func reopenClosedTab() -> Tab? {
    guard let url = windows.closed.popLast() else { return nil }
    return openTab(url: url, foreground: true, after: activeTab, how: .restore)
  }

  func focusAddress() { address.focus() }

  /// Show a tab; clicking the tab already shown changes nothing.
  func show(_ tab: Tab) {
    if let index = tabs.firstIndex(where: { $0 === tab }), index != activeIndex { select(index: index) }
  }

  /// Next (1) or previous (-1) tab, wrapping around and skipping tabs in
  /// collapsed groups, as Chrome does.
  func selectTab(offset: Int) {
    guard !tabs.isEmpty else { return }
    var index = activeIndex
    for _ in tabs.indices {
      index = ((index + offset) % tabs.count + tabs.count) % tabs.count
      if tabs[index].group?.collapsed != true { return select(index: index) }
    }
  }

  /// Zoom a tab's page. Chromium keeps zoom per site, so other tabs on the
  /// same host follow. Shared by the menu, the zoom bubble and page.zoom.
  func zoom(_ tab: Tab, _ step: KanZoom) {
    tab.browser.zoom(step)
    guard tab === activeTab else { return }
    showZoomBubble(autoClose: true)
  }

  /// The zoom bubble under the address bar's zoom icon, as Chrome shows after
  /// a zoom change or a click on the icon.
  private func showZoomBubble(autoClose: Bool) {
    guard let browser = activeTab?.browser else { return }
    address.showZoom(percent: browser.zoomPercent)  // the bubble hangs from the icon
    address.layoutSubtreeIfNeeded()
    zoomBubble.show(percent: browser.zoomPercent, canZoomIn: browser.canZoom(.in),
                    canZoomOut: browser.canZoom(.out), relativeTo: address.zoomIcon, autoClose: autoClose)
  }

  // MARK: Microphone

  /// The icon and bubble follow the shown tab. A page asking in a tab behind
  /// waits until that tab is shown; leaving the tab answers nothing.
  private func updateMicrophone(_ browser: KanBrowser) {
    let request = browser.microphoneRequest, permission = browser.microphonePermission
    microphoneBubble.keep(request: request, site: browser.microphoneSite)
    address.showMicrophone(request == nil && permission == .ask ? nil : permission)
    guard let request, window?.isVisible == true else { return }
    address.layoutSubtreeIfNeeded()
    microphoneBubble.ask(site: request, relativeTo: address.microphoneIcon)
  }

  private func showMicrophoneBubble() {
    guard let browser = activeTab?.browser else { return }
    // Still asking: bring the question back if it is gone.
    guard browser.microphoneRequest == nil else { return updateMicrophone(browser) }
    guard let site = browser.microphoneSite else { return }
    microphoneBubble.change(site: site, permission: browser.microphonePermission, relativeTo: address.microphoneIcon)
  }

  /// Tabs only: the side panel and DevTools have this delegate too.
  func browserMayUseMicrophone(_ browser: KanBrowser) -> Bool {
    tabs.contains { $0.browser === browser }
  }

  /// A download started from this window: the bubble shows it.
  func showDownload(_ entry: Downloads.Entry) {
    downloadBubble.show(entry, relativeTo: panelButton)
  }

  func updateDownload(_ entry: Downloads.Entry) { downloadBubble.update(entry) }

  /// Web pages and files have source to show; blank and view-source tabs do not.
  static func canViewSource(_ tab: Tab) -> Bool { History.isRecorded(tab.browser.url) }

  /// View Source (Opt+Cmd+U): the page's source in a new tab, as in Chrome.
  func viewSource(of tab: Tab) -> Tab? {
    guard BrowserWindowController.canViewSource(tab) else { return nil }
    return openTab(url: "view-source:" + tab.browser.url, foreground: true, after: tab)
  }

  /// Inspect Elements (Opt+Cmd+C): DevTools on Elements with the element
  /// picker toggled, as in Chrome.
  func inspectElements(in tab: Tab) {
    runInDevTools(tab, """
      async UI => {
        await UI.ViewManager.ViewManager.instance().showView('elements');
        await UI.ActionRegistry.ActionRegistry.instance().getAction('elements.toggle-element-search').execute();
      }
      """)
  }

  /// JavaScript Console (Opt+Cmd+J): DevTools on the Console panel.
  func showConsole(in tab: Tab) {
    runInDevTools(tab, "UI => UI.ViewManager.ViewManager.instance().showView('console')")
  }

  /// Open or close a tab's DevTools. Shared by Cmd+Opt+I, the DevTools window's
  /// close button and the devtools command.
  ///
  /// CEF's own DevTools cannot be embedded (DevTools browsers do not support
  /// Alloy style, which embedding requires), so Kan loads the DevTools frontend
  /// served by its CDP port in a regular browser and points it at the tab's
  /// target, the way remote debugging works.
  func setDevTools(_ tab: Tab, open: Bool, then action: String? = nil) {
    guard open else {
      tab.devtools?.close()
      tab.devtools = nil
      updateDevTools()
      return
    }
    guard tab.devtools == nil, !tab.devtoolsPending else { return }
    tab.setDevtoolsPending(true)
    tab.browser.devToolsMethod("Target.getTargetInfo", params: nil, timeout: 10) { [weak self, weak tab] ok, json in
      guard let self, let tab else { return }
      tab.setDevtoolsPending(false)
      guard ok, self.tabs.contains(where: { $0 === tab }),
            let info = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
            let id = (info["targetInfo"] as? [String: Any])?["targetId"] as? String else { return }
      let port = Int(cdpPort)
      let url = "http://127.0.0.1:\(port)/devtools/devtools_app.html?ws=127.0.0.1:\(port)/devtools/page/\(id)&can_dock=true"
      // Start blank so the setup below is in place before the frontend's
      // first script runs, then load the frontend.
      let devtools = KanBrowser(parent: self.devTools.host, url: "about:blank")
      devtools.delegate = self
      tab.devtools = devtools
      self.updateDevTools()
      // Bindings and new-document scripts take effect only with the Page
      // and Runtime domains enabled in this session.
      devtools.devToolsMethod("Page.enable", params: nil, timeout: 10) { _, _ in }
      devtools.devToolsMethod("Runtime.enable", params: nil, timeout: 10) { _, _ in }
      devtools.devToolsMethod("Runtime.addBinding", params: "{\"name\": \"kanDevTools\"}", timeout: 10) { _, _ in }
      let script = Self.devToolsFrontendSetup(side: self.devTools.side, action: action)
      devtools.devToolsMethod("Page.addScriptToEvaluateOnNewDocument",
                              params: "{\"source\": \(Self.jsonString(script))}", timeout: 10) { [weak devtools] _, _ in
        devtools?.loadURL(url)
      }
    }
  }

  /// Runs in the DevTools frontend before its own scripts.
  ///
  /// Loaded from the CDP port, the frontend runs in "hosted mode": its host
  /// object (InspectorFrontendHost, which Chrome implements natively) is a
  /// stub. `can_dock=true` in the URL turns on the Dock side controls in its
  /// menu, which call the host's setIsDocked; the script wraps that and
  /// closeWindow (the toolbar's close button) to report to Kan through the
  /// `kanDevTools` CDP binding, so DevTools' own controls move Kan's dock.
  ///
  /// It also seeds the frontend's dock side setting with Kan's.
  /// Open the tab's DevTools if needed, then run `action` (a JS function of
  /// the frontend's UI module) once the frontend is ready.
  func runInDevTools(_ tab: Tab, _ action: String) {
    if let devtools = tab.devtools {
      let expression = "(\(Self.devToolsRun))(\(action))"
      devtools.devToolsMethod("Runtime.evaluate", params: "{\"expression\": \(Self.jsonString(expression))}",
                              timeout: 10) { _, _ in }
      devtools.focus()
    } else {
      setDevTools(tab, open: true, then: action)
    }
  }

  /// Calls `f(UI)` once the frontend's main view exists, retrying while its
  /// panels are still registering (up to 10 s).
  private static let devToolsRun = """
    async f => {
      for (let i = 0; i < 100; i++) {
        try {
          const UI = await import('/devtools/ui/legacy/legacy.js');
          if (UI.InspectorView.InspectorView.maybeGetInspectorViewInstance()) return await f(UI);
        } catch (e) {}
        await new Promise(r => setTimeout(r, 100));
      }
    }
    """

  private static func devToolsFrontendSetup(side: DevToolsDock.Side, action: String?) -> String {
    """
    (() => {
      // Seed (and run the action DevTools was opened for) on the first load
      // only: a reload of this frontend keeps whatever was chosen since.
      if (!sessionStorage.getItem('kanSeeded')) {
        sessionStorage.setItem('kanSeeded', '1');
        localStorage.setItem('currentDockState', JSON.stringify('\(side.frontendName)'));
        \(action.map { "(\(devToolsRun))(\($0));" } ?? "")
      }
      // Docked, Chrome gives DevTools the whole tab area and the frontend
      // leaves a hole where Chrome places the page (AdvancedApp's root split).
      // Kan places the page beside DevTools itself, so DevTools always fills
      // its own view, as it does undocked. Undocking would also open a
      // device-mode toolbox window, which Kan does not use.
      import('/devtools/panels/emulation/emulation.js').then(() => {
        const App = globalThis.Emulation.AdvancedApp.prototype;
        App.updateForDocked = App.updateForUndocked;
        App.openToolboxWindow = () => {};
        try {
          const app = globalThis.Emulation.AdvancedApp.instance();
          if (app.rootSplitWidget) app.updateForUndocked();
        } catch (e) {}  // not created yet; the patched methods apply when it is
      });
      const send = message => globalThis.kanDevTools && globalThis.kanDevTools(JSON.stringify(message));
      let host;
      Object.defineProperty(globalThis, 'InspectorFrontendHost', {
        configurable: true,
        get: () => host,
        set: value => {
          host = value;
          if (!value) return;
          value.setIsDocked = (docked, done) => {
            send({dock: JSON.parse(localStorage.getItem('currentDockState') || '"right"')});
            setTimeout(done, 0);
          };
          value.closeWindow = () => send({close: true});
        },
      });
    })();
    """
  }

  /// Messages from a DevTools frontend (see devToolsFrontendSetup).
  func devToolsFrontendMessage(from browser: KanBrowser, payload: String) {
    guard let tab = tabs.first(where: { $0.devtools === browser }),
          let message = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { return }
    if message["close"] as? Bool == true {
      setDevTools(tab, open: false)
    } else if let name = message["dock"] as? String, let side = DevToolsDock.Side(frontendName: name) {
      setDevToolsSide(side)
    }
  }

  /// Tell every open frontend the current side, so its Dock side controls
  /// show it. A frontend already on that side does nothing.
  private func syncFrontendDockSide() {
    let expression = """
      import('/devtools/ui/legacy/legacy.js')
        .then(UI => UI.DockController.DockController.instance().setDockSide('\(devTools.side.frontendName)'))
      """
    for tab in tabs {
      tab.devtools?.devToolsMethod("Runtime.evaluate", params: "{\"expression\": \(Self.jsonString(expression))}",
                                   timeout: 10) { _, _ in }
    }
  }

  var devToolsSide: DevToolsDock.Side { devTools.side }

  func setDevToolsSide(_ side: DevToolsDock.Side) {
    guard side != devTools.side else { return }
    devTools.setSide(side)
    updateDevTools()
    syncFrontendDockSide()
  }

  static func jsonString(_ text: String) -> String {
    let data = try? JSONSerialization.data(withJSONObject: [text], options: [])
    return data.flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
  }

  /// Show the active tab's DevTools (if any) and hide the others'.
  private func updateDevTools() {
    for tab in tabs { tab.devtools?.setHidden(tab !== activeTab) }
    devTools.setShown(activeTab?.devtools != nil)
  }
}

extension Array {
  subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
