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
git config --global user.name "Lane Reclaim Test"
git config --global user.email "lane-reclaim-test@example.invalid"
git config --global init.defaultBranch main
unset PI_EN_COORD_REMOTE PI_EN_COORD_WORKSPACE PI_EN_COORD_DIR \
  PI_EN_COORD_AGENT_ID PI_EN_COORD_PROJECT PI_EN_COORD_PROJECT_KEY \
  PI_EN_COORD_ROLE PI_EN_COORD_REPO_ID PI_EN_COORD_INTEGRATION_BASE \
  PI_EN_COORD_WORKSPACE_MODE PI_EN_COORD_LANE_KIND

cd "$tmp/project"
git init -q
git symbolic-ref HEAD refs/heads/main
git config user.name "Lane Reclaim Test"
git config user.email "lane-reclaim-test@example.invalid"
printf '/.pi-en/\n' >.gitignore
printf 'repo_id: pi-en\nworkspace_mode: issue-branch\n' >.pi-en-coordination.yaml
printf 'base\n' >base.txt
git add .gitignore .pi-en-coordination.yaml base.txt
git commit -q -m "Base commit"

git init -q --bare "$tmp/origin.git"
git remote add origin "$tmp/origin.git"
git push -q -u origin main
git --git-dir="$tmp/origin.git" symbolic-ref HEAD refs/heads/main

pi-en-coord-init \
  --root "$tmp/remotes" \
  --project pi-en \
  --repo-id pi-en \
  --agent-id agent-a \
  --dir .pi-en/coordination >/dev/null
coord_dir="$tmp/project/.pi-en/coordination"

new_item() {
  pi-en-coord-new --coord-dir "$coord_dir" --repo-id pi-en "$1" | tail -n 1
}

item_id_from_path() {
  basename "$1" .yaml
}

lane_field() {
  printf '%s\n' "$1" | sed -n "s/^$2=//p"
}

worktree_list() {
  git -C "$tmp/project" worktree list --porcelain
}

assert_worktree_present() {
  worktree_list | grep -qF "worktree $1" \
    || test_fail "worktree is not registered: $1"
}

assert_worktree_absent() {
  if worktree_list | grep -qF "worktree $1"; then
    test_fail "worktree is still registered: $1"
  fi
}

item_a_path="$(new_item "Clean lane")"
item_a_id="$(item_id_from_path "$item_a_path")"
item_b_path="$(new_item "Unpushed lane")"
item_b_id="$(item_id_from_path "$item_b_path")"
item_c_path="$(new_item "Dirty lane")"
item_c_id="$(item_id_from_path "$item_c_path")"
item_d_path="$(new_item "Clone lane")"
item_d_id="$(item_id_from_path "$item_d_path")"
item_e_path="$(new_item "Unpushed clone lane")"
item_e_id="$(item_id_from_path "$item_e_path")"
item_f_path="$(new_item "Reclaimed lane")"
item_f_id="$(item_id_from_path "$item_f_path")"
pi-en-coord-push --coord-dir "$coord_dir" --agent-id agent-a \
  -m "Seed lane reclaim items" >/dev/null

# ---------------------------------------------------------------------------
# A clean lane is removed without deleting its branch, and the worktree is
# unregistered from the source checkout. Removal is idempotent.
# ---------------------------------------------------------------------------
lane_a="$(pi-en-coord-lane --coord-dir "$coord_dir" "$item_a_id")"
lane_a_project="$(lane_field "$lane_a" project_root)"
lane_a_coord="$(lane_field "$lane_a" coord_dir)"
lane_a_branch="$(lane_field "$lane_a" branch)"
lane_a_commit="$(git -C "$tmp/project" rev-parse "refs/heads/$lane_a_branch")"
[ -d "$lane_a_project" ] || test_fail "clean lane project missing: $lane_a_project"
[ -d "$lane_a_coord/.git" ] || test_fail "clean lane coordination clone missing: $lane_a_coord"
assert_worktree_present "$lane_a_project"

