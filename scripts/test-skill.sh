#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
NODE_BIN="${NODE:-$(command -v node || true)}"
[ -x "$NODE_BIN" ] || { printf 'Node.js is required for tests.\n' >&2; exit 1; }
[ "$(/usr/bin/uname -s)" = "Darwin" ] \
  || { printf 'Codex Theme Studio tests require macOS ImageIO and launcher tools.\n' >&2; exit 1; }

USER_TEMP_ROOT="$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)"
[ -d "$USER_TEMP_ROOT" ] || { printf 'Could not resolve the macOS user temp directory.\n' >&2; exit 1; }
TEMPORARY="$(/usr/bin/mktemp -d "$USER_TEMP_ROOT/codex-theme-studio-test.XXXXXX")"
TEMPORARY="$(cd "$TEMPORARY" && pwd -P)"
CHILD_PID=""
cleanup() {
  local status=$?
  case "$CHILD_PID" in
    ''|*[!0-9]*) ;;
    *) /bin/kill -TERM "$CHILD_PID" 2>/dev/null || true; wait "$CHILD_PID" 2>/dev/null || true ;;
  esac
  /bin/rm -rf "$TEMPORARY"
  exit "$status"
}
trap cleanup EXIT

expect_failure() {
  if "$@" >/dev/null 2>&1; then
    printf 'Expected command to fail: %q ' "$@" >&2
    printf '\n' >&2
    exit 1
  fi
}

while IFS= read -r file; do /bin/bash -n "$file"; done < <(
  /usr/bin/find "$ROOT/scripts" "$ROOT/assets" -type f -name '*.sh' -print
)
while IFS= read -r file; do "$NODE_BIN" --check "$file" >/dev/null; done < <(
  /usr/bin/find "$ROOT/scripts" "$ROOT/assets" -type f \( -name '*.mjs' -o -name '*.js' \) -print
)

