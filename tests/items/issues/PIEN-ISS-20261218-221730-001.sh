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

# Only inspect the walkthroughs, not unrelated occurrences elsewhere.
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
    line="$(grep -n -m1 -E -- "$step" "$file")" \
      || test_fail "expected $file to contain refresh step: $step"
    line="${line%%:*}"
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

test_grep 'pi-skill-templates/agent-coordination/SYNC_PROTOCOL\.md#refreshing-an-external-project' \
  "$tmp/readme-section"

shared_phrases=(
  '`pien update` refreshes only the Pi-en tool (the CLI and the coordination lint scanner)'
  'does not update rules already copied into the coordination clone, pull coordination content, or update vendored `scripts/`'
  'With no arguments it only refreshes'
  '`--url` or `--ref` can also change `flake.nix`'
  'COMMIT@BRANCH'
  'bare `pien update` does not reuse the archive source'
  '`--repo OWNER/REPO` for a fork (the default is `u2up/pi-en`)'
  '`./scripts/pi-en-install-non-nix --prefix PREFIX` from the updated source root, using the same prefix'
  'Bubblewrap sandbox'
  'Node.js on `PATH`'
  'Nix-store `pien` shadows'
  'apply or selectively merge'
  '--repo-id ID'
)

for section in "$tmp/protocol-section" "$tmp/readme-section"; do
  # Match prose across wrapped lines without looking outside the subsection.
  normalized="$(tr '\n' ' ' <"$section" | tr -s ' ')"
  for phrase in "${shared_phrases[@]}"; do
    [[ "$normalized" == *"$phrase"* ]] \
      || test_fail "expected $section to contain phrase: $phrase"
  done

  assert_ordered "$section" \
    '^1\. Update the Pi-en tool' \
    '`pien update` requires `PI_EN_NIX_SHELL=1`' \
    '`nix flake update pi-en`' \
    'start a fresh project devshell' \
    'Outside Nix, `pien update` updates the installed prefix' \
    '`pien update --ref REF`' \
    '`--repo OWNER/REPO`' \
    '`pien update --artifact-url URL`' \
    '`./scripts/pi-en-install-non-nix --prefix PREFIX`' \
    'pien coord pull' \
    'pien coord rules upgrade --preview' \
    'selected Pi-en release or revision before linting' \
    '^[[:space:]]*pien coord lint --project-root \.$|`pien coord lint --project-root \.`'
done

printf 'PIEN-ISS-20261218-221730-001 passed\n'
