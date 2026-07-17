#!/bin/bash

set -euo pipefail

if [ -z "${HOME:-}" ]; then
  CURRENT_USER="$(/usr/bin/id -un)"
  HOME="$(/usr/bin/dscl . -read "/Users/$CURRENT_USER" NFSHomeDirectory 2>/dev/null | /usr/bin/awk '{print $2}')"
  [ -n "$HOME" ] || { printf 'Could not resolve the current home directory.\n' >&2; exit 1; }
  export HOME
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SKILL_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
DEFAULT_INSTALL_ROOT="$HOME/.codex/codex-theme-studio"
DEFAULT_STATE_ROOT="$HOME/Library/Application Support/CodexThemeStudio"
INSTALL_ROOT="${CODEX_THEME_RUNTIME_ROOT:-$DEFAULT_INSTALL_ROOT}"
STATE_ROOT="${CODEX_THEME_STATE_ROOT:-$DEFAULT_STATE_ROOT}"
ACTIVE_THEME="$STATE_ROOT/theme"
STATE_PATH="$STATE_ROOT/state.json"
LOG_PATH="$STATE_ROOT/injector.log"
ERROR_LOG_PATH="$STATE_ROOT/injector-error.log"
RUNTIME_INJECTOR="$INSTALL_ROOT/scripts/injector.mjs"
RUNTIME_CONTROLLER="$INSTALL_ROOT/scripts/codex-theme.sh"
VERSION="1.3.1"
EXPECTED_CODEX_TEAM_ID="2DC432GLL2"
LOCK_DIR="$STATE_ROOT/controller.lock"
THEME_BACKUP=""
THEME_STAGING=""
THEME_INSTALL_PENDING="false"
THEME_HAD_ACTIVE="false"
RUNTIME_BACKUP=""
RUNTIME_STAGING=""
RUNTIME_INSTALL_PENDING="false"
RUNTIME_HAD_ACTIVE="false"
ROOT_MARKER_NAME=".codex-theme-studio-root"
RUNTIME_MARKER_VALUE="runtime:v1"
STATE_MARKER_VALUE="state:v1"
APPLY_RECOVERY_PENDING="false"
NEW_WATCHER_PID=""
APPLY_PORT=""
OLD_WATCHER_STOPPED="false"

fail() {
  printf 'Codex Theme Studio: %s\n' "$*" >&2
  exit 1
}

require_value() {
  [ "$#" -ge 2 ] && [ -n "$2" ] && [[ "$2" != --* ]] \
    || fail "$1 requires a value."
}

nearest_existing_directory() {
  local current="$1" parent
  while [ ! -d "$current" ]; do
    parent="$(dirname "$current")"
    [ "$parent" != "$current" ] || return 1
    current="$parent"
  done
  (cd "$current" && pwd -P)
}

