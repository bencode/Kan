import AppKit
import CEFBridge

/// Chrome's vertical tabs: a header (traffic lights and the collapse button)
/// above a scrolling list of group headers and tab rows, with a New Tab
/// button after the last tab. Collapsed, it is a narrow column of icons.
/// It takes the same models and raises the same events as TabStripView.
final class VerticalTabsView: FillView {
  static let headerHeight: CGFloat = 42  // the toolbar's height: one top row
  static let collapsedWidth: CGFloat = 48
  static let rowHeight: CGFloat = 32

  var onSelect: (Int) -> Void = { _ in }
  var onClose: (Int) -> Void = { _ in }
  var onNewTab: () -> Void = {}
  var tabMenu: (Int) -> NSMenu? = { _ in nil }
  var onToggleGroup: (Int) -> Void = { _ in }
  var onEditGroup: (Int, NSView) -> Void = { _, _ in }
  /// The collapse button in the header.
  var onCollapse: () -> Void = {}
  /// The trailing edge was dragged to this width.
  var onResize: (CGFloat) -> Void = { _ in }
  /// Drags, as TabStripView's: a tab to an index and group, a group to a unit.
  var onMoveTab: (Int, Int, Int?) -> Void = { _, _, _ in }
  var onMoveGroup: (Int, Int) -> Void = { _, _ in }
  var onTearOff: (TearOff.Item, NSPoint) -> Void = { _, _ in }

  var collapsed = false {
    didSet {
      guard collapsed != oldValue else { return }
      if collapsed { tearOff.cancel() }  // drags end with no tear-off while collapsed
      rows.values.forEach { $0.collapsed = collapsed }
      groupRows.values.forEach { $0.collapsed = collapsed }
      newTab.collapsed = collapsed
      collapseButton.image = SidebarIcon.image(collapsed: collapsed)
      collapseButton.toolTip = collapsed ? "Expand Tabs" : "Collapse Tabs"
      searchButton.isHidden = collapsed
      needsLayout = true
    }
  }

  /// Room for the traffic lights at the header's leading edge (none in
  /// full screen, where macOS hides them).
  var headerInset: CGFloat = 84 { didSet { needsLayout = true } }

  private let header = HeaderView()
  private let tearOff = TearOff()
  private let line = FillView()
  private let scroll = NSScrollView()
  private let list = FlippedView()
  private let edge = DividerView()
  private lazy var collapseButton: IconButton = {
    let button = IconButton(symbol: "sidebar.leading", label: "Collapse Tabs", target: self,
                            action: #selector(collapseClicked))
    button.image = SidebarIcon.image(collapsed: false)
    return button
  }()
  /// Chrome's Search Tabs button at the header's end.
  private lazy var searchButton: IconButton = {
    let button = IconButton(symbol: "magnifyingglass", label: "Search Tabs", target: self, action: #selector(searchClicked))
    button.image = SidebarIcon.search
    return button
  }()
  /// Search Tabs was clicked.
  var onSearch: () -> Void = {}
  private let newTab = NewTabRow()
  private var rows: [Int: VerticalTabRow] = [:]
  private var groupRows: [Int: VerticalGroupRow] = [:]
  /// Row views in list order (group rows, then their tabs).
  private var ordered: [NSView] = []
  private var activeId: Int?
  /// Tab ids in strip order, hidden ones included.
  private var order: [Int] = []
  private var dragging: (id: Int, grabOffset: CGFloat, origin: Int?)?
  private var draggingGroup: (id: Int, grabOffset: CGFloat)?
  private var dropped: (index: Int, group: Int?)?
  /// Scroll the active row into view after the next layout.
  private var revealActive = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    fill = Theme.chrome
    line.fill = Theme.line
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = list
    newTab.onClick = { [weak self] in self?.onNewTab() }
    edge.vertical = true
    edge.fill = nil
    edge.onDrag = { [weak self] point in self?.onResize(point.x) }
    for view in [header, line, scroll, edge, collapseButton, searchButton] as [NSView] { addSubview(view) }
    for button in [collapseButton, searchButton] {
      button.translatesAutoresizingMaskIntoConstraints = true
      button.constraints.forEach { button.removeConstraint($0) }
    }
    list.addSubview(newTab)
  }

  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  @objc private func collapseClicked() { onCollapse() }
  @objc private func searchClicked() { onSearch() }

  // MARK: Model

  func setTabs(_ models: [TabItemModel], groups: [GroupItemModel], activeId: Int?) {
    let ids = Set(models.map(\.id))
    for (id, row) in rows where !ids.contains(id) { row.removeFromSuperview(); rows[id] = nil }
    let groupIds = Set(groups.map(\.id))
    for (id, row) in groupRows where !groupIds.contains(id) { row.removeFromSuperview(); groupRows[id] = nil }
    // A dragged tab or group that went away (closed, say) ends no drag.
    if dragging.map({ rows[$0.id] == nil }) ?? false || draggingGroup.map({ groupRows[$0.id] == nil }) ?? false {
      tearOff.cancel()
    }
    let groupsById = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })

