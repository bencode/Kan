import Foundation
import KanRPC
import SQLite3

/// Kan's own data, starting with history: `<data dir>/kan.db`.
///
/// Kan keeps connections, not content (priv/design/data-model.md): `pages`
/// holds one row per URL, `visits` one row per visit with how it happened and
/// who opened it, and `statements` holds what people and agents say about
/// pages (tags for now). Times are Unix milliseconds.
final class KanDB {
  static let schemaVersion = 1

  let path: String
  private(set) var handle: OpaquePointer?

  init(path: String = KanRPC.supportDirectory.appendingPathComponent("kan.db").path) throws {
    self.path = path
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                            withIntermediateDirectories: true)
    guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
      throw DBError("open \(path): \(String(cString: sqlite3_errmsg(handle)))")
    }
    sqlite3_busy_timeout(handle, 5000)
    try exec("PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;")
    try migrate()
  }

  deinit { sqlite3_close_v2(handle) }

  private func migrate() throws {
    // No meta table yet means a new database (version 0).
    let version = (try? scalar("SELECT value FROM meta WHERE key = 'schema'")).flatMap { $0 }.flatMap { Int($0) } ?? 0
    guard version < KanDB.schemaVersion else { return }
    try transaction { try exec(KanDB.schema) }
  }

  static let schema = """
    CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);

    CREATE TABLE IF NOT EXISTS pages (
      id           INTEGER PRIMARY KEY,
      url          TEXT NOT NULL UNIQUE,
      title        TEXT NOT NULL DEFAULT '',
      lang         TEXT,
      visit_count  INTEGER NOT NULL DEFAULT 0,
      typed_count  INTEGER NOT NULL DEFAULT 0,
      last_visit   INTEGER,
      hidden       INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE IF NOT EXISTS visits (
      id           INTEGER PRIMARY KEY,
      page_id      INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE,
      time         INTEGER NOT NULL,
      actor        TEXT NOT NULL,
      how          TEXT NOT NULL,
      from_visit   INTEGER REFERENCES visits(id) ON DELETE SET NULL,
      opener_visit INTEGER REFERENCES visits(id) ON DELETE SET NULL,
      search       TEXT,
      tab          INTEGER,
      source       TEXT NOT NULL,
      source_id    INTEGER,
      UNIQUE (source, source_id)
    );
    CREATE INDEX IF NOT EXISTS visits_by_page ON visits (page_id, time);
    CREATE INDEX IF NOT EXISTS visits_by_time ON visits (time);

    CREATE VIRTUAL TABLE IF NOT EXISTS pages_search USING fts5 (
      title, url, content = 'pages', content_rowid = 'id', tokenize = 'trigram');
    CREATE TRIGGER IF NOT EXISTS pages_search_insert AFTER INSERT ON pages BEGIN
      INSERT INTO pages_search (rowid, title, url) VALUES (new.id, new.title, new.url);
    END;
    CREATE TRIGGER IF NOT EXISTS pages_search_delete AFTER DELETE ON pages BEGIN
      INSERT INTO pages_search (pages_search, rowid, title, url) VALUES ('delete', old.id, old.title, old.url);
    END;
    CREATE TRIGGER IF NOT EXISTS pages_search_update AFTER UPDATE OF title, url ON pages
    WHEN old.title IS NOT new.title OR old.url IS NOT new.url BEGIN
      INSERT INTO pages_search (pages_search, rowid, title, url) VALUES ('delete', old.id, old.title, old.url);
      INSERT INTO pages_search (rowid, title, url) VALUES (new.id, new.title, new.url);
    END;

    CREATE TABLE IF NOT EXISTS statements (
      id       INTEGER PRIMARY KEY,
      author   TEXT NOT NULL,
      time     INTEGER NOT NULL,
      kind     TEXT NOT NULL,
      body     TEXT NOT NULL,
      purpose  TEXT
    );
    CREATE TABLE IF NOT EXISTS statement_targets (
      statement_id INTEGER NOT NULL REFERENCES statements(id) ON DELETE CASCADE,
      url          TEXT NOT NULL,
      anchor       TEXT
    );
    CREATE INDEX IF NOT EXISTS statements_by_kind ON statements (kind, body);
    CREATE INDEX IF NOT EXISTS targets_by_url ON statement_targets (url);

    INSERT OR REPLACE INTO meta (key, value) VALUES ('schema', '1');
    """

  // MARK: SQL helpers

  struct DBError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
  }

  func exec(_ sql: String) throws {
    var error: UnsafeMutablePointer<CChar>?
    guard sqlite3_exec(handle, sql, nil, nil, &error) == SQLITE_OK else {
      let message = error.map { String(cString: $0) } ?? "unknown"
      sqlite3_free(error)
      throw DBError(message)
    }
  }

  func transaction(_ body: () throws -> Void) throws {
    try exec("BEGIN IMMEDIATE")
    do {
      try body()
      try exec("COMMIT")
    } catch {
      try? exec("ROLLBACK")
      throw error
    }
  }

  /// A prepared statement; values bind by position (Int, Int64, Double,
  /// String, Bool, nil).
  final class Statement {
    private var stmt: OpaquePointer?
    private let db: KanDB

    init(_ db: KanDB, _ sql: String) throws {
      self.db = db
      guard sqlite3_prepare_v2(db.handle, sql, -1, &stmt, nil) == SQLITE_OK else {
        throw DBError("\(String(cString: sqlite3_errmsg(db.handle))) in: \(sql)")
      }
    }

    deinit { sqlite3_finalize(stmt) }

    @discardableResult
    func bind(_ values: [Any?]) -> Statement {
      sqlite3_reset(stmt)
      sqlite3_clear_bindings(stmt)
      let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      for (i, value) in values.enumerated() {
        let index = Int32(i + 1)
        switch value {
        case let v as Int: sqlite3_bind_int64(stmt, index, Int64(v))
        case let v as Int64: sqlite3_bind_int64(stmt, index, v)
        case let v as Bool: sqlite3_bind_int64(stmt, index, v ? 1 : 0)
        case let v as Double: sqlite3_bind_double(stmt, index, v)
        case let v as String: sqlite3_bind_text(stmt, index, v, -1, transient)
        default: sqlite3_bind_null(stmt, index)
        }
      }
      return self
    }

    /// Run to completion; returns the last inserted row id.
    @discardableResult
    func run() throws -> Int64 {
      let rc = sqlite3_step(stmt)
      guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
        throw DBError(String(cString: sqlite3_errmsg(db.handle)))
      }
      return sqlite3_last_insert_rowid(db.handle)
    }

    /// Rows as dictionaries keyed by column name.
    func rows() throws -> [[String: Any]] {
      var result: [[String: Any]] = []
      while true {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { break }
        guard rc == SQLITE_ROW else { throw DBError(String(cString: sqlite3_errmsg(db.handle))) }
        var row: [String: Any] = [:]
        for c in 0..<sqlite3_column_count(stmt) {
          let name = String(cString: sqlite3_column_name(stmt, c))
          switch sqlite3_column_type(stmt, c) {
          case SQLITE_INTEGER: row[name] = sqlite3_column_int64(stmt, c)
          case SQLITE_FLOAT: row[name] = sqlite3_column_double(stmt, c)
          case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(stmt, c))
          default: break
          }
        }
        result.append(row)
      }
      return result
    }
  }

  func prepare(_ sql: String) throws -> Statement { try Statement(self, sql) }

  func scalar(_ sql: String, _ values: [Any?] = []) throws -> String? {
    try prepare(sql).bind(values).rows().first?.values.first.map { "\($0)" }
  }
}

