import Foundation

/// Every Kan command, in one table (the Emacs idea: every action is a named
/// command; keys, menus, the CLI and agents are ways to run them).
///
/// Names are `<group>.<verb>`: the wire name agents send, `kan <group> <verb>`
/// on the command line, and what menus and shortcuts run inside Kan. The CLI
/// parses arguments and prints help from this table; Kan validates requests
/// against it and refuses commands it has no handler for.
public struct CommandSpec: Sendable {
  public let name: String
  /// Menu and palette title, as Chrome words it.
  public let title: String
  public let summary: String
  public let params: [Param]
  /// Top-level CLI shortcut for the core loop (`kan open`).
  public let alias: String?
  /// Offered to the person in the address bar's command list; false for
  /// commands that return data for agents (lists, text, screenshots).
  public let interactive: Bool

  public var group: String { String(name.split(separator: ".")[0]) }
  public var verb: String { String(name.split(separator: ".")[1]) }

  init(_ name: String, _ title: String, _ summary: String, _ params: [Param] = [], alias: String? = nil,
       interactive: Bool = true) {
    self.name = name
    self.title = title
    self.summary = summary
    self.params = params
    self.alias = alias
    self.interactive = interactive
  }
}

public struct Param: Sendable {
  public enum Kind: Equatable, Sendable {
    case string, int, bool, json
    case choice([String])
    /// Tab ids: a JSON array, or "3,5,7" / "t3,t5" on the command line.
    case ints
  }

  public let name: String
  public let kind: Kind
  public let required: Bool
  /// Given in order without its --name on the command line.
  public let positional: Bool
  public let summary: String

  static func positional(_ name: String, _ summary: String, kind: Kind = .string, required: Bool = true) -> Param {
    Param(name: name, kind: kind, required: required, positional: true, summary: summary)
  }

  static func option(_ name: String, _ summary: String, kind: Kind = .string) -> Param {
    Param(name: name, kind: kind, required: false, positional: false, summary: summary)
  }

  /// The tab a page command acts on; the visible tab when omitted.
  static let tab = Param.option("tab", "tab id (default: the tab the user sees)", kind: .int)

  /// The window a window command acts on; the one the person used last when
  /// omitted (for a plugin page, its own window).
  static let window = Param.option("window", "window id, from kan window list (default: the one used last)",
                                   kind: .int)
}

/// Chrome's tab group colors, in order (KanApp maps them to colors).
public enum GroupColors {
  public static let all = ["grey", "blue", "red", "yellow", "green", "pink", "purple", "cyan", "orange"]
}

public enum CommandTable {
  /// Groups in help order, with a line each.
  public static let groups: [(name: String, summary: String)] = [
    ("app", "Kan itself"),
    ("tab", "tabs: list, open, show, close, discard"),
    ("page", "the page in a tab: navigate, read, run script, capture"),
    ("devtools", "Chrome DevTools for a tab"),
    ("group", "tab groups, as in Chrome: name, color, collapse"),
    ("history", "visited pages, recorded in kan.db"),
    ("download", "files pages downloaded, saved to the Downloads folder"),
    ("statement", "what people and agents say about pages, in kan.db; the body is the writer's"),
    ("omnibox", "the address bar's suggestions"),
    ("window", "browser windows: list, new, close, show"),
    ("panel", "the side panel: a plugin beside the page"),
    ("action", "plugins' toolbar buttons and their popups"),
    ("plugin", "plugins: how agents use them (skill), their backgrounds"),
    ("socket", "local Unix sockets that speak JSON lines (herdr, other daemons)"),
    ("cdp", "raw Chrome DevTools Protocol"),
  ]