    ordered = []
    var lastGroup: Int?
    for model in models {
      if let id = model.group, id != lastGroup, let group = groupsById[id] {
        let row = groupRows[id] ?? makeGroupRow(id)
        row.model = group
        ordered.append(row)
      }
      lastGroup = model.group
      let row = rows[model.id] ?? makeRow(model.id)
      row.model = model
      row.isActive = model.id == activeId
      row.isHidden = model.group.flatMap { groupsById[$0]?.collapsed } ?? false
      if !row.isHidden { ordered.append(row) }
    }
    order = models.map(\.id)
    if activeId != self.activeId { revealActive = true }
    self.activeId = activeId
    needsLayout = true
  }

  func update(_ model: TabItemModel) { rows[model.id]?.model = model }

  /// Scroll the visible tab's row into view (also when the list changes
  /// around it, e.g. a group above it expands).
  func revealActiveRow() {
    revealActive = true
    needsLayout = true
  }

  /// Where Search Tabs hangs from: the header's button.
  var searchAnchor: NSView { collapsed ? collapseButton : searchButton }

  /// The group's header row, to anchor its editor.
  func groupRow(for id: Int) -> NSView? { groupRows[id] }

  private func makeRow(_ id: Int) -> VerticalTabRow {
    let row = VerticalTabRow()
    row.collapsed = collapsed
    row.onSelect = { [weak self] in self?.onSelect(id) }
    row.onClose = { [weak self] in self?.onClose(id) }
    row.contextMenu = { [weak self] in self?.tabMenu(id) }
    row.onDrag = { [weak self] phase, y in self?.drag(id: id, phase: phase, y: y) }
    list.addSubview(row)
    rows[id] = row
    return row
  }

  private func makeGroupRow(_ id: Int) -> VerticalGroupRow {
    let row = VerticalGroupRow()
    row.collapsed = collapsed
    row.onClick = { [weak self] in self?.onToggleGroup(id) }
    row.onRightClick = { [weak self, weak row] in if let row { self?.onEditGroup(id, row) } }
    row.onDrag = { [weak self] phase, y in self?.dragGroup(id: id, phase: phase, y: y) }
    list.addSubview(row)
    groupRows[id] = row
    return row
  }

  // MARK: Layout

  override func layout() {
    super.layout()
    let h = VerticalTabsView.headerHeight
    header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)
    // Expanded: the button sits right of the traffic lights; collapsed, the
    // column is narrower than they are, so it goes under them.
    collapseButton.frame = collapsed
      ? NSRect(x: (bounds.width - 28) / 2, y: h + 1, width: 28, height: 28)
      : NSRect(x: headerInset, y: (h - 28) / 2, width: 28, height: 28)
    searchButton.frame = NSRect(x: bounds.width - 10 - 28, y: (h - 28) / 2, width: 28, height: 28)
    let top = collapsed ? h + 30 : h
    line.frame = NSRect(x: 12, y: top, width: bounds.width - 24, height: 1)
    scroll.frame = NSRect(x: 0, y: top + 1, width: bounds.width, height: bounds.height - top - 1)
    edge.frame = NSRect(x: bounds.width - 3, y: 0, width: 3, height: bounds.height)

    let inset: CGFloat = collapsed ? 6 : 10
    let width = bounds.width - 2 * inset
    var y: CGFloat = 8
    for view in ordered {
      let moving = view === dragging.flatMap({ rows[$0.id] })
        || (draggingGroup.map { g in view === groupRows[g.id] || (view as? VerticalTabRow)?.model.group == g.id } ?? false)
      if !moving { view.frame = NSRect(x: inset, y: y, width: width, height: VerticalTabsView.rowHeight) }
      y += VerticalTabsView.rowHeight + 2
    }
    newTab.frame = NSRect(x: inset, y: y + 4, width: width, height: VerticalTabsView.rowHeight)
    list.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(y + 4 + VerticalTabsView.rowHeight + 8,
                                                                   scroll.contentSize.height))
    if revealActive, let id = activeId, let row = rows[id], !row.isHidden, !isHidden {
      revealActive = false
      list.scrollToVisible(row.frame.insetBy(dx: 0, dy: -8))
    }
  }

  // MARK: Drag (the same rules as the horizontal strip)

  /// Where tab `id` sits along the list: its row, or for a tab in a
  /// collapsed group, the group's header.
  private func rowFrame(_ id: Int) -> NSRect? {
    guard let row = rows[id] else { return nil }
    if row.isHidden { return row.model.group.flatMap { groupRows[$0]?.frame } }
    return row.frame
  }

  /// Near the top or bottom of the visible list, scroll a little.
  private func autoScroll(_ y: CGFloat) {
    let visible = scroll.contentView.bounds
    let step: CGFloat = y < visible.minY + 24 ? -8 : (y > visible.maxY - 24 ? 8 : 0)
    guard step != 0 else { return }
    let maxY = max(0, list.frame.height - visible.height)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(visible.minY + step, 0), maxY)))
    scroll.reflectScrolledClipView(scroll.contentView)
  }

  private func drag(id: Int, phase: TabItemView.DragPhase, y: CGFloat) {
    guard let row = rows[id], !collapsed else { return }
    switch phase {
    case .began:
      dragging = (id, y - row.frame.minY, row.model.group)
      dropped = nil
      row.layer?.zPosition = 1
    case .moved:
      guard let drag = dragging else { return }
      if tearOff.track(over: self, title: row.model.title, color: nil) { return }
      autoScroll(y)
      row.frame.origin.y = min(max(y - drag.grabOffset, 0), list.frame.height - row.frame.height)
      let others = order.filter { $0 != id }
      let next = others.firstIndex { (rowFrame($0)?.midY ?? 0) > row.frame.midY } ?? others.count
      let neighbor = { (index: Int, before: Bool) -> GroupDropRule.Neighbor? in
        guard others.indices.contains(index), let r = self.rows[others[index]], let frame = self.rowFrame(others[index])
        else { return nil }
        let past = before ? frame.maxY - row.frame.midY : row.frame.midY - frame.minY
        return GroupDropRule.Neighbor(group: r.isHidden ? nil : r.model.group, overlap: past / frame.height)
      }
      let group = GroupDropRule.group(before: neighbor(next - 1, true), after: neighbor(next, false),
                                      origin: drag.origin)
      guard dropped?.index != next || dropped?.group != group else { return }
      dropped = (next, group)
      onMoveTab(id, next, group)
    case .ended:
      dragging = nil
      dropped = nil
      row.layer?.zPosition = 0
      needsLayout = true
      if let point = tearOff.end() { onTearOff(.tab(id), point) }
    }
  }

  private func dragGroup(id: Int, phase: TabItemView.DragPhase, y: CGFloat) {
    guard let header = groupRows[id], !collapsed else { return }
    let members = order.compactMap { rows[$0] }.filter { $0.model.group == id && !$0.isHidden }
    switch phase {
    case .began:
      draggingGroup = (id, y - header.frame.minY)
      dropped = nil
      ([header] + members).forEach { $0.layer?.zPosition = 1 }
    case .moved:
      guard let grab = draggingGroup?.grabOffset else { return }
      if tearOff.track(over: self, title: header.model.name, color: header.model.color) { return }
      autoScroll(y)
      let dy = min(max(y - grab, 0), list.frame.height - header.frame.height) - header.frame.minY
      ([header] + members).forEach { $0.frame.origin.y += dy }
      let mid = ((members.last?.frame.maxY ?? header.frame.maxY) + header.frame.minY) / 2
      // Units without this group: each ungrouped tab, each group's span.
      var spans: [ClosedRange<CGFloat>] = []
      var lastGroup: Int?
      for tabId in order {
        guard let r = rows[tabId], r.model.group != id, let frame = rowFrame(tabId) else { continue }
        if let g = r.model.group, g == lastGroup, let span = spans.last {
          spans[spans.count - 1] = span.lowerBound...max(span.upperBound, frame.maxY)
        } else {
          let start = r.model.group.flatMap { groupRows[$0]?.frame.minY } ?? frame.minY
          spans.append(start...max(start, frame.maxY))
        }
        lastGroup = r.model.group
      }
      let target = spans.firstIndex { ($0.lowerBound + $0.upperBound) / 2 > mid } ?? spans.count
      guard dropped?.index != target else { return }
      dropped = (target, id)
      onMoveGroup(id, target)
    case .ended:
      draggingGroup = nil
      dropped = nil
      ([header] + members).forEach { $0.layer?.zPosition = 0 }
      needsLayout = true
      if let point = tearOff.end() { onTearOff(.group(id), point) }
    }
  }

  /// Where a tab dropped at this screen point goes: its index among the
  /// list's tabs, or nil when the point is not over the sidebar.
  func dropIndex(atScreen point: NSPoint) -> Int? {
    guard let window, !isHidden else { return nil }
    let inWindow = window.convertPoint(fromScreen: point)
    guard bounds.contains(convert(inWindow, from: nil)) else { return nil }
    let y = list.convert(inWindow, from: nil).y
    return order.filter { (rowFrame($0)?.midY ?? 0) < y }.count
  }
}

