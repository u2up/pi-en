#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"

if [ ! -f "$repo_root/web/node_modules/markdown-it/package.json" ] \
  || [ ! -f "$repo_root/web/node_modules/yaml/package.json" ]; then
  echo 'Install the locked Web test dependencies first: npm ci --prefix web --ignore-scripts' >&2
  exit 1
fi

workdir="$(mktemp -d)"
cleanup() {
  rm -rf "$workdir"
}
trap cleanup EXIT

# A restricted PATH with Node and Git but no npm or coding-agent binary. Every
# installer and launcher dependency is linked explicitly so the release payload
# must install and launch without fetching packages.
make_path_farm() {
  local farm="$1" include_node="$2" cmd path
  mkdir -p "$farm"
  for cmd in bash sh git env realpath sed grep awk find sort mkdir cp mv rm chmod ln \
    dirname basename mktemp tar gzip date cut tr head tail wc diff sha256sum cat touch \
    python3 sleep id readlink expr uname tee seq; do
    if path="$(command -v "$cmd" 2>/dev/null)"; then
      ln -sf "$path" "$farm/$cmd"
    fi
  done
  if [ "$include_node" = "1" ]; then
    ln -sf "$(command -v node)" "$farm/node"
  fi
}

node_farm="$workdir/node-bin"
make_path_farm "$node_farm" 1
nodefree_farm="$workdir/nodefree-bin"
make_path_farm "$nodefree_farm" 0
[ -x "$node_farm/node" ] || { echo 'node is required for this test' >&2; exit 1; }
if PATH="$node_farm" command -v npm >/dev/null 2>&1; then
  echo 'npm unexpectedly present in the restricted install PATH' >&2
  exit 1
fi
if PATH="$nodefree_farm" command -v node >/dev/null 2>&1; then
  echo 'node unexpectedly present in the node-free PATH' >&2
  exit 1
fi

# Build the documented release archive. It must carry the pinned production
# dependencies and their license notices.
release_tar="$workdir/pi-en-release.tar.gz"
"$repo_root/scripts/pi-en-build-release" --output "$release_tar" >/dev/null
tar -tzf "$release_tar" > "$workdir/release.list"
grep -qx 'pi-en-release/web/cli.mjs' "$workdir/release.list"
grep -qx 'pi-en-release/web/package-lock.json' "$workdir/release.list"
grep -qx 'pi-en-release/web/LICENSE.notices' "$workdir/release.list"
grep -qx 'pi-en-release/web/node_modules/markdown-it/package.json' "$workdir/release.list"
grep -qx 'pi-en-release/web/node_modules/yaml/package.json' "$workdir/release.list"
if grep -qx 'pi-en-release/web/test/cli.test.mjs' "$workdir/release.list"; then
  echo 'release archive must not include the Web test suite' >&2
  exit 1
fi

# --fetch must reinstall with npm ci even when web/node_modules already exists,
# so a stale or dev-contaminated tree is never packaged as pinned dependencies.
fetch_farm="$workdir/fetch-bin"
mkdir -p "$fetch_farm"
fake_npm_log="$workdir/fake-npm.log"
cat > "$fetch_farm/npm" <<'SH'
#!/usr/bin/env bash
printf 'npm invoked: %s\n' "$*" >> "$PIEN_FAKE_NPM_LOG"
exit 0
SH
chmod +x "$fetch_farm/npm"
rm -f "$fake_npm_log"
PIEN_FAKE_NPM_LOG="$fake_npm_log" PATH="$fetch_farm:$PATH" \
  "$repo_root/scripts/pi-en-build-release" \
  --fetch --output "$workdir/pi-en-fetch-release.tar.gz" >/dev/null
if ! grep -q 'npm invoked: ci --prefix web' "$fake_npm_log" 2>/dev/null; then
  echo 'pi-en-build-release --fetch did not run npm ci with an existing web/node_modules' >&2
  exit 1
fi

# Install from the archive with no npm on PATH. The installer must place the
# managed Web tree and wrapper and record every path in the manifest.
prefix="$workdir/prefix"
PATH="$node_farm" PI_EN_INSTALL_PREFER_REMOTE=1 \
  "$repo_root/scripts/pi-en-install-non-nix" \
  --prefix "$prefix" --artifact-url "file://$release_tar" >/dev/null
