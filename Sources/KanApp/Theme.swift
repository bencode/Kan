import AppKit

/// Shell colors. Every color resolves per appearance, so light and dark mode
/// both work without extra code at the call site.
enum Theme {
  static let chrome = color(light: 0xF3F2EF, dark: 0x262628)  // tab strip background
  static let page = color(light: 0xFFFFFF, dark: 0x1C1C1E)  // toolbar + active tab
  static let line = color(light: 0xDCDAD4, dark: 0x3A3A3C)
  static let field = color(light: 0xF0EFEC, dark: 0x2C2C2E)  // address field
  static let hover = NSColor(name: nil) { appearance in
    isDark(appearance) ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 0, alpha: 0.045)
  }
  /// Text on a group chip: white on Chrome's strong light-mode colors, dark
  /// on its pastel dark-mode ones.
  static let groupText = color(light: 0xFFFFFF, dark: 0x202124)
  /// The selected row of a list, e.g. the address bar's dropdown.
  static let selection = NSColor(name: nil) { appearance in
    isDark(appearance) ? NSColor(white: 1, alpha: 0.11) : NSColor(white: 0, alpha: 0.07)
  }
  static let separator = NSColor(name: nil) { appearance in
    isDark(appearance) ? NSColor(white: 1, alpha: 0.12) : NSColor(white: 0, alpha: 0.12)
  }

  static func isDark(_ appearance: NSAppearance) -> Bool {
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
  }

  static func color(light: UInt32, dark: UInt32) -> NSColor {
    NSColor(name: nil) { appearance in
      let hex = isDark(appearance) ? dark : light
      return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                     green: CGFloat((hex >> 8) & 0xFF) / 255,
                     blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
  }
}
