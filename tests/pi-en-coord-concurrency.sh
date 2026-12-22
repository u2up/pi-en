#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
export PI_EN_COORD_LIB="$repo_root/scripts/pi-en-coord-lib.sh"
export PI_EN_COORD_TEMPLATE_DIR="$repo_root/pi-skill-templates/agent-coordination"
export PATH="$repo_root/scripts:$PATH"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
unset PI_EN_COORD_REMOTE PI_EN_COORD_WORKSPACE \
  PI_EN_COORD_DIR PI_EN_COORD_AGENT_ID PI_EN_COORD_PROJECT PI_EN_COORD_PROJECT_KEY PI_EN_COORD_ROLE
mkdir -p "$HOME" "$tmp/seed"
git config --global user.name "Coordination Test"
git config --global user.email "coordination-test@example.invalid"

cd "$tmp/seed"
pi-en-coord-init \
  --root "$tmp/remotes" \
  --project pi-en \
  --agent-id seed-agent \
  --dir .pi-en/coordination >/dev/null

item_path="$(pi-en-coord-new \
  --coord-dir .pi-en/coordination \
  --repo-id pi-en \
  "Exercise concurrent claim handling" | tail -n 1)"
item_id="$(grep '^id: ' ".pi-en/coordination/$item_path" | sed 's/^id: //')"
pi-en-coord-push \
  --coord-dir .pi-en/coordination \
  -m "Add concurrent claim test item" >/dev/null

cd "$tmp"
agent_a_project="$tmp/agent-a-project"
agent_b_project="$tmp/agent-b-project"
agent_a_coord="$agent_a_project/.pi-en/coordination"
agent_b_coord="$agent_b_project/.pi-en/coordination"
mkdir -p "$agent_a_project" "$agent_b_project"
(
  cd "$agent_a_project"
  pi-en-coord-clone \
    --root "$tmp/remotes" \
    --project pi-en \
    --dir .pi-en/coordination >/dev/null
)
(
  cd "$agent_b_project"
  pi-en-coord-clone \
    --root "$tmp/remotes" \
    --project pi-en \
    --dir .pi-en/coordination >/dev/null
)

pi-en-coord-claim \
  --coord-dir "$agent_a_coord" \
  --repo-id pi-en \
  --agent-id agent-a \
  "$item_id" >/dev/null

if pi-en-coord-claim \
  --coord-dir "$agent_b_coord" \
  --repo-id pi-en \
  --agent-id agent-b \
  --no-pull \
  "$item_id" >/dev/null 2>&1; then
  printf 'expected stale push claim to fail\n' >&2
  exit 1
fi

git -C "$agent_b_coord" fetch origin >/dev/null
git -C "$agent_b_coord" reset --hard origin/main >/dev/null

if pi-en-coord-claim \
  --coord-dir "$agent_b_coord" \
  --repo-id pi-en \
  --agent-id agent-b \
  "$item_id" >/dev/null 2>&1; then
  printf 'expected owned claim to fail\n' >&2
  exit 1
fi

if pi-en-coord-done \
  --coord-dir "$agent_b_coord" \
  --repo-id pi-en \
  --agent-id agent-b \
  "$item_id" >/dev/null 2>&1; then
  printf 'expected done by non-owner to fail\n' >&2
  exit 1
fi

done_path="$(pi-en-coord-done \
  --coord-dir "$agent_a_coord" \
  --repo-id pi-en \
  --agent-id agent-a \
  --result "Done by owning agent." \
  "$item_id" | tail -n 1)"

test -f "$agent_a_coord/$done_path"
grep -q '^status: done$' "$agent_a_coord/$done_path"
grep -q '^owner: agent-a$' "$agent_a_coord/$done_path"

if pi-en-coord-close \
  --coord-dir "$agent_a_coord" \
  --repo-id pi-en \
  --agent-id agent-a \
  "$item_id" >/dev/null 2>&1; then
  printf 'expected close before review/verification to fail\n' >&2
  exit 1
fi

pi-en-coord-review \
  --coord-dir "$agent_b_coord" \
  --repo-id pi-en \
  --agent-id reviewer-b \
  --role reviewer \
  --pass \
  "$item_id" >/dev/null

