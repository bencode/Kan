#!/bin/bash
# Install build/Kan.app to ~/Applications/Kan.app for daily use.
# Development builds then never touch the copy you browse with.
#
# If the installed Kan is running, it is quit first (the same clean quit as
# Cmd+Q: tabs are saved), then the new version is installed and reopened.
# Tabs and logins carry over. Replacing the bundle under a running Kan is
# avoided on purpose: Chromium starts helper processes from the bundle on
# demand, so a running old Kan would launch new helpers.
#   --no-restart   install only if Kan is not running; never quit it
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/build/Kan.app"
DEST_DIR="${KAN_INSTALL_DIR:-$HOME/Applications}"
DEST="$DEST_DIR/Kan.app"
RESTART=1
[[ "${1:-}" == "--no-restart" ]] && RESTART=0

[[ -d "$SRC" ]] || { echo "no $SRC; run scripts/bundle.sh first" >&2; exit 1; }

# Only the installed copy's main process, not dev builds or helpers.
running() { pgrep -f "^$DEST/Contents/MacOS/Kan( |\$)" || true; }

WAS_RUNNING=0
PIDS="$(running)"
if [[ -n "$PIDS" ]]; then
  if [[ $RESTART == 0 ]]; then
    echo "Kan is running; quit it first, or run without --no-restart" >&2
    exit 1
  fi
  WAS_RUNNING=1
  echo "quitting Kan…"
  kill -TERM $PIDS   # handled like Cmd+Q: saves tabs, closes pages, exits
  for _ in $(seq 1 100); do
    [[ -z "$(running)" ]] && break
    sleep 0.1
  done
  if [[ -n "$(running)" ]]; then
    echo "Kan did not quit within 10 s; nothing installed" >&2
    exit 1
  fi
fi

mkdir -p "$DEST_DIR"
rm -rf "$DEST_DIR/.Kan.app.new" "$DEST_DIR/.Kan.app.old"
ditto "$SRC" "$DEST_DIR/.Kan.app.new"
# The installed copy is the Kan you browse with, the one that can be the
# default browser; development builds keep their own identifier.
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier dev.kan.browser" "$DEST_DIR/.Kan.app.new/Contents/Info.plist"
codesign --force --deep --sign - "$DEST_DIR/.Kan.app.new" >/dev/null 2>&1
[[ -d "$DEST" ]] && mv "$DEST" "$DEST_DIR/.Kan.app.old"
mv "$DEST_DIR/.Kan.app.new" "$DEST"
rm -rf "$DEST_DIR/.Kan.app.old"
echo "installed $DEST"

# The kan CLI on PATH, and the kan skill for agents (Claude Code, Codex).
# Links point at fixed paths, so they survive every reinstall.
link() { # target link
  if [[ -e "$2" && ! -L "$2" ]]; then
    echo "skipped $2: exists and is not a link" >&2
  else
    mkdir -p "$(dirname "$2")"
    ln -sfn "$1" "$2"
    echo "linked $2"
  fi
}
if [[ "$DEST_DIR" == "$HOME/Applications" ]]; then
  link "$DEST/Contents/Resources/bin/kan" "$HOME/.local/bin/kan"
  for dir in "$HOME/.claude/skills" "$HOME/.codex/skills"; do
    [[ -d "$dir" ]] && link "$ROOT/skills/kan" "$dir/kan"
  done
fi

if [[ $WAS_RUNNING == 1 ]]; then
  open "$DEST"
  echo "reopened Kan"
fi
