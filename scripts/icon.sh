#!/bin/bash
# Make assets/Kan.icns from assets/icon.svg. Run it after changing the icon
# and commit both; bundle.sh only copies the .icns.
# NSImage draws the SVG (qlmanage would fill the transparent corners white).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SET="$(mktemp -d)/Kan.iconset"
mkdir -p "$SET"
trap 'rm -rf "$(dirname "$SET")"' EXIT

swift -e '
import AppKit
let args = CommandLine.arguments
guard let image = NSImage(contentsOfFile: args[1]) else {
  FileHandle.standardError.write("cannot read \(args[1])\n".data(using: .utf8)!)
  exit(1)
}
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let pixels = size * scale
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
    try rep.representation(using: .png, properties: [:])!
      .write(to: URL(fileURLWithPath: args[2]).appendingPathComponent(name))
  }
}
' "$ROOT/assets/icon.svg" "$SET"

iconutil -c icns "$SET" -o "$ROOT/assets/Kan.icns"
echo "made $ROOT/assets/Kan.icns"
