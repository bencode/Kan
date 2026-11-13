import AppKit

/// The address field. Shows a quiet "host + path" form while idle and the full
/// URL while editing, as Safari and Chrome do.
final class AddressBar: FillView, NSTextFieldDelegate {
  var onSubmit: (String) -> Void = { _ in }
  var onCancel: () -> Void = {}

  private let field = AddressField()
  private let lock = NSImageView()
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

    for view in [lock, field] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    NSLayoutConstraint.activate([
      lock.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
      lock.centerYAnchor.constraint(equalTo: centerYAnchor),
      lock.widthAnchor.constraint(equalToConstant: 12),
      field.leadingAnchor.constraint(equalTo: lock.trailingAnchor, constant: 7),
      field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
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
      string: host, attributes: [.foregroundColor: NSColor.labelColor, .font: field.font!])
    text.append(NSAttributedString(
      string: rest, attributes: [.foregroundColor: NSColor.tertiaryLabelColor, .font: field.font!]))
    field.attributedStringValue = text
  }

  private func beginEditing() {
    editing = true
    lock.isHidden = true
    field.stringValue = url == "about:blank" ? "" : url
    // The field editor is installed after becomeFirstResponder returns.
    DispatchQueue.main.async { self.field.currentEditor()?.selectAll(nil) }
  }

  private func endEditing() {
    editing = false
    render()
  }

  func controlTextDidEndEditing(_ obj: Notification) {
    let movement = (obj.userInfo?["NSTextMovement"] as? Int).flatMap(NSTextMovement.init(rawValue:))
    let text = field.stringValue
    endEditing()
    if movement == .return, !text.trimmingCharacters(in: .whitespaces).isEmpty { onSubmit(text) }
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(NSResponder.cancelOperation(_:)) {
      endEditing()
      onCancel()
      return true
    }
    return false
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
