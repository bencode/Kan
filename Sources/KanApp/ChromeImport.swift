import Foundation
import SQLite3

/// Imports a Chrome profile's history into kan.db (mapping in
/// priv/design/history.md). Chrome locks its database while running, so this
/// reads a copy. Importing again only adds visits not imported before.
enum ChromeImport {
  struct Result {
    var visits = 0      // visits added
    var skipped = 0     // reloads, subframes, mid-redirect hops
    var pages = 0       // pages touched
  }

  static func profileDirectory(_ profile: String) -> URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/Google/Chrome")
      .appendingPathComponent(profile)
  }

  private static let chainEnd: Int64 = 0x2000_0000  // last hop of a redirect chain

  /// Chrome time (µs since 1601) → Unix ms.
  static func unixMillis(_ chrome: Int64) -> Int64 { chrome / 1000 - 11_644_473_600_000 }

  static func run(profile: String, into db: KanDB) throws -> Result {
    let source = "chrome:\(profile)"
    let original = profileDirectory(profile).appendingPathComponent("History")
    let copy = FileManager.default.temporaryDirectory.appendingPathComponent("kan-chrome-history-\(UUID().uuidString)")
    try FileManager.default.copyItem(at: original, to: copy)
    defer { try? FileManager.default.removeItem(at: copy) }

    var chrome: OpaquePointer?
    guard sqlite3_open_v2(copy.path, &chrome, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
      throw KanDB.DBError("cannot open Chrome history at \(original.path)")
    }
    defer { sqlite3_close_v2(chrome) }
    func rows(_ sql: String) throws -> [[Int64?]] {
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(chrome, sql, -1, &stmt, nil) == SQLITE_OK else {
        throw KanDB.DBError(String(cString: sqlite3_errmsg(chrome)))
      }
      defer { sqlite3_finalize(stmt) }
      var out: [[Int64?]] = []
      while sqlite3_step(stmt) == SQLITE_ROW {
        out.append((0..<sqlite3_column_count(stmt)).map {
          sqlite3_column_type(stmt, $0) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, $0)
        })
      }
      return out
    }
    func strings(_ sql: String) throws -> [Int64: [String]] {
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(chrome, sql, -1, &stmt, nil) == SQLITE_OK else {
        throw KanDB.DBError(String(cString: sqlite3_errmsg(chrome)))
      }
      defer { sqlite3_finalize(stmt) }
      var out: [Int64: [String]] = [:]
      while sqlite3_step(stmt) == SQLITE_ROW {
        out[sqlite3_column_int64(stmt, 0)] = (1..<sqlite3_column_count(stmt)).map {
          sqlite3_column_text(stmt, $0).map { String(cString: $0) } ?? ""
        }
      }
      return out
    }

    let urls = try strings("SELECT id, url, title, hidden FROM urls")
    let terms = try strings("SELECT url_id, term FROM keyword_search_terms")
    let languages = try strings("""
      SELECT v.url, a.page_language FROM visits v JOIN content_annotations a ON a.visit_id = v.id
      WHERE a.page_language NOT IN ('', 'und') ORDER BY v.visit_time
      """)
    let visits = try rows("SELECT id, url, visit_time, from_visit, opener_visit, transition FROM visits ORDER BY id")

    // A dropped visit (reload, subframe, redirect hop) hands its place in
    // the referrer chain to the visit it came from.
    var dropped: [Int64: Int64?] = [:]
    func resolve(_ id: Int64?) -> Int64? {
      var id = id
      var hops = 0
      while let current = id, let previous = dropped[current], hops < 64 {
        id = previous
        hops += 1
      }
      return id
    }

    var result = Result()
    let upsertPage = try db.prepare("""
      INSERT INTO pages (url, title, lang, hidden) VALUES (?1, ?2, ?3, ?4)
      ON CONFLICT (url) DO UPDATE SET
        title = CASE WHEN pages.title = '' THEN ?2 ELSE pages.title END,
        lang = COALESCE(pages.lang, ?3), hidden = MAX(pages.hidden, ?4)
      RETURNING id
      """)
    let insertVisit = try db.prepare("""
      INSERT OR IGNORE INTO visits (page_id, time, actor, how, search, source, source_id)
      VALUES (?, ?, 'human', ?, ?, ?, ?)
      """)
    let linkVisit = try db.prepare("""
      UPDATE visits SET
        from_visit = (SELECT id FROM visits WHERE source = ?1 AND source_id = ?2),
        opener_visit = (SELECT id FROM visits WHERE source = ?1 AND source_id = ?3)
      WHERE source = ?1 AND source_id = ?4
      """)
    var pageIDs: [Int64: Int64] = [:]
    var links: [(id: Int64, from: Int64?, opener: Int64?)] = []

    try db.transaction {
      for visit in visits {
        guard let id = visit[0], let urlID = visit[1], let time = visit[2], let transition = visit[5],
              let url = urls[urlID]?[0] else { continue }
        let from = visit[3].flatMap { $0 == 0 ? nil : $0 }
        guard let how = History.How(transition: transition), transition & chainEnd != 0, History.isRecorded(url) else {
          dropped[id] = from
          result.skipped += 1
          continue
        }
        let page: Int64
        if let known = pageIDs[urlID] {
          page = known
        } else {
          let fields = urls[urlID]!
          guard let new = try upsertPage.bind([url, fields[1], languages[urlID]?[0], Int(fields[2]) ?? 0])
            .rows().first?["id"] as? Int64 else { continue }
          pageIDs[urlID] = new
          page = new
        }
        let search = terms[urlID]?[0] ?? History.searchTerms(in: url)
        insertVisit.bind([page, unixMillis(time), how.rawValue, search, source, id])
        try insertVisit.run()
        if sqlite3_changes(db.handle) > 0 { result.visits += 1 }
        links.append((id, resolve(from), resolve(visit[4].flatMap { $0 == 0 ? nil : $0 })))
      }
      // Referrer and opener links, once every visit has its Kan id.
      for link in links where link.from != nil || link.opener != nil {
        try linkVisit.bind([source, link.from, link.opener, link.id]).run()
      }
      // Counts and last visit from all sources, for the pages touched.
      try db.prepare("""
        UPDATE pages SET
          visit_count = (SELECT COUNT(*) FROM visits WHERE page_id = pages.id),
          typed_count = (SELECT COUNT(*) FROM visits WHERE page_id = pages.id AND how = 'typed'),
          last_visit = (SELECT MAX(time) FROM visits WHERE page_id = pages.id)
        WHERE id IN (SELECT page_id FROM visits WHERE source = ?)
        """).bind([source]).run()
    }
    result.pages = pageIDs.count
    // New pages change what sites' pages are part of: class them all again.
    try History(db: db).classifyAll()
    return result
  }
}
