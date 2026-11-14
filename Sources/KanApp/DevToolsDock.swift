import AppKit
import KanRPC

/// Where DevTools appear: right of, below or left of the page, or in a
/// separate window, as in Chrome. `host` holds every tab's DevTools view (the
/// controller shows only the active tab's). Switching sides moves `host` as a
/// whole, so DevTools keeps running and nothing reloads. Sizes per side and
/// the window frame are remembered.
final class DevToolsDock: NSObject, NSWindowDelegate {
  enum Side: String, CaseIterable {
    case right, bottom, left, window

    /// The DevTools frontend's name for the side (its dock state).
    var frontendName: String { self == .window ? "undocked" : rawValue }
    init?(frontendName: String) {
      self.init(rawValue: frontendName == "undocked" ? "window" : frontendName)
    }
  }

  static let minSize: CGFloat = 220
  private static let minPage: CGFloat = 240

  /// The user closed the separate DevTools window.
  var onWindowClosed: () -> Void = {}

  /// Container for the DevTools views of all tabs.
  let host = NSView()
  private let divider = DividerView()
  private var window: NSWindow?
  private weak var page: NSView?
  private weak var container: NSView?
  private var isShown = false
  private var sideConstraints: [NSLayoutConstraint] = []
  private var sizeConstraint: NSLayoutConstraint?
  private var top: NSLayoutYAxisAnchor?

