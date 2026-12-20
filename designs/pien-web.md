# `pien web` source and Nix entry points

This design covers slice D of the `pien web` v1 specification: the source
checkout command, its locked runtime, and the Nix package boundary. The
read-only snapshot reader, pairing boundary, and HTML browser are described
by the `pien web` v1 specification note and are already on `main`. Non-Nix
packaging is a separate slice covered by INSTALL-001 that reuses the bundle
layout documented here.

## Command surface

```text
pien web [--coord-dir DIR] [--port PORT]
```

- The Bash wrapper `scripts/pi-en-web` owns argument parsing, help, and the
  coordination checkout resolution. It reuses `coord_resolve_dir` from
  `scripts/pi-en-coord-lib.sh`, so precedence stays explicit `--coord-dir`,
  `PI_EN_COORD_DIR`, then the ordinary `.pi-en/coordination` discovery.
- `--help` (and `pien help web`) print `web/usage.txt` with no Node check and
  no listener. Node is checked only when launching.
- `web/cli.mjs` validates that the resolved directory is a Git checkout with a
  commit, loads `web/browser.mjs` dynamically, and starts the loopback server
  on `127.0.0.1`. It prints the actual URL and one-time pairing code, and it
  stops cleanly on `SIGINT`/`SIGTERM`. Startup never installs or fetches
  packages.
- The command is outer-terminal only. `pien web` fails with an actionable
  diagnostic inside Pi's Bubblewrap sandbox, and `PIEN_AGENT` never selects a
  different runtime for it.
- Missing Node and occupied ports produce actionable errors without switching
  runtime or bind address.

## Source dependency setup

The Web app pins `markdown-it` and `yaml` in `web/package-lock.json`. A source
checkout installs them once:

```bash
npm ci --prefix web --ignore-scripts
```

`web/node_modules/` stays untracked. The server never runs `npm`, so an
unattended start cannot mutate the checkout or reach the network.

## Nix packaging

`flake.nix` exposes `pi-en.lib.mkPiEnWeb` and `pi-en.lib.mkWebNodeModules`:

- `mkWebNodeModules` uses `pkgs.importNpmLock.buildNodeModules` with
  `npmRoot = ./web`. `importNpmLock` reads the integrity hashes already in
  `web/package-lock.json`, so no separate `npmDepsHash` is required.
- `mkPiEnWeb` copies `web/` into a store path, replaces `node_modules` with a
  symlink to the locked build, and produces a `pi-en-web` wrapper that sets
  `PI_EN_WEB_ROOT`, `PI_EN_COORD_LIB`, and the pinned Node `PATH`.
- `mkPien` takes `includeWeb` (default `true`) and appends the `pi-en-web`
  wrapper to its runtime `PATH` only when enabled.
- `mkPiShell` includes the `pi-en-web` wrapper in its devshell `packages`, so
  inside `PI_EN_NIX_SHELL` the flake-pinned wrapper resolves before a host or
  non-Nix prefix install. The `pien` wrapper appends its own runtime path in
  that mode, so a packaged command the devshell omits falls through to the
  stale prefix install.
- `pi-core` and the `piCorePien` dispatcher pass `includeWeb = false`, so Web,
  Node, and `node_modules` are not members of `pi-core`, `mkRuntime`, or the
  Bubblewrap tools. `checks.pi-core-smoke` fails if `pi-en-web` leaks in.

`nix run .#pien -- web` therefore runs the flake-pinned runtime. The focused
`checks.pi-en-web-smoke` verifies `pien web --help` through the packaged
dispatcher.

## Pairing, expiry, and pull/reload

The pairing contract is unchanged from the HTML slice:

1. After binding, the server prints the URL and a cryptographically random
   one-time code. `GET /pair` serves a data-free form; `POST /pair` is the only
   mutation and requires the exact loopback `Host` and same-origin `Origin`.
2. A valid code reserves the single session and sets a host-only
   `HttpOnly; SameSite=Strict` cookie. The code expires after five minutes.
3. Protected pages re-read the committed `HEAD` on every request. An operator
   `pien coord pull` or local commit becomes visible on the next page reload
   without restarting the server. HTTP requests never change Git state.
4. Restarting the process invalidates the old session and code; there is no
   logout or persistence.

## Bundle layout for non-Nix packaging

`scripts/pi-en-build-release` is the documented, reproducible archive build
command. It packages the same content the Nix wrapper assembles, so the
non-Nix installer does not need `npm`:

```bash
./scripts/pi-en-build-release --fetch --output pi-en-release.tar.gz
```

`--fetch` runs `npm ci --prefix web --omit=dev --ignore-scripts` before
packaging; without it the locked dependencies must already be installed. The
archive layout is:

```text
web/
  usage.txt
  cli.mjs
  browser.mjs
  server.mjs
  snapshot.mjs
  pairing.mjs
  views.mjs
  package.json
  package-lock.json
  LICENSE.notices   # generated dependency license notices
  node_modules/     # locked, production dependencies only
```

The build excludes `web/test/` and any source-checkout `node_modules/.bin`
shims. `scripts/pi-en-web-license-notices.mjs` generates `LICENSE.notices` from
the installed packages so notices track the locked dependency set.

`scripts/pi-en-install-non-nix` copies `web/` under the managed share
directory, installs a `pi-en-web` wrapper that points `PI_EN_WEB_ROOT` at it,
and records every Web path in the install manifest so upgrades and uninstall
remove them. Both the source checkout and the Nix wrapper key off
`PI_EN_WEB_ROOT`, so the bundle needs no new resolution logic.

- `node_modules` contains only the production dependencies pinned in
  `web/package-lock.json` (`markdown-it` and `yaml` plus their transitive
  dependencies), and it ships license notices for every package.
- Node remains optional: an unbundled plain source install still installs the
  `pi-en-web` help entry point, reports a missing optional bundle with `npm ci`
  setup instructions, and preserves the core coordination and installer checks.
  Node is checked only when `pien web` launches.
- Downgrading to a payload without `web/` removes the managed bundle and
  wrapper, preserving unrelated commands and files.

## Covers

| Requirement | Coordination item |
|-------------|-------------------|
| CMD-028 | PIEN-FRQ-20260725-125507-001 |
| INSTALL-001 | PIEN-FRQ-20260701-182129-001 |
