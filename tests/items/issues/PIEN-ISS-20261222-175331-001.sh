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

project="$work/project"
env_project="$work/env-project"
mkdir -p "$project" "$env_project"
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
  "Honor env project root" | tail -n 1)"
item_id="$(grep '^id: ' ".pi-en/coordination/$item_path" | sed 's/^id: //')"

# ---------------------------------------------------------------------------
# Default: nothing set. The project-local coordination layout derives
# <project> as the project root and reports the missing test there.
# ---------------------------------------------------------------------------
if pi-en-coord-lint \
  --coord-dir .pi-en/coordination \
  --repo-id pi-en >"$work/derived.out" 2>"$work/derived.err"; then
  test_fail "lint unexpectedly passed before the item test existed"
fi
grep -Fq "$project/tests/items/issues/$item_id.sh" "$work/derived.err" \
  || test_fail "derived default did not resolve the project-local tests/items root"

# ---------------------------------------------------------------------------
# PI_EN_COORD_PROJECT_ROOT is honored when set and --project-root is absent.
# The implementation repo has no item test; the environment project root does.
# ---------------------------------------------------------------------------
mkdir -p "$env_project/tests/items/issues"
cat >"$env_project/tests/items/issues/$item_id.sh" <<'EOF_TEST'
#!/usr/bin/env bash
set -euo pipefail
printf 'env project root item test ran\n'
EOF_TEST
chmod +x "$env_project/tests/items/issues/$item_id.sh"

export PI_EN_COORD_PROJECT_ROOT="$env_project"
pi-en-coord-lint \
  --coord-dir .pi-en/coordination \
  --repo-id pi-en >/dev/null

# Pointing the environment root at the implementation repo (no test) must
# fail there, proving the environment value -- not the derived default -- is
# used.
export PI_EN_COORD_PROJECT_ROOT="$project"
if pi-en-coord-lint \
  --coord-dir .pi-en/coordination \
  --repo-id pi-en >"$work/env.out" 2>"$work/env.err"; then
  test_fail "lint used the env project root but the item test is missing"
fi
grep -Fq "$project/tests/items/issues/$item_id.sh" "$work/env.err" \
  || test_fail "env project root was not used for tests/items lookup"

# ---------------------------------------------------------------------------
# An explicit --project-root stays authoritative over the environment value.
# ---------------------------------------------------------------------------
export PI_EN_COORD_PROJECT_ROOT="$project"
pi-en-coord-lint \
  --coord-dir .pi-en/coordination \
  --repo-id pi-en \
  --project-root "$env_project" >/dev/null

export PI_EN_COORD_PROJECT_ROOT="$env_project"
if pi-en-coord-lint \
  --coord-dir .pi-en/coordination \
  --repo-id pi-en \
  --project-root "$project" >/dev/null 2>&1; then
  test_fail "explicit --project-root was not authoritative over the env var"
fi

# ---------------------------------------------------------------------------
# Help documents the precedence.
# ---------------------------------------------------------------------------
PI_EN_COORD_PROJECT_ROOT= pi-en-coord-lint --help >"$work/help.txt" 2>&1
grep -q 'PI_EN_COORD_PROJECT_ROOT' "$work/help.txt" \
  || test_fail "lint help does not mention PI_EN_COORD_PROJECT_ROOT"

printf 'PIEN-ISS-20261222-175331-001 passed\n'
