import Foundation

/// `socket.request`: one JSON line to a local Unix socket, and the first
/// line it answers. A connection lasts one request, so nothing outlives the
/// call (no page or plugin owns an open connection). Local daemons that
/// speak JSON lines (herdr, for one) are reachable from plugin pages this way,
/// which cannot open sockets themselves.
enum LocalSocket {
  struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
  }

  /// `~/…` and `$HOME/…` as the home folder; other paths as given.
  static func expand(_ path: String) -> String {
    if path == "~" || path.hasPrefix("~/") { return NSHomeDirectory() + path.dropFirst() }
    if path.hasPrefix("$HOME/") { return NSHomeDirectory() + path.dropFirst("$HOME".count) }
    return path
  }

  /// Send `line` (a newline is added) and read up to the first newline of
  /// the reply, within `timeout` seconds in all. Blocks: call it off the
  /// main thread.
  static func request(path: String, line: String, timeout: TimeInterval) throws -> String {
    let path = expand(path)
    guard path.hasPrefix("/") else { throw Failure("\(path): a socket path must be absolute (or start with ~/)") }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw Failure("socket: \(String(cString: strerror(errno)))") }
    defer { close(fd) }
    var noSigpipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size))

    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard bytes.count < capacity else { throw Failure("\(path): too long for a socket path (\(capacity - 1) bytes)") }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      raw.copyBytes(from: bytes)
      raw[bytes.count] = 0
    }
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else {
      let reason = errno == ENOENT ? "no such socket" : errno == ECONNREFUSED ? "nothing is listening"
        : String(cString: strerror(errno))
      throw Failure("\(path): \(reason)")
    }

    // Non-blocking from here: send and recv never wait past the deadline.
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    let deadline = Date().addingTimeInterval(timeout)
    /// Wait until the socket can be read or written, or the deadline passes.
    func wait(_ events: Int16) throws {
      while true {
        let left = deadline.timeIntervalSinceNow
        guard left > 0 else { throw Failure("\(path): no answer within \(Int(timeout * 1000)) ms") }
        var poller = pollfd(fd: fd, events: events, revents: 0)
        let ready = poll(&poller, 1, Int32(min(left * 1000, Double(Int32.max))))
        if ready > 0 { return }
        if ready < 0, errno != EINTR { throw Failure("\(path): \(String(cString: strerror(errno)))") }
        // ready == 0 (the time ran out) or a signal: the deadline decides.
      }
    }

    let message = Array((line + "\n").utf8)
    var sent = 0
    while sent < message.count {
      try wait(Int16(POLLOUT))
      let n = message[sent...].withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
      if n < 0 {
        if errno == EINTR || errno == EAGAIN { continue }
        throw Failure("\(path): \(String(cString: strerror(errno)))")
      }
      sent += n
    }

    var reply: [UInt8] = []
    var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      try wait(Int16(POLLIN))
      let n = chunk.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
      if n < 0 {
        if errno == EINTR || errno == EAGAIN { continue }
        throw Failure("\(path): \(String(cString: strerror(errno)))")
      }
      if n == 0 { break }  // closed: the reply is what came
      if let end = chunk[..<n].firstIndex(of: UInt8(ascii: "\n")) {
        reply.append(contentsOf: chunk[..<end])
        break
      }
      reply.append(contentsOf: chunk[..<n])
    }
    guard !reply.isEmpty else { throw Failure("\(path): closed without answering") }
    return String(decoding: reply, as: UTF8.self)
  }
}
