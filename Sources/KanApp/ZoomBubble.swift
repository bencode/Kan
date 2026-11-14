import AppKit
import CEFBridge

/// Chrome's zoom bubble: the zoom level with − / + and Reset, shown under the
/// address bar's zoom icon. After a keyboard or menu zoom it closes by itself
/// unless the pointer is over it; opened from the icon it stays until you
/// click elsewhere.
final class ZoomBubble: NSObject, NSPopoverDelegate {
  /// A − / + / Reset click. The owner zooms and calls `update`.
  var onZoom: (KanZoom) -> Void = { _ in }
  var onClose: () -> Void = {}

  private let popover = NSPopover()
  private let label = NSTextField(labelWithString: "")
  private lazy var outButton = IconButton(symbol: "minus", label: "Zoom Out", pointSize: 13,
                                          target: self, action: #selector(zoomOut))
  private lazy var inButton = IconButton(symbol: "plus", label: "Zoom In", pointSize: 13,
                                         target: self, action: #selector(zoomIn))
  private var closeTimer: Timer?
  private var autoClose = false
  private var hovering = false

  var isShown: Bool { popover.isShown }

  override init() {
    super.init()
    label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    label.alignment = .right
    let reset = NSButton(title: "Reset", target: self, action: #selector(resetZoom))
    reset.bezelStyle = .rounded
    reset.controlSize = .regular

    let row = NSStackView(views: [label, outButton, inButton, reset])
    row.orientation = .horizontal
    row.spacing = 6
    row.setCustomSpacing(12, after: label)
    row.setCustomSpacing(12, after: inButton)
    row.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 12)
    label.widthAnchor.constraint(equalToConstant: 44).isActive = true

    let content = HoverView()
    content.onHover = { [weak self] inside in
      self?.hovering = inside
      self?.scheduleClose()
    }
    row.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      row.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      row.topAnchor.constraint(equalTo: content.topAnchor),
      row.bottomAnchor.constraint(equalTo: content.bottomAnchor),
    ])
    let controller = NSViewController()
    controller.view = content
    popover.contentViewController = controller
    popover.behavior = .transient
    popover.animates = false
    popover.delegate = self
  }

  func show(percent: Int, canZoomIn: Bool, canZoomOut: Bool, relativeTo anchor: NSView, autoClose: Bool) {
    update(percent: percent, canZoomIn: canZoomIn, canZoomOut: canZoomOut)
    if !popover.isShown {
      popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
      self.autoClose = autoClose
    } else if !autoClose {
      self.autoClose = false  // opened from the icon: stays open
    }
    scheduleClose()
  }

  func update(percent: Int, canZoomIn: Bool, canZoomOut: Bool) {
    label.stringValue = "\(percent)%"
    inButton.isEnabled = canZoomIn
    outButton.isEnabled = canZoomOut
  }

  func close() { popover.performClose(nil) }

  private func scheduleClose() {
    closeTimer?.invalidate()
    closeTimer = nil
    guard autoClose, !hovering, popover.isShown else { return }
    closeTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in self?.close() }
  }

  func popoverDidClose(_ notification: Notification) {
    closeTimer?.invalidate()
    closeTimer = nil
    hovering = false
    onClose()
  }

  @objc private func zoomIn() { onZoom(.in) }
  @objc private func zoomOut() { onZoom(.out) }
  @objc private func resetZoom() { onZoom(.reset) }
}

/// Reports the pointer entering and leaving.
private final class HoverView: NSView {
  var onHover: (Bool) -> Void = { _ in }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                   owner: self))
  }

  override func mouseEntered(with event: NSEvent) { onHover(true) }
  override func mouseExited(with event: NSEvent) { onHover(false) }
}
