import Foundation
import KanRPC
import SQLite3

/// Kan's own data, starting with history: `<data dir>/kan.db`.
///
/// Kan keeps connections, not content (priv/design/data-model.md): `pages`
/// holds one row per URL, `visits` one row per visit with how it happened and
/// who opened it, `resources` what pages are part of (a repository, a
/// project; `page_resources` links them, many to many), and `statements`
/// holds what people and agents say about pages (tags for now). Times are
/// Unix milliseconds.
final class KanDB {
  static let schemaVersion = 4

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

  /// A new database gets `schema`, the latest; one made by an older Kan runs
  /// each migration after its version, in order. All in one transaction.
  private func migrate() throws {
    // No meta table yet means a new database (version 0); any other error
    // stops here rather than treating an old database as new.
    let hasMeta = try scalar("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'meta'") != "0"
    let version = hasMeta ? try scalar("SELECT value FROM meta WHERE key = 'schema'").flatMap { Int($0) } ?? 0 : 0
    guard version < KanDB.schemaVersion else { return }
    try transaction {
      if version == 0 {
        try exec(KanDB.schema)
      } else {
        for step in version + 1...KanDB.schemaVersion {
          guard let sql = KanDB.migrations[step] else { throw DBError("no migration to schema \(step)") }
          try exec(sql)
        }
      }
      try exec("INSERT OR REPLACE INTO meta (key, value) VALUES ('schema', '\(KanDB.schemaVersion)')")
    }
  }

