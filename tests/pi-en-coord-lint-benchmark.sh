#!/usr/bin/env bash
# Time public lint entrypoints on the same deterministic, valid fixture.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
if [ "$#" -eq 0 ]; then
  set -- "$repo_root/scripts/pi-en-coord-lint"
fi
unset PI_EN_COORD_LIB PI_EN_COORD_LINT_ROOT_ISSUES \
  PI_EN_COORD_LINT_CACHE PI_EN_COORD_LINT_CACHE_DIR \
  PI_EN_COORD_LINT_CACHE_DEBUG PI_EN_COORD_LINT_VERSION_SALT
export LC_ALL=C

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
coord="$tmp/coord"
project="$tmp/project"
issues="$coord/repos/bench/issues/closed"
tests="$project/tests/items/issues"
mkdir -p "$issues" "$tests" "$coord/requirements" "$project/designs" "$project/scripts"
git init -q "$coord"
printf '%s\n' '---' 'repo_id: bench' 'status: active' '---' >"$coord/repos/bench/REPO.md"
for ((i=1; i<=540; i++)); do
  printf -v id 'BENCH-ISS-20260101-000%03d-001' "$i"
  if ((i<=362)); then
    printf '#!/usr/bin/env bash\nexit 0\n' >"$tests/$id.sh"
    chmod +x "$tests/$id.sh"
    test_fields='testable: yes'
  else
    test_fields=$'testable: no\ntestability_note: Benchmark fixture.'
  fi
  printf '%s\n' "id: $id" 'type: issue' 'status: closed' 'reviewed: true' 'verified: true' \
    "$test_fields" 'current: {}' 'events: []' 'messages: []' >"$issues/$id.yaml"
done
ln -s "$repo_root/scripts/pi-en-coord-generate-requirements-coverage" \
  "$project/scripts/pi-en-coord-generate-requirements-coverage"
{
  printf '# Benchmark design\n\n## Covers\n\n| Requirement | Coordination item |\n|---|---|\n'
  for ((i=1; i<=13; i++)); do
    printf -v id 'BENCH-FRQ-20260102-000%03d-001' "$i"
    printf '%s\n' "id: $id" 'type: functional-requirement' 'status: active' \
      'testable: no' 'testability_note: Benchmark fixture.' "requirement_key: FRQ-$i" \
      'requirement_class: functional' 'requirement_kind: detailed-behavior' \
      'domain: benchmark' 'body: |-' '  Benchmark requirement.' >"$coord/requirements/$id.yaml"
    printf '| FRQ-%d | %s |\n' "$i" "$id"
  done
} >"$project/designs/bench.md"
printf 'Fixture: 553 items (540 issues, 13 requirements), 362 executable tests, 1 design\n'
printf 'Node: '; node --version
TIMEFORMAT='%3R s real (%3U user, %3S sys)'
for lint in "$@"; do
  for ((run=1; run<=3; run++)); do
    printf 'Run %d: %s --coord-dir %s --project-root %s --repo-id bench\n' \
      "$run" "$lint" "$coord" "$project"
    time "$lint" --coord-dir "$coord" --project-root "$project" --repo-id bench
  done
done
