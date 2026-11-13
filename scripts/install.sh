#!/bin/bash
# Install build/Kan.app to ~/Applications/Kan.app for daily use.
# Development builds then never touch the copy you browse with. A running Kan
# keeps working (the old bundle is moved aside, not deleted); quit and reopen
# it to switch to the new version. Tabs and logins carry over.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/build/Kan.app"
DEST_DIR="${KAN_INSTALL_DIR:-$HOME/Applications}"
DEST="$DEST_DIR/Kan.app"

[[ -d "$SRC" ]] || { echo "no $SRC; run scripts/bundle.sh first" >&2; exit 1; }
mkdir -p "$DEST_DIR"
rm -rf "$DEST_DIR/.Kan.app.new" "$DEST_DIR/.Kan.app.old"
ditto "$SRC" "$DEST_DIR/.Kan.app.new"
[[ -d "$DEST" ]] && mv "$DEST" "$DEST_DIR/.Kan.app.old"
mv "$DEST_DIR/.Kan.app.new" "$DEST"
echo "installed $DEST"
if pgrep -f "$DEST/Contents/MacOS/Kan" >/dev/null || pgrep -f "Kan.app/Contents/MacOS/Kan" >/dev/null; then
  echo "Kan is running: quit it (Cmd+Q) and open $DEST to use the new version."
fi
