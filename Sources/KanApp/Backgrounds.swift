import AppKit
import CEFBridge
import KanRPC

/// Plugins' backgrounds: the function a plugin's manifest names
/// (`"background": {"script", "events"}`), run by Kan on each event named.
///
/// Each run is stateless: the function's module loads in a fresh page
/// (`kan://<id>/__kan/background.html`, served by Kan) in a hidden browser,
/// is called once with the event and a `kan` client, and its page is
/// replaced by the next run's. Context comes from asking Kan; nothing in the
/// function's module survives a run. A plugin's runs are queued, one at a
/// time; plugins run side by side. The hidden browser closes a while after
/// its last run. Calls are the plugin's (`plugin:<id>`), as an agent's are
/// an agent's: a background can do what an agent can.
final class Backgrounds: NSObject, KanBrowserDelegate {
  static let shared = Backgrounds()

  /// How long a run may take.
  static let timeout: TimeInterval = 30
  /// How long a plugin's hidden browser stays after its last run.
  static let idle: TimeInterval = 30
  /// Runs waiting per plugin; beyond this, events are dropped and counted.
  static let queueLimit = 50

  /// Runs `kan.call` for a plugin (set by AppDelegate: Commands.handlePluginCall).
  var pluginCall: (_ request: String, _ plugin: String, _ reply: @escaping (Bool, String) -> Void) -> Void = {
    $2(false, "kan.call is unavailable")
  }

  private struct Job {
    let event: [String: Any]
    let script: String
    /// For plugin.run: the outcome.
    let done: ((_ ms: Int, _ error: String?) -> Void)?
  }

  private final class Runner {
    let plugin: String
    var browser: KanBrowser?
    var queue: [Job] = []
    var running: (job: Job, run: Int, started: Date, timer: Timer)?
    var idleTimer: Timer?
    var runs = 0
    var failures = 0
    var dropped = 0
    var lastRun: [String: Any]?

    init(plugin: String) { self.plugin = plugin }
  }

  private var runners: [String: Runner] = [:]
  private var count = 0
  /// Kan is quitting: no more runs.
  private var closed = false
  /// Hidden browsers live in a window that is never shown.
  private lazy var hostWindow: NSWindow = {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    return window
  }()

  // MARK: Dispatch

  /// An event happened: queue a run for each enabled plugin whose background
  /// listens to it.
  func dispatch(_ event: [String: Any]) {
    guard let type = event["type"] as? String else { return }
    for (id, background) in Plugins.backgrounds() where background.events.contains(type) {
      enqueue(id, Job(event: event, script: background.script, done: nil))
    }
  }

  /// Run a plugin's background once on `event` (plugin.run), with real effects.
  func run(_ plugin: String, event: [String: Any], done: @escaping (_ ms: Int, _ error: String?) -> Void) throws {
    guard let background = Plugins.backgrounds().first(where: { $0.id == plugin })?.background else {
      if !Plugins.isEnabled(plugin) { throw RPCError("plugin \"\(plugin)\" is disabled in config.json (plugins.disabled)") }
      throw RPCError("plugin \"\(plugin)\" has no background; see kan app plugins")
    }
    guard let type = event["type"] as? String, Plugins.backgroundEvents.contains(type) else {
      throw RPCError("the event needs a \"type\": \(Plugins.backgroundEvents.joined(separator: ", "))")
    }
    var event = event
    if event["time"] == nil { event["time"] = Int64(Date().timeIntervalSince1970 * 1000) }
    enqueue(plugin, Job(event: event, script: background.script, done: done))
  }

  /// For app.plugins: runs, failures, dropped events, the last run.
  func state(of plugin: String) -> [String: Any] {
    guard let runner = runners[plugin] else { return ["runs": 0, "failures": 0] }
    var state: [String: Any] = ["runs": runner.runs, "failures": runner.failures, "running": runner.running != nil,
                                "waiting": runner.queue.count]
    if runner.dropped > 0 { state["dropped"] = runner.dropped }
    if let last = runner.lastRun { state["lastRun"] = last }
    return state
  }

  private func enqueue(_ plugin: String, _ job: Job) {
    let runner = runners[plugin] ?? Runner(plugin: plugin)
    runners[plugin] = runner
    guard runner.queue.count < Self.queueLimit else {
      runner.dropped += 1
      job.done?(0, "dropped: \(Self.queueLimit) runs are already waiting")
      return
    }
    runner.queue.append(job)
    startNext(runner)
  }

