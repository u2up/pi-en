#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
export PI_EN_COORD_LIB="$repo_root/scripts/pi-en-coord-lib.sh"
export PI_EN_COORD_TEMPLATE_DIR="$repo_root/pi-skill-templates/agent-coordination"
export PATH="$repo_root/scripts:$PATH"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
unset PI_EN_COORD_REMOTE PI_EN_COORD_WORKSPACE PI_EN_COORD_DIR \
  PI_EN_COORD_AGENT_ID PI_EN_COORD_PROJECT PI_EN_COORD_PROJECT_KEY \
  PI_EN_COORD_ROLE PI_EN_COORD_REPO_ID PI_EN_COORD_PROJECT_ROOT
mkdir -p "$HOME" "$tmp/project"
git config --global user.name "Candidate Guard Test"
git config --global user.email "candidate-guard@example.invalid"

fail() {
  printf 'not ok - %s\n' "$*" >&2
  exit 1
}

cd "$tmp/project"
pi-en-coord-init \
  --root "$tmp/remotes" \
  --project pi-en \
  --agent-id agent-a \
  --dir .pi-en/coordination >/dev/null
coord="$tmp/project/.pi-en/coordination"

new_issue() {
  pi-en-coord-new \
    --coord-dir "$coord" \
    --repo-id pi-en \
    --agent-id agent-a \
    --role architect \
    "$1" | tail -n 1
}

# A testable: yes scaffold can be created before its item-matched test exists.
# The narrow guard must not run full lint or scan for the missing script.
new_path="$(new_issue "Valid scaffold without a test yet")"
case "$new_path" in
  repos/pi-en/issues/open/*.yaml) ;;
  *) fail "unexpected scaffold path: $new_path" ;;
esac
test -f "$coord/$new_path" || fail "valid scaffold was not created"
new_id="$(basename "$new_path" .yaml)"
test ! -e "$tmp/project/tests/items/issues/$new_id.sh" \
  || fail "fixture unexpectedly already has an item-matched test"
grep -q '^testable: yes$' "$coord/$new_path" \
  || fail "valid scaffold is missing its testability declaration"
grep -q '^current:$' "$coord/$new_path" || fail "valid scaffold is missing history"

# A rejected scaffold leaves no file behind and reports why.
bad_id="PIEN-FRQ-20260101-000000-999"
if pi-en-coord-new \
  --coord-dir "$coord" \
  --repo-id pi-en \
  --agent-id agent-a \
  --role architect \
  --type issue \
  --id "$bad_id" \
  "Rejected scaffold" >"$tmp/scaffold.out" 2>"$tmp/scaffold.err"; then
  fail "scaffold with a mismatched id type code unexpectedly succeeded"
fi
grep -q 'id type code FRQ does not match type issue (ISS)' "$tmp/scaffold.err" \
  || fail "missing id type-code diagnostic for rejected scaffold"
test ! -e "$coord/repos/pi-en/issues/open/$bad_id.yaml" \
  || fail "rejected scaffold left a file behind"
test ! -e "$coord/repos/pi-en/issues/done/$bad_id.yaml" \
  || fail "rejected scaffold moved a file"

# Commit the reusable fixtures so the index and paths are stable.
git -C "$coord" add -A
git -C "$coord" commit -q -m "Seed candidate guard fixtures"

# Build the malformed generated-ID fixtures up front so a single commit can
# settle the tree before the pre-existing staged change is introduced.
claim_path="$(new_issue "Rejected claim item")"
claim_id="$(basename "$claim_path" .yaml)"
sed -i '/^testable:/d' "$coord/$claim_path"
claim_before="$(cat "$coord/$claim_path")"

move_path="$(new_issue "Rejected move item")"
move_id="$(basename "$move_path" .yaml)"
sed -i '/^testable:/d' "$coord/$move_path"
move_before="$(cat "$coord/$move_path")"

git -C "$coord" add -A
git -C "$coord" commit -q -m "Seed malformed fixtures"

# A pre-existing staged change must survive rejected lifecycle work.
printf 'staged marker\n' >"$coord/staged-marker.txt"
git -C "$coord" add staged-marker.txt
staged_before="$(git -C "$coord" diff --cached)"

# A generated-ID issue that is missing its testability declaration cannot be
# claimed, and the rejected in-place update must not touch the record.
if pi-en-coord-claim \
  --coord-dir "$coord" \
  --repo-id pi-en \
  --agent-id agent-a \
  --role developer \
  --no-pull \
  --no-push \
  "$claim_id" >"$tmp/claim.out" 2>"$tmp/claim.err"; then
  fail "claim of an incomplete generated-ID issue unexpectedly succeeded"
fi
grep -q 'must declare testable' "$tmp/claim.err" \
  || fail "missing testability diagnostic for rejected claim"
test "$(cat "$coord/$claim_path")" = "$claim_before" \
  || fail "rejected claim changed item contents"
grep -q '^status: open$' "$coord/$claim_path" \
  || fail "rejected claim changed the status"
test "$(git -C "$coord" diff --cached)" = "$staged_before" \
  || fail "rejected claim changed pre-existing staged changes"

# A generated-ID issue that is missing its testability declaration cannot move
# through `done`, and the open record stays put.
if pi-en-coord-done \
  --coord-dir "$coord" \
  --repo-id pi-en \
  --agent-id agent-a \
  --role developer \
  --result "Should be rejected." \
  --no-pull \
  --no-push \
  "$move_id" >"$tmp/done.out" 2>"$tmp/done.err"; then
  fail "done of an incomplete generated-ID issue unexpectedly succeeded"
fi
grep -q 'must declare testable' "$tmp/done.err" \
  || fail "missing testability diagnostic for rejected move"
test -f "$coord/$move_path" || fail "rejected move removed the open item"
test ! -e "$coord/repos/pi-en/issues/done/$move_id.yaml" \
  || fail "rejected move relocated the item"
grep -q '^status: open$' "$coord/$move_path" \
  || fail "rejected move changed the status"
test "$(cat "$coord/$move_path")" = "$move_before" \
  || fail "rejected move changed item contents"
test "$(git -C "$coord" diff --cached)" = "$staged_before" \
  || fail "rejected move changed pre-existing staged changes"

# Documented --force behavior still bypasses the narrow guard; the resulting
# record may still fail the authoritative full lint.
forced_path="$(pi-en-coord-done \
  --coord-dir "$coord" \
  --repo-id pi-en \
  --agent-id agent-a \
  --role developer \
  --force \
  --result "Forced transition." \
  --no-pull \
  --no-push \
  "$move_id" | tail -n 1)"
test "$forced_path" = "repos/pi-en/issues/done/$move_id.yaml" \
  || fail "forced done wrote an unexpected path: $forced_path"
grep -q '^status: done$' "$coord/$forced_path" \
  || fail "forced done did not record the done status"
if pi-en-coord-lint \
  --coord-dir "$coord" \
  --project-root "$tmp/project" \
  --repo-id pi-en >"$tmp/lint.out" 2>"$tmp/lint.err"; then
  fail "full lint unexpectedly accepted the forced record"
fi
grep -q 'must declare testable' "$tmp/lint.err" \
  || fail "full lint did not report the forced record"

printf 'ok - lifecycle candidates are validated before publishing\n'
