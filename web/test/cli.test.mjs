import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { request as httpRequest } from 'node:http';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import test from 'node:test';
import { defaultPort, parsePort, parseWebArgs, serve, UsageError } from '../cli.mjs';

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'pien cli '));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const git = (...args) => execFileSync('git', args, { cwd: dir, encoding: 'utf8' }).trim();
  git('init', '-q');
  git('config', 'user.name', 'CLI Fixture');
  git('config', 'user.email', 'cli@example.invalid');
  git('config', 'core.hooksPath', '/dev/null');
  git('config', 'commit.gpgsign', 'false');
  mkdirSync(join(dir, 'repos', 'alpha', 'issues', 'open'), { recursive: true });
  writeFileSync(join(dir, 'PROJECT.md'), '---\nproject: cli-domain\nitem_key: CLI\n---\n# CLI domain\n');
  writeFileSync(join(dir, 'repos', 'alpha', 'REPO.md'), '---\nrepo_id: alpha\nstatus: active\n---\n# Alpha\n');
  writeFileSync(
    join(dir, 'repos', 'alpha', 'issues', 'open', 'alpha-open.yaml'),
    "id: alpha-open\ntype: issue\nstatus: open\ntitle: 'CLI open issue'\n",
  );
  git('add', '--all');
  git('commit', '-qm', 'Commit CLI fixture');
  return dir;
}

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

function buffer() {
  const chunks = [];
  return {
    write: (chunk) => chunks.push(String(chunk)),
    text: () => chunks.join(''),
  };
}

test('parseWebArgs accepts the documented options and defaults', () => {
  assert.deepEqual(parseWebArgs([]), { help: false, coordDir: null, port: defaultPort });
  assert.deepEqual(parseWebArgs(['--coord-dir', '/tmp/coord']), {
    help: false,
    coordDir: '/tmp/coord',
    port: defaultPort,
  });
  assert.deepEqual(parseWebArgs(['--coord-dir=/tmp/coord', '--port=0']), {
    help: false,
    coordDir: '/tmp/coord',
    port: 0,
  });
  assert.equal(parseWebArgs(['--help']).help, true);
  assert.equal(parseWebArgs(['-h']).help, true);
});

test('parsePort and parseWebArgs reject malformed input', () => {
  assert.equal(parsePort('0'), 0);
  assert.equal(parsePort('8765'), 8765);
  for (const value of ['', 'abc', '-1', '65536', '1.5', undefined]) {
    assert.throws(() => parsePort(value), UsageError, String(value));
  }
  assert.throws(() => parseWebArgs(['--port']), UsageError);
  assert.throws(() => parseWebArgs(['--coord-dir']), UsageError);
  assert.throws(() => parseWebArgs(['--nope']), UsageError);
});

test('serve starts a loopback server and announces the URL and code', async (t) => {
  const dir = fixture(t);
  const stdout = buffer();
  const server = await serve({ coordDir: dir, port: 0, stdout, log: () => {} });
  assert.equal(typeof server, 'object');
  t.after(() => server.close());
  assert.match(server.url, /^http:\/\/127\.0\.0\.1:\d+\/$/);
  assert.match(stdout.text(), /listening at http:\/\/127\.0\.0\.1:\d+\//);
  assert.match(stdout.text(), /pairing code \(valid for 5 minutes\): [A-Za-z0-9_-]{16,}/);
  assert.match(stdout.text(), /pairing URL: http:\/\/127\.0\.0\.1:\d+\/pair/);
  assert.match(stdout.text(), /open the pairing URL/);

  const host = new URL(server.url).host;
  const code = server.pairing.code;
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
  const cookie = paired.headers['set-cookie'][0].split(';')[0];
  const page = await call(server.port, { path: '/', headers: { Cookie: cookie } });
  assert.equal(page.status, 200);
  assert.match(page.body, /cli-domain/);
  assert.match(page.body, /href="\/repos\/alpha"/);
  const repo = await call(server.port, { path: '/repos/alpha', headers: { Cookie: cookie } });
  assert.equal(repo.status, 200);
  assert.match(repo.body, /alpha-open/);
});

test('serve reports missing directories, non-Git dirs, and missing dependencies', async (t) => {
  const stderr = buffer();
  assert.equal(await serve({ coordDir: '', stderr }), 2);
  assert.match(stderr.text(), /coordination directory is required/);

  const plainDir = mkdtempSync(join(tmpdir(), 'pien cli plain '));
  t.after(() => rmSync(plainDir, { recursive: true, force: true }));
  const notGit = buffer();
  assert.equal(await serve({ coordDir: plainDir, stderr: notGit }), 1);
  assert.match(notGit.text(), /not a coordination Git checkout with a commit/);

  const dir = fixture(t);
  const missing = buffer();
  const missingDeps = async () => {
    const error = new Error('Cannot find package');
    error.code = 'ERR_MODULE_NOT_FOUND';
    throw error;
  };
  assert.equal(await serve({ coordDir: dir, stderr: missing, importBrowser: missingDeps }), 1);
  assert.match(missing.text(), /Web dependencies are not installed/);
  assert.match(missing.text(), /npm ci --prefix .* --ignore-scripts/);
});

test('serve reports an occupied port without switching the bind address', async (t) => {
  const dir = fixture(t);
  const first = await serve({ coordDir: dir, port: 0, stdout: buffer(), log: () => {} });
  t.after(() => first.close());

  const stderr = buffer();
  const second = await serve({ coordDir: dir, port: first.port, stdout: buffer(), stderr });
  assert.equal(second, 1);
  assert.match(stderr.text(), new RegExp(`port ${first.port} is already in use`));
  assert.match(stderr.text(), /--port 0/);
});

test('closing the server stops the listener and invalidates the session', async (t) => {
  const dir = fixture(t);
  const server = await serve({ coordDir: dir, port: 0, stdout: buffer(), log: () => {} });
  const host = new URL(server.url).host;
  const paired = await call(server.port, {
    method: 'POST',
    path: '/pair',
    headers: {
      Host: host,
      Origin: `http://${host}`,
      'Content-Type': 'application/x-www-form-urlencoded',
    },
    body: `code=${encodeURIComponent(server.pairing.code)}`,
  });
  assert.equal(paired.status, 303);
  const cookie = paired.headers['set-cookie'][0].split(';')[0];

  await server.close();
  assert.equal(server.pairing.paired, false);
  await assert.rejects(
    () => call(server.port, { path: '/', headers: { Cookie: cookie } }),
    /ECONNREFUSED/,
  );
});
