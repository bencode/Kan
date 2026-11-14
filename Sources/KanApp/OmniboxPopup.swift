import AppKit

/// The address bar's dropdown: a borderless child window under the address
/// field, one row per suggestion, the selected row highlighted. Keyboard
/// handling stays in the address field; the popup follows the mouse.
final class OmniboxPopup: NSObject {
  /// A row was clicked.
  var onChoose: (Suggestion) -> Void = { _ in }
  /// Shortcut shown on a command row, e.g. "⌥⌘I".
  var shortcut: (Suggestion) -> String? = { _ in nil }

  static let rowHeight: CGFloat = 32
  private static let inset: CGFloat = 6

  private let panel: NSPanel
  private let list = NSStackView()
  private(set) var rows: [Suggestion] = []
  private(set) var selected = 0

  /// Open, even while macOS hides it because Kan is in the background (it
  /// comes back when Kan is active again).
  var isShown: Bool { !rows.isEmpty }
  var selection: Suggestion? { rows.indices.contains(selected) ? rows[selected] : nil }

  override init() {
    panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    super.init()
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    let background = FillView()
    background.fill = Theme.page
    background.cornerRadius = 10
    background.layer?.borderWidth = 0.5
    list.orientation = .vertical
    list.spacing = 0
    list.translatesAutoresizingMaskIntoConstraints = false
    background.addSubview(list)
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: OmniboxPopup.inset),
      list.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -OmniboxPopup.inset),
      list.topAnchor.constraint(equalTo: background.topAnchor, constant: OmniboxPopup.inset),
    ])
    panel.contentView = background
  }

  /// Show `rows` under `anchor`, as wide as it, the first row selected.
  func show(_ rows: [Suggestion], below anchor: NSView) {
    guard !rows.isEmpty, let window = anchor.window else { return hide() }
    self.rows = rows
    selected = 0
    list.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for (i, row) in rows.enumerated() {
      let view = SuggestionRowView(row, shortcut: shortcut(row))
      view.onHover = { [weak self] in self?.select(i) }
      view.onClick = { [weak self] in self?.onChoose(row) }
      list.addArrangedSubview(view)
      view.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
    }
    let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
    let height = CGFloat(rows.count) * OmniboxPopup.rowHeight + 2 * OmniboxPopup.inset
    panel.setFrame(NSRect(x: rect.minX, y: rect.minY - 4 - height, width: rect.width, height: height), display: true)
    if let background = panel.contentView as? FillView {
      window.effectiveAppearance.performAsCurrentDrawingAppearance {
        background.layer?.borderColor = Theme.line.cgColor  // a CGColor: resolve for the current appearance
      }
    }
    if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
    panel.orderFront(nil)
    highlight()
  }

  func hide() {
    panel.parent?.removeChildWindow(panel)
    panel.orderOut(nil)
    rows = []
  }

  /// Move the selection by `delta`, wrapping; returns the new selection.
  @discardableResult
  func move(_ delta: Int) -> Suggestion? {
    guard !rows.isEmpty else { return nil }
    select(((selected + delta) % rows.count + rows.count) % rows.count)
    return selection
  }

  private func select(_ index: Int) {
    selected = index
    highlight()
  }

  private func highlight() {
    for (i, view) in list.arrangedSubviews.enumerated() { (view as? SuggestionRowView)?.selected = i == selected }
  }
}

/// One suggestion: icon, title, a dim detail, and a shortcut for commands.
/// Also the rows of Search Tabs.
final class SuggestionRowView: FillView {
  var onHover: () -> Void = {}
  var onClick: () -> Void = {}
  var selected = false { didSet { fill = selected ? Theme.selection : nil } }

  /// `image` replaces the kind's symbol (a tab's favicon).
  init(_ row: Suggestion, shortcut: String?, image: NSImage? = nil) {
    super.init(frame: .zero)
    cornerRadius = 6
    let symbols: [Suggestion.Kind: String] = [
      .url: "globe", .search: "magnifyingglass", .history: "clock", .tab: "square.on.square", .command: "command",
    ]
    let icon = NSImageView(image: image ?? NSImage(systemSymbolName: symbols[row.kind]!, accessibilityDescription: nil)!
      .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))!)
    icon.imageScaling = .scaleProportionallyUpOrDown
    if image == nil { icon.contentTintColor = .secondaryLabelColor }
    let text = NSMutableAttributedString(string: row.title, attributes: [
      .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
    ])
    if !row.detail.isEmpty, row.detail != row.title {
      text.append(NSAttributedString(string: "  —  " + row.detail, attributes: [
        .font: NSFont.systemFont(ofSize: 13),
        // Addresses in link blue, as Chrome shows them; other details dim.
        .foregroundColor: [.url, .history].contains(row.kind) ? NSColor.linkColor : NSColor.secondaryLabelColor,
      ]))
    }
    let label = NSTextField(labelWithAttributedString: text)
    label.lineBreakMode = .byTruncatingTail
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let keys = NSTextField(labelWithString: shortcut ?? "")
    keys.textColor = .tertiaryLabelColor
    keys.font = .systemFont(ofSize: 12)
    for view in [icon, label, keys] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: OmniboxPopup.rowHeight),
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      icon.centerYAnchor.constraint(equalTo: centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.heightAnchor.constraint(equalToConstant: 16),
      label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
      keys.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 12),
      keys.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      keys.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError() }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                   owner: self))
  }

  override func mouseEntered(with event: NSEvent) { onHover() }
  override func mouseDown(with event: NSEvent) { onClick() }
}
