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
git config --global user.name "Orchestrator Test"
git config --global user.email "orchestrator-test@example.invalid"
git config --global init.defaultBranch main
unset PI_EN_COORD_REMOTE PI_EN_COORD_WORKSPACE PI_EN_COORD_DIR \
  PI_EN_COORD_AGENT_ID PI_EN_COORD_PROJECT PI_EN_COORD_PROJECT_KEY \
  PI_EN_COORD_ROLE PI_EN_COORD_REPO_ID PI_EN_COORD_INTEGRATION_BASE \
  PI_EN_COORD_WORKSPACE_MODE PI_EN_COORD_LANE_KIND

cd "$tmp/project"
git init -q
git symbolic-ref HEAD refs/heads/main
git config user.name "Orchestrator Test"
git config user.email "orchestrator-test@example.invalid"
printf '/.pi-en/\n' >.gitignore
printf 'repo_id: pi-en\n' >.pi-en-coordination.yaml
printf 'base\n' >base.txt
git add .gitignore .pi-en-coordination.yaml base.txt
git commit -q -m "Base commit"

git init -q --bare "$tmp/origin.git"
git remote add origin "$tmp/origin.git"
git push -q -u origin main
git --git-dir="$tmp/origin.git" symbolic-ref HEAD refs/heads/main
base_commit="$(git rev-parse HEAD)"

pi-en-coord-init \
  --root "$tmp/remotes" \
  --project pi-en \
  --repo-id pi-en \
  --agent-id agent-a \
  --dir .pi-en/coordination >/dev/null
coord_dir=".pi-en/coordination"

new_item() {
  pi-en-coord-new --coord-dir "$coord_dir" --repo-id pi-en "$1" | tail -n 1
}

item_id_from_path() {
  basename "$1" .yaml
}

item_path_for() {
  find "$coord_dir/repos/pi-en/issues" -type f -name "$1.yaml" | head -n 1
}

item_field() {
  sed -n "s/^$2: //p" "$(item_path_for "$1")" | head -n 1
}

item_status() {
  grep '^status: ' "$(item_path_for "$1")" | sed 's/^status: //'
}

remote_main() {
  git --git-dir="$tmp/origin.git" rev-parse main
}

item_a_path="$(new_item "Lane A")"
item_a_id="$(item_id_from_path "$item_a_path")"
item_b_path="$(new_item "Lane B")"
item_b_id="$(item_id_from_path "$item_b_path")"
item_c_path="$(new_item "Lane C gate failure")"
item_c_id="$(item_id_from_path "$item_c_path")"
pi-en-coord-push --coord-dir "$coord_dir" --agent-id agent-a \
  -m "Seed orchestrator items" >/dev/null

# ---------------------------------------------------------------------------
# The lane worker stands in for the Pi role sessions. It drives the same
# coordination lifecycle the role prompts would: claim, commit, done, review,
# verify for the implementation phase; review and verify for the integration
# gate. Its optional extra commit and gate failure simulate a changed
# prepared diff and an integration-gate failure.
# ---------------------------------------------------------------------------
cat >"$tmp/worker.sh" <<'WORKER'
#!/usr/bin/env bash
set -euo pipefail

item="$1"
phase="${PI_EN_ORCHESTRATE_PHASE:-}"
project="${PI_EN_ORCHESTRATE_PROJECT:-}"
coord="${PI_EN_ORCHESTRATE_COORD:-}"
branch="${PI_EN_ORCHESTRATE_BRANCH:-}"
agent="${PI_EN_ORCHESTRATE_AGENT_ID:-agent-a}"

export PATH="$ORCH_TEST_SCRIPTS:$PATH"
export PI_EN_COORD_LIB="$ORCH_TEST_SCRIPTS/pi-en-coord-lib.sh"

if [ "${ORCH_TEST_BARRIER:-0}" = "1" ]; then
  mkdir -p "$ORCH_TEST_STATE"
  : >"$ORCH_TEST_STATE/arrive.$$"
  n=1
  for _ in $(seq 1 100); do
    n=$(find "$ORCH_TEST_STATE" -name 'arrive.*' | wc -l)
    [ "$n" -ge "${ORCH_TEST_BARRIER_N:-2}" ] && break
    sleep 0.05
  done
  printf '%s\n' "$n" >>"$ORCH_TEST_CONCURRENCY"
fi

cd "$project"