  public static let all: [CommandSpec] = [
    CommandSpec("app.info", "About Kan",
                "version, CDP port, default browser, library (the folder for files worth keeping); the window "
                  + "(the caller's, else the one used last) with the tab it shows (as tab.list reports it), its side panel and "
                  + "attention",
                [.window], interactive: false),
    CommandSpec("app.status", "Kan Status",
                "what Kan itself uses: its processes (browser, renderers, GPU, utilities) with pid, type, memory "
                  + "(bytes, as Activity Monitor shows), cpuTime (ms since started; read twice for a rate), the tabs "
                  + "and other pages each renderer runs; kan.db's size; `at` (epoch ms) of the reading",
                interactive: false),
    CommandSpec("app.config", "Settings", "the settings file (path, values, any error); edit it to change settings",
                interactive: false),
    CommandSpec("app.plugins", "Plugins",
                "plugins: folders with index.html and manifest.json ({name, version, description?, icon?}) "
                  + "in `directory`, shown at kan://<folder name>/; their pages can run any command with "
                  + "kan.call(method, params); `skill`: the command that says how agents use one", interactive: false),
    CommandSpec("app.commands", "All Commands", "this table: every command with its parameters", interactive: false),
    CommandSpec("app.key", "Press Keys", "press a shortcut in Kan as a keyboard would",
                [.positional("keys", "e.g. cmd+t, cmd+shift+t, cmd+opt+i"), .window], interactive: false),
    CommandSpec("app.default-browser", "Make Kan the Default Browser",
                "ask macOS to make Kan the default browser (the user confirms)"),

    CommandSpec("tab.list", "List Tabs",
                "tabs of every window (or one): id, url, title, state, window, active (the one its window shows)",
                [.option("window", "only this window's tabs", kind: .int)], interactive: false),
    CommandSpec("tab.open", "New Tab", "open a tab next to the visible one; without url, a blank tab for typing",
                [.positional("url", "address, file path or search words", required: false),
                 .option("background", "do not show it", kind: .bool),
                 .option("group", "open it in this group (in its window)", kind: .int), .window], alias: "open"),
    CommandSpec("tab.show", "Show Tab", "show a tab to the user",
                [.positional("tab", "tab id", kind: .int)], alias: "show", interactive: false),
    CommandSpec("tab.close", "Close Tab", "close a tab",
                [.positional("tab", "tab id (default: visible)", kind: .int, required: false)]),
    CommandSpec("tab.reopen", "Reopen Closed Tab", "reopen the most recently closed tab (of any window) in a window",
                [.window]),
    CommandSpec("tab.next", "Select Next Tab", "show the tab to the right", [.window]),
    CommandSpec("tab.previous", "Select Previous Tab", "show the tab to the left", [.window]),
    CommandSpec("tab.select", "Select Tab", "show the tab at a position (9 = last), as Cmd+1…9",
                [.positional("index", "1-based position", kind: .int), .window], interactive: false),
    CommandSpec("tab.move", "Move Tab", "move a tab to a position (0-based, among the other tabs); between two tabs "
                  + "of a group it joins the group, as in Chrome, unless --group or --ungroup says otherwise. With "
                  + "--window, into that window as it is (no reload), out of its group, at the end without index",
                [.positional("tab", "tab id", kind: .int),
                 .positional("index", "new position (required without --window)", kind: .int, required: false),
                 .option("group", "put it in this group", kind: .int), .option("ungroup", "keep it out of groups", kind: .bool),
                 .option("window", "move it into this window", kind: .int)],
                interactive: false),
    CommandSpec("tab.search", "Search Tabs…", "find a window's open tabs by title or address; the person gets "
                  + "Chrome's search popover",
                [.positional("query", "words to match (default: all tabs)", required: false), .window]),
    CommandSpec("tab.discard", "Discard Tab",
                "free a background tab's renderer; it reloads when shown or used. Without tab: what memory "
                  + "pressure does, the least recently used tab not playing media, in a call or holding form "
                  + "input (null if none)",
                [.positional("tab", "tab id", kind: .int, required: false)]),

    CommandSpec("page.goto", "Go To", "navigate to an address, file path or search words",
                [.positional("url", "where to go"), .tab], interactive: false),
    CommandSpec("page.back", "Back", "go back", [.tab]),
    CommandSpec("page.forward", "Forward", "go forward", [.tab]),
    CommandSpec("page.reload", "Reload This Page", "reload; also recovers a crashed tab",
                [.option("hard", "bypass the cache (Force Reload)", kind: .bool), .tab]),
    CommandSpec("page.stop", "Stop", "stop loading", [.tab]),
    CommandSpec("page.zoom", "Zoom", "page zoom, per site as in Chrome",
                [.positional("zoom", "in, out or reset", kind: .choice(["in", "out", "reset"])), .tab]),
    CommandSpec("page.text", "Page Text", "url, title and visible text", [.tab], alias: "text", interactive: false),
    CommandSpec("page.eval", "Run JavaScript", "evaluate JavaScript; prints the JSON value (promises awaited)",
                [.positional("expression", "JavaScript"), .tab], interactive: false),
    CommandSpec("page.shot", "Screenshot Page", "PNG of the page viewport (works for background tabs)",
                [.positional("path", "output file"), .tab], interactive: false),
    CommandSpec("page.wait", "Wait", "keep waiting for an unresponsive page", [.tab], interactive: false),
    CommandSpec("page.kill", "End Page", "end an unresponsive page (it becomes crashed; reload to recover)", [.tab]),
    CommandSpec("page.source", "View Source", "the page's source in a new tab", [.tab]),

    CommandSpec("devtools.open", "Open DevTools", "open the tab's DevTools",
                [.positional("side", "where: right, bottom, left or window",
                             kind: .choice(["right", "bottom", "left", "window"]), required: false), .tab], interactive: false),
    CommandSpec("devtools.close", "Close DevTools", "close the tab's DevTools", [.tab], interactive: false),
    CommandSpec("devtools.toggle", "Developer Tools", "open or close the tab's DevTools", [.tab]),
    CommandSpec("devtools.inspect", "Inspect Elements", "DevTools on Elements with the element picker toggled", [.tab]),
    CommandSpec("devtools.console", "JavaScript Console", "DevTools on the Console panel", [.tab]),

    CommandSpec("group.list", "List Groups", "groups of every window (or one): id, name, color, collapsed, tabs, window",
                [.option("window", "only this window's groups", kind: .int)], interactive: false),
    CommandSpec("group.create", "Add Tab to New Group",
                "put tabs in a new group, gathered where the first one is (tabs in other windows move there)",
                [.positional("tabs", "tab ids (default: the visible tab)", kind: .ints, required: false),
                 .option("name", "group name"), .option("color", "group color", kind: .choice(GroupColors.all)),
                 .window]),
    CommandSpec("group.add", "Add Tab to Group",
                "move tabs into a group, after its last tab (tabs in other windows move to the group's)",
                [.positional("group", "group id", kind: .int),
                 .positional("tabs", "tab ids (default: the visible tab)", kind: .ints, required: false)],
                interactive: false),
    CommandSpec("group.remove", "Remove from Group", "take tabs out of their group",
                [.positional("tabs", "tab ids (default: the visible tab)", kind: .ints, required: false)]),
    CommandSpec("group.move", "Move Group", "move a whole group; index counts ungrouped tabs and groups, without this "
                  + "one. With --window, into that window as it is (no reload), keeping its name, color and collapse",
                [.positional("group", "group id", kind: .int), .positional("index", "new position", kind: .int),
                 .option("window", "move it into this window", kind: .int)],
                interactive: false),
    CommandSpec("group.rename", "Rename Group", "name a group",
                [.positional("group", "group id", kind: .int), .positional("name", "new name (empty: none)", required: false)],
                interactive: false),
    CommandSpec("group.color", "Group Color", "color a group",
                [.positional("group", "group id", kind: .int),
                 .positional("color", "a Chrome group color", kind: .choice(GroupColors.all))], interactive: false),
    CommandSpec("group.collapse", "Collapse Group", "fold a group into its name; the visible tab moves out of it",
                [.positional("group", "group id", kind: .int)], interactive: false),
    CommandSpec("group.expand", "Expand Group", "show a collapsed group's tabs again",
                [.positional("group", "group id", kind: .int)], interactive: false),
    CommandSpec("group.ungroup", "Ungroup", "dissolve a group; its tabs stay open",
                [.positional("group", "group id", kind: .int)], interactive: false),
    CommandSpec("group.close", "Close Group", "close a group and all its tabs",
                [.positional("group", "group id", kind: .int)], interactive: false),

    CommandSpec("download.list", "Downloads",
                "this run's downloads, newest first: id, url, path (the file), name, state "
                  + "(downloading | done | canceled | failed), received and total bytes, tab (whose page started it), "
                  + "started and ended (epoch ms)", interactive: false),
    CommandSpec("history.search", "Search History", "visits, newest first",
                [.positional("query", "words in the title or address (any language)", required: false),
                 .option("url", "only visits to this page"),
                 .option("resource", "only visits to pages of this resource (id, from history resources)", kind: .int),
                 .option("by", "human, agent or agent:<name>"),
                 .option("how", "typed, link, search, bookmark, form, external, back_forward, agent"),
                 .option("since", "from this time (Unix ms)", kind: .int),
                 .option("until", "before this time (Unix ms)", kind: .int),
                 .option("limit", "at most this many (default 50)", kind: .int)], interactive: false),
    CommandSpec("history.graph", "History Graph",
                "pages visited and how one led to another (link: same tab, tab: opened in a new tab), "
                  + "around a page or for a time range; searches and back/forward folded away",
                [.option("url", "center on this page"),
                 .option("tab", "center on the page this tab shows", kind: .int),
                 .option("depth", "steps from the center, either direction (default 2)", kind: .int),
                 .option("since", "from this time (Unix ms; default: start of today)", kind: .int),
                 .option("until", "before this time (Unix ms)", kind: .int),
                 .option("by", "human, agent or agent:<name>")], interactive: false),
    CommandSpec("history.time", "History Time",
                "where time went: pages or sites by time actively looked at (Kan in front, the page visible, "
                  + "the person present), most first",
                [.option("since", "from this time (Unix ms; default: start of today)", kind: .int),
                 .option("until", "before this time (Unix ms)", kind: .int),
                 .option("per", "page, host or resource (default page)"),
                 .option("by", "human, agent or agent:<name>"),
                 .option("limit", "at most this many (default 20)", kind: .int)], interactive: false),
    CommandSpec("history.resources", "History Resources",
                "what pages are part of (a repository, a workspace, a project), found from addresses: "
                  + "by latest visit, with page and visit counts",
                [.positional("query", "words in the address or title", required: false),
                 .option("url", "the resources this page is part of"),
                 .option("tab", "the resources of the page this tab shows", kind: .int),
                 .option("since", "last visited from this time (Unix ms)", kind: .int),
                 .option("limit", "at most this many (default 50)", kind: .int)], interactive: false),
    CommandSpec("history.delete", "Remove from History", "forget a page and all its visits",
                [.positional("url", "the page's address")], interactive: false),
    CommandSpec("history.stats", "History Stats", "page and visit counts per source", interactive: false),
    CommandSpec("history.import", "Import Chrome History", "import a Chrome profile's history; again adds only new visits",
                [.positional("profile", "Chrome profile directory (default Default)", required: false)], interactive: false),

    CommandSpec("statement.add", "Add Statement",
                "say something about a page: a kind you name (e.g. marks.layer) and a JSON body whose shape "
                  + "that kind's plugin defines; Kan records who and when, and tells plugins (statement.changed)",
                [.positional("kind", "lowercase words joined by dots, e.g. marks.layer"),
                 .positional("body", "JSON object", kind: .json),
                 .option("url", "the page (default: the page --tab or the user's tab shows)"),
                 .tab,
                 .option("anchor", "where on the page, as a JSON object (the kind's own shape)", kind: .json)],
                interactive: false),
    CommandSpec("statement.list", "List Statements", "what was said, newest first, with author, time and targets",
                [.option("kind", "only this kind"),
                 .option("url", "only about this page (its #fragment ignored)"),
                 .option("tab", "only about the page this tab shows", kind: .int),
                 .option("by", "human, agent, agent:<name> or plugin:<id>"),
                 .option("limit", "at most this many (default 100)", kind: .int)], interactive: false),
    CommandSpec("statement.update", "Update Statement", "replace a statement's body; its author, time and page stay",
                [.positional("id", "statement id", kind: .int),
                 .positional("body", "JSON object", kind: .json)], interactive: false),
    CommandSpec("statement.delete", "Delete Statement", "delete a statement",
                [.positional("id", "statement id", kind: .int)], interactive: false),

    CommandSpec("omnibox.suggest", "Suggest", "what the address bar suggests for this text, ranked as shown: "
                  + "inline completion and rows (address, search, open tab, command, history); start with > for commands",
                [.positional("text", "what the person typed"), .window], interactive: false),

    CommandSpec("window.list", "List Windows",
                "windows, the one used last first: id, current, active (the tab it shows), tabs, groups",
                interactive: false),
    CommandSpec("window.new", "New Window",
                "open a window: with a url or a blank tab, or with tabs or a group moved from other windows as "
                  + "they are (no reload); it becomes the one used last",
                [.positional("url", "address, file path or search words", required: false),
                 .option("tabs", "move these tabs into it", kind: .ints),
                 .option("group", "move this whole group into it", kind: .int)]),
    CommandSpec("window.close", "Close Window",
                "close a window and its tabs (Reopen Closed Tab brings them back); the last window quits Kan, "
                  + "keeping its tabs for next time",
                [.window]),
    CommandSpec("window.show", "Show Window", "bring a window to the front; it becomes the one used last",
                [.positional("window", "window id", kind: .int)], interactive: false),
    CommandSpec("window.shot", "Screenshot Window", "PNG of a whole Kan window as the user sees it",
                [.positional("path", "output file"), .window], interactive: false),
    CommandSpec("window.address", "Open Location…", "put the cursor in the address bar", [.window]),
    CommandSpec("window.tabs-vertical", "Show Tabs Vertically",
                "tabs in a sidebar on the left, or back in the strip (every window)",
                [.option("on", "true or false (default: switch)", kind: .bool)]),
    CommandSpec("window.tabs-collapse", "Collapse Vertical Tabs",
                "the tab sidebar as a narrow column of icons, or full width (every window)",
                [.option("on", "true or false (default: switch)", kind: .bool)]),

    CommandSpec("panel.open", "Open Side Panel",
                "show a plugin's side panel right of the page (default: the one used last, else side_panel "
                  + "in config.json); "
                  + "it stays while tabs change, and its commands act on the tab its window shows",
                [.positional("plugin", "plugin id, from kan app plugins", required: false), .window],
                interactive: false),
    CommandSpec("panel.close", "Close Side Panel", "hide the side panel", [.window], interactive: false),
    CommandSpec("panel.toggle", "Show Side Panel",
                "open or close the side panel; with plugin: close it if it shows that plugin, else show that "
                  + "plugin (its manifest's side_panel.shortcut runs this)",
                [.option("plugin", "plugin id, from kan app plugins"), .window]),

    CommandSpec("action.toggle", "Show Plugin Popup",
                "open or close the popup under a plugin's toolbar button (its manifest's \"action\"; "
                  + "action.shortcut runs this)",
                [.positional("plugin", "plugin id, from kan app plugins"), .window], interactive: false),
    CommandSpec("action.busy", "Plugin Is Busy",
                "for a plugin's popup page: while busy, closing the popup only hides it and the page works on, "
                  + "with a dot on its button",
                [.positional("on", "true while there is work to go on with", kind: .bool)], interactive: false),

    CommandSpec("plugin.skill", "Plugin Skill",
                "how agents use a plugin: the markdown its manifest names (\"skill\": \"SKILL.md\"); "
                  + "read it before using the plugin",
                [.positional("plugin", "plugin id, from kan app plugins")], interactive: false),
    CommandSpec("plugin.run", "Run Plugin Background",
                "run a plugin's background once on an event, with real effects (to try it on a running Kan); "
                  + "replies when it finishes, with ms and error",
                [.positional("plugin", "plugin id, from kan app plugins"),
                 .positional("event", "the event as JSON, e.g. {\"type\": \"tab.created\", \"tab\": {…}}",
                             kind: .json)], interactive: false),

    CommandSpec("socket.request", "Socket Request",
                "send one JSON line to a local Unix socket and reply with the first line it answers (as JSON "
                  + "when it is JSON); a connection per request. A plugin page reaches only the sockets its "
                  + "manifest lists (\"sockets\": [\"~/.config/herdr/herdr.sock\"]); --timeout bounds the wait",
                [.positional("path", "socket path, absolute or ~/…"),
                 .positional("message", "the JSON value to send, e.g. {\"method\": \"ping\"}", kind: .json)],
                interactive: false),

    CommandSpec("cdp.call", "DevTools Protocol", "raw Chrome DevTools Protocol call",
                [.positional("method", "e.g. Network.getCookies"),
                 .positional("params", "JSON object", kind: .json, required: false), .tab], interactive: false),
  ]

