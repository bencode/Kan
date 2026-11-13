#!/bin/bash
# Build Kan and assemble build/Kan.app (main app + CEF framework + helper apps).
# Usage: scripts/bundle.sh [debug|release]   (default: release)
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

scripts/cef.sh
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

# Assemble next to the old bundle and swap at the end: a Kan running from
# build/Kan.app keeps its open files and can still launch helper processes.
FINAL="$ROOT/build/Kan.app"
APP="$ROOT/build/.Kan.app.new"
ID="dev.kan.browser"
VERSION="0.0.1"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources/bin"
cp "$BIN/KanApp" "$APP/Contents/MacOS/Kan"
# Not in MacOS/: "kan" and "Kan" collide on case-insensitive volumes.
cp "$BIN/kan" "$APP/Contents/Resources/bin/kan"
ditto "vendor/cef/Release/Chromium Embedded Framework.framework" \
  "$APP/Contents/Frameworks/Chromium Embedded Framework.framework"

plist() { # path executable identifier extra-keys
  cat > "$1" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$2</string>
<key>CFBundleIdentifier</key><string>$3</string>
<key>CFBundleName</key><string>$2</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSSupportsAutomaticGraphicsSwitching</key><true/>
$4
</dict></plist>
EOF
}

plist "$APP/Contents/Info.plist" Kan "$ID" "<key>NSPrincipalClass</key><string>KanApplication</string>"

# CEF looks the helpers up by name: "<App> Helper", "<App> Helper (GPU)", ...
for suffix in "" " (GPU)" " (Renderer)" " (Plugin)" " (Alerts)"; do
  name="Kan Helper$suffix"
  id_suffix=$(echo "$suffix" | tr -d ' ()' | tr '[:upper:]' '[:lower:]')
  dir="$APP/Contents/Frameworks/$name.app/Contents"
  mkdir -p "$dir/MacOS"
  cp "$BIN/KanHelper" "$dir/MacOS/$name"
  plist "$dir/Info.plist" "$name" "$ID.helper${id_suffix:+.$id_suffix}" "<key>LSUIElement</key><true/>"
done

codesign --force --deep --sign - "$APP" >/dev/null 2>&1
rm -rf "$ROOT/build/.Kan.app.old"
[[ -d "$FINAL" ]] && mv "$FINAL" "$ROOT/build/.Kan.app.old"
mv "$APP" "$FINAL"
echo "built $FINAL ($(du -sh "$FINAL" | cut -f1))"