/// The header: empty space here moves the window, as a title bar does.
private final class HeaderView: NSView {
  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseDown(with event: NSEvent) { TitleBar.mouseDown(event, in: window) }
}

private final class FlippedView: NSView {
  override var isFlipped: Bool { true }
}

/// One tab in the sidebar: favicon (or spinner), title, close button; a line
/// in the group color on the left for tabs in a group.
final class VerticalTabRow: FillView {
  var model = TabItemModel(id: 0, title: "", url: "", favicon: nil, loading: false) {
    didSet { if model.group != oldValue.group { needsLayout = true }; apply() }
  }
  var isActive = false { didSet { if oldValue != isActive { apply() } } }
  var collapsed = false { didSet { needsLayout = true; apply() } }
  var onSelect: () -> Void = {}
  var onClose: () -> Void = {}
  var contextMenu: () -> NSMenu? = { nil }
  /// Dragging the row (y in the list's coordinates).
  var onDrag: (TabItemView.DragPhase, CGFloat) -> Void = { _, _ in }
  private var drag = DragTracker()

  private let icon = NSImageView()
  private let spinner = NSProgressIndicator()
  private let title = NSTextField(labelWithString: "")
  private lazy var close = IconButton(symbol: "xmark", label: "Close Tab", pointSize: 9,
                                      target: self, action: #selector(closeClicked))
  private let groupLine = FillView()
  private var hovered = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    cornerRadius = 8
    icon.imageScaling = .scaleProportionallyUpOrDown
    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false
    title.font = .systemFont(ofSize: 13)
    title.lineBreakMode = .byTruncatingTail
    close.translatesAutoresizingMaskIntoConstraints = true
    close.constraints.forEach { close.removeConstraint($0) }
    close.layer?.cornerRadius = 5
    groupLine.cornerRadius = 1
    for view in [icon, spinner, title, close, groupLine] as [NSView] { addSubview(view) }
  }

  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let h = bounds.height
    // A tab in a group is indented, with the group's line where the group
    // header's dot is.
    let indent: CGFloat = model.group != nil && !collapsed ? 30 : 0
    let iconX = collapsed ? (bounds.width - 16) / 2 : 10 + indent
    icon.frame = NSRect(x: iconX, y: (h - 16) / 2, width: 16, height: 16)
    spinner.frame = icon.frame
    close.frame = NSRect(x: bounds.width - 26, y: (h - 18) / 2, width: 18, height: 18)
    title.frame = NSRect(x: iconX + 24, y: (h - 17) / 2, width: max(0, bounds.width - iconX - 24 - 30), height: 17)
    groupLine.frame = NSRect(x: 30, y: 4, width: 2, height: h - 8)
    apply()
  }

  private func apply() {
    title.stringValue = model.title
    title.textColor = isActive ? .labelColor : .secondaryLabelColor
    title.isHidden = collapsed
    toolTip = model.title == model.url ? model.url : "\(model.title)\n\(model.url)"
    if model.state != .OK {
      spinner.stopAnimation(nil)
      icon.isHidden = false
      let crashed = model.state == .crashed
      icon.image = NSImage(systemSymbolName: crashed ? "exclamationmark.triangle.fill" : "hourglass",
                           accessibilityDescription: crashed ? "Crashed" : "Not responding")
      icon.contentTintColor = crashed ? .secondaryLabelColor : .systemOrange
    } else if model.loading {
      icon.isHidden = true
      spinner.startAnimation(nil)
    } else {
      spinner.stopAnimation(nil)
      icon.isHidden = false
      icon.image = model.favicon ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
      icon.contentTintColor = model.favicon == nil ? .tertiaryLabelColor : nil
    }
    close.isHidden = collapsed || !(isActive || hovered)
    groupLine.fill = model.groupColor
    groupLine.isHidden = model.groupColor == nil || collapsed
    fill = isActive ? Theme.page : (hovered ? Theme.hover : nil)
  }

  @objc private func closeClicked() { onClose() }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                   owner: self))
  }

  override func mouseEntered(with event: NSEvent) { hovered = true; apply() }
  override func mouseExited(with event: NSEvent) { hovered = false; apply() }
  override func mouseDown(with event: NSEvent) {
    drag.down(event, in: superview)
    onSelect()
  }
  override func mouseDragged(with event: NSEvent) { drag.dragged(event, in: superview, onDrag) }
  override func mouseUp(with event: NSEvent) { _ = drag.up(event, in: superview, onDrag) }
  override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { onClose() } }  // middle click
  override func menu(for event: NSEvent) -> NSMenu? { contextMenu() }
}

