---
name: codex-theme-studio
description: Create, animate, apply, inspect, iterate, package, and safely remove personal themes for the official Codex desktop app on macOS, including continuous wallpapers, translucent conversation/file/Terminal panels, open-Shadow-DOM file-tree and editor fixes, home/composer/header fixes, lightweight motion, user-owned Dock launchers, and custom launcher app icons. Use when a user wants to restyle Codex, diagnose route-specific visual artifacts, make a theme survive Command-Q through a separate Dock entry, refresh a question-mark or stale launcher icon, verify the result with live screenshots, or restore the official UI without modifying the signed Codex app bundle.
---

# Codex Theme Studio

Build themes as portable data plus a guarded runtime. Keep user art, generated themes, screenshots, installed state, and launcher apps outside this skill.

## Route the request

1. Confirm macOS and the official Codex desktop app are in scope.
2. Distinguish read-only diagnosis from a requested change. Do not implement a fix when the user only asks for a diagnosis.
3. Collect one wallpaper and only choices that materially affect the result: theme name, palette, glass strength, header transparency, motion, and background position.
4. Read [theme-schema.md](references/theme-schema.md) before generating or editing theme data.
5. Read [runtime-safety.md](references/runtime-safety.md) before applying, restarting, removing, or troubleshooting a live theme.
6. Read [visual-debugging.md](references/visual-debugging.md) before changing Codex selectors or declaring a visual defect fixed.
7. Read [macos-launcher.md](references/macos-launcher.md) before creating, updating, pinning, refreshing, or removing a launcher or App Icon.

If the user requests new art and an image-generation capability is available, use it. Treat wallpaper and launcher icon as separate compositions: a wide wallpaper is rarely a legible Dock icon.

## Create a theme

Run the deterministic generator:

```bash
node scripts/create-theme.mjs \
  --image /absolute/path/to/wallpaper.png \
  --output /absolute/path/to/theme-directory \
  --name "Theme name" \
  --accent '#7c9cff' \
  --secondary '#56d6c9' \
  --panel '#10243a' \
  --text '#f4f8ff' \
  --sidebar-opacity 0.52 \
  --main-opacity 0.30 \
  --header-opacity 0.30 \
  --blur 7 \
  --motion subtle \
  --background-position 'center center'
```

When a persistent user-owned entry is requested, add these flags to the same generation command:

```bash
# Add to the create-theme.mjs command above:
--icon /absolute/path/to/launcher-icon-1024.png \
--launcher-name "Theme name" \
--launcher-bundle-id 'local.codex-theme-studio.my-theme'
```

Generation rebuilds the theme directory; it is not a metadata patch. When regenerating, repeat the complete palette/effect configuration. Use a stable launcher name and bundle identifier across visual revisions so new artwork does not create a new Dock identity.

Validate before applying:

```bash
node scripts/create-theme.mjs --check --output /absolute/path/to/theme-directory
node scripts/injector.mjs --check-payload --theme /absolute/path/to/theme-directory
```

Do not hand-edit invalid data until it merely passes one loader. Generator, offline check, payload, and installer share one strict schema; fix the source field. ImageIO must decode every asset, content must match its extension, symlinks are rejected, and launcher icons are already required to be 1024×1024 at generation time.

## Apply without overreaching

Apply or hot-reload:

```bash
bash scripts/codex-theme.sh apply --theme /absolute/path/to/theme-directory
```

If Codex is already running without the verified loopback endpoint, the command stops without restarting it. Ask for restart authorization unless already granted, then use:

```bash
bash scripts/codex-theme.sh apply --theme /absolute/path/to/theme-directory --restart
```

`--prompt-restart` is reserved for the user-owned launcher: it obtains a fresh interactive confirmation instead of silently force-quitting Codex.

## Verify with evidence

Capture machine-readable state and a live screenshot:

```bash
bash scripts/codex-theme.sh verify --screenshot /absolute/path/to/codex-theme.png
```

Treat the JSON check as structural evidence, not visual proof. It compares both the readable theme ID and a SHA-256 fingerprint of the normalized renderer theme, wallpaper, CSS, and injection runtime. The CDP screenshot contains only the renderer viewport. Use an OS/computer-use full-window capture for the native macOS edge, window shadow, or Dock icon. Inspect either image at native scale and verify the target title/route; renderer target order can change after a restart.

Run the smallest route matrix that covers every changed structure:

1. New task.
2. Existing task without a floating status/file pill.
3. Existing task with a status/file pill.
4. File or Terminal panel with the tab strip, file search/list, sticky project row, editor body, line-number gutter, and Terminal viewport visible.
5. Pinned thread-summary panel open when its glass surface changed.
6. Narrow and wide windows when branding or no-wrap text changed.
7. Light and dark appearance when shell-aware colors changed.
8. Quit and reopen from the managed launcher when persistence changed.

For each suspected artifact: capture a baseline, collect computed DOM evidence, toggle one candidate layer live, patch the smallest stable selector, hot-apply, capture again, then re-run `codex-theme.sh apply` and re-capture. Continue point inspection inside any open Shadow Root; document-level transparency does not prove its editor, gutter, or file rows are transparent. Do not finish on a hot payload that was never copied into the installed runtime. For floating file/status pills, verify the visible pill child and its actual crop intersection—not only the wrapper or decorative fade beside it.

## Tune glass and motion

Use these starting ranges unless the art or user preference requires otherwise:

- Sidebar opacity: `0.48` to `0.60`
- Main opacity: `0.24` to `0.38`
- Header opacity: `0.24` to `0.34`
- Blur: `4` to `8` CSS pixels
- Motion: `subtle`

