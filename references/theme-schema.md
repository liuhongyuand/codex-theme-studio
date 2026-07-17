# Theme schema

`create-theme.mjs` writes portable theme data into a user-owned directory. `create-theme.mjs --check`, the payload builder, and the runtime installer all use `scripts/theme-schema.mjs`; invalid fields are rejected consistently instead of silently falling back.

## Files

- `theme.json`: schema and presentation settings.
- `background.png|jpg|webp`: original validated wallpaper bytes.
- `icon.png`: optional launcher-only 1024×1024 source icon.

The generator validates source bytes and proves its output is outside every `.app` before writing, writes assets atomically, and writes `theme.json` last. macOS ImageIO must decode the file, its decoded format must match the filename extension, and referenced assets must be regular files rather than symlinks. The controller copies only the validated JSON and referenced assets into a staged directory before switching the active runtime copy. Do not describe the source image as normalized or resized.

## Core fields

| Field | Type | Meaning |
|---|---|---|
| `schemaVersion` | integer | Must be `1`. |
| `id` | string | Generator-derived visual theme identifier. |
| `name` | string | Theme and home-card label. |
| `brandSubtitle` | string | Small home-only decoration. |
| `tagline` | string | Optional home-card supporting text. |
| `statusText` | string | Small decorative status. |
| `quote` | string | Optional short phrase. |
| `image` | basename | Wallpaper beside `theme.json`; traversal is rejected. |
| `colors` | object | `background`, `panel`, `text`, `muted`, `accent`, `secondary`, and `highlight` as six-digit hex. |
| `effects` | object | Shared wallpaper, glass, and motion controls. |
| `launcher` | object | Portable metadata for a separate user-owned launcher; older schema-1 files may omit it and receive safe defaults. |

Unknown fields, invalid types, control characters, overlong text, undecodable or truncated images, extension/content mismatches, symlink assets, unsafe basenames, and case-insensitive `com.openai` or `com.openai.*` launcher identifiers are rejected.

The generator hashes the normalized visual fields plus wallpaper bytes into `id`; launcher identity is excluded so changing artwork styling does not create a new Dock app. Live verification additionally compares a full SHA-256 fingerprint of normalized renderer fields, wallpaper bytes, CSS, and injection runtime, so a stale payload cannot pass merely because a hand-edited theme retained its old `id`.

## Effect fields

- `sharedBackground`: must be `true` so panes share one wallpaper coordinate system.
- `sidebarOpacity`, `mainOpacity`: `0.08` through `0.92`.
- `headerOpacity`: `0.12` through `0.72`; default `0.30` for older schema-1 themes that omit it.
- `blur`: integer `0` through `24` CSS pixels.
- `motion`: `off`, `subtle`, or `playful`.
- `backgroundPosition`: one or two safe keywords or percentages, such as `center center`, `40% center`, or `right top`.

`mainOpacity` also derives task-content and composer glass. This prevents a transparent shell from containing hardcoded opaque descendants. `headerOpacity` changes only glass color alpha; it does not fade header text or controls.

## Launcher fields

| Field | Type | Meaning |
|---|---|---|
| `name` | string | Display name for the managed launcher app. |
| `bundleIdentifier` | string | Stable non-OpenAI reverse-DNS identifier. |
| `icon` | basename or `null` | Optional PNG beside `theme.json`. |

Keep `launcher.name` and `launcher.bundleIdentifier` stable when changing the wallpaper or icon. The bundle identifier default derives from launcher name, not wallpaper bytes, so normal visual revisions retain Dock identity.

Do not store absolute installation paths, usernames, runtime locations, logs, or Dock bookmarks in a shared theme. `codex-theme-launcher.sh` writes machine-specific paths into the managed app's private configuration.

## Asset selection

Wallpaper:

- Prefer a wide image at least 1800 pixels across.
- Keep important subjects away from dense navigation and the bottom composer.
- Increase panel alpha before adding large text shadows.
- Treat the home hero's independent crop as an intentional exception to the shared wallpaper.

Launcher icon:

- Supply a dedicated square 1024×1024 PNG; the shared generator/check/payload validator and launcher manager all refuse other dimensions instead of stretching them.
- Do not use the wide wallpaper or a UI screenshot as an icon.
- Choose full-bleed or floating composition deliberately; see [macos-launcher.md](macos-launcher.md).

Motion:

- Use `subtle` by default and `playful` only when requested.
- Animate transforms and opacity, not layout geometry.
- `off` and `prefers-reduced-motion` must disable decorative animation and hover movement.

## Generator interface

Run `node scripts/create-theme.mjs --help` for the complete interface.

- Required: `--image`, `--output`
- Identity: `--name`, `--brand-subtitle`, `--tagline`, `--status`, `--quote`
- Palette: `--background`, `--panel`, `--text`, `--muted`, `--accent`, `--secondary`, `--highlight`
- Effects: `--sidebar-opacity`, `--main-opacity`, `--header-opacity`, `--blur`, `--motion`, `--background-position`
- Launcher: `--icon`, `--launcher-name`, `--launcher-bundle-id`

Unknown, duplicate, missing-value, positional, control-character, and overlong text arguments fail rather than being truncated or silently accepted. Surrounding text whitespace and normalized color/background-position casing are canonicalized. `--check` accepts only `--output`. Validate the complete output with both `create-theme.mjs --check` and `injector.mjs --check-payload` before live application.
