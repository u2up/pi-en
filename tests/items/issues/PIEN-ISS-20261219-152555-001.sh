#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
if [ ! -f "$repo_root/web/node_modules/markdown-it/package.json" ] \
  || [ ! -f "$repo_root/web/node_modules/yaml/package.json" ]; then
  echo 'Install the locked Web test dependencies first: npm ci --prefix web --ignore-scripts' >&2
  exit 1
fi

# Focused CLI unit and HTTP tests: option parsing, loopback startup, the
# pairing announcement, missing checkout/dependency errors, port contention,
# and clean shutdown.
node --test "$repo_root/web/test/cli.test.mjs"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

fixture="$tmp_dir/coordination"
git init -q "$fixture"
git -C "$fixture" config user.name 'Web CLI Fixture'
git -C "$fixture" config user.email 'web-cli@example.invalid'
git -C "$fixture" config core.hooksPath /dev/null
git -C "$fixture" config commit.gpgsign false
mkdir -p "$fixture/repos/alpha/issues/open"
printf '%s\n' '---' 'project: web-cli-domain' 'item_key: WCLI' '---' '# Web CLI domain' \
  > "$fixture/PROJECT.md"
printf '%s\n' '---' 'repo_id: alpha' 'status: active' '---' '# Alpha' \
  > "$fixture/repos/alpha/REPO.md"
printf '%s\n' 'id: alpha-open' 'type: issue' 'status: open' "title: 'Web CLI issue'" \
  > "$fixture/repos/alpha/issues/open/alpha-open.yaml"
git -C "$fixture" add --all
git -C "$fixture" commit -qm 'Web CLI fixture'

# Drive the real Bash wrapper through a PTY: read the announced URL and code,
# pair over HTTP, reload a protected page, exercise port contention, and stop
# with SIGINT.
python3 - "$repo_root" "$fixture" <<'PY'
import http.cookiejar
import os
import pty
import re
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

repo_root, fixture = sys.argv[1], sys.argv[2]
wrapper = os.path.join(repo_root, 'scripts', 'pi-en-web')
env = dict(os.environ)
env['PI_EN_INSIDE_SANDBOX'] = '0'


def spawn(*args):
    master, slave = pty.openpty()
    proc = subprocess.Popen(
        [wrapper, '--coord-dir', fixture, *args],
        stdin=slave, stdout=slave, stderr=slave, close_fds=True, env=env,
    )
    os.close(slave)
    return proc, master


def drain(master, pattern, timeout=30):
    buffer = b''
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
            return buffer.decode('utf-8', 'replace'), match
    raise SystemExit(
        f'timed out waiting for {pattern!r}; output:\n{buffer.decode("utf-8", "replace")}'
    )


proc, master = spawn('--port', '0')
try:
    text, match = drain(master, r'listening at (http://127\.0\.0\.1:\d+/)')
    base = match.group(1)
    text, match = drain(master, r'pairing code \(valid for 5 minutes\): ([A-Za-z0-9_-]+)')
    code = match.group(1)

    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
    request = urllib.request.Request(
        base + 'pair',
        data=urllib.parse.urlencode({'code': code}).encode(),
        method='POST',
    )
    request.add_header('Origin', base.rstrip('/'))
    page = opener.open(request, timeout=10)
    body = page.read().decode('utf-8')
    assert 'web-cli-domain' in body, body

    repo_page = opener.open(base + 'repos/alpha', timeout=10).read().decode('utf-8')
    assert 'alpha-open' in repo_page

    overview = opener.open(base, timeout=10)
    assert 'web-cli-domain' in overview.read().decode('utf-8')

    # Port contention: a second server on the same port fails without moving.
    port = urllib.parse.urlparse(base).port
    proc2, master2 = spawn('--port', str(port))
    try:
        text, _ = drain(master2, r'--port 0 for a free port', timeout=15)
        assert 'already in use' in text and '--port PORT' in text
        assert proc2.wait(timeout=10) == 1
    finally:
        if proc2.poll() is None:
            proc2.kill()

    proc.send_signal(signal.SIGINT)
    assert proc.wait(timeout=10) == 0, 'server did not stop cleanly on SIGINT'
finally:
    if proc.poll() is None:
        proc.kill()

print('pien web PTY smoke passed')
PY

# All three agent selections reach the same Web command without any installed
# agent CLI because the command is independent of the selected agent.
for agent in pi codex claude; do
  env -u PI_EN_INSIDE_SANDBOX "PIEN_AGENT=" "$repo_root/scripts/pien" --agent "$agent" web --help \
    > "$tmp_dir/help-$agent" 2>&1
  grep -Fq -- '--port' "$tmp_dir/help-$agent"
  grep -Fq -- '127.0.0.1' "$tmp_dir/help-$agent"
done

# Inside the sandbox the command is rejected with actionable guidance without
# dispatching to the wrapper.
if PI_EN_INSIDE_SANDBOX=1 "$repo_root/scripts/pien" web --port 0 >"$tmp_dir/out" 2>"$tmp_dir/err"; then
  echo 'pien web unexpectedly succeeded inside the sandbox' >&2
  exit 1
fi
grep -Fq 'must be run from the outer terminal' "$tmp_dir/err"

printf 'pien web source and Nix entry point tests passed\n'
