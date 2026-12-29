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
# Development builds get their own identifier so macOS never sends links to
# them; install.sh switches the installed copy to dev.kan.browser.
ID="${KAN_BUNDLE_ID:-dev.kan.browser.build}"
VERSION="0.0.1"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources/bin"
cp "$BIN/KanApp" "$APP/Contents/MacOS/Kan"
# Not in MacOS/: "kan" and "Kan" collide on case-insensitive volumes.
cp "$BIN/kan" "$APP/Contents/Resources/bin/kan"
cp assets/Kan.icns "$APP/Contents/Resources/Kan.icns"
ditto "vendor/cef/Release/Chromium Embedded Framework.framework" \
  "$APP/Contents/Frameworks/Chromium Embedded Framework.framework"
# Web projects (a folder with package.json): installed exactly as locked and
# built with their own `npm run build`. Packages first: plugins use them.
build_web() {
  (cd "$1" && npm ci --silent --no-audit --no-fund && npm run --silent build >/dev/null)
}
# The plugin client is generated from the command table: refresh its copy
# (through a temporary file, so a failure leaves the old one).
"$BIN/kan" help --json \
  | node -e 'process.stdout.write(JSON.stringify(JSON.parse(require("fs").readFileSync(0, "utf8")), null, 2) + "\n")' \
  > packages/kan-plugin/commands.json.new
mv packages/kan-plugin/commands.json.new packages/kan-plugin/commands.json
for package in packages/*/; do
  if [[ -f "$package/package.json" ]]; then build_web "$package"; fi
done
# What Kan serves at kan://<plugin>/__kan/: the page that runs backgrounds,
# and the client they get.
mkdir -p "$APP/Contents/Resources/kan-client"
ditto packages/kan-plugin/runtime "$APP/Contents/Resources/kan-client"
ditto packages/kan-plugin/dist "$APP/Contents/Resources/kan-client/client"

# Plugins that come with Kan (kan://<id>/); a user plugin with the same id
# wins. One with a package.json is built, and its dist/ is the plugin.
for plugin in plugins/*/; do
  [[ -d "$plugin" ]] || continue
  id=$(basename "$plugin")
  if [[ -f "$plugin/package.json" ]]; then
    build_web "$plugin"
    ditto "$plugin/dist" "$APP/Contents/Resources/plugins/$id"
  else
    ditto "$plugin" "$APP/Contents/Resources/plugins/$id"
  fi
done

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

# http/https and HTML files make Kan eligible as the default web browser.
plist "$APP/Contents/Info.plist" Kan "$ID" "<key>NSPrincipalClass</key><string>KanApplication</string>
<key>CFBundleIconFile</key><string>Kan</string>
<key>NSMicrophoneUsageDescription</key><string>Web pages you allow can use the microphone.</string>
<key>CFBundleURLTypes</key><array><dict>
  <key>CFBundleURLName</key><string>Web site URL</string>
  <key>CFBundleURLSchemes</key><array><string>http</string><string>https</string></array>
</dict></array>
<key>CFBundleDocumentTypes</key><array><dict>
  <key>CFBundleTypeName</key><string>HTML document</string>
  <key>CFBundleTypeRole</key><string>Viewer</string>
  <key>LSHandlerRank</key><string>Default</string>
  <key>LSItemContentTypes</key><array><string>public.html</string><string>public.xhtml</string></array>
</dict></array>"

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