/// History on top of kan.db: what was visited, how, and by whom.
final class History {
  /// How a visit came about (visits.how).
  enum How: String {
    case typed, link, search, bookmark, form, external, agent
    /// A restored tab: Kan marks the navigation so it is not recorded.
    case restore
    case backForward = "back_forward"

    /// From a Chromium page transition (the same values in CEF and in Chrome's
    /// history): core type in the low byte, flags above. nil for what is not
    /// a visit of its own: subframes and reloads.
    init?(transition: Int64) {
      if transition & 0x0100_0000 != 0 { self = .backForward; return }  // FORWARD_BACK flag
      switch transition & 0xFF {
      case 0: self = .link
      case 1: self = .typed
      case 2: self = .bookmark
      case 5, 9, 10: self = .search  // generated, keyword
      case 6: self = .external       // auto top-level: another app, startup
      case 7: self = .form
      default: return nil            // 3, 4 subframes; 8 reload
      }
    }
  }

  let db: KanDB
  private let upsertPage: KanDB.Statement
  private let insertVisit: KanDB.Statement
  private let updateCounts: KanDB.Statement
  private let updateTitle: KanDB.Statement

  init(db: KanDB) throws {
    self.db = db
    // The title arrives later (setTitle); a known page keeps its old one meanwhile.
    upsertPage = try db.prepare("""
      INSERT INTO pages (url) VALUES (?1) ON CONFLICT (url) DO UPDATE SET url = url RETURNING id
      """)
    insertVisit = try db.prepare("""
      INSERT INTO visits (page_id, time, actor, how, from_visit, opener_visit, search, tab, source)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'kan')
      """)
    updateCounts = try db.prepare("""
      UPDATE pages SET visit_count = visit_count + 1, typed_count = typed_count + ?2,
        last_visit = MAX(COALESCE(last_visit, 0), ?3) WHERE id = ?1
      """)
    updateTitle = try db.prepare("UPDATE pages SET title = ?2 WHERE url = ?1 AND title <> ?2")
  }

