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
  PI_EN_COORD_ROLE PI_EN_COORD_REPO_ID PI_EN_COORD_INTEGRATION_BASE

cd "$tmp/project"
git init -q
git symbolic-ref HEAD refs/heads/main
git config user.name "Coordination Test"
git config user.email "coordination-test@example.invalid"
printf 'base\n' >base.txt
git add base.txt
git commit -q -m "Base commit"

git init -q --bare "$tmp/origin.git"
git remote add origin "$tmp/origin.git"
git push -q -u origin main
git --git-dir="$tmp/origin.git" symbolic-ref HEAD refs/heads/main
base_commit="$(git rev-parse HEAD)"

git clone -q "$tmp/origin.git" "$tmp/advancer"
git -C "$tmp/advancer" config user.name "Coordination Test"
git -C "$tmp/advancer" config user.email "coordination-test@example.invalid"

pi-en-coord-init \
  --root "$tmp/remotes" \
  --project pi-en \
  --repo-id pi-en \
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
  pi-en-coord-new --coord-dir "$coord_dir" --repo-id pi-en "$1" | tail -n 1
}

claim_item() {
  pi-en-coord-claim --coord-dir "$coord_dir" --repo-id pi-en --agent-id agent-a \
    --role developer "$1" >/dev/null
}

item_path_for() {
  local id="$1"
  find "$coord_dir/repos/pi-en/issues" -type f -name "$id.yaml" | head -n 1
}

item_status() {
  grep '^status: ' "$(item_path_for "$1")" | sed 's/^status: //'
}

item_field() {
  sed -n "s/^$2: //p" "$(item_path_for "$1")" | head -n 1
}

gate_item() {
  pi-en-coord-review --coord-dir "$coord_dir" --repo-id pi-en --agent-id reviewer-a \
    --role reviewer --pass "$1" >/dev/null
  PI_EN_COORD_ROLE=tester pi-en-coord-verify --coord-dir "$coord_dir" --repo-id pi-en \
    --agent-id tester-a --pass "$1" >/dev/null
}

prepare_item() {
  local id="$1" base_commit="$2"
  pi-en-coord-integrate --coord-dir "$coord_dir" --repo-id pi-en --agent-id integrator-a \
    --role developer --base main --base-commit "$base_commit" \
    --prepared-commit "$(git rev-parse HEAD)" \
    --prepared-tree "$(git rev-parse HEAD^{tree})" "$id" >/dev/null
}

land_item() {
  pi-en-coord-integrate --coord-dir "$coord_dir" --repo-id pi-en --agent-id integrator-a \
    --role developer --land --project-dir "$tmp/project" --remote origin "$@"
}

advance_main() {
  local file="$1" content="$2"
  git -C "$tmp/advancer" pull -q --rebase origin main >/dev/null 2>&1
  printf '%s\n' "$content" >"$tmp/advancer/$file"
  git -C "$tmp/advancer" add "$file"
  git -C "$tmp/advancer" commit -q -m "Advance $file"
  git -C "$tmp/advancer" push -q origin main
}

remote_main() {
  git --git-dir="$tmp/origin.git" rev-parse main
}

# ---------------------------------------------------------------------------
# Real land on a freshly prepared candidate: the prepared commit advances the
# base with a compare-and-swap push and the item records the actual landed
# commit, so a caller-supplied --landed-commit is no longer trusted.
# ---------------------------------------------------------------------------
fresh_path="$(new_item "Fresh land")"
fresh_id="$(basename "$fresh_path" .yaml)"
make_item_test "$fresh_id"
claim_item "$fresh_id"

git checkout -q -b "issue/$fresh_id"
printf 'fresh\n' >fresh.txt
git add fresh.txt
git commit -q -m "Fresh work"
fresh_commit="$(git rev-parse HEAD)"

pi-en-coord-done --coord-dir "$coord_dir" --repo-id pi-en --agent-id agent-a \
  --role developer --result "Fresh done." "$fresh_id" >/dev/null
test_grep '^integration_required: true$' "$(item_path_for "$fresh_id")"
gate_item "$fresh_id"
prepare_item "$fresh_id" "$base_commit"
test_grep '^integration_carried: true$' "$(item_path_for "$fresh_id")"
test_grep '^reviewed: true$' "$(item_path_for "$fresh_id")"

land_item "$fresh_id" >/dev/null
test_grep '^integration_landed: true$' "$(item_path_for "$fresh_id")"
test_eq "$fresh_commit" "$(item_field "$fresh_id" integration_landed_commit)" \
  "fresh land recorded the actual landed commit"
test_eq "$fresh_commit" "$(remote_main)" "fresh land advanced the base atomically"

# ---------------------------------------------------------------------------
# A stale land re-prepares onto the moved base and lands when the candidate
# diff is unchanged, carrying the implementation review and verification.
# ---------------------------------------------------------------------------
stale_path="$(new_item "Stale carry land")"
stale_id="$(basename "$stale_path" .yaml)"
make_item_test "$stale_id"
claim_item "$stale_id"

