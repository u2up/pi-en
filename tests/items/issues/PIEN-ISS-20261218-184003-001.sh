#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
cd "$repo_root"
. tests/lib/test-helpers.sh

# Rendered guidance plus cross-surface agreement of the lint policy.
tests/pi-en-coordination-context.sh

# Canonical policy stays in the coordination sync protocol.
test_grep '^## Coordination lint policy$' \
  pi-skill-templates/agent-coordination/SYNC_PROTOCOL.md
test_grep 'pien coord lint --project-root . --repo-id pi-en' \
  pi-skill-templates/agent-coordination/SYNC_PROTOCOL.md
test_grep 'pien coord rules upgrade --preview' \
  pi-skill-templates/agent-coordination/SYNC_PROTOCOL.md
test_grep '--require-done-or-closed' \
  pi-skill-templates/agent-coordination/SYNC_PROTOCOL.md

# Count automatic process-level calls; the fake worker does not test whether
# a real agent follows the prose.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd -P)"

export HOME="$tmp/home"
mkdir -p "$HOME"
git config --global user.name "Lint Gate Test"
git config --global user.email "lint-gate@example.invalid"

project="$tmp/project"
coord="$project/.pi-en/coordination"
remote="$tmp/coordination.git"

mkdir -p "$project"
git -C "$project" init -q
git -C "$project" checkout -q -b main
git -C "$project" config user.name "Lint Gate Project"
git -C "$project" config user.email "project@example.invalid"
printf '/.pi-en/\n' >"$project/.gitignore"
printf 'version: 1\nrepo_id: pi-en\n' >"$project/.pi-en-coordination.yaml"
git -C "$project" add .gitignore .pi-en-coordination.yaml
git -C "$project" commit -q -m "Seed project"

git init --bare -q "$remote"
git --git-dir="$remote" symbolic-ref HEAD refs/heads/main
mkdir -p "$coord"
git -C "$coord" init -q
git -C "$coord" checkout -q -b main
git -C "$coord" config user.name "Lint Gate Coordination"
git -C "$coord" config user.email "coordination@example.invalid"
git -C "$coord" remote add origin "$remote"
printf '# Coordination rules\n' >"$coord/AGENTS.md"
printf 'project: pi-en\nitem_key: PIEN\n' >"$coord/PROJECT.md"
mkdir -p "$coord/repos/pi-en/issues/open" "$coord/repos/pi-en/issues/done"
cat >"$coord/repos/pi-en/REPO.md" <<'REPO_MD'
---
repo_id: pi-en
status: active
item_key: PIEN
project: pi-en
---

# pi-en
REPO_MD

write_issue() {
  local dir id status reviewed verified done_value event_type
  dir="$1"
  id="$2"
  status="$3"
  reviewed="$4"
  verified="$5"
  case "$status" in
    done)
      done_value="2026-12-18T19:00:00Z"
      event_type="done"
      ;;
    open)
      done_value="null"
      event_type="opened"
      ;;
    *)
      test_fail "unsupported status: $status"
      ;;
  esac
  cat >"$dir/$id.yaml" <<ITEM_YAML
schema: coordination-item/v1
id: $id
type: issue
status: $status
project: pi-en
title: '$id'
owner: null
priority: medium
created: 2026-12-18T19:00:00Z
updated: 2026-12-18T19:00:00Z
done: $done_value
closed: null
reviewed: $reviewed
verified: $verified
testable: yes
testability_note: null
current:
  event: evt-0001
  message: msg-0001
events:
  - id: evt-0001
    type: $event_type
    at: 2026-12-18T19:00:00Z
    actor:
      id: lint-gate-test
      role: architect
    message: msg-0001
messages:
  - id: msg-0001
    event: evt-0001
    body: |-
      # $id
ITEM_YAML
}

write_issue "$coord/repos/pi-en/issues/done" \
  PIEN-ISS-20261218-190001-001 done false false
write_issue "$coord/repos/pi-en/issues/open" \
  PIEN-ISS-20261218-190002-001 open false false

git -C "$coord" add .
git -C "$coord" commit -q -m "Seed coordination"
git -C "$coord" push -q -u origin main

