import AppKit
import CEFBridge

struct TabItemModel {
  let id: Int
  var title: String
  var url: String
  var favicon: NSImage?
  var loading: Bool
  var state: KanPageState = .OK
}

/// The row of tabs drawn in the window's title bar area.
///
/// Tab views are keyed by tab id and reused across updates, so reordering only
/// moves frames (animated) instead of rebuilding views. Empty space drags the
/// window; double-clicking it zooms, like a regular title bar.
final class TabStripView: FillView {
  static let height: CGFloat = 38
  private static let tabHeight: CGFloat = 30
  private static let maxTabWidth: CGFloat = 220
  private static let minTabWidth: CGFloat = 44

  var leadingInset: CGFloat = 84 { didSet { needsLayout = true } }
  var onSelect: (Int) -> Void = { _ in }
  var onClose: (Int) -> Void = { _ in }
  var onMove: (Int, Int) -> Void = { _, _ in }  // tab id, new index
  var onNewTab: () -> Void = {}

  private var views: [Int: TabItemView] = [:]
  private var order: [Int] = []
  private var activeId: Int?
  private var dragging: (id: Int, grabOffset: CGFloat)?
  private lazy var newTabButton = IconButton(symbol: "plus", label: "New Tab", pointSize: 13,
                                             target: self, action: #selector(newTabClicked))

  override init(frame: NSRect) {
    super.init(frame: frame)
    fill = Theme.chrome
    newTabButton.translatesAutoresizingMaskIntoConstraints = true
    newTabButton.constraints.forEach { newTabButton.removeConstraint($0) }
    addSubview(newTabButton)
  }

  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { true }

  override func mouseUp(with event: NSEvent) {
    guard event.clickCount == 2 else { return }
    let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")
    action == "Minimize" ? window?.performMiniaturize(nil) : window?.performZoom(nil)
  }

  @objc private func newTabClicked() { onNewTab() }

  // MARK: Model

  func setTabs(_ models: [TabItemModel], activeId: Int?) {
    let ids = Set(models.map(\.id))
    for (id, view) in views where !ids.contains(id) {
      view.removeFromSuperview()
      views[id] = nil
    }
    for model in models {
      let view = views[model.id] ?? makeView(id: model.id)
      view.model = model
    }
    order = models.map(\.id)
    self.activeId = activeId
    for (id, view) in views { view.isActive = id == activeId }
    updateSeparators()
    needsLayout = true
  }

  func update(_ model: TabItemModel) {
    views[model.id]?.model = model
  }

  private func makeView(id: Int) -> TabItemView {
    let view = TabItemView(frame: .zero)
    view.onSelect = { [weak self] in self?.onSelect(id) }
    view.onClose = { [weak self] in self?.onClose(id) }
    view.onDrag = { [weak self] phase, x in self?.drag(id: id, phase: phase, x: x) }
    view.onHoverChange = { [weak self] in self?.updateSeparators() }
    // New tabs grow in from the new-tab button.
    view.frame = NSRect(x: newTabButton.frame.minX, y: 4, width: 0, height: TabStripView.tabHeight)
    addSubview(view, positioned: .below, relativeTo: newTabButton)
    views[id] = view
    return view
  }

  /// Separators sit between two tabs that are both inactive and not hovered.
  private func updateSeparators() {
    for (i, id) in order.enumerated() {
      guard let view = views[id] else { continue }
      let next = i + 1 < order.count ? views[order[i + 1]] : nil
      view.showSeparator = next != nil && !view.isActive && !view.isHovered
        && !(next!.isActive || next!.isHovered)
    }
  }

  // MARK: Layout

  private var tabWidth: CGFloat {
    let available = bounds.width - leadingInset - 44
    guard !order.isEmpty else { return TabStripView.maxTabWidth }
    return max(TabStripView.minTabWidth, min(TabStripView.maxTabWidth, floor(available / CGFloat(order.count))))
  }

  override func layout() {
    super.layout()
    let width = tabWidth, y = bounds.height - TabStripView.tabHeight
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.18
      context.allowsImplicitAnimation = true
      for (i, id) in order.enumerated() where id != dragging?.id {
        let frame = NSRect(x: leadingInset + CGFloat(i) * width, y: y, width: width, height: TabStripView.tabHeight)
        if views[id]?.frame != frame { views[id]?.animator().frame = frame }
      }
    }
    newTabButton.frame = NSRect(x: leadingInset + CGFloat(order.count) * width + 4,
                                y: y + (TabStripView.tabHeight - 28) / 2 - 1, width: 28, height: 28)
  }

  // MARK: Drag to reorder

