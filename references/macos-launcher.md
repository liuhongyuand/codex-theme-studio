# macOS launcher and App Icon

Use a separate user-owned launcher app to restore a runtime theme after `Command + Q`. Never replace the official Codex executable, bundle icon, resources, signature, or Dock identity.

## Identity model

- The launcher is a small `LSUIElement` app at a stable path, normally beneath `~/Applications`.
- Its executable invokes the stable per-user controller, which launches or activates the official Codex app.
- Its bundle identifier and path stay unchanged across wallpaper and icon revisions.
- Its custom icon belongs to the launcher. The official Codex process can appear as a second Dock identity while running; this limitation is safer than modifying the signed app.
- A persistent Dock entry does not imply a LaunchAgent or keep-alive process. Quitting Codex must remain a quit.

## Icon source

Require a dedicated square 1024×1024 PNG. Apple currently specifies a 1024×1024 square layout and applies the final rounded mask; do not bake an extra rounded white tile into the source. See Apple's [App icon guidance](https://developer.apple.com/design/human-interface-guidelines/app-icons/).

Choose one composition deliberately:

- `full-bleed`: background or outer silhouette reaches the canvas edges. Use when the user explicitly wants the subject to fill the Dock tile.
- `standard/floating`: preserve roughly 6–10% optical margin around the outer artwork.

For either style, keep eyes, face, logo, or another critical identifier roughly 10–12% inside the canvas so system masking and small sizes do not crop it. Do not force a full-bleed icon back into a padded white square.

Prefer a simplified illustration over a wallpaper crop, photo, UI screenshot, thin details, or small text. Inspect 1024, 128, 64, 32, and 16 pixel representations against both light and dark desktop backgrounds. Compare optical size with neighboring Dock icons; alpha coverage alone is not a quality metric.

Use an OS-level Dock screenshot for final icon QA. A CDP renderer screenshot cannot include Dock or native macOS window chrome.

For a personal local wrapper, the manager builds a compatibility ICNS from the flattened PNG. A product distributed through Xcode should follow Apple's current layered Icon Composer/asset-catalog workflow instead of treating this local wrapper pipeline as shipping guidance.

## Portable theme fields

Store only:

- `launcher.name`
- `launcher.bundleIdentifier`
- `launcher.icon` basename

Do not store usernames, absolute app paths, runtime paths, logs, or Dock bookmarks in shared theme data. The launcher manager writes those machine-specific values into `LauncherConfig.plist` inside the managed bundle.

Use a stable, non-OpenAI reverse-DNS bundle identifier. Never use `com.openai.codex` or another `com.openai.*` identity. Apple documents `CFBundleIdentifier` as the bundle's identifying string; changing it during an icon refresh can make Launch Services treat the wrapper as a different app.

## Install or update

Generate theme metadata and icon:

```bash
node scripts/create-theme.mjs \
  --image /absolute/path/to/wallpaper.png \
  --icon /absolute/path/to/icon-1024.png \
  --output /absolute/path/to/theme \
  --name "Theme name" \
  --launcher-name "Theme name" \
  --launcher-bundle-id 'local.codex-theme-studio.theme-name'
```

Install:

```bash
bash scripts/codex-theme-launcher.sh install --theme /absolute/path/to/theme
```

The manager:

1. Strictly validates theme data and the decoded 1024×1024 PNG before mutation.
2. Canonicalizes and rejects every launcher/theme/runtime/state overlap, launcher/runtime/state app-bundle descendant, dangerous storage container, and test-root escape before creating a target parent.
3. Fully verifies an existing marker-owned launcher—including exact executable, ICNS, config relationships, and signature—before staging an update.
4. On the target volume, generates all 16/32/128/256/512 @1x/@2x iconset representations and round-trips the ICNS to verify all ten files.
5. Creates an executable, config, exact managed marker, and minimal `Info.plist`; sets `CFBundleIconFile=ThemeIcon.icns`, leaves `CFBundleIconName` absent, signs, and verifies the staged bundle.
6. Preserves the app root/path and transactionally replaces its real `Contents` directory, retaining the verified old contents for rollback.
7. Prepares the controller/schema/runtime and active theme in role-marked stable per-user storage.
8. Verifies config path relationships, root ownership markers, runtime/theme existence, and the installed signature. Failure restores and re-verifies the previous contents or preserves its backup path.
9. Registers only the verified result with Launch Services.

