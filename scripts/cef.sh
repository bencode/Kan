#!/bin/bash
# Fetch the pinned CEF binary distribution and build libcef_dll_wrapper.
# Result: vendor/cef/{include,Release,...} and vendor/cef/build/libcef_dll_wrapper/libcef_dll_wrapper.a
set -euo pipefail

CEF_VERSION="156.0.28+g57389f0+chromium-156.0.8078.88"
CEF_SHA1="e20d4c4ca66ce3cfbaa54476860781fc4d7d01b9"
NAME="cef_binary_${CEF_VERSION}_macosarm64_minimal"
URL="https://cef-builds.spotifycdn.com/${NAME//+/%2B}.tar.bz2"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$ROOT/vendor"
CACHE="${KAN_CACHE:-$HOME/Library/Caches/kan/cef}"
ARCHIVE="$CACHE/$NAME.tar.bz2"
STAMP="$VENDOR/cef/.version"

if [[ -f "$STAMP" && "$(cat "$STAMP")" == "$CEF_VERSION" && -f "$VENDOR/cef/build/libcef_dll_wrapper/libcef_dll_wrapper.a" ]]; then
  echo "cef $CEF_VERSION ready"
  exit 0
fi

mkdir -p "$CACHE" "$VENDOR"
if [[ ! -f "$ARCHIVE" ]]; then
  echo "downloading $URL"
  curl -fL --retry 3 -o "$ARCHIVE.part" "$URL"
  mv "$ARCHIVE.part" "$ARCHIVE"
fi
echo "$CEF_SHA1  $ARCHIVE" | shasum -c - >/dev/null || { echo "sha1 mismatch: $ARCHIVE" >&2; exit 1; }

rm -rf "$VENDOR/cef" "$VENDOR/$NAME"
tar -xjf "$ARCHIVE" -C "$VENDOR"
mv "$VENDOR/$NAME" "$VENDOR/cef"

cmake -S "$VENDOR/cef" -B "$VENDOR/cef/build" -DCMAKE_BUILD_TYPE=Release -DPROJECT_ARCH=arm64 >/dev/null
cmake --build "$VENDOR/cef/build" --target libcef_dll_wrapper -j "$(sysctl -n hw.ncpu)" >/dev/null
echo "$CEF_VERSION" > "$STAMP"
echo "cef $CEF_VERSION ready"