  public static let byName: [String: CommandSpec] = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
  public static let byAlias: [String: CommandSpec] =
    Dictionary(uniqueKeysWithValues: all.compactMap { spec in spec.alias.map { ($0, spec) } })

  /// Parameters every request may carry.
  public static let common: [Param] = [
    .option("timeout", "give up on page calls after this many ms (default 30000)", kind: .int),
    .option("actor", "name of the calling agent, recorded in history as agent:<name>"),
  ]

  /// Check names and types; returns the parameters with values converted
  /// (JSON numbers to Int, "true" to Bool) or an error message.
  public static func validate(_ spec: CommandSpec, _ params: [String: Any]) -> Result<[String: Any], ValidationError> {
    var out: [String: Any] = [:]
    let known = spec.params + common
    for (key, value) in params {
      guard let param = known.first(where: { $0.name == key }) else {
        return .failure(ValidationError("\(spec.name) has no parameter \(key)"))
      }
      switch param.kind {
      case .string:
        guard let s = value as? String else { return .failure(ValidationError("\(key) must be a string")) }
        out[key] = s
      case .int:
        // JSON true/false also bridge to NSNumber, and 0/1 pass `is Bool`.
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { out[key] = n.intValue }
        else if let s = value as? String, let n = Int(s) { out[key] = n }
        else { return .failure(ValidationError("\(key) must be a number")) }
      case .bool:
        if let b = value as? Bool { out[key] = b }
        else if let s = value as? String, ["true", "false"].contains(s) { out[key] = s == "true" }
        else { return .failure(ValidationError("\(key) must be true or false")) }
      case .json:
        out[key] = value
      case .ints:
        let items: [Any] = (value as? [Any]) ?? (value as? String).map { s in
          s.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
        } ?? [value]
        var ids: [Int] = []
        for item in items {
          if let n = item as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { ids.append(n.intValue) }
          else if let s = item as? String, let n = Int(s.hasPrefix("t") ? String(s.dropFirst()) : s) { ids.append(n) }
          else { return .failure(ValidationError("\(key) must be tab ids, e.g. 3,5,7")) }
        }
        out[key] = ids
      case .choice(let choices):
        guard let s = value as? String, choices.contains(s) else {
          return .failure(ValidationError("\(key) must be one of: \(choices.joined(separator: ", "))"))
        }
        out[key] = s
      }
    }
    for param in spec.params where param.required && out[param.name] == nil {
      return .failure(ValidationError("\(spec.name) needs \(param.name)"))
    }
    return .success(out)
  }

  public struct ValidationError: Error {
    public let message: String
    init(_ message: String) { self.message = message }
  }

  /// The table as JSON-friendly data (app.commands).
  public static var json: [[String: Any]] {
    all.map { spec in
      var entry: [String: Any] = ["name": spec.name, "title": spec.title, "summary": spec.summary]
      entry["params"] = spec.params.map { p -> [String: Any] in
        var d: [String: Any] = ["name": p.name, "required": p.required, "positional": p.positional, "summary": p.summary]
        switch p.kind {
        case .string: d["type"] = "string"
        case .int: d["type"] = "int"
        case .bool: d["type"] = "bool"
        case .json: d["type"] = "json"
        case .choice(let c): d["type"] = "choice"; d["choices"] = c
        case .ints: d["type"] = "ints"
        }
        return d
      }
      if let alias = spec.alias { entry["alias"] = alias }
      return entry
    }
  }
}