for path in \
  "$prefix/bin/pi-en-web" \
  "$prefix/share/pi-en/web/cli.mjs" \
  "$prefix/share/pi-en/web/package.json" \
  "$prefix/share/pi-en/web/package-lock.json" \
  "$prefix/share/pi-en/web/LICENSE.notices" \
  "$prefix/share/pi-en/web/node_modules/markdown-it/package.json" \
  "$prefix/share/pi-en/web/node_modules/yaml/package.json"; do
  [ -f "$path" ] || { echo "missing installed Web file: $path" >&2; exit 1; }
done
grep -q '^markdown-it ' "$prefix/share/pi-en/web/LICENSE.notices"
grep -qx "$prefix/bin/pi-en-web" "$prefix/share/pi-en/install-manifest"
grep -qx "$prefix/share/pi-en/web/cli.mjs" "$prefix/share/pi-en/install-manifest"
grep -qx "$prefix/share/pi-en/web/node_modules/yaml/package.json" \
  "$prefix/share/pi-en/install-manifest"

# Coordination fixture for the installed server.
fixture="$workdir/coordination"
git init -q "$fixture"
git -C "$fixture" config user.name 'Web Package Fixture'
git -C "$fixture" config user.email 'web-package@example.invalid'
git -C "$fixture" config core.hooksPath /dev/null
git -C "$fixture" config commit.gpgsign false
mkdir -p "$fixture/repos/alpha/issues/open"
printf '%s\n' '---' 'project: packaged-domain' 'item_key: PKGD' '---' '# Packaged domain' \
  > "$fixture/PROJECT.md"
printf '%s\n' '---' 'repo_id: alpha' 'status: active' '---' '# Alpha' \
  > "$fixture/repos/alpha/REPO.md"
printf '%s\n' 'id: alpha-open' 'type: issue' 'status: open' "title: 'Packaged issue'" \
  > "$fixture/repos/alpha/issues/open/alpha-open.yaml"
git -C "$fixture" add --all
git -C "$fixture" commit -qm 'Packaged Web fixture'

# Start the installed Web server with no npm on PATH, pair, read one page, and
# stop cleanly. This proves launch needs neither npm nor a coding agent.
python3 - "$prefix/bin/pi-en-web" "$fixture" "$node_farm" <<'PY'
import http.cookiejar
import os
import pty
import re
import shutil
import signal
import subprocess
import sys
import time
import urllib.parse
import urllib.request

wrapper, fixture, farm = sys.argv[1], sys.argv[2], sys.argv[3]
assert shutil.which('node', path=farm), 'node must be available on the launch PATH'
assert shutil.which('npm', path=farm) is None, 'npm must not be available on the launch PATH'
env = dict(os.environ)
env['PATH'] = farm
env['PI_EN_INSIDE_SANDBOX'] = '0'

master, slave = pty.openpty()
proc = subprocess.Popen(
    [wrapper, '--coord-dir', fixture, '--port', '0'],
    stdin=slave, stdout=slave, stderr=slave, close_fds=True, env=env,
)
os.close(slave)
buffer = b''


def drain(pattern, timeout=30):
    global buffer
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            chunk = os.read(master, 4096)
        except OSError:
            break
        if not chunk:
            break
        buffer += chunk
        match = re.search(pattern, buffer.decode('utf-8', 'replace'))
        if match:
            return match
    raise SystemExit(
        f'timed out waiting for {pattern!r}; output:\n{buffer.decode("utf-8", "replace")}'
    )


try:
    base = drain(r'listening at (http://127\.0\.0\.1:\d+/)').group(1)
    code = drain(r'pairing code \(valid for 5 minutes\): ([A-Za-z0-9_-]+)').group(1)
    opener = urllib.request.build_opener(
        urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar())
    )
    request = urllib.request.Request(
        base + 'pair',
        data=urllib.parse.urlencode({'code': code}).encode(),
        method='POST',
    )
    request.add_header('Origin', base.rstrip('/'))
    body = opener.open(request, timeout=10).read().decode('utf-8')
    assert 'packaged-domain' in body, body
    page = opener.open(base, timeout=10).read().decode('utf-8')
    assert 'packaged-domain' in page, page
    proc.send_signal(signal.SIGINT)
    assert proc.wait(timeout=10) == 0, 'server did not stop cleanly on SIGINT'
finally:
    if proc.poll() is None:
        proc.kill()

