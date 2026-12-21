#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
# shellcheck source=../../lib/test-helpers.sh
. "$repo_root/tests/lib/test-helpers.sh"

export PI_EN_COORD_LIB="$repo_root/scripts/pi-en-coord-lib.sh"
export PI_EN_COORD_TEMPLATE_DIR="$repo_root/pi-skill-templates/agent-coordination"
export PATH="$repo_root/scripts:$PATH"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
mkdir -p "$HOME" "$tmp/project"
git config --global user.name "Coordination Test"
git config --global user.email "coordination-test@example.invalid"
unset PI_EN_COORD_REMOTE PI_EN_COORD_WORKSPACE PI_EN_COORD_DIR \
  PI_EN_COORD_AGENT_ID PI_EN_COORD_PROJECT PI_EN_COORD_PROJECT_KEY \
  PI_EN_COORD_ROLE PI_EN_COORD_INTEGRATION_BASE

cd "$tmp/project"
git init -q
git symbolic-ref HEAD refs/heads/main
git config user.name "Coordination Test"
git config user.email "coordination-test@example.invalid"
printf 'base\n' >base.txt
git add base.txt
git commit -q -m "Base commit"
base_commit="$(git rev-parse HEAD)"

pi-en-coord-init \
  --root "$tmp/remotes" \
  --project pi-en \
  --agent-id agent-a \
  --dir .pi-en/coordination >/dev/null
export PI_EN_COORD_REPO_ID=pi-en
coord_dir=".pi-en/coordination"

mkdir -p tests/items/issues
make_item_test() {
  cat >"tests/items/issues/$1.sh" <<EOF_TEST
#!/usr/bin/env bash
set -euo pipefail
printf '$1 passed\\n'
EOF_TEST
  chmod +x "tests/items/issues/$1.sh"
}

new_item() {
  pi-en-coord-new --coord-dir "$coord_dir" --type issue "$1" | tail -n 1
}

claim_item() {
  pi-en-coord-claim --coord-dir "$coord_dir" --agent-id agent-a \
    --role developer "$1" >/dev/null
}

item_status() {
  grep '^status: ' "$coord_dir/$1" | sed 's/^status: //'
}

# ---------------------------------------------------------------------------
# Direct mode: the done reference is on the integration base, so no
# integration data is recorded and close is unchanged.
# ---------------------------------------------------------------------------
direct_path="$(new_item "Direct lifecycle")"
direct_id="$(basename "$direct_path" .yaml)"
make_item_test "$direct_id"
claim_item "$direct_id"

direct_done="$(pi-en-coord-done --coord-dir "$coord_dir" --agent-id agent-a \
  --role developer --result "Direct done." "$direct_id" | tail -n 1)"
if grep -q '^integration_required:' "$coord_dir/$direct_done"; then
  test_fail "direct-mode done recorded integration data"
fi
if grep -q '^implementation_tree:' "$coord_dir/$direct_done"; then
  test_fail "direct-mode done recorded an implementation tree"
fi
pi-en-coord-review --coord-dir "$coord_dir" --agent-id reviewer-a \
  --role reviewer --pass "$direct_id" >/dev/null
PI_EN_COORD_ROLE=tester pi-en-coord-verify --coord-dir "$coord_dir" \
  --agent-id tester-a --pass "$direct_id" >/dev/null
direct_closed="$(pi-en-coord-close --coord-dir "$coord_dir" --agent-id tester-a \
  --role tester "$direct_id" | tail -n 1)"
test_eq "closed" "$(item_status "$direct_closed")" "direct item status"

# ---------------------------------------------------------------------------
# Two-phase lifecycle: an issue branch diverges from the base, so integration
# is required. The prepared tree equals the verified tree, so review and
# verification carry; close is blocked until the land.
# ---------------------------------------------------------------------------
carry_path="$(new_item "Carry lifecycle")"
carry_id="$(basename "$carry_path" .yaml)"
make_item_test "$carry_id"
claim_item "$carry_id"

git checkout -q -b "issue/$carry_id"
printf 'carry\n' >carry.txt
git add carry.txt
git commit -q -m "Carry work"
carry_tree="$(git rev-parse HEAD^{tree})"

carry_done="$(pi-en-coord-done --coord-dir "$coord_dir" --agent-id agent-a \
  --role developer --result "Carry done." "$carry_id" | tail -n 1)"
test_grep '^integration_required: true$' "$coord_dir/$carry_done"
test_grep "^implementation_tree: $carry_tree\$" "$coord_dir/$carry_done"

pi-en-coord-review --coord-dir "$coord_dir" --agent-id reviewer-a \
  --role reviewer --pass "$carry_id" >/dev/null
PI_EN_COORD_ROLE=tester pi-en-coord-verify --coord-dir "$coord_dir" \
  --agent-id tester-a --pass "$carry_id" >/dev/null

pi-en-coord-integrate --coord-dir "$coord_dir" --agent-id integrator-a \
  --role developer --base main --base-commit "$base_commit" \
  --prepared-commit "$(git rev-parse HEAD)" --prepared-tree "$carry_tree" \
  "$carry_id" >/dev/null
