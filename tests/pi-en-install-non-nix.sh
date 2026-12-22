#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
workdir="$(mktemp -d)"
cleanup() {
  rm -rf "$workdir"
}
trap cleanup EXIT

assert_file() {
  local path="$1"
  [ -f "$path" ] || { echo "missing expected file: $path" >&2; exit 1; }
}

assert_adapter_installed() {
  local prefix="$1" adapter="$2" path
  for path in "$prefix/bin/$adapter" "$prefix/share/pi-en/scripts/$adapter"; do
    assert_file "$path"
    [ -x "$path" ] || { echo "adapter path is not executable: $path" >&2; exit 1; }
    grep -Fxq "$path" "$prefix/share/pi-en/install-manifest"
  done
}

assert_adapter_removed() {
  local prefix="$1" adapter="$2" path manifest="$1/share/pi-en/install-manifest"
  for path in "$prefix/bin/$adapter" "$prefix/share/pi-en/scripts/$adapter"; do
    if [ -e "$path" ] || [ -L "$path" ] || { [ -f "$manifest" ] && grep -Fxq "$path" "$manifest"; }; then
      echo "stale adapter path survived: $path" >&2
      exit 1
    fi
  done
}

# Local payload installs must work without remote bootstrap options or network.
local_prefix="$workdir/local-prefix"
mkdir -p "$local_prefix/bin"
stale_commands=(
  pi-start
  pi-bwrap
  bootstrap-coordination
  agent-coord-repo
  agent-coord-generate-requirements-coverage
  pi-serial-roles
  install-non-nix
)
for stale_command in "${stale_commands[@]}"; do
  printf 'stale legacy wrapper\n' > "$local_prefix/bin/$stale_command"
done
"$repo_root/scripts/pi-en-install-non-nix" --prefix "$local_prefix"
assert_file "$local_prefix/bin/pien"
"$local_prefix/bin/pien" help >/dev/null
"$local_prefix/bin/pien" completion bash | grep -q 'complete -F _pien pien'
assert_file "$local_prefix/bin/pi-en"
assert_file "$local_prefix/bin/pi-en-bwrap"
assert_file "$local_prefix/bin/pi-en-serial-roles"
assert_file "$local_prefix/bin/pi-en-serial-orchestrate"
assert_file "$local_prefix/bin/pi-en-install-non-nix"
assert_file "$local_prefix/bin/pi-en-update"
"$local_prefix/bin/pi-en-update" --help | grep -q 'pi-en-update - update a non-Nix Pi-en installation'
"$local_prefix/bin/pi-en-update" --help | grep -q -- '--artifact-url URL'
PI_EN_INSIDE_SANDBOX=0 "$local_prefix/bin/pien" update --help | grep -q 'pi-en-update - update a non-Nix Pi-en installation'
PI_EN_INSIDE_SANDBOX=0 "$local_prefix/bin/pien" update --help | grep -q -- '--url URL'
assert_file "$local_prefix/bin/pi-en-coord-repo"
assert_file "$local_prefix/share/pi-en/install-manifest"
for skill in agent-coordination pi-en-flake-integration issue-decomposition; do
  assert_file "$local_prefix/share/pi-en/pi-skill-templates/$skill/SKILL.md"
  assert_file "$local_prefix/share/pi-en/role-manager/skills/$skill/SKILL.md"
  grep -qx "name: $skill" "$local_prefix/share/pi-en/pi-skill-templates/$skill/SKILL.md"
done
[ ! -L "$local_prefix/share/pi-en/role-manager/skills" ] || {
  echo 'installed skills must be self-contained, not a sibling symlink' >&2
  exit 1
}
assert_file "$local_prefix/share/bash-completion/completions/pien"
grep -qx "$local_prefix/share/bash-completion/completions/pien" "$local_prefix/share/pi-en/install-manifest"
grep -qx "$local_prefix/bin/pi-en-update" "$local_prefix/share/pi-en/install-manifest"
for stale_command in "${stale_commands[@]}"; do
  [ ! -e "$local_prefix/bin/$stale_command" ] || {
    echo "stale $stale_command wrapper survived reinstall" >&2
    exit 1
  }
