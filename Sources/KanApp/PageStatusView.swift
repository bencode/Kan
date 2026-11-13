import AppKit

/// Covers the page area of a tab whose renderer process died. The tab keeps its
/// URL and history, so Reload starts a fresh renderer for the same page.
final class CrashedView: FillView {
  var onReload: () -> Void = {}
  private let subtitle = NSTextField(labelWithString: "")

  override init(frame: NSRect) {
    super.init(frame: frame)
    fill = Theme.page

    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 34, weight: .light))
    icon.contentTintColor = .tertiaryLabelColor

    let title = NSTextField(labelWithString: "This page crashed")
    title.font = .systemFont(ofSize: 17, weight: .semibold)
    subtitle.font = .systemFont(ofSize: 13)
    subtitle.textColor = .secondaryLabelColor

    let reload = NSButton(title: "Reload", target: self, action: #selector(reloadClicked))
    reload.bezelStyle = .push
    reload.controlSize = .large
    reload.keyEquivalent = "\r"

    let stack = NSStackView(views: [icon, title, subtitle, reload])
    stack.orientation = .vertical
    stack.spacing = 8
    stack.setCustomSpacing(16, after: icon)
    stack.setCustomSpacing(20, after: subtitle)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -40),
    ])
  }

  required init?(coder: NSCoder) { fatalError() }

  func show(reason: String?) {
    subtitle.stringValue = switch reason {
    case "killed": "The page was ended."
    case "oom": "The page ran out of memory."
    case "launch-failed": "The page's process could not start."
    case "integrity-failure": "The page's process failed a code integrity check."
    default: "Something went wrong while displaying this page."
    }
  }

  @objc private func reloadClicked() { onReload() }
}

/// Shown above an unresponsive page. Chromium has already isolated the page in
/// its own process; this lets the user choose between waiting and ending it.
final class UnresponsiveBar: FillView {
  static let height: CGFloat = 40
  var onWait: () -> Void = {}
  var onEnd: () -> Void = {}

  override init(frame: NSRect) {
    super.init(frame: frame)
    fill = NSColor(name: nil) { appearance in
      Theme.isDark(appearance)
        ? NSColor(srgbRed: 0.24, green: 0.20, blue: 0.11, alpha: 1)
        : NSColor(srgbRed: 1.0, green: 0.95, blue: 0.82, alpha: 1)
    }

    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: "hourglass", accessibilityDescription: nil)
    icon.contentTintColor = .systemOrange
    let label = NSTextField(labelWithString: "This page isn't responding.")
    label.font = .systemFont(ofSize: 13)
    let wait = NSButton(title: "Wait", target: self, action: #selector(waitClicked))
    let end = NSButton(title: "End Page", target: self, action: #selector(endClicked))
    for button in [wait, end] { button.bezelStyle = .push; button.controlSize = .small }

    let spacer = NSView()
    spacer.setContentHuggingPriority(.init(1), for: .horizontal)
    let stack = NSStackView(views: [icon, label, spacer, wait, end])
    stack.spacing = 8
    stack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 12)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError() }

  @objc private func waitClicked() { onWait() }
  @objc private func endClicked() { onEnd() }
}