/// A group's header row: disclosure marker, color dot, name in the group's
/// color. Collapsed sidebar: only the dot.
final class VerticalGroupRow: FillView {
  var model = GroupItemModel(id: 0, name: "", color: .gray, collapsed: false) { didSet { apply() } }
  var collapsed = false { didSet { needsLayout = true; apply() } }
  var onClick: () -> Void = {}
  var onRightClick: () -> Void = {}
  var onDrag: (TabItemView.DragPhase, CGFloat) -> Void = { _, _ in }
  private var drag = DragTracker()

  private let marker = NSImageView()
  private let dot = FillView()
  private let label = NSTextField(labelWithString: "")
  private var hovered = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    cornerRadius = 8
    dot.cornerRadius = 5
    label.font = .systemFont(ofSize: 13, weight: .semibold)
    label.lineBreakMode = .byTruncatingTail
    marker.contentTintColor = .secondaryLabelColor
    for view in [marker, dot, label] as [NSView] { addSubview(view) }
  }

  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let h = bounds.height
    if collapsed {
      dot.frame = NSRect(x: (bounds.width - 10) / 2, y: (h - 10) / 2, width: 10, height: 10)
    } else {
      marker.frame = NSRect(x: 8, y: (h - 12) / 2, width: 12, height: 12)
      dot.frame = NSRect(x: 26, y: (h - 10) / 2, width: 10, height: 10)
      label.frame = NSRect(x: 44, y: (h - 17) / 2, width: max(0, bounds.width - 52), height: 17)
    }
    apply()
  }

  private func apply() {
    marker.image = NSImage(systemSymbolName: model.collapsed ? "chevron.right" : "chevron.down",
                           accessibilityDescription: model.collapsed ? "Expand" : "Collapse")?
      .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
    marker.isHidden = collapsed
    label.isHidden = collapsed
    label.stringValue = model.name.isEmpty ? "Unnamed group" : model.name
    label.textColor = model.name.isEmpty ? .secondaryLabelColor : model.color
    dot.fill = model.color
    toolTip = model.name.isEmpty ? "Unnamed group" : model.name
    fill = hovered ? Theme.hover : nil
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                   owner: self))
  }

  override func mouseEntered(with event: NSEvent) { hovered = true; apply() }
  override func mouseExited(with event: NSEvent) { hovered = false; apply() }
  // A click collapses or expands; moving more than 4 pt first is a drag.
  override func mouseDown(with event: NSEvent) { drag.down(event, in: superview) }
  override func mouseDragged(with event: NSEvent) { drag.dragged(event, in: superview, onDrag) }
  override func mouseUp(with event: NSEvent) { if !drag.up(event, in: superview, onDrag) { onClick() } }
  override func rightMouseDown(with event: NSEvent) { onRightClick() }
}

