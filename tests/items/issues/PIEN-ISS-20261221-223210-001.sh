#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
# shellcheck source=../../lib/test-helpers.sh
. "$repo_root/tests/lib/test-helpers.sh"

export PI_EN_COORD_LIB="$repo_root/scripts/pi-en-coord-lib.sh"
export PI_EN_COORD_TEMPLATE_DIR="$repo_root/pi-skill-templates/agent-coordination"
export PATH="$repo_root/scripts:$PATH"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

export HOME="$work/home"
mkdir -p "$HOME"
git config --global user.name "Coordination Test"
git config --global user.email "coordination-test@example.invalid"
unset PI_EN_COORD_REMOTE PI_EN_COORD_WORKSPACE PI_EN_COORD_DIR \
  PI_EN_COORD_AGENT_ID PI_EN_COORD_PROJECT PI_EN_COORD_PROJECT_KEY \
  PI_EN_COORD_ROLE PI_EN_COORD_PROJECT_ROOT PI_EN_COORD_LINT_ROOT_ISSUES \
  PI_EN_COORD_LINT_CACHE_DIR PI_EN_COORD_LINT_CACHE_DEBUG \
  PI_EN_COORD_LINT_CACHE PI_EN_COORD_LINT_VERSION_SALT

# ---------------------------------------------------------------------------
# Project-local layout: coordination lives at <project>/.pi-en/coordination.
# The default project root must be <project>, not <project>/.pi-en, so item
# tests resolve under <project>/tests/items.
# ---------------------------------------------------------------------------
project="$work/project"
mkdir -p "$project"
cd "$project"
git init -q
git symbolic-ref HEAD refs/heads/main
git config user.name "Coordination Test"
git config user.email "coordination-test@example.invalid"
printf 'base\n' >base.txt
git add base.txt
git commit -q -m "Base commit"

pi-en-coord-init \
  --root "$work/remotes" \
  --project pi-en \
  --agent-id agent-a \
  --dir .pi-en/coordination >/dev/null
export PI_EN_COORD_REPO_ID=pi-en

item_path="$(pi-en-coord-new \
  --coord-dir .pi-en/coordination \
  --type issue \
  "Project-local default project root" | tail -n 1)"
item_id="$(grep '^id: ' ".pi-en/coordination/$item_path" | sed 's/^id: //')"

# Before the item test exists, lint must look under <project>/tests/items and
# report the missing test there, not under <project>/.pi-en/tests/items.
if pi-en-coord-lint \
  --coord-dir .pi-en/coordination \
  --repo-id pi-en >"$work/missing.out" 2>"$work/missing.err"; then
  test_fail "lint unexpectedly passed before the item test existed"
fi
grep -Fq "$project/tests/items/issues/$item_id.sh" "$work/missing.err" \
  || test_fail "lint did not resolve the project-local tests/items root"
if grep -Fq "$project/.pi-en/tests/items" "$work/missing.err"; then
  test_fail "lint resolved tests/items under the coordination dir parent"
fi

mkdir -p tests/items/issues
cat >"tests/items/issues/$item_id.sh" <<'EOF_TEST'
#!/usr/bin/env bash
set -euo pipefail
printf 'item test ran\n'
EOF_TEST
chmod +x "tests/items/issues/$item_id.sh"

# With the item test present, the derived default reports no false failures.
pi-en-coord-lint --coord-dir .pi-en/coordination --repo-id pi-en >/dev/null

# An explicit --project-root stays authoritative even when it breaks the item
# test lookup.
empty_project="$work/empty-project"
mkdir -p "$empty_project"
if pi-en-coord-lint \
  --coord-dir .pi-en/coordination \
  --repo-id pi-en \
  --project-root "$empty_project" >/dev/null 2>&1; then
  test_fail "explicit --project-root was not authoritative"
fi

# Help documents the derived default.
pi-en-coord-lint --help >"$work/help.txt" 2>&1
grep -q 'derived from the coordination dir' "$work/help.txt" \
  || test_fail "lint help does not describe the derived default project root"

# ---------------------------------------------------------------------------
# Fallback layout: coordination checkout not under a .pi-en/coordination
# suffix must fall back to the coordination dir's parent.
# ---------------------------------------------------------------------------
plain="$work/plain"
mkdir -p "$plain"
cp -R "$project/.pi-en/coordination" "$plain/coordination"
mkdir -p "$plain/tests/items/issues"
cat >"$plain/tests/items/issues/$item_id.sh" <<'EOF_TEST'
#!/usr/bin/env bash
set -euo pipefail
printf 'fallback item test ran\n'
EOF_TEST
chmod +x "$plain/tests/items/issues/$item_id.sh"

pi-en-coord-lint --coord-dir "$plain/coordination" --repo-id pi-en >/dev/null

printf 'PIEN-ISS-20261221-223210-001 passed\n'
