import AppKit

/// Chrome's tab group colors, in Chrome's order (new groups take the next
/// one not in use).
enum GroupColor: String, CaseIterable {
  case grey, blue, red, yellow, green, pink, purple, cyan, orange

  /// Chrome's light and dark values.
  var color: NSColor {
    let (light, dark): (UInt32, UInt32) = {
      switch self {
      case .grey: return (0x5F6368, 0xDADCE0)
      case .blue: return (0x1A73E8, 0x8AB4F8)
      case .red: return (0xD93025, 0xF28B82)
      case .yellow: return (0xF9AB00, 0xFDD663)
      case .green: return (0x1E8E3E, 0x81C995)
      case .pink: return (0xD01884, 0xFF8BCB)
      case .purple: return (0xA142F4, 0xC58AF9)
      case .cyan: return (0x007B83, 0x78D9EC)
      case .orange: return (0xFA903E, 0xFCAD70)
      }
    }()
    return Theme.color(light: light, dark: dark)
  }

  static func next(avoiding used: [GroupColor]) -> GroupColor {
    allCases.first { !used.contains($0) } ?? allCases[used.count % allCases.count]
  }
}

/// A named, colored set of adjacent tabs, as in Chrome. A group exists as
/// long as one of its tabs does.
final class TabGroup {
  private static var nextId = 1
  let id: Int
  var name: String
  var color: GroupColor
  var collapsed = false

  init(name: String = "", color: GroupColor) {
    id = TabGroup.nextId
    TabGroup.nextId += 1
    self.name = name
    self.color = color
  }
}

extension TabGroup {
  var model: GroupItemModel { GroupItemModel(id: id, name: name, color: color.color, collapsed: collapsed) }
}

/// A menu item that runs a closure (menus built on the fly, e.g. a tab's).
final class ClosureMenuItem: NSMenuItem {
  private let handler: () -> Void

  init(title: String, _ handler: @escaping () -> Void) {
    self.handler = handler
    super.init(title: title, action: #selector(runHandler(_:)), keyEquivalent: "")
    target = self
  }

  required init(coder: NSCoder) { fatalError() }

  @objc private func runHandler(_ sender: Any?) { handler() }
}

/// A small colored dot for menus that list groups.
enum GroupColorDot {
  static func image(_ color: NSColor) -> NSImage {
    NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
      color.setFill()
      NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
      return true
    }
  }
}

/// Chrome's rule for the group of a tab being dragged, shared by the strip
/// and the sidebar. Between two tabs of a group it is in that group. At a
/// group's edge it is in the group while it still overlaps the edge tab:
/// by a quarter of a tab to join, three quarters to stay (so a small nudge
/// does not drop a tab out of its own group).
enum GroupDropRule {
  struct Neighbor {
    /// Its group, or nil when ungrouped or its group is collapsed.
    let group: Int?
    /// How far the dragged tab's middle is past this neighbor's near edge,
    /// in tab lengths (positive = still over it).
    let overlap: CGFloat
  }

  static func group(before: Neighbor?, after: Neighbor?, origin: Int?) -> Int? {
    if let b = before?.group, b == after?.group { return b }
    for neighbor in [before, after].compactMap({ $0 }) {
      guard let group = neighbor.group else { continue }
      if neighbor.overlap > (group == origin ? -0.25 : 0.25) { return group }
    }
    return nil
  }
}
