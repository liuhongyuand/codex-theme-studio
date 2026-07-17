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
CONTROLLER="$SCRIPT_DIR/codex-theme.sh"
RUNTIME_ROOT="${CODEX_THEME_RUNTIME_ROOT:-$HOME/.codex/codex-theme-studio}"
STATE_ROOT="${CODEX_THEME_STATE_ROOT:-$HOME/Library/Application Support/CodexThemeStudio}"
ACTIVE_THEME="$STATE_ROOT/theme"
RUNTIME_CONTROLLER="$RUNTIME_ROOT/scripts/codex-theme.sh"
LAUNCHER_TEMPLATE="$SKILL_ROOT/assets/launcher/launcher-main.sh"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
MARKER_VALUE="codex-theme-studio-launcher-v1"
ROOT_MARKER_NAME=".codex-theme-studio-root"
RUNTIME_MARKER_VALUE="runtime:v1"
STATE_MARKER_VALUE="state:v1"

fail() { printf 'Codex Theme Studio launcher: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage:
  codex-theme-launcher.sh install --theme <directory> [--app <path.app>] [--icon <1024px.png>]
      [--name <display name>] [--bundle-id <reverse.dns.id>] [--restart-dock]
  codex-theme-launcher.sh status --app <path.app>
  codex-theme-launcher.sh remove --app <path.app> --confirm [--restart-dock]

The launcher is a separate user-owned app. It never modifies the official Codex bundle or Dock list.
EOF
}

read_theme_field() {
  /usr/bin/plutil -extract "$2" raw -o - "$1/theme.json" 2>/dev/null
}

canonical_file() {
  local file="$1" directory basename
  directory="$(cd "$(dirname "$file")" 2>/dev/null && pwd -P)" || return 1
  basename="$(basename "$file")"
  printf '%s/%s\n' "$directory" "$basename"
}

canonical_future_path() {
  local node="$1" raw="$2" normalized current suffix="" parent
  normalized="$("$node" -e 'process.stdout.write(require("node:path").resolve(process.argv[1]))' "$raw")"
  current="$normalized"
  while [ ! -e "$current" ]; do
    suffix="/$(basename "$current")$suffix"
    parent="$(dirname "$current")"
    [ "$parent" != "$current" ] || return 1
    current="$parent"
  done
  current="$(cd "$current" && pwd -P)" || return 1
  "$node" -e 'process.stdout.write(require("node:path").resolve(process.argv[1]))' "$current$suffix"
}

validate_bundle_id() {
  local value="$1" lower
  [[ "$value" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]] \
    || fail "Invalid launcher bundle identifier: $value"
  lower="$(/usr/bin/printf '%s' "$value" | /usr/bin/tr '[:upper:]' '[:lower:]')"
  case "$lower" in com.openai|com.openai.*) fail "The launcher must not use an official OpenAI bundle identifier." ;; esac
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

