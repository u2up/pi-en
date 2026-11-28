#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
. "$repo_root/tests/lib/test-helpers.sh"
export PATH="$repo_root/scripts:$PATH"
export PI_EN_COORD_LIB="$repo_root/scripts/pi-en-coord-lib.sh"
export PI_EN_COORD_TEMPLATE_DIR="$repo_root/pi-skill-templates/agent-coordination"
unset PI_EN_COORD_DIR PI_EN_COORD_REMOTE PI_EN_COORD_REPO_ID PI_EN_COORD_AGENT_ID \
  PI_EN_COORD_PROJECT PI_EN_COORD_PROJECT_KEY

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
mkdir -p "$HOME" "$tmp/project"
git config --global user.name 'Verification Test'
git config --global user.email 'verify-test@example.invalid'
cd "$tmp/project"
git init -q
PI_EN_COORD_ROLE=architect pien coord bootstrap --project verify-test \
  --repo-id verify-test --no-status >/dev/null
git add .pi-en-coordination.yaml
git commit -qm 'Seed project'
branch="$(git branch --show-current)"
commit="$(git rev-parse HEAD)"
coord=.pi-en/coordination
printf '#!/usr/bin/env bash\nexit 1\n' >"$tmp/unexpected-worker"
chmod +x "$tmp/unexpected-worker"

new_done_issue() {
  local path id
  path="$(pien coord new --role architect "$1")"
  id="$(basename "$path" .yaml)"
  pien coord claim --role developer --agent-id dev "$id" >/dev/null
  pien coord done --role developer --agent-id dev \
    --implementation-ref "verify-test:$branch@$commit" "$id" >/dev/null
  printf '%s\n' "$id"
}

verify() {
  pi-en-coord-verify --role tester --agent-id test-worker "$@" >/dev/null
}

reject() {
  local expected="$1" before
  shift
  before="$(git -C "$coord" rev-parse HEAD)"
  if "$@" >"$tmp/rejected" 2>&1; then
    test_fail "unexpected success: $*"
  fi
  test_grep "$expected" "$tmp/rejected"
  test_eq "$before" "$(git -C "$coord" rev-parse HEAD)" 'no rejected transition committed'
  test_eq '' "$(git -C "$coord" status --short)" 'no rejected transition applied'
}

serial() {
  if ! pi-en-serial-roles --dry-run --once --pi-en "$tmp/unexpected-worker" \
    --role-manager "$repo_root/role-manager" "$@" >"$tmp/serial" 2>&1; then
    test_fail "serial dry run failed: $(<"$tmp/serial")"
  fi
}

assert_handoff() {
  test_grep '^status: done$' "$file"
  test_grep '^owner: dev$' "$file"
  test_eq "$done_at" "$(grep '^done:' "$file")" 'unchanged done timestamp'
  test_grep '^reviewed: true$' "$file"
  test_grep '^verified: false$' "$file"
  test_grep '^    implementation_refs:$' "$file"
  test_grep "^        commit: $commit$" "$file"
}

id="$(new_done_issue 'Reviewed handoff')"
other="$(new_done_issue 'Reviewer fallback')"
file="$coord/repos/verify-test/issues/done/$id.yaml"
done_at="$(grep '^done:' "$file")"
reject 'requires a reviewed, unverified done issue' \
  verify --force --block "$id" --result 'Missing test runtime'
pien coord review --role reviewer --pass "$id" >/dev/null
reject 'requires --result' verify --block "$id" --result $' \n\t'
reject 'is not blocked' verify --resume "$id"
reject 'choose only one' verify --pass --block "$id" --result 'Missing test runtime'
serial
test_grep "^selected role=tester item=$id$" "$tmp/serial"

reason='Native CLI required; command -v found no installation.'
pien coord verify --role tester --agent-id test-worker --block "$id" --result "$reason" >/dev/null
assert_handoff
test_grep '^verification_blocked: true$' "$file"
test_grep '^    type: verification_blocked$' "$file"
test_grep '^      id: test-worker$' "$file"
test_grep '^      role: tester$' "$file"
test_grep "$reason" "$file"
test_eq "$(git -C "$coord" rev-parse HEAD)" \
  "$(git -C "$coord" ls-remote origin "refs/heads/$(git -C "$coord" branch --show-current)" | cut -f1)" \
  'block pushed to remote'
reject 'already blocked' verify --block "$id" --result "$reason"
reject 'use --resume first' verify "$id"
reject 'use --resume first' verify --force --fail "$id"
reject 'must be verified before final close' pien coord close "$id"
serial
test_grep "^selected role=reviewer item=$other$" "$tmp/serial"
serial --issue "$id"
test_grep '^selected role=none item=none$' "$tmp/serial"
serial --issue "$id" --issue "$other"
test_grep "^selected role=reviewer item=$other$" "$tmp/serial"

verify --resume "$id"
assert_handoff
test_grep '^verification_blocked: false$' "$file"
test_grep '^    type: verification_resumed$' "$file"
reject 'must be verified before final close' pien coord close "$id"
serial
test_grep "^selected role=tester item=$id$" "$tmp/serial"
serial --issue "$id"
test_grep "^selected role=tester item=$id$" "$tmp/serial"
test_grep --block "$tmp/serial"
test_grep 'observed.*implementation.*defect' "$tmp/serial"
verify --pass "$id" --result 'Manual checks passed.'
test_grep '^verified: true$' "$file"
reject 'requires a reviewed, unverified done issue' verify --block "$id" --result "$reason"
pien coord close --role manager "$id" >/dev/null
test_grep '^status: closed$' "$coord/repos/verify-test/issues/closed/$id.yaml"

pien coord review --role reviewer --pass "$other" >/dev/null
verify --block "$other" --result "$reason"
verify --resume "$other"
verify --fail "$other" --result 'Observed wrong exit status in verification.'
file="$coord/repos/verify-test/issues/open/$other.yaml"
for state in 'status: open' 'owner: null' 'done: null' 'reviewed: false' 'verified: false'; do
  test_grep "^$state$" "$file"
done
test_grep '^    type: verification_failed$' "$file"
reject 'requires a reviewed, unverified done issue' verify --force --block "$other" --result "$reason"

printf 'ok - verification blockers preserve review and defer serial selection until resume\n'
