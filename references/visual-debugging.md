# Visual debugging

Use screenshots and computed DOM evidence together. A dark rectangle can be painted by a child gradient, pseudo-element, backdrop-filter, border, inset shadow, or composited sibling even when the inspected ancestor is transparent.

## Required route matrix

Check the smallest set that exposes every changed structure:

1. New task with no attachment/status pill.
2. Existing task with the bottom composer.
3. Existing task while a file-change/status pill is visible.
4. File or Terminal panel with its tab strip.
5. Narrow and wide windows after branding, centering, or no-wrap changes.
6. Light and dark appearance after shell-aware color changes.
7. Home → task → panel → home after route detection changes.
8. Renderer reload and Dock-launcher reopen after persistence changes.

Do not infer route from URL or sidebar selection. Record the visible title and semantic route markers. A watcher restart can change target ordering, and programmatic plus coordinate clicks can accidentally navigate twice.

## Evidence loop

1. Capture the renderer viewport at native resolution. For the true macOS top edge, window shadow, or Dock icon, also capture the full OS window/screen with computer-use; CDP does not include native chrome.
2. Crop the affected region without rescaling; keep the full capture for context.
3. Record exact `getBoundingClientRect()` values for the suspected surface and adjacent native controls.
4. Sample points above, beside, and below it with `document.elementsFromPoint()`.
5. Walk ancestors, siblings, and relevant descendants. Record `background`, borders, `box-shadow`, `filter`, `backdrop-filter`, `overflow`, `clip-path`, `opacity`, `position`, `z-index`, transform, and pseudo-elements.
6. Toggle one candidate live. Capture again before editing source.
7. Patch the smallest stable structural selector under `html.codex-theme-studio`.
8. Hot-apply and repeat every affected route.
9. Re-run `codex-theme.sh apply --theme <source>` so the guarded transaction copies source assets and restarts the watcher, then re-capture. Do not hand-copy files around the transaction. When relaunch behavior differs, compare the source and installed files with `shasum -a 256` before changing selectors.

Prefer semantic attributes and complete class tokens such as `[class~="bg-gradient-to-t"]`. Avoid generated CSS-module suffixes. Keep selectors narrow enough that a route-specific native helper cannot disappear globally.

## Failure-pattern map

### Existing task has a black rectangle around the composer; new task does not

Existing tasks render a full-width native `bg-gradient-to-t` backing layer that new-task screens may omit. Trace the sticky footer's direct child gradient and hide that exact layer. Do not darken or resize `.composer-surface-chrome` to cover it.

### File/status pill is missing its upper half

The pill intentionally floats above the composer. Inspect every wrapper from the pill and composer through the sticky footer, including the footer itself. `overflow: hidden`, `overflow: clip`, and footer `clip-path` truncate it.

Apply rounded clipping only to `.composer-surface-chrome`. Remove the pill's short decorative fade independently; never remove the pill or clip its outer wrapper.

### File or Terminal tabs are clickable but invisible

This is often a compositor problem, not a DOM or z-index problem. A fixed `header.app-header-tint` with `backdrop-filter` can blur the tab strip out even though it remains hit-testable.

When `[role="tablist"]` exists, disable only that header's backdrop blur. Retain its translucent color and preserve main-surface isolation/overflow.

### New task alone has a dark band below the header

The new-task route can add `.app-shell-main-content-top-fade`; existing threads do not. Hide it only beneath the renderer-verified `.cts-home-shell`. A global selector can remove unrelated fades after Codex updates.

### Header appears 1px below the real app top

Separate geometry from paint:

1. Compare `main` and header `rect.y`.
2. Inspect main `border-top`, inset `box-shadow`, and top fade.
3. Inspect the native outer macOS window edge separately from renderer pixels.

A filtered main surface can make its 1px top border shift the fixed header's containing block. Remove the unintended border and inset highlight. The bundled verifier checks header-to-main alignment, not the native window edge; use an OS capture to judge the latter. Do not start with `top:-1px`, translate, negative margin, or an oversized clipping patch.

### Header looks too dark or opaque

Tune in this order:

1. Remove route-specific native fades and unintended borders/shadows.
2. Lower glass color alpha or use a shallow gradient.
3. Tune blur and saturation.
4. Recheck tab-strip compositing.

Use `headerOpacity`; never apply `opacity` to the whole header because text, buttons, and focus indicators fade too.

### Sidebar and main wallpaper do not align

Use one fixed wallpaper on `body`. Sidebar, main, task content, and composer are translucent overlays; do not assign independent `cover` backgrounds to each pane. Window resizing and sidebar width changes otherwise create visible seams. A separately composed home hero is an intentional exception.

### The whole app still feels opaque

Inspect child surfaces, not only sidebar/main. Existing task content, sticky footer gradients, composer, and light-mode descendants can retain opaque colors. Adjust the smallest child alpha or remove the exact native backing; do not lower root opacity.

### Home prompt wraps or sits too low

Scope `white-space: nowrap` to the verified home prompt and its text descendants. Never apply it to thread content or all of main. Center the native home hero container using layout alignment, not a bottom offset tied to one screen height. Check narrow windows for overflow.

### Decorative branding overlaps top-left controls

Keep custom chrome `pointer-events:none`. Show branding only on a verified home surface or place it after measuring live control bounds. Test sidebar open/closed, narrow/wide windows, and new/existing tasks. Hiding it outside home is safer than fixed coordinates across every route.

## Machine verification expectations

For structures detected by its current semantic selectors, the bundled verifier checks:

- Expected runtime version, readable theme ID, and exact renderer theme/wallpaper/CSS/injection fingerprint.
- Main/header visibility, zero header-to-main gap, no unintended main top border/inset shadow, and no header bottom border/shadow.
- Home-only top fade hidden when present.
- Tab strip visible with header backdrop blur disabled.
- Existing-thread backing fades hidden.
- Known existing-thread fades hidden and, when the known status structure is present, a distinct visible floating pill child whose real rectangle is not cropped by overflow or clip-path through the footer.
- A visible, pointer-enabled native composer input.
- No horizontal document overflow.

These checks catch failures inside recognized structures, but selector drift can make a route appear absent. They cannot judge optical balance, wallpaper crop, text contrast, icon readability, native window/Dock pixels, or whether the screenshot is the route the user intended. Always confirm the visible route and inspect the image.

## Completion criteria

Declare a fix complete only when:

- The before/after screenshots show the intended change at native scale.
- Every affected route in the matrix passes.
- Floating pills are fully visible and native inputs/tabs work.
- Reduced-motion and changed appearance modes remain usable.
- Offline validation and live fingerprint verification agree after re-running the guarded apply; compare source/installed hashes when diagnosing a relaunch mismatch.
- A watcher restart or launcher reopen preserves the result.