pi-en-coord-verify \
  --coord-dir "$agent_b_coord" \
  --repo-id pi-en \
  --agent-id tester-b \
  --role tester \
  --pass \
  "$item_id" >/dev/null

closed_path="$(pi-en-coord-close \
  --coord-dir "$agent_b_coord" \
  --repo-id pi-en \
  --agent-id tester-b \
  --role tester \
  --result "Closed after review and verification." \
  "$item_id" | tail -n 1)"

test -f "$agent_b_coord/$closed_path"
grep -q '^status: closed$' "$agent_b_coord/$closed_path"
grep -q '^owner: agent-a$' "$agent_b_coord/$closed_path"
grep -q '^reviewed: true$' "$agent_b_coord/$closed_path"
grep -q '^verified: true$' "$agent_b_coord/$closed_path"

pi-en-coord-pull --coord-dir "$agent_a_coord" >/dev/null
test -f "$agent_a_coord/$closed_path"
grep -q '^status: closed$' "$agent_a_coord/$closed_path"

printf 'subject length check\n' >"$agent_b_coord/decisions/subject-length.md"
long_subject="xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"
if pi-en-coord-push \
  --coord-dir "$agent_b_coord" \
  -m "$long_subject" >/dev/null 2>&1; then
  printf 'expected long commit subject to fail\n' >&2
  exit 1
fi

git -C "$agent_b_coord" reset --hard HEAD >/dev/null
git -C "$agent_b_coord" clean -fd >/dev/null

# ---------------------------------------------------------------------------
# Two-writer land race: two independent candidates are prepared on the same
# base. The first land advances the base; the second land detects the move,
# re-prepares onto the new base, carries the gate, and advances again. Both
# writer commits survive and the final base matches the recorded land.
# ---------------------------------------------------------------------------
race_origin="$tmp/race-origin.git"
race_seed="$tmp/race-seed"
race_a="$tmp/race-a"
race_b="$tmp/race-b"
git init -q --bare "$race_origin"
git init -q "$race_seed"
git -C "$race_seed" symbolic-ref HEAD refs/heads/main
git -C "$race_seed" config user.name "Coordination Test"
git -C "$race_seed" config user.email "coordination-test@example.invalid"
printf 'race base\n' >"$race_seed/base.txt"
git -C "$race_seed" add base.txt
git -C "$race_seed" commit -q -m "Race base"
git -C "$race_seed" remote add origin "$race_origin"
git -C "$race_seed" push -q -u origin "$(git -C "$race_seed" symbolic-ref --short HEAD)"
race_base="$(git -C "$race_seed" rev-parse HEAD)"
git --git-dir="$race_origin" symbolic-ref HEAD refs/heads/main
git clone -q "$race_origin" "$race_a"
git clone -q "$race_origin" "$race_b"
for clone in "$race_a" "$race_b"; do
  git -C "$clone" config user.name "Coordination Test"
  git -C "$clone" config user.email "coordination-test@example.invalid"
done

race_item_a="$(pi-en-coord-new \
  --coord-dir "$agent_a_coord" \
  --repo-id pi-en \
  "Race land A" | tail -n 1)"
race_item_a_id="$(grep '^id: ' "$agent_a_coord/$race_item_a" | sed 's/^id: //')"
race_item_b="$(pi-en-coord-new \
  --coord-dir "$agent_a_coord" \
  --repo-id pi-en \
  "Race land B" | tail -n 1)"
race_item_b_id="$(grep '^id: ' "$agent_a_coord/$race_item_b" | sed 's/^id: //')"
pi-en-coord-push --coord-dir "$agent_a_coord" \
  -m "Add race land items" >/dev/null

pi-en-coord-claim \
  --coord-dir "$agent_a_coord" \
  --repo-id pi-en \
  --agent-id race-a \
  "$race_item_a_id" >/dev/null
pi-en-coord-claim \
  --coord-dir "$agent_b_coord" \
  --repo-id pi-en \
  --agent-id race-b \
  "$race_item_b_id" >/dev/null

