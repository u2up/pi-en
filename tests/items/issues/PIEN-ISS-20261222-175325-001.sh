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

# ---------------------------------------------------------------------------
# Help advertises the stale-source override.
# ---------------------------------------------------------------------------
pi-en-coord-lane --help >"$tmp/help" 2>&1
test_grep "--allow-stale-coord" "$tmp/help"

# ---------------------------------------------------------------------------
# A clean, synced source checkout creates the lane as before.
# ---------------------------------------------------------------------------
clean_path="$(new_item "Clean source")"
clean_id="$(basename "$clean_path" .yaml)"
pi-en-coord-push --coord-dir "$coord_dir" --agent-id agent-a \
  -m "Seed clean item" >/dev/null

lane_clean="$(pi-en-coord-lane --coord-dir "$coord_dir" "$clean_id" 2>"$tmp/clean.err")"
clean_lane_project="$(lane_field "$lane_clean" project_root)"
clean_lane_coord="$(lane_field "$lane_clean" coord_dir)"
test_eq "yes" "$(lane_field "$lane_clean" created)" "clean source lane created"
test_file_exists "$clean_lane_coord/$clean_path"
if grep -q "not on" "$tmp/clean.err"; then
  test_fail "clean source lane creation mentioned stale coordination"
fi

# ---------------------------------------------------------------------------
# Local commits ahead of the remote are pushed before the lane coordination
# clone is created, so the lane never silently starts from stale coordination.
# ---------------------------------------------------------------------------
ahead_path="$(new_item "Ahead source")"
ahead_id="$(basename "$ahead_path" .yaml)"
git -C "$coord_dir" add -A
git -C "$coord_dir" commit -q -m "Local-only coordination commit"
local_head="$(git -C "$coord_dir" rev-parse HEAD)"

lane_ahead="$(pi-en-coord-lane --coord-dir "$coord_dir" "$ahead_id" 2>"$tmp/ahead.err")"
ahead_lane_coord="$(lane_field "$lane_ahead" coord_dir)"
test_eq "yes" "$(lane_field "$lane_ahead" created)" "ahead source lane created"
test_grep "not on origin/main" "$tmp/ahead.err"
test_grep "pushing them before creating the lane" "$tmp/ahead.err"
test_eq "$local_head" "$(git -C "$coord_dir" rev-parse origin/main)" \
  "pending coordination commit was pushed to the remote"
test_eq "$local_head" "$(git -C "$ahead_lane_coord" rev-parse HEAD)" \
  "lane coordination clone contains the pushed commit"
test_file_exists "$ahead_lane_coord/$ahead_path"
git -C "$coord_dir" diff --quiet \
  || test_fail "source coordination checkout was left dirty after the push"

# ---------------------------------------------------------------------------
# An uncommitted source checkout refuses lane creation and names both the
# condition and the override. Reusing an existing lane is unaffected.
# ---------------------------------------------------------------------------
dirty_path="$(new_item "Dirty source")"
dirty_id="$(basename "$dirty_path" .yaml)"
if pi-en-coord-lane --coord-dir "$coord_dir" "$dirty_id" \
  >"$tmp/dirty.out" 2>"$tmp/dirty.err"; then
  test_fail "lane creation succeeded from a dirty coordination checkout"
fi
test_grep "uncommitted changes" "$tmp/dirty.err"
test_grep "--allow-stale-coord" "$tmp/dirty.err"
[ ! -e "$tmp/project/.pi-en/lanes/$dirty_id" ] \
  || test_fail "dirty source check left a partial lane behind"

lane_reuse="$(pi-en-coord-lane --coord-dir "$coord_dir" "$clean_id")"
test_eq "no" "$(lane_field "$lane_reuse" created)" \
  "reusing a lane ignores a dirty source checkout"
test_eq "$clean_lane_project" "$(lane_field "$lane_reuse" project_root)" \
  "reused lane project root"

# The explicit override deliberately creates the lane from the remote state.
lane_dirty="$(pi-en-coord-lane --coord-dir "$coord_dir" --allow-stale-coord "$dirty_id")"
test_eq "yes" "$(lane_field "$lane_dirty" created)" \
  "stale override creates the lane"

# ---------------------------------------------------------------------------
# When the pending commits cannot be pushed, lane creation fails and reports
# the unreachable remote instead of cloning stale coordination.
# ---------------------------------------------------------------------------
fail_path="$(new_item "Unpushable source")"
fail_id="$(basename "$fail_path" .yaml)"
git -C "$coord_dir" add -A
git -C "$coord_dir" commit -q -m "Local commit with unreachable remote"
origin_url="$(git -C "$coord_dir" remote get-url origin)"
git -C "$coord_dir" remote set-url origin "$tmp/missing-remote.git"
if pi-en-coord-lane --coord-dir "$coord_dir" "$fail_id" \
  >"$tmp/fail.out" 2>"$tmp/fail.err"; then
  git -C "$coord_dir" remote set-url origin "$origin_url"
  test_fail "lane creation succeeded while the pending push failed"
fi
git -C "$coord_dir" remote set-url origin "$origin_url"
test_grep "not on origin/main" "$tmp/fail.err"
test_grep "push failed" "$tmp/fail.err"
test_grep "--allow-stale-coord" "$tmp/fail.err"
[ ! -e "$tmp/project/.pi-en/lanes/$fail_id" ] \
  || test_fail "failed push check left a partial lane behind"

printf 'stale coordination lane guard tests passed\n'