git checkout -q main
git checkout -q -b "issue/$stale_id"
printf 'stale\n' >stale.txt
git add stale.txt
git commit -q -m "Stale work"
stale_base_commit="$(git rev-parse main)"
stale_commit="$(git rev-parse HEAD)"

pi-en-coord-done --coord-dir "$coord_dir" --repo-id pi-en --agent-id agent-a \
  --role developer --result "Stale done." "$stale_id" >/dev/null
gate_item "$stale_id"
prepare_item "$stale_id" "$stale_base_commit"

advance_main "stale-other.txt" "other writer"

land_item "$stale_id" >/dev/null
test_grep '^integration_landed: true$' "$(item_path_for "$stale_id")"
test_grep '^integration_carried: true$' "$(item_path_for "$stale_id")"
test_grep '^reviewed: true$' "$(item_path_for "$stale_id")"
test_grep '^verified: true$' "$(item_path_for "$stale_id")"
stale_landed="$(item_field "$stale_id" integration_landed_commit)"
test_eq "$stale_landed" "$(remote_main)" "stale land advanced the remote base"
if [ "$stale_landed" = "$stale_commit" ]; then
  test_fail "stale land kept the pre-move prepared commit"
fi
git --git-dir="$tmp/origin.git" cat-file -e "main:stale-other.txt" \
  || test_fail "stale land lost the other writer's commit"
git --git-dir="$tmp/origin.git" cat-file -e "main:stale.txt" \
  || test_fail "stale land lost the candidate change"

# ---------------------------------------------------------------------------
# A stale land whose candidate diff changed re-prepares, resets the
# integration gate, and refuses to land until review and verification run
# again.
# ---------------------------------------------------------------------------
changed_path="$(new_item "Stale reset land")"
changed_id="$(basename "$changed_path" .yaml)"
make_item_test "$changed_id"
claim_item "$changed_id"

git checkout -q main
git checkout -q -b "issue/$changed_id"
printf 'shared\n' >dup.txt
git add dup.txt
git commit -q -m "Duplicate work"

pi-en-coord-done --coord-dir "$coord_dir" --repo-id pi-en --agent-id agent-a \
  --role developer --result "Changed done." "$changed_id" >/dev/null
gate_item "$changed_id"
prepare_item "$changed_id" "$(git rev-parse main)"

advance_main "dup.txt" "shared"

changed_land_rc=0
land_item "$changed_id" >/dev/null 2>&1 || changed_land_rc=$?
test_eq "3" "$changed_land_rc" "changed re-prepare signals the gate must re-run"
test_grep '^integration_landed: false$' "$(item_path_for "$changed_id")"
test_grep '^integration_carried: false$' "$(item_path_for "$changed_id")"
test_grep '^reviewed: false$' "$(item_path_for "$changed_id")"
test_grep '^verified: false$' "$(item_path_for "$changed_id")"

if pi-en-coord-close --coord-dir "$coord_dir" --repo-id pi-en --agent-id tester-a \
  --role tester "$changed_id" >/dev/null 2>&1; then
  test_fail "close succeeded with a reset integration gate"
fi

gate_item "$changed_id"
land_item "$changed_id" >/dev/null
test_grep '^integration_landed: true$' "$(item_path_for "$changed_id")"

# ---------------------------------------------------------------------------
# The optional landing lease serializes the land, expires, and is released
# afterwards. A held lease blocks the land; an expired lease is reclaimed.
# ---------------------------------------------------------------------------
lease_path="$(new_item "Lease land")"
lease_id="$(basename "$lease_path" .yaml)"
make_item_test "$lease_id"
claim_item "$lease_id"

git checkout -q main
git checkout -q -b "issue/$lease_id"
printf 'lease\n' >lease.txt
git add lease.txt
git commit -q -m "Lease work"

pi-en-coord-done --coord-dir "$coord_dir" --repo-id pi-en --agent-id agent-a \
  --role developer --result "Lease done." "$lease_id" >/dev/null
gate_item "$lease_id"
prepare_item "$lease_id" "$(git rev-parse main)"

lease_file="$coord_dir/.pi-en-landing-lease"
now="$(date -u +%s)"
cat >"$lease_file" <<EOF_LEASE
holder=agent-b
acquired=$now
expires=$((now + 300))
EOF_LEASE

if land_item --lease "$lease_id" >"$tmp/lease.out" 2>"$tmp/lease.err"; then
  test_fail "land succeeded while another agent held the landing lease"
fi
test_grep "landing lease is held by another agent" "$tmp/lease.err"
test_grep '^integration_landed: false$' "$(item_path_for "$lease_id")"

cat >"$lease_file" <<EOF_LEASE
holder=agent-b
acquired=$((now - 600))
expires=$((now - 300))
EOF_LEASE

