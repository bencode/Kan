import Foundation
import KanRPC

/// One row of the address-bar dropdown.
struct Suggestion {
  enum Kind: String {
    case url      // go to an address: what was typed, or inline-completed
    case search   // search the web for the text
    case history  // a page visited before
    case tab      // an open tab: switch to it
    case command  // run a Kan command
  }

  let kind: Kind
  let title: String
  /// Address shown dim after the title (history, tab, url rows).
  let detail: String
  /// What accepting the row does: a command and its arguments.
  let command: String
  let args: [String: Any]

  var json: [String: Any] {
    ["kind": kind.rawValue, "title": title, "detail": detail, "command": command, "args": args]
  }
}

/// The address bar's suggestions, ranked the way Chrome's omnibox does it:
/// typed addresses first, then pages visited often and recently, with the
/// text matched at the start of a host weighing most. Shared by the dropdown
/// and the omnibox.suggest command, so agents see what the person sees.
struct Omnibox {
  struct Result {
    /// The rest of the address after what was typed, for inline completion
    /// ("gi" → "thub.com"); empty when nothing should be completed.
    var inline = ""
    var rows: [Suggestion] = []

    var json: [String: Any] { ["inline": inline, "rows": rows.map(\.json)] }
  }

  static let maxRows = 8

  let history: History?
  let tabs: [(id: Int, title: String, url: String)]
  /// The visible tab; it is not offered as "switch to tab".
  let activeTab: Int?

  func suggest(_ raw: String) -> Result {
    let text = raw.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return Result() }
    if text.hasPrefix(">") { return Result(rows: Array(commands(String(text.dropFirst())).prefix(Omnibox.maxRows))) }

    var result = Result()
    let pages = ((try? history?.candidates(text)) ?? []).filter { Omnibox.matchesWordStarts(text, $0) }
    let inline = inlineTarget(text, pages)
    result.inline = inline.map { String(Omnibox.display($0.url).dropFirst(text.count)) } ?? ""

    // The default row: the completed address, the typed address, or a search.
    let resolved = AddressInput.resolve(text)
    let isSearch = History.searchTerms(in: resolved) != nil && !text.contains("://")
    var rows: [Suggestion] = []
    if let page = inline {
      rows.append(goRow(.url, page.title, page.url))
    } else if !isSearch {
      rows.append(goRow(.url, Omnibox.display(resolved), resolved, detail: ""))
    }
    // Words go through the address bar's own search; an address is searched
    // as text.
    rows.append(Suggestion(kind: .search, title: text, detail: "Google Search", command: "page.goto",
                           args: ["url": isSearch ? text : searchURL(text)]))
    rows += openTabs(text).prefix(2)
    rows += commands(text, strict: true).prefix(2)

    // History, best first, at most two pages per host so one busy site (a
    // local dev server, say) does not fill the list.
    var perHost: [String: Int] = [:]
    // The same page with and without a trailing slash shows once.
    let key = { (url: String) in Omnibox.display(url).trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
    var shown = Set(rows.compactMap { ($0.args["url"] as? String).map(key) })
    for page in rank(text, pages) where rows.count < Omnibox.maxRows {
      let host = URLComponents(string: page.url)?.host ?? page.url
      guard !shown.contains(key(page.url)), perHost[host, default: 0] < 2 else { continue }
      shown.insert(key(page.url))
      perHost[host, default: 0] += 1
      rows.append(goRow(.history, page.title, page.url))
    }
    result.rows = Array(rows.prefix(Omnibox.maxRows))
    return result
  }

  // MARK: Rows

  private func goRow(_ kind: Suggestion.Kind, _ title: String, _ url: String, detail: String? = nil) -> Suggestion {
    Suggestion(kind: kind, title: title.isEmpty ? Omnibox.display(url) : title,
               detail: detail ?? Omnibox.display(url), command: "page.goto", args: ["url": url])
  }

  private func searchURL(_ text: String) -> String {
    var query = URLComponents(string: "https://www.google.com/search")!
    query.queryItems = [URLQueryItem(name: "q", value: text)]
    return query.url!.absoluteString
  }

  private func openTabs(_ text: String) -> [Suggestion] {
    let needle = text.lowercased()
    var seen = Set<String>()
    return tabs.filter { tab in
      tab.id != activeTab && History.isRecorded(tab.url) && seen.insert(tab.url).inserted
        && Omnibox.tabMatches(needle, title: tab.title, url: tab.url)
    }.map { tab in
      Suggestion(kind: .tab, title: tab.title.isEmpty ? Omnibox.display(tab.url) : tab.title,
                 detail: "Switch to this tab · " + Omnibox.display(tab.url), command: "tab.show", args: ["tab": tab.id])
    }
  }

  /// Whether an open tab matches what was typed: every word appears in its
  /// title or address, case-insensitively (shared with Search Tabs).
  static func tabMatches(_ text: String, title: String, url: String) -> Bool {
    let haystack = (title + " " + display(url)).lowercased()
    return text.lowercased().split(separator: " ").allSatisfy { haystack.contains($0) }
  }