normalize_absolute_path() {
  local raw="$1" component result="" index
  local -a input=() output=()
  case "$raw" in /*) ;; *) return 1 ;; esac
  if /usr/bin/printf '%s' "$raw" | LC_ALL=C /usr/bin/grep -q '[[:cntrl:]]'; then return 1; fi
  IFS='/' read -r -a input <<< "$raw"
  for component in "${input[@]}"; do
    case "$component" in
      ''|.) ;;
      ..)
        index=${#output[@]}
        [ "$index" -gt 0 ] && unset 'output[index-1]'
        ;;
      *) output+=("$component") ;;
    esac
  done
  if [ "${#output[@]}" -eq 0 ]; then /usr/bin/printf '/\n'; return 0; fi
  for component in "${output[@]}"; do result="$result/$component"; done
  /usr/bin/printf '%s\n' "$result"
}

canonical_future_path() {
  local normalized current parent suffix="" resolved
  normalized="$(normalize_absolute_path "$1")" || return 1
  current="$normalized"
  while [ ! -e "$current" ]; do
    suffix="/$(basename "$current")$suffix"
    parent="$(dirname "$current")"
    [ "$parent" != "$current" ] || return 1
    current="$parent"
  done
  if [ -d "$current" ]; then
    resolved="$(cd "$current" && pwd -P)" || return 1
  else
    suffix="/$(basename "$current")$suffix"
    current="$(dirname "$current")"
    resolved="$(cd "$current" && pwd -P)" || return 1
  fi
  normalize_absolute_path "$resolved$suffix"
}

refresh_derived_paths() {
  ACTIVE_THEME="$STATE_ROOT/theme"
  STATE_PATH="$STATE_ROOT/state.json"
  LOG_PATH="$STATE_ROOT/injector.log"
  ERROR_LOG_PATH="$STATE_ROOT/injector-error.log"
  RUNTIME_INJECTOR="$INSTALL_ROOT/scripts/injector.mjs"
  RUNTIME_CONTROLLER="$INSTALL_ROOT/scripts/codex-theme.sh"
  LOCK_DIR="$STATE_ROOT/controller.lock"
}

guard_storage_root() {
  local root="$1" label="$2" current canonical_home
  case "$root" in /*) ;; *) fail "$label must be an absolute path." ;; esac
  [ ! -L "$root" ] || fail "$label must not be a symlink: $root"
  [ ! -e "$root" ] || [ -d "$root" ] || fail "$label must be a directory: $root"
  canonical_home="$(cd "$HOME" && pwd -P)"
  case "$root" in
    /|"$canonical_home"|"$canonical_home/.codex"|"$canonical_home/Library"|\
    "$canonical_home/Library/Application Support"|"$canonical_home/Applications"|\
    "$canonical_home/Documents"|"$canonical_home/Desktop"|"$canonical_home/Downloads"|/Applications)
      fail "$label must be a dedicated managed directory, not a user or system container: $root" ;;
  esac
  case "$root/" in
    *.[aA][pP][pP]/*) fail "$label must not be inside an application bundle: $root" ;;
  esac
  current="$(nearest_existing_directory "$root")" \
    || fail "Could not resolve the existing ancestor of $label: $root"
  while [ "$current" != "/" ]; do
    case "$(basename "$current")" in
      *.[aA][pP][pP]) fail "$label must not be inside an application bundle: $current" ;;
    esac
    current="$(dirname "$current")"
  done
}

root_marker_valid() {
  local root="$1" expected="$2" marker owner mode current_uid
  marker="$root/$ROOT_MARKER_NAME"
  [ -d "$root" ] && [ ! -L "$root" ] || return 1
  [ -f "$marker" ] && [ ! -L "$marker" ] || return 1
  [ "$(/bin/cat "$marker" 2>/dev/null)" = "$expected" ] || return 1
  current_uid="$(/usr/bin/id -u)"
  owner="$(/usr/bin/stat -f '%u' "$root" 2>/dev/null)" || return 1
  [ "$owner" = "$current_uid" ] || return 1
  owner="$(/usr/bin/stat -f '%u' "$marker" 2>/dev/null)" || return 1
  [ "$owner" = "$current_uid" ] || return 1
  mode="$(/usr/bin/stat -f '%Lp' "$root" 2>/dev/null)" || return 1
  case "$mode" in ''|*[!0-7]*) return 1 ;; esac
  (( (8#$mode & 0022) == 0 )) || return 1
  mode="$(/usr/bin/stat -f '%Lp' "$marker" 2>/dev/null)" || return 1
  case "$mode" in ''|*[!0-7]*) return 1 ;; esac
  (( (8#$mode & 0022) == 0 )) || return 1
}

legacy_root_matches() {
  local root="$1" role="$2" entry found="false"
  case "$role:$root" in
    runtime:"$DEFAULT_INSTALL_ROOT")
      [ -z "$(/usr/bin/find "$root" -type l -print -quit 2>/dev/null)" ] || return 1
      for entry in "$root"/* "$root"/.[!.]* "$root"/..?*; do
        [ -e "$entry" ] || continue
        found="true"
        [ ! -L "$entry" ] || return 1
        case "$(basename "$entry")" in scripts|assets) ;; *) return 1 ;; esac
      done
      [ "$found" = "true" ] && [ -f "$root/scripts/codex-theme.sh" ] && [ -f "$root/scripts/injector.mjs" ]
      ;;
    state:"$DEFAULT_STATE_ROOT")
      [ -z "$(/usr/bin/find "$root" -type l -print -quit 2>/dev/null)" ] || return 1
      for entry in "$root"/* "$root"/.[!.]* "$root"/..?*; do
        [ -e "$entry" ] || continue
        found="true"
        [ ! -L "$entry" ] || return 1
        case "$(basename "$entry")" in
          theme|state.json|injector.log|injector-error.log|launcher.log) ;;
          *) return 1 ;;
        esac
      done
      [ "$found" = "true" ]
      ;;
    *) return 1 ;;
  esac
}

ensure_managed_root() {
  local root="$1" label="$2" expected="$3" role="$4" parent marker temporary empty="false"
  guard_storage_root "$root" "$label"
  marker="$root/$ROOT_MARKER_NAME"
  if [ ! -e "$root" ]; then
    parent="$(dirname "$root")"
    [ -d "$parent" ] && [ ! -L "$parent" ] || fail "$label parent must already be a real directory: $parent"
    /bin/mkdir -m 700 "$root" || fail "Could not create $label: $root"
    empty="true"
  elif [ -z "$(/usr/bin/find "$root" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
    empty="true"
  fi
  [ ! -L "$marker" ] || fail "$label ownership marker must not be a symlink."
  if [ ! -e "$marker" ]; then
    if [ "$empty" != "true" ] && ! legacy_root_matches "$root" "$role"; then
      fail "$label exists without the Codex Theme Studio ownership marker: $root"
    fi
    temporary="$root/.root-marker.$$"
    [ ! -e "$temporary" ] && [ ! -L "$temporary" ] || fail "$label has an unexpected marker staging file."
    ( umask 077; set -C; /usr/bin/printf '%s\n' "$expected" > "$temporary" ) \
      || fail "Could not create the ownership marker for $label."
    /bin/chmod 600 "$temporary"
    /bin/mv "$temporary" "$marker"
  fi
  root_marker_valid "$root" "$expected" || fail "$label ownership marker is invalid: $root"
  /bin/chmod 700 "$root"
  root_marker_valid "$root" "$expected" || fail "$label failed its post-initialization ownership check."
}

assert_managed_root() {
  local root="$1" label="$2" expected="$3"
  guard_storage_root "$root" "$label"
  root_marker_valid "$root" "$expected" || fail "$label is not an owned Codex Theme Studio root: $root"
}

paths_overlap() {
  local first="$1" second="$2"
  [ "$first" = "$second" ] && return 0
  case "$first/" in "$second"/*) return 0 ;; esac
  case "$second/" in "$first"/*) return 0 ;; esac
  return 1
}

assert_state_child() {
  local child="$1" label="$2"
  assert_managed_root "$STATE_ROOT" "state root" "$STATE_MARKER_VALUE"
  case "$child" in "$STATE_ROOT"/*) ;; *) fail "$label escaped the managed state root: $child" ;; esac
  [ ! -L "$child" ] || fail "$label must not be a symlink: $child"
}

usage() {
  cat <<'EOF'
Usage:
  codex-theme.sh prepare --theme <directory>
  codex-theme.sh apply --theme <directory> [--port <1024..65535>] [--restart|--prompt-restart]
  codex-theme.sh verify [--screenshot <png>] [--port <port>]
  codex-theme.sh remove [--restart-official] [--port <port>]
  codex-theme.sh status

The controller supports macOS and never modifies the signed Codex app bundle.
EOF
}

discover_codex() {
  [ "$(/usr/bin/uname -s)" = "Darwin" ] || fail "This runtime controller supports macOS only."
  local candidate="" identifier="" executable_name=""
  local configured="${CODEX_APP_BUNDLE:-}"
  for candidate in \
    "$configured" \
    "/Applications/ChatGPT.app" \
    "/Applications/Codex.app" \
    "$HOME/Applications/ChatGPT.app" \
    "$HOME/Applications/Codex.app"; do
    [ -n "$candidate" ] || continue
    [ -f "$candidate/Contents/Info.plist" ] || continue
    identifier="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$candidate/Contents/Info.plist" 2>/dev/null || true)"
    if [ "$identifier" = "com.openai.codex" ]; then
      CODEX_BUNDLE="$candidate"
      break
    fi
  done
  if [ -z "${CODEX_BUNDLE:-}" ]; then
    candidate="$(/usr/bin/mdfind 'kMDItemCFBundleIdentifier == "com.openai.codex"' | /usr/bin/head -n 1)"
    if [ -n "$candidate" ] && [ -f "$candidate/Contents/Info.plist" ]; then
      identifier="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$candidate/Contents/Info.plist" 2>/dev/null || true)"
      [ "$identifier" = "com.openai.codex" ] && CODEX_BUNDLE="$candidate"
    fi
  fi
  [ -n "${CODEX_BUNDLE:-}" ] || fail "Could not find the official Codex app bundle."
  executable_name="$(/usr/bin/plutil -extract CFBundleExecutable raw -o - "$CODEX_BUNDLE/Contents/Info.plist")"
  CODEX_EXE="$CODEX_BUNDLE/Contents/MacOS/$executable_name"
  NODE="$CODEX_BUNDLE/Contents/Resources/cua_node/bin/node"
  [ -x "$CODEX_EXE" ] || fail "Codex executable is missing."
  [ -x "$NODE" ] || fail "Codex bundled Node.js runtime is missing."
}

team_id() {
  /usr/bin/codesign -dv --verbose=4 "$1" 2>&1 | /usr/bin/awk -F= '/^TeamIdentifier=/{print $2; exit}'
}

validate_runtime() {
  /usr/bin/codesign --verify --deep --strict "$CODEX_BUNDLE" >/dev/null 2>&1 \
    || fail "Codex app signature validation failed. Reinstall the official app."
  /usr/bin/codesign --verify --strict "$NODE" >/dev/null 2>&1 \
    || fail "Codex bundled Node.js signature validation failed."
  local app_team node_team node_version node_major machine_arch
  app_team="$(team_id "$CODEX_BUNDLE")"
  node_team="$(team_id "$NODE")"
  [ "$app_team" = "$EXPECTED_CODEX_TEAM_ID" ] \
    || fail "Codex app has an unexpected signing team: ${app_team:-missing}."
  [ "$node_team" = "$app_team" ] \
    || fail "Codex and its bundled Node.js signer do not match."
  machine_arch="$(/usr/bin/uname -m)"
  /usr/bin/file "$NODE" | /usr/bin/grep -q "$machine_arch" \
    || fail "Codex Node.js does not match this Mac architecture."
  node_version="$($NODE --version)"
  node_major="${node_version#v}"
  node_major="${node_major%%.*}"
  case "$node_major" in ''|*[!0-9]*) fail "Could not parse bundled Node.js version: $node_version" ;; esac
  [ "$node_major" -ge 20 ] || fail "Codex bundled Node.js 20 or newer is required."
  "$NODE" -e 'if (typeof fetch !== "function" || typeof WebSocket !== "function") process.exit(1)' \
    || fail "Codex bundled Node.js must provide stable fetch and WebSocket globals."
}

codex_pids() {
  local pid command_line
  while read -r pid command_line; do
    [ -n "$pid" ] || continue
    case "$command_line" in "$CODEX_EXE"*) printf '%s\n' "$pid" ;; esac
  done < <(/bin/ps -axo pid=,command=)
}

codex_running() {
  [ -n "$(codex_pids)" ]
}

cdp_ready() {
  /usr/bin/curl --noproxy '*' --silent --fail --max-time 1 \
    "http://127.0.0.1:$1/json/version" >/dev/null 2>&1
}

port_listeners() {
  /usr/sbin/lsof -nP -iTCP:"$1" -sTCP:LISTEN -t 2>/dev/null | /usr/bin/sort -u || true
}

cdp_owned_by_codex() {
  local port="$1" listener codex_pid
  while IFS= read -r listener; do
    [ -n "$listener" ] || continue
    while IFS= read -r codex_pid; do
      [ "$listener" = "$codex_pid" ] && return 0
    done < <(codex_pids)
  done < <(port_listeners "$port")
  return 1
}

cdp_bound_to_loopback() {
  local port="$1" line found="false"
  while IFS= read -r line; do
    case "$line" in
      n127.0.0.1:"$port"|n\[::1\]:"$port") found="true" ;;
      n*) return 1 ;;
    esac
  done < <(/usr/sbin/lsof -nP -iTCP:"$port" -sTCP:LISTEN -Fn 2>/dev/null || true)
  [ "$found" = "true" ]
}

trusted_cdp_ready() {
  cdp_ready "$1" && cdp_owned_by_codex "$1" && cdp_bound_to_loopback "$1"
}

select_port() {
  local candidate="$1" last
  last=$((candidate + 100))
  [ "$last" -le 65535 ] || last=65535
  while [ "$candidate" -le "$last" ]; do
    if [ -z "$(port_listeners "$candidate")" ]; then printf '%s\n' "$candidate"; return 0; fi
    candidate=$((candidate + 1))
  done
  fail "No free loopback port was found in the requested range."
}

wait_for_cdp() {
  local port="$1" deadline=$((SECONDS + 45))
  while [ "$SECONDS" -lt "$deadline" ]; do
    trusted_cdp_ready "$port" && return 0
    /bin/sleep 0.35
  done
  return 1
}

stop_codex_authorized() {
  codex_running || return 0
  /usr/bin/osascript -e 'tell application id "com.openai.codex" to quit' >/dev/null 2>&1 || true
  local deadline=$((SECONDS + 15)) pid
  while codex_running && [ "$SECONDS" -lt "$deadline" ]; do /bin/sleep 0.25; done
  if codex_running; then
    while IFS= read -r pid; do [ -n "$pid" ] && /bin/kill -TERM "$pid" 2>/dev/null || true; done < <(codex_pids)
    deadline=$((SECONDS + 5))
    while codex_running && [ "$SECONDS" -lt "$deadline" ]; do /bin/sleep 0.25; done
  fi
  codex_running && fail "Codex did not close after the authorized restart request."
}

confirm_restart_interactively() {
  /usr/bin/osascript <<'APPLESCRIPT'
display dialog "Codex is already running without the personal-theme endpoint. Restart Codex now to apply the theme?" buttons {"Cancel", "Restart"} default button "Restart" cancel button "Cancel" with title "Codex Theme Studio"
APPLESCRIPT
}

state_field() {
  [ -f "$STATE_PATH" ] && [ ! -L "$STATE_PATH" ] || return 1
  /usr/bin/plutil -extract "$1" raw -o - "$STATE_PATH" 2>/dev/null
}

release_lock() {
  local status="${1:-$?}"
  trap - EXIT INT TERM
  if [ "$APPLY_RECOVERY_PENDING" = "true" ]; then
    if [ "$OLD_WATCHER_STOPPED" = "true" ]; then
      recover_previous_theme "$APPLY_PORT" "$NEW_WATCHER_PID" || true
    else
      APPLY_RECOVERY_PENDING="false"
      [ "$THEME_INSTALL_PENDING" = "false" ] || rollback_theme_install || true
      [ "$RUNTIME_INSTALL_PENDING" = "false" ] || rollback_runtime_install || true
    fi
  else
    if [ "$THEME_INSTALL_PENDING" = "true" ]; then rollback_theme_install || true; fi
    if [ "$RUNTIME_INSTALL_PENDING" = "true" ]; then rollback_runtime_install || true; fi
  fi
  if root_marker_valid "$STATE_ROOT" "$STATE_MARKER_VALUE"; then
    [ ! -L "$LOCK_DIR/pid" ] && /bin/rm -f "$LOCK_DIR/pid" 2>/dev/null || true
    [ -d "$LOCK_DIR" ] && [ ! -L "$LOCK_DIR" ] && /bin/rmdir "$LOCK_DIR" 2>/dev/null || true
  fi
  return "$status"
}

acquire_lock() {
  local holder=""
  ensure_managed_root "$STATE_ROOT" "state root" "$STATE_MARKER_VALUE" state
  assert_managed_root "$STATE_ROOT" "state root" "$STATE_MARKER_VALUE"
  [ ! -L "$LOCK_DIR" ] || fail "Controller lock must not be a symlink."
  if ! /bin/mkdir "$LOCK_DIR" 2>/dev/null; then
    [ -d "$LOCK_DIR" ] && [ ! -L "$LOCK_DIR" ] || fail "Controller lock is not a managed directory."
    [ ! -L "$LOCK_DIR/pid" ] || fail "Controller lock PID must not be a symlink."
    holder="$(/bin/cat "$LOCK_DIR/pid" 2>/dev/null || true)"
    case "$holder" in ''|*[!0-9]*) holder="" ;; esac
    if [ -n "$holder" ] && /bin/kill -0 "$holder" 2>/dev/null; then
      fail "Another theme operation is already running (PID $holder)."
    fi
    /bin/rm -f "$LOCK_DIR/pid" 2>/dev/null || true
    /bin/rmdir "$LOCK_DIR" 2>/dev/null || fail "A stale controller lock could not be cleared."
    /bin/mkdir "$LOCK_DIR" 2>/dev/null || fail "Another theme operation started concurrently."
  fi
  /usr/bin/printf '%s\n' "$$" > "$LOCK_DIR/pid"
  trap 'release_lock $?' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}

stop_recorded_watcher() {
  OLD_WATCHER_STOPPED="false"
  [ -e "$STATE_PATH" ] || { OLD_WATCHER_STOPPED="true"; return 0; }
  assert_managed_root "$STATE_ROOT" "state root" "$STATE_MARKER_VALUE"
  [ -f "$STATE_PATH" ] && [ ! -L "$STATE_PATH" ] || fail "Recorded watcher state is not a regular managed file."
  local pid started actual command recorded_injector
  pid="$(state_field injectorPid 2>/dev/null || true)"
  case "$pid" in ''|*[!0-9]*|0) fail "Recorded watcher PID is invalid; state was preserved." ;; esac
  if ! /bin/kill -0 "$pid" 2>/dev/null; then OLD_WATCHER_STOPPED="true"; return 0; fi
  started="$(state_field injectorStartedAt 2>/dev/null || true)"
  actual="$(/bin/ps -p "$pid" -o lstart= 2>/dev/null | /usr/bin/awk '{$1=$1; print}')"
  command="$(/bin/ps -p "$pid" -o command= 2>/dev/null || true)"
  recorded_injector="$(state_field injectorPath 2>/dev/null || true)"
  [ -n "$recorded_injector" ] || recorded_injector="$RUNTIME_INJECTOR"
  case "$command" in *"$recorded_injector"*--watch*) ;; *) fail "Recorded watcher PID no longer matches the managed injector; state was preserved." ;; esac
  [ -n "$started" ] && [ "$started" = "$actual" ] \
    || fail "Recorded watcher start time no longer matches; state was preserved."
  trap '' INT TERM
  /bin/kill -TERM "$pid" 2>/dev/null || true
  OLD_WATCHER_STOPPED="true"
  trap 'exit 130' INT
  trap 'exit 143' TERM
  local deadline=$((SECONDS + 6))
  while /bin/kill -0 "$pid" 2>/dev/null && [ "$SECONDS" -lt "$deadline" ]; do /bin/sleep 0.2; done
  if /bin/kill -0 "$pid" 2>/dev/null; then
    /bin/kill -KILL "$pid" 2>/dev/null || fail "Managed watcher could not be stopped; state was preserved."
    deadline=$((SECONDS + 2))
    while /bin/kill -0 "$pid" 2>/dev/null && [ "$SECONDS" -lt "$deadline" ]; do /bin/sleep 0.1; done
  fi
  /bin/kill -0 "$pid" 2>/dev/null && fail "Managed watcher is still running; state was preserved."
}

install_runtime() {
  local parent base
  ensure_managed_root "$INSTALL_ROOT" "runtime root" "$RUNTIME_MARKER_VALUE" runtime
  assert_managed_root "$STATE_ROOT" "state root" "$STATE_MARKER_VALUE"
  RUNTIME_HAD_ACTIVE="true"
  parent="$(dirname "$INSTALL_ROOT")"
  base="$(basename "$INSTALL_ROOT")"
  RUNTIME_STAGING="$parent/.${base}.installing.$$"
  RUNTIME_BACKUP="$parent/.${base}.backup.$$"
  [ ! -e "$RUNTIME_STAGING" ] || fail "Runtime staging path already exists: $RUNTIME_STAGING"
  [ ! -e "$RUNTIME_BACKUP" ] || fail "Runtime backup path already exists: $RUNTIME_BACKUP"
  /bin/mkdir -p "$RUNTIME_STAGING/scripts" "$RUNTIME_STAGING/assets/runtime"
  /usr/bin/printf '%s\n' "$RUNTIME_MARKER_VALUE" > "$RUNTIME_STAGING/$ROOT_MARKER_NAME"
  /bin/chmod 600 "$RUNTIME_STAGING/$ROOT_MARKER_NAME"
  /bin/chmod 700 "$RUNTIME_STAGING"
  root_marker_valid "$RUNTIME_STAGING" "$RUNTIME_MARKER_VALUE" \
    || fail "Runtime staging ownership marker failed verification."
  RUNTIME_INSTALL_PENDING="true"
  /usr/bin/install -m 700 "$SCRIPT_DIR/codex-theme.sh" "$RUNTIME_STAGING/scripts/codex-theme.sh"
  /usr/bin/install -m 700 "$SCRIPT_DIR/create-theme.mjs" "$RUNTIME_STAGING/scripts/create-theme.mjs"
  /usr/bin/install -m 700 "$SCRIPT_DIR/injector.mjs" "$RUNTIME_STAGING/scripts/injector.mjs"
  /usr/bin/install -m 600 "$SCRIPT_DIR/theme-schema.mjs" "$RUNTIME_STAGING/scripts/theme-schema.mjs"
  /usr/bin/install -m 600 "$SKILL_ROOT/assets/runtime/theme.css" "$RUNTIME_STAGING/assets/runtime/theme.css"
  /usr/bin/install -m 600 "$SKILL_ROOT/assets/runtime/renderer-inject.js" "$RUNTIME_STAGING/assets/runtime/renderer-inject.js"
  "$NODE" --check "$RUNTIME_STAGING/scripts/create-theme.mjs" >/dev/null
  "$NODE" --check "$RUNTIME_STAGING/scripts/injector.mjs" >/dev/null
  "$NODE" --check "$RUNTIME_STAGING/scripts/theme-schema.mjs" >/dev/null
  if [ "$RUNTIME_HAD_ACTIVE" = "true" ]; then
    assert_managed_root "$INSTALL_ROOT" "runtime root" "$RUNTIME_MARKER_VALUE"
    /bin/mv "$INSTALL_ROOT" "$RUNTIME_BACKUP"
    root_marker_valid "$RUNTIME_BACKUP" "$RUNTIME_MARKER_VALUE" \
      || fail "Runtime backup ownership marker failed verification."
  fi
  /bin/mv "$RUNTIME_STAGING" "$INSTALL_ROOT"
  assert_managed_root "$INSTALL_ROOT" "runtime root" "$RUNTIME_MARKER_VALUE"
}

commit_runtime_install() {
  RUNTIME_INSTALL_PENDING="false"
  if [ -n "$RUNTIME_BACKUP" ] && [ -e "$RUNTIME_BACKUP" ]; then
    if root_marker_valid "$RUNTIME_BACKUP" "$RUNTIME_MARKER_VALUE"; then
      /bin/rm -rf "$RUNTIME_BACKUP" \
        || printf 'Codex Theme Studio: verified runtime backup cleanup failed: %s\n' "$RUNTIME_BACKUP" >&2
    else
      printf 'Codex Theme Studio: left an unverifiable runtime backup untouched: %s\n' "$RUNTIME_BACKUP" >&2
    fi
  fi
  if [ -n "$RUNTIME_STAGING" ] && [ -e "$RUNTIME_STAGING" ]; then
    if root_marker_valid "$RUNTIME_STAGING" "$RUNTIME_MARKER_VALUE"; then
      /bin/rm -rf "$RUNTIME_STAGING" \
        || printf 'Codex Theme Studio: verified runtime staging cleanup failed: %s\n' "$RUNTIME_STAGING" >&2
    else
      printf 'Codex Theme Studio: left an unverifiable runtime staging directory untouched: %s\n' "$RUNTIME_STAGING" >&2
    fi
  fi
  RUNTIME_BACKUP=""
  RUNTIME_STAGING=""
  RUNTIME_HAD_ACTIVE="false"
}

rollback_runtime_install() {
  if [ -n "$RUNTIME_BACKUP" ] && [ -d "$RUNTIME_BACKUP" ]; then
    root_marker_valid "$RUNTIME_BACKUP" "$RUNTIME_MARKER_VALUE" \
      || fail "Refusing to restore an unowned runtime backup."
    if [ -e "$INSTALL_ROOT" ]; then
      assert_managed_root "$INSTALL_ROOT" "runtime root" "$RUNTIME_MARKER_VALUE"
      /bin/rm -rf "$INSTALL_ROOT"
    fi
    /bin/mv "$RUNTIME_BACKUP" "$INSTALL_ROOT"
  elif [ "$RUNTIME_HAD_ACTIVE" = "false" ]; then
    assert_managed_root "$INSTALL_ROOT" "runtime root" "$RUNTIME_MARKER_VALUE"
    /bin/rm -rf "$INSTALL_ROOT"
  fi
  if [ -n "$RUNTIME_STAGING" ] && [ -e "$RUNTIME_STAGING" ]; then
    root_marker_valid "$RUNTIME_STAGING" "$RUNTIME_MARKER_VALUE" \
      || fail "Refusing to delete an unowned runtime staging directory."
    /bin/rm -rf "$RUNTIME_STAGING"
  fi
  RUNTIME_BACKUP=""
  RUNTIME_STAGING=""
  RUNTIME_INSTALL_PENDING="false"
  RUNTIME_HAD_ACTIVE="false"
}

install_theme() {
  local source="$1" image icon
  assert_managed_root "$STATE_ROOT" "state root" "$STATE_MARKER_VALUE"
  [ ! -L "$ACTIVE_THEME" ] || fail "Active theme must not be a symlink."
  "$NODE" "$SCRIPT_DIR/create-theme.mjs" --check --output "$source" >/dev/null
  image="$(/usr/bin/plutil -extract image raw -o - "$source/theme.json")"
  icon="$(/usr/bin/plutil -extract launcher.icon raw -o - "$source/theme.json" 2>/dev/null || true)"
  THEME_STAGING="$STATE_ROOT/theme.installing.$$"
  THEME_BACKUP="$STATE_ROOT/theme.backup.$$"
  [ ! -e "$THEME_STAGING" ] || fail "Theme staging path already exists: $THEME_STAGING"
  [ ! -e "$THEME_BACKUP" ] || fail "Theme backup path already exists: $THEME_BACKUP"
  THEME_HAD_ACTIVE="false"
  [ -d "$ACTIVE_THEME" ] && THEME_HAD_ACTIVE="true"
  THEME_INSTALL_PENDING="true"
  /bin/mkdir -p "$THEME_STAGING"
  /usr/bin/install -m 600 "$source/theme.json" "$THEME_STAGING/theme.json"
  /usr/bin/install -m 600 "$source/$image" "$THEME_STAGING/$image"
  if [ -n "$icon" ] && [ "$icon" != "null" ]; then
    /usr/bin/install -m 600 "$source/$icon" "$THEME_STAGING/$icon"
  fi
  /bin/chmod 700 "$THEME_STAGING"
  if [ "$THEME_HAD_ACTIVE" = "true" ]; then /bin/mv "$ACTIVE_THEME" "$THEME_BACKUP"; fi
  /bin/mv "$THEME_STAGING" "$ACTIVE_THEME"
}

commit_theme_install() {
  THEME_INSTALL_PENDING="false"
  if [ -n "$THEME_BACKUP" ] && [ -e "$THEME_BACKUP" ]; then
    if root_marker_valid "$STATE_ROOT" "$STATE_MARKER_VALUE" && [ ! -L "$THEME_BACKUP" ]; then
      /bin/rm -rf "$THEME_BACKUP" \
        || printf 'Codex Theme Studio: verified theme backup cleanup failed: %s\n' "$THEME_BACKUP" >&2
    else
      printf 'Codex Theme Studio: left an unverifiable theme backup untouched: %s\n' "$THEME_BACKUP" >&2
    fi
  fi
  if [ -n "$THEME_STAGING" ] && [ -e "$THEME_STAGING" ]; then
    if root_marker_valid "$STATE_ROOT" "$STATE_MARKER_VALUE" && [ ! -L "$THEME_STAGING" ]; then
      /bin/rm -rf "$THEME_STAGING" \
        || printf 'Codex Theme Studio: verified theme staging cleanup failed: %s\n' "$THEME_STAGING" >&2
    fi
  fi
  THEME_BACKUP=""
  THEME_STAGING=""
  THEME_HAD_ACTIVE="false"
}

rollback_theme_install() {
  if [ -n "$THEME_BACKUP" ] && [ -d "$THEME_BACKUP" ]; then
    assert_state_child "$THEME_BACKUP" "theme backup"
    assert_state_child "$ACTIVE_THEME" "active theme"
    /bin/rm -rf "$ACTIVE_THEME"
    /bin/mv "$THEME_BACKUP" "$ACTIVE_THEME"
  elif [ "$THEME_HAD_ACTIVE" = "false" ]; then
    assert_state_child "$ACTIVE_THEME" "active theme"
    /bin/rm -rf "$ACTIVE_THEME"
  fi
  if [ -n "$THEME_STAGING" ] && [ -e "$THEME_STAGING" ]; then
    assert_state_child "$THEME_STAGING" "theme staging directory"
    /bin/rm -rf "$THEME_STAGING"
  fi
  THEME_BACKUP=""
  THEME_STAGING=""
  THEME_INSTALL_PENDING="false"
  THEME_HAD_ACTIVE="false"
}

write_state() {
  local port="$1" injector_pid="$2" started="$3" state_version="${4:-$VERSION}"
  "$NODE" -e '
    const fs = require("node:fs");
    const [file, version, port, pid, started, runtime, theme, bundle] = process.argv.slice(1);
    const state = { schemaVersion: 1, version, port: Number(port), injectorPid: Number(pid),
      injectorStartedAt: started, injectorPath: runtime, themeDir: theme, codexBundle: bundle,
      createdAt: new Date().toISOString() };
    const temporary = `${file}.${process.pid}.tmp`;
    fs.writeFileSync(temporary, `${JSON.stringify(state, null, 2)}\n`, { mode: 0o600 });
    fs.renameSync(temporary, file);
  ' "$STATE_PATH" "$state_version" "$port" "$injector_pid" "$started" "$RUNTIME_INJECTOR" "$ACTIVE_THEME" "$CODEX_BUNDLE"
}

print_status_json() (
  set -e
  local state="$1" port="$2" endpoint="$3" temporary bool_value
  temporary="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/codex-theme-status.XXXXXX")"
  trap '/bin/rm -f "$temporary"' EXIT
  /usr/bin/plutil -create xml1 "$temporary"
  /usr/bin/plutil -insert version -string "$VERSION" "$temporary"
  /usr/bin/plutil -insert state -string "$state" "$temporary"
  /usr/bin/plutil -insert port -integer "$port" "$temporary"
  bool_value="NO"; [ "$endpoint" = "true" ] && bool_value="YES"
  /usr/bin/plutil -insert endpoint -bool "$bool_value" "$temporary"
  /usr/bin/plutil -insert runtime -string "$INSTALL_ROOT" "$temporary"
  /usr/bin/plutil -insert theme -string "$ACTIVE_THEME" "$temporary"
  /usr/bin/plutil -insert log -string "$LOG_PATH" "$temporary"
  /usr/bin/plutil -insert errorLog -string "$ERROR_LOG_PATH" "$temporary"
  /usr/bin/plutil -convert json -o - "$temporary"
  /usr/bin/printf '\n'
)

start_watcher() {
  local port="$1" pid
  assert_state_child "$LOG_PATH" "injector log"
  assert_state_child "$ERROR_LOG_PATH" "injector error log"
  : > "$LOG_PATH"
  : > "$ERROR_LOG_PATH"
  /usr/bin/nohup "$NODE" "$RUNTIME_INJECTOR" --watch --port "$port" --theme "$ACTIVE_THEME" \
    >>"$LOG_PATH" 2>>"$ERROR_LOG_PATH" &
  pid="$!"
  /bin/sleep 0.6
  /bin/kill -0 "$pid" 2>/dev/null || fail "The theme watcher failed to start. See $ERROR_LOG_PATH"
  printf '%s\n' "$pid"
}

recover_previous_theme() {
  local port="$1" new_pid="${2:-}" restored_pid="" restored_started=""
  APPLY_RECOVERY_PENDING="false"
  NEW_WATCHER_PID=""
  case "$new_pid" in ''|*[!0-9]*) ;; *) /bin/kill -TERM "$new_pid" 2>/dev/null || true ;; esac
  [ "$THEME_INSTALL_PENDING" = "false" ] || rollback_theme_install
  [ "$RUNTIME_INSTALL_PENDING" = "false" ] || rollback_runtime_install
  /bin/rm -f "$STATE_PATH"
  if [ -d "$ACTIVE_THEME" ] && [ -x "$RUNTIME_INJECTOR" ] && trusted_cdp_ready "$port"; then
    if "$NODE" "$RUNTIME_INJECTOR" --once --port "$port" --theme "$ACTIVE_THEME" --timeout-ms 12000 >/dev/null 2>&1; then
      if restored_pid="$(start_watcher "$port" 2>/dev/null)"; then
        restored_started="$(/bin/ps -p "$restored_pid" -o lstart= 2>/dev/null | /usr/bin/awk '{$1=$1; print}')"
        if [ -n "$restored_started" ] && write_state "$port" "$restored_pid" "$restored_started" "${PREVIOUS_STATE_VERSION:-$VERSION}"; then
          printf 'Codex Theme Studio restored the previous live theme after the failed apply.\n' >&2
          return 0
        fi
        /bin/kill -TERM "$restored_pid" 2>/dev/null || true
      fi
    fi
  elif [ -x "$RUNTIME_INJECTOR" ] && trusted_cdp_ready "$port"; then
    "$NODE" "$RUNTIME_INJECTOR" --remove --port "$port" --timeout-ms 8000 >/dev/null 2>&1 || true
  fi
  printf 'Codex Theme Studio restored previous files but could not restore the watcher; restart Codex or apply the previous theme again.\n' >&2
  return 1
}

COMMAND="${1:-}"
[ -n "$COMMAND" ] || { usage; exit 1; }
shift || true

THEME=""
PORT="9341"
PORT_EXPLICIT="false"
RESTART="false"
PROMPT_RESTART="false"
RESTART_OFFICIAL="false"
SCREENSHOT=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --theme) require_value "$@"; THEME="$2"; shift 2 ;;
    --port) require_value "$@"; PORT="$2"; PORT_EXPLICIT="true"; shift 2 ;;
    --restart) RESTART="true"; shift ;;
    --prompt-restart) PROMPT_RESTART="true"; shift ;;
    --restart-official) RESTART_OFFICIAL="true"; shift ;;
    --screenshot) require_value "$@"; SCREENSHOT="$2"; shift 2 ;;
    --help|-h) usage; exit 0 ;;
    *) fail "Unknown argument: $1" ;;
  esac
done
INSTALL_ROOT="$(canonical_future_path "$INSTALL_ROOT")" \
  || fail "Could not canonicalize runtime root: $INSTALL_ROOT"
STATE_ROOT="$(canonical_future_path "$STATE_ROOT")" \
  || fail "Could not canonicalize state root: $STATE_ROOT"
DEFAULT_INSTALL_ROOT="$(canonical_future_path "$DEFAULT_INSTALL_ROOT")" \
  || fail "Could not canonicalize the default runtime root."
DEFAULT_STATE_ROOT="$(canonical_future_path "$DEFAULT_STATE_ROOT")" \
  || fail "Could not canonicalize the default state root."
refresh_derived_paths
guard_storage_root "$INSTALL_ROOT" "runtime root"
guard_storage_root "$STATE_ROOT" "state root"
paths_overlap "$INSTALL_ROOT" "$STATE_ROOT" \
  && fail "Runtime root and state root must be distinct, non-nested directories."
if [ "$PORT_EXPLICIT" = "false" ] && [ -f "$STATE_PATH" ]; then
  SAVED_PORT="$(state_field port 2>/dev/null || true)"
  [ -n "$SAVED_PORT" ] && PORT="$SAVED_PORT"
fi
case "$PORT" in ''|*[!0-9]*) fail "Invalid port: $PORT" ;; esac
[ "$PORT" -ge 1024 ] && [ "$PORT" -le 65535 ] || fail "Port must be between 1024 and 65535."

case "$COMMAND" in
  prepare)
    [ -n "$THEME" ] || fail "prepare requires --theme <directory>."
    THEME="$(cd "$THEME" 2>/dev/null && pwd -P)" || fail "Theme directory does not exist."
    discover_codex
    validate_runtime
    "$NODE" "$SCRIPT_DIR/create-theme.mjs" --check --output "$THEME" >/dev/null
    acquire_lock
    install_runtime
    install_theme "$THEME"
    "$NODE" "$RUNTIME_INJECTOR" --check-payload --theme "$ACTIVE_THEME" >/dev/null
    trap '' INT TERM
    THEME_INSTALL_PENDING="false"
    RUNTIME_INSTALL_PENDING="false"
    trap 'exit 130' INT
    trap 'exit 143' TERM
    commit_theme_install
    commit_runtime_install
    printf 'Codex Theme Studio prepared the runtime and theme without launching Codex.\n'
    ;;
  apply)
    [ -n "$THEME" ] || fail "apply requires --theme <directory>."
    THEME="$(cd "$THEME" 2>/dev/null && pwd -P)" || fail "Theme directory does not exist."
    discover_codex
    validate_runtime
    "$NODE" "$SCRIPT_DIR/create-theme.mjs" --check --output "$THEME" >/dev/null
    acquire_lock

    if ! trusted_cdp_ready "$PORT"; then
      if codex_running; then
        if [ "$RESTART" != "true" ]; then
          if [ "$PROMPT_RESTART" = "true" ]; then
            confirm_restart_interactively >/dev/null || fail "The user canceled the Codex restart."
          else
            fail "Codex is running without the verified theme endpoint. Re-run with --restart only after explicit authorization."
          fi
        fi
        stop_codex_authorized
      fi
      if [ -n "$(port_listeners "$PORT")" ]; then PORT="$(select_port "$PORT")"; fi
      /usr/bin/open -na "$CODEX_BUNDLE" --args \
        --remote-debugging-address=127.0.0.1 \
        --remote-debugging-port="$PORT" >/dev/null 2>&1 || true
      wait_for_cdp "$PORT" || fail "Codex did not expose its loopback debugging endpoint."
    fi

    install_runtime
    install_theme "$THEME"
    "$NODE" "$RUNTIME_INJECTOR" --check-payload --theme "$ACTIVE_THEME" >/dev/null
    PREVIOUS_STATE_VERSION="$(state_field version 2>/dev/null || true)"
    APPLY_PORT="$PORT"
    APPLY_RECOVERY_PENDING="true"
    stop_recorded_watcher
    if ! "$NODE" "$RUNTIME_INJECTOR" --once --port "$PORT" --theme "$ACTIVE_THEME" --timeout-ms 20000 >/dev/null; then
      recover_previous_theme "$PORT" || true
      fail "The new payload could not be injected; the previous theme recovery was attempted."
    fi
    trap '' INT TERM
    if ! INJECTOR_PID="$(start_watcher "$PORT")"; then
      trap 'exit 130' INT
      trap 'exit 143' TERM
      recover_previous_theme "$PORT" || true
      fail "The new watcher could not start; the previous theme recovery was attempted."
    fi
    NEW_WATCHER_PID="$INJECTOR_PID"
    trap 'exit 130' INT
    trap 'exit 143' TERM
    STARTED="$(/bin/ps -p "$INJECTOR_PID" -o lstart= | /usr/bin/awk '{$1=$1; print}')"
    if [ -z "$STARTED" ]; then
      recover_previous_theme "$PORT" "$INJECTOR_PID" || true
      fail "The new watcher identity could not be recorded; the previous theme recovery was attempted."
    fi
    if ! "$NODE" "$RUNTIME_INJECTOR" --verify --port "$PORT" --theme "$ACTIVE_THEME" --timeout-ms 15000 >/dev/null; then
      recover_previous_theme "$PORT" "$INJECTOR_PID" || true
      fail "The live theme failed verification; the previous theme recovery was attempted."
    fi
    if ! write_state "$PORT" "$INJECTOR_PID" "$STARTED"; then
      recover_previous_theme "$PORT" "$INJECTOR_PID" || true
      fail "The new watcher state could not be committed; the previous theme recovery was attempted."
    fi
    trap '' INT TERM
    APPLY_RECOVERY_PENDING="false"
    THEME_INSTALL_PENDING="false"
    RUNTIME_INSTALL_PENDING="false"
    NEW_WATCHER_PID=""
    trap 'exit 130' INT
    trap 'exit 143' TERM
    commit_theme_install
    commit_runtime_install
    printf 'Codex Theme Studio applied the theme on loopback port %s.\n' "$PORT"
    ;;
  verify)
    discover_codex
    validate_runtime
    [ -x "$RUNTIME_INJECTOR" ] || fail "No installed runtime. Apply a theme first."
    [ -d "$ACTIVE_THEME" ] || fail "No active theme. Apply a theme first."
    trusted_cdp_ready "$PORT" || fail "No active Codex-owned theme endpoint on port $PORT."
    VERIFY_ARGS=(--verify --port "$PORT" --theme "$ACTIVE_THEME" --timeout-ms 20000)
    [ -n "$SCREENSHOT" ] && VERIFY_ARGS+=(--screenshot "$SCREENSHOT")
    exec "$NODE" "$RUNTIME_INJECTOR" "${VERIFY_ARGS[@]}"
    ;;
  remove)
    acquire_lock
    stop_recorded_watcher
    /bin/rm -f "$STATE_PATH"
    LIVE_REMOVE_FAILED="false"
    if cdp_ready "$PORT"; then
      if [ ! -x "$RUNTIME_INJECTOR" ] || ! (
        discover_codex
        validate_runtime
        trusted_cdp_ready "$PORT"
        "$NODE" "$RUNTIME_INJECTOR" --remove --port "$PORT" --timeout-ms 10000 >/dev/null
      ); then
        LIVE_REMOVE_FAILED="true"
      fi
    fi
    RESTART_FAILED="false"
    if [ "$RESTART_OFFICIAL" = "true" ]; then
      if (
        discover_codex
        validate_runtime
        stop_codex_authorized
        /usr/bin/open -na "$CODEX_BUNDLE"
      ); then
        LIVE_REMOVE_FAILED="false"
      else
        RESTART_FAILED="true"
      fi
    fi
    [ "$RESTART_FAILED" = "false" ] \
      || fail "The watcher and state were removed, but the authorized official-app restart failed."
    [ "$LIVE_REMOVE_FAILED" = "false" ] || fail "The watcher and state were removed, but the live renderer cleanup failed; restart Codex for the official UI."
    printf 'Codex Theme Studio removed the runtime theme.\n'
    ;;
  status)
    STATE="missing"
    [ -f "$STATE_PATH" ] && STATE="present"
    ENDPOINT="false"
    cdp_ready "$PORT" && ENDPOINT="true"
    print_status_json "$STATE" "$PORT" "$ENDPOINT"
    ;;
  help|--help|-h)
    usage
    ;;
  *)
    usage
    fail "Unknown command: $COMMAND"
    ;;
esac
