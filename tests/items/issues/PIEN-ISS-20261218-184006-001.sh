#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
export PATH="$repo_root/scripts:$PATH" LC_ALL=C
unset PI_EN_COORD_LIB PI_EN_COORD_DIR PI_EN_COORD_REPO_ID PI_EN_COORD_PROJECT_ROOT \
  PI_EN_COORD_LINT_ROOT_ISSUES PI_EN_COORD_LINT_CACHE PI_EN_COORD_LINT_CACHE_DIR \
  PI_EN_COORD_LINT_CACHE_DEBUG PI_EN_COORD_LINT_VERSION_SALT PI_EN_COORD_LINT_VENDORED_SCRIPTS

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
coord="$tmp/coord"
project="$tmp/project"
selected=FIX-ISS-20260101-000000-001
sibling=FIX-ISS-20260101-000000-002
req=FIX-FRQ-20260101-000000-001

good_fixture() {
  mkdir -p "$coord"/{issues/open,notes,todos,requirements,repos/alpha/issues/closed,repos/beta/issues/open} \
    "$project"/{tests/items/issues,designs,scripts}
  git init -q "$coord"
  printf 'repo_id: alpha\n' >"$project/.pi-en-coordination.yaml"
  printf '%s\n' '---' "repo_id: 'alpha'" 'aliases:' '  - old-alpha' '---' 'status: retired' >"$coord/repos/alpha/REPO.md"
  printf '%s\n' '---' 'repo_id: beta' 'status: active' '---' >"$coord/repos/beta/REPO.md"
  printf '%s\n' "id: $selected" 'type: Issues' 'status: closed' 'reviewed: "TrUe"' 'verified: 1' \
    'testable: Yes' 'current: {}' 'events: []' 'messages: []' >"$coord/repos/alpha/issues/closed/$selected.yaml"
  printf '%s\n' "id: $sibling" 'type: issue' 'status: open' 'testable: yes' \
    'current: {}' 'events: []' 'messages: []' >"$coord/repos/beta/issues/open/$sibling.yml"
  cat >"$coord/issues/open/old-issue.yml" <<'YAML'
---
id: 'old-issue'
type: "issue"
status: 'claimed'
testable: 'FALSE'
testability_note: 'Doesn''t contain a test.'
current: {}
events: []
---
messages: []
status: done
YAML
  cat >"$coord/todos/old-todo.yml" <<'YAML'
id: "legacy-todo"
type: todos
status: open
testable: no
testability_note: 'null'
body: |-
  Legacy TODO.
YAML
  printf '%s\n' "id: $req" 'type: functional_reqs' 'status: active' 'testable: no' \
    'testability_note: Imported from REQUIREMENTS.md.' 'source_refs:' '  - "REQUIREMENTS.md#one"' \
    'requirement_key: FRQ-001' 'requirement_class: functional' 'requirement_kind: detailed-behavior' \
    'domain: fixture' 'body: |-' '  Fixture requirement.' \
    'related_behaviors: [' "  'FIX-BHV-20260101-000000-001', # local" \
    '  FIX-BHV-20260101-000000-002' ']' >"$coord/requirements/$req.yaml"
  cat >"$coord/notes/stem-linked.yml" <<'YAML'
id: old-note-id
type: note
status: active
testable: no
testability_note: Review only.
YAML
  # MD and symlink items aren't part of the scan; symlink test evidence is
  # allowed at the expected path, but isn't inventoried as a regular script.
  printf 'not an item\n' >"$coord/notes/ignored.md"
  ln -s ignored.md "$coord/notes/symlink.yaml"
  touch "$project/evidence"
  chmod +x "$project/evidence"
  ln -s ../../../../project/evidence "$project/tests/items/issues/$selected.sh"
  mkdir "$project/tests/items/notes"
  touch "$project/tests/items/notes/stem-linked.sh"
  cat >"$project/designs/fixture.md" <<EOF_DESIGN
# Fixture

## Covers

| Requirement | Coordination item |
|-------------|-------------------|
| FRQ-001 | $req |
EOF_DESIGN
}

