import Foundation
import KanRPC

struct RPCError: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

typealias Reply = (Result<Any, RPCError>) -> Void

/// Accepts `kan` CLI connections on a Unix socket. Requests are handled on the
/// main thread (CEF's UI thread); replies may arrive asynchronously.
final class RPCServer {
  private let fd: Int32
  private let path: String
  private let commands: Commands

  init(commands: Commands, path: String = KanRPC.socketPath) throws {
    self.commands = commands
    self.path = path
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    guard var addr = KanRPC.address(path) else { throw RPCError("socket path too long: \(path)") }
    if RPCServer.isLive(&addr) { throw RPCError("another Kan is listening on \(path)") }
    unlink(path)

    fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw RPCError("socket: \(errno)") }
    let bound = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard bound == 0, listen(fd, 16) == 0 else {
      close(fd)
      throw RPCError("bind/listen \(path): \(errno)")
    }
    chmod(path, 0o600)
    Thread.detachNewThread { [weak self] in self?.acceptLoop() }
  }

  func stop() {
    close(fd)
    unlink(path)
  }

  private static func isLive(_ addr: inout sockaddr_un) -> Bool {
    let probe = socket(AF_UNIX, SOCK_STREAM, 0)
    defer { close(probe) }
    return withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(probe, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
      }
    }
  }

  private func acceptLoop() {
    while true {
      let client = accept(fd, nil, nil)
      if client < 0 {
        if errno == EINTR { continue }
        return  // listening socket closed
      }
      var on: Int32 = 1
      setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
      Thread.detachNewThread { [weak self] in self?.serve(client) }
    }
  }

  private func serve(_ client: Int32) {
    let writer = DispatchQueue(label: "kan.rpc.writer")
    let reader = LineReader(fd: client)
    let group = DispatchGroup()
    while let line = reader.next() {
      guard let request = KanRPC.decode(line) else {
        writer.async { _ = writeAll(client, KanRPC.encode(["id": NSNull(), "error": ["message": "invalid JSON"]])) }
        continue
      }
      let id = request["id"] ?? NSNull()
      let method = request["method"] as? String ?? ""
      let params = request["params"] as? [String: Any] ?? [:]
      group.enter()
      DispatchQueue.main.async {
        // Everything on the socket is an agent; it may name itself in `actor`.
        let caller = Caller.agent(params["actor"] as? String)
        self.commands.handle(method: method, params: params, caller: caller) { result in
          let response: [String: Any]
          switch result {
          case .success(let value): response = ["id": id, "result": value]
          case .failure(let error): response = ["id": id, "error": ["message": error.message]]
          }
          writer.async {
            _ = writeAll(client, KanRPC.encode(response))
            group.leave()
          }
        }
      }
    }
    group.wait()
    close(client)
  }
}
