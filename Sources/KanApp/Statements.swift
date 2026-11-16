import Foundation
import KanRPC

/// What people and agents say about pages (priv/design/data-model.md ②): a
/// statement has a kind, an author, a time, the pages it is about (each with
/// an optional anchor on the page) and a body. Kan keeps the envelope; the
/// body is the writer's — whoever names a kind (a plugin, say: marks.layer)
/// decides its shape, checks it and shows it. Kan never reads it.
struct Statements {
  let db: KanDB

  /// A statement as commands and events report it.
  typealias Info = [String: Any]

  /// One of a statement's targets: a page, and where on it.
  struct Target {
    let url: String
    let anchor: [String: Any]?
  }

  /// What changed, for statement.changed.
  struct Change {
    let id: Int64
    let kind: String
    let change: String
    let urls: [String]

    var event: [String: Any] { ["id": id, "kind": kind, "change": change, "urls": urls] }
  }

  /// A statement's address for a page: the URL without its fragment, so
  /// `#section` links and the page itself share what is said about it.
  static func pageURL(_ url: String) -> String {
    url.firstIndex(of: "#").map { String(url[..<$0]) } ?? url
  }

  private static let kindPattern = #/[a-z][a-z0-9_-]*(\.[a-z0-9_-]+)*/#

  static func checkKind(_ kind: String) throws {
    guard kind.wholeMatch(of: kindPattern) != nil else {
      throw RPCError("kind \"\(kind)\": lowercase words joined by dots, e.g. marks.layer")
    }
  }

  // MARK: Writing

  func add(kind: String, author: String, body: [String: Any], target: Target) throws -> (Info, Change) {
    try Statements.checkKind(kind)
    let url = Statements.pageURL(target.url)
    let time = Int64(Date().timeIntervalSince1970 * 1000)
    var id: Int64 = 0
    try db.transaction {
      id = try db.prepare("INSERT INTO statements (author, time, kind, body) VALUES (?, ?, ?, ?)")
        .bind([author, time, kind, try Statements.json(body)]).run()
      try db.prepare("INSERT INTO statement_targets (statement_id, url, anchor) VALUES (?, ?, ?)")
        .bind([id, url, try target.anchor.map(Statements.json)]).run()
    }
    return (try get(id), Change(id: id, kind: kind, change: "added", urls: [url]))
  }

  /// Replace a statement's body; its author, time and targets stay.
  func update(id: Int64, body: [String: Any]) throws -> (Info, Change) {
    let before = try get(id)
    try db.prepare("UPDATE statements SET body = ? WHERE id = ?").bind([try Statements.json(body), id]).run()
    return (try get(id), Change(id: id, kind: before["kind"] as? String ?? "", change: "updated", urls: Statements.urls(before)))
  }

  func delete(id: Int64) throws -> Change {
    let before = try get(id)
    // Its targets go with it (ON DELETE CASCADE).
    try db.prepare("DELETE FROM statements WHERE id = ?").bind([id]).run()
    return Change(id: id, kind: before["kind"] as? String ?? "", change: "deleted", urls: Statements.urls(before))
  }

  // MARK: Reading

  func get(_ id: Int64) throws -> Info {
    guard let found = try list(ids: [id]).first else { throw RPCError("no statement \(id)") }
    return found
  }

  /// Newest first. `url` is a page (its fragment ignored); `by` is human,
  /// agent (any agent), agent:<name> or plugin:<id>.
  func list(kind: String? = nil, url: String? = nil, by: String? = nil, limit: Int = 100) throws -> [Info] {
    guard (1...1000).contains(limit) else { throw RPCError("--limit must be from 1 to 1000") }
    var conditions: [String] = [], values: [Any?] = []
    if let kind {
      conditions.append("s.kind = ?")
      values.append(kind)
    }
    if let url {
      conditions.append("s.id IN (SELECT statement_id FROM statement_targets WHERE url = ?)")
      values.append(Statements.pageURL(url))
    }
    if let by {
      conditions.append(by == "agent" ? "s.author LIKE 'agent%'" : "s.author = ?")
      if by != "agent" { values.append(by) }
    }
    let ids = try db.prepare("""
      SELECT s.id FROM statements s \(conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND "))
      ORDER BY s.id DESC LIMIT ?
      """).bind(values + [limit]).rows().compactMap { $0["id"] as? Int64 }
    return try list(ids: ids)
  }

  /// These statements with their targets, in the order given.
  private func list(ids: [Int64]) throws -> [Info] {
    guard !ids.isEmpty else { return [] }
    let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
    let rows = try db.prepare("SELECT id, author, time, kind, body FROM statements WHERE id IN (\(marks))")
      .bind(ids.map { $0 as Any? }).rows()
    let targets = Dictionary(grouping: try db.prepare("""
      SELECT rowid, statement_id, url, anchor FROM statement_targets WHERE statement_id IN (\(marks)) ORDER BY rowid
      """).bind(ids.map { $0 as Any? }).rows(), by: { $0["statement_id"] as? Int64 ?? 0 })
    let byId = Dictionary(uniqueKeysWithValues: try rows.map { row -> (Int64, Info) in
      let id = row["id"] as? Int64 ?? 0
      let info: Info = [
        "id": id,
        "kind": row["kind"] as? String ?? "",
        "author": row["author"] as? String ?? "",
        "time": row["time"] as? Int64 ?? 0,
        "body": try Statements.object(row["body"] as? String ?? "{}"),
        "targets": try (targets[id] ?? []).map { target -> [String: Any] in
          var out: [String: Any] = ["url": target["url"] as? String ?? ""]
          if let anchor = target["anchor"] as? String { out["anchor"] = try Statements.object(anchor) }
          return out
        },
      ]
      return (id, info)
    })
    return ids.compactMap { byId[$0] }
  }

  // MARK: JSON

  private static func json(_ object: [String: Any]) throws -> String {
    guard JSONSerialization.isValidJSONObject(object) else { throw RPCError("not a JSON object") }
    return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
  }

  private static func object(_ text: String) throws -> [String: Any] {
    guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
      throw RPCError("a stored statement is not a JSON object: \(text.prefix(80))")
    }
    return object
  }

  private static func urls(_ info: Info) -> [String] {
    (info["targets"] as? [[String: Any]] ?? []).compactMap { $0["url"] as? String }
  }
}
