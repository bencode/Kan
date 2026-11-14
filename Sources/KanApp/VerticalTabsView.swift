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

  var collapsed = false {
    didSet {
      guard collapsed != oldValue else { return }
      rows.values.forEach { $0.collapsed = collapsed }
      groupRows.values.forEach { $0.collapsed = collapsed }
      newTab.collapsed = collapsed
      collapseButton.setSymbol(collapsed ? "sidebar.left" : "sidebar.leading", label: collapsed ? "Expand Tabs" : "Collapse Tabs")
      needsLayout = true
    }
  }

  /// Room for the traffic lights at the header's leading edge (none in
  /// full screen, where macOS hides them).
  var headerInset: CGFloat = 84 { didSet { needsLayout = true } }

  private let header = HeaderView()
  private let line = FillView()
  private let scroll = NSScrollView()
  private let list = FlippedView()
  private let edge = DividerView()
  private lazy var collapseButton = IconButton(symbol: "sidebar.leading", label: "Collapse Tabs", pointSize: 14,
                                               target: self, action: #selector(collapseClicked))
  private let newTab = NewTabRow()
  private var rows: [Int: VerticalTabRow] = [:]
  private var groupRows: [Int: VerticalGroupRow] = [:]
  /// Row views in list order (group rows, then their tabs).
  private var ordered: [NSView] = []
  private var activeId: Int?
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
    for view in [header, line, scroll, edge, collapseButton] as [NSView] { addSubview(view) }
    collapseButton.translatesAutoresizingMaskIntoConstraints = true
    collapseButton.constraints.forEach { collapseButton.removeConstraint($0) }
    list.addSubview(newTab)
  }

  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  @objc private func collapseClicked() { onCollapse() }

  // MARK: Model

  func setTabs(_ models: [TabItemModel], groups: [GroupItemModel], activeId: Int?) {
    let ids = Set(models.map(\.id))
    for (id, row) in rows where !ids.contains(id) { row.removeFromSuperview(); rows[id] = nil }
    let groupIds = Set(groups.map(\.id))
    for (id, row) in groupRows where !groupIds.contains(id) { row.removeFromSuperview(); groupRows[id] = nil }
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

  /// The group's header row, to anchor its editor.
  func groupRow(for id: Int) -> NSView? { groupRows[id] }

  private func makeRow(_ id: Int) -> VerticalTabRow {
    let row = VerticalTabRow()
    row.collapsed = collapsed
    row.onSelect = { [weak self] in self?.onSelect(id) }
    row.onClose = { [weak self] in self?.onClose(id) }
    row.contextMenu = { [weak self] in self?.tabMenu(id) }
    list.addSubview(row)
    rows[id] = row
    return row
  }

  private func makeGroupRow(_ id: Int) -> VerticalGroupRow {
    let row = VerticalGroupRow()
    row.collapsed = collapsed
    row.onClick = { [weak self] in self?.onToggleGroup(id) }
    row.onRightClick = { [weak self, weak row] in if let row { self?.onEditGroup(id, row) } }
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
    let top = collapsed ? h + 30 : h
    line.frame = NSRect(x: 12, y: top, width: bounds.width - 24, height: 1)
    scroll.frame = NSRect(x: 0, y: top + 1, width: bounds.width, height: bounds.height - top - 1)
    edge.frame = NSRect(x: bounds.width - 3, y: 0, width: 3, height: bounds.height)

    let inset: CGFloat = collapsed ? 6 : 10
    let width = bounds.width - 2 * inset
    var y: CGFloat = 8
    for view in ordered {
      view.frame = NSRect(x: inset, y: y, width: width, height: VerticalTabsView.rowHeight)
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
}

/// The header: empty space here moves the window, as a title bar does.
private final class HeaderView: NSView {
  override var mouseDownCanMoveWindow: Bool { true }
  override func mouseUp(with event: NSEvent) {
    guard event.clickCount == 2 else { return }
    let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")
    action == "Minimize" ? window?.performMiniaturize(nil) : window?.performZoom(nil)
  }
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
  override func mouseDown(with event: NSEvent) { onSelect() }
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
  override func mouseDown(with event: NSEvent) { onClick() }
  override func rightMouseDown(with event: NSEvent) { onRightClick() }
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