"$NODE_BIN" -e '
  const fs = require("node:fs");
  const css = fs.readFileSync(process.argv[1], "utf8");
  const renderer = fs.readFileSync(process.argv[2], "utf8");
  const injector = fs.readFileSync(process.argv[3], "utf8");
  const rule = (selector) => {
    const start = css.indexOf(selector);
    if (start < 0) process.exit(1);
    return css.slice(start, css.indexOf("}", start) + 1);
  };
  const required = [
    ".sticky.bottom-0:has(.composer-surface-chrome)",
    "[class~=\"bg-gradient-to-t\"]",
    "[class~=\"-bottom-1\"]",
    "cts-composer-breathe",
    "main.main-surface:has([role=\"tablist\"]) > header.app-header-tint",
    "main.main-surface.cts-home-shell .app-shell-main-content-top-fade",
    "--cts-header-opacity",
  ];
  if (required.some((token) => !css.includes(token))) process.exit(1);
  if (/sticky\.bottom-0:has\(\.composer-surface-chrome\)[^{]*\{[^}]*clip-path/s.test(css)) process.exit(1);
  const main = rule("main.main-surface {");
  if (!main.includes("border: 0 !important") || !main.includes("box-shadow: none !important")) process.exit(1);
  const header = rule("main.main-surface > header.app-header-tint");
  if (!header.includes("border-bottom: 0 !important") || !header.includes("box-shadow: none !important")) process.exit(1);
  const tab = rule(required[4]);
  if (!tab.includes("backdrop-filter: none !important")) process.exit(1);
  const homeFade = rule(required[5]);
  if (!homeFade.includes("opacity: 0 !important") || !homeFade.includes("background: none !important")) process.exit(1);
  for (const hook of [
    `data-app-shell-focus-area="right-panel"`,
    `data-app-shell-focus-area="bottom-panel"`,
    `data-pip-obstacle="thread-summary-panel"`,
    `data-codex-terminal="true"`,
    `data-codex-xterm="true"`,
    `diffs-container`,
    `file-tree-container`,
  ]) {
    if (!css.includes(hook)) process.exit(1);
  }
  const auxRootSelector = `html.codex-theme-studio :is(
  aside[data-app-shell-focus-area="right-panel"],
  [data-app-shell-focus-area="bottom-panel"]
) {`;
  const auxRoot = rule(auxRootSelector);
  if (!auxRoot.includes("--vscode-terminal-background: transparent !important")) process.exit(1);
  if (auxRoot.includes("backdrop-filter:")) process.exit(1);
  const auxGlass = rule(`${auxRootSelector.slice(0, -2)}::before {`);
  if (!auxGlass.includes("backdrop-filter: blur(")) process.exit(1);
  if (!css.includes(`[data-pip-obstacle="thread-summary-panel"]`) ||
      !css.includes(`header[class~="bg-token-dropdown-background"]`)) process.exit(1);
  for (const hook of [
    `codex-theme-studio-panel-style`,
    `shadowInlineSnapshots`,
    `shadowHosts`,
    `data-codex-theme-studio-inline-background`,
    `SHADOW_HOST_SELECTOR`,
    `ensureShadowPanelStyles`,
    `pruneShadowState`,
    `restoreShadowBaseBackgrounds`,
    `pre[data-file], code[data-code]`,
    `[data-gutter]`,
    `--diffs-bg: transparent !important`,
    `--trees-bg-override: transparent !important`,
    `--color-token-main-surface-primary: transparent !important`,
    `[data-file-tree-virtualized-list="true"]`,
    `node.style.setProperty("background-color", "transparent", "important")`,
  ]) {
    if (!renderer.includes(hook)) process.exit(1);
  }
  if (renderer.includes("attachShadow") ||
      /button\[role=["\x27]treeitem/.test(renderer) ||
      /\.cm-(?:line|activeLine)|xterm-screen\s+canvas/.test(css + renderer)) process.exit(1);
  if (renderer.includes(`document.querySelectorAll("diffs-container, file-tree-container")`)) process.exit(1);
  for (const hook of [
    `auxPanelsSafe`, `auxiliaryPanels`, `ordinaryRows`, `focusedRows`, `stickyOverlay`, `stickyStateRows`,
    `summaryGlassReport`, `summary`, `headersSafe`, `requiredGroupSafe`, `stateGroupSafe`, `visibleCount`,
    `data-item-context-hover`, `semanticPaint`,
    `data-codex-theme-studio-inline-background`,
  ]) {
    if (!injector.includes(hook)) process.exit(1);
  }
  if (/transition:[^;]*(?:background|box-shadow|border-color)/.test(css)) process.exit(1);
  if (/\n\.cts-home\b/.test(css)) process.exit(1);
  const breatheStart = css.indexOf("@keyframes cts-composer-breathe");
  const breatheEnd = css.indexOf("\n}\n", breatheStart);
  const breathe = css.slice(breatheStart, breatheEnd);
  if (!breathe.includes("opacity:") || /box-shadow|background|width|height/.test(breathe)) process.exit(1);
' "$ROOT/assets/runtime/theme.css" "$ROOT/assets/runtime/renderer-inject.js" "$ROOT/scripts/injector.mjs"

for reference in theme-schema.md runtime-safety.md visual-debugging.md macos-launcher.md; do
  [ -f "$ROOT/references/$reference" ] || { printf 'Missing reference: %s\n' "$reference" >&2; exit 1; }
done
[ -x "$ROOT/scripts/codex-theme-launcher.sh" ] || { printf 'Launcher manager is not executable.\n' >&2; exit 1; }
[ -x "$ROOT/assets/launcher/launcher-main.sh" ] || { printf 'Launcher template is not executable.\n' >&2; exit 1; }

CODEX_THEME_RUNTIME_ROOT="$TEMPORARY/help-runtime" \
CODEX_THEME_STATE_ROOT="$TEMPORARY/help-state" \
  /bin/bash "$SCRIPT_DIR/codex-theme.sh" --help >/dev/null
STATUS_OUTPUT="$(CODEX_THEME_RUNTIME_ROOT="$TEMPORARY/status-runtime" \
  CODEX_THEME_STATE_ROOT="$TEMPORARY/status-state" \
  /bin/bash "$SCRIPT_DIR/codex-theme.sh" status)"
"$NODE_BIN" -e '
  const status = JSON.parse(process.argv[1]);
  if (status.version !== "1.3.1" || status.state !== "missing" || typeof status.endpoint !== "boolean") process.exit(1);
' "$STATUS_OUTPUT"
QUOTED_RUNTIME="$TEMPORARY/runtime-\"quoted"
QUOTED_STATUS="$(CODEX_THEME_RUNTIME_ROOT="$QUOTED_RUNTIME" \
  CODEX_THEME_STATE_ROOT="$TEMPORARY/state-\"quoted" \
  /bin/bash "$SCRIPT_DIR/codex-theme.sh" status)"
"$NODE_BIN" -e '
  const status = JSON.parse(process.argv[1]);
  if (status.runtime !== process.argv[2]) process.exit(1);
' "$QUOTED_STATUS" "$QUOTED_RUNTIME"
expect_failure /bin/bash "$SCRIPT_DIR/codex-theme.sh" verify --port
expect_failure /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" status --app

TEST_PORT=65431
while [ -n "$(/usr/sbin/lsof -nP -iTCP:"$TEST_PORT" -sTCP:LISTEN -t 2>/dev/null || true)" ]; do
  TEST_PORT=$((TEST_PORT - 1))
done
OWNED_STATE="$TEMPORARY/owned state"
CODEX_THEME_RUNTIME_ROOT="$TEMPORARY/owned runtime" CODEX_THEME_STATE_ROOT="$OWNED_STATE" \
  /bin/bash "$SCRIPT_DIR/codex-theme.sh" remove --port "$TEST_PORT" >/dev/null
[ "$(/bin/cat "$OWNED_STATE/.codex-theme-studio-root")" = "state:v1" ]
[ "$(/usr/bin/stat -f '%Lp' "$OWNED_STATE")" = "700" ]

UNMARKED_STATE="$TEMPORARY/unmarked state"
/bin/mkdir "$UNMARKED_STATE"
/usr/bin/printf 'preserve-me\n' > "$UNMARKED_STATE/canary"
CANARY_HASH="$(/usr/bin/shasum -a 256 "$UNMARKED_STATE/canary")"
CANARY_MODE="$(/usr/bin/stat -f '%Lp' "$UNMARKED_STATE")"
expect_failure /usr/bin/env CODEX_THEME_RUNTIME_ROOT="$TEMPORARY/unmarked runtime" \
  CODEX_THEME_STATE_ROOT="$UNMARKED_STATE" /bin/bash "$SCRIPT_DIR/codex-theme.sh" remove --port "$TEST_PORT"
[ "$(/usr/bin/shasum -a 256 "$UNMARKED_STATE/canary")" = "$CANARY_HASH" ]
[ "$(/usr/bin/stat -f '%Lp' "$UNMARKED_STATE")" = "$CANARY_MODE" ]
expect_failure /usr/bin/env CODEX_THEME_RUNTIME_ROOT="$HOME/Documents" \
  CODEX_THEME_STATE_ROOT="$TEMPORARY/danger-state" /bin/bash "$SCRIPT_DIR/codex-theme.sh" status
expect_failure /usr/bin/env CODEX_THEME_RUNTIME_ROOT="$TEMPORARY/overlap" \
  CODEX_THEME_STATE_ROOT="$TEMPORARY/overlap/state" /bin/bash "$SCRIPT_DIR/codex-theme.sh" status

/bin/sleep 30 &
CHILD_PID="$!"
MISMATCH_STARTED="$(/bin/ps -p "$CHILD_PID" -o lstart= | /usr/bin/awk '{$1=$1; print}')"
"$NODE_BIN" -e '
  const fs = require("node:fs");
  const [file, pid, started] = process.argv.slice(1);
  fs.writeFileSync(file, JSON.stringify({
    schemaVersion: 1, version: "1.3.1", port: 65431, injectorPid: Number(pid),
    injectorStartedAt: started, injectorPath: "/not/the/managed/injector.mjs",
  }));
' "$OWNED_STATE/state.json" "$CHILD_PID" "$MISMATCH_STARTED"
expect_failure /usr/bin/env CODEX_THEME_RUNTIME_ROOT="$TEMPORARY/owned runtime" \
  CODEX_THEME_STATE_ROOT="$OWNED_STATE" /bin/bash "$SCRIPT_DIR/codex-theme.sh" remove --port "$TEST_PORT"
[ -f "$OWNED_STATE/state.json" ]
/bin/kill -0 "$CHILD_PID"
/bin/kill -TERM "$CHILD_PID"
wait "$CHILD_PID" 2>/dev/null || true
CHILD_PID=""

"$NODE_BIN" -e '
  const fs = require("node:fs");
  const png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL1WQAAAABJRU5ErkJggg==";
  fs.writeFileSync(process.argv[1], Buffer.from(png, "base64"));
' "$TEMPORARY/input.png"
/usr/bin/sips -z 1024 1024 "$TEMPORARY/input.png" --out "$TEMPORARY/icon-1024.png" >/dev/null

THEME_DIR="$TEMPORARY/theme with spaces"
create_theme() {
  "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" \
    --image "$TEMPORARY/input.png" \
    --output "$THEME_DIR" \
    --icon "$1" \
    --name "Portable Test Theme" \
    --launcher-name "便携主题 Launcher" \
    --launcher-bundle-id "local.codex-theme-studio.portable-test" \
    --sidebar-opacity 0.51 \
    --main-opacity 0.29 \
    --header-opacity 0.31 \
    --blur 5 \
    --motion playful \
    --background-position "35% center" >/dev/null
}

create_theme "$TEMPORARY/icon-1024.png"
"$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --check --output "$THEME_DIR" >/dev/null
PAYLOAD_JSON="$("$NODE_BIN" "$SCRIPT_DIR/injector.mjs" --check-payload --theme "$THEME_DIR")"
"$NODE_BIN" -e '
  const payload = JSON.parse(process.argv[1]);
  if (!payload.pass || payload.version !== "1.3.1" || !/^[a-f0-9]{64}$/.test(payload.themeFingerprint)) process.exit(1);
' "$PAYLOAD_JSON"

FINGERPRINT_VARIANT="$TEMPORARY/fingerprint-variant"
/usr/bin/rsync -a "$THEME_DIR/" "$FINGERPRINT_VARIANT/"
"$NODE_BIN" -e '
  const fs = require("node:fs");
  const file = process.argv[1];
  const value = JSON.parse(fs.readFileSync(file, "utf8"));
  value.colors.accent = "#123456";
  fs.writeFileSync(file, JSON.stringify(value));
' "$FINGERPRINT_VARIANT/theme.json"
VARIANT_PAYLOAD="$("$NODE_BIN" "$SCRIPT_DIR/injector.mjs" --check-payload --theme "$FINGERPRINT_VARIANT")"
"$NODE_BIN" -e '
  const base = JSON.parse(process.argv[1]);
  const variant = JSON.parse(process.argv[2]);
  if (base.themeId !== variant.themeId || base.themeFingerprint === variant.themeFingerprint) process.exit(1);
' "$PAYLOAD_JSON" "$VARIANT_PAYLOAD"

"$NODE_BIN" -e '
  const fs = require("node:fs");
  const path = require("node:path");
  const dir = process.argv[1];
  const theme = JSON.parse(fs.readFileSync(path.join(dir, "theme.json"), "utf8"));
  if (theme.schemaVersion !== 1 || theme.effects.sharedBackground !== true) process.exit(1);
  if (theme.effects.motion !== "playful" || theme.effects.blur !== 5 || theme.effects.headerOpacity !== 0.31) process.exit(1);
  if (theme.launcher.name !== "便携主题 Launcher" || theme.launcher.bundleIdentifier !== "local.codex-theme-studio.portable-test") process.exit(1);
  if (theme.launcher.icon !== "icon.png" || !fs.existsSync(path.join(dir, theme.launcher.icon))) process.exit(1);
  if (theme.image.includes("/") || !fs.existsSync(path.join(dir, theme.image))) process.exit(1);
' "$THEME_DIR"

expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --unknown value --output "$TEMPORARY/nope"
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --image "$TEMPORARY/input.png" --output "$TEMPORARY/nope" \
  --launcher-bundle-id com.openai.codex
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --image "$TEMPORARY/input.png" --output "$TEMPORARY/nope" \
  --launcher-bundle-id Com.OpenAI.codex
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --image "$TEMPORARY/input.png" --output "$TEMPORARY/nope" \
  --launcher-bundle-id com.openai
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --image "$TEMPORARY/input.png" --output "$TEMPORARY/nope" \
  --icon "$TEMPORARY/input.png"
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --check --output "$THEME_DIR" --name ignored
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --image "$TEMPORARY/input.png" --output "$TEMPORARY/nope" \
  --name $'invalid\nname'
LONG_NAME="$(/usr/bin/printf 'x%.0s' {1..81})"
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --image "$TEMPORARY/input.png" --output "$TEMPORARY/nope" \
  --name "$LONG_NAME"

GENERATOR_APP="$TEMPORARY/GeneratorTarget.app"
/bin/mkdir -p "$GENERATOR_APP/Contents/Resources"
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --image "$TEMPORARY/input.png" \
  --output "$GENERATOR_APP/Contents/Resources/generated-theme"
[ ! -e "$GENERATOR_APP/Contents/Resources/generated-theme" ] \
  || { printf 'Theme generator wrote inside an app bundle.\n' >&2; exit 1; }
/bin/ln -s "$GENERATOR_APP/Contents/Resources" "$TEMPORARY/generator-escape"
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --image "$TEMPORARY/input.png" \
  --output "$TEMPORARY/generator-escape/generated-theme"

/usr/bin/printf '\211PNG\r\n\032\n' > "$TEMPORARY/truncated.png"
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --image "$TEMPORARY/truncated.png" --output "$TEMPORARY/nope"

INVALID="$TEMPORARY/invalid"
/usr/bin/rsync -a "$THEME_DIR/" "$INVALID/"
"$NODE_BIN" -e '
  const fs = require("node:fs");
  const file = process.argv[1];
  const value = JSON.parse(fs.readFileSync(file, "utf8"));
  value.id = 42;
  fs.writeFileSync(file, JSON.stringify(value));
' "$INVALID/theme.json"
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --check --output "$INVALID"

/usr/bin/rsync -a --delete "$THEME_DIR/" "$INVALID/"
"$NODE_BIN" -e '
  const fs = require("node:fs");
  const file = process.argv[1];
  const value = JSON.parse(fs.readFileSync(file, "utf8"));
  value.image = "unsafe\n.png";
  fs.writeFileSync(file, JSON.stringify(value));
' "$INVALID/theme.json"
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --check --output "$INVALID"

expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --image "$TEMPORARY/input.png" --output "$TEMPORARY/nope" \
  --background-position "left right"

/usr/bin/rsync -a --delete "$THEME_DIR/" "$INVALID/"
/bin/mv "$INVALID/background.png" "$INVALID/background.jpg"
"$NODE_BIN" -e '
  const fs = require("node:fs");
  const file = process.argv[1];
  const value = JSON.parse(fs.readFileSync(file, "utf8"));
  value.image = "background.jpg";
  fs.writeFileSync(file, JSON.stringify(value));
' "$INVALID/theme.json"
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --check --output "$INVALID"

/usr/bin/rsync -a --delete "$THEME_DIR/" "$INVALID/"
/bin/rm "$INVALID/background.png"
/bin/ln -s "$TEMPORARY/input.png" "$INVALID/background.png"
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --check --output "$INVALID"

/usr/bin/rsync -a --delete "$THEME_DIR/" "$INVALID/"
"$NODE_BIN" -e '
  const fs = require("node:fs");
  const file = process.argv[1];
  const value = JSON.parse(fs.readFileSync(file, "utf8"));
  value.effects.typoOpacity = 0.5;
  fs.writeFileSync(file, JSON.stringify(value));
' "$INVALID/theme.json"
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --check --output "$INVALID"

THEME_ALT="$TEMPORARY/theme-alt"
"$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" \
  --image "$TEMPORARY/input.png" --icon "$TEMPORARY/icon-1024.png" --output "$THEME_ALT" \
  --name "Portable Test Theme" --launcher-name "便携主题 Launcher" \
  --launcher-bundle-id "local.codex-theme-studio.portable-test" --accent '#112233' >/dev/null
BASE_ID="$(/usr/bin/plutil -extract id raw -o - "$THEME_DIR/theme.json")"
ALT_ID="$(/usr/bin/plutil -extract id raw -o - "$THEME_ALT/theme.json")"
[ "$BASE_ID" != "$ALT_ID" ] || { printf 'Visual theme changes must change the theme id.\n' >&2; exit 1; }
BASE_BUNDLE="$(/usr/bin/plutil -extract launcher.bundleIdentifier raw -o - "$THEME_DIR/theme.json")"
ALT_BUNDLE="$(/usr/bin/plutil -extract launcher.bundleIdentifier raw -o - "$THEME_ALT/theme.json")"
[ "$BASE_BUNDLE" = "$ALT_BUNDLE" ] || { printf 'Visual changes must preserve launcher identity.\n' >&2; exit 1; }

/usr/bin/rsync -a --delete "$THEME_DIR/" "$INVALID/"
"$NODE_BIN" -e '
  const fs = require("node:fs");
  const file = process.argv[1];
  const value = JSON.parse(fs.readFileSync(file, "utf8"));
  value.effects.backgroundPosition = "left right top";
  fs.writeFileSync(file, JSON.stringify(value));
' "$INVALID/theme.json"
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --check --output "$INVALID"

/usr/bin/rsync -a --delete "$THEME_DIR/" "$INVALID/"
/bin/cp "$INVALID/background.png" "$INVALID/background.txt"
"$NODE_BIN" -e '
  const fs = require("node:fs");
  const file = process.argv[1];
  const value = JSON.parse(fs.readFileSync(file, "utf8"));
  value.image = "background.txt";
  fs.writeFileSync(file, JSON.stringify(value));
' "$INVALID/theme.json"
expect_failure "$NODE_BIN" "$SCRIPT_DIR/create-theme.mjs" --check --output "$INVALID"

if [ "$(/usr/bin/uname -s)" = "Darwin" ]; then
  create_theme "$TEMPORARY/icon-1024.png"
  APP="$TEMPORARY/便携 Theme Launcher.app"
  RUNTIME="$TEMPORARY/runtime root"
  STATE="$TEMPORARY/state root"
  MISSING_APP="$TEMPORARY/missing parent/Launcher.app"
  expect_failure /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" status --app "$MISSING_APP"
  [ ! -e "$TEMPORARY/missing parent" ] || { printf 'Launcher status must not create parent directories.\n' >&2; exit 1; }
  expect_failure /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" install --theme "$THEME_DIR" \
    --app "$TEMPORARY/BlankName.app" --name '   '
  expect_failure /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" install --theme "$THEME_DIR" \
    --app "$TEMPORARY/ControlName.app" --name $'bad\nname'

  USER_TEMP_PARENT="$(dirname "$TEMPORARY")"
  OUTSIDE_PARENT="$USER_TEMP_PARENT/codex-theme-studio-outside-$$"
  expect_failure /usr/bin/env CODEX_THEME_LAUNCHER_TEST_MODE=1 CODEX_THEME_LAUNCHER_TEST_ROOT="$TEMPORARY" \
    CODEX_THEME_SKIP_LAUNCHSERVICES=1 CODEX_THEME_RUNTIME_ROOT="$RUNTIME" CODEX_THEME_STATE_ROOT="$STATE" \
    /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" install --theme "$THEME_DIR" --app "$OUTSIDE_PARENT/Launcher.app"
  [ ! -e "$OUTSIDE_PARENT" ] || { printf 'Test-mode containment created an outside parent.\n' >&2; exit 1; }
  /bin/ln -s "$USER_TEMP_PARENT" "$TEMPORARY/test-root-escape"
  ESCAPED_APP="$TEMPORARY/test-root-escape/codex-theme-studio-escaped-$$/Launcher.app"
  expect_failure /usr/bin/env CODEX_THEME_LAUNCHER_TEST_MODE=1 CODEX_THEME_LAUNCHER_TEST_ROOT="$TEMPORARY" \
    CODEX_THEME_SKIP_LAUNCHSERVICES=1 CODEX_THEME_RUNTIME_ROOT="$RUNTIME" CODEX_THEME_STATE_ROOT="$STATE" \
    /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" install --theme "$THEME_DIR" --app "$ESCAPED_APP"
  [ ! -e "$USER_TEMP_PARENT/codex-theme-studio-escaped-$$" ] \
    || { printf 'Test-mode symlink escape wrote outside its root.\n' >&2; exit 1; }

  OUTER_APP="$TEMPORARY/FakeOfficial.app"
  /bin/mkdir -p "$OUTER_APP/Contents/Resources"
  INNER_APP="$OUTER_APP/Contents/Resources/Inner.app"
  expect_failure /usr/bin/env CODEX_THEME_LAUNCHER_TEST_MODE=1 CODEX_THEME_LAUNCHER_TEST_ROOT="$TEMPORARY" CODEX_THEME_SKIP_LAUNCHSERVICES=1 \
    CODEX_THEME_RUNTIME_ROOT="$RUNTIME" CODEX_THEME_STATE_ROOT="$STATE" \
    /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" install --theme "$THEME_DIR" --app "$INNER_APP"
  [ ! -e "$INNER_APP" ] || { printf 'Launcher manager wrote inside an app ancestor.\n' >&2; exit 1; }
  expect_failure /usr/bin/env CODEX_THEME_RUNTIME_ROOT="$OUTER_APP/Contents/runtime" \
    CODEX_THEME_STATE_ROOT="$STATE" /bin/bash "$SCRIPT_DIR/codex-theme.sh" status

  FORGED="$TEMPORARY/Forged.app"
  /bin/mkdir -p "$FORGED/Contents/Resources"
  /usr/bin/printf '%s' 'codex-theme-studio-launcher-v1' > "$FORGED/Contents/Resources/.codex-theme-studio-launcher"
  expect_failure /usr/bin/env CODEX_THEME_LAUNCHER_TEST_MODE=1 CODEX_THEME_LAUNCHER_TEST_ROOT="$TEMPORARY" \
    CODEX_THEME_SKIP_LAUNCHSERVICES=1 CODEX_THEME_RUNTIME_ROOT="$RUNTIME" CODEX_THEME_STATE_ROOT="$STATE" \
    /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" install --theme "$THEME_DIR" --app "$FORGED"
  [ "$(/bin/cat "$FORGED/Contents/Resources/.codex-theme-studio-launcher")" = 'codex-theme-studio-launcher-v1' ]

  VICTIM="$TEMPORARY/symlink-victim"
  /bin/mkdir -p "$VICTIM"
  /usr/bin/printf 'external-canary\n' > "$VICTIM/canary"
  LINKED_CONTENTS_APP="$TEMPORARY/LinkedContents.app"
  /bin/mkdir "$LINKED_CONTENTS_APP"
  /bin/ln -s "$VICTIM" "$LINKED_CONTENTS_APP/Contents"
  expect_failure /usr/bin/env CODEX_THEME_LAUNCHER_TEST_MODE=1 CODEX_THEME_LAUNCHER_TEST_ROOT="$TEMPORARY" \
    CODEX_THEME_SKIP_LAUNCHSERVICES=1 CODEX_THEME_RUNTIME_ROOT="$RUNTIME" CODEX_THEME_STATE_ROOT="$STATE" \
    /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" install --theme "$THEME_DIR" --app "$LINKED_CONTENTS_APP"
  /usr/bin/grep -qx 'external-canary' "$VICTIM/canary"

  expect_failure /usr/bin/env CODEX_THEME_LAUNCHER_TEST_MODE=1 CODEX_THEME_LAUNCHER_TEST_ROOT="$TEMPORARY" \
    CODEX_THEME_SKIP_LAUNCHSERVICES=1 CODEX_THEME_RUNTIME_ROOT="$RUNTIME" CODEX_THEME_STATE_ROOT="$STATE" \
    /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" install --theme "$THEME_DIR" --app "$RUNTIME/Inside.app"
  [ ! -e "$RUNTIME" ] || { printf 'Overlap preflight created the runtime root.\n' >&2; exit 1; }
  expect_failure /usr/bin/env CODEX_THEME_LAUNCHER_TEST_MODE=1 CODEX_THEME_LAUNCHER_TEST_ROOT="$TEMPORARY" \
    CODEX_THEME_SKIP_LAUNCHSERVICES=1 CODEX_THEME_RUNTIME_ROOT="$RUNTIME" \
    CODEX_THEME_STATE_ROOT="$THEME_DIR/managed-state" /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" \
    install --theme "$THEME_DIR" --app "$TEMPORARY/OverlapTheme.app"
  [ ! -e "$THEME_DIR/managed-state" ] || { printf 'Theme/storage overlap wrote into source data.\n' >&2; exit 1; }

  UNMANAGED="$TEMPORARY/Unmanaged.app"
  /bin/mkdir -p "$UNMANAGED/Contents"
  expect_failure /usr/bin/env CODEX_THEME_LAUNCHER_TEST_MODE=1 CODEX_THEME_LAUNCHER_TEST_ROOT="$TEMPORARY" CODEX_THEME_SKIP_LAUNCHSERVICES=1 \
    CODEX_THEME_RUNTIME_ROOT="$RUNTIME" CODEX_THEME_STATE_ROOT="$STATE" \
    /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" install --theme "$THEME_DIR" --app "$UNMANAGED"

  CODEX_THEME_LAUNCHER_TEST_MODE=1 CODEX_THEME_LAUNCHER_TEST_ROOT="$TEMPORARY" CODEX_THEME_SKIP_LAUNCHSERVICES=1 \
    CODEX_THEME_RUNTIME_ROOT="$RUNTIME" CODEX_THEME_STATE_ROOT="$STATE" \
    /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" install --theme "$THEME_DIR" --app "$APP" >/dev/null
  CODEX_THEME_SKIP_LAUNCHSERVICES=1 /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" status --app "$APP" >/dev/null
  /usr/bin/plutil -extract CFBundleIdentifier raw -o - "$APP/Contents/Info.plist" \
    | /usr/bin/grep -qx 'local.codex-theme-studio.portable-test'
  /usr/bin/plutil -extract CFBundleIconFile raw -o - "$APP/Contents/Info.plist" \
    | /usr/bin/grep -qx 'ThemeIcon.icns'
  /usr/bin/plutil -extract CFBundleDisplayName raw -o - "$APP/Contents/Info.plist" \
    | /usr/bin/grep -qx '便携主题 Launcher'
  /usr/bin/plutil -extract LSUIElement raw -o - "$APP/Contents/Info.plist" \
    | /usr/bin/grep -qx 'true'
  if /usr/bin/plutil -extract CFBundleIconName raw -o - "$APP/Contents/Info.plist" >/dev/null 2>&1; then exit 1; fi
  /usr/bin/codesign --verify --deep --strict "$APP"
  [ "$(/bin/cat "$RUNTIME/.codex-theme-studio-root")" = 'runtime:v1' ]
  [ "$(/bin/cat "$STATE/.codex-theme-studio-root")" = 'state:v1' ]
  for installed in \
    "$RUNTIME/scripts/codex-theme.sh" "$RUNTIME/scripts/create-theme.mjs" \
    "$RUNTIME/scripts/injector.mjs" "$RUNTIME/scripts/theme-schema.mjs" \
    "$RUNTIME/assets/runtime/theme.css" "$RUNTIME/assets/runtime/renderer-inject.js"; do
    [ -f "$installed" ] || { printf 'Test runtime is incomplete: %s\n' "$installed" >&2; exit 1; }
  done
  /usr/bin/plutil -extract Controller raw -o - "$APP/Contents/Resources/LauncherConfig.plist" \
    | /usr/bin/grep -qx "$RUNTIME/scripts/codex-theme.sh"
  /usr/bin/plutil -extract Theme raw -o - "$APP/Contents/Resources/LauncherConfig.plist" \
    | /usr/bin/grep -qx "$STATE/theme"

  TAMPERED="$TEMPORARY/Tampered.app"
  /usr/bin/ditto "$APP" "$TAMPERED"
  /usr/bin/printf 'x' >> "$TAMPERED/Contents/MacOS/codex-theme-launcher"
  TAMPERED_HASH="$(/usr/bin/shasum -a 256 "$TAMPERED/Contents/MacOS/codex-theme-launcher")"
  expect_failure /usr/bin/env CODEX_THEME_LAUNCHER_TEST_MODE=1 CODEX_THEME_LAUNCHER_TEST_ROOT="$TEMPORARY" \
    CODEX_THEME_SKIP_LAUNCHSERVICES=1 CODEX_THEME_RUNTIME_ROOT="$RUNTIME" CODEX_THEME_STATE_ROOT="$STATE" \
    /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" install --theme "$THEME_DIR" --app "$TAMPERED"
  [ "$(/usr/bin/shasum -a 256 "$TAMPERED/Contents/MacOS/codex-theme-launcher")" = "$TAMPERED_HASH" ]

  BEFORE_ID="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$APP/Contents/Info.plist")"
  BEFORE_INODE="$(/usr/bin/stat -f '%i' "$APP")"
  CODEX_THEME_LAUNCHER_TEST_MODE=1 CODEX_THEME_LAUNCHER_TEST_ROOT="$TEMPORARY" CODEX_THEME_SKIP_LAUNCHSERVICES=1 \
    CODEX_THEME_RUNTIME_ROOT="$RUNTIME" CODEX_THEME_STATE_ROOT="$STATE" \
    /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" install --theme "$THEME_DIR" --app "$APP" >/dev/null
  AFTER_ID="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$APP/Contents/Info.plist")"
  [ "$BEFORE_ID" = "$AFTER_ID" ]
  [ "$BEFORE_INODE" = "$(/usr/bin/stat -f '%i' "$APP")" ]
  expect_failure /usr/bin/env CODEX_THEME_LAUNCHER_TEST_MODE=1 CODEX_THEME_LAUNCHER_TEST_ROOT="$TEMPORARY" CODEX_THEME_SKIP_LAUNCHSERVICES=1 \
    CODEX_THEME_RUNTIME_ROOT="$RUNTIME" CODEX_THEME_STATE_ROOT="$STATE" \
    /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" install --theme "$THEME_DIR" --app "$APP" \
      --bundle-id local.codex-theme-studio.changed-identity
  [ "$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$APP/Contents/Info.plist")" = "$BEFORE_ID" ]

  /bin/ln -s "$APP" "$TEMPORARY/symlink.app"
  expect_failure /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" status --app "$TEMPORARY/symlink.app"
  /bin/rm -rf "$RUNTIME" "$STATE"
  CODEX_THEME_SKIP_LAUNCHSERVICES=1 /bin/bash "$SCRIPT_DIR/codex-theme-launcher.sh" \
    remove --app "$APP" --confirm >/dev/null
  [ ! -e "$APP" ]
fi

FORBIDDEN_PATH='/Users/[[:alnum:]_.-]'
FORBIDDEN_TERMS='shin'"chan|kasu"'kabe|liu'"hongyu|@gmail"'\.com'
if /usr/bin/grep -RIEq "$FORBIDDEN_PATH|$FORBIDDEN_TERMS" \
  "$ROOT/SKILL.md" "$ROOT/agents" "$ROOT/scripts" "$ROOT/references" "$ROOT/assets"; then
  printf 'Found a forbidden user, theme, image, or email hardcode.\n' >&2
  exit 1
fi

printf 'PASS: structure, strict schema, payload, CSS regressions, launcher bundle, icon, portability, and hardcode checks.\n'