done
[ ! -f "$local_prefix/share/pi-en/install-origin" ] || {
  echo "local install unexpectedly wrote remote origin metadata" >&2
  exit 1
}

assert_adapter_installed "$local_prefix" pi-en-claude
(
  cd "$workdir"
  mkdir -p stub-bin
  printf '%s\n' '#!/usr/bin/env bash' '[ "$#" = 1 ] && [ "$1" = "Inspect installation" ]' > stub-bin/claude
  chmod +x stub-bin/claude
  export PATH="$workdir/stub-bin:$PATH"
  unset PI_EN_INSIDE_SANDBOX PI_EN_COORD_DIR PI_EN_COORD_ROLE
  "$local_prefix/bin/pien" --agent claude -- 'Inspect installation'
  "$local_prefix/bin/pi-en-claude" 'Inspect installation'
)

# Build an archive-style payload and run a detached installer copy so no local
# payload can be discovered beside the script.
archive_root="$workdir/archive-root/pi-en-main"
mkdir -p "$archive_root"
cp -R "$repo_root/scripts" "$archive_root/scripts"
cp -R "$repo_root/role-manager" "$archive_root/role-manager"
cp -R "$repo_root/pi-skill-templates" "$archive_root/pi-skill-templates"
archive="$workdir/pi-en-main.tar.gz"
tar -czf "$archive" -C "$workdir/archive-root" pi-en-main

"$local_prefix/bin/pi-en-update" --artifact-url "file://$archive" >/dev/null
assert_file "$local_prefix/share/pi-en/install-origin"
grep -qx 'source=archive' "$local_prefix/share/pi-en/install-origin"
grep -qx "artifact_url=file://$archive" "$local_prefix/share/pi-en/install-origin"

assert_adapter_installed "$local_prefix" pi-en-codex
assert_adapter_installed "$local_prefix" pi-en-claude

# Model a payload with Codex but without Claude Code.
rm "$archive_root/scripts/pi-en-claude"
pre_claude_archive="$workdir/pi-en-pre-claude.tar.gz"
tar -czf "$pre_claude_archive" -C "$workdir/archive-root" pi-en-main
PI_EN_INSIDE_SANDBOX=0 "$local_prefix/bin/pien" update --artifact-url "file://$pre_claude_archive"
assert_adapter_removed "$local_prefix" pi-en-claude
assert_adapter_installed "$local_prefix" pi-en-codex

# Model the pre-Claude installer as well as its payload, without requiring Git
# history. Its installed updater uses that installer for the first upgrade.
legacy_root="$workdir/legacy-source"
legacy_prefix="$workdir/legacy-prefix"
mkdir -p "$legacy_root"
tar -xzf "$pre_claude_archive" -C "$legacy_root" --strip-components=1
awk '
  /^for name in pi-en-codex pi-en-claude; do$/ {
    sub(/ pi-en-claude/, "")
    matched++
  }
  { print }
  END { if (matched != 1) exit 1 }
' "$repo_root/scripts/pi-en-install-non-nix" > "$workdir/legacy-installer"
mv "$workdir/legacy-installer" "$legacy_root/scripts/pi-en-install-non-nix"
bash "$legacy_root/scripts/pi-en-install-non-nix" --prefix "$legacy_prefix"
assert_adapter_removed "$legacy_prefix" pi-en-claude
assert_adapter_installed "$legacy_prefix" pi-en-codex

PI_EN_INSIDE_SANDBOX=0 "$legacy_prefix/bin/pien" update --artifact-url "file://$archive"
legacy_manifest="$legacy_prefix/share/pi-en/install-manifest"
assert_file "$legacy_prefix/share/pi-en/scripts/pi-en-claude"
grep -Fxq "$legacy_prefix/share/pi-en/scripts/pi-en-claude" "$legacy_manifest"
if [ -e "$legacy_prefix/bin/pi-en-claude" ] || [ -L "$legacy_prefix/bin/pi-en-claude" ] ||
    grep -Fxq "$legacy_prefix/bin/pi-en-claude" "$legacy_manifest"; then
  echo 'the legacy installer should not create or track a Claude wrapper' >&2
  exit 1
fi
(
  cd "$workdir"
  export PATH="$workdir/stub-bin:$PATH"
  unset PI_EN_INSIDE_SANDBOX PI_EN_COORD_DIR PI_EN_COORD_ROLE
  "$legacy_prefix/bin/pien" --agent claude -- 'Inspect installation'
)

