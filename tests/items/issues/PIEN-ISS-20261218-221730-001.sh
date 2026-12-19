#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
cd "$repo_root"
. tests/lib/test-helpers.sh

protocol="pi-skill-templates/agent-coordination/SYNC_PROTOCOL.md"
readme="README.md"

test_file_exists "$protocol"
test_file_exists "$readme"

# Canonical protocol owns one refresh subsection; the README cross-references
# the same anchor so the two surfaces cannot silently diverge.
test_grep '^### Refreshing an external project$' "$protocol"
test_grep '^#### Refreshing coordination tooling$' "$readme"
test_grep 'pi-skill-templates/agent-coordination/SYNC_PROTOCOL.md#refreshing-an-external-project' \
  "$readme"

# Match across wrapped lines so the 72/80-column reflow does not matter.
assert_contains_phrase() {
  local phrase path normalized
  phrase="$1"
  path="$2"
  normalized="$(tr '\n' ' ' <"$path" | tr -s ' ')"
  printf '%s\n' "$normalized" | grep -Fq -- "$phrase" \
    || test_fail "expected $path to contain phrase: $phrase"
}

# The tool-only limitation and the caveats must be stated on both surfaces.
shared_phrases=(
  '`pien update` refreshes only the Pi-en tool (the CLI and the coordination lint scanner)'
  'PI_EN_NIX_SHELL=1'
  'nix flake update pi-en'
  'COMMIT@BRANCH'
  'Bubblewrap sandbox'
  'Node.js on `PATH`'
  'vendored `scripts/`'
  'Nix-store `pien` shadows'
)
for surface in "$protocol" "$readme"; do
  for phrase in "${shared_phrases[@]}"; do
    assert_contains_phrase "$phrase" "$surface"
  done
done

# The ordered refresh sequence must appear in the same order in each surface.
extract_section() {
  local file heading out marks
  file="$1"
  heading="$2"
  out="$3"
  marks="${heading%% *}"
  awk -v heading="$heading" -v marks="$marks" '
    $0 == heading { keep = 1 }
    keep && $0 != heading && $0 ~ /^#+ / {
      line_marks = $0
      sub(/ .*/, "", line_marks)
      if (length(line_marks) <= length(marks)) { exit }
    }
    keep { print }
  ' "$file" >"$out"
}

assert_ordered() {
  local file prev line step
  file="$1"
  shift
  prev=0
  for step in "$@"; do
    line="$(grep -n -F -- "$step" "$file" | head -n1 | cut -d: -f1)"
    [ -n "$line" ] || test_fail "expected $file to contain refresh step: $step"
    [ "$line" -gt "$prev" ] || test_fail "refresh step out of order in $file: $step"
    prev="$line"
  done
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

extract_section "$protocol" '### Refreshing an external project' \
  "$tmp/protocol-section"
extract_section "$readme" '#### Refreshing coordination tooling' \
  "$tmp/readme-section"

for section in "$tmp/protocol-section" "$tmp/readme-section"; do
  test_file_exists "$section"
  assert_ordered "$section" \
    'pien coord pull' \
    'pien coord rules upgrade --preview' \
    'pien coord lint'
done

printf 'PIEN-ISS-20261218-221730-001 passed\n'