  /// Content view of the separate window; created with the dock so the host
  /// can move into it before the window first appears.
  private let windowContent = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 680))

  private(set) var side: Side = Side(rawValue: KanRPC.defaults.string(forKey: "DevToolsSide") ?? "") ?? .right

  private func size(for side: Side) -> CGFloat {
    let saved = KanRPC.defaults.double(forKey: "DevToolsSize.\(side.rawValue)")
    return saved > 0 ? CGFloat(saved) : (side == .bottom ? 320 : 480)
  }

  private func setSize(_ value: CGFloat, for side: Side) {
    KanRPC.defaults.set(Double(value), forKey: "DevToolsSize.\(side.rawValue)")
  }

  /// `page` must be pinned at top by the caller; the dock pins its other edges.
  func install(page: NSView, in container: NSView, below top: NSLayoutYAxisAnchor) {
    self.page = page
    self.container = container
    self.top = top
    divider.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(divider)
    divider.onDrag = { [weak self] point in self?.drag(to: point) }
    applySide()
  }

  /// Show or collapse the DevTools area (whether the active tab has DevTools).
  func setShown(_ shown: Bool) {
    isShown = shown
    updateVisibility()
  }

  /// Re-fit the docked size after the browser window was resized, keeping
  /// some of the page visible.
  func containerDidResize() {
    if isShown, side != .window { sizeConstraint?.constant = clamped(size(for: side)) }
  }

  func setSide(_ side: Side) {
    guard side != self.side else { return }
    self.side = side
    KanRPC.defaults.set(side.rawValue, forKey: "DevToolsSide")
    applySide()
  }

  func setWindowTitle(_ title: String) {
    window?.title = "DevTools – \(title)"
  }

  // MARK: Layout

  private func applySide() {
    guard let page, let container, let top else { return }
    NSLayoutConstraint.deactivate(sideConstraints)
    sideConstraints = []
    sizeConstraint = nil
    // Move the host into the window or back into the browser window. The CEF
    // views inside keep running. Moving a view drops keyboard focus, so put it
    // back if DevTools had it (Chrome keeps DevTools focused across docking).
    let focused = host.window?.firstResponder as? NSView
    let hadFocus = focused?.isDescendant(of: host) == true
    defer {
      if hadFocus, let focused, let window = focused.window {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(focused)
      }
    }
    host.removeFromSuperview()
    if side == .window {
      host.translatesAutoresizingMaskIntoConstraints = true
      host.autoresizingMask = [.width, .height]
      host.frame = windowContent.bounds
      windowContent.addSubview(host)
      sideConstraints = [page.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                         page.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                         page.bottomAnchor.constraint(equalTo: container.bottomAnchor)]
      NSLayoutConstraint.activate(sideConstraints)
      divider.isHidden = true
      updateVisibility()
      return
    }
    host.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(host)
    let dockHost = host
    let vertical = side != .bottom
    divider.vertical = vertical
    let sizeConstraint = vertical ? dockHost.widthAnchor.constraint(equalToConstant: 0)
                                  : dockHost.heightAnchor.constraint(equalToConstant: 0)
    self.sizeConstraint = sizeConstraint
    switch side {
    case .right:
      sideConstraints = [
        page.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        page.trailingAnchor.constraint(equalTo: divider.leadingAnchor),
        page.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        divider.topAnchor.constraint(equalTo: top),
        divider.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        divider.widthAnchor.constraint(equalToConstant: 1),
        dockHost.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
        dockHost.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        dockHost.topAnchor.constraint(equalTo: top),
        dockHost.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      ]
    case .left:
      sideConstraints = [
        dockHost.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        dockHost.topAnchor.constraint(equalTo: top),
        dockHost.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        divider.leadingAnchor.constraint(equalTo: dockHost.trailingAnchor),
        divider.topAnchor.constraint(equalTo: top),
        divider.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        divider.widthAnchor.constraint(equalToConstant: 1),
        page.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
        page.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        page.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      ]
    case .bottom, .window:
      sideConstraints = [
        page.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        page.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        page.bottomAnchor.constraint(equalTo: divider.topAnchor),
        divider.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        divider.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        divider.heightAnchor.constraint(equalToConstant: 1),
        dockHost.topAnchor.constraint(equalTo: divider.bottomAnchor),
        dockHost.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        dockHost.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        dockHost.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      ]
    }
    sideConstraints.append(sizeConstraint)
    NSLayoutConstraint.activate(sideConstraints)
    updateVisibility()
  }

  private func updateVisibility() {
    let shown = isShown
    if side == .window {
      divider.isHidden = true
      if shown { showWindow() } else { window?.orderOut(nil) }
    } else {
      window?.orderOut(nil)
      sizeConstraint?.constant = shown ? clamped(size(for: side)) : 0
      divider.isHidden = !shown
    }
  }

  /// Keep at least `minPage` of the page visible when the window is small.
  private func clamped(_ value: CGFloat) -> CGFloat {
    guard let container else { return value }
    let total = side == .bottom ? container.bounds.height - 80 : container.bounds.width
    return max(DevToolsDock.minSize, min(value, total - DevToolsDock.minPage))
  }

  private func drag(to point: NSPoint) {
    guard let container, isShown, side != .window else { return }
    // The container is unflipped: y grows upward from the window bottom.
    let raw: CGFloat
    switch side {
    case .right: raw = container.bounds.width - point.x
    case .left: raw = point.x
    case .bottom, .window: raw = point.y
    }
    let value = clamped(raw)
    setSize(value, for: side)
    sizeConstraint?.constant = value
  }

  // MARK: Separate window

  private func showWindow() {
    if window == nil {
      let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 680),
                       styleMask: [.titled, .closable, .resizable, .miniaturizable],
                       backing: .buffered, defer: false)
      w.isReleasedWhenClosed = false
      w.contentView = windowContent
      w.minSize = NSSize(width: 400, height: 300)
      w.delegate = self
      if !w.setFrameUsingName("KanDevToolsWindow" + KanRPC.instanceTag), let main = page?.window {
        // First time: beside the browser window's top-right corner.
        w.setFrameTopLeftPoint(NSPoint(x: main.frame.maxX - 920, y: main.frame.maxY - 60))
      }
      w.setFrameAutosaveName("KanDevToolsWindow" + KanRPC.instanceTag)
      window = w
    }
    window?.orderFront(nil)
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    onWindowClosed()  // closes the active tab's DevTools; the window then hides
    return false
  }
}

/// 1 pt divider line with a wider invisible grab area for resizing.
final class DividerView: FillView {
  var onDrag: (NSPoint) -> Void = { _ in }
  var vertical = true { didSet { window?.invalidateCursorRects(for: self) } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    fill = Theme.line
  }

  required init?(coder: NSCoder) { fatalError() }

  private var grabRect: NSRect { vertical ? bounds.insetBy(dx: -4, dy: 0) : bounds.insetBy(dx: 0, dy: -4) }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let superview, !isHidden else { return nil }
    return grabRect.contains(convert(point, from: superview)) ? self : nil
  }

  override func resetCursorRects() {
    addCursorRect(grabRect, cursor: vertical ? .resizeLeftRight : .resizeUpDown)
  }

  override func mouseDragged(with event: NSEvent) {
    guard let superview else { return }
    onDrag(superview.convert(event.locationInWindow, from: nil))
  }
}