# Running the new checkout's installer against the existing prefix repairs it.
"$repo_root/scripts/pi-en-install-non-nix" --prefix "$legacy_prefix"
assert_adapter_installed "$legacy_prefix" pi-en-claude
assert_adapter_installed "$legacy_prefix" pi-en-codex

# Model a pre-Codex payload without depending on repository history.
rm "$archive_root/scripts/pi-en-codex"
pre_codex_archive="$workdir/pi-en-pre-codex.tar.gz"
tar -czf "$pre_codex_archive" -C "$workdir/archive-root" pi-en-main
PI_EN_INSIDE_SANDBOX=0 "$local_prefix/bin/pien" update --artifact-url "file://$pre_codex_archive"
"$local_prefix/bin/pien" coord status --help >/dev/null
grep -Fxq "artifact_url=file://$pre_codex_archive" "$local_prefix/share/pi-en/install-origin"
assert_adapter_removed "$local_prefix" pi-en-codex

# A relative --prefix can leave a dot component in the old manifest.
(
  cd "$workdir"
  prefix="$(pwd -P)/relative-prefix"
  "$repo_root/scripts/pi-en-install-non-nix" --prefix ./relative-prefix
  for adapter in pi-en-codex pi-en-claude; do
    assert_adapter_installed "$(pwd -P)/./relative-prefix" "$adapter"
  done

  PI_EN_INSIDE_SANDBOX=0 "$prefix/bin/pien" update \
    --prefix "$prefix" --artifact-url "file://$pre_codex_archive"
  for adapter in pi-en-codex pi-en-claude; do
    assert_adapter_removed "$prefix" "$adapter"
    printf 'unmanaged %s wrapper\n' "$adapter" > "$prefix/bin/$adapter"
  done

  PI_EN_INSIDE_SANDBOX=0 "$prefix/bin/pien" update \
    --prefix ./relative-prefix --artifact-url "file://$pre_codex_archive"
  "$prefix/bin/pi-en-uninstall"
  for adapter in pi-en-codex pi-en-claude; do
    grep -Fxq "unmanaged $adapter wrapper" "$prefix/bin/$adapter"
  done
)

# Web payload coverage. Build the documented release archive, install its
# optional bundle, and verify manifest ownership, upgrade, downgrade, and
# uninstall behavior. Skip only when the locked test dependencies are absent.
web_deps_present=0
if [ -f "$repo_root/web/node_modules/markdown-it/package.json" ] \
  && [ -f "$repo_root/web/node_modules/yaml/package.json" ]; then
  web_deps_present=1
fi

