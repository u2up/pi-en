#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$repo_root/tests/lib/test-helpers.sh"
unset PIEN_AGENT PI_EN_INSIDE_SANDBOX PI_EN_COORD_DIR PI_EN_COORD_ROLE \
  PI_EN_COORD_AGENT_ID PI_EN_COORD_TEMPLATE_DIR PI_EN_ROLE_MANAGER_PACKAGE

fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
fixture="$(cd "$fixture" && pwd -P)"
export HOME="$fixture/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_CEILING_DIRECTORIES="$fixture"
pien="$repo_root/pien"
project="$fixture/project with spaces"
coord="$project/.pi-en/coordination"
minimal="$fixture/minimal-bin"
export PIEN_TEST_CAPTURE="$fixture/capture"
mkdir -p "$HOME" "$minimal" "$project/nested/bin" "$project/bin" "$fixture/outside"
for name in bash git dirname cat; do
  ln -s "$(type -P "$name")" "$minimal/$name"
done

git init -q "$project"
# If the adapter looks up a relative PATH entry after cd, this stub is wrong.
printf '#!/usr/bin/env bash\nexit 99\n' > "$project/bin/claude"
cat > "$project/nested/bin/claude" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = --help ]; then
  printf 'native Claude help\n'
  exit 0
fi
printf '%s\0' "$PWD" "$PIEN_AGENT" "$PI_EN_COORD_DIR" "$(command -v pien)" \
  "${PI_EN_COORD_AGENT_ID:-}" "${PI_EN_COORD_ROLE:-}" "$@" > "$PIEN_TEST_CAPTURE"
exit "${PIEN_TEST_EXIT:-0}"
STUB
chmod +x "$project/bin/claude" "$project/nested/bin/claude"
cd "$project/nested"

run() {
  local expected_status="$1" actual_status=0
  shift
  rm -f "$PIEN_TEST_CAPTURE"
  PATH="bin:$minimal" "$pien" "$@" >"$fixture/out" 2>"$fixture/err" || actual_status=$?
  test_eq "$expected_status" "$actual_status" "pien $* ($(<"$fixture/err"))"
}

records() {
  test_file_exists "$PIEN_TEST_CAPTURE"
  mapfile -d '' -t record < "$PIEN_TEST_CAPTURE"
  test_eq claude "${record[1]}" 'selected agent'
  test_eq "$repo_root/scripts/pien" "${record[3]}" 'worker dispatcher'
}

args_are() {
  local offset="$1" arg
  shift
  test_eq "$#" "$((${#record[@]} - offset))" 'native argument count'
  for arg in "$@"; do
    test_eq "$arg" "${record[offset]}" "native argument at record offset $offset"
    offset=$((offset + 1))
  done
}

run 0 --agent claude
records
args_are 6
test_eq "$project" "${record[0]}" 'launch from the Git root'
test_eq "$coord" "${record[2]}" 'default coordination path'
PIEN_AGENT=claude run 0 'Inspect this project'
records
args_are 6 'Inspect this project'
PIEN_AGENT=pi run 0 run --agent claude -- --agent pi --raw '' $'two\nlines'
records
args_are 6 --agent pi --raw '' $'two\nlines'
PIEN_AGENT=codex run 0 --agent=claude -- -- --runtime host
records
args_are 6 -- --runtime host
PIEN_TEST_EXIT=23 run 23 --agent claude 'Return native exit status'
run 0 --agent claude help run
test_grep '^native Claude help$' "$fixture/out"
(
  cd "$fixture/outside"
  ln -s "$project/nested/bin" bin
  PI_EN_COORD_DIR=custom-coord run 0 --agent claude
  records
  test_eq "$PWD" "${record[0]}" 'launch outside Git'
  test_eq "$PWD/custom-coord" "${record[2]}" 'relative coordination path outside Git'
)
[ ! -e "$project/.pi-en" ] || test_fail 'unattached launch created coordination state'

mkdir -p "$coord"
git init -q "$coord"
printf '# Fixture coordination rules\n' > "$coord/AGENTS.md"

context_contains() {
  [[ "${record[7]}" == *"$1"* ]] || test_fail "missing from appended prompt: $1"
}

PI_EN_COORD_DIR=.pi-en/coordination PI_EN_COORD_AGENT_ID=claude-worker \
  PI_EN_COORD_ROLE=reviewer run 0 --agent claude 'Read the issue'