bad_fixture() {
  local missing=FIX-ISS-20260101-000000-003 broken=FIX-ISS-20260101-000000-004
  touch "$coord/WORKSPACE.md"
  mkdir -p "$coord/workspace" "$coord/projects" "$coord/repos/Bad" \
    "$coord/repos/no-manifest/issues/done" "$coord/repos/retired/issues/done" \
    "$project/tests/items/issues/open"
  printf '%s\n' '---' 'repo_id: Wrong' 'status: typo' '---' >"$coord/repos/retired/REPO.md"
  cat >"$coord/repos/retired/issues/done/mismatch.yaml" <<'YAML'
id: legacy-mismatch
type: issue
status: open # literal scalar comment
testable: constructor
issue_type: bug
related_behaviors:
  invalid: mapping
YAML
  cp "$coord/repos/retired/issues/done/mismatch.yaml" "$coord/repos/no-manifest/issues/done/mismatch.yml"
  sed -i 's/^reviewed:.*/reviewed: no/; s/^verified:.*/verified: null/' "$coord/repos/alpha/issues/closed/$selected.yaml"
  cp "$coord/repos/alpha/issues/closed/$selected.yaml" "$coord/repos/alpha/issues/closed/duplicate-id.yaml"
  printf '%s\n' "id: $missing" 'type: issue' 'status: claimed' 'testable: yes' 'current: {}' \
    'events: []' 'messages: []' >"$coord/repos/alpha/issues/closed/$missing.yaml"
  sed "s/$missing/$broken/" "$coord/repos/alpha/issues/closed/$missing.yaml" >"$coord/repos/alpha/issues/closed/$broken.yaml"
  touch "$project/tests/items/issues/$broken.sh" "$project/tests/items/issues/orphan.sh" \
    "$project/tests/items/issues/open/$missing.sh"
  # The inactive key is not a duplicate; an open key still is (even though
  # design coverage only checks status: active).
  sed 's/^id:.*/id: legacy-closed/; s/^status:.*/status: superseded/' \
    "$coord/requirements/$req.yaml" >"$coord/requirements/legacy-closed.yml"
  sed 's/^id:.*/id: legacy-open/; s/^status:.*/status: open/; /^domain:/d; /^source_refs:/,+1d' \
    "$coord/requirements/$req.yaml" >"$coord/requirements/legacy-open.yml"
  printf 'current: {}\nmessages: []\n' >>"$coord/requirements/legacy-open.yml"
  printf 'events: []\n' >>"$coord/todos/old-todo.yml"
  printf '%s\n' "id: $req" 'type: note' 'status: active' 'testable: no' 'testability_note: ~' \
    'related_behaviors: [FIX-BHV-20260101-000000-003, ]' >"$coord/notes/new-shape.yaml"
  sed 's/^id:.*/id: old-note-distinct-id/' "$coord/notes/stem-linked.yml" \
    >"$coord/notes/stem-linked.yaml"
  sed -i "s/$req/FIX-FRQ-20260101-000000-999/" "$project/designs/fixture.md"
}

run() {
  local name="$1" code=0
  shift
  (cd "$project" && "$lint" --coord-dir "$coord" --project-root . "$@") >"$tmp/out" 2>"$tmp/err" || code=$?
  printf '[%s] exit=%s\nstdout:\n' "$name" "$code"
  sed -e "s@$tmp@<fixture>@g" -e 's/ $/<SP>/' "$tmp/out"
  printf 'stderr:\n'
  sed -e "s@$tmp@<fixture>@g" -e 's/ $/<SP>/' \
    -e '/^pi-en-coord-lint: WARN: vendored scripts\//s@ in /.*$@ in <active scripts>@' "$tmp/err"
}

transcript() (
  lint="$1"
  rm -rf "$coord" "$project"
  good_fixture
  run inferred
  run repo-alias --repo-id old-alpha --warn-legacy-ids
  run strict --require-done-or-closed
  PI_EN_COORD_LINT_ROOT_ISSUES=fail run migration-fail
  run all-repos --all-repos
  touch "$project/tests/items/issues/$sibling.sh"
  run all-repos-with-sibling-test --all-repos
  run all-repos-selected --all-repos --repo-id alpha
  run explicit-sibling --repo-id beta
  rm "$project/tests/items/issues/$sibling.sh" "$project/.pi-en-coordination.yaml"
  run no-selection
  printf 'repo_id: alpha\n' >"$project/.pi-en-coordination.yaml"
  # A project helper takes precedence over the real helper found on PATH.
  cat >"$project/scripts/pi-en-coord-generate-requirements-coverage" <<'SH'
#!/usr/bin/env bash
printf 'project coverage override for %s\n' "$5" >&2
exit 1
SH
  chmod +x "$project/scripts/pi-en-coord-generate-requirements-coverage"
  run project-coverage-override
  rm "$project/scripts/pi-en-coord-generate-requirements-coverage"
  bad_fixture
  run invalid-items-and-stale-coverage --warn-legacy-ids
)