guard_no_app_ancestor() {
  local path_to_check="$1" label="$2" current
  case "$path_to_check/" in
    *.[aA][pP][pP]/*) fail "$label must not be inside an application bundle: $path_to_check" ;;
  esac
  current="$(nearest_existing_directory "$path_to_check")" \
    || fail "Could not resolve the existing ancestor of $label: $path_to_check"
  while [ "$current" != "/" ]; do
    case "$(basename "$current")" in
      *.[aA][pP][pP]) fail "$label must not be inside an application bundle: $current" ;;
    esac
    current="$(dirname "$current")"
  done
}

guard_storage_root() {
  local root="$1" label="$2" canonical_home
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
  guard_no_app_ancestor "$root" "$label"
}

paths_overlap() {
  local first="$1" second="$2"
  [ "$first" = "$second" ] && return 0
  case "$first/" in "$second"/*) return 0 ;; esac
  case "$second/" in "$first"/*) return 0 ;; esac
  return 1
}

root_marker_valid() {
  local root="$1" expected="$2" marker owner mode uid
  marker="$root/$ROOT_MARKER_NAME"
  [ -d "$root" ] && [ ! -L "$root" ] || return 1
  [ -f "$marker" ] && [ ! -L "$marker" ] || return 1
  [ "$(/bin/cat "$marker" 2>/dev/null)" = "$expected" ] || return 1
  uid="$(/usr/bin/id -u)"
  owner="$(/usr/bin/stat -f '%u' "$root" 2>/dev/null)" || return 1
  [ "$owner" = "$uid" ] || return 1
  owner="$(/usr/bin/stat -f '%u' "$marker" 2>/dev/null)" || return 1
  [ "$owner" = "$uid" ] || return 1
  mode="$(/usr/bin/stat -f '%Lp' "$root" 2>/dev/null)" || return 1
  case "$mode" in ''|*[!0-7]*) return 1 ;; esac
  (( (8#$mode & 0022) == 0 )) || return 1
  mode="$(/usr/bin/stat -f '%Lp' "$marker" 2>/dev/null)" || return 1
  case "$mode" in ''|*[!0-7]*) return 1 ;; esac
  (( (8#$mode & 0022) == 0 )) || return 1
}

initialize_test_root() {
  local root="$1" expected="$2" label="$3" marker
  [ ! -e "$root" ] || [ -d "$root" ] || fail "$label is not a directory."
  [ ! -L "$root" ] || fail "$label must not be a symlink."
  if [ ! -e "$root" ]; then /bin/mkdir -m 700 "$root"; fi
  marker="$root/$ROOT_MARKER_NAME"
  [ ! -L "$marker" ] || fail "$label ownership marker must not be a symlink."
  if [ ! -e "$marker" ]; then
    [ -z "$(/usr/bin/find "$root" -mindepth 1 -maxdepth 1 -print -quit)" ] \
      || fail "$label test directory is non-empty and unowned."
    ( umask 077; set -C; /usr/bin/printf '%s\n' "$expected" > "$marker" ) \
      || fail "Could not initialize $label ownership marker."
  fi
  /bin/chmod 700 "$root"
  root_marker_valid "$root" "$expected" || fail "$label ownership marker is invalid."
}

canonical_app_path() {
  local app="$1" create_parent="${2:-false}" parent base
  base="$(basename "$app")"
  [ "${base##*.}" = "app" ] || fail "Launcher path must end in .app"
  parent="$(dirname "$app")"
  guard_no_app_ancestor "$parent" "launcher path"
  if [ ! -d "$parent" ]; then
    [ "$create_parent" = "true" ] || fail "Launcher parent directory does not exist: $parent"
    /bin/mkdir -p "$parent"
  fi
  parent="$(cd "$parent" && pwd -P)"
  guard_no_app_ancestor "$parent" "launcher path"
  printf '%s/%s\n' "$parent" "$base"
}

guard_app_target() {
  local app="$1" expected_id="${2:-}"
  [ ! -L "$app" ] || fail "Refusing to modify a symlinked app bundle: $app"
  case "$app" in "/Applications/ChatGPT.app"|"/Applications/Codex.app")
    fail "Refusing to modify the official Codex app." ;;
  esac
  if [ -e "$app" ]; then
    [ -d "$app" ] || fail "Launcher target exists but is not an app directory: $app"
    [ ! -L "$app/Contents" ] || fail "Refusing a launcher whose Contents directory is a symlink."
    verify_launcher "$app" "$expected_id" false
  fi
}

validate_icon_source() {
  local source="$1" info
  [ -f "$source" ] || fail "Launcher icon does not exist: $source"
  case "${source##*.}" in png|PNG) ;; *) fail "Launcher icon must be PNG." ;; esac
  info="$(/usr/bin/sips -g pixelWidth -g pixelHeight -g format "$source" 2>/dev/null)" || fail "Could not inspect launcher icon."
  /usr/bin/grep -Eq '^[[:space:]]*pixelWidth: 1024[[:space:]]*$' <<<"$info" \
    || fail "Launcher icon must be exactly 1024x1024 pixels."
  /usr/bin/grep -Eq '^[[:space:]]*pixelHeight: 1024[[:space:]]*$' <<<"$info" \
    || fail "Launcher icon must be exactly 1024x1024 pixels."
  /usr/bin/grep -Eiq '^[[:space:]]*format: png[[:space:]]*$' <<<"$info" \
    || fail "Launcher icon contents must be PNG."
}

build_icns() {
  local source="$1" output="$2" temporary="$3" iconset conversion_log
  iconset="$temporary/AppIcon.iconset"
  conversion_log="$temporary/iconutil.log"
  /bin/mkdir -p "$iconset"
  make_icon() { /usr/bin/sips -z "$2" "$2" "$source" --out "$iconset/$1" >/dev/null; }
  make_icon icon_16x16.png 16
  make_icon icon_16x16@2x.png 32
  make_icon icon_32x32.png 32
  make_icon icon_32x32@2x.png 64
  make_icon icon_128x128.png 128
  make_icon icon_128x128@2x.png 256
  make_icon icon_256x256.png 256
  make_icon icon_256x256@2x.png 512
  make_icon icon_512x512.png 512
  make_icon icon_512x512@2x.png 1024
  local specification file expected actual
  for specification in \
    'icon_16x16.png:16' 'icon_16x16@2x.png:32' \
    'icon_32x32.png:32' 'icon_32x32@2x.png:64' \
    'icon_128x128.png:128' 'icon_128x128@2x.png:256' \
    'icon_256x256.png:256' 'icon_256x256@2x.png:512' \
    'icon_512x512.png:512' 'icon_512x512@2x.png:1024'; do
    file="${specification%%:*}"
    expected="${specification##*:}"
    actual="$(/usr/bin/sips -g pixelWidth -g pixelHeight "$iconset/$file" 2>/dev/null)" \
      || fail "Could not inspect generated icon representation: $file"
    /usr/bin/grep -Eq "^[[:space:]]*pixelWidth: $expected[[:space:]]*$" <<<"$actual" \
      && /usr/bin/grep -Eq "^[[:space:]]*pixelHeight: $expected[[:space:]]*$" <<<"$actual" \
      || fail "Generated icon representation has the wrong dimensions: $file"
  done
  if ! /usr/bin/iconutil -c icns "$iconset" -o "$output" 2>"$conversion_log"; then
    /bin/cat "$conversion_log" >&2 || true
    fail "Apple iconutil could not build ICNS from a validated iconset. In a restricted Codex shell, re-run launcher installation with permission outside the sandbox so iconutil can reach macOS IconServices."
  fi
  local extracted="$temporary/Verified.iconset"
  if ! /usr/bin/iconutil -c iconset "$output" -o "$extracted" 2>"$conversion_log"; then
    /bin/cat "$conversion_log" >&2 || true
    fail "Generated ICNS could not be round-trip verified by Apple iconutil."
  fi
  local required
  for required in icon_16x16.png icon_16x16@2x.png icon_32x32.png icon_32x32@2x.png \
    icon_128x128.png icon_128x128@2x.png icon_256x256.png icon_256x256@2x.png \
    icon_512x512.png icon_512x512@2x.png; do
    [ -f "$extracted/$required" ] || fail "Generated ICNS is missing $required"
  done
}

verify_launcher() {
  local app="$1" expected_id="${2:-}" require_runtime="${3:-true}" plist executable icon config
  local controller theme runtime state log schema
  plist="$app/Contents/Info.plist"
  [ ! -L "$app" ] || fail "Launcher app is a symlink."
  [ -d "$app/Contents" ] && [ ! -L "$app/Contents" ] || fail "Launcher Contents must be a real directory."
  [ -d "$app/Contents/MacOS" ] && [ ! -L "$app/Contents/MacOS" ] || fail "Launcher MacOS directory is invalid."
  [ -d "$app/Contents/Resources" ] && [ ! -L "$app/Contents/Resources" ] || fail "Launcher Resources directory is invalid."
  [ -f "$app/Contents/Resources/.codex-theme-studio-launcher" ] || fail "Managed launcher marker is missing."
  [ ! -L "$app/Contents/Resources/.codex-theme-studio-launcher" ] || fail "Managed launcher marker is a symlink."
  [ "$(/bin/cat "$app/Contents/Resources/.codex-theme-studio-launcher")" = "$MARKER_VALUE" ] \
    || fail "Managed launcher marker version is unsupported."
  [ -f "$plist" ] && [ ! -L "$plist" ] || fail "Launcher Info.plist is missing or is a symlink."
  local bundle_id
  bundle_id="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$plist" 2>/dev/null)" \
    || fail "Launcher bundle identifier is missing."
  validate_bundle_id "$bundle_id"
  [ -z "$expected_id" ] || [ "$bundle_id" = "$expected_id" ] || fail "Launcher bundle identifier changed unexpectedly."
  executable="$(/usr/bin/plutil -extract CFBundleExecutable raw -o - "$plist" 2>/dev/null)" \
    || fail "Launcher executable identity is missing."
  [ "$executable" = "codex-theme-launcher" ] || fail "Launcher executable identity is unexpected."
  [ -x "$app/Contents/MacOS/$executable" ] && [ ! -L "$app/Contents/MacOS/$executable" ] \
    || fail "Launcher executable is missing, symlinked, or not executable."
  icon="$(/usr/bin/plutil -extract CFBundleIconFile raw -o - "$plist" 2>/dev/null)" \
    || fail "Launcher icon key is missing."
  [ "$icon" = "ThemeIcon.icns" ] && [ -f "$app/Contents/Resources/$icon" ] \
    && [ ! -L "$app/Contents/Resources/$icon" ] || fail "Launcher ICNS is missing or symlinked."
  if /usr/bin/plutil -extract CFBundleIconName raw -o - "$plist" >/dev/null 2>&1; then
    fail "CFBundleIconName would override the managed ICNS."
  fi
  /usr/bin/codesign --verify --deep --strict "$app" >/dev/null 2>&1 || fail "Launcher code-signature verification failed."
  config="$app/Contents/Resources/LauncherConfig.plist"
  [ -f "$config" ] && [ ! -L "$config" ] || fail "Launcher configuration is missing or symlinked."
  schema="$(/usr/bin/plutil -extract SchemaVersion raw -o - "$config" 2>/dev/null)" \
    || fail "Launcher configuration schema is missing."
  [ "$schema" = "1" ] || fail "Launcher configuration schema is unsupported."
  controller="$(/usr/bin/plutil -extract Controller raw -o - "$config" 2>/dev/null)" || fail "Launcher controller path is missing."
  theme="$(/usr/bin/plutil -extract Theme raw -o - "$config" 2>/dev/null)" || fail "Launcher theme path is missing."
  runtime="$(/usr/bin/plutil -extract RuntimeRoot raw -o - "$config" 2>/dev/null)" || fail "Launcher runtime root is missing."
  state="$(/usr/bin/plutil -extract StateRoot raw -o - "$config" 2>/dev/null)" || fail "Launcher state root is missing."
  log="$(/usr/bin/plutil -extract LogPath raw -o - "$config" 2>/dev/null)" || fail "Launcher log path is missing."
  guard_storage_root "$runtime" "configured runtime root"
  guard_storage_root "$state" "configured state root"
  paths_overlap "$runtime" "$state" \
    && fail "Configured runtime and state roots must be distinct and non-nested."
  [ "$controller" = "$runtime/scripts/codex-theme.sh" ] \
    || fail "Launcher controller does not belong to the configured runtime root."
  [ "$theme" = "$state/theme" ] || fail "Launcher theme does not belong to the configured state root."
  [ "$log" = "$state/launcher.log" ] || fail "Launcher log does not belong to the configured state root."
  if [ "$require_runtime" = "true" ]; then
    root_marker_valid "$runtime" "$RUNTIME_MARKER_VALUE" || fail "Installed runtime root ownership marker is invalid."
    root_marker_valid "$state" "$STATE_MARKER_VALUE" || fail "Installed state root ownership marker is invalid."
    [ -x "$controller" ] || fail "Installed runtime controller is missing."
    [ -d "$theme" ] || fail "Installed active theme is missing."
  fi
}

restart_dock_if_requested() {
  [ "$RESTART_DOCK" = "true" ] || return 0
  /usr/bin/killall Dock >/dev/null 2>&1 \
    || printf 'Codex Theme Studio launcher: Dock could not be restarted; the verified app remains installed and its cached icon may persist.\n' >&2
}

COMMAND="${1:-}"
[ -n "$COMMAND" ] || { usage; exit 1; }
shift || true

THEME=""
APP=""
ICON=""
APP_NAME=""
BUNDLE_ID=""
RESTART_DOCK="false"
CONFIRM="false"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --theme) require_value "$@"; THEME="$2"; shift 2 ;;
    --app) require_value "$@"; APP="$2"; shift 2 ;;
    --icon) require_value "$@"; ICON="$2"; shift 2 ;;
    --name) require_value "$@"; APP_NAME="$2"; shift 2 ;;
    --bundle-id) require_value "$@"; BUNDLE_ID="$2"; shift 2 ;;
    --restart-dock) RESTART_DOCK="true"; shift ;;
    --confirm) CONFIRM="true"; shift ;;
    --help|-h) usage; exit 0 ;;
    *) fail "Unknown argument: $1" ;;
  esac
done

[ "$(/usr/bin/uname -s)" = "Darwin" ] || fail "This launcher manager requires macOS."
[ -x "$LSREGISTER" ] || fail "LaunchServices registrar is unavailable."
[ -x "$LAUNCHER_TEMPLATE" ] || fail "Launcher executable template is unavailable."

case "$COMMAND" in
  install)
    [ -n "$THEME" ] || fail "install requires --theme <directory>."
    THEME="$(cd "$THEME" 2>/dev/null && pwd -P)" || fail "Theme directory does not exist."
    VALIDATOR_NODE="${NODE:-$(command -v node || true)}"
    [ -x "$VALIDATOR_NODE" ] || fail "Node.js is required to validate launcher theme data."
    "$VALIDATOR_NODE" "$SCRIPT_DIR/create-theme.mjs" --check --output "$THEME" >/dev/null \
      || fail "Theme data failed strict validation."
    APP_NAME="${APP_NAME:-$(read_theme_field "$THEME" launcher.name || true)}"
    [ -n "$APP_NAME" ] || APP_NAME="$(read_theme_field "$THEME" name)"
    "$VALIDATOR_NODE" -e 'if (/[\u0000-\u001f\u007f]/u.test(process.argv[1])) process.exit(1)' "$APP_NAME" \
      || fail "Launcher name must not contain control characters."
    APP_NAME="$("$VALIDATOR_NODE" -e 'process.stdout.write(process.argv[1].trim())' "$APP_NAME")"
    [ -n "$APP_NAME" ] && [ "${#APP_NAME}" -le 80 ] || fail "Launcher name must contain 1 to 80 characters."
    BUNDLE_ID="${BUNDLE_ID:-$(read_theme_field "$THEME" launcher.bundleIdentifier || true)}"
    validate_bundle_id "$BUNDLE_ID"
    if [ -z "$ICON" ]; then
      ICON_BASENAME="$(read_theme_field "$THEME" launcher.icon || true)"
      [ -n "$ICON_BASENAME" ] && [ "$ICON_BASENAME" != "null" ] || fail "Theme has no launcher icon; regenerate it with --icon."
      ICON="$THEME/$ICON_BASENAME"
    fi
    ICON="$(canonical_file "$ICON")" || fail "Launcher icon path is invalid."
    validate_icon_source "$ICON"
    if [ -z "$APP" ]; then
      SAFE_NAME="$(/usr/bin/printf '%s' "$APP_NAME" | /usr/bin/sed 's#[/:]#-#g; s#^[. ]*##; s#[. ]*$##')"
      [ -n "$SAFE_NAME" ] || fail "Launcher name cannot form a safe app filename."
      APP="$HOME/Applications/$SAFE_NAME.app"
    fi
    RUNTIME_ROOT="$(canonical_future_path "$VALIDATOR_NODE" "$RUNTIME_ROOT")" \
      || fail "Could not canonicalize runtime root: $RUNTIME_ROOT"
    STATE_ROOT="$(canonical_future_path "$VALIDATOR_NODE" "$STATE_ROOT")" \
      || fail "Could not canonicalize state root: $STATE_ROOT"
    ACTIVE_THEME="$STATE_ROOT/theme"
    RUNTIME_CONTROLLER="$RUNTIME_ROOT/scripts/codex-theme.sh"
    FUTURE_APP="$(canonical_future_path "$VALIDATOR_NODE" "$APP")" \
      || fail "Could not canonicalize launcher path: $APP"
    guard_storage_root "$RUNTIME_ROOT" "runtime root"
    guard_storage_root "$STATE_ROOT" "state root"
    paths_overlap "$RUNTIME_ROOT" "$STATE_ROOT" \
      && fail "Runtime root and state root must be distinct, non-nested directories."
    for BOUNDARY in "$RUNTIME_ROOT" "$STATE_ROOT"; do
      paths_overlap "$FUTURE_APP" "$BOUNDARY" \
        && fail "Launcher app and managed storage must not overlap: $FUTURE_APP"
      paths_overlap "$THEME" "$BOUNDARY" \
        && fail "Theme source must not overlap managed storage: $THEME"
    done
    paths_overlap "$THEME" "$FUTURE_APP" \
      && fail "Theme source and launcher app must not overlap."
    if [ "${CODEX_THEME_LAUNCHER_TEST_MODE:-0}" = "1" ]; then
      [ "$RESTART_DOCK" = "false" ] || fail "Launcher test mode cannot restart Dock."
      [ -n "${CODEX_THEME_LAUNCHER_TEST_ROOT:-}" ] \
        || fail "Launcher test mode requires CODEX_THEME_LAUNCHER_TEST_ROOT."
      USER_TEMP_ROOT="$(/usr/bin/getconf DARWIN_USER_TEMP_DIR 2>/dev/null || true)"
      [ -n "$USER_TEMP_ROOT" ] && [ -d "$USER_TEMP_ROOT" ] || fail "Could not resolve the macOS user temp directory."
      USER_TEMP_ROOT="$(cd "$USER_TEMP_ROOT" && pwd -P)"
      TEST_ROOT="$(canonical_future_path "$VALIDATOR_NODE" "$CODEX_THEME_LAUNCHER_TEST_ROOT")" \
        || fail "Could not canonicalize launcher test root."
      case "$TEST_ROOT" in "$USER_TEMP_ROOT"/codex-theme-studio-test.*) ;; *)
        fail "Launcher test root must be a dedicated directory beneath the macOS user temp directory." ;;
      esac
      [ -d "$TEST_ROOT" ] && [ ! -L "$TEST_ROOT" ] || fail "Launcher test root must already be a real directory."
      [ "$(/usr/bin/stat -f '%u' "$TEST_ROOT")" = "$(/usr/bin/id -u)" ] \
        || fail "Launcher test root must belong to the current user."
      TEST_MODE_PERMISSIONS="$(/usr/bin/stat -f '%Lp' "$TEST_ROOT")"
      (( (8#$TEST_MODE_PERMISSIONS & 0022) == 0 )) || fail "Launcher test root must not be group/world writable."
      for TEST_PATH in "$FUTURE_APP" "$RUNTIME_ROOT" "$STATE_ROOT"; do
        TEST_PATH="$(canonical_future_path "$VALIDATOR_NODE" "$TEST_PATH")" \
          || fail "Could not resolve launcher test path: $TEST_PATH"
        case "$TEST_PATH" in "$TEST_ROOT"/*) ;; *) fail "Launcher test mode is restricted to the temporary directory." ;; esac
      done
    fi
    APP="$(canonical_app_path "$APP" true)"
    [ "$APP" = "$FUTURE_APP" ] || fail "Launcher path changed while its parent was created."
    guard_app_target "$APP" "$BUNDLE_ID"

    APP_PARENT="$(dirname "$APP")"
    TEMPORARY="$(/usr/bin/mktemp -d "$APP_PARENT/.codex-theme-launcher.XXXXXX")"
    BACKUP="$TEMPORARY/previous-contents"
    STAGED="$TEMPORARY/staged.app"
    CREATED="false"
    REPLACED="false"
    PRESERVE_BACKUP="false"
    cleanup() {
      local status=$?
      if [ "$status" -ne 0 ]; then
        if [ "$REPLACED" = "true" ] && [ -d "$BACKUP" ]; then
          if { [ ! -e "$APP/Contents" ] && [ ! -L "$APP/Contents" ]; } || /bin/rm -rf "$APP/Contents"; then
            if /bin/mv "$BACKUP" "$APP/Contents"; then
              if ( verify_launcher "$APP" "" false ); then
                REPLACED="false"
              else
                PRESERVE_BACKUP="true"
                printf 'Codex Theme Studio launcher: previous contents were restored but failed verification at %s\n' "$APP" >&2
              fi
            else
              PRESERVE_BACKUP="true"
              printf 'Codex Theme Studio launcher: rollback needs manual recovery; preserved data at %s\n' "$TEMPORARY" >&2
            fi
          else
            PRESERVE_BACKUP="true"
            printf 'Codex Theme Studio launcher: could not clear failed contents; preserved rollback data at %s\n' "$TEMPORARY" >&2
          fi
        elif [ "$CREATED" = "true" ] && [ -d "$APP" ]; then
          if ( verify_launcher "$APP" "$BUNDLE_ID" false ); then
            /bin/rm -rf "$APP"
          else
            PRESERVE_BACKUP="true"
            printf 'Codex Theme Studio launcher: refused to remove an unverifiable partial app: %s\n' "$APP" >&2
          fi
        fi
      fi
      [ "$PRESERVE_BACKUP" = "true" ] || /bin/rm -rf "$TEMPORARY"
      exit "$status"
    }
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    /bin/mkdir -p "$STAGED/Contents/MacOS" "$STAGED/Contents/Resources"
    /usr/bin/install -m 755 "$LAUNCHER_TEMPLATE" "$STAGED/Contents/MacOS/codex-theme-launcher"
    /usr/bin/printf '%s' "$MARKER_VALUE" > "$STAGED/Contents/Resources/.codex-theme-studio-launcher"
    build_icns "$ICON" "$STAGED/Contents/Resources/ThemeIcon.icns" "$TEMPORARY"

    PLIST="$STAGED/Contents/Info.plist"
    /usr/bin/plutil -create xml1 "$PLIST"
    /usr/bin/plutil -insert CFBundleDisplayName -string "$APP_NAME" "$PLIST"
    /usr/bin/plutil -insert CFBundleName -string "$APP_NAME" "$PLIST"
    /usr/bin/plutil -insert CFBundleIdentifier -string "$BUNDLE_ID" "$PLIST"
    /usr/bin/plutil -insert CFBundleExecutable -string "codex-theme-launcher" "$PLIST"
    /usr/bin/plutil -insert CFBundlePackageType -string "APPL" "$PLIST"
    /usr/bin/plutil -insert CFBundleVersion -string "1" "$PLIST"
    /usr/bin/plutil -insert CFBundleShortVersionString -string "1.0" "$PLIST"
    /usr/bin/plutil -insert CFBundleIconFile -string "ThemeIcon.icns" "$PLIST"
    /usr/bin/plutil -insert LSUIElement -bool YES "$PLIST"
    /usr/bin/plutil -insert NSHighResolutionCapable -bool YES "$PLIST"

    CONFIG="$STAGED/Contents/Resources/LauncherConfig.plist"
    /usr/bin/plutil -create xml1 "$CONFIG"
    /usr/bin/plutil -insert SchemaVersion -integer 1 "$CONFIG"
    /usr/bin/plutil -insert Controller -string "$RUNTIME_CONTROLLER" "$CONFIG"
    /usr/bin/plutil -insert Theme -string "$ACTIVE_THEME" "$CONFIG"
    /usr/bin/plutil -insert RuntimeRoot -string "$RUNTIME_ROOT" "$CONFIG"
    /usr/bin/plutil -insert StateRoot -string "$STATE_ROOT" "$CONFIG"
    /usr/bin/plutil -insert LogPath -string "$STATE_ROOT/launcher.log" "$CONFIG"

    /usr/bin/codesign --force --deep --sign - "$STAGED" >/dev/null
    verify_launcher "$STAGED" "$BUNDLE_ID" false
    if [ -d "$APP" ]; then
      [ -d "$APP/Contents" ] && [ ! -L "$APP/Contents" ] \
        || fail "Launcher Contents changed after preflight verification."
      REPLACED="true"
      /bin/mv "$APP/Contents" "$BACKUP"
      /bin/mv "$STAGED/Contents" "$APP/Contents"
    else
      CREATED="true"
      /bin/mv "$STAGED" "$APP"
    fi

    if [ "${CODEX_THEME_LAUNCHER_TEST_MODE:-0}" = "1" ]; then
      initialize_test_root "$RUNTIME_ROOT" "$RUNTIME_MARKER_VALUE" "runtime root"
      initialize_test_root "$STATE_ROOT" "$STATE_MARKER_VALUE" "state root"
      /bin/mkdir -p "$RUNTIME_ROOT/scripts" "$RUNTIME_ROOT/assets/runtime" "$ACTIVE_THEME"
      /usr/bin/install -m 755 "$CONTROLLER" "$RUNTIME_CONTROLLER"
      /usr/bin/install -m 700 "$SCRIPT_DIR/create-theme.mjs" "$RUNTIME_ROOT/scripts/create-theme.mjs"
      /usr/bin/install -m 700 "$SCRIPT_DIR/injector.mjs" "$RUNTIME_ROOT/scripts/injector.mjs"
      /usr/bin/install -m 600 "$SCRIPT_DIR/theme-schema.mjs" "$RUNTIME_ROOT/scripts/theme-schema.mjs"
      /usr/bin/rsync -a --delete "$SKILL_ROOT/assets/runtime/" "$RUNTIME_ROOT/assets/runtime/"
      /usr/bin/rsync -a --delete "$THEME/" "$ACTIVE_THEME/"
    else
      "$CONTROLLER" prepare --theme "$THEME" >/dev/null
    fi
    [ -x "$RUNTIME_CONTROLLER" ] || fail "Stable runtime controller was not installed."
    /usr/bin/touch "$APP"
    verify_launcher "$APP" "$BUNDLE_ID"
    if [ "${CODEX_THEME_SKIP_LAUNCHSERVICES:-0}" != "1" ]; then "$LSREGISTER" -f "$APP" >/dev/null; fi
    restart_dock_if_requested
    CREATED="false"
    REPLACED="false"
    printf 'Installed managed Codex theme launcher: %s\n' "$APP"
    ;;
  status)
    [ -n "$APP" ] || fail "status requires --app <path.app>."
    APP="$(canonical_app_path "$APP" false)"
    guard_app_target "$APP"
    verify_launcher "$APP"
    printf 'PASS: managed launcher, executable, icon, config, and signature are valid: %s\n' "$APP"
    ;;
  remove)
    [ -n "$APP" ] || fail "remove requires --app <path.app>."
    [ "$CONFIRM" = "true" ] || fail "Remove the launcher from Dock first, then re-run with --confirm."
    APP="$(canonical_app_path "$APP" false)"
    guard_app_target "$APP"
    verify_launcher "$APP" "" false
    if [ "${CODEX_THEME_SKIP_LAUNCHSERVICES:-0}" != "1" ]; then "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true; fi
    /bin/rm -rf "$APP"
    restart_dock_if_requested
    printf 'Removed managed launcher. The official Codex app and generated theme were not changed.\n'
    ;;
  help|--help|-h) usage ;;
  *) usage; fail "Unknown command: $COMMAND" ;;
esac
