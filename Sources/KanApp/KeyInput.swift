import AppKit

/// Turns "cmd+shift+t" style text into key events and dispatches them through
/// NSApp.sendEvent, the same path a real keyboard takes. This lets agents use
/// every keyboard shortcut a person can.
enum KeyInput {
  private static let modifiers: [String: NSEvent.ModifierFlags] = [
    "cmd": .command, "command": .command, "shift": .shift,
    "alt": .option, "option": .option, "opt": .option,
    "ctrl": .control, "control": .control,
  ]

  // (keyCode, character) for named keys.
  private static let named: [String: (UInt16, String)] = [
    "return": (36, "\r"), "enter": (36, "\r"), "tab": (48, "\t"), "space": (49, " "),
    "delete": (51, "\u{7F}"), "backspace": (51, "\u{7F}"), "escape": (53, "\u{1B}"), "esc": (53, "\u{1B}"),
    "left": (123, String(UnicodeScalar(NSLeftArrowFunctionKey)!)),
    "right": (124, String(UnicodeScalar(NSRightArrowFunctionKey)!)),
    "down": (125, String(UnicodeScalar(NSDownArrowFunctionKey)!)),
    "up": (126, String(UnicodeScalar(NSUpArrowFunctionKey)!)),
  ]

  // ANSI key codes for letters, digits and the punctuation used by shortcuts.
  private static let codes: [Character: UInt16] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
    "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
    "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
    "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
    ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
  ]

  // What Shift produces on a US layout, as a real keyboard reports it.
  private static let shifted: [Character: Character] = [
    "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*", "9": "(", "0": ")",
    "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?", "`": "~",
  ]

  struct ParseError: Error { let message: String }

  static func events(for combo: String, window: NSWindow?) throws -> [NSEvent] {
    var flags: NSEvent.ModifierFlags = []
    var key: String?
    for part in combo.lowercased().split(separator: "+").map(String.init) {
      if let flag = modifiers[part] { flags.insert(flag) } else { key = part }
    }
    guard let key else { throw ParseError(message: "no key in \(combo)") }
    var code: UInt16, chars: String
    if let n = named[key] {
      (code, chars) = n
    } else if key.count == 1, let c = key.first, let k = codes[c] {
      (code, chars) = (k, key)
    } else if key.count == 1, let c = key.first,
              let base = shifted.first(where: { $0.value == c })?.key, let k = codes[base] {
      // "cmd+}" means the same keys as "cmd+shift+]"
      (code, chars) = (k, String(c))
      flags.insert(.shift)
    } else {
      throw ParseError(message: "unknown key: \(key)")
    }
    // A real keyboard reports the shifted character in both fields; AppKit
    // matches menu key equivalents against it.
    if flags.contains(.shift), chars == "\t" {
      chars = "\u{19}"  // Shift+Tab reports the back-tab character
    } else if flags.contains(.shift), chars.count == 1, let c = chars.first {
      chars = shifted[c].map(String.init) ?? chars.uppercased()
    }
    let shown = chars
    return [NSEvent.EventType.keyDown, .keyUp].compactMap { type in
      NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                       timestamp: ProcessInfo.processInfo.systemUptime,
                       windowNumber: window?.windowNumber ?? 0, context: nil,
                       characters: shown, charactersIgnoringModifiers: chars,
                       isARepeat: false, keyCode: code)
    }
  }
}