locale_fixture() (
  lint="$1"
  export LC_ALL="$2"
  rm -rf "$coord" "$project"
  mkdir -p "$coord/requirements" "$project"
  git init -q "$coord"
  local spaced
  spaced="$(printf 'RQ-001\343\200\200')"
  local i
  for i in 1 2; do
    printf '%s\n' "id: legacy-$i" 'type: functional-requirement' 'status: active' \
      'testable: no' 'testability_note: Fixture.' 'requirement_class: functional' \
      'requirement_kind: fixture' 'domain: fixture' 'body: |-' '  Fixture.' \
      >"$coord/requirements/$i.yaml"
  done
  printf 'requirement_key: RQ-001\n' >>"$coord/requirements/1.yaml"
  printf 'requirement_key: %s\n' "$spaced" >>"$coord/requirements/2.yaml"
  run duplicate-with-ideographic-space
  sed -i '/^requirement_key:/d; /^testability_note:/d' "$coord/requirements/2.yaml"
  printf "requirement_key: RQ-002\ntestability_note: '\343\200\200'\n" >>"$coord/requirements/2.yaml"
  run quoted-blank-note

  # Each structural validator gets an independent requirement fixture.
  rm "$coord/requirements/"{1,2}.yaml
  local file="$coord/requirements/one.yaml" space=$'\343\200\200' behavior=FIX-BHV-20260101-000000-001
  # Keep the header separately so the scan only sees one item.
  printf '%s\n' 'id: legacy-one' 'type: functional-requirement' 'status: active' \
    'testable: no' 'testability_note: Fixture.' 'requirement_class: functional' \
    'requirement_kind: fixture' 'domain: fixture' 'requirement_key: RQ-001' >"$tmp/header"
  cp "$tmp/header" "$file"
  printf 'body: |-\n  %s\n' "$space" >>"$file"
  run whitespace-only-body
  cp "$tmp/header" "$file"
  printf 'body: |-\n%sother: Example\n' "$space" >>"$file"
  run body-followed-by-other-key
  cp "$tmp/header" "$file"
  printf 'body: |-\n  Fixture.\nsource_refs:\n  - %s\n' "$space" >>"$file"
  run whitespace-only-source-ref
  cp "$tmp/header" "$file"
  printf 'body: |-\n  Fixture.\nrelated_behaviors: [%s%s]\n' "$behavior" "$space" >>"$file"
  run flow-ref-with-space
  cp "$tmp/header" "$file"
  printf 'body: |-\n  Fixture.\nrelated_behaviors:%s[%s]\n' "$space" "$behavior" >>"$file"
  run flow-header-with-space
  cp "$tmp/header" "$file"
  printf 'body: |-\n  Imported%sfrom example.\n' "$space" >>"$file"
  run import-marker-with-space
  cp "$tmp/header" "$file"
  printf 'body:%s|-\n%sFixture.\nsource_refs:%s\n%s-%sexample\n' \
    "$space" "$space" "$space" "$space" "$space" >>"$file"
  printf 'related_behaviors:%s\n%s-%s%s%s# comment\n' \
    "$space" "$space" "$space" "$behavior" "$space" >>"$file"
  run structural-whitespace-and-block-comment
  cp "$tmp/header" "$file"
  printf 'body: |-\n  Fixture.\nrelated_behaviors:\n  - %s%s# comment\n' "$behavior" "$space" >>"$file"
  run block-comment-with-space
  cp "$tmp/header" "$file"
  printf 'body: |-\n  Fixture.\nrelated_behaviors:%s[\n%s%s, # comment\n%s]\n' \
    "$space" "$space" "$behavior" "$space" >>"$file"
  run empty-flow-entry
  cp "$tmp/header" "$file"
  printf 'body: |-\n  Fixture.\nrelated_behaviors: [%sbad%sref%s]\n' "$space" "$space" "$space" >>"$file"
  run invalid-ref-preserves-inner-space
  cp "$tmp/header" "$file"
  printf 'body: |-\n  Fixture.\nrelated_behaviors:\n%s\n  - %s\n' "$space" "$behavior" >>"$file"
  run block-non-entry-with-space
)

