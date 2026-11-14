import AppKit

/// A layer-backed view with a dynamic background color and optional corner radius.
/// Layer colors are CGColors and do not follow appearance changes on their own,
/// so they are re-resolved in updateLayer().
class FillView: NSView {
  var fill: NSColor? { didSet { needsDisplay = true } }
  var cornerRadius: CGFloat = 0 { didSet { needsDisplay = true } }
  var maskedCorners: CACornerMask = [.layerMinXMinYCorner, .layerMaxXMinYCorner,
                                     .layerMinXMaxYCorner, .layerMaxXMaxYCorner]

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
  }

  required init?(coder: NSCoder) { fatalError() }

  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = fill?.cgColor
    }
    layer?.cornerRadius = cornerRadius
    layer?.maskedCorners = maskedCorners
  }
}

/// Borderless icon button with a rounded hover highlight, used in the toolbar
/// and tab strip.
final class IconButton: NSButton {
  private var hovering = false { didSet { applyHover() } }
  var highlightOnHover = true

  init(symbol: String, label: String, pointSize: CGFloat = 14, target: AnyObject?, action: Selector?) {
    super.init(frame: .zero)
    let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(config)
    isBordered = false
    imagePosition = .imageOnly
    toolTip = label
    setAccessibilityLabel(label)
    self.target = target
    self.action = action
    contentTintColor = .secondaryLabelColor
    wantsLayer = true
    layer?.cornerRadius = 7
    translatesAutoresizingMaskIntoConstraints = false
    widthAnchor.constraint(equalToConstant: 28).isActive = true
    heightAnchor.constraint(equalToConstant: 28).isActive = true
  }

  required init?(coder: NSCoder) { fatalError() }

  func setSymbol(_ symbol: String, label: String, pointSize: CGFloat = 14) {
    let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(config)
    toolTip = label
    setAccessibilityLabel(label)
  }

  override var isEnabled: Bool {
    didSet { contentTintColor = isEnabled ? .secondaryLabelColor : .quaternaryLabelColor }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                   owner: self))
  }

  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyHover()
  }

  // NSButton draws its image in draw(_:); switching it to updateLayer() would
  // hide the image, so the hover fill is set on the layer directly.
  private func applyHover() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = (hovering && isEnabled && highlightOnHover) ? Theme.hover.cgColor : nil
    }
  }
}

/// Empty title-bar space (the tab strip, the sidebar header, the toolbar):
/// drag to move the window, double-click to zoom or minimize as the system
/// setting says.
///
/// The browser window is not movable by itself (isMovable = false): macOS
/// would otherwise move it from any part of the title bar it considers
/// empty, including over tabs being dragged. Only these handlers move it.
enum TitleBar {
  static func mouseDown(_ event: NSEvent, in window: NSWindow?) {
    guard let window else { return }
    if event.clickCount == 2 {
      let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")
      action == "Minimize" ? window.performMiniaturize(nil) : window.performZoom(nil)
    } else {
      window.isMovable = true
      window.performDrag(with: event)
      window.isMovable = false
    }
  }
}

/// A FillView whose empty space moves the window (the toolbar).
final class TitleBarFillView: FillView {
  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseDown(with event: NSEvent) { TitleBar.mouseDown(event, in: window) }
}
