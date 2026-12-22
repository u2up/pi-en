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
export PI_EN_COORD_AGENT_ID="agent-a"
mkdir -p "$HOME" "$tmp/project"
git config --global user.name "Coordination Test"
git config --global user.email "coordination-test@example.invalid"
unset PI_EN_COORD_REMOTE PI_EN_COORD_WORKSPACE PI_EN_COORD_DIR \
  PI_EN_COORD_PROJECT PI_EN_COORD_PROJECT_KEY PI_EN_COORD_REPO_ID \
  PI_EN_COORD_ROLE PI_EN_COORD_PROJECT_ROOT PI_EN_COORD_INTEGRATION_BASE \
  PI_EN_COORD_WORKSPACE_MODE PI_EN_COORD_LANE_KIND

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
coord_dir=".pi-en/coordination"

new_item() {
  pi-en-coord-new --coord-dir "$coord_dir" --repo-id pi-en "$1" | tail -n 1
}

item_id_from_path() {
  basename "$1" .yaml
}

lane_field() {
  printf '%s\n' "$1" | sed -n "s/^$2=//p"
}

item_one_path="$(new_item "Lane one")"
item_one_id="$(item_id_from_path "$item_one_path")"
item_two_path="$(new_item "Lane two")"
item_two_id="$(item_id_from_path "$item_two_path")"
item_three_path="$(new_item "Lane clone")"
item_three_id="$(item_id_from_path "$item_three_path")"
pi-en-coord-push --coord-dir "$coord_dir" --agent-id agent-a \
  -m "Seed lane items" >/dev/null

# ---------------------------------------------------------------------------
# Direct mode is the default: policy reports direct, lane creation is refused,
# and the existing per-issue serial loop still runs against the project root.
# ---------------------------------------------------------------------------
test_eq "workspace_mode=direct" \
  "$(pi-en-coord-lane --coord-dir "$coord_dir" policy | head -n 1)" \
  "default workspace mode"

if pi-en-coord-lane --coord-dir "$coord_dir" env "$item_one_id" \
  >"$tmp/direct.out" 2>"$tmp/direct.err"; then
  test_fail "lane creation succeeded under the default direct mode"
fi
test_grep "workspace_mode is direct" "$tmp/direct.err"
[ ! -e "$tmp/project/.pi-en/lanes" ] \
  || test_fail "direct mode created a lane directory"

direct_selection="$(pi-en-serial-roles --project-root "$tmp/project" \
  --coord-dir "$coord_dir" --dry-run --once --ui none 2>/dev/null)"
case "$direct_selection" in
  "selected role=developer item="*)
    ;;
  *)
    test_fail "direct-mode serial loop no longer selects developer work: $direct_selection"
    ;;
esac
[ ! -e "$tmp/project/.pi-en/lanes" ] \
  || test_fail "direct-mode serial loop created a lane"

# ---------------------------------------------------------------------------
# The repo manifest can carry the policy too. Keep the config's repo_id so the
# manifest is scoped, then restore the coordination clone afterwards.
# ---------------------------------------------------------------------------
printf 'repo_id: pi-en\n' >.pi-en-coordination.yaml
awk 'NR == 1 && $0 == "---" {
       print
       print "workspace_mode: issue-branch"
       next
     }
     { print }' "$coord_dir/repos/pi-en/REPO.md" >"$tmp/repo.md"
mv "$tmp/repo.md" "$coord_dir/repos/pi-en/REPO.md"
test_eq "workspace_mode=issue-branch" \
  "$(pi-en-coord-lane --coord-dir "$coord_dir" policy | head -n 1)" \
  "manifest workspace mode"
git -C "$coord_dir" checkout -- repos/pi-en/REPO.md

printf 'repo_id: pi-en\nworkspace_mode: issue-branch\n' >.pi-en-coordination.yaml
test_eq "workspace_mode=issue-branch" \
  "$(pi-en-coord-lane --coord-dir "$coord_dir" policy | head -n 1)" \
  "config workspace mode"
test_eq "workspace_lane_kind=worktree" \
  "$(pi-en-coord-lane --coord-dir "$coord_dir" policy | tail -n 1)" \
  "default lane kind"

# ---------------------------------------------------------------------------
# Worktree lanes: create, reuse without rewriting the branch, and isolate.
# ---------------------------------------------------------------------------
lane_one="$(pi-en-coord-lane --coord-dir "$coord_dir" "$item_one_id")"
lane_one_project="$(lane_field "$lane_one" project_root)"
lane_one_coord="$(lane_field "$lane_one" coord_dir)"
lane_one_branch="$(lane_field "$lane_one" branch)"
test_eq "issue/$item_one_id" "$lane_one_branch" "lane one branch"
test_eq "yes" "$(lane_field "$lane_one" created)" "lane one created"
test_eq "worktree" "$(lane_field "$lane_one" kind)" "lane one kind"
[ -d "$lane_one_project" ] || test_fail "lane one project missing: $lane_one_project"
[ -d "$lane_one_coord/.git" ] || test_fail "lane one coordination clone missing: $lane_one_coord"
[ "$(realpath "$lane_one_coord")" != "$(realpath "$coord_dir")" ] \
  || test_fail "lane one shares the source coordination working tree"
test_eq "$lane_one_branch" \
  "$(git -C "$lane_one_project" rev-parse --abbrev-ref HEAD)" \
  "lane one checked-out branch"