Adjust in this order: remove unintended native masks, set panel color/alpha, tune blur and saturation, then inspect compositor interactions. Do not set `opacity` on an entire toolbar or panel because it also fades text and native controls. Keep ordinary text visually equivalent to WCAG AA, use transform/opacity animations only, and respect `prefers-reduced-motion`.

## Diagnose visual artifacts

Follow [visual-debugging.md](references/visual-debugging.md). New-task and existing-task composers are structurally different. A dark rectangle is often a native gradient sibling or ancestor, not the composer surface.

Never clip the sticky footer or its width wrapper. Round and clip only `.composer-surface-chrome`; floating file/status pills intentionally extend above it. When a tab strip exists but is invisible, inspect the fixed header's `backdrop-filter` before changing z-index. When the toolbar appears 1px below the window, inspect main-surface border and inset shadow before applying negative offsets.

When an auxiliary panel is glass but its file rows or line-number gutter remain black, inspect `file-tree-container` or `diffs-container` inside its open Shadow Root. Override the narrow base token at the host or gutter subtree; do not clear every tree row or diff cell, because selection, hover, active-line, and addition/deletion colors use separate semantic paints.

## Install a persistent Dock launcher

Create or update a stable user-owned app after the theme contains a dedicated 1024×1024 PNG icon:

```bash
bash scripts/codex-theme-launcher.sh install \
  --theme /absolute/path/to/theme-directory
```

Optionally choose a stable path:

```bash
bash scripts/codex-theme-launcher.sh install \
  --theme /absolute/path/to/theme-directory \
  --app "$HOME/Applications/My Codex Theme.app"
```

The manager stages and verifies the bundle, generates all ICNS representations, sets a non-OpenAI bundle identifier, installs a stable controller copy, signs the launcher ad hoc, and registers it with Launch Services. It refuses symlinks, damaged or unsigned existing launchers, identity changes, overlapping launcher/theme/runtime/state paths, storage inside any `.app`, and the official Codex bundle or any of its descendants. Runtime and state directories carry role-specific ownership markers; unmarked non-empty custom directories are never adopted or replaced.

This installation normally needs approval to write per-user runtime/app locations. In a restricted Codex shell, Apple `iconutil` can also be denied access to IconServices and misleadingly report `Invalid Iconset`; rerun the same guarded manager outside the sandbox rather than changing a dimension-validated iconset.

Do not automatically pin the app or restart Dock. Pin only after verifying the exact stable path. Pass `--restart-dock` only after explicit authorization when Launch Services still shows a cached icon. See [macos-launcher.md](references/macos-launcher.md) for full-bleed design, question-mark diagnosis, update-in-place behavior, and removal order.

## Explain quit behavior accurately

A one-time runtime theme does not change the signed app. After `Command + Q`, opening the official Codex Dock item starts without the theme endpoint and therefore shows the official UI. The managed launcher recreates the endpoint and watcher; it does not install a keep-alive service and must not relaunch Codex after the user quits.

The custom icon belongs to the launcher, not the official running process. A pinned launcher and the official Codex process may appear as two Dock identities; do not modify or re-sign the official app to merge them.

## Remove or restore

Remove live styling and stop the recorded watcher:

```bash
bash scripts/codex-theme.sh remove
```

Restart the official app only when authorized:

```bash
bash scripts/codex-theme.sh remove --restart-official
```

Remove the launcher separately. Unpin it first so Dock does not retain a broken bookmark:

```bash
bash scripts/codex-theme-launcher.sh remove \
  --app "$HOME/Applications/My Codex Theme.app" \
  --confirm
```

Runtime removal keeps the generated theme. Launcher removal keeps both the official app and theme. Never describe either action as deleting user art.

## Validate and package

Before sharing:

```bash
python3 /path/to/skill-creator/scripts/quick_validate.py /path/to/codex-theme-studio
bash scripts/test-skill.sh
```

The full launcher regression calls Apple `iconutil`; run that test with narrowly scoped outside-sandbox permission when Codex blocks IconServices. The test writes only its temporary directory.

Package this skill folder only. Exclude generated themes, user images, ad-hoc verification screenshots, launcher apps, runtime state, logs, and absolute personal paths. Keep only explicitly curated, privacy-reviewed README demonstration assets.

## Hard rules

- Never modify the official Codex `.app`, `app.asar`, executable, resources, icon, or code signature.
- Never generate a theme, launcher, runtime, or state directory anywhere inside an `.app` bundle.
- Reject launcher, runtime, and state paths nested anywhere inside an application bundle.
- Bind Chrome DevTools Protocol to loopback only and reject non-Codex renderer targets.
- Never restart or force-quit Codex without explicit authorization or a live launcher confirmation.
- Never weaken a signature or renderer identity check to make a theme apply.
- Keep decorative layers non-interactive with `pointer-events: none`.
- Scope route-specific overrides beneath the skill root class and a verified structural ancestor.
- Enter only open Shadow Roots; never patch `attachShadow` or attempt to bypass closed roots.
- Snapshot the value and priority of every vendor inline property, reuse the original snapshot across hot reloads, and restore it exactly on cleanup.
- Preserve tree selection/hover and diff/active-line paints; make only the base surface token transparent.
- Preserve footer overflow for floating status/file pills.
- Keep one shared wallpaper coordinate system; panes are translucent overlays.
- Treat selectors as version-sensitive and diagnose drift after Codex updates.
- Keep local cleanup available even when live renderer verification fails.