remove_a="$(pi-en-coord-lane --coord-dir "$coord_dir" remove "$item_a_id")"
test_eq "yes" "$(lane_field "$remove_a" removed)" "clean lane removal result"
[ ! -e "$lane_a_project" ] || test_fail "clean lane project was not removed"
[ ! -e "$lane_a_coord" ] || test_fail "clean lane coordination clone was not removed"
assert_worktree_absent "$lane_a_project"
git -C "$tmp/project" show-ref --verify --quiet "refs/heads/$lane_a_branch" \
  || test_fail "removal deleted the preserved issue branch"
test_eq "$lane_a_commit" \
  "$(git -C "$tmp/project" rev-parse "refs/heads/$lane_a_branch")" \
  "removal changed the preserved issue branch"

remove_a2="$(pi-en-coord-lane --coord-dir "$coord_dir" remove "$item_a_id")"
test_eq "no" "$(lane_field "$remove_a2" removed)" "second removal is a no-op"

# ---------------------------------------------------------------------------
# Committed but unpushed lane work is refused unless forced. Forcing still
# keeps the branch and its commit.
# ---------------------------------------------------------------------------
lane_b="$(pi-en-coord-lane --coord-dir "$coord_dir" "$item_b_id")"
lane_b_project="$(lane_field "$lane_b" project_root)"
(
  cd "$lane_b_project"
  printf 'unpushed lane work\n' >unpushed.txt
  git add unpushed.txt
  git commit -q -m "Unpushed lane work"
)
lane_b_commit="$(git -C "$tmp/project" rev-parse "refs/heads/issue/$item_b_id")"

if pi-en-coord-lane --coord-dir "$coord_dir" remove "$item_b_id" \
  >"$tmp/unpushed.out" 2>"$tmp/unpushed.err"; then
  test_fail "removal accepted an unpushed lane without --force"
fi
test_grep "not pushed" "$tmp/unpushed.err"
[ -d "$lane_b_project" ] || test_fail "refused unpushed lane was removed"
assert_worktree_present "$lane_b_project"

remove_b="$(pi-en-coord-lane --coord-dir "$coord_dir" remove --force "$item_b_id")"
test_eq "yes" "$(lane_field "$remove_b" removed)" "forced unpushed removal result"
[ ! -e "$lane_b_project" ] || test_fail "forced unpushed lane was not removed"
assert_worktree_absent "$lane_b_project"
git -C "$tmp/project" show-ref --verify --quiet "refs/heads/issue/$item_b_id" \
  || test_fail "forced removal deleted the preserved issue branch"
test_eq "$lane_b_commit" \
  "$(git -C "$tmp/project" rev-parse "refs/heads/issue/$item_b_id")" \
  "forced removal changed the preserved issue branch"

# ---------------------------------------------------------------------------
# A dirty lane project is refused until the changes are committed; the clean
# lane is then removed.
# ---------------------------------------------------------------------------
lane_c="$(pi-en-coord-lane --coord-dir "$coord_dir" "$item_c_id")"
lane_c_project="$(lane_field "$lane_c" project_root)"
(
  cd "$lane_c_project"
  printf 'dirty\n' >>base.txt
  printf 'untracked\n' >untracked.txt
)

if pi-en-coord-lane --coord-dir "$coord_dir" remove "$item_c_id" \
  >"$tmp/dirty.out" 2>"$tmp/dirty.err"; then
  test_fail "removal accepted a dirty lane without --force"
fi
test_grep "uncommitted changes" "$tmp/dirty.err"
[ -d "$lane_c_project" ] || test_fail "refused dirty lane was removed"

(
  cd "$lane_c_project"
  git checkout -q -- base.txt
  rm -f untracked.txt
)
remove_c="$(pi-en-coord-lane --coord-dir "$coord_dir" remove "$item_c_id")"
test_eq "yes" "$(lane_field "$remove_c" removed)" "cleaned lane removal result"
[ ! -e "$lane_c_project" ] || test_fail "cleaned lane project was not removed"