if [ "$web_deps_present" = "1" ]; then
  web_release_tar="$workdir/pi-en-release.tar.gz"
  "$repo_root/scripts/pi-en-build-release" --output "$web_release_tar" >/dev/null
  tar -tzf "$web_release_tar" > "$workdir/web-release.list"
  grep -qx 'pi-en-release/web/LICENSE.notices' "$workdir/web-release.list"
  grep -qx 'pi-en-release/web/node_modules/yaml/package.json' "$workdir/web-release.list"

  web_prefix="$workdir/web-prefix"
  PI_EN_INSTALL_PREFER_REMOTE=1 "$repo_root/scripts/pi-en-install-non-nix" \
    --prefix "$web_prefix" --artifact-url "file://$web_release_tar"
  assert_file "$web_prefix/bin/pi-en-web"
  assert_file "$web_prefix/share/pi-en/web/cli.mjs"
  assert_file "$web_prefix/share/pi-en/web/package-lock.json"
  assert_file "$web_prefix/share/pi-en/web/LICENSE.notices"
  assert_file "$web_prefix/share/pi-en/web/node_modules/markdown-it/package.json"
  assert_file "$web_prefix/share/pi-en/web/node_modules/yaml/package.json"
  [ ! -e "$web_prefix/share/pi-en/web/test" ] || {
    echo 'bundled Web payload must not ship the test suite' >&2
    exit 1
  }
  grep -q '^markdown-it ' "$web_prefix/share/pi-en/web/LICENSE.notices"
  grep -qx "$web_prefix/bin/pi-en-web" "$web_prefix/share/pi-en/install-manifest"
  grep -qx "$web_prefix/share/pi-en/web/cli.mjs" "$web_prefix/share/pi-en/install-manifest"
  grep -qx "$web_prefix/share/pi-en/web/node_modules/yaml/package.json" "$web_prefix/share/pi-en/install-manifest"
  PI_EN_INSIDE_SANDBOX=0 "$web_prefix/bin/pien" help web | grep -q 'pien web'
  PI_EN_INSIDE_SANDBOX=0 "$web_prefix/bin/pi-en-web" --help | grep -q -- '--coord-dir'

  # A genuinely pre-Web payload drops the managed bundle and wrapper while
  # leaving core commands and unrelated files intact.
  printf 'unrelated web install file\n' > "$web_prefix/bin/unrelated-web-command"
  pre_web_root="$workdir/pre-web-root/pi-en-main"
  mkdir -p "$pre_web_root"
  cp -R "$repo_root/scripts" "$pre_web_root/scripts"
  cp -R "$repo_root/role-manager" "$pre_web_root/role-manager"
  cp -R "$repo_root/pi-skill-templates" "$pre_web_root/pi-skill-templates"
  rm -f "$pre_web_root/scripts/pi-en-web" "$pre_web_root/scripts/pi-en-build-release" \
    "$pre_web_root/scripts/pi-en-web-license-notices.mjs"
  pre_web_tar="$workdir/pi-en-pre-web.tar.gz"
  tar -czf "$pre_web_tar" -C "$workdir/pre-web-root" pi-en-main
  PI_EN_INSTALL_PREFER_REMOTE=1 "$repo_root/scripts/pi-en-install-non-nix" \
    --prefix "$web_prefix" --artifact-url "file://$pre_web_tar"
  [ ! -e "$web_prefix/share/pi-en/web" ] || { echo 'Web payload survived downgrade' >&2; exit 1; }
  [ ! -e "$web_prefix/bin/pi-en-web" ] || { echo 'pi-en-web wrapper survived downgrade' >&2; exit 1; }
  grep -qx 'unrelated web install file' "$web_prefix/bin/unrelated-web-command"
  PI_EN_INSIDE_SANDBOX=0 "$web_prefix/bin/pien" help >/dev/null
  "$web_prefix/bin/pien" coord status --help >/dev/null

  # Reinstalling the bundle and then uninstalling removes every managed Web
  # path, including node_modules, and preserves unrelated files.
  PI_EN_INSTALL_PREFER_REMOTE=1 "$repo_root/scripts/pi-en-install-non-nix" \
    --prefix "$web_prefix" --artifact-url "file://$web_release_tar"
  "$web_prefix/bin/pi-en-uninstall"
  for leftover in bin/pi-en-web share/pi-en/web share/pi-en/scripts/pi-en-web \
    share/pi-en/web/node_modules/yaml/package.json; do
    [ ! -e "$web_prefix/$leftover" ] || { echo "Web path survived uninstall: $leftover" >&2; exit 1; }
  done
  grep -qx 'unrelated web install file' "$web_prefix/bin/unrelated-web-command"
fi

remote_script_dir="$workdir/remote-script"
mkdir -p "$remote_script_dir"
cp "$repo_root/scripts/pi-en-install-non-nix" "$remote_script_dir/pi-en-install-non-nix"
remote_prefix="$workdir/remote-prefix"
(
  cd "$workdir"
  "$remote_script_dir/pi-en-install-non-nix" \
    --prefix "$remote_prefix" \
    --ref main \
    --repo test-owner/test-repo \
    --artifact-url "file://$archive"
)