if [ "$phase" = "implementation" ]; then
  nonce="$$-$RANDOM"
  pi-en-coord-claim --coord-dir "$coord" --repo-id pi-en --agent-id "$agent" \
    --role developer "$item" >/dev/null 2>&1 || true
  printf 'impl-%s-%s\n' "$item" "$nonce" >"impl-$item.txt"
  git add "impl-$item.txt"
  git commit -q -m "Implement $item"
  commit="$(git rev-parse HEAD)"
  pi-en-coord-done --coord-dir "$coord" --repo-id pi-en --agent-id "$agent" \
    --role developer --implementation-ref "pi-en:$branch@$commit" \
    --result "Done $item." "$item" >/dev/null
  pi-en-coord-review --coord-dir "$coord" --repo-id pi-en --agent-id reviewer-a \
    --role reviewer --pass "$item" >/dev/null
  PI_EN_COORD_ROLE=tester pi-en-coord-verify --coord-dir "$coord" --repo-id pi-en \
    --agent-id tester-a --pass "$item" >/dev/null
  if [ "${ORCH_TEST_EXTRA_COMMIT:-}" = "$item" ]; then
    printf 'extra-%s-%s\n' "$item" "$nonce" >"extra-$item.txt"
    git add "extra-$item.txt"
    git commit -q -m "Extra unverified work for $item"
  fi
else
  if [ "${ORCH_TEST_GATE_FAIL:-}" = "$item" ]; then
    pi-en-coord-review --coord-dir "$coord" --repo-id pi-en --agent-id reviewer-a \
      --role reviewer --fail \
      --result "Simulated integration gate failure for $item." "$item" >/dev/null
  else
    pi-en-coord-review --coord-dir "$coord" --repo-id pi-en --agent-id reviewer-a \
      --role reviewer --pass "$item" >/dev/null
    PI_EN_COORD_ROLE=tester pi-en-coord-verify --coord-dir "$coord" --repo-id pi-en \
      --agent-id tester-a --pass "$item" >/dev/null
  fi
fi
WORKER
chmod +x "$tmp/worker.sh"

export ORCH_TEST_SCRIPTS="$repo_root/scripts"
export ORCH_TEST_STATE="$tmp/state"
export ORCH_TEST_CONCURRENCY="$tmp/concurrency.txt"

run_orchestrate() {
  pi-en-serial-orchestrate \
    --project-root "$tmp/project" \
    --coord-dir "$coord_dir" \
    --agent-id agent-a \
    --worker "$tmp/worker.sh" \
    --sleep 0 \
    --lock-file "$tmp/orchestrate.lock" \
    "$@"
}

# ---------------------------------------------------------------------------
# Direct mode (the default) delegates to the unchanged serial role loop: the
# orchestrator never creates a lane.
# ---------------------------------------------------------------------------
direct_out="$(pi-en-serial-orchestrate \
  --project-root "$tmp/project" \
  --coord-dir "$coord_dir" \
  --agent-id agent-a \
  --pi-en true \
  --role-manager "$repo_root/role-manager" \
  --sleep 0 \
  --dry-run --once --ui none 2>/dev/null)"
case "$direct_out" in
  "selected role=developer item="*)
    ;;
  *)
    test_fail "direct mode did not delegate to the serial role loop: $direct_out"
    ;;
esac
[ ! -e "$tmp/project/.pi-en/lanes" ] \
  || test_fail "direct mode created a lane"

# Opt into issue-branch lanes for the remaining scenarios.
printf 'repo_id: pi-en\nworkspace_mode: issue-branch\n' >.pi-en-coordination.yaml
git add .pi-en-coordination.yaml
git commit -q -m "Enable issue-branch lanes"

# A dry run reports the resolved policy and the selected lanes without
# creating any lane worktree or invoking a worker.
dry_out="$(run_orchestrate --dry-run 2>/dev/null)"
test_grep '^workspace_mode=issue-branch$' <(printf '%s\n' "$dry_out")
test_grep '^orchestrate_lanes=2$' <(printf '%s\n' "$dry_out")
test_grep "^selected item=$item_a_id$" <(printf '%s\n' "$dry_out")
test_grep "^selected item=$item_b_id$" <(printf '%s\n' "$dry_out")
[ ! -e "$tmp/project/.pi-en/lanes" ] \
  || test_fail "dry run created a lane worktree"

# ---------------------------------------------------------------------------
# Two lanes run concurrently, keep their roles serial, and both land. The
# base advances to a commit that contains both lane changes.
# ---------------------------------------------------------------------------
export ORCH_TEST_BARRIER=1
export ORCH_TEST_BARRIER_N=2
: >"$ORCH_TEST_CONCURRENCY"

# Run from an unrelated cwd: the orchestrator must resolve the lane's project
# root from --project-root instead of the process cwd.
(
  cd "$tmp"
  run_orchestrate --issue "$item_a_id" --issue "$item_b_id" \
    --lanes 2 --max-jobs 2 --max-idle-polls 1 >"$tmp/lanes.out" 2>&1
) || test_fail "two-lane orchestration failed"

