import Foundation

/// Resources: what pages are part of, such as a repository, a workspace or a
/// project. A page can belong to several (`page_resources`). Kan finds them
/// from addresses:
///
/// split the path on `/`; the resource is the origin and the first two
/// segments; while that prefix holds more than `share` of the site's pages,
/// add a segment. A prefix still holding that much when the segments run out
/// (a search page, a web mail app) is no resource. The share is of the
/// person's own pages, so the classes follow their history: a site seen
/// through one project resolves deeper than one seen through many. A prefix
/// holding a single page is that page, not a resource.
///
/// `github.com/bencode/Kan/pull/3` → `github.com/bencode/Kan`;
/// `f.specforge.com.cn/workspaces/120/sessions/new` → `…/workspaces/120`.
enum ResourceRule {
  /// Stored in `meta.resource_rule`; a different value recomputes every
  /// page's resources when Kan opens the database.
  static let version = "path-2-0.8-3"
  static let share = 0.8

  /// The origin as written in the address (scheme, host, port) and the path
  /// segments; nil for what is not http(s).
  static func split(_ url: String) -> (origin: String, segments: [Substring])? {
    guard url.hasPrefix("https://") || url.hasPrefix("http://"), let scheme = url.range(of: "://") else { return nil }
    let rest = url[scheme.upperBound...]
    let pathStart = rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? url.endIndex
    guard pathStart > scheme.upperBound else { return nil }
    var path = url[pathStart...]
    if let end = path.firstIndex(where: { $0 == "?" || $0 == "#" }) { path = path[..<end] }
    return (String(url[..<pathStart]), path.split(separator: "/"))
  }

  static func prefix(_ origin: String, _ segments: [Substring], _ n: Int) -> String {
    origin + "/" + segments[..<n].joined(separator: "/")
  }

  /// The page's resource, given the site's page count and a count of pages
  /// at or under a prefix.
  static func resource(of url: String, total: Int, count: (String) throws -> Int) rethrows -> String? {
    guard let (origin, segments) = split(url), !segments.isEmpty else { return nil }
    let most = Double(total) * share
    var n = min(2, segments.count)
    var held = try count(prefix(origin, segments, n))
    while Double(held) > most {
      if n == segments.count { return nil }
      n += 1
      held = try count(prefix(origin, segments, n))
    }
    return held > 1 ? prefix(origin, segments, n) : nil
  }
}

extension History {
  /// SQL on `pages`: the page at `url` or under it at a segment boundary
  /// (`/p/abc` holds `/p/abc/x` and `/p/abc?q`, not `/p/abcd`). Ranges on
  /// the url index, so it costs the pages matched.
  static func under(_ url: String) -> (sql: String, values: [Any?]) {
    let sql = "(url = ? OR (url >= ? AND url < ?) OR (url >= ? AND url < ?) OR (url >= ? AND url < ?))"
    return (sql, [url, url + "/", url + "0", url + "?", url + "@", url + "#", url + "$"])
  }

  /// Pages at or under `url`, counted.
  func pageCount(under url: String) throws -> Int {
    let (sql, values) = Self.under(url)
    return Int(try db.scalar("SELECT COUNT(*) FROM pages WHERE \(sql)", values) ?? "0") ?? 0
  }

  /// Give a page recorded for the first time its resource. When the site's
  /// page count reaches a power of two, the whole site is classed again, so
  /// classes follow its growth at a cost logarithmic in its size.
  func classify(page: Int64, url: String) throws {
    guard let (origin, _) = ResourceRule.split(url) else { return }
    let total = try pageCount(under: origin)
    if total >= 2, total & (total - 1) == 0 { return try classify(site: origin) }
    guard let resource = try ResourceRule.resource(of: url, total: total, count: pageCount(under:)) else { return }
    try db.transaction {
      let id = try upsertResource(resource)
      try db.prepare("INSERT OR IGNORE INTO page_resources (page_id, resource_id) VALUES (?, ?)").bind([page, id]).run()
      // A page alone under the prefix until now was no resource's; now it is.
      let (sql, values) = Self.under(resource)
      try db.prepare("""
        INSERT OR IGNORE INTO page_resources (page_id, resource_id)
        SELECT id, ? FROM pages WHERE \(sql) AND NOT EXISTS (SELECT 1 FROM page_resources pr WHERE pr.page_id = pages.id)
        """).bind([id] + values).run()
    }
  }