byte_tool_fixture() (
  # Make just one tool byte-oriented, as with the reported BusyBox applets,
  # without requiring BusyBox to run the test.
  local tool="$1" shim="$tmp/byte-$1"
  shift
  COORD_LINT_TEST_HOST_TOOL="$(command -v "$tool")"
  export COORD_LINT_TEST_HOST_TOOL
  mkdir -p "$shim"
  cat >"$shim/$tool" <<'SH'
#!/usr/bin/env bash
LC_ALL=C exec "$COORD_LINT_TEST_HOST_TOOL" "$@"
SH
  chmod +x "$shim/$tool"
  PATH="$shim:$PATH" "$@"
)

flow_fixture() (
  lint="$1"
  export LC_ALL="$2"
  rm -rf "$coord" "$project"
  mkdir -p "$coord/notes" "$project"
  git init -q "$coord"
  printf '%s\n' 'id: legacy-flow' 'type: note' 'status: active' 'testable: no' \
    'testability_note: Fixture.' >"$coord/notes/flow.yaml"
  printf 'related_behaviors: [FIX-BHV-20260101-000000-001,\343\200\200, wrong]\n' >>"$coord/notes/flow.yaml"
  run bash-empty-flow-entry --all-repos
)

byte_fixture() (
  lint="$1"
  export LC_ALL="${2:-C}"
  rm -rf "$coord" "$project"
  mkdir -p "$coord/notes" "$project/tests/items/notes"
  git init -q "$coord"
  local unicode_id=$'legacy-\xef\xbf\xbd' orphan_id=$'legacy-\xff' raw_stem=$'stem-\xfe' raw_id=legacy-other
  # In C, also check an ID containing an invalid UTF-8 byte in the YAML.
  # In UTF-8 locales, keep the YAML valid to isolate filename handling.
  [ "$LC_ALL" != C ] || raw_id=$'legacy-\xfd'
  printf '%s\n' "id: $unicode_id" 'type: note' 'status: active' 'testable: yes' >"$coord/notes/valid.yaml"
  printf '%s\n' "id: $raw_id" 'type: note' 'status: active' 'testable: yes' >"$coord/notes/raw.yaml"
  printf '%s\n' 'id: legacy-by-stem' 'type: note' 'status: active' 'testable: no' \
    'testability_note: Fixture.' >"$coord/notes/$raw_stem.yaml"
  touch "$project/tests/items/notes/"{"$unicode_id","$raw_id","$raw_stem"}.sh
  chmod +x "$project/tests/items/notes/"{"$unicode_id","$raw_id"}.sh
  run byte-exact-id-and-stem
  touch "$project/tests/items/notes/$orphan_id.sh"
  chmod +x "$project/tests/items/notes/$orphan_id.sh"
  run raw-byte-orphan
)

case_fixture() (
  lint="$1"
  export LC_ALL="$2"
  rm -rf "$coord" "$project"
  mkdir -p "$coord/requirements" "$project"
  git init -q "$coord"
  local file="$coord/requirements/one.yaml"
  printf '%s\n' 'id: legacy-one' 'type: functional-requirement' 'status: active' \
    'testable: no' 'testability_note: Fixture.' 'requirement_class: functional' \
    'requirement_kind: fixture' 'domain: fixture' 'requirement_key: RQ-001' 'body: |-' >"$tmp/header"
  cp "$tmp/header" "$file"
  printf '  \304\261mported from example.\n' >>"$file"
  run dotless-import --all-repos
  printf 'source_refs:\n  - example\n' >>"$file"
  run dotless-import-with-reference --all-repos
  cp "$tmp/header" "$file"
  printf '  imported from example.\n' >>"$file"
  run ascii-import --all-repos

  rm "$file"
  mkdir "$coord/notes"
  printf '%s\n' 'id: legacy-type' 'type: ISSUE' 'status: done' 'testable: no' \
    'testability_note: Fixture.' >"$coord/notes/legacy.yaml"
  run uppercase-issue-type --all-repos
)

