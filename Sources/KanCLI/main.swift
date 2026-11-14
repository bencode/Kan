import Foundation
import KanRPC

let usage = """
  kan — drive the Kan browser

  kan tabs                          list tabs
  kan open <url> [--background]     open a tab
  kan activate <tab>                show a tab to the user
  kan close <tab>                   close a tab
  kan discard [tab]                 free a background tab's memory (reloads when used);
                                    no tab: the one memory pressure would pick
  kan goto <url> [--tab N]          navigate a tab (default: active)
  kan back | forward | reload [--tab N]   (reload also recovers a crashed tab)
  kan zoom in|out|reset [--tab N]   page zoom, per site as in Chrome
  kan kill [--tab N]                end an unresponsive page
  kan devtools [on|off|right|bottom|left|window] [--tab N]
                                    open / close DevTools, or open it on a side
  kan text [--tab N]                visible text of a page
  kan eval <js> [--tab N]           evaluate JS, print the JSON result
  kan shot <file.png> [--tab N]     screenshot a page viewport
  kan winshot <file.png>            screenshot the whole Kan window
  kan cdp <Method> [json] [--tab N] raw DevTools Protocol call
  kan call <method> [json]          raw Kan RPC call
  kan key <combo>                   press a Kan shortcut, e.g. cmd+t, cmd+shift+t, cmd+l
  kan info                          version, CDP port, all RPC methods
  kan history [text] [--by human|agent] [--limit N]
                                    visits, newest first; text matches title or URL
  kan history stats                 page and visit counts per source
  kan history import-chrome [profile]   import Chrome history (profile dir, default Default)

  --timeout S   give up on a page call after S seconds (default 30)
  $KAN_AGENT    name of the calling agent; pages it opens are recorded in
                history as opened by agent:<name>

  Output is JSON. Exit code 1 on error. Socket: $KAN_SOCKET or
  ~/Library/Application Support/Kan/kan.sock
  """

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("kan: \(message)\n".utf8))
  exit(1)
}

func call(_ method: String, _ params: [String: Any]) -> Any {
  let path = KanRPC.socketPath
  guard var addr = KanRPC.address(path) else { fail("socket path too long") }
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  let connected = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
    }
  }
  guard connected else { fail("Kan is not running (no socket at \(path))") }
  guard writeAll(fd, KanRPC.encode(["id": 1, "method": method, "params": params])) else { fail("write failed") }
  guard let line = LineReader(fd: fd).next(), let response = KanRPC.decode(line) else { fail("no response") }
  close(fd)
  if let error = response["error"] as? [String: Any] { fail(error["message"] as? String ?? "error") }
  return response["result"] ?? NSNull()
}

func printJSON(_ value: Any) {
  if let text = value as? String {
    print(text)
    return
  }
  let data = (try? JSONSerialization.data(
    withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])) ?? Data()
  print(String(data: data, encoding: .utf8) ?? "null")
}

func parseObject(_ text: String) -> [String: Any] {
  guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
    fail("expected a JSON object: \(text)")
  }
  return object
}

var args = Array(CommandLine.arguments.dropFirst())
var params: [String: Any] = [:]
if let i = args.firstIndex(of: "--tab") {
  guard i + 1 < args.count, let n = Int(args[i + 1]) else { fail("--tab needs a number") }
  params["tab"] = n
  args.removeSubrange(i...i + 1)
}
if let i = args.firstIndex(of: "--timeout") {
  guard i + 1 < args.count, let seconds = Double(args[i + 1]), seconds > 0 else { fail("--timeout needs seconds") }
  params["timeout"] = Int(seconds * 1000)
  args.removeSubrange(i...i + 1)
}
for flag in ["--by", "--limit"] {
  guard let i = args.firstIndex(of: flag) else { continue }
  guard i + 1 < args.count else { fail("\(flag) needs a value") }
  let value = args[i + 1]
  params[String(flag.dropFirst(2))] = flag == "--limit" ? (Int(value) ?? 50) as Any : value
  args.removeSubrange(i...i + 1)
}
if let agent = ProcessInfo.processInfo.environment["KAN_AGENT"], !agent.isEmpty { params["actor"] = agent }
if let i = args.firstIndex(of: "--background") {
  params["background"] = true
  args.remove(at: i)
}

func arg(_ i: Int, _ name: String) -> String {
  guard args.count > i else { fail("missing <\(name)>\n\n\(usage)") }
  return args[i]
}

func tabArg(_ i: Int) -> Int {
  guard let n = Int(arg(i, "tab")) else { fail("tab must be a number") }
  return n
}

switch args.first ?? "help" {
case "tabs": printJSON(call("tabs.list", params))
case "history":
  switch args.count > 1 ? args[1] : "" {
  case "stats": printJSON(call("history.stats", params))
  case "import-chrome":
    if args.count > 2 { params["profile"] = args[2] }
    printJSON(call("history.import", params))
  default:
    if args.count > 1 { params["query"] = args.dropFirst().joined(separator: " ") }
    printJSON(call("history.search", params))
  }
case "open": params["url"] = arg(1, "url"); printJSON(call("tabs.open", params))
case "activate": params["tab"] = tabArg(1); printJSON(call("tabs.activate", params))
case "close": params["tab"] = tabArg(1); printJSON(call("tabs.close", params))
case "discard":
  if args.count > 1 { params["tab"] = tabArg(1) }
  printJSON(call("tabs.discard", params))
case "goto": params["url"] = arg(1, "url"); printJSON(call("page.navigate", params))
case "back": printJSON(call("page.back", params))
case "forward": printJSON(call("page.forward", params))
case "reload": printJSON(call("page.reload", params))
case "zoom":
  guard args.count > 1 else { fail("usage: kan zoom in|out|reset [--tab N]") }
  params["zoom"] = args[1]
  printJSON(call("page.zoom", params))
case "kill": printJSON(call("page.terminate", params))
case "devtools":
  let mode = args.count > 1 ? args[1] : "on"
  if ["right", "bottom", "left", "window"].contains(mode) { params["side"] = mode }
  printJSON(call(mode == "off" ? "devtools.close" : "devtools.open", params))
case "text":
  let result = call("page.text", params) as? [String: Any] ?? [:]
  print("# \(result["title"] ?? "")\n\(result["url"] ?? "")\n")
  print(result["text"] as? String ?? "")
case "eval": params["expression"] = arg(1, "js"); printJSON(call("page.eval", params))
case "shot":
  params["path"] = URL(fileURLWithPath: arg(1, "file.png")).path
  printJSON(call("page.screenshot", params))
case "winshot":
  printJSON(call("window.screenshot", ["path": URL(fileURLWithPath: arg(1, "file.png")).path]))
case "cdp":
  params["method"] = arg(1, "Method")
  if args.count > 2 { params["params"] = parseObject(args[2]) }
  printJSON(call("cdp", params))
case "call":
  printJSON(call(arg(1, "method"), args.count > 2 ? parseObject(args[2]) : [:]))
case "info": printJSON(call("app.info", [:]))
case "key": printJSON(call("app.key", ["keys": arg(1, "combo")]))
case "help", "-h", "--help": print(usage)
default: fail("unknown command \(args[0])\n\n\(usage)")
}