(
  cd "$race_a"
  git checkout -q -b "issue/$race_item_a_id"
  printf 'writer a\n' >a.txt
  git add a.txt
  git commit -q -m "Writer A"
)
race_a_commit="$(git -C "$race_a" rev-parse HEAD)"
(
  cd "$race_b"
  git checkout -q -b "issue/$race_item_b_id"
  printf 'writer b\n' >b.txt
  git add b.txt
  git commit -q -m "Writer B"
)
race_b_commit="$(git -C "$race_b" rev-parse HEAD)"

PI_EN_COORD_PROJECT_ROOT="$race_a" pi-en-coord-done \
  --coord-dir "$agent_a_coord" \
  --repo-id pi-en \
  --agent-id race-a \
  --role developer \
  --result "Race A done." \
  "$race_item_a_id" >/dev/null
PI_EN_COORD_PROJECT_ROOT="$race_b" pi-en-coord-done \
  --coord-dir "$agent_b_coord" \
  --repo-id pi-en \
  --agent-id race-b \
  --role developer \
  --result "Race B done." \
  "$race_item_b_id" >/dev/null

pi-en-coord-review --coord-dir "$agent_a_coord" --repo-id pi-en \
  --agent-id reviewer-a --role reviewer --pass "$race_item_a_id" >/dev/null
PI_EN_COORD_ROLE=tester pi-en-coord-verify --coord-dir "$agent_a_coord" \
  --repo-id pi-en --agent-id tester-a --pass "$race_item_a_id" >/dev/null
pi-en-coord-review --coord-dir "$agent_b_coord" --repo-id pi-en \
  --agent-id reviewer-b --role reviewer --pass "$race_item_b_id" >/dev/null
PI_EN_COORD_ROLE=tester pi-en-coord-verify --coord-dir "$agent_b_coord" \
  --repo-id pi-en --agent-id tester-b --pass "$race_item_b_id" >/dev/null

PI_EN_COORD_PROJECT_ROOT="$race_a" pi-en-coord-integrate \
  --coord-dir "$agent_a_coord" --repo-id pi-en --agent-id race-a \
  --role developer --base main --base-commit "$race_base" \
  --prepared-commit "$race_a_commit" \
  --prepared-tree "$(git -C "$race_a" rev-parse HEAD^{tree})" \
  "$race_item_a_id" >/dev/null
PI_EN_COORD_PROJECT_ROOT="$race_b" pi-en-coord-integrate \
  --coord-dir "$agent_b_coord" --repo-id pi-en --agent-id race-b \
  --role developer --base main --base-commit "$race_base" \
  --prepared-commit "$race_b_commit" \
  --prepared-tree "$(git -C "$race_b" rev-parse HEAD^{tree})" \
  "$race_item_b_id" >/dev/null

PI_EN_COORD_PROJECT_ROOT="$race_a" pi-en-coord-integrate \
  --coord-dir "$agent_a_coord" --repo-id pi-en --agent-id race-a \
  --role developer --land --project-dir "$race_a" --remote origin \
  "$race_item_a_id" >/dev/null

PI_EN_COORD_PROJECT_ROOT="$race_b" pi-en-coord-integrate \
  --coord-dir "$agent_b_coord" --repo-id pi-en --agent-id race-b \
  --role developer --land --project-dir "$race_b" --remote origin \
  "$race_item_b_id" >/dev/null

race_item_a_done="$(find "$agent_a_coord/repos/pi-en/issues" -name "$race_item_a_id.yaml" | head -n 1)"
race_item_b_done="$(find "$agent_b_coord/repos/pi-en/issues" -name "$race_item_b_id.yaml" | head -n 1)"
race_final="$(git --git-dir="$race_origin" rev-parse main)"
test -f "$race_item_a_done"
test -f "$race_item_b_done"
grep -q '^integration_landed: true$' "$race_item_a_done"
grep -q '^integration_landed: true$' "$race_item_b_done"
grep -q '^integration_carried: true$' "$race_item_b_done"
grep -q "^integration_landed_commit: $race_final\$" "$race_item_b_done"
git --git-dir="$race_origin" cat-file -e main:a.txt
git --git-dir="$race_origin" cat-file -e main:b.txt

printf 'agent coordination concurrency tests passed\n'