/// Mouse down, drag past 4 pt, mouse up: the vertical position along the
/// list, reported as drag phases (TabItemView does the same horizontally).
private struct DragTracker {
  private var start: CGFloat?
  private var dragging = false

  mutating func down(_ event: NSEvent, in view: NSView?) {
    start = view?.convert(event.locationInWindow, from: nil).y
    dragging = false
  }

  mutating func dragged(_ event: NSEvent, in view: NSView?, _ report: (TabItemView.DragPhase, CGFloat) -> Void) {
    guard let start, let y = view?.convert(event.locationInWindow, from: nil).y else { return }
    if !dragging {
      guard abs(y - start) > 4 else { return }
      dragging = true
      report(.began, start)
    }
    report(.moved, y)
  }

  /// Whether this ended a drag (false: it was a click).
  mutating func up(_ event: NSEvent, in view: NSView?, _ report: (TabItemView.DragPhase, CGFloat) -> Void) -> Bool {
    defer { start = nil; dragging = false }
    guard dragging, let y = view?.convert(event.locationInWindow, from: nil).y else { return false }
    report(.ended, y)
    return true
  }
}

/// Chrome's full-width "+" after the last tab.
private final class NewTabRow: FillView {
  var onClick: () -> Void = {}
  var collapsed = false

