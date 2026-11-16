import AppKit
import CEFBridge
import IOKit

/// Time the person really looks at pages, added to each visit's `active_ms`.
///
/// Chrome's history keeps how long a page was open, background tabs
/// included. Kan counts the time a visit is the page in front of the person:
/// Kan is the active app, its window is on screen, the screen is not locked
/// or asleep, the visit is the visible tab's, and the person is present:
/// some input in the last minute, or media playing (a video watched without
/// touching anything), or a call.
///
/// Time is credited when what is looked at changes, and every minute while
/// it does not, so a crash loses at most a minute. Credit for an idle person
/// ends a minute after their last input.
final class ActiveTime {
  /// How long after the last input the person still counts as present.
  static let grace: TimeInterval = 60
  /// Credit at least this often while the same visit is looked at.
  static let flushInterval: TimeInterval = 60

  private unowned let window: BrowserWindowController
  /// The visit being timed, and since when.
  private var counting: (visit: Int64, tab: Int, since: Date)?
  private var locked = false
  private var asleep = false
  /// Whether the visible tab was playing media when last asked (asked only
  /// while input is idle).
  private var playing: (tab: Int, yes: Bool)?
  /// When an idle person was last seen present through media or a call, so
  /// their time counts up to then when it stops.
  private var mediaSeen: (tab: Int, at: Date)?
  private var timer: Timer?
  private var observers: [(NotificationCenter, NSObjectProtocol)] = []

  init(window: BrowserWindowController) {
    self.window = window
    let local = NotificationCenter.default
    let workspace = NSWorkspace.shared.notificationCenter
    let distributed = DistributedNotificationCenter.default()
    observe(local, NSApplication.didBecomeActiveNotification)
    observe(local, NSApplication.didResignActiveNotification)
    observe(local, NSWindow.didChangeOcclusionStateNotification)
    observe(local, NSWindow.didMiniaturizeNotification)
    observe(local, NSWindow.didDeminiaturizeNotification)
    observe(distributed, .init("com.apple.screenIsLocked")) { $0.locked = true }
    observe(distributed, .init("com.apple.screenIsUnlocked")) { $0.locked = false }
    observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.asleep = true }
    observe(workspace, NSWorkspace.willSleepNotification) { $0.asleep = true }
    observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.asleep = false }
    observe(workspace, NSWorkspace.didWakeNotification) { $0.asleep = false }
    let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.update() }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  deinit {
    timer?.invalidate()
    for (center, token) in observers { center.removeObserver(token) }
  }

  private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                       _ change: ((ActiveTime) -> Void)? = nil) {
    let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
      guard let self else { return }
      change?(self)
      self.update()
    }
    observers.append((center, token))
  }

  /// What the person looks at now: the visible tab's visit, or why nothing.
  var attention: Any {
    switch looking(idle: Self.idleSeconds()) {
    case .success(let target): return ["tab": target.tab, "visit": target.visit]
    case .failure(let reason): return reason.rawValue
    }
  }

  enum Away: String, Error { case inactive, hidden, locked, idle, noPage = "no page" }

  private func looking(idle: TimeInterval) -> Result<(visit: Int64, tab: Int), Away> {
    guard NSApp.isActive else { return .failure(.inactive) }
    // Of several windows, the person looks at the one they used last.
    guard let w = window.window, w.isVisible, !w.isMiniaturized, w.occlusionState.contains(.visible),
          window.windows.current === window else {
      return .failure(.hidden)
    }
    guard !locked, !asleep else { return .failure(.locked) }
    guard let tab = window.activeTab, let visit = tab.visit, tab.browser.pageState != .crashed else {
      return .failure(.noPage)
    }
    if idle > Self.grace, !present(tab) { return .failure(.idle) }
    return .success((visit, tab.id))
  }

  /// Media playing or a call keeps an idle person present. Asked ahead of
  /// the grace period running out, so the answer is there when it does.
  private func present(_ tab: Tab) -> Bool {
    if tab.browser.capturingMedia { return true }
    return playing?.tab == tab.id && playing?.yes == true
  }

  private func askPlaying(_ tab: Tab) {
    let id = tab.id
    let params = "{\"expression\": \(BrowserWindowController.jsonString(BrowserWindowController.playingMedia)), "
      + "\"returnByValue\": true}"
    tab.browser.devToolsMethod("Runtime.evaluate", params: params, timeout: 2) { [weak self] ok, json in
      let result = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
      let yes = ok && (result?["result"] as? [String: Any])?["value"] as? Bool == true
      self?.playing = (id, yes)
    }
  }

  /// Credit the visit being timed if what is looked at changed (or a minute
  /// passed), and start timing what is looked at now.
  func update() {
    let now = Date()
    let idle = Self.idleSeconds()
    let result = looking(idle: idle)
    // Ask about media only when it decides: Kan in front with a page, and
    // input idle long enough that the grace period may run out.
    let deciding: Bool
    switch result {
    case .success, .failure(.idle): deciding = true
    default: deciding = false
    }
    if idle > Self.grace / 2, deciding, let tab = window.activeTab {
      askPlaying(tab)
    } else if idle <= Self.grace / 2 {
      playing = nil
      mediaSeen = nil
    }
    var target = try? result.get()
    if let t = target, idle > Self.grace { mediaSeen = (t.tab, now) }
    // A visit kept from an earlier day: today's time goes to a visit of today.
    if target != nil, let tab = window.activeTab, window.renewVisitIfFromEarlierDay(tab), let visit = tab.visit {
      target = (visit, tab.id)
    }
    if let current = counting {
      guard target?.visit != current.visit || now.timeIntervalSince(current.since) >= Self.flushInterval else { return }
      credit(current, now: now, idle: idle)
    }
    counting = target.map { ($0.visit, $0.tab, now) }
  }

  /// Credit what is being timed and stop (Kan is quitting).
  func stop() {
    if let current = counting { credit(current, now: Date(), idle: Self.idleSeconds()) }
    counting = nil
    timer?.invalidate()
  }

  /// Add the time since `current.since`. An idle person stopped looking a
  /// grace period after their last input, or when media was last seen
  /// playing in that tab, whichever is later.
  private func credit(_ current: (visit: Int64, tab: Int, since: Date), now: Date, idle: TimeInterval) {
    var end = idle > Self.grace ? now.addingTimeInterval(Self.grace - idle) : now
    if let seen = mediaSeen, seen.tab == current.tab { end = max(end, seen.at) }
    end = min(end, now)
    window.history?.addActive(visit: current.visit, ms: Int64(max(0, end.timeIntervalSince(current.since)) * 1000))
  }

  /// Seconds since the last keyboard, mouse or trackpad input anywhere.
  static func idleSeconds() -> TimeInterval {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
    guard service != 0 else { return 0 }
    defer { IOObjectRelease(service) }
    let value = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
      .takeRetainedValue() as? NSNumber
    return (value?.doubleValue ?? 0) / 1_000_000_000
  }
}
