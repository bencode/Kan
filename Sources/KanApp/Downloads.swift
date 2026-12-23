import AppKit
import CEFBridge

/// Downloads, as in Chrome: saved to the Downloads folder without asking,
/// shown in a bubble under the toolbar, and listed for agents
/// (download.list). Kan keeps the list for this run only; the files stay.
final class Downloads: NSObject, KanDownloadDelegate {
  struct Entry {
    let id: UInt32
    let url: String
    let path: String
    /// The tab whose page started it; nil for Kan's own pages (side panel,
    /// plugin backgrounds).
    let tab: Int?
    let started: Date
    var state: KanDownloadState = .inProgress
    var received: Int64 = 0
    var total: Int64 = -1
    var ended: Date?

    var name: String { (path as NSString).lastPathComponent }

    var json: [String: Any] {
      var entry: [String: Any] = ["id": Int(id), "url": url, "path": path, "name": name,
                                  "state": Downloads.stateName(state), "received": received,
                                  "started": Int64(started.timeIntervalSince1970 * 1000)]
      if total >= 0 { entry["total"] = total }
      if let tab { entry["tab"] = tab }
      if let ended { entry["ended"] = Int64(ended.timeIntervalSince1970 * 1000) }
      return entry
    }
  }

  private unowned let windows: Windows
  /// Newest first.
  private(set) var entries: [Entry] = []
  /// Tabs a page opened only to download (window.open of a file), by
  /// download, with the address each had then: it closes when its download
  /// ends, as Chrome closes them, unless the person has gone elsewhere in it.
  /// Not sooner: CEF reports a download through its tab's browser.
  private var closing: [UInt32: (tab: Tab, url: String)] = [:]

  init(windows: Windows) {
    self.windows = windows
  }

  /// ~/Downloads, or Downloads in `$KAN_HOME` so a development instance
  /// keeps its own.
  static var directory: URL {
    let home = ProcessInfo.processInfo.environment["KAN_HOME"] ?? ""
    let folder = home.isEmpty
      ? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
      : URL(fileURLWithPath: (home as NSString).expandingTildeInPath).appendingPathComponent("Downloads")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  static func stateName(_ state: KanDownloadState) -> String {
    switch state {
    case .inProgress: return "downloading"
    case .complete: return "done"
    case .canceled: return "canceled"
    case .interrupted: return "failed"
    @unknown default: return "failed"
    }
  }

  // MARK: KanDownloadDelegate

  func browser(_ browser: KanBrowser, pathFor download: KanDownload) -> String? {
    // Chromium asks again when it resumes one by itself: it goes on in its file.
    if let known = entries.first(where: { $0.id == download.identifier }) { return known.path }
    let found = locate(browser)
    let path = freePath(for: download.suggestedName)
    entries.insert(Entry(id: download.identifier, url: download.url, path: path, tab: found?.tab.id,
                         started: Date()), at: 0)
    let window = found?.window ?? windows.current
    window?.showDownload(entries[0])
    // It never showed a page of its own.
    if let found, found.tab.opener != nil, found.tab.visitURL == nil, !browser.canGoBack {
      closing[download.identifier] = (found.tab, browser.url)
    }
    return path
  }

  func browser(_ browser: KanBrowser, downloadDidUpdate download: KanDownload) {
    guard let index = entries.firstIndex(where: { $0.id == download.identifier }) else { return }
    var entry = entries[index]
    guard entry.state == .inProgress else { return }
    entry.state = download.state
    entry.received = download.receivedBytes
    entry.total = download.totalBytes
    if entry.state != .inProgress { entry.ended = Date() }
    entries[index] = entry
    if entry.state == .complete {
      Downloads.quarantine(entry)
      // Bounces the Downloads stack in the Dock, as Safari and Chrome do.
      DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"),
                                                   object: entry.path)
    }
    windows.all.forEach { $0.updateDownload(entry) }
    if entry.state != .inProgress, let (tab, url) = closing.removeValue(forKey: entry.id), tab.browser.url == url {
      windows.owner(of: tab)?.close(tab: tab, remember: false)
    }
  }

  // MARK: Helpers

  /// Marks the file as downloaded from the web, as Chrome does, so macOS
  /// checks it (Gatekeeper) when it is first opened.
  private static func quarantine(_ entry: Entry) {
    var url = URL(fileURLWithPath: entry.path)
    var values = URLResourceValues()
    var properties: [String: Any] = [kLSQuarantineAgentNameKey as String: "Kan",
                                     kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String]
    if entry.url.hasPrefix("http") { properties[kLSQuarantineDataURLKey as String] = entry.url }
    values.quarantineProperties = properties
    do { try url.setResourceValues(values) } catch { NSLog("[kan] download: quarantine \(entry.path): \(error)") }
  }

  private func locate(_ browser: KanBrowser) -> (window: BrowserWindowController, tab: Tab)? {
    windows.all.lazy.compactMap { window in
      window.tabs.first { $0.browser === browser }.map { (window, $0) }
    }.first
  }

  /// The suggested name in the Downloads folder, numbered as Chrome does
  /// ("invoice (1).pdf") when a file, or a download still running, has it.
  private func freePath(for suggested: String) -> String {
    let folder = Downloads.directory
    let clean = suggested.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
    let name = clean.trimmingCharacters(in: .whitespaces).isEmpty ? "download" : clean
    let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
    let taken = Set(entries.filter { $0.state == .inProgress }.map(\.path))
    return (0...).lazy.map { n -> String in
      let numbered = n == 0 ? name : "\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)")
      return folder.appendingPathComponent(numbered).path
    }.first { !taken.contains($0) && !FileManager.default.fileExists(atPath: $0) }!
  }
}