collated_items_fixture() (
  lint="$1"
  export LC_ALL="$2"
  rm -rf "$coord" "$project"
  mkdir -p "$coord"/{notes,requirements} "$project"
  git init -q "$coord"
  local key=$'CAF\303\211' repo=$'caf\303\251'
  printf '%s\n' "id: $key-NOTE-20260101-000000-001" 'type: note' 'status: active' \
    'testable: no' 'testability_note: Fixture.' >"$coord/notes/legacy.yaml"
  printf '%s\n' 'id: legacy-one' 'type: functional-requirement' 'status: active' \
    'testable: no' 'testability_note: Fixture.' 'requirement_class: functional' \
    'requirement_kind: fixture' 'domain: fixture' "requirement_key: $key-FRQ-20260101-000000-001" \
    'body: |-' '  Fixture.' "related_behaviors: [$key-BHV-20260101-000000-001]" \
    >"$coord/requirements/one.yaml"
  cp "$coord/requirements/one.yaml" "$coord/requirements/two.yaml"
  sed -i 's/^id:.*/id: legacy-two/' "$coord/requirements/two.yaml"
  run collated-ids-and-refs --all-repos --warn-legacy-ids

  rm -r "$coord"/{notes,requirements}
  mkdir -p "$coord/notes" "$project/tests/items/${repo}s"
  printf '%s\n' 'id: LEGACY-CAF-20260101-000000-001' "type: $repo" 'status: active' \
    'testable: yes' >"$coord/notes/LEGACY-CAF-20260101-000000-001.yaml"
  touch "$project/tests/items/${repo}s/LEGACY-CAF-20260101-000000-001.sh"
  chmod +x "$project/tests/items/${repo}s/LEGACY-CAF-20260101-000000-001.sh"
  run collated-custom-type --all-repos
)

collated_repo_fixture() (
  lint="$1"
  export LC_ALL="$2"
  rm -rf "$coord" "$project"
  local repo=$'caf\303\251' item=FIX-ISS-20260101-000000-001
  mkdir -p "$coord/repos/$repo/issues/done" "$project/tests/items/issues"
  git init -q "$coord"
  printf '%s\n' '---' "repo_id: $repo" 'status: active' '---' >"$coord/repos/$repo/REPO.md"
  printf '%s\n' "id: $item" 'type: issue' 'status: done' 'testable: yes' \
    'current: {}' 'events: []' 'messages: []' >"$coord/repos/$repo/issues/done/$item.yaml"
  run collated-repo-unselected --all-repos
  run collated-repo-missing-test --repo-id "$repo"
  touch "$project/tests/items/issues/$item.sh"
  chmod +x "$project/tests/items/issues/$item.sh"
  run collated-repo-selected --repo-id "$repo"
)

fixture="${2:-$repo_root/scripts/pi-en-coord-lint}"
# Compare directly with the old linter by passing --transcript /absolute/lint/path.
# Emit the extra fixtures separately: one contains literal non-UTF-8 bytes,
# and a usable UTF-8 locale is not always available.
case "${1:-}" in
  --transcript) transcript "$fixture"; exit ;;
  --byte-transcript) byte_fixture "$fixture" "${3:-C}"; exit ;;
  --locale-transcript) locale_fixture "$fixture" "${3:-C.utf8}"; exit ;;
  --mixed-tools-transcript) byte_tool_fixture awk locale_fixture "$fixture" "${3:-C.utf8}"; exit ;;
  --case-transcript) case_fixture "$fixture" "${3:-C.utf8}"; exit ;;
  --flow-transcript) flow_fixture "$fixture" "${3:-C.utf8}"; exit ;;
  --repo-collation-transcript) collated_repo_fixture "$fixture" "${3:-en_US.UTF-8}"; exit ;;
  --collation-transcript)
    collated_items_fixture "$fixture" "${3:-en_US.UTF-8}"
    collated_repo_fixture "$fixture" "${3:-en_US.UTF-8}"
    exit ;;