test_grep '^integration_carried: true$' "$coord_dir/$carry_done"
test_grep '^reviewed: true$' "$coord_dir/$carry_done"
test_grep '^verified: true$' "$coord_dir/$carry_done"

if pi-en-coord-close --coord-dir "$coord_dir" --agent-id tester-a \
  --role tester "$carry_id" >/dev/null 2>&1; then
  test_fail "close succeeded before the integration land"
fi

pi-en-coord-integrate --coord-dir "$coord_dir" --agent-id integrator-a \
  --role developer --land --landed-commit "$(git rev-parse HEAD)" \
  "$carry_id" >/dev/null
test_grep '^integration_landed: true$' "$coord_dir/$carry_done"
carry_closed="$(pi-en-coord-close --coord-dir "$coord_dir" --agent-id tester-a \
  --role tester "$carry_id" | tail -n 1)"
test_eq "closed" "$(item_status "$carry_closed")" "carry item status"

# ---------------------------------------------------------------------------
# Two-phase lifecycle with a changed integration tree: review and verification
# reset, the integration gate must run again, then the land unblocks close.
# ---------------------------------------------------------------------------
changed_path="$(new_item "Changed lifecycle")"
changed_id="$(basename "$changed_path" .yaml)"
make_item_test "$changed_id"
claim_item "$changed_id"

git checkout -q main
git checkout -q -b "issue/$changed_id"
printf 'changed\n' >changed.txt
git add changed.txt
git commit -q -m "Changed work"

changed_done="$(pi-en-coord-done --coord-dir "$coord_dir" --agent-id agent-a \
  --role developer --result "Changed done." "$changed_id" | tail -n 1)"
pi-en-coord-review --coord-dir "$coord_dir" --agent-id reviewer-a \
  --role reviewer --pass "$changed_id" >/dev/null
PI_EN_COORD_ROLE=tester pi-en-coord-verify --coord-dir "$coord_dir" \
  --agent-id tester-a --pass "$changed_id" >/dev/null

base_tree="$(git rev-parse 'main^{tree}')"
pi-en-coord-integrate --coord-dir "$coord_dir" --agent-id integrator-a \
  --role developer --base main --base-commit "$base_commit" \
  --prepared-commit "$(git rev-parse HEAD)" --prepared-tree "$base_tree" \
  "$changed_id" >/dev/null
test_grep '^integration_carried: false$' "$coord_dir/$changed_done"
test_grep '^reviewed: false$' "$coord_dir/$changed_done"
test_grep '^verified: false$' "$coord_dir/$changed_done"
if pi-en-coord-close --coord-dir "$coord_dir" --agent-id tester-a \
  --role tester "$changed_id" >/dev/null 2>&1; then
  test_fail "close succeeded with a reset integration gate"
fi

pi-en-coord-review --coord-dir "$coord_dir" --agent-id reviewer-a \
  --role reviewer --pass "$changed_id" >/dev/null
PI_EN_COORD_ROLE=tester pi-en-coord-verify --coord-dir "$coord_dir" \
  --agent-id tester-a --pass "$changed_id" >/dev/null
pi-en-coord-integrate --coord-dir "$coord_dir" --agent-id integrator-a \
  --role developer --land --landed-commit "$(git rev-parse HEAD)" \
  "$changed_id" >/dev/null
changed_closed="$(pi-en-coord-close --coord-dir "$coord_dir" --agent-id tester-a \
  --role tester "$changed_id" | tail -n 1)"
test_eq "closed" "$(item_status "$changed_closed")" "changed item status"

# ---------------------------------------------------------------------------
# Lint enforces the completion metric for both modes.
# ---------------------------------------------------------------------------
pi-en-coord-lint --coord-dir "$coord_dir" --project-root . >/dev/null

sed -i 's/^integration_landed: true$/integration_landed: false/' "$coord_dir/$changed_closed"
if pi-en-coord-lint --coord-dir "$coord_dir" --project-root . >/dev/null 2>&1; then
  test_fail "lint accepted a closed item without the integration land"
fi
sed -i 's/^integration_landed: false$/integration_landed: true/' "$coord_dir/$changed_closed"
pi-en-coord-lint --coord-dir "$coord_dir" --project-root . >/dev/null

# ---------------------------------------------------------------------------
# Regression: an explicit `integration_required: false` on a closed
# direct-mode item must not be read as truthy. The value is normalized through
# the case map, so seed a done item with `reviewed: false` to populate the map
# exactly as production repositories do.
# ---------------------------------------------------------------------------
seed_path="$(new_item "Unreviewed seed")"
seed_id="$(basename "$seed_path" .yaml)"
make_item_test "$seed_id"
claim_item "$seed_id"
pi-en-coord-done --coord-dir "$coord_dir" --agent-id agent-a \
  --role developer --result "Seed done, still unreviewed." "$seed_id" >/dev/null

sed -i 's/^status: closed$/status: closed\nintegration_required: false/' \
  "$coord_dir/$direct_closed"
test_grep '^integration_required: false$' "$coord_dir/$direct_closed"
pi-en-coord-lint --coord-dir "$coord_dir" --project-root . >/dev/null

printf 'PIEN-ISS-20261221-194522-001 passed\n'
