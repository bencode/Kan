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
  /// For a tab opened from another tab: the opener's visit at that moment.
  var openerVisit: Int64?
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
                 loading: browser.loading && browser.url != "about:blank", state: browser.pageState)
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

/// The browser window: tab strip in the title bar, toolbar, and the page area.
/// Each tab is a CEF browser view stacked inside `content`; only the active one
/// is visible. The agent panel is not part of the first phase.
final class BrowserWindowController: NSWindowController, NSWindowDelegate, KanBrowserDelegate {
  private(set) var tabs: [Tab] = []
  private(set) var activeIndex = -1
  var activeTab: Tab? { tabs.indices.contains(activeIndex) ? tabs[activeIndex] : nil }
  private var closedURLs: [String] = []

  private let strip = TabStripView()
  private let toolbar = FillView()
  private let content = NSView()
  private let devTools = DevToolsDock()
  private lazy var backButton = IconButton(symbol: "chevron.left", label: "Back", target: self, action: #selector(goBack(_:)))
  private lazy var forwardButton = IconButton(symbol: "chevron.right", label: "Forward", target: self, action: #selector(goForward(_:)))
  private lazy var reloadButton = IconButton(symbol: "arrow.clockwise", label: "Reload", target: self, action: #selector(reloadOrStop(_:)))
  private let address = AddressBar()
  private let zoomBubble = ZoomBubble()
  /// kan.db history; nil if the database could not be opened.
  var history: History?
  private let crashedView = CrashedView()
  private let unresponsiveBar = UnresponsiveBar()

  init() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.backgroundColor = Theme.chrome
    window.title = "Kan"
    window.minSize = NSSize(width: 560, height: 360)
    window.setFrameAutosaveName("KanMainWindow" + KanRPC.instanceTag)
    super.init(window: window)
    window.delegate = self
    buildLayout(in: window.contentView!)
    if window.frame.origin == .zero { window.center() }
    alignTrafficLights()
  }

  required init?(coder: NSCoder) { fatalError() }

  // MARK: Layout

  private func buildLayout(in root: NSView) {
    strip.onSelect = { [weak self] id in self?.select(id: id) }
    strip.onClose = { [weak self] id in if let tab = self?.tab(id: id) { self?.close(tab: tab) } }
    strip.onMove = { [weak self] id, index in self?.move(id: id, to: index) }
    strip.onNewTab = { [weak self] in self?.newTab(nil) }

    toolbar.fill = Theme.page
    let line = FillView()
    line.fill = Theme.line

    address.onSubmit = { [weak self] text in self?.navigate(text) }
    address.onCancel = { [weak self] in self?.activeTab?.browser.focus() }
    address.onZoomIcon = { [weak self] in self?.showZoomBubble(autoClose: false) }
    zoomBubble.onZoom = { [weak self] step in
      guard let self, let tab = self.activeTab else { return }
      self.zoom(tab, step)
    }
    zoomBubble.onClose = { [weak self] in self?.updateToolbar() }

    crashedView.onReload = { [weak self] in self?.activeTab?.browser.reload() }
    unresponsiveBar.onWait = { [weak self] in if let tab = self?.activeTab { self?.waitForPage(tab) } }
    unresponsiveBar.onEnd = { [weak self] in if let tab = self?.activeTab { _ = self?.terminatePage(tab) } }
    crashedView.isHidden = true
    unresponsiveBar.isHidden = true

    let buttons = NSStackView(views: [backButton, forwardButton, reloadButton])
    buttons.spacing = 2
    for view in [strip, toolbar, line, content, buttons, address, crashedView, unresponsiveBar] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
    }
    root.addSubview(strip)
    root.addSubview(toolbar)
    root.addSubview(line)
    root.addSubview(content)
    // Page status overlays sit above the CEF views and follow the active tab.
    root.addSubview(crashedView)
    root.addSubview(unresponsiveBar)
    toolbar.addSubview(buttons)
    toolbar.addSubview(address)

    NSLayoutConstraint.activate([
      strip.topAnchor.constraint(equalTo: root.topAnchor),
      strip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      strip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      strip.heightAnchor.constraint(equalToConstant: TabStripView.height),

      toolbar.topAnchor.constraint(equalTo: strip.bottomAnchor),
      toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      toolbar.heightAnchor.constraint(equalToConstant: 42),

      buttons.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 10),
      buttons.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
      address.leadingAnchor.constraint(equalTo: buttons.trailingAnchor, constant: 8),
      address.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -12),
      address.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
      address.heightAnchor.constraint(equalToConstant: 30),

      line.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
      line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      line.heightAnchor.constraint(equalToConstant: 1),

      content.topAnchor.constraint(equalTo: line.bottomAnchor),

      crashedView.topAnchor.constraint(equalTo: content.topAnchor),
      crashedView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      crashedView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      crashedView.bottomAnchor.constraint(equalTo: content.bottomAnchor),

      unresponsiveBar.topAnchor.constraint(equalTo: content.topAnchor),
      unresponsiveBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      unresponsiveBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      unresponsiveBar.heightAnchor.constraint(equalToConstant: UnresponsiveBar.height),
    ])
    devTools.install(page: content, in: root, below: line.bottomAnchor)
    devTools.onWindowClosed = { [weak self] in
      if let tab = self?.activeTab { self?.setDevTools(tab, open: false) }
    }
    root.layoutSubtreeIfNeeded()
  }

  /// Center the traffic lights on the tab row. AppKit re-lays out the title
  /// bar on resize and fullscreen changes, so this runs again from those hooks.
  private func alignTrafficLights() {
    guard let window else { return }
    let targetCenterFromTop: CGFloat = TabStripView.height - 15  // middle of a 30pt tab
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
    devTools.containerDidResize()
  }
  func windowDidBecomeKey(_ notification: Notification) { alignTrafficLights() }
  func windowDidResignKey(_ notification: Notification) { alignTrafficLights() }
  func windowWillEnterFullScreen(_ notification: Notification) { strip.leadingInset = 10 }
  func windowDidExitFullScreen(_ notification: Notification) {
    strip.leadingInset = 84
    alignTrafficLights()
  }

  // MARK: Tabs

  @discardableResult
  func openTab(url: String, foreground: Bool, after anchor: Tab? = nil,
               title: String? = nil, deferred: Bool = false,
               how: History.How? = nil, actor: String = "human") -> Tab {
    let browser = KanBrowser(parent: content, url: url, title: title, deferred: deferred)
    browser.delegate = self  // creation is asynchronous: set before anything commits
    browser.setHidden(true)
    let tab = Tab(browser: browser)
    tab.intent = how.map { ($0, actor) }
    let insertAt = anchor.flatMap { a in tabs.firstIndex { $0 === a } }.map { $0 + 1 } ?? tabs.count
    tabs.insert(tab, at: insertAt)
    if activeIndex >= insertAt { activeIndex += 1 }
    // A deferred tab is never auto-selected: selecting would load it.
    if foreground || (activeTab == nil && !deferred) {
      select(index: insertAt)
    } else {
      syncStrip()
    }
    return tab
  }

  func select(index: Int) {
    guard tabs.indices.contains(index) else { return }
    activeTab?.lastActive = Date()
    activeIndex = index
    tabs[index].lastActive = Date()
    for (i, tab) in tabs.enumerated() { tab.browser.setHidden(i != index) }
    syncStrip()
    updateToolbar()
    updatePageStatus()
    updateDevTools()
    let tab = tabs[index]
    if tab.browser.url == "about:blank" || tab.browser.url.isEmpty {
      address.focus()
    } else {
      tab.browser.focus()
    }
  }

  func select(id: Int) {
    if let index = tabs.firstIndex(where: { $0.id == id }), index != activeIndex { select(index: index) }
  }

  func close(tab: Tab) {
    guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
    if tab.browser.url != "about:blank" { closedURLs.append(tab.browser.url) }
    tab.devtools?.close()
    tab.devtools = nil
    tab.browser.close()
    tabs.remove(at: index)
    if tabs.isEmpty {
      activeIndex = -1
      syncStrip()
      saveSession()
      window?.close()
      return
    }
    if index < activeIndex || activeIndex >= tabs.count { activeIndex -= 1 }
    select(index: max(0, min(activeIndex, tabs.count - 1)))
  }

  func closeAll() {
    for tab in tabs {
      tab.devtools?.close()
      tab.browser.close()
    }
  }

  func tab(id: Int) -> Tab? { tabs.first { $0.id == id } }

  private func move(id: Int, to index: Int) {
    guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
    let active = activeTab
    let tab = tabs.remove(at: from)
    tabs.insert(tab, at: index)
    activeIndex = active.flatMap { a in tabs.firstIndex { $0 === a } } ?? activeIndex
    saveSession()
  }

  private func syncStrip() {
    strip.setTabs(tabs.map(\.model), activeId: activeTab?.id)
    saveSession()
  }

  private func updateToolbar() {
    guard let browser = activeTab?.browser else { return }
    backButton.isEnabled = browser.canGoBack
    forwardButton.isEnabled = browser.canGoForward
    reloadButton.setSymbol(browser.loading ? "xmark" : "arrow.clockwise", label: browser.loading ? "Stop" : "Reload")
    address.show(url: browser.url)
    // As in Chrome, the icon stays while the bubble is open, even at 100%.
    address.showZoom(percent: browser.zoomIsDefault && !zoomBubble.isShown ? nil : browser.zoomPercent)
    if zoomBubble.isShown {
      zoomBubble.update(percent: browser.zoomPercent, canZoomIn: browser.canZoom(.in), canZoomOut: browser.canZoom(.out))
    }
    window?.title = activeTab?.displayTitle ?? "Kan"
    devTools.setWindowTitle(activeTab?.displayTitle ?? "")
  }

  // MARK: Session

  var session: SessionStore.Session {
    let kept = tabs.filter { !$0.browser.url.isEmpty }
    let active = activeTab.flatMap { a in kept.firstIndex { $0 === a } } ?? 0
    return SessionStore.Session(urls: kept.map(\.browser.url), titles: kept.map(\.browser.title),
                                active: active)
  }

  private func saveSession() { SessionStore.save(session) }

  /// Only the active tab loads; the others start their renderer when first
  /// shown, so a large session opens instantly and uses little memory.
  func restore(_ session: SessionStore.Session) {
    let active = min(max(session.active, 0), session.urls.count - 1)
    for (i, url) in session.urls.enumerated() {
      let title = i < session.titles.count ? session.titles[i] : nil
      openTab(url: url, foreground: false, title: title, deferred: i != active, how: .restore)
    }
    select(index: tabs.count - session.urls.count + active)
  }

  // MARK: Memory

  private var memoryPressure: DispatchSourceMemoryPressure?
  private var relievingPressure = false

  /// Free background tabs' renderers only when macOS reports critical memory
  /// pressure, as Chrome does: one tab at a time, least recently used first,
  /// until the pressure is gone. Otherwise tabs stay loaded.
  func startDiscarding() {
    let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
    source.setEventHandler { [weak self, weak source] in
      guard let self, let event = source?.data else { return }
      let started = !self.relievingPressure && event.contains(.critical)
      self.relievingPressure = event.contains(.critical)
      if started { self.discardNextTab() }  // one chain at a time
    }
    source.resume()
    memoryPressure = source
  }

  /// While the pressure lasts, discard a tab every few seconds.
  private func discardNextTab() {
    guard relievingPressure else { return }
    discardOne { [weak self] tab in
      guard tab != nil else { return }  // nothing left to discard
      DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.discardNextTab() }
    }
  }

  /// Discard the least recently used background tab that can go (Chrome's
  /// urgent discard, also on chrome://discards). Calls back with the tab, or
  /// nil if every tab must stay.
  func discardOne(_ done: @escaping (Tab?) -> Void) {
    // A tab with DevTools open is being debugged; discarding would cut it off.
    var candidates = tabs.filter { $0 !== activeTab && $0.browser.loaded && $0.devtools == nil }
      .sorted { $0.lastActive < $1.lastActive }
    func tryNext() {
      guard !candidates.isEmpty else { return done(nil) }
      let tab = candidates.removeFirst()
      canDiscard(tab) { [weak self] ok in
        guard let self else { return }
        if ok, self.tabs.contains(where: { $0 === tab }), tab !== self.activeTab, tab.browser.discard() {
          done(tab)
        } else {
          tryNext()
        }
      }
    }
    tryNext()
  }

  /// Chrome keeps a tab loaded when discarding would lose something: media
  /// playing, a call (camera or microphone), or a form being filled in. A
  /// page that cannot answer in time is kept too.
  private func canDiscard(_ tab: Tab, _ done: @escaping (Bool) -> Void) {
    guard !tab.browser.capturingMedia else { return done(false) }
    let check = """
      (() => {
        const playing = [...document.querySelectorAll('video, audio')]
          .some(m => !m.paused && !m.ended && !m.muted && m.volume > 0);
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
    if tab === activeTab { updateToolbar() }
    saveSession()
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
    guard History.isRecorded(url), core != 8, core != 3, core != 4,
          intent != nil || backForward || url != tab.visitURL else { return }
    // A page rewriting its own address right after loading (tracking
    // parameters, history.replaceState) is the same visit.
    if intent == nil, !backForward, let current = tab.visitURL, Date().timeIntervalSince(tab.visitTime) < 2,
       History.samePage(current, url) {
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
    tab.visitURL = url
    tab.visitTitle = ""
    tab.visitTime = Date()
  }

  func browserDidChangePageState(_ browser: KanBrowser) {
    guard let tab = tabs.first(where: { $0.browser === browser }) else { return }
    strip.update(tab.model)
    if tab === activeTab { updatePageStatus() }
  }

  func browser(_ browser: KanBrowser, devToolsEvent method: String, params json: String) {
    guard method == "Runtime.bindingCalled",
          let params = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
          params["name"] as? String == "kanDevTools", let payload = params["payload"] as? String else { return }
    devToolsFrontendMessage(from: browser, payload: payload)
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
  }

  func browser(_ browser: KanBrowser, wantsNewTabWithURL url: String, foreground: Bool) {
    let opener = tabs.first { $0.browser === browser }
    let tab = openTab(url: url, foreground: foreground, after: opener, how: .link)
    tab.openerVisit = opener?.visit
  }

  // MARK: Actions

  private func navigate(_ text: String) {
    let url = AddressInput.resolve(text)
    let how: History.How = History.searchTerms(in: url) != nil && !text.contains("://") ? .search : .typed
    if let tab = activeTab {
      tab.intent = (how, "human")
      tab.browser.loadURL(url)
      tab.browser.focus()
    } else {
      openTab(url: url, foreground: true, how: how)
    }
  }

  @objc func newTab(_ sender: Any?) {
    openTab(url: "about:blank", foreground: true, after: activeTab)
  }

  @objc func reopenClosedTab(_ sender: Any?) {
    guard let url = closedURLs.popLast() else { return }
    openTab(url: url, foreground: true, after: activeTab, how: .restore)
  }

  @objc func focusAddress(_ sender: Any?) { address.focus() }

  @objc func closeTab(_ sender: Any?) {
    if let tab = activeTab { close(tab: tab) }
  }

  /// The toolbar button: Stop while loading, else Reload.
  @objc func reloadOrStop(_ sender: Any?) {
    guard let browser = activeTab?.browser else { return }
    browser.loading ? browser.stop() : browser.reload()
  }

  @objc func reload(_ sender: Any?) { activeTab?.browser.reload() }
  @objc func forceReload(_ sender: Any?) { activeTab?.browser.reloadIgnoringCache() }
  @objc func stopLoading(_ sender: Any?) { activeTab?.browser.stop() }

  @objc func zoomIn(_ sender: Any?) { activeTab.map { zoom($0, .in) } }
  @objc func zoomOut(_ sender: Any?) { activeTab.map { zoom($0, .out) } }
  @objc func actualSize(_ sender: Any?) { activeTab.map { zoom($0, .reset) } }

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

  /// View Source (Opt+Cmd+U): the page's source in a new tab, as in Chrome.
  @objc func viewSource(_ sender: Any?) {
    guard let tab = activeTab, case let url = tab.browser.url, !url.isEmpty, !url.hasPrefix("view-source:") else { return }
    openTab(url: "view-source:" + url, foreground: true, after: tab)
  }

  /// Inspect Elements (Opt+Cmd+C): DevTools on Elements with the element
  /// picker toggled, as in Chrome.
  @objc func inspectElements(_ sender: Any?) {
    guard let tab = activeTab else { return }
    runInDevTools(tab, """
      async UI => {
        await UI.ViewManager.ViewManager.instance().showView('elements');
        await UI.ActionRegistry.ActionRegistry.instance().getAction('elements.toggle-element-search').execute();
      }
      """)
  }

  /// JavaScript Console (Opt+Cmd+J): DevTools on the Console panel.
  @objc func showJavaScriptConsole(_ sender: Any?) {
    guard let tab = activeTab else { return }
    runInDevTools(tab, "UI => UI.ViewManager.ViewManager.instance().showView('console')")
  }

  @objc func goBack(_ sender: Any?) { activeTab?.browser.goBack() }
  @objc func goForward(_ sender: Any?) { activeTab?.browser.goForward() }
  @objc func toggleDevTools(_ sender: Any?) {
    guard let tab = activeTab else { return }
    setDevTools(tab, open: tab.devtools == nil)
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

  private static func jsonString(_ text: String) -> String {
    let data = try? JSONSerialization.data(withJSONObject: [text], options: [])
    return data.flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
  }

  /// Show the active tab's DevTools (if any) and hide the others'.
  private func updateDevTools() {
    for tab in tabs { tab.devtools?.setHidden(tab !== activeTab) }
    devTools.setShown(activeTab?.devtools != nil)
  }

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
}

extension BrowserWindowController: NSMenuItemValidation {
  /// Greyed out when they would do nothing, as in Chrome.
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(stopLoading(_:)): return activeTab?.browser.loading == true
    case #selector(viewSource(_:)): return !(activeTab?.browser.url.isEmpty ?? true)
    case #selector(zoomIn(_:)): return activeTab?.browser.canZoom(.in) == true
    case #selector(zoomOut(_:)): return activeTab?.browser.canZoom(.out) == true
    case #selector(actualSize(_:)): return activeTab.map { !$0.browser.zoomIsDefault } ?? false
    default: return true
    }
  }
}

extension Array {
  subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
