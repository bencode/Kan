import AppKit
import CEFBridge

/// The address field. Shows a quiet "host + path" form while idle and the full
/// URL while editing, as Safari and Chrome do. While typing it completes
/// addresses inline and shows Chrome's dropdown of suggestions.
final class AddressBar: FillView, NSTextFieldDelegate {
  var onCancel: () -> Void = {}
  /// Suggestions for what was typed (the window controller asks Omnibox).
  var suggest: (String) -> Omnibox.Result = { _ in Omnibox.Result() }
  /// A suggestion was accepted: Return, or a click in the dropdown.
  var onChoose: (Suggestion) -> Void = { _ in }
  /// Shift+Delete on a history suggestion: forget that page, as Chrome does.
  var onForget: (Suggestion) -> Void = { _ in }
  let popup = OmniboxPopup()
  /// What the person typed, without the inline completion after it.
  private var typed = ""
  /// After a deletion, do not complete inline again (it would put back
  /// what was just deleted).
  private var completeInline = true
  /// The zoom icon was clicked.
  var onZoomIcon: () -> Void = {}

  private let field = AddressField()
  private let lock = NSImageView()
  /// Shown while the page is not at the default zoom, as in Chrome.
  private(set) lazy var zoomIcon = IconButton(symbol: "plus.magnifyingglass", label: "Zoom", pointSize: 12,
                                              target: self, action: #selector(zoomIconClicked))
  /// The microphone icon was clicked.
  var onMicrophoneIcon: () -> Void = {}
  /// Shown while the page asks for the microphone, or its site has an answer.
  private(set) lazy var microphoneIcon = IconButton(symbol: "mic", label: "Microphone", pointSize: 12,
                                                    target: self, action: #selector(microphoneIconClicked))
  private lazy var icons = NSStackView(views: [microphoneIcon, zoomIcon])
  private var fieldTrailing: NSLayoutConstraint!
  private var fieldBeforeIcons: NSLayoutConstraint!
  private var url = ""
  private var editing = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    fill = Theme.field
    cornerRadius = 8

    lock.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Secure")?
      .withSymbolConfiguration(.init(pointSize: 10, weight: .regular))
    lock.contentTintColor = .tertiaryLabelColor

    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = .systemFont(ofSize: 13)
    field.placeholderString = "Search or enter address"
    field.lineBreakMode = .byTruncatingTail
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.delegate = self
    field.onFocus = { [weak self] in self?.beginEditing() }
    popup.onChoose = { [weak self] row in self?.accept(row) }

    zoomIcon.isHidden = true
    microphoneIcon.isHidden = true
    icons.spacing = 0
    for view in [lock, field, icons] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    fieldTrailing = field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
    fieldBeforeIcons = field.trailingAnchor.constraint(equalTo: icons.leadingAnchor, constant: -2)
    NSLayoutConstraint.activate([
      fieldTrailing,
      icons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
      icons.centerYAnchor.constraint(equalTo: centerYAnchor),
      lock.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
      lock.centerYAnchor.constraint(equalTo: centerYAnchor),
      lock.widthAnchor.constraint(equalToConstant: 12),
      field.leadingAnchor.constraint(equalTo: lock.trailingAnchor, constant: 7),
      field.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError() }

  /// Clicking anywhere in the rounded box focuses the field.
  override func mouseDown(with event: NSEvent) { focus() }

  func focus() {
    window?.makeFirstResponder(field)
  }

  var isEditing: Bool { editing }

  /// Show the zoom icon for a non-default zoom (nil hides it).
  func showZoom(percent: Int?) {
    zoomIcon.isHidden = percent == nil
    makeRoomForIcons()
    guard let percent else { return }
    zoomIcon.setSymbol(percent > 100 ? "plus.magnifyingglass" : "minus.magnifyingglass",
                       label: "Zoom: \(percent)%", pointSize: 12)
  }

  /// Show the microphone icon for what the site may do (nil hides it).
  func showMicrophone(_ permission: KanPermission?) {
    microphoneIcon.isHidden = permission == nil
    makeRoomForIcons()
    guard let permission else { return }
    let blocked = permission == .block
    microphoneIcon.setSymbol(blocked ? "mic.slash" : "mic",
                             label: blocked ? "Microphone: not allowed" : "Microphone", pointSize: 12)
  }

  private func makeRoomForIcons() {
    let none = zoomIcon.isHidden && microphoneIcon.isHidden
    // Off before on: both at once conflict.
    (none ? fieldBeforeIcons : fieldTrailing).isActive = false
    (none ? fieldTrailing : fieldBeforeIcons).isActive = true
  }

  @objc private func zoomIconClicked() { onZoomIcon() }
  @objc private func microphoneIconClicked() { onMicrophoneIcon() }

  func show(url: String) {
    self.url = url
    if !editing { render() }
  }

  private func render() {
    lock.isHidden = !url.hasPrefix("https://")
    guard !url.isEmpty, url != "about:blank" else {
      field.stringValue = ""
      return
    }
    guard let components = URLComponents(string: url), let host = components.host,
          ["http", "https"].contains(components.scheme ?? "") else {
      field.attributedStringValue = NSAttributedString(
        string: url, attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: field.font!])
      return
    }
    var rest = components.percentEncodedPath
    if let query = components.percentEncodedQuery { rest += "?" + query }
    if let fragment = components.percentEncodedFragment { rest += "#" + fragment }
    if rest == "/" { rest = "" }
    let text = NSMutableAttributedString(
      string: components.port.map { "\(host):\($0)" } ?? host,
      attributes: [.foregroundColor: NSColor.labelColor, .font: field.font!])
    text.append(NSAttributedString(
      string: rest, attributes: [.foregroundColor: NSColor.tertiaryLabelColor, .font: field.font!]))
    field.attributedStringValue = text
  }

  private func beginEditing() {
    editing = true
    watchForForget()
    lock.isHidden = true
    field.stringValue = url == "about:blank" ? "" : url
    // The field editor is installed after becomeFirstResponder returns.
    DispatchQueue.main.async { self.field.currentEditor()?.selectAll(nil) }
  }

  private func endEditing() {
    editing = false
    popup.hide()
    if let monitor = forgetMonitor { NSEvent.removeMonitor(monitor) }
    forgetMonitor = nil
    render()
  }

  private var forgetMonitor: Any?

  /// Shift+Delete on a history row forgets that page, as in Chrome. The
  /// text view's delete commands do not say whether Shift was held, so the
  /// key is caught here while editing.
  private func watchForForget() {
    guard forgetMonitor == nil else { return }
    forgetMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, [51, 117].contains(event.keyCode),  // delete, forward delete
            event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .shift,
            self.popup.isShown, let row = self.popup.selection, row.kind == .history else { return event }
      self.onForget(row)
      if let editor = self.field.currentEditor() as? NSTextView { editor.string = self.typed }
      self.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
      return nil
    }
  }

  func controlTextDidEndEditing(_ obj: Notification) { endEditing() }

  // MARK: Suggestions

  func controlTextDidChange(_ obj: Notification) {
    guard let editor = field.currentEditor() as? NSTextView else { return }
    typed = editor.string
    let result = suggest(typed)
    let caretAtEnd = editor.selectedRange() == NSRange(location: (typed as NSString).length, length: 0)
    if completeInline, caretAtEnd, !result.inline.isEmpty {
      editor.string = typed + result.inline
      editor.setSelectedRange(NSRange(location: (typed as NSString).length, length: (result.inline as NSString).length))
    }
    completeInline = true
    if typed.isEmpty { popup.hide() } else { popup.show(result.rows, below: self) }
  }

  private func accept(_ row: Suggestion) {
    popup.hide()
    onChoose(row)
  }

  /// Show the selected row's address in the field while moving through
  /// the list, as Chrome does; other rows show what was typed.
  private func preview(_ row: Suggestion?, in editor: NSTextView) {
    let url = row.flatMap { [.url, .history].contains($0.kind) ? $0.args["url"] as? String : nil }
    editor.string = url ?? typed
    editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.moveDown(_:)) where popup.isShown:
      preview(popup.move(1), in: textView)
    case #selector(NSResponder.moveUp(_:)) where popup.isShown:
      preview(popup.move(-1), in: textView)
    case #selector(NSResponder.insertNewline(_:)):
      if let row = popup.isShown ? popup.selection : suggest(textView.string).rows.first { accept(row) }
    case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)):
      completeInline = false
      return false
    case #selector(NSResponder.cancelOperation(_:)):
      // First Escape closes the list and drops the completion; the next one
      // gives up editing, as in Chrome.
      if popup.isShown {
        popup.hide()
        textView.string = typed
      } else {
        endEditing()
        onCancel()
      }
    default:
      return false
    }
    return true
  }
}

private final class AddressField: NSTextField {
  var onFocus: () -> Void = {}

  override func becomeFirstResponder() -> Bool {
    let ok = super.becomeFirstResponder()
    if ok { onFocus() }
    return ok
  }
}