assert_adapter_installed "$remote_prefix" pi-en-codex
assert_adapter_installed "$remote_prefix" pi-en-claude
assert_file "$remote_prefix/bin/pien"
assert_file "$remote_prefix/bin/pi-en"
assert_file "$remote_prefix/bin/pi-en-bwrap"
assert_file "$remote_prefix/bin/pi-en-serial-roles"
assert_file "$remote_prefix/bin/pi-en-serial-orchestrate"
assert_file "$remote_prefix/bin/pi-en-install-non-nix"
assert_file "$remote_prefix/bin/pi-en-update"
assert_file "$remote_prefix/bin/pi-en-coord-repo"
assert_file "$remote_prefix/share/pi-en/install-origin"
assert_file "$remote_prefix/share/bash-completion/completions/pien"
grep -qx 'source=archive' "$remote_prefix/share/pi-en/install-origin"
grep -qx 'repository=test-owner/test-repo' "$remote_prefix/share/pi-en/install-origin"
grep -qx 'requested_ref=main' "$remote_prefix/share/pi-en/install-origin"
grep -qx 'ref=main' "$remote_prefix/share/pi-en/install-origin"
grep -qx "artifact_url=file://$archive" "$remote_prefix/share/pi-en/install-origin"
grep -q '^sha256=' "$remote_prefix/share/pi-en/install-origin"
grep -qx "$remote_prefix/share/pi-en/install-origin" "$remote_prefix/share/pi-en/install-manifest"
grep -qx "$remote_prefix/bin/pi-en-update" "$remote_prefix/share/pi-en/install-manifest"

# Git-source installs must persist reusable update origin metadata and use
# explicit Git sources even when a source tree is discoverable nearby.
git_source="$workdir/git-source"
mkdir -p "$git_source"
cp -R "$repo_root/scripts" "$git_source/scripts"
cp -R "$repo_root/role-manager" "$git_source/role-manager"
cp -R "$repo_root/pi-skill-templates" "$git_source/pi-skill-templates"
git -C "$git_source" init -q
git -C "$git_source" config user.email pi-en-test@example.invalid
git -C "$git_source" config user.name 'Pi-en Test'
printf 'main-v1\n' > "$git_source/scripts/pi-en-test-marker"
git -C "$git_source" add .
git -C "$git_source" commit -q -m 'Initial test payload'
git -C "$git_source" branch -M main
git -C "$git_source" tag release-v1
git -C "$git_source" checkout -q -b feature
printf 'feature-v1\n' > "$git_source/scripts/pi-en-test-marker"
git -C "$git_source" add scripts/pi-en-test-marker
git -C "$git_source" commit -q -m 'Feature test payload'
git -C "$git_source" checkout -q main
git_main_commit="$(git -C "$git_source" rev-parse main)"
git_feature_commit="$(git -C "$git_source" rev-parse feature)"
git_release_commit="$(git -C "$git_source" rev-parse release-v1)"

assert_marker() {
  local prefix="$1" expected="$2"
  grep -qx "$expected" "$prefix/share/pi-en/scripts/pi-en-test-marker"
}

git_prefix="$workdir/git-prefix"
(
  cd "$repo_root"
  "$remote_script_dir/pi-en-install-non-nix" \
    --prefix "$git_prefix" \
    --url "$git_source" \
    --ref main
)
assert_file "$git_prefix/bin/pi-en-update"
assert_file "$git_prefix/share/pi-en/install-origin"
assert_marker "$git_prefix" main-v1
grep -qx 'source=git' "$git_prefix/share/pi-en/install-origin"
grep -qx "url=$git_source" "$git_prefix/share/pi-en/install-origin"
grep -qx 'requested_ref=main' "$git_prefix/share/pi-en/install-origin"
grep -qx 'resolved_ref_type=branch' "$git_prefix/share/pi-en/install-origin"
grep -qx "resolved_commit=$git_main_commit" "$git_prefix/share/pi-en/install-origin"
grep -qx "$git_prefix/bin/pi-en-update" "$git_prefix/share/pi-en/install-manifest"
grep -qx "$git_prefix/share/pi-en/install-origin" "$git_prefix/share/pi-en/install-manifest"

file_url_prefix="$workdir/file-url-prefix"
(
  cd "$repo_root"
  "$remote_script_dir/pi-en-install-non-nix" \
    --prefix "$file_url_prefix" \
    --url "file://$git_source" \
    --ref release-v1
)
assert_marker "$file_url_prefix" main-v1
grep -qx 'requested_ref=release-v1' "$file_url_prefix/share/pi-en/install-origin"
grep -qx 'resolved_ref_type=tag' "$file_url_prefix/share/pi-en/install-origin"
grep -qx "resolved_commit=$git_release_commit" "$file_url_prefix/share/pi-en/install-origin"