  /// Class every page again (a new rule, an import), site by site. Tens of
  /// thousands of pages: run it on its own connection.
  func classifyAll() throws {
    let urls = try db.prepare("SELECT url FROM pages").bind([]).rows().compactMap { $0["url"] as? String }
    for origin in Set(urls.compactMap { ResourceRule.split($0)?.origin }) { try classify(site: origin) }
    try db.transaction {
      try deleteOrphans()
      try db.exec("INSERT OR REPLACE INTO meta (key, value) VALUES ('resource_rule', '\(ResourceRule.version)')")
    }
  }

  /// Whether the stored classes were made by another rule (or none).
  func classesAreStale() -> Bool {
    let stored = try? db.scalar("SELECT value FROM meta WHERE key = 'resource_rule'")
    return stored != ResourceRule.version
  }

  /// One site's pages as read, what they are part of then, and its version:
  /// its page count and latest page id.
  private struct Site {
    let origin: String
    let pages: [(id: Int64, url: String)]
    let links: [Int64: String]
    let version: Version
  }

  private typealias Version = (pages: Int64, last: Int64)

  /// Class one site's pages again: read, compute, then write only what
  /// changed in a short transaction, if the site is still as read (an
  /// optimistic lock; on a change, start over). Recording visits meanwhile
  /// never waits on the reading or the computing.
  private func classify(site origin: String) throws {
    for _ in 0..<3 {
      let site = try read(site: origin)
      if try write(site, Self.plan(site.pages)) { return }
    }
    NSLog("[kan] history: resources: \(origin) kept changing; classed later")
  }

  private func read(site origin: String) throws -> Site {
    let (sql, values) = Self.under(origin)
    let pages = try db.prepare("SELECT id, url FROM pages WHERE \(sql)").bind(values).rows()
      .compactMap { row in (row["id"] as? Int64).flatMap { id in (row["url"] as? String).map { (id: id, url: $0) } } }
    var links: [Int64: String] = [:]
    for row in try db.prepare("""
      SELECT pr.page_id, r.url FROM page_resources pr JOIN resources r ON r.id = pr.resource_id
      WHERE pr.page_id IN (SELECT id FROM pages WHERE \(sql))
      """).bind(values).rows() {
      if let id = row["page_id"] as? Int64, let url = row["url"] as? String { links[id] = url }
    }
    return Site(origin: origin, pages: pages, links: links, version: try version(of: origin))
  }

  private func version(of origin: String) throws -> Version {
    let (sql, values) = Self.under(origin)
    let row = try db.prepare("SELECT COUNT(*) AS n, MAX(id) AS last FROM pages WHERE \(sql)").bind(values).rows().first
    return (row?["n"] as? Int64 ?? 0, row?["last"] as? Int64 ?? 0)
  }

  /// Where each of a site's pages goes, counting prefixes in memory. A
  /// resource only one page goes to is that page, not a resource.
  private static func plan(_ pages: [(id: Int64, url: String)]) -> [Int64: String] {
    var counts: [String: Int] = [:]
    for page in pages {
      guard let (origin, segments) = ResourceRule.split(page.url) else { continue }
      for n in 0...segments.count { counts[n == 0 ? origin : ResourceRule.prefix(origin, segments, n), default: 0] += 1 }
    }
    var members: [String: [Int64]] = [:]
    for page in pages {
      guard let resource = ResourceRule.resource(of: page.url, total: pages.count, count: { counts[$0] ?? 0 })
      else { continue }
      members[resource, default: []].append(page.id)
    }
    var plan: [Int64: String] = [:]
    for (resource, ids) in members where ids.count > 1 { for id in ids { plan[id] = resource } }
    return plan
  }

  /// Apply the plan's differences, unless the site changed since it was
  /// read; false then.
  private func write(_ site: Site, _ plan: [Int64: String]) throws -> Bool {
    let moved = site.pages.map(\.id).filter { plan[$0] != site.links[$0] }
    var current = true
    try db.transaction {
      guard try version(of: site.origin) == site.version else { current = false; return }
      guard !moved.isEmpty else { return }
      let unlink = try db.prepare("DELETE FROM page_resources WHERE page_id = ?")
      let link = try db.prepare("INSERT OR IGNORE INTO page_resources (page_id, resource_id) VALUES (?, ?)")
      var ids: [String: Int64] = [:]
      for page in moved {
        try unlink.bind([page]).run()
        guard let resource = plan[page] else { continue }
        let id = try ids[resource] ?? upsertResource(resource)
        ids[resource] = id
        try link.bind([page, id]).run()
      }
      // Resources the moved pages left, if none remain.
      let left = Set(moved.compactMap { site.links[$0] })
      guard !left.isEmpty else { return }
      try db.prepare("""
        DELETE FROM resources WHERE url IN (\(left.map { _ in "?" }.joined(separator: ",")))
          AND NOT EXISTS (SELECT 1 FROM page_resources pr WHERE pr.resource_id = resources.id)
        """).bind(Array(left)).run()
    }
    return current
  }

