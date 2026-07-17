#!/bin/bash

set -euo pipefail

APP_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
CONFIG="$APP_ROOT/Contents/Resources/LauncherConfig.plist"
ROOT_MARKER_NAME=".codex-theme-studio-root"

read_config() {
  /usr/bin/plutil -extract "$1" raw -o - "$CONFIG" 2>/dev/null
}

owned_root() {
  local root="$1" expected="$2" marker="$1/$ROOT_MARKER_NAME" owner mode
  [ -d "$root" ] && [ ! -L "$root" ] || return 1
  [ -f "$marker" ] && [ ! -L "$marker" ] || return 1
  [ "$(/bin/cat "$marker" 2>/dev/null)" = "$expected" ] || return 1
  owner="$(/usr/bin/stat -f '%u' "$root" 2>/dev/null)" || return 1
  [ "$owner" = "$(/usr/bin/id -u)" ] || return 1
  mode="$(/usr/bin/stat -f '%Lp' "$root" 2>/dev/null)" || return 1
  case "$mode" in ''|*[!0-7]*) return 1 ;; esac
  (( (8#$mode & 0022) == 0 ))
}

[ -f "$CONFIG" ] && [ ! -L "$CONFIG" ] || exit 1
/usr/bin/codesign --verify --deep --strict "$APP_ROOT" >/dev/null 2>&1 || exit 1
RUNTIME_ROOT="$(read_config RuntimeRoot)"
STATE_ROOT="$(read_config StateRoot)"
CONTROLLER="$(read_config Controller)"
THEME="$(read_config Theme)"
LOG_PATH="$(read_config LogPath)"

case "$RUNTIME_ROOT:$STATE_ROOT" in /*:/*) ;; *) exit 1 ;; esac
case "$RUNTIME_ROOT/" in "$STATE_ROOT"/*) exit 1 ;; esac
case "$STATE_ROOT/" in "$RUNTIME_ROOT"/*) exit 1 ;; esac
[ "$RUNTIME_ROOT" != "$STATE_ROOT" ] || exit 1
[ "$CONTROLLER" = "$RUNTIME_ROOT/scripts/codex-theme.sh" ] || exit 1
[ "$THEME" = "$STATE_ROOT/theme" ] || exit 1
[ "$LOG_PATH" = "$STATE_ROOT/launcher.log" ] || exit 1
export CODEX_THEME_RUNTIME_ROOT="$RUNTIME_ROOT"
export CODEX_THEME_STATE_ROOT="$STATE_ROOT"

owned_root "$RUNTIME_ROOT" "runtime:v1" || exit 1
owned_root "$STATE_ROOT" "state:v1" || exit 1
[ -x "$CONTROLLER" ] && [ ! -L "$CONTROLLER" ] || exit 1
[ -d "$THEME" ] && [ ! -L "$THEME" ] || exit 1
[ ! -L "$LOG_PATH" ] || exit 1

{
  printf '%s launcher opened\n' "$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')"
  if "$CONTROLLER" apply --theme "$THEME" --prompt-restart; then
    /usr/bin/open -b com.openai.codex
    exit 0
  fi
} >>"$LOG_PATH" 2>&1

/usr/bin/osascript - "$LOG_PATH" <<'APPLESCRIPT' >/dev/null 2>&1 || true
on run argv
  display dialog "The Codex theme launcher could not start. Check the log at:" & return & (item 1 of argv) buttons {"OK"} default button "OK" with title "Codex Theme Studio"
end run
APPLESCRIPT
exit 1