  private func drag(id: Int, phase: TabItemView.DragPhase, x: CGFloat) {
    guard let view = views[id] else { return }
    switch phase {
    case .began:
      dragging = (id, x - view.frame.minX)
      view.layer?.zPosition = 1
    case .moved:
      guard let grab = dragging?.grabOffset else { return }
      let width = tabWidth
      let minX = leadingInset, maxX = leadingInset + CGFloat(order.count - 1) * width
      view.frame.origin.x = min(max(x - grab, minX), maxX)
      let target = Int(((view.frame.midX - leadingInset) / width).rounded(.down))
      let clamped = min(max(target, 0), order.count - 1)
      if let from = order.firstIndex(of: id), from != clamped {
        order.remove(at: from)
        order.insert(id, at: clamped)
        onMove(id, clamped)
        updateSeparators()
        needsLayout = true
      }
    case .ended:
      dragging = nil
      view.layer?.zPosition = 0
      needsLayout = true
    }
  }
}

/// One tab: favicon (or spinner), title, close button.
final class TabItemView: FillView {
  enum DragPhase { case began, moved, ended }

  var model = TabItemModel(id: 0, title: "", url: "", favicon: nil, loading: false) { didSet { apply() } }
  var isActive = false { didSet { if oldValue != isActive { apply() } } }
  private(set) var isHovered = false
  var showSeparator = false { didSet { separator.isHidden = !showSeparator } }
  var onSelect: () -> Void = {}
  var onClose: () -> Void = {}
  var onDrag: (DragPhase, CGFloat) -> Void = { _, _ in }
  var onHoverChange: () -> Void = {}

  private let icon = NSImageView()
  private let spinner = NSProgressIndicator()
  private let title = NSTextField(labelWithString: "")
  private lazy var close = IconButton(symbol: "xmark", label: "Close Tab", pointSize: 9,
                                      target: self, action: #selector(closeClicked))
  private let separator = FillView()
  private var mouseDownX: CGFloat?
  private var didDrag = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    cornerRadius = 9
    maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]  // top corners (layer y is up)

    icon.imageScaling = .scaleProportionallyUpOrDown
    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false
    title.font = .systemFont(ofSize: 12)
    title.lineBreakMode = .byTruncatingTail
    title.cell?.truncatesLastVisibleLine = true
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    close.highlightOnHover = true
    separator.fill = Theme.separator
    separator.isHidden = true

    for view in [icon, spinner, title, close, separator] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    close.constraints.forEach { close.removeConstraint($0) }
    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      icon.centerYAnchor.constraint(equalTo: centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.heightAnchor.constraint(equalToConstant: 16),
      spinner.centerXAnchor.constraint(equalTo: icon.centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
      spinner.widthAnchor.constraint(equalToConstant: 16),
      spinner.heightAnchor.constraint(equalToConstant: 16),
      title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
      title.centerYAnchor.constraint(equalTo: centerYAnchor),
      title.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -4),
      close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
      close.centerYAnchor.constraint(equalTo: centerYAnchor),
      close.widthAnchor.constraint(equalToConstant: 18),
      close.heightAnchor.constraint(equalToConstant: 18),
      separator.trailingAnchor.constraint(equalTo: trailingAnchor),
      separator.centerYAnchor.constraint(equalTo: centerYAnchor),
      separator.widthAnchor.constraint(equalToConstant: 1),
      separator.heightAnchor.constraint(equalToConstant: 16),
    ])
    close.layer?.cornerRadius = 5
  }

  required init?(coder: NSCoder) { fatalError() }

  override var mouseDownCanMoveWindow: Bool { false }

  private func apply() {
    title.stringValue = model.title
    title.textColor = isActive ? .labelColor : .secondaryLabelColor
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
      if let favicon = model.favicon {
        icon.image = favicon
        icon.contentTintColor = nil
      } else {
        icon.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        icon.contentTintColor = .tertiaryLabelColor
      }
    }
    let narrow = frame.width > 0 && frame.width < 70
    title.isHidden = narrow
    close.isHidden = !(isActive || isHovered) || (narrow && !isActive)
    fill = isActive ? Theme.page : (isHovered ? Theme.hover : nil)
  }

  override func layout() {
    super.layout()
    apply()
  }

  @objc private func closeClicked() { onClose() }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                   owner: self))
  }

  override func mouseEntered(with event: NSEvent) { setHovered(true) }
  override func mouseExited(with event: NSEvent) { setHovered(false) }

  private func setHovered(_ hovered: Bool) {
    isHovered = hovered
    apply()
    onHoverChange()
  }

  override func mouseDown(with event: NSEvent) {
    mouseDownX = superview?.convert(event.locationInWindow, from: nil).x
    didDrag = false
    onSelect()
  }

  override func mouseDragged(with event: NSEvent) {
    guard let start = mouseDownX, let x = superview?.convert(event.locationInWindow, from: nil).x else { return }
    if !didDrag {
      guard abs(x - start) > 4 else { return }
      didDrag = true
      onDrag(.began, start)
    }
    onDrag(.moved, x)
  }

  override func mouseUp(with event: NSEvent) {
    if didDrag, let x = superview?.convert(event.locationInWindow, from: nil).x { onDrag(.ended, x) }
    mouseDownX = nil
    didDrag = false
  }

  // Middle click closes, as in every other browser.
  override func otherMouseUp(with event: NSEvent) {
    if event.buttonNumber == 2 { onClose() }
  }
}
