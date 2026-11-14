import AppKit

/// A group's label at the start of its tabs, as in Chrome: the name on the
/// group's color, or a colored dot for a group without a name. Click to
/// collapse or expand; right-click to edit.
final class GroupChipView: FillView {
  static let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
  static let padding: CGFloat = 10
  static let maxWidth: CGFloat = 120
  static let dotWidth: CGFloat = 24
  /// Space around a chip in the strip.
  static let spacing: CGFloat = 6

  var onClick: () -> Void = {}
  var onRightClick: () -> Void = {}
  /// Dragging the chip moves the whole group (x in the strip's coordinates).
  var onDrag: (TabItemView.DragPhase, CGFloat) -> Void = { _, _ in }
  private var mouseDownX: CGFloat?
  private var didDrag = false
  var model = GroupItemModel(id: 0, name: "", color: .gray, collapsed: false) { didSet { apply() } }

  private let label = NSTextField(labelWithString: "")
  private let dot = FillView()

  override init(frame: NSRect) {
    super.init(frame: frame)
    label.font = GroupChipView.font
    label.lineBreakMode = .byTruncatingTail
    label.alignment = .center
    dot.cornerRadius = 5
    for view in [label, dot] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: GroupChipView.padding - 2),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(GroupChipView.padding - 2)),
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
      dot.centerXAnchor.constraint(equalTo: centerXAnchor),
      dot.centerYAnchor.constraint(equalTo: centerYAnchor),
      dot.widthAnchor.constraint(equalToConstant: 10),
      dot.heightAnchor.constraint(equalToConstant: 10),
    ])
  }

  required init?(coder: NSCoder) { fatalError() }

  override var mouseDownCanMoveWindow: Bool { false }

  /// The chip takes clicks over its label too, so a press anywhere on it
  /// toggles or drags the group.
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

  private func apply() {
    let named = !model.name.isEmpty
    label.isHidden = !named
    dot.isHidden = named
    label.stringValue = model.name
    label.textColor = Theme.groupText
    dot.fill = model.color
    fill = named ? model.color : nil
    cornerRadius = 6
    toolTip = named ? model.name : "Unnamed group"
  }

  // A click collapses or expands; moving more than 4 pt first is a drag.
  override func mouseDown(with event: NSEvent) {
    mouseDownX = superview?.convert(event.locationInWindow, from: nil).x
    didDrag = false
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
    if didDrag, let x = superview?.convert(event.locationInWindow, from: nil).x {
      onDrag(.ended, x)
    } else if mouseDownX != nil {
      onClick()
    }
    mouseDownX = nil
    didDrag = false
  }

  override func rightMouseDown(with event: NSEvent) { onRightClick() }
}

/// Chrome's group editor: name, colors, and actions on the group. Every
/// action is a command, run through `run`.
final class GroupEditorBubble: NSObject, NSPopoverDelegate, NSTextFieldDelegate {
  var run: (String, [String: Any]) -> Void = { _, _ in }

  private let popover = NSPopover()
  private let name = NSTextField()
  private var swatches: [NSButton] = []
  private var group = 0
  private var color = ""

  override init() {
    super.init()
    name.placeholderString = "Name this group"
    name.delegate = self
    name.focusRingType = .none
    let colors = NSStackView(views: GroupColor.allCases.map { color in
      let button = SwatchButton(color: color.color, target: self, action: #selector(pickColor(_:)))
      button.identifier = NSUserInterfaceItemIdentifier(color.rawValue)
      button.toolTip = color.rawValue.capitalized
      swatches.append(button)
      return button
    })
    colors.spacing = 6
    func action(_ title: String, _ selector: Selector) -> NSButton {
      let button = NSButton(title: title, target: self, action: selector)
      button.isBordered = false
      button.alignment = .left
      button.contentTintColor = .labelColor
      return button
    }
    let stack = NSStackView(views: [
      name, colors, separator(),
      action("New Tab in Group", #selector(newTab)),
      action("Ungroup", #selector(ungroup)),
      action("Close Group", #selector(closeGroup)),
    ])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 8
    stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 10, right: 14)
    name.widthAnchor.constraint(equalTo: colors.widthAnchor).isActive = true
    let controller = NSViewController()
    controller.view = stack
    popover.contentViewController = controller
    popover.behavior = .transient
    popover.delegate = self
  }

  private func separator() -> NSView {
    let line = NSBox()
    line.boxType = .separator
    return line
  }

  func show(group: GroupItemModel, colorName: String, below anchor: NSView) {
    self.group = group.id
    color = colorName
    name.stringValue = group.name
    for swatch in swatches { swatch.state = swatch.identifier?.rawValue == colorName ? .on : .off }
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    popover.contentViewController?.view.window?.makeFirstResponder(name)
  }

  /// The name is committed on Return and when the bubble closes.
  private func commitName() {
    run("group.rename", ["group": group, "name": name.stringValue])
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
    popover.performClose(nil)
    return true
  }

  func popoverDidClose(_ notification: Notification) { commitName() }

  @objc private func pickColor(_ sender: NSButton) {
    guard let name = sender.identifier?.rawValue else { return }
    color = name
    for swatch in swatches { swatch.state = swatch === sender ? .on : .off }
    run("group.color", ["group": group, "color": name])
  }

  @objc private func newTab() {
    popover.performClose(nil)
    run("tab.open", ["group": group])
  }

  @objc private func ungroup() {
    popover.performClose(nil)
    run("group.ungroup", ["group": group])
  }

  @objc private func closeGroup() {
    popover.performClose(nil)
    run("group.close", ["group": group])
  }
}

/// A round color swatch; the selected one has a ring.
private final class SwatchButton: NSButton {
  private let swatch: NSColor

  init(color: NSColor, target: AnyObject, action: Selector) {
    swatch = color
    super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
    self.target = target
    self.action = action
    isBordered = false
    title = ""
    setButtonType(.toggle)
    translatesAutoresizingMaskIntoConstraints = false
    widthAnchor.constraint(equalToConstant: 20).isActive = true
    heightAnchor.constraint(equalToConstant: 20).isActive = true
  }

  required init?(coder: NSCoder) { fatalError() }

  override var state: NSControl.StateValue { didSet { needsDisplay = true } }

  override func draw(_ dirtyRect: NSRect) {
    swatch.setFill()
    NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4)).fill()
    if state == .on {
      swatch.setStroke()
      let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
      ring.lineWidth = 1.5
      ring.stroke()
    }
  }
}
