#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="${APP_DIR:-/Applications/任务看板.app}"
SIGN_MODE="${SIGN_MODE:-adhoc}"

cd "$ROOT_DIR"
if [[ "${CLEAN_BUILD:-0}" == 1 ]]; then
  rm -rf "$ROOT_DIR/.build"
fi
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/TaskBoard"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "Build succeeded but binary not found at $BIN_PATH" >&2
  exit 1
fi

STAGE_DIR="$(mktemp -d)"
STAGE_APP="$STAGE_DIR/任务看板.app"
trap 'rm -rf "$STAGE_DIR"' EXIT
mkdir -p "$STAGE_APP/Contents/MacOS" "$STAGE_APP/Contents/Resources"
cp "$BIN_PATH" "$STAGE_APP/Contents/MacOS/TaskBoard"
cp "$ROOT_DIR/Packaging/Info.plist" "$STAGE_APP/Contents/Info.plist"
cp "$ROOT_DIR/Packaging/TaskBoardMonochrome.icns" "$STAGE_APP/Contents/Resources/TaskBoardMonochrome.icns"


if [[ "$SIGN_MODE" == "development" ]]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development:/ {print $2; exit}')"
  if [[ -n "$SIGN_ID" ]]; then
    codesign --force --deep --options runtime --sign "$SIGN_ID" "$STAGE_APP"
  else
    codesign --force --deep --sign - "$STAGE_APP"
  fi
else
  codesign --force --deep --sign - "$STAGE_APP"
fi

codesign --verify --deep --strict "$STAGE_APP"
# Keep both sides on the destination volume, including for custom APP_DIRs.
mkdir -p "$(dirname "$APP_DIR")"
BACKUP_DIR="$(mktemp -d "$(dirname "$APP_DIR")/.taskboard.XXXXXXXX")"
CANDIDATE="$BACKUP_DIR/任务看板.app"
trap 'rm -rf "$STAGE_DIR" "$BACKUP_DIR"' EXIT
mv "$STAGE_APP" "$CANDIDATE"
codesign --verify --deep --strict "$CANDIDATE"

if [[ -e "$APP_DIR" ]]; then
  # RENAME_SWAP exchanges both directory entries atomically. On failure the
  # original stays at APP_DIR. On success it moves into BACKUP_DIR.
  [[ -d "$APP_DIR/Contents" && ! -L "$APP_DIR" ]] || {
    echo "Refusing to replace a non-bundle: $APP_DIR" >&2
    exit 1
  }
  swift -e '
    import Darwin
    if renamex_np(CommandLine.arguments[1], CommandLine.arguments[2], UInt32(RENAME_SWAP)) != 0 {
      perror("TaskBoard swap")
      exit(1)
    }
  ' "$CANDIDATE" "$APP_DIR"
else
  mv "$CANDIDATE" "$APP_DIR"
fi
echo "Built and verified: $APP_DIR"
