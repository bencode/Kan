import AppKit
import CEFBridge
import UniformTypeIdentifiers

/// Chrome's download bubble, for the latest download: the file's icon and
/// name, its progress, and Show in Finder. It hangs under the toolbar's
/// right end, closes 5 s after the download ends, or on a click elsewhere.
final class DownloadBubble: NSObject {
  private let popover = NSPopover()
  private let icon = NSImageView()
  private let name = NSTextField(labelWithString: "")
  private let status = NSTextField(labelWithString: "")
  private lazy var show = NSButton(title: "Show in Finder", target: self, action: #selector(showInFinder))
  private var shown: Downloads.Entry?
  private var closeTimer: Timer?

  override init() {
    super.init()
    name.font = .systemFont(ofSize: 13, weight: .medium)
    name.lineBreakMode = .byTruncatingMiddle
    name.widthAnchor.constraint(equalToConstant: 220).isActive = true
    status.font = .systemFont(ofSize: 11)
    status.textColor = .secondaryLabelColor
    icon.widthAnchor.constraint(equalToConstant: 32).isActive = true
    icon.heightAnchor.constraint(equalToConstant: 32).isActive = true
    show.bezelStyle = .rounded

    let text = NSStackView(views: [name, status])
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 2
    let row = NSStackView(views: [icon, text, show])
    row.orientation = .horizontal
    row.spacing = 10
    row.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
    let controller = NSViewController()
    controller.view = row
    popover.contentViewController = controller
    popover.behavior = .transient
    popover.animates = false
  }

  /// A new download takes the bubble over.
  func show(_ entry: Downloads.Entry, relativeTo anchor: NSView) {
    shown = nil
    update(entry)
    if !popover.isShown { popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY) }
  }

  /// Follows the download it shows; other downloads leave it alone.
  func update(_ entry: Downloads.Entry) {
    guard shown == nil || shown?.id == entry.id else { return }
    shown = entry
    name.stringValue = entry.name
    icon.image = NSWorkspace.shared.icon(for: UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data)
    status.stringValue = DownloadBubble.status(entry)
    show.isEnabled = entry.state == .complete
    closeTimer?.invalidate()
    closeTimer = nil
    guard entry.state != .inProgress, popover.isShown else { return }
    closeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in self?.close() }
  }

  func close() {
    closeTimer?.invalidate()
    closeTimer = nil
    popover.performClose(nil)
    shown = nil
  }

  private static func status(_ entry: Downloads.Entry) -> String {
    let size = { (bytes: Int64) in ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    switch entry.state {
    case .complete: return "Done · \(size(entry.received))"
    case .canceled: return "Canceled"
    case .interrupted: return "Failed"
    default: return entry.total > 0 ? "\(size(entry.received)) of \(size(entry.total))" : "Downloading…"
    }
  }

  @objc private func showInFinder() {
    guard let entry = shown else { return }
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
    close()
  }
}
