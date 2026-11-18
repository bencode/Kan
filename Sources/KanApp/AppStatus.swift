import CEFBridge
import Darwin
import Foundation

/// What Kan itself is using right now, for `app.status`: its processes (the
/// app and every Chromium sub-process it started) with their memory and CPU
/// time, which tabs and other pages each renderer runs, and the size of
/// kan.db. One reading per call, nothing sampled in the background: CPU time
/// is cumulative, so a caller that wants a rate reads twice and divides the
/// difference by the time between `at`s.
enum AppStatus {
  static func read(windows: Windows) -> [String: Any] {
    // Which pages each renderer runs: tabs by id, other browsers (side
    // panels, DevTools, plugin backgrounds) by address. A renderer with
    // neither is Chromium's spare, started ahead for the next page.
    var tabIDs: [ObjectIdentifier: Int] = [:]
    for window in windows.all { for tab in window.tabs { tabIDs[ObjectIdentifier(tab.browser)] = tab.id } }
    var tabs: [pid_t: [Int]] = [:], pages: [pid_t: [String]] = [:]
    for browser in KanCEF.liveBrowsers() where browser.processID != 0 {
      if let id = tabIDs[ObjectIdentifier(browser)] { tabs[browser.processID, default: []].append(id) }
      // Without the fragment, where a plugin background carries its event.
      else { pages[browser.processID, default: []].append(String(browser.url.prefix { $0 != "#" })) }
    }

    let me = getpid()
    let processes = ([me] + children(of: me)).compactMap { pid -> [String: Any]? in
      guard var info = process(pid) else { return nil }  // exited meanwhile
      info["type"] = pid == me ? "browser" : processType(pid)
      if let ids = tabs[pid] { info["tabs"] = ids.sorted() }
      if let urls = pages[pid] { info["pages"] = urls.sorted() }
      return info
    }

    var status: [String: Any] = ["at": Int(Date().timeIntervalSince1970 * 1000), "processes": processes]
    if let path = windows.history?.db.path {
      // With its write-ahead log, which holds recent writes until a checkpoint.
      let size = { (p: String) in ((try? FileManager.default.attributesOfItem(atPath: p))?[.size] as? Int) ?? 0 }
      status["db"] = ["path": path, "bytes": size(path), "walBytes": size(path + "-wal")]
    }
    return status
  }

  /// pid, memory (bytes, the footprint Activity Monitor shows), cpuTime (ms,
  /// user + system since the process started) and started (epoch ms).
  private static func process(_ pid: pid_t) -> [String: Any]? {
    var usage = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &usage) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    guard ok == 0 else { return nil }
    let ticks = usage.ri_user_time + usage.ri_system_time
    var bsd = proc_bsdinfo()
    let started = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0
      ? Int(bsd.pbi_start_tvsec) * 1000 + Int(bsd.pbi_start_tvusec) / 1000 : nil
    var info: [String: Any] = ["pid": Int(pid), "memory": Int(usage.ri_phys_footprint),
                               "cpuTime": Int(ticks * UInt64(timebase.numer) / UInt64(timebase.denom) / 1_000_000)]
    if let started { info["started"] = started }
    return info
  }

  /// CPU times in rusage are Mach absolute time units, not nanoseconds, on
  /// Apple Silicon.
  private static let timebase: mach_timebase_info_data_t = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return info
  }()

  private static func children(of parent: pid_t) -> [pid_t] {
    let bytes = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(parent), nil, 0)
    guard bytes > 0 else { return [] }
    // Room for processes started between the two calls.
    var pids = [pid_t](repeating: 0, count: Int(bytes) / MemoryLayout<pid_t>.size + 16)
    let filled = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(parent), &pids,
                               Int32(pids.count * MemoryLayout<pid_t>.size))
    return pids.prefix(max(0, Int(filled)) / MemoryLayout<pid_t>.size).filter { $0 > 0 }
  }

  /// Chromium's name for a sub-process, from its --type (renderer,
  /// gpu-process, utility…), with a utility's service:
  /// `utility:network.mojom.NetworkService`.
  private static func processType(_ pid: pid_t) -> String {
    let args = arguments(pid)
    func value(_ name: String) -> String? {
      args.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
    }
    guard let type = value("type") else { return "other" }
    if type == "utility", let service = value("utility-sub-type") { return "utility:" + service }
    return type
  }

  /// A process's argv, read with KERN_PROCARGS2: argc, the executable path,
  /// then the arguments, each NUL-terminated.
  private static func arguments(_ pid: pid_t) -> [String] {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [] }
    let argc = buffer.withUnsafeBytes { Int($0.load(as: Int32.self)) }
    // After the path come padding NULs, then argv.
    let fields = buffer[MemoryLayout<Int32>.size..<size].split(separator: 0, omittingEmptySubsequences: true)
    return fields.dropFirst().prefix(argc).compactMap { String(bytes: $0, encoding: .utf8) }
  }
}