Apple documents that `CFBundleIconName` selects an asset-catalog icon and that `CFBundleIconFile` supplies the file when an asset name is absent. See [CFBundleIconFile](https://developer.apple.com/documentation/bundleresources/information-property-list/cfbundleiconfile) and the [Core Foundation key reference](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/CoreFoundationKeys.html). This matters especially when repairing an AppleScript applet whose built-in `Assets.car` and `CFBundleIconName=applet` can override a custom ICNS.

The bundled manager creates a plain shell launcher and never sets `CFBundleIconName`, avoiding the applet conflict entirely.

`iconutil` talks to macOS IconServices. A restricted Codex shell can report `Invalid Iconset` even when all ten generated files and dimensions are valid. Treat this as an execution-permission failure first: rerun the launcher installation with approval outside the sandbox. Do not replace the Apple ICNS pipeline, discard HiDPI representations, or alter valid artwork merely to silence that sandbox error.

## Dock pinning and cache refresh

Verify before pinning:

```bash
bash scripts/codex-theme-launcher.sh status \
  --app "$HOME/Applications/Theme name.app"
```

Open the exact stable app and pin that item. Do not pin a temporary build, alias, symlink, or app inside a disposable directory.

Normal install/update performs `touch` and Launch Services registration. If Dock still shows a stale icon, ask before rerunning install with `--restart-dock`; this terminates and relaunches Dock. Do not clear the complete Launch Services database. If a stale tile persists, unpin and repin the same verified stable app.

## Symptom map

| Symptom | Likely cause | Check |
|---|---|---|
| Question-mark tile | Pinned bookmark points to an app that moved, was deleted, or was replaced at another path | Resolve the pinned path; restore the app at that path or unpin/repin |
| Generic or old icon | Wrong/missing `CFBundleIconFile`, conflicting `CFBundleIconName`, stale Launch Services/Dock cache | Inspect plist, ICNS, signature, registration, then refresh Dock if authorized |
| `iconutil` says `Invalid Iconset` only inside Codex | Sandbox blocked access to macOS IconServices | Verify all ten PNG dimensions, then rerun the same install with permission outside the sandbox |
| AppleScript scroll icon | Applet `CFBundleIconName`/`Assets.car` wins over custom ICNS | Remove the conflicting key only on the user-owned managed app, re-sign, re-register |
| Icon appears tiny with a white rim | Source already contains a padded rounded tile | Redesign the 1024 source as intentional full-bleed or floating composition |
| Launcher opens official UI | Stable controller/theme path missing, endpoint launch failed, or restart was canceled | Check `LauncherConfig.plist`, controller status, and launcher log |
| Launcher becomes question mark after update | Bundle root was deleted/moved rather than updated in place | Restore the same path and bundle ID; use the managed installer |
| Two Dock icons | Launcher and official running process have different identities | Expected; do not re-sign the official app to merge them |

Missing ICNS alone usually produces a generic or stale icon, not a question mark. Diagnose target existence before icon resources.

## Safety guards

The manager must reject:

- `/Applications/ChatGPT.app`, `/Applications/Codex.app`, and any `com.openai.*` bundle.
- Symlinked launcher paths.
- Launcher, runtime, or state paths inside any `.app`, including descendants of the official bundle.
- Any overlap among launcher app, theme source, runtime root, and state root.
- Existing bundles without `.codex-theme-studio-launcher`.
- Existing markers/config schemas or bundle identities that do not exactly match the managed launcher contract.
- Damaged, symlinked, or unsigned existing managed bundles before update.
- Non-empty custom runtime/state directories without the correct role ownership marker.
- Icon sources that are not genuine 1024×1024 PNG files.
- Missing executable/config files; install/status/final verification also require the managed runtime/theme.
- A staged or installed bundle that fails strict code-signature verification.

Build and verify in a temporary directory before replacement. Back up an existing managed bundle and roll it back on failure. Never accept an arbitrary `.app` path and run `codesign --force --deep` against it.

## Remove safely

1. Unpin the launcher first; otherwise Dock retains a bookmark to a soon-missing app and displays a question mark.
2. Verify the managed marker, executable, icon, config, and signature. Runtime/theme files may already be missing; that must not prevent safe launcher removal.
3. Unregister the launcher.
4. Remove only that managed bundle with `--confirm`.
5. Restart Dock only when explicitly authorized.

```bash
bash scripts/codex-theme-launcher.sh remove \
  --app "$HOME/Applications/Theme name.app" \
  --confirm
```

Removing the launcher does not remove the live theme, official Codex app, generated source theme, or user art. Remove those through their separate lifecycle commands.

## Acceptance matrix

- Path contains spaces and non-ASCII characters.
- Ten ICNS representations exist and 32/64px previews remain recognizable.
- `CFBundleIconName` is absent; `CFBundleIconFile`, executable, display name, and bundle ID are correct.
- Marker, config, controller, active theme, and log paths resolve.
- Ad-hoc signature verifies strictly.
- Reinstall is idempotent and preserves path/bundle ID.
- Unknown bundle, official app, and symlink inputs fail without changing the target.
- Quit Codex, click launcher, accept restart if asked, and verify the theme returns.
- Unpin then remove; no question-mark tile remains.