  private let plus = NSImageView(image: NSImage(systemSymbolName: "plus", accessibilityDescription: "New Tab")!
    .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))!)
  private var hovered = false { didSet { fill = hovered ? Theme.selection : Theme.hover } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    cornerRadius = 8
    fill = Theme.hover
    plus.contentTintColor = .secondaryLabelColor
    addSubview(plus)
    toolTip = "New Tab"
  }

  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    plus.frame = NSRect(x: (bounds.width - 18) / 2, y: (bounds.height - 18) / 2, width: 18, height: 18)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                   owner: self))
  }

  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override func mouseDown(with event: NSEvent) { onClick() }
}

/// Chrome's collapse / expand icon for vertical tabs: three lines and a
/// chevron pointing the way the sidebar will go ("≡‹" collapses, "≡›"
/// expands). A template image, so it takes the button's tint.
enum SidebarIcon {
  static func image(collapsed: Bool) -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 14), flipped: true) { _ in
      NSColor.black.setStroke()
      let lines = NSBezierPath()
      lines.lineWidth = 1.5
      lines.lineCapStyle = .round
      for (y, length) in [(2.0, 11.0), (7.0, 8.0), (12.0, 11.0)] {
        lines.move(to: NSPoint(x: 1, y: y))
        lines.line(to: NSPoint(x: 1 + length, y: y))
      }
      lines.stroke()
      let chevron = NSBezierPath()
      chevron.lineWidth = 1.5
      chevron.lineCapStyle = .round
      chevron.lineJoinStyle = .round
      let (tip, back): (CGFloat, CGFloat) = collapsed ? (17, 13.5) : (13.5, 17)
      chevron.move(to: NSPoint(x: back, y: 3.5))
      chevron.line(to: NSPoint(x: tip, y: 7))
      chevron.line(to: NSPoint(x: back, y: 10.5))
      chevron.stroke()
      return true
    }
    image.isTemplate = true
    return image
  }

  /// Chrome's Search Tabs icon: short lines with a magnifier after them.
  static let search: NSImage = {
    let image = NSImage(size: NSSize(width: 18, height: 14), flipped: true) { _ in
      NSColor.black.setStroke()
      let path = NSBezierPath()
      path.lineWidth = 1.5
      path.lineCapStyle = .round
      for (y, length) in [(2.5, 6.0), (7.0, 4.0), (11.5, 6.0)] {
        path.move(to: NSPoint(x: 1, y: y))
        path.line(to: NSPoint(x: 1 + length, y: y))
      }
      path.appendOval(in: NSRect(x: 9, y: 2.5, width: 6.5, height: 6.5))
      path.move(to: NSPoint(x: 14.6, y: 8.1))
      path.line(to: NSPoint(x: 17, y: 10.5))
      path.stroke()
      return true
    }
    image.isTemplate = true
    return image
  }()
}