  /// Only real pages: not about:, devtools, view-source, data: and the like.
  static func isRecorded(_ url: String) -> Bool {
    url.hasPrefix("https://") || url.hasPrefix("http://") || url.hasPrefix("file://")
  }

  /// Same scheme, host and path: only the query or fragment differ.
  static func samePage(_ a: String, _ b: String) -> Bool {
    guard let x = URLComponents(string: a), let y = URLComponents(string: b) else { return a == b }
    return x.scheme == y.scheme && x.host == y.host && x.port == y.port && x.path == y.path
  }

  /// The query of a search results page on a common engine, if `url` is one.
  static func searchTerms(in url: String) -> String? {
    guard let components = URLComponents(string: url), let host = components.host else { return nil }
    let key: String
    switch true {
    case host.hasSuffix("google.com") && components.path == "/search": key = "q"
    case host.hasSuffix("bing.com") && components.path == "/search": key = "q"
    case host.hasSuffix("duckduckgo.com"): key = "q"
    case host.hasSuffix("baidu.com") && components.path == "/s": key = "wd"
    default: return nil
    }
    return components.queryItems?.first { $0.name == key }?.value.flatMap { $0.isEmpty ? nil : $0 }
  }

  /// Record a visit; returns its id. Counts on the page are kept in step.
  @discardableResult
  func record(url: String, how: How, actor: String, fromVisit: Int64?, openerVisit: Int64?,
              tab: Int, time: Date = Date()) -> Int64? {
    let ms = Int64(time.timeIntervalSince1970 * 1000)
    do {
      var visit: Int64 = 0
      try db.transaction {
        guard let page = try upsertPage.bind([url]).rows().first?["id"] as? Int64 else { return }
        visit = try insertVisit.bind([page, ms, actor, how.rawValue, fromVisit, openerVisit,
                                      History.searchTerms(in: url), tab]).run()
        try updateCounts.bind([page, how == .typed ? 1 : 0, ms]).run()
      }
      return visit
    } catch {
      NSLog("[kan] history: \(error)")
      return nil
    }
  }

  /// Pages get their title after they start loading.
  func setTitle(_ title: String, for url: String) {
    guard !title.isEmpty else { return }
    _ = try? updateTitle.bind([url, title]).run()
  }