# ---------------------------------------------------------------------------
# Clone lanes: the branch must be pushed before the clone can be removed so
# the issue indication survives outside the removed clone.
# ---------------------------------------------------------------------------
lane_d="$(pi-en-coord-lane --coord-dir "$coord_dir" --kind clone "$item_d_id")"
lane_d_project="$(lane_field "$lane_d" project_root)"
lane_d_branch="$(lane_field "$lane_d" branch)"
(
  cd "$lane_d_project"
  printf 'clone lane work\n' >clone.txt
  git add clone.txt
  git commit -q -m "Clone lane work"
  git push -q origin "HEAD:refs/heads/$lane_d_branch"
)
remove_d="$(pi-en-coord-lane --coord-dir "$coord_dir" remove "$item_d_id")"
test_eq "yes" "$(lane_field "$remove_d" removed)" "pushed clone lane removal result"
[ ! -e "$lane_d_project" ] || test_fail "pushed clone lane project was not removed"
git --git-dir="$tmp/origin.git" show-ref --verify --quiet \
  "refs/heads/$lane_d_branch" \
  || test_fail "clone lane branch was not preserved on the remote"

lane_e="$(pi-en-coord-lane --coord-dir "$coord_dir" --kind clone "$item_e_id")"
lane_e_project="$(lane_field "$lane_e" project_root)"
lane_e_branch="$(lane_field "$lane_e" branch)"
(
  cd "$lane_e_project"
  printf 'unpushed clone work\n' >clone-unpushed.txt
  git add clone-unpushed.txt
  git commit -q -m "Unpushed clone work"
)
if pi-en-coord-lane --coord-dir "$coord_dir" remove "$item_e_id" \
  >"$tmp/clone-unpushed.out" 2>"$tmp/clone-unpushed.err"; then
  test_fail "removal accepted an unpushed clone lane without --force"
fi
test_grep "not pushed" "$tmp/clone-unpushed.err"
[ -d "$lane_e_project" ] || test_fail "refused unpushed clone lane was removed"
(
  cd "$lane_e_project"
  git push -q origin "HEAD:refs/heads/$lane_e_branch"
)
remove_e="$(pi-en-coord-lane --coord-dir "$coord_dir" remove "$item_e_id")"
test_eq "yes" "$(lane_field "$remove_e" removed)" "pushed clone lane removal after push"

# ---------------------------------------------------------------------------
# The orchestrator reclaims the lane after a successful land and close when
# --reclaim-lanes is set, leaving the branch behind.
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

cd "$project"
if [ "$phase" = "implementation" ]; then
  pi-en-coord-claim --coord-dir "$coord" --repo-id pi-en --agent-id "$agent" \
    --role developer "$item" >/dev/null 2>&1 || true
  printf 'impl-%s\n' "$item" >"impl-$item.txt"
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
fi
WORKER
chmod +x "$tmp/worker.sh"

export ORCH_TEST_SCRIPTS="$repo_root/scripts"
export ORCH_TEST_STATE="$tmp/state"

pi-en-serial-orchestrate \
  --project-root "$tmp/project" \
  --coord-dir "$coord_dir" \
  --agent-id agent-a \
  --worker "$tmp/worker.sh" \
  --reclaim-lanes \
  --issue "$item_f_id" \
  --lanes 1 \
  --max-jobs 1 \
  --max-idle-polls 1 \
  --sleep 0 \
  --lock-file "$tmp/orchestrate.lock" \
  >"$tmp/orchestrate.out" 2>&1 \
  || test_fail "orchestrator with --reclaim-lanes failed"

git -C "$coord_dir" pull -q --rebase
item_f_file="$(find "$coord_dir/repos/pi-en/issues" -type f -name "$item_f_id.yaml" | head -n 1)"
[ -n "$item_f_file" ] || test_fail "reclaimed item record not found after pull"
test_grep '^status: closed$' "$item_f_file"
test_grep '^integration_landed: true$' "$item_f_file"

lane_f_project="$tmp/project/.pi-en/lanes/$item_f_id/project"
[ ! -e "$lane_f_project" ] || test_fail "orchestrator did not reclaim the lane project"
assert_worktree_absent "$lane_f_project"
git -C "$tmp/project" show-ref --verify --quiet "refs/heads/issue/$item_f_id" \
  || test_fail "orchestrator reclaim deleted the preserved issue branch"
git --git-dir="$tmp/origin.git" cat-file -e "main:impl-$item_f_id.txt" \
  || test_fail "the reclaimed lane change is not on the integration base"

printf 'lane reclamation tests passed\n'
