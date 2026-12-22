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

pi-en-coord-init \
  --root "$tmp/remotes" \
  --project pi-en \
  --agent-id agent-a \
  --dir .pi-en/coordination >/dev/null
coord_dir=".pi-en/coordination"

new_item() {
  pi-en-coord-new --coord-dir "$coord_dir" --repo-id pi-en "$1" | tail -n 1
}

lane_field() {
  printf '%s\n' "$1" | sed -n "s/^$2=//p"
}

# Lane policy is required by the lane command.
printf 'repo_id: pi-en\nworkspace_mode: issue-branch\n' >.pi-en-coordination.yaml

source_remote="$(git -C "$coord_dir" remote get-url origin)"
case "$source_remote" in
  /*|*://*|*@*:*) ;;
  *) source_remote="$(cd "$coord_dir" && realpath -m "$source_remote")" ;;
esac
lane_remote="$tmp/lane-remote.git"

# ---------------------------------------------------------------------------
# Help documents that pending commits follow the lane coordination remote.
# ---------------------------------------------------------------------------
pi-en-coord-lane --help >"$tmp/help" 2>&1
test_grep "coord-remote" "$tmp/help"
test_grep "lane coordination remote" "$tmp/help"

# ---------------------------------------------------------------------------
# A matching --coord-remote keeps the existing push-to-source path: pending
# commits are pushed to the source sync remote and the lane clone matches it.
# ---------------------------------------------------------------------------
match_path="$(new_item "Matching remote")"
match_id="$(basename "$match_path" .yaml)"
git -C "$coord_dir" add -A
git -C "$coord_dir" commit -q -m "Local-only commit for matching remote"
match_head="$(git -C "$coord_dir" rev-parse HEAD)"

lane_match="$(pi-en-coord-lane --coord-dir "$coord_dir" \
  --coord-remote "$source_remote" "$match_id" 2>"$tmp/match.err")"
match_lane_coord="$(lane_field "$lane_match" coord_dir)"
test_eq "yes" "$(lane_field "$lane_match" created)" "matching remote lane created"
test_eq "$match_head" "$(git -C "$coord_dir" rev-parse origin/main)" \
  "pending commit was pushed to the source sync remote"
test_eq "$match_head" "$(git -C "$match_lane_coord" rev-parse HEAD)" \
  "matching remote lane clone contains the pushed commit"
test_file_exists "$match_lane_coord/$match_path"
test_grep "not on origin/main" "$tmp/match.err"

# ---------------------------------------------------------------------------
# A differing --coord-remote publishes the pending commits to the lane remote
# before cloning, so the lane never starts from stale coordination even though
# the source sync remote is left behind.
# ---------------------------------------------------------------------------
git clone --quiet --bare "$source_remote" "$lane_remote"
git -C "$lane_remote" symbolic-ref HEAD refs/heads/main

diff_path="$(new_item "Differing remote")"
diff_id="$(basename "$diff_path" .yaml)"
git -C "$coord_dir" add -A
git -C "$coord_dir" commit -q -m "Local-only commit for differing remote"
diff_head="$(git -C "$coord_dir" rev-parse HEAD)"
origin_before="$(git -C "$coord_dir" rev-parse origin/main)"
[ "$origin_before" != "$diff_head" ] \
  || test_fail "test setup expected the source sync remote to be behind"

lane_diff="$(pi-en-coord-lane --coord-dir "$coord_dir" \
  --coord-remote "$lane_remote" "$diff_id" 2>"$tmp/diff.err")"
diff_lane_coord="$(lane_field "$lane_diff" coord_dir)"
test_eq "yes" "$(lane_field "$lane_diff" created)" "differing remote lane created"
test_grep "lane coordination remote $lane_remote" "$tmp/diff.err"
test_grep "pushing them to the lane coordination remote" "$tmp/diff.err"
test_eq "$lane_remote" "$(lane_field "$lane_diff" coord_remote)" \
  "lane output names the lane coordination remote"
test_eq "$diff_head" "$(git -C "$lane_remote" rev-parse refs/heads/main)" \
  "pending commit was pushed to the lane coordination remote"
test_eq "$origin_before" "$(git -C "$coord_dir" rev-parse origin/main)" \
  "source sync remote was left untouched for a differing lane remote"
test_eq "$diff_head" "$(git -C "$diff_lane_coord" rev-parse HEAD)" \
  "differing remote lane clone contains the pending commit"
test_file_exists "$diff_lane_coord/$diff_path"
git -C "$coord_dir" diff --quiet \
  || test_fail "source coordination checkout was left dirty after the lane push"

# Re-running with the same differing remote reuses the lane untouched.
lane_diff_reuse="$(pi-en-coord-lane --coord-dir "$coord_dir" \
  --coord-remote "$lane_remote" "$diff_id")"
test_eq "no" "$(lane_field "$lane_diff_reuse" created)" \
  "reusing a differing remote lane does not recreate it"
test_eq "$diff_lane_coord" "$(lane_field "$lane_diff_reuse" coord_dir)" \
  "reused differing remote lane coordination clone"

# ---------------------------------------------------------------------------
# An unreachable lane coordination remote refuses lane creation and names the
# remote instead of cloning stale coordination.
# ---------------------------------------------------------------------------
unreach_path="$(new_item "Unreachable lane remote")"
unreach_id="$(basename "$unreach_path" .yaml)"
git -C "$coord_dir" add -A
git -C "$coord_dir" commit -q -m "Local commit with unreachable lane remote"
missing_remote="$tmp/missing-lane-remote.git"
if pi-en-coord-lane --coord-dir "$coord_dir" \
  --coord-remote "$missing_remote" "$unreach_id" \
  >"$tmp/unreach.out" 2>"$tmp/unreach.err"; then
  test_fail "lane creation succeeded with an unreachable lane remote"
fi
test_grep "lane coordination remote $missing_remote" "$tmp/unreach.err"
test_grep "--allow-stale-coord" "$tmp/unreach.err"
[ ! -e "$tmp/project/.pi-en/lanes/$unreach_id" ] \
  || test_fail "unreachable lane remote check left a partial lane behind"

# The explicit override still creates the lane from whatever the remote holds.
lane_stale="$(pi-en-coord-lane --coord-dir "$coord_dir" --allow-stale-coord \
  --coord-remote "$lane_remote" "$unreach_id")"
test_eq "yes" "$(lane_field "$lane_stale" created)" \
  "stale override creates the lane with a differing remote"

printf 'lane coordination remote guard tests passed\n'