records
test_eq "$coord" "${record[2]}" 'relative coordination path resolved at Git root'
test_eq claude-worker "${record[4]}" 'worker identity'
test_eq reviewer "${record[5]}" 'worker role'
test_eq --append-system-prompt "${record[6]}" 'invocation-local prompt flag'
context_contains "$coord/AGENTS.md"
context_contains 'pien coord pull'
context_contains 'pi-skill-templates/agent-coordination/SKILL.md'
context_contains 'Active role: reviewer'
context_contains 'role-manager/roles/reviewer.md'
args_are 8 'Read the issue'

skill="$coord/.pi/skills/agent-coordination/SKILL.md"
role="$project/.pi/roles/reviewer.md"
mkdir -p "$(dirname "$skill")" "$(dirname "$role")"
printf '# Fixture skill\n' > "$skill"
printf '# Fixture reviewer\n' > "$role"
# Track the expected project and coordination files separately, without nesting
# one Git index inside the other.
printf '\n/.pi-en/\n/nested/\n/bin/\n' >> "$project/.git/info/exclude"
git -C "$project" add .pi/roles/reviewer.md
git -C "$coord" add .
for repo in "$project" "$coord"; do
  git -C "$repo" -c user.name=Tester -c user.email=tester@example.invalid commit -qm 'Track fixture guidance'
done
project_head="$(git -C "$project" rev-parse HEAD)"
coord_head="$(git -C "$coord" rev-parse HEAD)"
PI_EN_COORD_ROLE=reviewer run 0 --agent claude -- --append-system-prompt 'Native addition' 'Read the issue'
records
context_contains "$skill"
context_contains "$role"
args_are 8 --append-system-prompt 'Native addition' 'Read the issue'

reject() {
  local message="$1"
  shift
  run 2 "$@"
  grep -Fq -- "$message" "$fixture/err" || test_fail "missing diagnostic: $message"
  [ ! -e "$PIEN_TEST_CAPTURE" ] || test_fail "refused command launched: pien $*"
}

PI_EN_COORD_ROLE='../reviewer' reject 'invalid coordination role' --agent claude
PI_EN_COORD_ROLE=unknown-role reject 'role guidance not found' --agent claude
reject 'unknown agent: unknown' --agent unknown
PIEN_AGENT=unknown reject 'unknown agent: unknown'
for option in --runtime=host --flake=.#agent --devshell=agent; do
  reject "runtime selection is not supported for agent 'claude'" run --agent claude "$option"
done
for capability in shell sandbox; do
  reject "$capability is not supported for agent 'claude'" --agent claude "$capability"
done
for raw in raw --raw; do
  reject "Pi raw mode is not supported for agent 'claude'" --agent claude "$raw"
done
reject "serial role automation is not supported for agent 'claude'" roles serial --agent claude
PI_EN_INSIDE_SANDBOX=1 reject "must be run from the outer terminal" --agent claude

run 0 help
test_grep 'pi|codex|claude' "$fixture/out"
test_grep 'claude    Host-native Claude Code' "$fixture/out"
PIEN_AGENT=claude run 0 diagnostics
test_grep '^PIEN_AGENT=claude$' "$fixture/out"
test_grep '^agent_runtime=host-native$' "$fixture/out"
test_grep '^unsupported=runtime-selection,sandbox,shell,serial-roles,pi-raw-mode$' "$fixture/out"
[ ! -e "$PIEN_TEST_CAPTURE" ] || test_fail 'diagnostics launched Claude Code'

test_eq "$coord_head" "$(git -C "$coord" rev-parse HEAD)" 'unchanged coordination HEAD'
test_eq "$project_head" "$(git -C "$project" rev-parse HEAD)" 'unchanged project HEAD'
for repo in "$project" "$coord"; do
  test_eq '' "$(git -C "$repo" status --porcelain --untracked-files=all)" "unchanged $repo"
done
test_eq '' "$(ls -A "$HOME")" 'no persistent user settings'

mv "$project/nested/bin/claude" "$fixture/hidden-claude"
run 127 --agent claude
test_grep 'claude was not found on PATH; install and authenticate Claude Code' "$fixture/err"
[ ! -e "$PIEN_TEST_CAPTURE" ] || test_fail 'missing executable fell back to another agent'

printf 'ok - Claude Code routing, native guidance, and capability limits\n'
