import AppKit

/// Kan's browser windows. Each has its own tabs and groups; tab and group ids
/// are unique across all of them, so a tab or group is found without saying
/// where it is. The session, closed tabs and memory pressure are Kan's, not
/// a window's.
final class Windows {
  /// The one used last first.
  private(set) var all: [BrowserWindowController] = []
  /// The window commands act on when they do not name one: the one the
  /// person used last.
  var current: BrowserWindowController? { all.first }
  /// kan.db history; nil if the database could not be opened.
  var history: History?
  /// Connects a new window to the commands (set by AppDelegate).
  var configure: (BrowserWindowController) -> Void = { _ in }
  /// Closed tabs' addresses, for Reopen Closed Tab in any window.
  var closed: [String] = []
  /// This run's downloads, from every window.
  lazy var downloads = Downloads(windows: self)

  /// A new window with no tabs, after the others in `all`.
  func make(frame: NSRect? = nil) -> BrowserWindowController {
    let window = BrowserWindowController(windows: self, frame: frame, cascadingFrom: current?.window)
    window.history = history
    configure(window)
    all.append(window)
    return window
  }

  /// The person (or a command) turned to this window.
  func use(_ window: BrowserWindowController) {
    guard let index = all.firstIndex(where: { $0 === window }), index > 0 else { return }
    let previous = all.first
    all.remove(at: index)
    all.insert(window, at: 0)
    previous?.hideActions()
    previous?.activeTime.update()  // only the current window's page is looked at
    window.activeTime.update()
  }

  /// A window that closed.
  func remove(_ window: BrowserWindowController) {
    all.removeAll { $0 === window }
    current?.activeTime.update()
    save()
  }

  func window(id: Int) -> BrowserWindowController? { all.first { $0.id == id } }

  func tab(id: Int) -> Tab? { all.lazy.compactMap { $0.tab(id: id) }.first }

  /// The window showing the tab.
  func owner(of tab: Tab) -> BrowserWindowController? { all.first { $0.tabs.contains { $0 === tab } } }

  func group(id: Int) -> (group: TabGroup, window: BrowserWindowController)? {
    all.lazy.compactMap { window in window.group(id: id).map { ($0, window) } }.first
  }

  /// Show tabs in `target` as they are: no reload, DevTools and history
  /// kept. Each leaves its group, as a tab dragged to another window does
  /// in Chrome, unless `keepGroups` (a whole group moving with its tabs).
  /// A window left without tabs closes.
  func move(_ tabs: [Tab], to target: BrowserWindowController, keepGroups: Bool = false) {
    let moving = tabs.filter { owner(of: $0) !== target }
    guard !moving.isEmpty else { return }
    for source in all where source !== target {
      let leaving = source.tabs.filter { tab in moving.contains { $0 === tab } }
      if !leaving.isEmpty { source.detach(leaving) }
    }
    target.attach(moving, keepGroups: keepGroups)
  }

  /// Where a tab or group dragged out of `source` lands at this screen
  /// point: another window's tabs under it, front to back as the person
  /// sees them on this Space, with the index among its tabs; nil when the
  /// topmost Kan window there is `source` or its page, or there is none.
  func dropTarget(at point: NSPoint, except source: BrowserWindowController)
    -> (window: BrowserWindowController, index: Int)? {
    let front = NSApp.orderedWindows.lazy
      .filter { $0.isVisible && $0.isOnActiveSpace && !$0.isMiniaturized && $0.frame.contains(point) }
      .compactMap { window in self.all.first { $0.window === window } }
      .first
    guard let front, front !== source, let index = front.dropIndex(atScreen: point) else { return nil }
    return (front, index)
  }

  // MARK: Settings every window shares

  func setTabsVertical(_ on: Bool) { all.forEach { $0.setTabsVertical(on) } }
  func setTabsCollapsed(_ on: Bool) { all.forEach { $0.setTabsCollapsed(on) } }
  func setSidebarWidth(_ width: CGFloat) { all.forEach { $0.setSidebarWidth(width) } }

  // MARK: Session

  var session: SessionStore.Session {
    SessionStore.Session(windows: all.map(\.session).filter { !$0.tabs.isEmpty })
  }

  func save() { SessionStore.save(session) }

  /// The saved windows, the one used last in front.
  func restore(_ session: SessionStore.Session) {
    for saved in session.windows { make(frame: saved.frame).restore(saved) }
  }

  // MARK: Memory

  private var memoryPressure: DispatchSourceMemoryPressure?
  private var relievingPressure = false

  /// Free background tabs' renderers only when macOS reports critical memory
  /// pressure, as Chrome does: one tab at a time, least recently used first
  /// across all windows, until the pressure is gone. Otherwise tabs stay
  /// loaded.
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
    var candidates = all.flatMap { window in
      window.tabs.filter { $0 !== window.activeTab && $0.browser.loaded && $0.devtools == nil }
    }.sorted { $0.lastActive < $1.lastActive }
    func tryNext() {
      guard !candidates.isEmpty else { return done(nil) }
      let tab = candidates.removeFirst()
      BrowserWindowController.canDiscard(tab) { [weak self] ok in
        guard let self else { return }
        if ok, let window = self.owner(of: tab), tab !== window.activeTab, tab.browser.discard() {
          done(tab)
        } else {
          tryNext()
        }
      }
    }
    tryNext()
  }
}
