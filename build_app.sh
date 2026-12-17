#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="${APP_DIR:-/Applications/任务看板.app}"
SIGN_MODE="${SIGN_MODE:-adhoc}"

cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$ROOT_DIR/.build/release/TaskBoard"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "Build succeeded but binary not found at $BIN_PATH" >&2
  exit 1
fi

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/TaskBoard"
cp "$ROOT_DIR/Packaging/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$ROOT_DIR/Packaging/TaskBoardMonochrome.icns" "$APP_DIR/Contents/Resources/TaskBoardMonochrome.icns"

rm -rf "$ROOT_DIR/.build"

if [[ "$SIGN_MODE" == "development" ]]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development:/ {print $2; exit}')"
  if [[ -n "$SIGN_ID" ]]; then
    codesign --force --deep --options runtime --sign "$SIGN_ID" "$APP_DIR"
  else
    codesign --force --deep --sign - "$APP_DIR"
  fi
else
  codesign --force --deep --sign - "$APP_DIR"
fi

codesign --verify --deep --strict "$APP_DIR"
echo "Built and verified: $APP_DIR"
