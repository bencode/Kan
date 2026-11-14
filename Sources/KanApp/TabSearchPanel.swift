import AppKit

/// Chrome's Search Tabs (Shift+Cmd+A): a search field over the open tabs.
/// Typing filters by title and address; Up/Down choose, Return shows the
/// tab, Escape closes.
final class TabSearchPanel: NSObject, NSSearchFieldDelegate, NSPopoverDelegate {
  struct Entry {
    let id: Int
    let title: String
    let url: String
    let favicon: NSImage?
  }

  /// The open tabs matching a query, in strip order.
  var search: (String) -> [Entry] = { _ in [] }
  /// A tab was chosen.
  var onChoose: (Int) -> Void = { _ in }

  private static let visibleRows = 12
  private let popover = NSPopover()
  private let field = NSSearchField()
  private let scroll = NSScrollView()
  private let list = NSStackView()
  private var entries: [Entry] = []
  private var selected = 0
  private var heightConstraint: NSLayoutConstraint!

  override init() {
    super.init()
    field.placeholderString = "Search tabs"
    field.delegate = self
    field.focusRingType = .none
    list.orientation = .vertical
    list.spacing = 0
    list.alignment = .leading
    let document = FlippedStack()
    document.addSubview(list)
    list.translatesAutoresizingMaskIntoConstraints = false
    scroll.documentView = document
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    let content = NSStackView(views: [field, scroll])
    content.orientation = .vertical
    content.spacing = 8
    content.edgeInsets = NSEdgeInsets(top: 12, left: 10, bottom: 10, right: 10)
    heightConstraint = scroll.heightAnchor.constraint(equalToConstant: 0)
    NSLayoutConstraint.activate([
      content.widthAnchor.constraint(equalToConstant: 420),
      field.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -20),
      scroll.widthAnchor.constraint(equalTo: field.widthAnchor),
      heightConstraint,
      list.topAnchor.constraint(equalTo: document.topAnchor),
      list.leadingAnchor.constraint(equalTo: document.leadingAnchor),
      list.widthAnchor.constraint(equalTo: scroll.widthAnchor),
    ])
    let controller = NSViewController()
    controller.view = content
    popover.contentViewController = controller
    popover.behavior = .transient
    popover.animates = false
    popover.delegate = self
  }

  var isShown: Bool { popover.isShown }

  func show(below anchor: NSView) {
    field.stringValue = ""
    refresh()
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    popover.contentViewController?.view.window?.makeFirstResponder(field)
  }

  func close() { popover.performClose(nil) }

  private func refresh() {
    entries = search(field.stringValue)
    selected = 0
    list.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for (i, entry) in entries.enumerated() {
      let row = SuggestionRowView(
        Suggestion(kind: .tab, title: entry.title.isEmpty ? Omnibox.display(entry.url) : entry.title,
                   detail: Omnibox.display(entry.url), command: "tab.show", args: ["tab": entry.id]),
        shortcut: nil, image: entry.favicon)
      row.onHover = { [weak self] in self?.select(i) }
      row.onClick = { [weak self] in self?.choose(i) }
      list.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
    }
    let rows = min(entries.count, TabSearchPanel.visibleRows)
    heightConstraint.constant = CGFloat(max(rows, 1)) * OmniboxPopup.rowHeight
    list.layoutSubtreeIfNeeded()
    scroll.documentView?.frame.size = NSSize(width: scroll.contentSize.width,
                                             height: CGFloat(entries.count) * OmniboxPopup.rowHeight)
    // The popover keeps its first size unless told: fit it to the rows.
    if let view = popover.contentViewController?.view {
      view.layoutSubtreeIfNeeded()
      popover.contentSize = view.fittingSize
    }
    highlight()
  }

  private func select(_ index: Int) {
    selected = index
    highlight()
  }

  private func highlight() {
    for (i, view) in list.arrangedSubviews.enumerated() { (view as? SuggestionRowView)?.selected = i == selected }
    if let row = list.arrangedSubviews[safe: selected] { scroll.documentView?.scrollToVisible(row.frame) }
  }

  private func choose(_ index: Int) {
    guard let entry = entries[safe: index] else { return }
    close()
    onChoose(entry.id)
  }

  func controlTextDidChange(_ obj: Notification) { refresh() }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.moveDown(_:)) where !entries.isEmpty:
      select((selected + 1) % entries.count)
    case #selector(NSResponder.moveUp(_:)) where !entries.isEmpty:
      select((selected - 1 + entries.count) % entries.count)
    case #selector(NSResponder.insertNewline(_:)):
      choose(selected)
    case #selector(NSResponder.cancelOperation(_:)):
      close()
    default:
      return false
    }
    return true
  }
}

private final class FlippedStack: NSView {
  override var isFlipped: Bool { true }
}
