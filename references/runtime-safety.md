# Runtime and safety

## Trust boundary

Support macOS and the official bundle identifier `com.openai.codex`. Discover the app through configured and standard locations, then Spotlight.

Before launching, injecting, verifying, or evaluating renderer cleanup, require:

1. A valid official app code signature with OpenAI Team ID `2DC432GLL2`.
2. A bundled Node.js runtime signed by the same team.
3. Matching machine architecture.
4. Stable global `fetch` and `WebSocket` capabilities; a Node major version alone is insufficient.
5. A loopback listener owned by the validated Codex process, a loopback-only debugging URL, and an `app://` target with expected Codex shell markers.

Never weaken these checks to work around an app update or locally modified official bundle. `help`, local `status`, and stopping the recorded watcher do not need renderer trust and therefore remain available when live validation fails.

## Per-user locations

The controller uses:

- `~/.codex/codex-theme-studio`: stable runtime controller, schema, injector, and CSS/JS assets.
- `~/Library/Application Support/CodexThemeStudio`: active theme, state, logs, lock, and launcher log.
- A user-selected theme source directory: portable files that remain after removal.

The runtime copy includes the controller itself. A persistent launcher must point to this stable copy, never to a movable Skill checkout.

Runtime and state roots contain the same reserved marker filename with different role values (`runtime:v1` and `state:v1`). Before changing permissions, moving a root, or deleting a transactional backup, the controller rechecks that the root and marker are real, current-user-owned, and not group/world writable. Custom roots must be dedicated: a missing or empty directory can be initialized, but a non-empty unmarked directory is rejected. Only the exact default locations can adopt a narrowly recognized pre-marker layout from an older release. `/`, home/container directories, `.app` descendants, symlinks, and overlapping runtime/state roots are rejected.

## Apply lifecycle

`prepare --theme <dir>` validates and transactionally installs runtime/theme files without launching Codex. The launcher manager first stages and installs a verified launcher bundle, then calls `prepare`; if preparation fails, it restores the previous verified launcher contents.

`apply --theme <dir>` follows this order:

1. Validate theme data, app signature, bundled runtime, and requested port.
2. Initialize or verify the owned state root and acquire its per-user lock; clear only a stale PID-owned lock.
3. Determine whether restart authorization is needed. Reuse only a Codex-owned loopback-only endpoint; otherwise launch with `--remote-debugging-address=127.0.0.1` after authorization.
4. Stage and syntax-check a complete owned runtime sibling, and stage only validated theme files; switch both while retaining verified backups.
5. Stop only the watcher whose PID, command, and start time match recorded state. Identity mismatch is an error and preserves state.
6. Inject, start a new watcher, and verify expected version/theme ID/fingerprint plus structural invariants.
7. Write new watcher state, cross one signal-masked commit point, and make the new files/state/watcher authoritative together.
8. Delete only verified backups as cleanup. Before the commit point, normal failure, `INT`, or `TERM` stops the new watcher, restores files, re-injects the previous payload, and restarts its watcher when the endpoint remains healthy.

If Codex already has the verified endpoint, apply hot-reloads. If it runs without that endpoint, require `--restart` after explicit authorization. A managed launcher uses `--prompt-restart`, which obtains confirmation at click time.

The watcher reinjects after renderer reloads while the endpoint exists. It is not a login item, LaunchAgent, or keep-alive service.

## Renderer mutation ownership

Use a namespaced `<style>` for each open Shadow Root and track every touched host. Prefer inherited vendor base tokens over per-row mutations. If a vendor cascade requires inline `!important`, snapshot the exact previous value and priority before the first mutation, retain that original snapshot across hot reloads, and restore it on removal. Never monkey-patch `attachShadow` or attempt to enter a closed root.

Dynamic panel hosts may mount and unmount while the watcher runs. Re-run idempotent Shadow setup during normal `ensure`, remove owned styles from disconnected hosts, and restore snapshots before dropping disconnected nodes. Cleanup order is: stop observer/timers, remove every owned Shadow style (including tracked disconnected hosts), restore inline snapshots, then remove document styles, root variables, and state. Owned `--cts-*` variables may be deleted directly; vendor variables and generic inline properties require exact restoration.

## Quit and relaunch semantics

The theme is runtime state. After `Command + Q`, opening the official Codex Dock item normally starts without the debugging endpoint and shows the official UI. This is expected, not lost theme data.

A managed launcher recreates the endpoint and watcher when the user opens it. Do not install a job that relaunches Codex after the user quits. Do not claim the custom launcher icon replaces the official running app identity.

## Launcher boundary

The launcher manager may create or update only a marker-owned user app. It must reject:

- The official `com.openai.*` bundle.
- Symlinked app paths.
- Existing app bundles without its managed marker.
- Missing executable, icon, config, or invalid signature.

Fully verify an existing managed bundle before staging an update. Stage and sign on the target volume, then transactionally replace only its real `Contents` directory while the stable app root/path remains in place. Only then prepare stable runtime/theme storage and perform final path/signature/marker verification; a failure restores and re-verifies the prior contents, or preserves the backup path for manual recovery instead of deleting the last good copy. Reject every launcher/theme/runtime/state overlap before mutation. `--restart-dock` is opt-in because it terminates and relaunches Dock; request authorization first. Never clear the entire Launch Services database.

Launcher installation writes beneath per-user application/runtime locations and `iconutil` may need macOS IconServices access. When Codex filesystem or service sandboxing blocks those operations, request a narrowly scoped outside-sandbox execution. Do not weaken target guards, signature checks, or ICNS round-trip verification as a workaround.

Read [macos-launcher.md](macos-launcher.md) for icon generation, cache behavior, question-mark diagnosis, and uninstall order.

## Removal lifecycle

`codex-theme.sh remove` stops the trusted recorded watcher using the injector path recorded in state and removes that state before attempting optional live renderer cleanup. If renderer cleanup cannot be trusted or fails, report partial removal and instruct the user to restart Codex; do not leave the watcher reinjecting.

`--restart-official` requires the same signature checks and explicit authorization, closes Codex, and opens the official app without debugging flags.

Launcher removal is separate. Unpin it first, then run the managed launcher remover with `--confirm`. Generated theme sources remain by default.

## Troubleshooting order

1. Run `bash scripts/codex-theme.sh status`.
2. Run both offline validations against the theme directory.
3. Run `verify --screenshot <file>` and inspect both JSON and the image.
4. Confirm the screenshot title/route; target ordering can change after restart.
5. Execute the route matrix from `visual-debugging.md`.
6. Compare installed runtime hashes/version with Skill source when hot apply and relaunch differ.
7. Inspect the logs printed by `status`.
8. Diagnose selector drift after Codex updates before changing safety checks.
9. Use `remove --restart-official` when the user requests a clean official session.

Do not treat a passing offline test as proof that the currently installed official app signature, live renderer, or Dock cache is healthy.
