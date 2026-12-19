#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
cd "$repo_root"
. tests/lib/test-helpers.sh

flake=flake.nix

# diffutils is now in the sandbox runtime, but patch is still devshell-only.
devshell_tools="$(sed -n '/^      mkDevShellTools = pkgs:/,/;$/p' "$flake")"
grep -qw patch <<<"$devshell_tools" || test_fail 'patch is missing from mkDevShellTools'
test_grep 'packages = (mkRuntime pkgs) ++ (mkDevShellTools pkgs) ++ \[' "$flake"

runtime_block="$(sed -n '/^      mkBehaviorRuntimeBase = pkgs:/,/;$/p; /^      mkRuntime = pkgs:/,/;$/p' "$flake")"
if grep -qw patch <<<"$runtime_block"; then
  test_fail 'patch was added to mkRuntime instead of devshell-only tooling'
fi

# README documents the smoke command contributors can run from a machine with
# Nix available.
test_grep 'diff diff3 patch' README.md
test_grep "nix develop --command bash -lc 'command -v diff diff3 patch'" README.md

if command -v nix >/dev/null 2>&1; then
  PI_EN_QUIET=1 nix develop --command bash -lc '
    set -euo pipefail
    command -v diff >/dev/null
    command -v diff3 >/dev/null
    command -v patch >/dev/null
  '
else
  test_note 'nix not available; static flake and README checks covered devshell tool declaration'
fi