commit_at_prefix="$workdir/commit-at-prefix"
(
  cd "$repo_root"
  "$remote_script_dir/pi-en-install-non-nix" \
    --prefix "$commit_at_prefix" \
    --url "$git_source" \
    --ref "$git_feature_commit@feature"
)
assert_marker "$commit_at_prefix" feature-v1
grep -qx "requested_ref=$git_feature_commit@feature" "$commit_at_prefix/share/pi-en/install-origin"
grep -qx 'resolved_ref_type=commit@branch' "$commit_at_prefix/share/pi-en/install-origin"
grep -qx "resolved_commit=$git_feature_commit" "$commit_at_prefix/share/pi-en/install-origin"

git -C "$git_source" branch ambiguous main
git -C "$git_source" tag ambiguous main
ambiguous_log="$workdir/ambiguous.log"
if "$remote_script_dir/pi-en-install-non-nix" \
    --prefix "$workdir/ambiguous-prefix" \
    --url "$git_source" \
    --ref ambiguous >"$ambiguous_log" 2>&1; then
  echo "ambiguous branch/tag install unexpectedly succeeded" >&2
  exit 1
fi
grep -q "ambiguous ref 'ambiguous' exists as both branch and tag" "$ambiguous_log"

printf 'main-v2\n' > "$git_source/scripts/pi-en-test-marker"
git -C "$git_source" add scripts/pi-en-test-marker
git -C "$git_source" commit -q -m 'Advance main test payload'
git_main_v2_commit="$(git -C "$git_source" rev-parse main)"
"$git_prefix/bin/pi-en-update" >/dev/null
assert_marker "$git_prefix" main-v2
grep -qx 'requested_ref=main' "$git_prefix/share/pi-en/install-origin"
grep -qx "resolved_commit=$git_main_v2_commit" "$git_prefix/share/pi-en/install-origin"
"$git_prefix/bin/pi-en-update" --ref release-v1 >/dev/null
assert_marker "$git_prefix" main-v1
grep -qx 'requested_ref=release-v1' "$git_prefix/share/pi-en/install-origin"
grep -qx 'resolved_ref_type=tag' "$git_prefix/share/pi-en/install-origin"
grep -qx "resolved_commit=$git_release_commit" "$git_prefix/share/pi-en/install-origin"

# Uninstall must be driven by installed state only. Remove source/archive inputs
# before invoking the installed wrapper.
rm -rf "$remote_script_dir" "$archive" "$archive_root"
printf '#!/usr/bin/env bash\nexit 0\n' > "$remote_prefix/bin/unrelated-command"
chmod +x "$remote_prefix/bin/unrelated-command"
"$remote_prefix/bin/pi-en-uninstall"
"$remote_prefix/bin/unrelated-command"
[ ! -e "$remote_prefix/bin/pien" ] || {
  echo "pien wrapper survived uninstall" >&2
  exit 1
}
[ ! -e "$remote_prefix/bin/pi-en" ] || {
  echo "pi-en wrapper survived uninstall" >&2
  exit 1
}
assert_adapter_removed "$remote_prefix" pi-en-codex
assert_adapter_removed "$remote_prefix" pi-en-claude
[ ! -e "$remote_prefix/share/pi-en/install-origin" ] || {
  echo "origin metadata survived uninstall" >&2
  exit 1
}
[ ! -e "$remote_prefix/bin/pi-en-update" ] || {
  echo "pi-en-update wrapper survived uninstall" >&2
  exit 1
}
[ ! -e "$remote_prefix/share/bash-completion/completions/pien" ] || {
  echo "pien bash completion survived uninstall" >&2
  exit 1
}
"$git_prefix/bin/pi-en-uninstall"
[ ! -e "$git_prefix/bin/pi-en-update" ] || {
  echo "git pi-en-update wrapper survived uninstall" >&2
  exit 1
}
[ ! -e "$git_prefix/share/pi-en/install-origin" ] || {
  echo "git origin metadata survived uninstall" >&2
  exit 1
}
[ ! -e "$git_prefix/share/bash-completion/completions/pien" ] || {
  echo "git pien bash completion survived uninstall" >&2
  exit 1
}

printf 'pi-en-install-non-nix tests passed\n'