  /// SQL that brings a database from version n - 1 to n. `schema` must
  /// create the same tables directly.
  static let migrations: [Int: String] = [
    // Time the person looked at the visit (ActiveTime); NULL: not known.
    2: "ALTER TABLE visits ADD COLUMN active_ms INTEGER;",
    // Walk forward from a visit to the visits it led to (History.graph).
    3: """
      CREATE INDEX IF NOT EXISTS visits_by_from ON visits (from_visit) WHERE from_visit IS NOT NULL;
      CREATE INDEX IF NOT EXISTS visits_by_opener ON visits (opener_visit) WHERE opener_visit IS NOT NULL;
      """,
    // What pages are part of (Resources.swift); filled in the background
    // when Kan opens the database (History.classifyAll).
    4: """
      CREATE TABLE IF NOT EXISTS resources (
        id     INTEGER PRIMARY KEY,
        url    TEXT NOT NULL UNIQUE
      );
      CREATE TABLE IF NOT EXISTS page_resources (
        page_id      INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE,
        resource_id  INTEGER NOT NULL REFERENCES resources(id) ON DELETE CASCADE,
        PRIMARY KEY (page_id, resource_id)
      ) WITHOUT ROWID;
      CREATE INDEX IF NOT EXISTS page_resources_by_resource ON page_resources (resource_id, page_id);
      """,
  ]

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
      active_ms    INTEGER,
      source       TEXT NOT NULL,
      source_id    INTEGER,
      UNIQUE (source, source_id)
    );
    CREATE INDEX IF NOT EXISTS visits_by_page ON visits (page_id, time);
    CREATE INDEX IF NOT EXISTS visits_by_time ON visits (time);
    CREATE INDEX IF NOT EXISTS visits_by_from ON visits (from_visit) WHERE from_visit IS NOT NULL;
    CREATE INDEX IF NOT EXISTS visits_by_opener ON visits (opener_visit) WHERE opener_visit IS NOT NULL;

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

    CREATE TABLE IF NOT EXISTS resources (
      id     INTEGER PRIMARY KEY,
      url    TEXT NOT NULL UNIQUE
    );
    CREATE TABLE IF NOT EXISTS page_resources (
      page_id      INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE,
      resource_id  INTEGER NOT NULL REFERENCES resources(id) ON DELETE CASCADE,
      PRIMARY KEY (page_id, resource_id)
    ) WITHOUT ROWID;
    CREATE INDEX IF NOT EXISTS page_resources_by_resource ON page_resources (resource_id, page_id);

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
  private let addActiveTime: KanDB.Statement

  init(db: KanDB) throws {
    self.db = db
    // The title arrives later (setTitle); a known page keeps its old one meanwhile.
    upsertPage = try db.prepare("""
      INSERT INTO pages (url) VALUES (?1) ON CONFLICT (url) DO UPDATE SET url = url RETURNING id, visit_count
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
    addActiveTime = try db.prepare("UPDATE visits SET active_ms = COALESCE(active_ms, 0) + ?2 WHERE id = ?1")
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
      var newPage: Int64?
      try db.transaction {
        guard let row = try upsertPage.bind([url]).rows().first, let page = row["id"] as? Int64 else { return }
        if row["visit_count"] as? Int64 == 0 { newPage = page }
        visit = try insertVisit.bind([page, ms, actor, how.rawValue, fromVisit, openerVisit,
                                      History.searchTerms(in: url), tab]).run()
        try updateCounts.bind([page, how == .typed ? 1 : 0, ms]).run()
      }
      if let newPage {
        do { try classify(page: newPage, url: url) } catch { NSLog("[kan] history: resources: \(error)") }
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

  /// The most recent visit to `url` and when it was, for a restored tab
  /// that shows the page again.
  func latestVisit(url: String) -> (id: Int64, time: Int64)? {
    let sql = """
      SELECT v.id, v.time FROM visits v JOIN pages p ON p.id = v.page_id
      WHERE p.url = ? ORDER BY v.time DESC LIMIT 1
      """
    guard let row = try? db.prepare(sql).bind([url]).rows().first,
          let id = row["id"] as? Int64, let time = row["time"] as? Int64 else { return nil }
    return (id, time)
  }

  /// Add time the person spent looking at a visit (ActiveTime).
  func addActive(visit: Int64, ms: Int64) {
    guard ms > 0 else { return }
    do { try addActiveTime.bind([visit, ms]).run() } catch { NSLog("[kan] history: \(error)") }
  }

  /// What `history.time` sums by.
  enum TimePer: String { case page, host, resource }

  /// Where time went in `[since, until)`: per page, site or resource,
  /// by time actively looked at, most first. Only visits Kan timed count.
  func time(since: Int64, until: Int64?, actor: String?, per: TimePer, limit: Int) throws -> [String: Any] {
    var conditions = ["v.time >= ?", "v.active_ms > 0"]
    var values: [Any?] = [since]
    if let until { conditions.append("v.time < ?"); values.append(until) }
    History.filter(actor: actor, &conditions, &values)
    let sql = """
      SELECT p.id, p.url, p.title, SUM(v.active_ms) AS active_ms, COUNT(*) AS visits
      FROM visits v JOIN pages p ON p.id = v.page_id
      WHERE \(conditions.joined(separator: " AND "))
      GROUP BY p.id ORDER BY active_ms DESC
      """
    let pages = try db.prepare(sql).bind(values).rows()
    let total = pages.reduce(Int64(0)) { $0 + ($1["active_ms"] as? Int64 ?? 0) }
    var items = pages.map { page in page.filter { $0.key != "id" } }
    switch per {
    case .page:
      break
    case .host:
      var sites: [String: (ms: Int64, visits: Int64)] = [:]
      for page in pages {
        let url = page["url"] as? String ?? ""
        let host = URL(string: url).flatMap { $0.scheme == "file" ? "file" : $0.host } ?? url
        sites[host, default: (0, 0)].ms += page["active_ms"] as? Int64 ?? 0
        sites[host, default: (0, 0)].visits += page["visits"] as? Int64 ?? 0
      }
      items = sites.sorted { $0.value.ms > $1.value.ms }
        .map { ["host": $0.key, "active_ms": $0.value.ms, "visits": $0.value.visits] }
    case .resource:
      // A page counts toward each resource it is part of; pages of none are left out.
      let of = try resources(ofPages: pages.compactMap { $0["id"] as? Int64 })
      var sums: [Int64: (resource: [String: Any], ms: Int64, visits: Int64)] = [:]
      for page in pages {
        guard let id = page["id"] as? Int64 else { continue }
        for resource in of[id] ?? [] {
          guard let rid = resource["id"] as? Int64 else { continue }
          sums[rid, default: (resource, 0, 0)].ms += page["active_ms"] as? Int64 ?? 0
          sums[rid, default: (resource, 0, 0)].visits += page["visits"] as? Int64 ?? 0
        }
      }
      items = sums.values.sorted { $0.ms > $1.ms }
        .map { ["resource": $0.resource, "active_ms": $0.ms, "visits": $0.visits] }
    }
    var result: [String: Any] = ["since": since, "total_ms": total, "items": Array(items.prefix(limit))]
    if let until { result["until"] = until }
    return result
  }

  /// Visits, newest first. `query` matches title or URL (any language; 1–2
  /// characters fall back to a substring scan). Filters by actor, how and
  /// time range when given.
  func search(query: String?, url: String? = nil, resource: Int64? = nil, actor: String?, how: String?,
              since: Int64?, until: Int64?, limit: Int) throws -> [[String: Any]] {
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
    if let url { conditions.append("p.url = ?"); values.append(url) }
    if let resource {
      conditions.append("v.page_id IN (SELECT page_id FROM page_resources WHERE resource_id = ?)")
      values.append(resource)
    }
    History.filter(actor: actor, &conditions, &values)
    if let how { conditions.append("v.how = ?"); values.append(how) }
    if let since { conditions.append("v.time >= ?"); values.append(since) }
    if let until { conditions.append("v.time < ?"); values.append(until) }
    let sql = """
      SELECT v.id, v.page_id, v.time, p.url, p.title, v.actor, v.how, v.search, v.source, v.from_visit,
             v.opener_visit, v.tab, v.active_ms
      FROM visits v JOIN pages p ON p.id = v.page_id
      \(conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND "))
      ORDER BY v.time DESC LIMIT ?
      """
    var rows = try db.prepare(sql).bind(values + [limit]).rows()
    let resources = try self.resources(ofPages: rows.compactMap { $0["page_id"] as? Int64 })
    for i in rows.indices {
      guard let page = rows[i].removeValue(forKey: "page_id") as? Int64 else { continue }
      rows[i]["resources"] = resources[page] ?? []
    }
    return rows
  }

  /// `--by`: human, agent (any agent) or agent:<name>.
  static func filter(actor: String?, _ conditions: inout [String], _ values: inout [Any?]) {
    guard let actor else { return }
    if actor == "agent" {
      conditions.append("v.actor LIKE 'agent%'")
    } else {
      conditions.append("v.actor = ?")
      values.append(actor)
    }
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
    let deleted = sqlite3_changes(db.handle) > 0
    if deleted { try deleteOrphans() }
    return deleted
  }

  /// Page and visit totals per source.
  func stats() throws -> [String: Any] {
    let pages = try db.scalar("SELECT COUNT(*) FROM pages") ?? "0"
    let sources = try db.prepare("SELECT source, COUNT(*) AS visits FROM visits GROUP BY source").bind([]).rows()
    return ["pages": Int(pages) ?? 0, "sources": sources, "path": db.path]
  }
}