esac
transcript "$fixture" >"$tmp/actual"
diff -u "$repo_root/tests/fixtures/coord-lint-parity.txt" "$tmp/actual"

byte_fixture "$fixture" >"$tmp/actual"
{
  printf '%s\n' '[byte-exact-id-and-stem] exit=0' stdout: \
    'pi-en-coord-lint: ok (3 item(s), 0 warning(s))' stderr: \
    '[raw-byte-orphan] exit=1' stdout: stderr:
  printf 'pi-en-coord-lint: FAIL: <fixture>/project/tests/items/notes/legacy-\377.sh does not match any coordination item id\n'
  printf '%s\n' 'pi-en-coord-lint: 1 failure(s), 0 warning(s), 3 item(s) checked'
} >"$tmp/expected-bytes"
diff -u "$tmp/expected-bytes" "$tmp/actual"

utf8_locale=''
for candidate in "${COORD_LINT_TEST_UTF8_LOCALE:-}" C.utf8 C.UTF-8 en_US.UTF-8; do
  [ -n "$candidate" ] || continue
  if printf '\343\200\200\n' | LC_ALL="$candidate" grep -xq '[[:space:]]' &&
     [ "$(printf '\343\200\200\n' | LC_ALL="$candidate" sed 's/^[[:space:]]*$/space/')" = space ]; then
    utf8_locale="$candidate"
    break
  fi
done
locale_fixture "$fixture" C >"$tmp/actual"
diff -u "$repo_root/tests/fixtures/coord-lint-locale-c.txt" "$tmp/actual"
if [ -n "$utf8_locale" ]; then
  byte_fixture "$fixture" "$utf8_locale" >"$tmp/actual"
  diff -u "$tmp/expected-bytes" "$tmp/actual"
  locale_golden=coord-lint-locale-mixed-tools.txt
  if [ "$(printf '\343\200\200\n' | LC_ALL="$utf8_locale" awk '/^[[:space:]]+$/ { print "space" }')" = space ]; then
    locale_golden=coord-lint-locale-utf8.txt
  fi
  locale_fixture "$fixture" "$utf8_locale" >"$tmp/actual"
  diff -u "$repo_root/tests/fixtures/$locale_golden" "$tmp/actual"
  byte_tool_fixture awk locale_fixture "$fixture" "$utf8_locale" >"$tmp/actual"
  diff -u "$repo_root/tests/fixtures/coord-lint-locale-mixed-tools.txt" "$tmp/actual"
else
  printf 'SKIP: no UTF-8 locale where grep and sed see U+3000 as POSIX whitespace\n' >&2
fi

case_fixture "$fixture" C >"$tmp/actual"
diff -u "$repo_root/tests/fixtures/coord-lint-case-c.txt" "$tmp/actual"
case_locale=''
for candidate in "$utf8_locale" C.utf8 C.UTF-8 en_US.UTF-8; do
  [ -n "$candidate" ] || continue
  if [ "$(printf '\304\261mported\nimported\n' | LC_ALL="$candidate" grep -ic '^Imported$')" -eq 2 ]; then
    case_locale="$candidate"
    break
  fi
done
if [ -n "$case_locale" ]; then
  case_fixture "$fixture" "$case_locale" >"$tmp/actual"
  diff -u "$repo_root/tests/fixtures/coord-lint-case-utf8.txt" "$tmp/actual"
else
  printf 'SKIP: no UTF-8 test locale folds both lowercase i variants to I\n' >&2
fi

if [ "$(printf '\304\261mported\nimported\n' | LC_ALL=tr_TR.UTF-8 grep -ic '^Imported$')" -eq 1 ] &&
   printf '\304\261mported\n' | LC_ALL=tr_TR.UTF-8 grep -iq '^Imported$'; then
  case_fixture "$fixture" tr_TR.UTF-8 >"$tmp/actual"
  diff -u "$repo_root/tests/fixtures/coord-lint-case-tr.txt" "$tmp/actual"
else
  printf 'SKIP: Turkish UTF-8 test locale unavailable\n' >&2
fi