  /// Visits, newest first. `query` matches title or URL (any language; 1–2
  /// characters fall back to a substring scan). Filters by actor, how and
  /// time range when given.
  func search(query: String?, actor: String?, how: String?, since: Int64?, until: Int64?,
              limit: Int) throws -> [[String: Any]] {
    var conditions: [String] = []
    var values: [Any?] = []
    if let query, !query.isEmpty {
      if query.count >= 3 {
        conditions.append("p.id IN (SELECT rowid FROM pages_search WHERE pages_search MATCH ?)")
        values.append("\"" + query.replacingOccurrences(of: "\"", with: "\"\"") + "\"")
      } else {
        conditions.append("(p.title LIKE ? OR p.url LIKE ?)")
        values += ["%\(query)%", "%\(query)%"]
      }
    }
    History.filter(actor: actor, &conditions, &values)
    if let how { conditions.append("v.how = ?"); values.append(how) }
    if let since { conditions.append("v.time >= ?"); values.append(since) }
    if let until { conditions.append("v.time < ?"); values.append(until) }
    let sql = """
      SELECT v.id, v.time, p.url, p.title, v.actor, v.how, v.search, v.source, v.from_visit, v.tab
      FROM visits v JOIN pages p ON p.id = v.page_id
      \(conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND "))
      ORDER BY v.time DESC LIMIT ?
      """
    return try db.prepare(sql).bind(values + [limit]).rows()
  }

  /// `--by`: human, agent (any agent) or agent:<name>.
  private static func filter(actor: String?, _ conditions: inout [String], _ values: inout [Any?]) {
    guard let actor else { return }
    if actor == "agent" {
      conditions.append("v.actor LIKE 'agent%'")
    } else {
      conditions.append("v.actor = ?")
      values.append(actor)
    }
  }

  // MARK: Graph

