import Foundation

/// The page graph behind `history.graph` (and the navigation view): which
/// pages led to which, de-noised.
extension History {
  /// The page graph of visits in `[since, until)`: pages are nodes, and an
  /// edge says the person (or agent) went from one page to another, in the
  /// same tab (`link`) or into a new one (`tab`). With a `center`, only pages
  /// within `depth` steps of it, either direction, plus the trail that led to
  /// it back to its start, whenever that was. The work done follows the size
  /// of the answer, not of the history: around a center Kan walks from the
  /// center's visits along the indexes, and without one it reads at most the
  /// latest `rangeCap` visits of the range. De-noised, in this order:
  /// - hidden pages (sign-in redirects) and search result pages are not
  ///   nodes; paths go through them, and a search keeps its terms on the
  ///   edge (or on the page, when the search started the trail);
  /// - back/forward visits are returns, not paths: they add no edge;
  /// - repeated visits to a page are one node, repeated steps one edge;
  /// - steps from a page to itself (reloads, in-page rewrites) are dropped.
  func graph(center: String?, depth: Int, since: Int64, until: Int64?, actor: String?,
             limit: Int = 300) throws -> [String: Any] {
    let range = Range(since: since, until: until, actor: actor)
    var centerId: Int64?
    if let center {
      guard let id = try db.scalar("SELECT id FROM pages WHERE url = ?", [center]).flatMap({ Int64($0) }) else {
        throw KanDB.DBError("not in history: \(center)")
      }
      centerId = id
    }
    var walked = try centerId.map { try walk(from: $0, depth: depth, range: range, limit: limit) } ?? latest(range)
    try referrers(of: &walked)
    let steps = (Array(walked.counted.values) + walked.trail.values.filter { walked.counted[$0.id] == nil })
      .sorted { ($0.time, $0.id) < ($1.time, $1.id) }
    var (nodes, edges) = build(steps, counted: Set(walked.counted.keys), known: walked.known)
    var (kept, truncated) = try select(&nodes, edges: edges, center: centerId, depth: depth, limit: limit)
    truncated = truncated || walked.capped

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

  /// Visits read without a center, newest first.
  static let rangeCap = 5000
  /// Steps followed back from the center to where its trail began.
  static let trailCap = 100

  /// The time range and actor filter as SQL on `visits v`.
  private struct Range {
    var sql: String
    var values: [Any?]

    init(since: Int64, until: Int64?, actor: String?) {
      var conditions = ["v.time >= ?"]
      var values: [Any?] = [since]
      if let until { conditions.append("v.time < ?"); values.append(until) }
      History.filter(actor: actor, &conditions, &values)
      sql = conditions.joined(separator: " AND ")
      self.values = values
    }
  }

  /// What a walk read: visits in the range and filter (`counted`, they make
  /// pages and steps), the trail back to where the center was first reached
  /// (steps only), and every visit read (`known`, to follow referrers).
  private struct Walked {
    var counted: [Int64: GraphVisit] = [:]
    var trail: [Int64: GraphVisit] = [:]
    var known: [Int64: GraphVisit] = [:]
    var capped = false

    mutating func count(_ found: [GraphVisit]) {
      for v in found { counted[v.id] = v; known[v.id] = v }
    }
  }

  /// Without a center: the latest visits of the range, at most `rangeCap`.
  private func latest(_ range: Range) throws -> Walked {
    var walked = Walked()
    let found = try self.visits(where: range.sql, range.values, newestFirst: Self.rangeCap)
    walked.count(found)
    walked.capped = found.count == Self.rangeCap
    return walked
  }

  /// Around a center: out `depth` page steps from it, each step to the
  /// pages its visits in range were reached from (by id), and to the pages
  /// any of its visits led to with a visit in range (by the from/opener
  /// indexes). Searches and hidden pages between are crossed without using a
  /// step, back as far as they go and forward from up to a day before the
  /// range. Then the trail back from the center's first visit, whenever it
  /// was, and every visit in range of the pages reached. At most `limit`
  /// pages; each query reads at most `rangeCap` visits.
  private func walk(from center: Int64, depth: Int, range: Range, limit: Int) throws -> Walked {
    var w = Walked()
    func list<S: Sequence<Int64>>(_ xs: S) -> String { xs.map(String.init).joined(separator: ",") }
    func read(_ condition: String, _ values: [Any?]) throws -> [GraphVisit] {
      let found = try self.visits(where: condition, values, oldestFirst: Self.rangeCap)
      if found.count == Self.rangeCap { w.capped = true }
      for v in found { w.known[v.id] = v }
      return found
    }
    func countIn(_ pages: Set<Int64>) throws -> [GraphVisit] {
      let found = try read("v.page_id IN (\(list(pages))) AND \(range.sql)", range.values)
      w.count(found)
      return found
    }
    // A step through a search or hidden page: from slightly before the range.
    let through = "((v.search IS NOT NULL OR p.hidden = 1) AND v.time >= ?)"
    let early: Any? = (range.values.first as? Int64).map { $0 - 86_400_000 }

    var pages: Set<Int64> = [center]
    var frontier: Set<Int64> = [center]
    var frontierVisits = try countIn(frontier)
    for _ in 0..<max(depth, 0) where !frontier.isEmpty {
      var reached = Set<Int64>()
      // Back: where the frontier's visits came from.
      var refs = Set(frontierVisits.compactMap(\.referrer))
      for _ in 0..<8 where !refs.isEmpty {
        let found = try read("v.id IN (\(list(refs)))", [])
        reached.formUnion(found.filter { !$0.passThrough }.map(\.page))
        refs = Set(found.filter(\.passThrough).compactMap(\.referrer)).subtracting(w.known.keys)
      }
      // Forward: what any visit of the frontier pages led to.
      var source = "(SELECT id FROM visits WHERE page_id IN (\(list(frontier))))"
      for _ in 0..<8 {
        let found = try read("(v.from_visit IN \(source) OR v.opener_visit IN \(source)) "
                               + "AND ((\(range.sql)) OR \(through))", range.values + [early])
        let steps = found.filter { !$0.passThrough }
        w.count(steps)
        reached.formUnion(steps.map(\.page))
        let hop = found.filter(\.passThrough).map(\.id)
        guard !hop.isEmpty else { break }
        source = "(\(list(hop)))"
      }
      let new = reached.subtracting(pages)
      guard !new.isEmpty else { break }
      pages.formUnion(new)
      if pages.count > limit { w.capped = true; break }
      frontier = new
      frontierVisits = try countIn(new)
    }

    // The trail that led to the center, back to its start: from its first
    // visit in range, or its latest one when the range has none (a page kept
    // open from an earlier day).
    var step = try w.counted.values.filter { $0.page == center }.min { $0.time < $1.time }
      ?? self.visits(where: "v.page_id = ?", [center], newestFirst: 1).first
    if let start = step { w.trail[start.id] = start; w.known[start.id] = start }
    var trailPages = Set<Int64>()
    for n in 0...Self.trailCap {
      guard let ref = step?.referrer else { break }
      if n == Self.trailCap { w.capped = true; break }
      guard let previous = try w.known[ref] ?? read("v.id = ?", [ref]).first else { break }
      w.trail[ref] = previous
      if !previous.passThrough { trailPages.insert(previous.page) }
      step = previous
    }
    // The trail's pages count their visits in range too.
    let unread = trailPages.subtracting(pages)
    if !unread.isEmpty { _ = try countIn(unread) }
    return w
  }

  /// The visits the counted ones were reached from, which can lie outside
  /// the range or filter, and what those came from when they are searches or
  /// hidden pages, a few steps at most. They give steps, not pages.
  private func referrers(of walked: inout Walked) throws {
    let steps = Array(walked.counted.values) + Array(walked.trail.values)
    var missing = Set(steps.compactMap(\.referrer)).subtracting(walked.known.keys)
    for _ in 0..<4 where !missing.isEmpty {
      let more = try self.visits(where: "v.id IN (\(missing.map(String.init).joined(separator: ",")))", [])
      for visit in more { walked.known[visit.id] = visit }
      missing = Set(more.filter(\.passThrough).compactMap(\.referrer)).subtracting(walked.known.keys)
    }
  }

  /// Visits become pages and the steps between them, de-noised (see graph).
  /// Only `counted` visits (in the range and filter) add to their page's
  /// visits; the others (the trail) only place it in time and give steps.
  private func build(_ visits: [GraphVisit], counted: Set<Int64>, known: [Int64: GraphVisit])
    -> (nodes: [Int64: Node], edges: [EdgeKey: Edge]) {
    var nodes: [Int64: Node] = [:]
    var edges: [EdgeKey: Edge] = [:]
    func node(_ visit: GraphVisit) -> Node {
      nodes[visit.page] ?? Node(id: visit.page, url: visit.url, title: visit.title)
    }
    for visit in visits where !visit.passThrough {
      var n = node(visit)
      if counted.contains(visit.id) { n.add(visit) } else { n.see(visit) }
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
  private func select(_ nodes: inout [Int64: Node], edges: [EdgeKey: Edge], center: Int64?, depth: Int,
                      limit: Int) throws -> (kept: Set<Int64>, truncated: Bool) {
    var keep: [Int64]
    if let id = center {
      if nodes[id] == nil {
        let page = try db.prepare("SELECT url, title FROM pages WHERE id = ?").bind([id]).rows().first
        nodes[id] = Node(id: id, url: page?["url"] as? String ?? "", title: page?["title"] as? String ?? "")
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
      // The trail back to its start, however far: the step that first
      // reached each page, through pages already kept.
      var at = id
      var walkedBack: Set<Int64> = [id]
      while let from = edges.keys.filter({ $0.to == at }).min(by: { edges[$0]!.first < edges[$1]!.first })?.from,
            walkedBack.insert(from).inserted {
        if seen.insert(from).inserted { keep.append(from) }
        at = from
      }
    } else {
      keep = nodes.values.sorted { $0.last > $1.last }.map(\.id)
    }
    return (Set(keep.prefix(limit)), keep.count > limit)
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

  /// Visits matching `condition`, oldest first (at most `oldestFirst`), or
  /// with `newestFirst`, the latest that many.
  private func visits(where condition: String, _ values: [Any?], newestFirst: Int? = nil,
                      oldestFirst: Int? = nil) throws -> [GraphVisit] {
    let order = newestFirst.map { "v.time DESC LIMIT \($0)" } ?? oldestFirst.map { "v.time LIMIT \($0)" } ?? "v.time"
    let sql = """
      SELECT v.id, v.page_id, v.time, v.actor, v.how, v.search, v.from_visit, v.opener_visit, v.active_ms,
             p.url, p.title, p.hidden
      FROM visits v JOIN pages p ON p.id = v.page_id WHERE \(condition) ORDER BY \(order)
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

    /// A visit outside the range (on the trail): places the page in time.
    mutating func see(_ visit: GraphVisit) {
      guard visits == 0 else { return }
      first = min(first, visit.time)
      last = max(last, visit.time)
    }

    mutating func add(_ visit: GraphVisit) {
      if visits == 0 { first = .max; last = 0 }
      visits += 1
      first = min(first, visit.time)
      last = max(last, visit.time)
      if !actors.contains(visit.actor) { actors.append(visit.actor) }
      if let ms = visit.activeMs { activeMs = (activeMs ?? 0) + ms }
    }

    var json: [String: Any] {
      var json: [String: Any] = ["id": id, "url": url, "title": title, "visits": visits, "by": actors]
      // Visits in the range; a page only on the trail has none, and its times
      // are those of the trail's visits.
      if first != .max { json["first"] = first; json["last"] = last }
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
