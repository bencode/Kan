import AppKit
import CEFBridge

/// The bubble under the address bar's microphone icon. A page that wants the
/// microphone is asked about here, and the site's answer is changed here.
///
/// Only a person answers: no command does, and no button takes a key.
final class MicrophoneBubble: NSObject {
  /// A page asks: Allow or Block, or Ask to refuse this once.
  var onAnswer: (KanPermission) -> Void = { _ in }
  /// Another answer was picked for the site.
  var onChange: (KanPermission) -> Void = { _ in }

  private enum Showing: Equatable { case request(String), setting(String) }
  private var showing: Showing?
  private let popover = NSPopover()
  private var escapeMonitor: Any?

  private static let choices: [(KanPermission, String)] = [
    (.allow, "Allow"), (.block, "Don't Allow"), (.ask, "Ask Next Time"),
  ]

  override init() {
    super.init()
    popover.animates = false
    popover.contentViewController = NSViewController()
  }

  /// Ask for `site`. It stays through clicks elsewhere until answered, or
  /// until `hide`, which answers nothing.
  func ask(site: String, relativeTo anchor: NSView) {
    guard showing != .request(site) || !popover.isShown else { return }
    let close = IconButton(symbol: "xmark", label: "Close", pointSize: 11, target: self, action: #selector(closeClicked))
    close.refusesFirstResponder = true
    let title = NSStackView(views: [Self.title("\(Self.name(site)) wants to use your microphone"), close])
    title.alignment = .top
    // The empty view takes the spare width, so the buttons sit at the right.
    let buttons = NSStackView(views: [NSView(), button("Don't Allow", #selector(blockClicked)),
                                      button("Allow", #selector(allowClicked))])
    show(.request(site), [title, buttons], behavior: .applicationDefined, relativeTo: anchor)
    buttons.widthAnchor.constraint(equalTo: title.widthAnchor).isActive = true
    escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak anchor] event in
      guard let self, event.keyCode == 53, let window = anchor?.window,
            event.window === window || event.window?.parent === window else { return event }
      // Escape first ends what is being typed: an address, or an input
      // method's candidates.
      let focused = window.firstResponder
      if focused is NSTextView || (focused as? NSTextInputClient)?.hasMarkedText() == true { return event }
      self.onAnswer(.ask)
      return nil
    }
  }

  /// Show what `site` may do, to change it.
  func change(site: String, permission: KanPermission, relativeTo anchor: NSView) {
    let radios = Self.choices.enumerated().map { index, choice in
      let radio = NSButton(radioButtonWithTitle: choice.1, target: self, action: #selector(choiceClicked))
      radio.tag = index
      radio.state = choice.0 == permission ? .on : .off
      radio.refusesFirstResponder = true
      return radio
    }
    show(.setting(site), [Self.title("Microphone for \(Self.name(site))")] + radios, behavior: .transient,
         relativeTo: anchor)
  }

  /// The shown tab changed or its page did: close what is not about it.
  func keep(request: String?, site: String?) {
    switch showing {
    case .request(let asked) where asked != request: hide()
    case .setting(let shown) where shown != site: hide()
    default: break
    }
  }

  func hide() {
    showing = nil
    stopWatching()
    popover.close()
  }

  private func show(_ what: Showing, _ rows: [NSView], behavior: NSPopover.Behavior,
                    relativeTo anchor: NSView) {
    hide()
    let stack = NSStackView(views: rows)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 12)
    stack.setHuggingPriority(.required, for: .horizontal)
    stack.setHuggingPriority(.required, for: .vertical)
    popover.contentViewController?.view = stack
    stack.layoutSubtreeIfNeeded()
    popover.contentSize = stack.fittingSize
    popover.behavior = behavior
    showing = what
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
  }

  private func stopWatching() {
    if let monitor = escapeMonitor { NSEvent.removeMonitor(monitor) }
    escapeMonitor = nil
  }

  /// As people read addresses; a page anyone on the way can change says so.
  private static func name(_ site: String) -> String {
    site.hasPrefix("https://") ? String(site.dropFirst("https://".count)) : site
  }

  private static func title(_ text: String) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: text)
    label.font = .systemFont(ofSize: 13)
    label.isSelectable = false
    // As wide as the text up to 260 points, then it wraps.
    let width = min(260, ceil(label.attributedStringValue.size().width) + 4)
    label.preferredMaxLayoutWidth = width
    label.widthAnchor.constraint(equalToConstant: width).isActive = true
    return label
  }

  private func button(_ title: String, _ action: Selector) -> NSButton {
    let button = NSButton(title: title, target: self, action: action)
    button.bezelStyle = .rounded
    button.refusesFirstResponder = true
    return button
  }

  @objc private func allowClicked() { onAnswer(.allow) }
  @objc private func blockClicked() { onAnswer(.block) }
  @objc private func closeClicked() { onAnswer(.ask) }
  @objc private func choiceClicked(_ sender: NSButton) {
    hide()
    onChange(Self.choices[sender.tag].0)
  }
}