  /// The page graph of visits in `[since, until)`: pages are nodes, and an
  /// edge says the person (or agent) went from one page to another, in the
  /// same tab (`link`) or into a new one (`tab`). With a `center`, only pages
  /// within `depth` steps of it, either direction. De-noised, in this order:
  /// - hidden pages (sign-in redirects) and search result pages are not
  ///   nodes; paths go through them, and a search keeps its terms on the
  ///   edge (or on the page, when the search started the trail);
  /// - back/forward visits are returns, not paths: they add no edge;
  /// - repeated visits to a page are one node, repeated steps one edge;
  /// - steps from a page to itself (reloads, in-page rewrites) are dropped.
  func graph(center: String?, depth: Int, since: Int64, until: Int64?, actor: String?,
             limit: Int = 300) throws -> [String: Any] {
    var conditions = ["v.time >= ?"]
    var values: [Any?] = [since]
    if let until { conditions.append("v.time < ?"); values.append(until) }
    History.filter(actor: actor, &conditions, &values)
    let visits = try self.visits(where: conditions.joined(separator: " AND "), values)

    // Referrers can lie outside the range or the filter (a trail that
    // started yesterday): fetch them, and what they came from in turn when
    // they are hidden or searches, a few steps at most.
    var known = Dictionary(visits.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var missing = Set(visits.compactMap(\.referrer)).subtracting(known.keys)
    for _ in 0..<4 where !missing.isEmpty {
      let more = try self.visits(where: "v.id IN (\(missing.map(String.init).joined(separator: ",")))", [])
      for visit in more { known[visit.id] = visit }
      missing = Set(more.filter(\.passThrough).compactMap(\.referrer)).subtracting(known.keys)
    }

    var nodes: [Int64: Node] = [:]
    var edges: [EdgeKey: Edge] = [:]
    func node(_ visit: GraphVisit) -> Node {
      nodes[visit.page] ?? Node(id: visit.page, url: visit.url, title: visit.title)
    }
    for visit in visits where !visit.passThrough {
      var n = node(visit)
      n.add(visit)
      nodes[visit.page] = n
      guard visit.how != History.How.backForward.rawValue else { continue }
      // Walk back through searches and hidden pages to the page it came from.
      var kind = visit.fromVisit != nil ? "link" : "tab"
      var search: String?
      var from = visit.referrer.flatMap { known[$0] }
      while let step = from, step.passThrough {
        search = step.search ?? search
        if step.fromVisit == nil, step.openerVisit != nil { kind = "tab" }
        from = step.referrer.flatMap { known[$0] }
      }
      guard let from else {
        if let search { nodes[visit.page]?.searched = search }
        continue
      }
      guard from.page != visit.page else { continue }
      if nodes[from.page] == nil { nodes[from.page] = node(from) }
      let key = EdgeKey(from: from.page, to: visit.page, kind: kind)
      var edge = edges[key] ?? Edge(first: visit.time)
      edge.count += 1
      edge.search = search ?? edge.search
      edges[key] = edge
    }

    // Which pages to return: around the center, nearest first, or the most
    // recent ones; at most `limit`.
    var keep: [Int64]
    var centerId: Int64?
    if let center {
      guard let id = try db.scalar("SELECT id FROM pages WHERE url = ?", [center]).flatMap({ Int64($0) }) else {
        throw KanDB.DBError("not in history: \(center)")
      }
      centerId = id
      if nodes[id] == nil {
        let page = try db.prepare("SELECT url, title FROM pages WHERE id = ?").bind([id]).rows().first
        nodes[id] = Node(id: id, url: page?["url"] as? String ?? center, title: page?["title"] as? String ?? "")
      }
      var neighbours: [Int64: [Int64]] = [:]
      for key in edges.keys.sorted(by: { edges[$0]!.first < edges[$1]!.first }) {
        neighbours[key.from, default: []].append(key.to)
        neighbours[key.to, default: []].append(key.from)
      }
      keep = [id]
      var seen: Set<Int64> = [id]
      var frontier = [id]
      for _ in 0..<max(depth, 0) {
        frontier = frontier.flatMap { neighbours[$0] ?? [] }.filter { seen.insert($0).inserted }
        keep += frontier
      }
    } else {
      keep = nodes.values.sorted { $0.last > $1.last }.map(\.id)
    }
    let truncated = keep.count > limit
    let kept = Set(keep.prefix(limit))

    let nodeList = kept.compactMap { nodes[$0] }.sorted { ($0.first, $0.id) < ($1.first, $1.id) }
    let edgeList = edges.filter { kept.contains($0.key.from) && kept.contains($0.key.to) }
      .sorted { ($0.value.first, $0.key.from, $0.key.to) < ($1.value.first, $1.key.from, $1.key.to) }
    var result: [String: Any] = [
      "since": since, "until": until ?? Int64(Date().timeIntervalSince1970 * 1000), "truncated": truncated,
      "nodes": nodeList.map(\.json),
      "edges": edgeList.map { key, edge in
        var json: [String: Any] = ["from": key.from, "to": key.to, "kind": key.kind,
                                   "count": edge.count, "first": edge.first]
        if let search = edge.search { json["search"] = search }
        return json
      },
    ]
    if let centerId { result["center"] = centerId }
    return result
  }

  /// A visit as the graph needs it.
  private struct GraphVisit {
    let id, page, time: Int64
    let url, title, actor, how: String
    let search: String?
    let fromVisit, openerVisit: Int64?
    let hidden: Bool
    /// The visit it was reached from, in the same tab or from the opener.
    var referrer: Int64? { fromVisit ?? openerVisit }
    /// Not a node of its own: paths go through it.
    var passThrough: Bool { search != nil || hidden }
  }

  private func visits(where condition: String, _ values: [Any?]) throws -> [GraphVisit] {
    let sql = """
      SELECT v.id, v.page_id, v.time, v.actor, v.how, v.search, v.from_visit, v.opener_visit,
             p.url, p.title, p.hidden
      FROM visits v JOIN pages p ON p.id = v.page_id WHERE \(condition) ORDER BY v.time
      """
    return try db.prepare(sql).bind(values).rows().map { row in
      GraphVisit(id: row["id"] as? Int64 ?? 0, page: row["page_id"] as? Int64 ?? 0, time: row["time"] as? Int64 ?? 0,
                 url: row["url"] as? String ?? "", title: row["title"] as? String ?? "",
                 actor: row["actor"] as? String ?? "", how: row["how"] as? String ?? "",
                 search: row["search"] as? String, fromVisit: row["from_visit"] as? Int64,
                 openerVisit: row["opener_visit"] as? Int64, hidden: (row["hidden"] as? Int64 ?? 0) != 0)
    }
  }

  private struct Node {
    let id: Int64
    let url, title: String
    var visits = 0
    var first = Int64.max, last: Int64 = 0
    var actors: [String] = []
    var searched: String?

    init(id: Int64, url: String, title: String) {
      self.id = id
      self.url = url
      self.title = title
    }

    mutating func add(_ visit: GraphVisit) {
      visits += 1
      first = min(first, visit.time)
      last = max(last, visit.time)
      if !actors.contains(visit.actor) { actors.append(visit.actor) }
    }

    var json: [String: Any] {
      var json: [String: Any] = ["id": id, "url": url, "title": title, "visits": visits, "by": actors]
      // A page only reached from outside the range has no visits in it.
      if visits > 0 { json["first"] = first; json["last"] = last }
      if let searched { json["searched"] = searched }
      return json
    }
  }

  private struct EdgeKey: Hashable {
    let from, to: Int64
    let kind: String
  }

  private struct Edge {
    let first: Int64
    var count = 0
    var search: String?
  }

  /// A page that may be suggested in the address bar.
  struct Candidate {
    let url: String
    let title: String
    let visitCount: Int
    let typedCount: Int
    let lastVisit: Int64
  }

  /// Pages whose title or address contains every word of `text` (any
  /// language), plus pages whose address starts with it, for the address
  /// bar to rank. Hidden pages (sign-in redirects) are left out.
  func candidates(_ text: String, limit: Int = 300) throws -> [Candidate] {
    var conditions: [String] = []
    var values: [Any?] = []
    for word in text.lowercased().split(separator: " ").map(String.init) {
      if word.count >= 3 {
        conditions.append("id IN (SELECT rowid FROM pages_search WHERE pages_search MATCH ?)")
        values.append("\"" + word.replacingOccurrences(of: "\"", with: "\"\"") + "\"")
      } else {
        conditions.append("(url LIKE ? OR title LIKE ?)")
        values += ["%\(word)%", "%\(word)%"]
      }
    }
    guard !conditions.isEmpty else { return [] }
    let sql = """
      SELECT url, title, visit_count, typed_count, last_visit FROM pages
      WHERE hidden = 0 AND last_visit IS NOT NULL AND \(conditions.joined(separator: " AND "))
      ORDER BY typed_count * 20 + visit_count DESC, last_visit DESC LIMIT ?
      """
    return try db.prepare(sql).bind(values + [limit]).rows().map { row in
      Candidate(url: row["url"] as? String ?? "", title: row["title"] as? String ?? "",
                visitCount: Int(row["visit_count"] as? Int64 ?? 0), typedCount: Int(row["typed_count"] as? Int64 ?? 0),
                lastVisit: row["last_visit"] as? Int64 ?? 0)
    }
  }

  /// Forget a page and all its visits (Shift+Delete on a suggestion, as in
  /// Chrome). Returns whether it was in history.
  @discardableResult
  func delete(url: String) throws -> Bool {
    try db.prepare("DELETE FROM pages WHERE url = ?").bind([url]).run()
    return sqlite3_changes(db.handle) > 0
  }

  /// Page and visit totals per source.
  func stats() throws -> [String: Any] {
    let pages = try db.scalar("SELECT COUNT(*) FROM pages") ?? "0"
    let sources = try db.prepare("SELECT source, COUNT(*) AS visits FROM visits GROUP BY source").bind([]).rows()
    return ["pages": Int(pages) ?? 0, "sources": sources, "path": db.path]
  }
}