# The runner prefers sibling helpers over PATH. Keep that layout in a copy
# and instrument lint in both locations, leaving the real pien dispatcher.
serial_scripts="$tmp/scripts"
cp -R "$repo_root/scripts" "$serial_scripts"
countbin="$tmp/countbin"
lint_log="$tmp/lint-invocations"
worker_log="$tmp/worker-invocations"
mkdir -p "$countbin"
cat >"$countbin/pi-en-coord-lint" <<'COUNTER'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$0" >>"${PI_EN_TEST_LINT_LOG:?}"
COUNTER
chmod +x "$countbin/pi-en-coord-lint"
rm "$serial_scripts/pi-en-coord-lint"
cp "$countbin/pi-en-coord-lint" "$serial_scripts/pi-en-coord-lint"

worker="$tmp/fake-pi-en"
cat >"$worker" <<'WORKER'
#!/usr/bin/env bash
set -euo pipefail
printf 'worker invoked\n' >>"${PI_EN_TEST_WORKER_LOG:?}"
exit 0
WORKER
chmod +x "$worker"

export PI_EN_TEST_LINT_LOG="$lint_log"
export PI_EN_TEST_WORKER_LOG="$worker_log"

run_serial_cycle() {
  local issue_id="$1" name="$2"
  (
    cd "$project"
    PATH="$countbin:$serial_scripts:$PATH" \
    PI_EN_COORD_LIB="$serial_scripts/pi-en-coord-lib.sh" \
    "$serial_scripts/pi-en-serial-roles" \
      --project-root "$project" \
      --coord-dir "$coord" \
      --agent-id lint-gate-worker \
      --issue "$issue_id" \
      --sleep 0 \
      --once \
      --ui none \
      --lock-file "$tmp/$name.lock" \
      --pi-en "$worker" \
      --role-manager "$repo_root/role-manager" \
      >"$tmp/$name.out" 2>"$tmp/$name.err"
  )
}

# A read-only reviewer cycle changes nothing and must not run full lint.
: >"$lint_log"
run_serial_cycle PIEN-ISS-20261218-190001-001 reviewer-cycle
test_grep 'launching reviewer job' "$tmp/reviewer-cycle.err"
reviewer_calls="$(wc -l <"$lint_log" | tr -d ' ')"
test_eq 0 "$reviewer_calls" 'read-only reviewer cycle must not invoke lint'

# A developer no-change cycle claims the item but must not run full lint.
: >"$lint_log"
run_serial_cycle PIEN-ISS-20261218-190002-001 developer-cycle
test_grep 'launching developer job' "$tmp/developer-cycle.err"
developer_calls="$(wc -l <"$lint_log" | tr -d ' ')"
test_eq 0 "$developer_calls" 'no-change developer cycle must not invoke lint'
dev_status="$(grep -m1 '^status: ' \
  "$coord/repos/pi-en/issues/open/PIEN-ISS-20261218-190002-001.yaml" \
  | sed 's/^status: //')"
test_eq claimed "$dev_status" 'developer serial cycle should claim the item'

test_file_exists "$worker_log"
worker_runs="$(wc -l <"$worker_log" | tr -d ' ')"
test_eq 2 "$worker_runs" 'both serial cycles should launch the fake worker'

# Positive control: let the real runner select its sibling pull helper. Have
# that helper simulate automatic lint calls through both resolution paths.
mv "$serial_scripts/pi-en-coord-pull" "$serial_scripts/pi-en-coord-pull.real"
cat >"$serial_scripts/pi-en-coord-pull" <<'PROBE_PULL'
#!/usr/bin/env bash
set -euo pipefail
helper_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
"$helper_dir/pi-en-coord-lint" "$@"
pi-en-coord-lint "$@"
pien coord lint "$@"
exec "$helper_dir/pi-en-coord-pull.real" "$@"
PROBE_PULL
chmod +x "$serial_scripts/pi-en-coord-pull"
: >"$lint_log"
run_serial_cycle PIEN-ISS-20261218-190001-001 probe-cycle
test_grep 'launching reviewer job' "$tmp/probe-cycle.err"
sibling_lint="$serial_scripts/pi-en-coord-lint"
expected_calls="$(printf '%s\n' "$sibling_lint" "$countbin/pi-en-coord-lint" "$sibling_lint")"
test_eq "$expected_calls" "$(<"$lint_log")" \
  'lint probe should record direct sibling, PATH, and pien dispatch calls'

printf 'PIEN-ISS-20261218-184003-001 passed (routine lint calls: reviewer=%s developer=%s)\n' \
  "$reviewer_calls" "$developer_calls"