  /// Commands a person can run from the dropdown, by title. Strict: every
  /// typed word starts a word of the title (shown among pages); otherwise
  /// any word may appear anywhere (after ">").
  private func commands(_ text: String, strict: Bool = false) -> [Suggestion] {
    let words = text.lowercased().split(separator: " ").map(String.init)
    guard strict ? words.first.map({ $0.count >= 3 }) ?? false : true else { return [] }
    return Omnibox.paletteEntries.filter { entry in
      let title = entry.title.lowercased()
      let titleWords = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
      return words.allSatisfy { word in
        strict ? titleWords.contains { $0.hasPrefix(word) } : title.contains(word) || entry.name.contains(word)
      }
    }.map { entry in
      Suggestion(kind: .command, title: entry.title, detail: entry.name, command: entry.name, args: entry.args)
    }
  }

  /// Commands a person can run without typing arguments: the interactive
  /// ones with no required parameter, and one entry per choice for a single
  /// required choice (Zoom: in, out, reset).
  static let paletteEntries: [(title: String, name: String, args: [String: Any])] = CommandTable.all.flatMap {
    spec -> [(title: String, name: String, args: [String: Any])] in
    guard spec.interactive else { return [] }
    let required = spec.params.filter(\.required)
    if required.isEmpty { return [(spec.title, spec.name, [:])] }
    if required.count == 1, case .choice(let choices) = required[0].kind {
      return choices.map { ("\(spec.title): \($0)", spec.name, [required[0].name: $0]) }
    }
    return []
  }

  // MARK: Ranking

  /// Address as shown and matched: no scheme, no "www.", no trailing slash.
  static func display(_ url: String) -> String {
    var s = url
    for prefix in ["https://", "http://"] where s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
    if s.hasPrefix("www.") { s.removeFirst(4) }
    if s.hasSuffix("/"), s.filter({ $0 == "/" }).count == 1 { s.removeLast() }
    return s
  }

  /// As in Chrome, each typed word must start a word of the title or the
  /// address ("gi" finds github, not login). Words with CJK characters,
  /// which have no spaces between words, may match anywhere.
  static func matchesWordStarts(_ text: String, _ page: History.Candidate) -> Bool {
    let words = (page.title + " " + display(page.url)).lowercased()
      .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    let haystack = (page.title + " " + page.url).lowercased()
    return text.lowercased().split(separator: " ").allSatisfy { term in
      let term = String(term)
      if term.unicodeScalars.contains(where: { $0.value >= 0x2E80 }) { return haystack.contains(term) }
      // Punctuated terms ("localhost:3", "github.com/ben") match the address.
      if term.contains(where: { !$0.isLetter && !$0.isNumber }) { return display(page.url).lowercased().contains(term) }
      return words.contains { $0.hasPrefix(term) }
    }
  }

  /// How often and how recently a page was used; typed visits count most.
  private static func frecency(_ page: History.Candidate) -> Double {
    let days = (Date().timeIntervalSince1970 * 1000 - Double(page.lastVisit)) / 86_400_000
    let recency = days < 4 ? 1.0 : days < 14 ? 0.7 : days < 31 ? 0.5 : days < 90 ? 0.3 : 0.15
    return (Double(page.typedCount) * 20 + Double(min(page.visitCount, 50))) * recency
  }

  /// Where the text matches: start of the address, start of a title word,
  /// or anywhere.
  private static func topicality(_ text: String, _ page: History.Candidate) -> Double {
    let needle = text.lowercased()
    let address = display(page.url).lowercased()
    let title = page.title.lowercased()
    if address.hasPrefix(needle) { return 4 }
    let words = needle.split(separator: " ")
    let titleWords = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
    if words.allSatisfy({ w in titleWords.contains { $0.hasPrefix(w) } }) { return 2 }
    if address.contains(needle) { return 1.5 }
    return 1
  }

  private func rank(_ text: String, _ pages: [History.Candidate]) -> [History.Candidate] {
    pages.map { ($0, Omnibox.topicality(text, $0) * log2(2 + Omnibox.frecency($0))) }
      .sorted { $0.1 > $1.1 }.map(\.0)
  }

  /// The page to complete to inline, as Chrome does: only for text that
  /// starts an address, only for addresses typed before or visited often,
  /// and the site's front page when that is where the person usually goes.
  private func inlineTarget(_ text: String, _ pages: [History.Candidate]) -> History.Candidate? {
    let needle = text.lowercased()
    guard !needle.contains(" ") else { return nil }
    let eligible = pages.filter { page in
      Omnibox.display(page.url).lowercased().hasPrefix(needle) && (page.typedCount > 0 || page.visitCount >= 4)
    }
    guard let best = eligible.max(by: { Omnibox.frecency($0) < Omnibox.frecency($1) }),
          var components = URLComponents(string: best.url) else { return nil }
    // While the text is still within the host, complete to the site itself:
    // "gi" → github.com, "localhost:3" → localhost:3302, as Chrome does.
    components.path = "/"
    components.query = nil
    components.fragment = nil
    if let site = components.url?.absoluteString, Omnibox.display(site).lowercased().hasPrefix(needle) {
      let known = pages.first { $0.url == site }
      return Omnibox.display(site) == needle ? nil
        : History.Candidate(url: site, title: known?.title ?? "", visitCount: known?.visitCount ?? 0,
                            typedCount: known?.typedCount ?? 0, lastVisit: known?.lastVisit ?? 0)
    }
    return Omnibox.display(best.url) == needle ? nil : best
  }
}