  /// The resource at `url`, made if new.
  private func upsertResource(_ url: String) throws -> Int64 {
    let row = try db.prepare("""
      INSERT INTO resources (url) VALUES (?1) ON CONFLICT (url) DO UPDATE SET url = url RETURNING id
      """).bind([url]).rows().first
    guard let id = row?["id"] as? Int64 else { throw KanDB.DBError("no resource for \(url)") }
    return id
  }

  /// Found resources no page belongs to any more. Tables that come to refer
  /// to resources (statements about them) must keep theirs from this.
  func deleteOrphans() throws {
    try db.exec("""
      DELETE FROM resources WHERE NOT EXISTS (SELECT 1 FROM page_resources pr WHERE pr.resource_id = resources.id)
      """)
  }

  /// A resource's title is not stored: it is the title of the page at its
  /// address (or that address with a trailing slash), when visited; else
  /// `displayTitle` falls back to the path.
  static let titleSQL = """
    COALESCE((SELECT t.title FROM pages t WHERE t.url = r.url AND t.title <> ''),
             (SELECT t.title FROM pages t WHERE t.url = r.url || '/' AND t.title <> ''), '')
    """

  /// Always something to show: the stored page title, or the address
  /// without its scheme and host (`bencode/gamma-reader`).
  static func displayTitle(_ title: String?, url: String) -> String {
    if let title, !title.isEmpty { return title }
    guard let (origin, segments) = ResourceRule.split(url) else { return url }
    return segments.isEmpty ? origin : segments.joined(separator: "/")
  }

  /// The resources of each page, as the API shows them.
  func resources(ofPages ids: [Int64]) throws -> [Int64: [[String: Any]]] {
    guard !ids.isEmpty else { return [:] }
    let list = Set(ids).map(String.init).joined(separator: ",")
    var out: [Int64: [[String: Any]]] = [:]
    for row in try db.prepare("""
      SELECT pr.page_id, r.id, r.url, \(Self.titleSQL) AS title FROM page_resources pr JOIN resources r ON r.id = pr.resource_id
      WHERE pr.page_id IN (\(list)) ORDER BY length(r.url) DESC
      """).bind([]).rows() {
      guard let page = row["page_id"] as? Int64 else { continue }
      let url = row["url"] as? String ?? ""
      out[page, default: []].append(["id": row["id"] ?? 0, "url": url,
                                     "title": Self.displayTitle(row["title"] as? String, url: url)])
    }
    return out
  }

  /// Resources by their latest visit: `query` in the address or title,
  /// `url` the resources a page belongs to, last visit since.
  func listResources(query: String?, url: String?, since: Int64?, limit: Int) throws -> [[String: Any]] {
    var conditions: [String] = []
    var values: [Any?] = []
    if let query, !query.isEmpty {
      conditions.append("(r.url LIKE ? OR \(Self.titleSQL) LIKE ?)")
      values += ["%\(query)%", "%\(query)%"]
    }
    if let url {
      conditions.append("r.id IN (SELECT pr2.resource_id FROM page_resources pr2 JOIN pages p2 ON p2.id = pr2.page_id "
                          + "WHERE p2.url = ?)")
      values.append(url)
    }
    var having = ""
    if let since { having = "HAVING last_visit >= ?"; values.append(since) }
    let sql = """
      SELECT r.id, r.url, \(Self.titleSQL) AS title, COUNT(*) AS pages, SUM(p.visit_count) AS visits,
             MAX(p.last_visit) AS last_visit
      FROM resources r JOIN page_resources pr ON pr.resource_id = r.id JOIN pages p ON p.id = pr.page_id
      \(conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND "))
      GROUP BY r.id \(having) ORDER BY last_visit DESC LIMIT ?
      """
    return try db.prepare(sql).bind(values + [limit]).rows().map { row in
      var row = row
      row["title"] = Self.displayTitle(row["title"] as? String, url: row["url"] as? String ?? "")
      return row
    }
  }
}