print('installed packaged Web pairing smoke passed')
PY

# Help and recovery instructions keep working without Node, and unrelated
# coordination commands are still available on the Node-free PATH.
PATH="$nodefree_farm" PI_EN_INSIDE_SANDBOX=0 "$prefix/bin/pien" help web \
  > "$workdir/help-web" 2>&1
grep -Fq -- '--coord-dir' "$workdir/help-web"
grep -Fq -- '127.0.0.1' "$workdir/help-web"
PATH="$nodefree_farm" PI_EN_INSIDE_SANDBOX=0 "$prefix/bin/pi-en-web" --help \
  > "$workdir/help-wrapper" 2>&1
grep -Fq -- '--port' "$workdir/help-wrapper"
PATH="$nodefree_farm" PI_EN_INSIDE_SANDBOX=0 "$prefix/bin/pien" help >/dev/null
PATH="$nodefree_farm" PI_EN_INSIDE_SANDBOX=0 "$prefix/bin/pien" coord status --help >/dev/null

# Launching without Node fails clearly instead of silently changing runtime.
if PATH="$nodefree_farm" PI_EN_INSIDE_SANDBOX=0 "$prefix/bin/pien" web \
    --coord-dir "$fixture" --port 0 >"$workdir/no-node.out" 2>"$workdir/no-node.err"; then
  echo 'pien web unexpectedly succeeded without Node' >&2
  exit 1
fi
grep -Fq 'Node.js is required' "$workdir/no-node.err"

# A source payload without the bundle still installs the entry point, but
# launching reports the missing bundle with repair instructions. Help works.
plain_root="$workdir/plain-payload/pi-en-main"
mkdir -p "$plain_root"
cp -R "$repo_root/scripts" "$plain_root/scripts"
cp -R "$repo_root/role-manager" "$plain_root/role-manager"
cp -R "$repo_root/pi-skill-templates" "$plain_root/pi-skill-templates"
mkdir -p "$plain_root/web"
( cd "$repo_root/web" && tar -cf - --exclude=./node_modules --exclude=./test . ) \
  | ( cd "$plain_root/web" && tar -xf - )
plain_tar="$workdir/pi-en-plain.tar.gz"
tar -czf "$plain_tar" -C "$workdir/plain-payload" pi-en-main
plain_prefix="$workdir/plain-prefix"
PATH="$node_farm" PI_EN_INSTALL_PREFER_REMOTE=1 \
  "$repo_root/scripts/pi-en-install-non-nix" \
  --prefix "$plain_prefix" --artifact-url "file://$plain_tar" >/dev/null
[ -f "$plain_prefix/share/pi-en/web/cli.mjs" ] || {
  echo 'plain source payload must install the Web sources' >&2
  exit 1
}
[ ! -d "$plain_prefix/share/pi-en/web/node_modules" ] || {
  echo 'plain source payload must not ship node_modules' >&2
  exit 1
}
PATH="$nodefree_farm" PI_EN_INSIDE_SANDBOX=0 "$plain_prefix/bin/pien" help web \
  > "$workdir/plain-help" 2>&1
grep -Fq -- '--coord-dir' "$workdir/plain-help"
if PATH="$node_farm" PI_EN_INSIDE_SANDBOX=0 "$plain_prefix/bin/pien" web \
    --coord-dir "$fixture" --port 0 >"$workdir/no-bundle.out" 2>"$workdir/no-bundle.err"; then
  echo 'pien web unexpectedly succeeded without the Web bundle' >&2
  exit 1
fi
grep -Fq 'Web dependencies are not installed' "$workdir/no-bundle.err"

# Uninstall removes every managed Web path and preserves unrelated files.
printf '#!/usr/bin/env bash\nexit 0\n' > "$prefix/bin/unrelated-command"
chmod +x "$prefix/bin/unrelated-command"
"$prefix/bin/pi-en-uninstall" >/dev/null
for leftover in \
  bin/pi-en-web \
  share/pi-en/web \
  share/pi-en/web/node_modules/yaml/package.json \
  share/pi-en/scripts/pi-en-web; do
  [ ! -e "$prefix/$leftover" ] || { echo "Web path survived uninstall: $leftover" >&2; exit 1; }
done
"$prefix/bin/unrelated-command" >/dev/null

printf 'PIEN-ISS-20261219-152558-001 non-Nix Web packaging tests passed\n'