land_item --lease "$lease_id" >/dev/null
test_grep '^integration_landed: true$' "$(item_path_for "$lease_id")"
[ ! -e "$lease_file" ] || test_fail "landing lease was not released after the land"

# ---------------------------------------------------------------------------
# A real two-writer landing-lease acquire race. Both clones publish their own
# lease commit against the same base; only one push wins. The loser must
# recover from the add/add conflict on the lease file instead of leaving a
# stopped rebase that wedges every later pull.
# ---------------------------------------------------------------------------
lease_race_origin="$tmp/lease-race-origin.git"
lease_race_seed="$tmp/lease-race-seed"
lease_race_a="$tmp/lease-race-a"
lease_race_b="$tmp/lease-race-b"
git init -q --bare "$lease_race_origin"
git init -q "$lease_race_seed"
git -C "$lease_race_seed" symbolic-ref HEAD refs/heads/main
git -C "$lease_race_seed" config user.name "Coordination Test"
git -C "$lease_race_seed" config user.email "coordination-test@example.invalid"
printf 'seed\n' >"$lease_race_seed/seed.txt"
git -C "$lease_race_seed" add seed.txt
git -C "$lease_race_seed" commit -q -m "Lease race seed"
git -C "$lease_race_seed" remote add origin "$lease_race_origin"
git -C "$lease_race_seed" push -q -u origin main
git --git-dir="$lease_race_origin" symbolic-ref HEAD refs/heads/main
git clone -q "$lease_race_origin" "$lease_race_a"
git clone -q "$lease_race_origin" "$lease_race_b"
for clone in "$lease_race_a" "$lease_race_b"; do
  git -C "$clone" config user.name "Coordination Test"
  git -C "$clone" config user.email "coordination-test@example.invalid"
done

# Both writers prepare a lease commit on the same base, as if they raced.
race_now="$(date -u +%s)"
for pair in "$lease_race_a=agent-a" "$lease_race_b=agent-b"; do
  clone="${pair%%=*}"
  who="${pair##*=}"
  cat >"$clone/.pi-en-landing-lease" <<EOF_LEASE
holder=$who
acquired=$race_now
expires=$((race_now + 300))
EOF_LEASE
  git -C "$clone" add .pi-en-landing-lease
  git -C "$clone" commit -q -m "Acquire landing lease"
done
# agent-a wins the coordination push; agent-b holds a losing local commit.
git -C "$lease_race_a" push -q origin main

lease_race_rc=0
( . "$PI_EN_COORD_LIB"; coord_land_lease_acquire "$lease_race_b" agent-b 300 ) \
  >/dev/null 2>&1 || lease_race_rc=$?
test_eq "1" "$lease_race_rc" "losing lease writer observes the winner"
[ ! -d "$lease_race_b/.git/rebase-merge" ] \
  || test_fail "lease contention left a stopped rebase-merge"
[ ! -d "$lease_race_b/.git/rebase-apply" ] \
  || test_fail "lease contention left a stopped rebase-apply"
test_eq "" "$(git -C "$lease_race_b" status --porcelain)" \
  "lease contention left a clean checkout"
git -C "$lease_race_b" pull -q --rebase \
  || test_fail "lease contention wedged the coordination checkout"
test_eq "agent-a" "$(sed -n 's/^holder=//p' "$lease_race_b/.pi-en-landing-lease")" \
  "losing lease writer read the winner's lease"

# The winner releases the lease so the shared checkout is clean again.
( . "$PI_EN_COORD_LIB"; coord_land_lease_release "$lease_race_a" agent-a ) \
  >/dev/null 2>&1 || true
git -C "$lease_race_b" pull -q --rebase >/dev/null 2>&1 \
  || test_fail "coordination checkout unusable after lease release"
test_eq "" "$(git -C "$lease_race_b" ls-files .pi-en-landing-lease)" \
  "winner released the landing lease"

# ---------------------------------------------------------------------------
# Completion metric enforcement and close for the real-land items.
# ---------------------------------------------------------------------------
for id in "$fresh_id" "$stale_id" "$changed_id" "$lease_id"; do
  closed="$(pi-en-coord-close --coord-dir "$coord_dir" --repo-id pi-en \
    --agent-id tester-a --role tester "$id" | tail -n 1)"
  test_eq "closed" "$(item_status "$id")" "closed item status for $id"
done
pi-en-coord-lint --coord-dir "$coord_dir" --project-root . >/dev/null

sed -i 's/^integration_landed: true$/integration_landed: false/' \
  "$(item_path_for "$fresh_id")"
if pi-en-coord-lint --coord-dir "$coord_dir" --project-root . >/dev/null 2>&1; then
  test_fail "lint accepted a closed item without the integration land"
fi
sed -i 's/^integration_landed: false$/integration_landed: true/' \
  "$(item_path_for "$fresh_id")"
pi-en-coord-lint --coord-dir "$coord_dir" --project-root . >/dev/null

printf 'PIEN-ISS-20261221-221018-001 passed\n'
