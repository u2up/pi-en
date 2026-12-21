#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"

# The flake contract is the regression guard: mkPiShell must expose the
# flake-pinned pi-en-web in its devshell package list so it wins PATH
# resolution ahead of a host or non-Nix prefix install.
bash "$repo_root/tests/flake-package-boundary.sh"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
mkdir -p "$tmp_dir/support" "$tmp_dir/prefix-bin" "$tmp_dir/devshell-bin"

# Nix embeds the dispatcher as a single file, so no sibling pi-en-web exists
# next to it and resolve_command falls through to PATH.
cp "$repo_root/scripts/pien" "$tmp_dir/support/pien"

# The stale install from the report: an incomplete prefix pi-en-web.
cat >"$tmp_dir/prefix-bin/pi-en-web" <<'STUB'
#!/usr/bin/env bash
echo 'prefix pi-en-web ran' >&2
exit 3
STUB
# The flake-pinned wrapper the devshell now exposes.
cat >"$tmp_dir/devshell-bin/pi-en-web" <<'STUB'
#!/usr/bin/env bash
echo 'flake-pinned pi-en-web ran'
STUB
chmod +x "$tmp_dir/prefix-bin/pi-en-web" "$tmp_dir/devshell-bin/pi-en-web"

# Model `nix develop .#agent`: the devshell packages are earlier on PATH, and
# the mkPien wrapper appends its packaged runtime path in NIX_SHELL mode.
if ! PI_EN_NIX_SHELL=1 PI_EN_INSIDE_SANDBOX=0 \
  PATH="$tmp_dir/devshell-bin:$tmp_dir/prefix-bin:$PATH" \
  bash "$tmp_dir/support/pien" web >"$tmp_dir/out" 2>&1; then
  echo 'pien web did not reach the flake-pinned pi-en-web' >&2
  cat "$tmp_dir/out" >&2
  exit 1
fi
grep -Fq 'flake-pinned pi-en-web ran' "$tmp_dir/out"

# Without the devshell package the stale prefix install still validates the
# simulation: it is the shadowing case the fix removes.
if PI_EN_NIX_SHELL=1 PI_EN_INSIDE_SANDBOX=0 \
  PATH="$tmp_dir/prefix-bin:$PATH" \
  bash "$tmp_dir/support/pien" web >"$tmp_dir/shadow-out" 2>&1; then
  echo 'expected the shadowing prefix stub to run' >&2
  exit 1
fi
grep -Fq 'prefix pi-en-web ran' "$tmp_dir/shadow-out"

printf 'flake-pinned pi-en-web devshell resolution tests passed\n'
