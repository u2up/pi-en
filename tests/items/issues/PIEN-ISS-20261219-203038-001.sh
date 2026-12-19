#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
# The pairing boundary uses Node built-ins only; the CLI announcement loads the
# browser app, so require the locked Web dependencies before running both.
if [ ! -f "$repo_root/web/node_modules/markdown-it/package.json" ]; then
  echo 'Install the locked Web test dependencies first: npm ci --prefix web --ignore-scripts' >&2
  exit 1
fi

# The extended pairing suite and the CLI announcement suite cover the unit
# surface for this item.
node --test "$repo_root/web/test/pairing.test.mjs" "$repo_root/web/test/cli.test.mjs"

# End-to-end acceptance check against the real server: the unpaired root leads
# to the data-free form, other protected paths stay 401, and the paired flow is
# unchanged.
node --input-type=module - "$repo_root" <<'JS'
import assert from 'node:assert/strict';
import { request as httpRequest } from 'node:http';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const repoRoot = process.argv[2];
const { startWebServer } = await import(pathToFileURL(join(repoRoot, 'web', 'server.mjs')).href);

function call(port, { method = 'GET', path = '/', headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const req = httpRequest({ host: '127.0.0.1', port, method, path, headers, agent: false }, (res) => {
      const chunks = [];
      res.on('data', (chunk) => chunks.push(chunk));
      res.on('end', () => resolve({
        status: res.statusCode,
        headers: res.headers,
        body: Buffer.concat(chunks).toString('utf8'),
      }));
    });
    req.on('error', reject);
    if (body !== undefined) req.write(body);
    req.end();
  });
}

const notifications = [];
const reads = [];
const server = await startWebServer({
  handleRead: async (req, res) => {
    reads.push(`${req.method} ${req.url}`);
    res.writeHead(200, { 'Content-Type': 'text/plain' });
    res.end('protected-payload');
  },
  notify: (info) => notifications.push(info),
  log: () => {},
});

try {
  const code = notifications[0]?.code;
  assert.ok(code, 'server announced a pairing code');
  const host = new URL(server.url).host;

  // 1. Following the printed root URL reaches the form without typing /pair.
  for (const method of ['GET', 'HEAD']) {
    const res = await call(server.port, { method, path: '/' });
    assert.equal(res.status, 303, method);
    assert.equal(res.headers.location, '/pair', method);
    assert.equal(res.body, '', method);
  }
  const form = await call(server.port, { path: '/pair' });
  assert.equal(form.status, 200);
  assert.match(form.headers['content-type'], /text\/html/);
  assert.match(form.body, /<form method="post" action="\/pair">/);

  // 2. No coordination data is disclosed before pairing and the 401 boundary
  //    is preserved for other protected paths.
  assert.doesNotMatch(form.body, /protected-payload/);
  const guarded = await call(server.port, { path: '/repos/alpha' });
  assert.equal(guarded.status, 401);
  assert.equal(guarded.body, '');
  assert.equal(reads.length, 0, 'unpaired requests never reach the read handler');

  // 3. Pairing still sets the cookie and redirects to /; a paired browser is
  //    unaffected.
  const paired = await call(server.port, {
    method: 'POST',
    path: '/pair',
    headers: {
      Host: host,
      Origin: `http://${host}`,
      'Content-Type': 'application/x-www-form-urlencoded',
    },
    body: `code=${encodeURIComponent(code)}`,
  });
  assert.equal(paired.status, 303);
  assert.equal(paired.headers.location, '/');
  const cookie = paired.headers['set-cookie'][0].split(';')[0];
  const root = await call(server.port, { path: '/', headers: { Cookie: cookie } });
  assert.equal(root.status, 200);
  assert.equal(root.body, 'protected-payload');
  console.log('PIEN-ISS-20261219-203038-001 pairing entry point checks passed');
} finally {
  await server.close();
}
JS

printf 'PIEN-ISS-20261219-203038-001 test passed\n'