  private func startNext(_ runner: Runner) {
    guard !closed, runner.running == nil, !runner.queue.isEmpty else { return }
    // Disabled, removed or its manifest broken meanwhile: what waits is
    // dropped (its page would not load, and each run would time out).
    guard Plugins.backgrounds().contains(where: { $0.id == runner.plugin }) else {
      let why = Plugins.isEnabled(runner.plugin) ? "has no background now; see kan app plugins"
                                                 : "is disabled in config.json"
      for job in runner.queue { job.done?(0, "plugin \"\(runner.plugin)\" \(why)") }
      runner.queue.removeAll()
      closeBrowser(runner)
      return
    }
    let job = runner.queue.removeFirst()
    runner.idleTimer?.invalidate()
    count += 1
    // A new query each run: a new document, so nothing carries over.
    let payload: [String: Any] = ["run": count, "script": job.script, "event": job.event]
    let hash = String(decoding: KanRPC.encode(payload), as: UTF8.self)
      .addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? ""
    let url = "kan://\(runner.plugin)/__kan/background.html?run=\(count)#\(hash)"
    let timer = Timer(timeInterval: Self.timeout, repeats: false) { [weak self, weak runner] _ in
      guard let self, let runner else { return }
      self.closeBrowser(runner)  // a page that does not finish is stopped
      self.finish(runner, error: "did not finish within \(Int(Self.timeout)) s")
    }
    RunLoop.main.add(timer, forMode: .common)
    runner.running = (job, count, Date(), timer)
    if let browser = runner.browser {
      browser.loadURL(url)
    } else {
      let browser = KanBrowser(parent: hostWindow.contentView!, url: url)
      browser.delegate = self
      runner.browser = browser
    }
  }

  private func finish(_ runner: Runner, error: String?) {
    guard let (job, _, started, timer) = runner.running else { return }
    timer.invalidate()
    runner.running = nil
    let ms = Int(Date().timeIntervalSince(started) * 1000)
    runner.runs += 1
    var last: [String: Any] = ["event": job.event["type"] ?? "", "ms": ms,
                               "time": Int64(started.timeIntervalSince1970 * 1000)]
    if let error {
      runner.failures += 1
      last["error"] = error
      NSLog("[kan] plugin \(runner.plugin): \(job.event["type"] ?? "") failed: \(error)")
    }
    runner.lastRun = last
    job.done?(ms, error)
    if runner.queue.isEmpty {
      let idle = Timer(timeInterval: Self.idle, repeats: false) { [weak self, weak runner] _ in
        guard let self, let runner, runner.running == nil, runner.queue.isEmpty else { return }
        self.closeBrowser(runner)
      }
      RunLoop.main.add(idle, forMode: .common)
      runner.idleTimer = idle
    } else {
      startNext(runner)
    }
  }

  private func closeBrowser(_ runner: Runner) {
    runner.idleTimer?.invalidate()
    runner.browser?.close()
    runner.browser = nil
  }

  /// Close every hidden browser (Kan is quitting).
  func closeAll() {
    closed = true
    for runner in runners.values {
      runner.running?.timer.invalidate()
      runner.running = nil
      runner.queue.removeAll()
      closeBrowser(runner)
    }
  }

  private func runner(of browser: KanBrowser) -> Runner? {
    runners.values.first { $0.browser === browser }
  }

  // MARK: KanBrowserDelegate

  func browserDidChangeState(_ browser: KanBrowser) {}

  /// A background page has no tabs: window.open is ignored (open tabs with kan.tab.open).
  func browser(_ browser: KanBrowser, wantsNewTabWithURL url: String, foreground: Bool) {}

  func browserDidChangePageState(_ browser: KanBrowser) {
    guard browser.pageState == .crashed, let runner = runner(of: browser) else { return }
    closeBrowser(runner)
    finish(runner, error: "its page crashed (\(browser.crashReason ?? "unknown"))")
  }

  /// `kan.call` from a background page; `{"background": "done"}` ends a run.
  func browser(_ browser: KanBrowser, pluginCall request: String, from plugin: String,
               reply: @escaping (Bool, String) -> Void) {
    if let object = (try? JSONSerialization.jsonObject(with: Data(request.utf8))) as? [String: Any],
       object["background"] as? String == "done" {
      reply(true, "null")
      // Only the run in progress: a late word from a page already replaced is ignored.
      guard let runner = runner(of: browser), runner.plugin == plugin,
            let running = runner.running, object["run"] as? Int == running.run else { return }
      finish(runner, error: object["error"] as? String)
      return
    }
    pluginCall(request, plugin, reply)
  }
}
