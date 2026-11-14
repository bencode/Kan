import AppKit
import CEFBridge
import KanRPC

/// Chrome's side panel: a plugin page right of the page (and of docked
/// DevTools), below the toolbar. It belongs to the window, not to a tab, so
/// it stays while tabs change; its page follows them with `kan.on`.
/// The header picks the plugin and closes the panel; the left edge resizes
/// it, and the width is remembered. Not reopened at launch, as in Chrome.
final class SidePanel: NSObject, NSMenuDelegate {
  static let minWidth: CGFloat = 320
  static let headerHeight: CGFloat = 36
  private static let minPage: CGFloat = 360

  /// The panel as a whole; the window controller pins its top, bottom and
  /// trailing edges, the panel sets its width.
  let view = NSView()
  /// The plugin shown, nil while closed.
  private(set) var plugin: String?
  /// The panel's page, nil while closed.
  private(set) var browser: KanBrowser?

  var onClose: () -> Void = {}
  var onChoose: (_ plugin: String) -> Void = { _ in }

  private let divider = DividerView()
  private let header = FillView()
  private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
  private lazy var closeButton = IconButton(symbol: "xmark", label: "Close Side Panel", pointSize: 12,
                                            target: self, action: #selector(closeClicked))
  private let host = NSView()
  private var widthConstraint: NSLayoutConstraint!

  private var width: CGFloat {
    get {
      let saved = KanRPC.defaults.double(forKey: "SidePanelWidth")
      return saved > 0 ? CGFloat(saved) : 400
    }
    set { KanRPC.defaults.set(Double(newValue), forKey: "SidePanelWidth") }
  }

  override init() {
    super.init()
    header.fill = Theme.page
    picker.isBordered = false
    picker.font = .systemFont(ofSize: 13, weight: .medium)
    picker.menu?.delegate = self
    picker.target = self
    picker.action = #selector(pickerChanged)
    divider.onDrag = { [weak self] point in self?.drag(to: point) }
    for subview in [divider, header, picker, closeButton, host] as [NSView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
    }
    view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(header)
    view.addSubview(host)
    view.addSubview(divider)
    header.addSubview(picker)
    header.addSubview(closeButton)
    widthConstraint = view.widthAnchor.constraint(equalToConstant: 0)
    NSLayoutConstraint.activate([
      widthConstraint,
      divider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      divider.topAnchor.constraint(equalTo: view.topAnchor),
      divider.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      divider.widthAnchor.constraint(equalToConstant: 1),
      header.topAnchor.constraint(equalTo: view.topAnchor),
      header.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
      header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      header.heightAnchor.constraint(equalToConstant: SidePanel.headerHeight),
      picker.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 8),
      picker.centerYAnchor.constraint(equalTo: header.centerYAnchor),
      picker.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -8),
      closeButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
      closeButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
      closeButton.widthAnchor.constraint(equalToConstant: 24),
      closeButton.heightAnchor.constraint(equalToConstant: 24),
      host.topAnchor.constraint(equalTo: header.bottomAnchor),
      host.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
      host.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      host.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    view.isHidden = true
  }

  /// Show `panel` (switching the page if another plugin is shown).
  func open(_ panel: Plugins.Panel, delegate: KanBrowserDelegate) {
    if plugin != panel.id || browser == nil {
      if let browser {
        browser.loadURL(panel.url)
      } else {
        view.isHidden = false
        widthConstraint.constant = clamped(width)
        view.superview?.layoutSubtreeIfNeeded()  // the page needs the host's size
        let browser = KanBrowser(parent: host, url: panel.url)
        browser.delegate = delegate
        browser.opensLinksInNewTab = true
        self.browser = browser
      }
      plugin = panel.id
    }
    updatePicker(selecting: panel.id)
  }

  func close() {
    browser?.close()
    browser = nil
    plugin = nil
    widthConstraint.constant = 0
    view.isHidden = true
  }

  /// Re-fit after the window was resized, keeping some of the page visible.
  func containerDidResize() {
    if plugin != nil { widthConstraint.constant = clamped(width) }
  }

  // MARK: Header

  @objc private func closeClicked() { onClose() }

  @objc private func pickerChanged() {
    if let id = picker.selectedItem?.representedObject as? String, id != plugin { onChoose(id) }
  }

  /// Plugins come and go with their folders: list them when the menu opens.
  func menuNeedsUpdate(_ menu: NSMenu) { updatePicker(selecting: plugin) }

  private func updatePicker(selecting id: String?) {
    picker.removeAllItems()
    for panel in Plugins.panels() {
      let item = NSMenuItem(title: panel.name, action: nil, keyEquivalent: "")
      item.representedObject = panel.id
      if let icon = panel.icon.flatMap({ NSImage(contentsOf: $0) }) {
        icon.size = NSSize(width: 16, height: 16)
        item.image = icon
      }
      picker.menu?.addItem(item)
    }
    if let index = picker.itemArray.firstIndex(where: { $0.representedObject as? String == id }) {
      picker.selectItem(at: index)
    }
  }

  // MARK: Resizing

  private func clamped(_ value: CGFloat) -> CGFloat {
    let total = view.superview?.bounds.width ?? value + SidePanel.minPage
    return max(SidePanel.minWidth, min(value, total - SidePanel.minPage))
  }

  private func drag(to point: NSPoint) {
    guard plugin != nil else { return }
    // `point` is in the panel's coordinates: dragging left of its edge widens it.
    let value = clamped(widthConstraint.constant - point.x)
    width = value
    widthConstraint.constant = value
  }
}
