import Foundation
import KanRPC

// `kan <group> <verb> [args] [--options]`: a thin client of Kan's command
// table (Sources/KanRPC/CommandTable.swift). Parsing and help come from the
// table, so every command Kan has is here, named the same way.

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
  guard connected else {
    // Say why: Kan not running, or something (an agent's sandbox) in the way.
    switch errno {
    case ENOENT, ECONNREFUSED:
      fail("Kan is not running (no socket at \(path))")
    case EPERM, EACCES:
      fail("not allowed to connect to Kan's socket at \(path); if this runs in a sandbox, "
           + "allow it (Codex: [sandbox_workspace_write] network_access = true in ~/.codex/config.toml)")
    default:
      fail("cannot connect to Kan at \(path): \(String(cString: strerror(errno)))")
    }
  }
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

// MARK: Help

func usage(_ spec: CommandSpec) -> String {
  var line = "kan \(spec.group) \(spec.verb)"
  for p in spec.params where p.positional { line += p.required ? " <\(p.name)>" : " [\(p.name)]" }
  for p in spec.params where !p.positional { line += p.kind == .bool ? " [--\(p.name)]" : " [--\(p.name) …]" }
  return line
}

func help(_ spec: CommandSpec) -> String {
  var text = "\(usage(spec))\n  \(spec.summary)\n"
  if let alias = spec.alias { text += "  also: kan \(alias)\n" }
  for p in spec.params {
    var kind = ""
    if case .choice(let choices) = p.kind { kind = " (\(choices.joined(separator: " | ")))" }
    text += "    \(p.positional ? p.name : "--" + p.name)\(kind): \(p.summary)\n"
  }
  return text
}

let overview: String = {
  var text = "kan — drive the Kan browser\n\nkan <group> <verb> [args] [--options]\n\ngroups:\n"
  for group in CommandTable.groups { text += "  \(group.name.padding(toLength: 10, withPad: " ", startingAt: 0))\(group.summary)\n" }
  text += "\nshortcuts:\n"
  for spec in CommandTable.all where spec.alias != nil {
    text += "  kan \(spec.alias!.padding(toLength: 6, withPad: " ", startingAt: 0)) = kan \(spec.group) \(spec.verb)\n"
  }
  text += """

    kan help <group>          the group's commands
    kan help <group> <verb>   one command

    --tab N        the tab to act on (default: the one the user sees)
    --timeout S    give up on page calls after S seconds (default 30)
    $KAN_AGENT     your name; pages you open are recorded in history as agent:<name>

    Output is JSON. Exit code 1 on error. Socket: $KAN_SOCKET or
    ~/Library/Application Support/Kan/kan.sock
    """
  return text
}()

func groupHelp(_ group: String) -> String {
  let specs = CommandTable.all.filter { $0.group == group }
  guard !specs.isEmpty else { fail("no group \(group)\n\n\(overview)") }
  let width = specs.map { usage($0).count }.max() ?? 0
  return specs.map { usage($0).padding(toLength: width + 2, withPad: " ", startingAt: 0) + $0.summary }
    .joined(separator: "\n") + "\n\nkan help \(group) <verb> for details"
}

// MARK: Arguments

var args = Array(CommandLine.arguments.dropFirst())

if args.isEmpty || ["help", "-h", "--help"].contains(args[0]) {
  // The whole command table as JSON, as `kan app commands` returns it, but
  // without a running Kan (the plugin client is generated from it).
  if args.count == 2, args[1] == "--json" {
    printJSON(CommandTable.json)  // sorted keys: the generated copy stays stable
    exit(0)
  }
  switch args.count {
  case 0, 1: print(overview)
  case 2: print(groupHelp(args[1]))
  default:
    guard let spec = CommandTable.byName["\(args[1]).\(args[2])"] else { fail("no command \(args[1]) \(args[2])") }
    print(help(spec))
  }
  exit(0)
}

// Which command: an alias (`kan open`) or `kan <group> <verb>`.
let spec: CommandSpec
if let aliased = CommandTable.byAlias[args[0]] {
  spec = aliased
  args.removeFirst()
} else if args.count >= 2, let named = CommandTable.byName["\(args[0]).\(args[1])"] {
  spec = named
  args.removeFirst(2)
} else if CommandTable.groups.contains(where: { $0.name == args[0] }) {
  fail(args.count >= 2 ? "no command \(args[0]) \(args[1])\n\n\(groupHelp(args[0]))" : groupHelp(args[0]))
} else {
  fail("unknown command \(args[0])\n\n\(overview)")
}

func value(_ text: String, for param: Param) -> Any {
  switch param.kind {
  case .int:
    // Tab ids may be written as t3, as the tab list labels them.
    guard let n = Int(param.name == "tab" && text.hasPrefix("t") ? String(text.dropFirst()) : text) else {
      fail("\(param.name) must be a number\n\n\(help(spec))")
    }
    return n
  case .json:
    guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else {
      fail("\(param.name) must be JSON\n\n\(help(spec))")
    }
    return object
  case .bool:
    return text == "true"
  case .ints:
    return text  // "3,5,7" or "t3 t5"; Kan checks and converts
  case .string, .choice:
    return text
  }
}

var params: [String: Any] = [:]
if let agent = ProcessInfo.processInfo.environment["KAN_AGENT"], !agent.isEmpty { params["actor"] = agent }
var positionals = spec.params.filter(\.positional)
var i = 0
while i < args.count {
  let arg = args[i]
  i += 1
  if arg.hasPrefix("--"), arg.count > 2 {
    let name = String(arg.dropFirst(2))
    if name == "timeout" {
      guard i < args.count, let seconds = Double(args[i]), seconds > 0 else { fail("--timeout needs seconds") }
      params["timeout"] = Int(seconds * 1000)
      i += 1
      continue
    }
    guard let param = spec.params.first(where: { $0.name == name }) else {
      fail("\(spec.group) \(spec.verb) has no --\(name)\n\n\(help(spec))")
    }
    if param.kind == .bool {
      // A bare flag is true; "--on false" sets it explicitly.
      if i < args.count, ["true", "false"].contains(args[i]) {
        params[name] = args[i] == "true"
        i += 1
      } else {
        params[name] = true
      }
    } else {
      guard i < args.count else { fail("--\(name) needs a value") }
      params[name] = value(args[i], for: param)
      i += 1
    }
    positionals.removeAll { $0.name == name }
  } else {
    guard !positionals.isEmpty else { fail("unexpected argument: \(arg)\n\n\(help(spec))") }
    let param = positionals.removeFirst()
    // The last string parameter takes the rest of the words: kan history rust async
    let rest = [.string, .ints].contains(param.kind) && positionals.isEmpty && !args[i...].contains { $0.hasPrefix("--") }
    let text = rest ? ([arg] + args[i...]).joined(separator: " ") : arg
    if rest { i = args.count }
    params[param.name] = value(text, for: param)
  }
}
// A relative path to an existing file means that file: kan runs in the
// caller's directory, which Kan itself does not know.
if ["tab.open", "page.goto"].contains(spec.name), let text = params["url"] as? String,
   !text.contains("://"), !text.hasPrefix("/"), !text.hasPrefix("~") {
  let path = (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(text)
  if FileManager.default.fileExists(atPath: path) { params["url"] = (path as NSString).standardizingPath }
}

for param in spec.params where param.required && params[param.name] == nil {
  fail("missing <\(param.name)>\n\n\(help(spec))")
}

printJSON(call(spec.name, params))
