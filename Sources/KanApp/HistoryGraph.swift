import Foundation

/// The page graph behind `history.graph` (and the navigation view): which
/// pages led to which, de-noised.
extension History {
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
    let (visits, known) = try collect(since: since, until: until, actor: actor)
    var (nodes, edges) = build(visits, known: known)
    let (kept, centerId, truncated) = try select(&nodes, edges: edges, center: center, depth: depth, limit: limit)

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

  /// Which visits to read: those in the range (and filter), plus the visits
  /// they were reached from (`known`), which can lie outside it.
  private func collect(since: Int64, until: Int64?, actor: String?) throws
    -> (visits: [GraphVisit], known: [Int64: GraphVisit]) {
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
    return (visits, known)
  }

  /// Visits become pages and the steps between them, de-noised (see graph).
  private func build(_ visits: [GraphVisit], known: [Int64: GraphVisit])
    -> (nodes: [Int64: Node], edges: [EdgeKey: Edge]) {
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
    return (nodes, edges)
  }

  /// Which pages to return: around the center, nearest first, or the most
  /// recent ones; at most `limit`. Adds the center page if it has no visit.
  private func select(_ nodes: inout [Int64: Node], edges: [EdgeKey: Edge], center: String?, depth: Int,
                      limit: Int) throws -> (kept: Set<Int64>, center: Int64?, truncated: Bool) {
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
    return (Set(keep.prefix(limit)), centerId, keep.count > limit)
  }

  /// A visit as the graph needs it.
  private struct GraphVisit {
    let id, page, time: Int64
    let url, title, actor, how: String
    let search: String?
    let fromVisit, openerVisit: Int64?
    let hidden: Bool
    /// Time the person looked at it; nil: not known.
    let activeMs: Int64?
    /// The visit it was reached from, in the same tab or from the opener.
    var referrer: Int64? { fromVisit ?? openerVisit }
    /// Not a node of its own: paths go through it.
    var passThrough: Bool { search != nil || hidden }
  }

  private func visits(where condition: String, _ values: [Any?]) throws -> [GraphVisit] {
    let sql = """
      SELECT v.id, v.page_id, v.time, v.actor, v.how, v.search, v.from_visit, v.opener_visit, v.active_ms,
             p.url, p.title, p.hidden
      FROM visits v JOIN pages p ON p.id = v.page_id WHERE \(condition) ORDER BY v.time
      """
    return try db.prepare(sql).bind(values).rows().map { row in
      GraphVisit(id: row["id"] as? Int64 ?? 0, page: row["page_id"] as? Int64 ?? 0, time: row["time"] as? Int64 ?? 0,
                 url: row["url"] as? String ?? "", title: row["title"] as? String ?? "",
                 actor: row["actor"] as? String ?? "", how: row["how"] as? String ?? "",
                 search: row["search"] as? String, fromVisit: row["from_visit"] as? Int64,
                 openerVisit: row["opener_visit"] as? Int64, hidden: (row["hidden"] as? Int64 ?? 0) != 0,
                 activeMs: row["active_ms"] as? Int64)
    }
  }

  private struct Node {
    let id: Int64
    let url, title: String
    var visits = 0
    var first = Int64.max, last: Int64 = 0
    var actors: [String] = []
    var searched: String?
    var activeMs: Int64?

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
      if let ms = visit.activeMs { activeMs = (activeMs ?? 0) + ms }
    }

    var json: [String: Any] {
      var json: [String: Any] = ["id": id, "url": url, "title": title, "visits": visits, "by": actors]
      // A page only reached from outside the range has no visits in it.
      if visits > 0 { json["first"] = first; json["last"] = last }
      if let searched { json["searched"] = searched }
      if let activeMs { json["active_ms"] = activeMs }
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
}
