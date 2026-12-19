#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
unset PI_EN_COORD_LIB PI_EN_COORD_LINT_ROOT_ISSUES PI_EN_COORD_LINT_VENDORED_SCRIPTS \
  PI_EN_COORD_LINT_CACHE PI_EN_COORD_LINT_CACHE_DIR PI_EN_COORD_LINT_CACHE_DEBUG \
  PI_EN_COORD_LINT_VERSION_SALT

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
coord="$tmp/coord"
project="$tmp/project"
prefix="$tmp/active install"
active_scripts="$prefix/share/pi-en/scripts"
coverage=pi-en-coord-generate-requirements-coverage
library=pi-en-coord-lib.sh
installed=("$prefix/bin/pien" coord lint)

mkdir -p "$coord/notes" "$project"
git init -q "$coord"
printf '%s\n' 'id: FIX-NOTE-20260101-000000-001' 'type: note' 'status: active' \
  'testable: no' 'testability_note: Vendored scripts fixture.' \
  >"$coord/notes/FIX-NOTE-20260101-000000-001.yaml"
"$repo_root/scripts/pi-en-install-non-nix" --prefix "$prefix" >/dev/null

run_lint() {
  local target="$1" expected="$2" actual=0
  shift 2
  "$@" --coord-dir "$coord" --project-root "$target" --all-repos \
    >"$tmp/out" 2>"$tmp/err" || actual=$?
  if [[ "$actual" != "$expected" ]]; then
    printf 'expected lint exit %s, got %s (%s)\n' "$expected" "$actual" "$target" >&2
    cat "$tmp/out" "$tmp/err" >&2
    exit 1
  fi
}

assert_quiet() {
  if [[ $(<"$tmp/out") != 'pi-en-coord-lint: ok (1 item(s), 0 warning(s))' || -s "$tmp/err" ]]; then
    printf 'expected lint to pass without diagnostics\n' >&2
    cat "$tmp/out" "$tmp/err" >&2
    exit 1
  fi
}

assert_drift() {
  local level="$1" reference="$2" name
  shift 2
  for name in "$@"; do
    grep -Fx "pi-en-coord-lint: $level: vendored scripts/$name differs from active Pi-en scripts in $reference" \
      "$tmp/err" >/dev/null
  done
}

# Projects need not vendor any scripts. Matching files and files with no
# installed counterpart also pass a strict gate.
PI_EN_COORD_LINT_VENDORED_SCRIPTS=fail run_lint "$project" 0 "${installed[@]}"
assert_quiet
mkdir "$project/scripts"
cp "$active_scripts/$coverage" "$active_scripts/$library" "$project/scripts/"
printf 'project-only helper\n' >"$project/scripts/pi-en-coord-private"
PI_EN_COORD_LINT_VENDORED_SCRIPTS=fail run_lint "$project" 0 "${installed[@]}"
assert_quiet

# Byte drift includes sourced support files as well as executable commands.
# The project coverage generator must still take precedence over PATH.
mkdir "$project/designs"
export COVERAGE_MARKER="$tmp/project-coverage-ran"
printf '%s\n' '#!/usr/bin/env bash' ': >"$COVERAGE_MARKER"' >"$project/scripts/$coverage"
chmod +x "$project/scripts/$coverage"
chmod -x "$project/scripts/$library"
printf '\n# Local change.\n' >>"$project/scripts/$library"
run_lint "$project" 0 "${installed[@]}"
assert_drift WARN "$active_scripts" "$coverage" "$library"
grep -Fx 'pi-en-coord-lint: ok (1 item(s), 2 warning(s))' "$tmp/out" >/dev/null
[ -f "$COVERAGE_MARKER" ]

PI_EN_COORD_LINT_VENDORED_SCRIPTS=fail run_lint "$project" 1 "${installed[@]}"
assert_drift FAIL "$active_scripts" "$coverage" "$library"
grep -Fx 'pi-en-coord-lint: 2 failure(s), 0 warning(s), 1 item(s) checked' "$tmp/err" >/dev/null

# A named helper can still run when scripts/ can be searched but not listed.
(
  trap 'chmod u+r "$project/scripts"' EXIT
  chmod 311 "$project/scripts"
  if [[ -r "$project/scripts" ]]; then
    printf 'skipping non-listable scripts test: directory read cannot be denied\n' >&2
    exit 0
  fi
  rm "$COVERAGE_MARKER"
  PI_EN_COORD_LINT_VENDORED_SCRIPTS=fail run_lint "$project" 1 "${installed[@]}"
  assert_drift FAIL "$active_scripts" "$coverage" "$library"
  grep -Fx 'pi-en-coord-lint: 2 failure(s), 0 warning(s), 1 item(s) checked' "$tmp/err" >/dev/null
  [ -f "$COVERAGE_MARKER" ]
)

# Sparse files larger than Node's whole-file read limit need no bulk I/O:
# a size mismatch is conclusive, and equal lengths can differ in a later chunk.
large_project="$tmp/large-project"
large_helper=pi-en-coord-large-fixture
mkdir -p "$large_project/scripts"
cp "$active_scripts/$library" "$active_scripts/$large_helper"
truncate -s 2147483648 "$large_project/scripts/$large_helper"
run_lint "$large_project" 0 "${installed[@]}"
assert_drift WARN "$active_scripts" "$large_helper"
grep -Fx 'pi-en-coord-lint: ok (1 item(s), 1 warning(s))' "$tmp/out" >/dev/null
PI_EN_COORD_LINT_VENDORED_SCRIPTS=fail run_lint "$large_project" 1 "${installed[@]}"
assert_drift FAIL "$active_scripts" "$large_helper"
grep -Fx 'pi-en-coord-lint: 1 failure(s), 0 warning(s), 1 item(s) checked' "$tmp/err" >/dev/null

# Both files now start with zeros; put the only difference at byte 131072.
rm "$active_scripts/$large_helper"
truncate -s 2147483648 "$active_scripts/$large_helper"
printf x | dd of="$large_project/scripts/$large_helper" bs=65536 seek=2 conv=notrunc 2>/dev/null
PI_EN_COORD_LINT_VENDORED_SCRIPTS=fail run_lint "$large_project" 1 "${installed[@]}"
assert_drift FAIL "$active_scripts" "$large_helper"
grep -Fx 'pi-en-coord-lint: 1 failure(s), 0 warning(s), 1 item(s) checked' "$tmp/err" >/dev/null

# A source checkout is also a reference when that's what runs lint.
run_lint "$project" 0 "$repo_root/scripts/pi-en-coord-lint"
assert_drift WARN "$repo_root/scripts" "$coverage" "$library"

# Running with the same script directory (including an alias) isn't drift.
mkdir "$tmp/alias"
ln -s "$active_scripts" "$tmp/alias/scripts"
PI_EN_COORD_LINT_VENDORED_SCRIPTS=fail run_lint "$tmp/alias" 0 "${installed[@]}"
assert_quiet

# A standalone lint without the Pi-en bundle has no known active install.
# Even with same-named scripts nearby or an installed wrapper on PATH, skip it.
standalone="$tmp/standalone/scripts"
mkdir -p "$standalone"
cp "$active_scripts/"{pi-en-coord-lint,pi-en-coord-lint-scan.cjs,"$coverage","$library"} "$standalone/"
PATH="$prefix/bin:$PATH" PI_EN_COORD_LINT_VENDORED_SCRIPTS=fail \
  run_lint "$project" 0 "$standalone/pi-en-coord-lint"
assert_quiet

printf 'vendored coordination scripts lint tests passed\n'