# A bounded run may exit before its final re-pull; refresh the source clone so
# the assertions observe the pushed lane results.
git -C "$coord_dir" pull -q --rebase

for id in "$item_a_id" "$item_b_id"; do
  test_eq "closed" "$(item_status "$id")" "closed lane item $id"
  test_grep '^integration_landed: true$' "$(item_path_for "$id")"
done
# The worktree lanes share the source repository refs; a land must leave the
# source checkout clean and on its base branch, not with a stale index.
source_status="$(git -C "$tmp/project" status --porcelain)"
[ -z "$source_status" ] \
  || test_fail "source checkout is dirty after a worktree-lane land: $source_status"
test_eq "main" "$(git -C "$tmp/project" symbolic-ref --quiet --short HEAD)" \
  "source checkout stays on the integration base after a land"

[ -d "$tmp/project/.pi-en/lanes/$item_a_id/project" ] \
  || test_fail "lane A project missing"
[ -d "$tmp/project/.pi-en/lanes/$item_b_id/project" ] \
  || test_fail "lane B project missing"
git --git-dir="$tmp/origin.git" cat-file -e "main:impl-$item_a_id.txt" \
  || test_fail "lane A change is not on the integration base"
git --git-dir="$tmp/origin.git" cat-file -e "main:impl-$item_b_id.txt" \
  || test_fail "lane B change is not on the integration base"

max_concurrency="$(sort -n "$ORCH_TEST_CONCURRENCY" | tail -n 1)"
[ -n "$max_concurrency" ] || test_fail "concurrency probe recorded no lane workers"
[ "$max_concurrency" -ge 2 ] \
  || test_fail "lanes did not run concurrently (max=$max_concurrency)"
unset ORCH_TEST_BARRIER ORCH_TEST_BARRIER_N

# ---------------------------------------------------------------------------
# A changed prepared diff forces the integration gate to run. When the gate
# fails, the issue reopens and the base does not advance.
# ---------------------------------------------------------------------------
before_base="$(remote_main)"
export ORCH_TEST_EXTRA_COMMIT="$item_c_id"
export ORCH_TEST_GATE_FAIL="$item_c_id"

fail_rc=0
run_orchestrate --issue "$item_c_id" --lanes 1 --max-jobs 1 --max-idle-polls 1 \
  >"$tmp/gate-fail.out" 2>&1 || fail_rc=$?
[ "$fail_rc" -eq 0 ] || test_fail "bounded orchestration exit after a gate failure returned $fail_rc"
git -C "$coord_dir" pull -q --rebase
test_eq "open" "$(item_status "$item_c_id")" \
  "integration-gate failure reopened the issue"
test_grep '^integration_landed: false$' "$(item_path_for "$item_c_id")"
test_grep 'type: review_failed' "$(item_path_for "$item_c_id")"
test_eq "$before_base" "$(remote_main)" \
  "integration-gate failure did not advance the base"
unset ORCH_TEST_EXTRA_COMMIT ORCH_TEST_GATE_FAIL

# ---------------------------------------------------------------------------
# A changed prepared diff that passes the gate runs the integration gate and
# lands the prepared candidate.
# ---------------------------------------------------------------------------
export ORCH_TEST_EXTRA_COMMIT="$item_c_id"
before_gate_pass="$(remote_main)"
run_orchestrate --issue "$item_c_id" --lanes 1 --max-jobs 1 --max-idle-polls 1 \
  >"$tmp/gate-pass.out" 2>&1 || test_fail "gate-pass orchestration failed"
git -C "$coord_dir" pull -q --rebase
test_eq "closed" "$(item_status "$item_c_id")" "gate-pass lane item closed"
test_grep '^integration_landed: true$' "$(item_path_for "$item_c_id")"
test_grep '^integration_carried: false$' "$(item_path_for "$item_c_id")"
test_grep 'type: integrated' "$(item_path_for "$item_c_id")"
if [ "$before_gate_pass" = "$(remote_main)" ]; then
  test_fail "gate-pass orchestration did not advance the base"
fi
git --git-dir="$tmp/origin.git" cat-file -e "main:extra-$item_c_id.txt" \
  || test_fail "the gated candidate change is not on the integration base"
unset ORCH_TEST_EXTRA_COMMIT

# A bounded run with no eligible lane work exits 0 with the idle convention.
idle_out="$tmp/idle.out"
run_orchestrate --issue "$item_a_id" --lanes 1 --max-jobs 1 --max-idle-polls 1 \
  >"$idle_out" 2>&1 || test_fail "bounded no-work run failed"
test_grep 'requested issue batch has no eligible lane work; exiting' "$idle_out"

printf 'PIEN-ISS-20261221-221021-001 passed\n'
