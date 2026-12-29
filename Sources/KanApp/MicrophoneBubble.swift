import AppKit
import CEFBridge

/// The bubble under the address bar's microphone icon. A page that wants the
/// microphone is asked about here, and the site's answer is changed here.
///
/// Only a person answers: no command does, and no button takes a key.
final class MicrophoneBubble: NSObject {
  /// The person chose for the site the bubble named. Closing the question
  /// is Ask: not this time.
  var onChoose: (KanPermission, _ site: String) -> Void = { _, _ in }

  private enum Showing: Equatable {
    case request(String), setting(String)
    var site: String {
      switch self { case .request(let site), .setting(let site): return site }
    }
  }
  private var showing: Showing?
  /// When the question came up, or was last clicked too soon.
  private var askedAt: TimeInterval = 0
  private let popover = NSPopover()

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
    askedAt = ProcessInfo.processInfo.systemUptime
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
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

  @objc private func allowClicked() { choose(.allow) }
  @objc private func blockClicked() { choose(.block) }
  @objc private func closeClicked() { choose(.ask) }
  @objc private func choiceClicked(_ sender: NSButton) { choose(Self.choices[sender.tag].0) }

  /// Hidden first: the answer may bring the page's next question at once.
  private func choose(_ permission: KanPermission) {
    guard let showing else { return }
    // The page picks the moment it asks: a click meant for the page, as the
    // second of a double click, must not answer.
    if case .request = showing {
      let now = ProcessInfo.processInfo.systemUptime, early = now - askedAt < NSEvent.doubleClickInterval
      askedAt = now
      if early { return }
    }
    let site = showing.site
    hide()
    onChoose(permission, site)
  }
}