collation_locale="${COORD_LINT_TEST_COLLATION_LOCALE:-en_US.UTF-8}"
# This transcript covers both grep's ID ranges and sed's custom type paths.
accented=$'caf\303\251'
if printf 'CAF\303\211\n' | LC_ALL="$collation_locale" grep -Eq '^[A-Z]+$' &&
   [ "$(printf '%s\n' "$accented" | LC_ALL="$collation_locale" sed -E 's/[^a-z0-9._-]+/-/g')" = "$accented" ]; then
  collated_items_fixture "$fixture" "$collation_locale" >"$tmp/actual"
  diff -u "$repo_root/tests/fixtures/coord-lint-collation-en-us.txt" "$tmp/actual"
else
  printf 'SKIP: grep or sed in %s lacks the expected accented POSIX ranges\n' "$collation_locale" >&2
fi

repo_locale=''
if (export LC_ALL="$collation_locale"; [[ "$accented" =~ ^[a-z][a-z0-9._-]*[a-z0-9]$ ]]); then
  repo_locale="$collation_locale"
else
  printf 'SKIP: Bash in %s does not support accented repo IDs\n' "$collation_locale" >&2
fi
flow_locale=''
for candidate in "${COORD_LINT_TEST_UTF8_LOCALE:-}" C.utf8 C.UTF-8 en_US.UTF-8; do
  [ -n "$candidate" ] || continue
  if (export LC_ALL="$candidate"; [[ $'\343\200\200' =~ ^[[:space:]]$ ]]); then
    flow_locale="$candidate"
    break
  fi
done
if [ -z "$flow_locale" ]; then
  printf 'SKIP: no UTF-8 test locale where Bash sees U+3000 as POSIX whitespace\n' >&2
fi

check_bash_predicates() {
  if [ -n "$repo_locale" ]; then
    byte_tool_fixture grep collated_repo_fixture "$1" "$repo_locale" >"$tmp/actual"
    diff -u "$repo_root/tests/fixtures/coord-lint-repo-collation-en-us.txt" "$tmp/actual"
  fi
  if [ -n "$flow_locale" ]; then
    byte_tool_fixture sed flow_fixture "$1" "$flow_locale" >"$tmp/actual"
    diff -u "$repo_root/tests/fixtures/coord-lint-flow-mixed-tools.txt" "$tmp/actual"
  fi
}
check_bash_predicates "$fixture"

# Install with a host PATH containing the install/coordination tools, but no
# Node. Invoke the installed copy from a project outside the source checkout.
mkdir "$tmp/no-node"
for tool in bash git env realpath sed grep awk find sort mkdir cp rm chmod ln dirname basename \
  mktemp tar date cut tr head tail wc diff cat touch mv rmdir; do
  ln -s "$(command -v "$tool")" "$tmp/no-node/$tool"
done
prefix="$tmp/install"
PATH="$tmp/no-node" "$repo_root/scripts/pi-en-install-non-nix" --check-deps --prefix "$prefix" >/dev/null
rm -rf "$coord" "$project"
good_fixture
cd "$project"
code=0
PATH="$tmp/no-node" "$prefix/bin/pi-en-coord-lint" --coord-dir "$coord" --project-root . >"$tmp/out" 2>"$tmp/err" || code=$?
[ "$code" -eq 127 ]
[ ! -s "$tmp/out" ]
grep -Fxq 'pi-en-coord-lint: Node.js is required; install Node.js and ensure node is on PATH.' "$tmp/err"
PATH="$tmp/no-node" "$prefix/bin/pi-en-coord-lint" --help >/dev/null
PATH="$prefix/bin:$PATH" "$prefix/bin/pien" coord lint --coord-dir "$coord" --project-root . >"$tmp/out" 2>"$tmp/err"
grep -Fxq 'pi-en-coord-lint: ok (6 item(s), 1 warning(s))' "$tmp/out"
grep -Fxq 'pi-en-coord-lint: WARN: issues/open/old-issue.yml uses root issues/ during repo-scope migration' "$tmp/err"
cd "$repo_root"
if [ -n "$utf8_locale" ]; then
  byte_tool_fixture awk locale_fixture "$prefix/bin/pi-en-coord-lint" "$utf8_locale" >"$tmp/actual"
  diff -u "$repo_root/tests/fixtures/coord-lint-locale-mixed-tools.txt" "$tmp/actual"
fi
check_bash_predicates "$prefix/bin/pi-en-coord-lint"
printf 'coordination lint parity and non-Nix installation passed\n'
