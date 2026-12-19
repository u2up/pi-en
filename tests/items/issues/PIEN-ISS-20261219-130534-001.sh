#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
cd "$repo_root"
. tests/lib/test-helpers.sh

runtime_block="$(sed -n '/^      mkRuntime = pkgs:/,/;$/p' flake.nix)"
grep -qw diffutils <<<"$runtime_block" || test_fail 'diffutils is missing from mkRuntime'
base_block="$(sed -n '/^      mkBehaviorRuntimeBase = pkgs:/,/;$/p' flake.nix)"
if grep -qw patch <<<"$runtime_block" || grep -qw patch <<<"$base_block"; then
  test_fail 'patch must remain devshell-only'
fi

if ! command -v nix >/dev/null 2>&1; then
  test_note 'nix not available; static runtime checks passed'
  exit 0
fi

# Use the packaged dispatcher and its compiled sandbox PATH, not the
# devshell's commands or extra sandbox paths inherited from the caller.
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
env -u PI_EN_INSIDE_SANDBOX -u PI_EN_NIX_SHELL -u PI_EN_BWRAP_EXTRA_PATH \
  -u PI_EN_COORD_DIR -u PI_EN_COORD_REMOTE \
  PI_EN_BWRAP_PROJECT_ROOT="$tmpdir" PI_EN_BWRAP_EPHEMERAL_HOME=1 \
  PI_EN_BWRAP_HOST_AGENT_DIR="$tmpdir" PI_EN_BWRAP_IMPORT_GIT_CONFIG=0 \
  nix --extra-experimental-features 'nix-command flakes' run .#pien -- \
  shell --agent pi --runtime auto -- -c '
    set -eu
    test "$PI_EN_INSIDE_SANDBOX" = 1
    for tool in diff diff3 cmp; do
      if ! tool_path="$(command -v "$tool")"; then
        echo "$tool is missing from the sandbox PATH" >&2
        exit 1
      fi
      case "$tool_path" in
        /nix/store/*-diffutils-*/bin/"$tool") printf "%s\n" "$tool_path" ;;
        *) echo "$tool did not resolve from Nix diffutils: $tool_path" >&2; exit 1 ;;
      esac
    done
    diff -q /dev/null /dev/null
  '