test_eq "$base_commit" \
  "$(git -C "$tmp/project" rev-parse "refs/heads/$lane_one_branch")" \
  "lane one branch starts at the integration base"

(
  cd "$lane_one_project"
  printf 'lane one work\n' >lane-one.txt
  git add lane-one.txt
  git commit -q -m "Lane one work"
)
lane_one_commit="$(git -C "$tmp/project" rev-parse "refs/heads/$lane_one_branch")"
lane_one_reuse="$(pi-en-coord-lane --coord-dir "$coord_dir" "$item_one_id")"
test_eq "no" "$(lane_field "$lane_one_reuse" created)" "lane one reuse"
test_eq "$lane_one_project" "$(lane_field "$lane_one_reuse" project_root)" \
  "lane one reuse project"
test_eq "$lane_one_coord" "$(lane_field "$lane_one_reuse" coord_dir)" \
  "lane one reuse coordination clone"
test_eq "$lane_one_commit" \
  "$(git -C "$tmp/project" rev-parse "refs/heads/$lane_one_branch")" \
  "lane one reuse rewrote the branch"

lane_two="$(pi-en-coord-lane --coord-dir "$coord_dir" "$item_two_id")"
lane_two_project="$(lane_field "$lane_two" project_root)"
lane_two_coord="$(lane_field "$lane_two" coord_dir)"
lane_two_branch="$(lane_field "$lane_two" branch)"
test_eq "issue/$item_two_id" "$lane_two_branch" "lane two branch"
test_eq "yes" "$(lane_field "$lane_two" created)" "lane two created"
[ "$lane_one_project" != "$lane_two_project" ] \
  || test_fail "lanes share a project checkout"
[ "$lane_one_branch" != "$lane_two_branch" ] \
  || test_fail "lanes share an issue branch"
[ "$(realpath "$lane_one_coord")" != "$(realpath "$lane_two_coord")" ] \
  || test_fail "lanes share a coordination working tree"
[ -d "$lane_two_project" ] || test_fail "lane two project missing"
[ -d "$lane_two_coord/.git" ] || test_fail "lane two coordination clone missing"
git -C "$tmp/project" worktree list --porcelain >"$tmp/worktrees"
test_grep "worktree $lane_one_project" "$tmp/worktrees"
test_grep "worktree $lane_two_project" "$tmp/worktrees"

# `env` prints the isolated project and coordination roots for the lane.
env_out="$(pi-en-coord-lane --coord-dir "$coord_dir" env "$item_one_id")"
printf '%s\n' "$env_out" \
  | grep -qF "export PI_EN_COORD_PROJECT_ROOT=$lane_one_project" \
  || test_fail "lane env did not export the lane project root"
printf '%s\n' "$env_out" \
  | grep -qF "export PI_EN_COORD_DIR=$lane_one_coord" \
  || test_fail "lane env did not export the lane coordination clone"

# The existing per-issue serial role loop runs inside the lane workspace and
# claims through the lane's own coordination clone.
run_dry="$(pi-en-coord-lane --coord-dir "$coord_dir" run "$item_one_id" \
  -- --dry-run --once --ui none 2>/dev/null)"
case "$run_dry" in
  *"selected role=developer item=$item_one_id"*)
    ;;
  *)
    test_fail "lane run did not select the lane issue: $run_dry"
    ;;
esac
case "$run_dry" in
  *"--coord-dir $lane_one_coord"*)
    ;;
  *)
    test_fail "lane run did not use the lane coordination clone: $run_dry"
    ;;
esac

# ---------------------------------------------------------------------------
# Clone lanes: the documented opt-in for a lane on another machine. The clone
# still gets its own branch and coordination working clone.
# ---------------------------------------------------------------------------
lane_three="$(pi-en-coord-lane --coord-dir "$coord_dir" --kind clone "$item_three_id")"
lane_three_project="$(lane_field "$lane_three" project_root)"
lane_three_coord="$(lane_field "$lane_three" coord_dir)"
lane_three_branch="$(lane_field "$lane_three" branch)"
test_eq "clone" "$(lane_field "$lane_three" kind)" "lane three kind"
test_eq "yes" "$(lane_field "$lane_three" created)" "lane three created"
test_eq "issue/$item_three_id" "$lane_three_branch" "lane three branch"
test_eq "$lane_three_branch" \
  "$(git -C "$lane_three_project" rev-parse --abbrev-ref HEAD)" \
  "lane three checked-out branch"
[ -d "$lane_three_project/.git" ] || test_fail "clone lane project is not a standalone clone"
[ -d "$lane_three_coord/.git" ] || test_fail "lane three coordination clone missing"
[ "$(realpath "$lane_three_coord")" != "$(realpath "$lane_one_coord")" ] \
  || test_fail "clone lane shares the worktree lane coordination tree"
lane_three_reuse="$(pi-en-coord-lane --coord-dir "$coord_dir" --kind clone "$item_three_id")"
test_eq "no" "$(lane_field "$lane_three_reuse" created)" "clone lane reuse"

# Direct-mode invocation without the new mode remains unchanged: a project that
# never opts in has no lane policy and keeps its in-place role loop.
printf 'repo_id: pi-en\n' >.pi-en-coordination.yaml
test_eq "workspace_mode=direct" \
  "$(pi-en-coord-lane --coord-dir "$coord_dir" policy | head -n 1)" \
  "policy after removing issue-branch mode"

printf 'lane workspace tests passed\n'
