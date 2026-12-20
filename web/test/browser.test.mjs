import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { request as httpRequest } from 'node:http';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import test from 'node:test';
import { startBrowserApp } from '../browser.mjs';

const refCommit = 'a'.repeat(40);

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'pien browser '));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const git = (...args) => execFileSync('git', args, { cwd: dir, encoding: 'utf8' }).trim();
  git('init', '-q');
  git('config', 'user.name', 'Browser Fixture');
  git('config', 'user.email', 'browser@example.invalid');
  git('config', 'core.hooksPath', '/dev/null');
  git('config', 'commit.gpgsign', 'false');
  const write = (path, contents) => {
    mkdirSync(dirname(join(dir, path)), { recursive: true });
    writeFileSync(join(dir, path), contents);
  };
  const commit = () => {
    git('add', '--all');
    git('commit', '-qm', 'Commit browser fixture');
    return git('rev-parse', 'HEAD');
  };
  return { dir, git, write, commit };
}

function issue(id, title, status, extra = '') {
  return `id: ${id}\ntype: issue\nstatus: ${status}\ntitle: '${title}'\n${extra}`;
}

function seed({ write }) {
  write('PROJECT.md', '---\nproject: browser-domain\nitem_key: BRW\n---\n# Browser domain\n');
  write('repos/alpha/REPO.md', '---\nrepo_id: alpha\nstatus: active\naliases: [old-alpha]\n---\n# Alpha\n');
  write('repos/beta/REPO.md', '---\nrepo_id: beta\nstatus: retired\n---\n# Beta\n');
  write('repos/alpha/issues/open/alpha-open.yaml', issue('alpha-open', 'Alpha open issue', 'open', `owner: dev
category: bug
priority: high
related: [alpha-done, missing-item]
body: |-
  Alpha body with **bold** text.
current: { event: evt-2, message: msg-2 }
events:
  - id: evt-1
    type: opened
    at: 2026-12-19T12:00:00Z
    actor: { id: dev, role: developer }
    message: msg-1
  - id: evt-2
    type: claimed
    at: 2026-12-19T13:00:00Z
    actor: { id: dev, role: developer }
    message: msg-2
    implementation_refs:
      - repo: alpha
        branch: main
        commit: ${refCommit}
messages:
  - id: msg-1
    event: evt-1
    body: Opened the issue.
  - id: msg-2
    event: evt-2
    body: |-
      Claimed with **evidence**.
`));
  write('repos/alpha/issues/done/alpha-done.yaml', issue('alpha-done', 'Alpha done issue', 'done', `owner: dev
testable: yes
testability_note: null
reviewed: yes
verified: yes
verification_blocked: true
`));
  write('repos/beta/issues/blocked/beta-blocked.yaml', issue('beta-blocked', 'Beta blocked issue', 'blocked', 'owner: dev\n'));
  for (const [id, type] of [['frq', 'functional-requirement'], ['qrq', 'quality-requirement'], ['crq', 'constraint-requirement']]) {
    write(`requirements/${id}.yml`, `id: ${id}\ntype: ${type}\nstatus: active\ntitle: ${id} title\nbody: ${id} body.\n`);
  }
  write('decisions/decision.yaml', 'id: decision\ntype: decision\nstatus: accepted\ntitle: Decision title\nbody: Decision body.\n');
  write('notes/note.md', '---\ntype: note\nstatus: active\n---\n# Note title\n\nNote body.\n');
  write('notes/inert.md', `---
type: note
status: active
---
# Inert note

<script>alert('xss')</script>

[bad](javascript:alert('xss'))

![remote](https://evil.example/tracker.png)
`);
  write('todos/todo.yaml', 'id: todo\ntype: todo\nstatus: open\ntitle: TODO title\nbody: TODO body.\n');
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

async function setup(t) {
  const f = fixture(t);
  seed(f);
  const firstCommit = f.commit();
  const notifications = [];
  const server = await startBrowserApp({
    coordDir: f.dir,
    notify: (info) => notifications.push(info),
    log: () => {},
  });
  t.after(() => server.close());
  const host = new URL(server.url).host;
  const code = notifications[0]?.code;
  assert.ok(code, 'server announced a pairing code');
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
  const get = (path) => call(server.port, { path, headers: { Cookie: cookie } });
  return { ...f, server, host, firstCommit, cookie, get };
}

test('overview lists repositories, status counts, catalogs, and the commit', async (t) => {
  const { get, firstCommit } = await setup(t);
  const res = await get('/');
  assert.equal(res.status, 200);
  assert.match(res.headers['content-type'], /text\/html/);
  assert.match(res.body, /browser-domain/);
  assert.match(res.body, /href="\/repos\/alpha"/);
  assert.match(res.body, /href="\/repos\/beta"/);
  assert.match(res.body, /href="\/catalog\/requirements"/);
  assert.match(res.body, /href="\/catalog\/decisions"/);
  assert.match(res.body, /href="\/catalog\/notes"/);
  assert.match(res.body, /href="\/catalog\/todos"/);
  assert.match(res.body, new RegExp(firstCommit));
  // alpha has one open and one done issue; beta has one blocked issue.
  const alphaRow = /<tr>\s*<td><a href="\/repos\/alpha">alpha<\/a><\/td>\s*<td>active<\/td>([\s\S]*?)<\/tr>/.exec(res.body);
  assert.ok(alphaRow, 'alpha row present');
  const cells = [...alphaRow[1].matchAll(/<td>(\d+)<\/td>/g)].map(([, n]) => Number(n));
  assert.deepEqual(cells, [1, 0, 0, 1, 0]);
  assert.match(res.headers['content-security-policy'], /default-src 'none'/);
  assert.doesNotMatch(res.body, /<script/i);
  assert.match(res.body, /href="\/style\.css"/);

  const css = await get('/style.css');
  assert.equal(css.status, 200);
  assert.match(css.headers['content-type'], /text\/css/);
});

test('repository page shows issues, separate state labels, and a status filter', async (t) => {
  const { get } = await setup(t);
  const res = await get('/repos/alpha');
  assert.equal(res.status, 200);
  assert.match(res.body, /href="\/items\/alpha-open"/);
  assert.match(res.body, /Alpha open issue/);
  assert.match(res.body, /href="\/items\/alpha-done"/);
  assert.match(res.body, /Alpha done issue/);
  assert.match(res.body, /reviewed/);
  assert.match(res.body, /verified/);
  assert.match(res.body, /verification-blocked/);
  assert.match(res.body, /Owner/);
  assert.doesNotMatch(res.body, /Beta blocked issue/);

  const filtered = await get('/repos/alpha?status=done');
  assert.match(filtered.body, /Alpha done issue/);
  assert.doesNotMatch(filtered.body, /Alpha open issue/);

  const invalid = await get('/repos/alpha?status=bogus');
  assert.equal(invalid.status, 400);

  const missing = await get('/repos/missing');
  assert.equal(missing.status, 404);
});

test('not closed filter lists all non-closed issues in the selected repo', async (t) => {
  const { get, write, commit } = await setup(t);
  write('repos/alpha/issues/open/alpha-claimed.yaml', issue('alpha-claimed', 'Alpha claimed issue', 'claimed'));
  write('repos/alpha/issues/blocked/alpha-blocked.yaml', issue('alpha-blocked', 'Alpha blocked issue', 'blocked'));
  write('repos/alpha/issues/closed/alpha-closed.yaml', issue('alpha-closed', 'Alpha closed issue', 'closed', 'reviewed: yes\nverified: yes\n'));
  commit();

  const all = await get('/repos/alpha');
  assert.match(all.body, /href="\/items\/alpha-closed"/);
  assert.match(all.body, /href="\/repos\/alpha\?status=not-closed">not closed \(4\)<\/a>/);

  const filtered = await get('/repos/alpha?status=not-closed');
  assert.equal(filtered.status, 200);
  const ids = [...filtered.body.matchAll(/href="\/items\/([^"]+)"/g)].map(([, id]) => id);
  assert.deepEqual(ids, ['alpha-blocked', 'alpha-claimed', 'alpha-done', 'alpha-open']);
});

test('item pages render every type with history, references, and related links', async (t) => {
  const { get, firstCommit } = await setup(t);
  for (const [id, marker] of [
    ['alpha-open', 'Alpha body with'],
    ['frq', 'frq body'],
    ['qrq', 'qrq body'],
    ['crq', 'crq body'],
    ['decision', 'Decision body'],
    ['note', 'Note body'],
    ['todo', 'TODO body'],
  ]) {
    const res = await get(`/items/${id}`);
    assert.equal(res.status, 200, id);
    assert.match(res.body, new RegExp(marker), id);
    assert.match(res.body, new RegExp(firstCommit), id);
  }

  const detail = await get('/items/alpha-open');
  assert.match(detail.body, /Claimed with <strong>evidence<\/strong>/);
  assert.match(detail.body, /evt-2/);
  assert.match(detail.body, /developer/);
  assert.match(detail.body, /href="\/items\/alpha-done"/);
  assert.match(detail.body, /missing-item/);
  assert.match(detail.body, new RegExp(refCommit));
  assert.match(detail.body, /href="\/repos\/alpha"/);
});

test('renders Markdown inertly with raw HTML, unsafe links, and remote embeds disabled', async (t) => {
  const { get } = await setup(t);
  const res = await get('/items/inert');
  assert.equal(res.status, 200);
  assert.doesNotMatch(res.body, /<script/i);
  assert.match(res.body, /&lt;script&gt;/);
  assert.doesNotMatch(res.body, /href="javascript:/i);
  assert.doesNotMatch(res.body, /<img/i);
  assert.doesNotMatch(res.body, /tracker\.png/);
});

test('unknown ids return a safe 404 and unsupported methods are rejected', async (t) => {
  const { get, server, cookie } = await setup(t);
  for (const path of ['/items/does-not-exist', '/catalog/bogus', '/nope', '/items/%zz']) {
    const res = await get(path);
    assert.equal(res.status, 404, path);
    assert.doesNotMatch(res.body, /Alpha open issue/, path);
    assert.doesNotMatch(res.body, /browser-domain/, path);
  }
  const posted = await call(server.port, { method: 'POST', path: '/', headers: { Cookie: cookie } });
  assert.equal(posted.status, 405);
  assert.equal(posted.headers.allow, 'GET, HEAD');
});

test('unpaired requests disclose nothing and GET /pair serves a data-free form', async (t) => {
  const { server, host } = await setup(t);
  const root = await call(server.port, { path: '/' });
  assert.equal(root.status, 303);
  assert.equal(root.headers.location, '/pair');
  assert.equal(root.body, '');
  assert.doesNotMatch(root.body, /browser-domain/);
  for (const path of ['/repos/alpha', '/items/alpha-open', '/catalog/notes', '/style.css']) {
    const res = await call(server.port, { path });
    assert.equal(res.status, 401, path);
    assert.equal(res.body, '', path);
  }
  const form = await call(server.port, { path: '/pair' });
  assert.equal(form.status, 200);
  assert.match(form.headers['content-type'], /text\/html/);
  assert.match(form.headers['referrer-policy'], /same-origin/);
  assert.match(form.body, /<form method="post" action="\/pair">/);
  assert.match(form.body, /name="code"/);
  assert.doesNotMatch(form.body, /browser-domain/);
  assert.doesNotMatch(form.body, /alpha-open/);
  const head = await call(server.port, { method: 'HEAD', path: '/pair' });
  assert.equal(head.status, 200);
  assert.equal(head.body, '');
  assert.match(host, /^127\.0\.0\.1:\d+$/);
});

test('reload shows a new commit while dirty edits stay invisible', async (t) => {
  const { get, write, commit, firstCommit } = await setup(t);
  const before = await get('/catalog/notes');
  assert.match(before.body, /Note title/);
  assert.match(before.body, new RegExp(firstCommit));

  write('notes/added.md', '---\ntype: note\nstatus: active\n---\n# Added note\n\nAdded body.\n');
  const second = commit();
  const after = await get('/catalog/notes');
  assert.match(after.body, new RegExp(second));
  assert.match(after.body, /Added note/);
  assert.doesNotMatch(after.body, new RegExp(firstCommit));

  write('notes/added.md', '---\ntype: note\nstatus: active\n---\n# Dirty note\n\nDirty body.\n');
  const dirty = await get('/catalog/notes');
  assert.match(dirty.body, /Added note/);
  assert.doesNotMatch(dirty.body, /Dirty note/);
});

test('HTTP requests never change Git state', async (t) => {
  const { get, git } = await setup(t);
  const headBefore = git('rev-parse', 'HEAD');
  const statusBefore = git('status', '--porcelain');
  for (const path of ['/', '/repos/alpha', '/items/alpha-open', '/catalog/requirements', '/style.css']) {
    assert.equal((await get(path)).status, 200, path);
  }
  assert.equal(git('rev-parse', 'HEAD'), headBefore);
  assert.equal(git('status', '--porcelain'), statusBefore);
});
