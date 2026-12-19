import assert from 'node:assert/strict';
import { request as httpRequest } from 'node:http';
import test from 'node:test';
import { startWebServer } from '../server.mjs';

function call(port, { method = 'GET', path = '/', headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const req = httpRequest({ host: '127.0.0.1', port, method, path, headers, agent: false }, (res) => {
      const chunks = [];
      res.on('data', (chunk) => chunks.push(chunk));
      res.on('end', () => resolve({
        status: res.statusCode,
        headers: res.headers,
        cookies: res.headers['set-cookie'] ?? [],
        body: Buffer.concat(chunks).toString('utf8'),
      }));
    });
    req.on('error', reject);
    if (body !== undefined) req.write(body);
    req.end();
  });
}

async function start(t, options = {}) {
  const logs = [];
  const notifications = [];
  const reads = [];
  const server = await startWebServer({
    handleRead: async (req, res) => {
      reads.push(`${req.method} ${req.url}`);
      res.writeHead(200, { 'Content-Type': 'text/plain' });
      res.end('protected-payload');
    },
    notify: (info) => notifications.push(info),
    log: (line) => logs.push(line),
    ...options,
  });
  t.after(() => server.close());
  const host = new URL(server.url).host;
  return { server, logs, notifications, reads, code: notifications[0]?.code, host, url: server.url };
}

function postPair(server, body, overrides = {}) {
  const host = new URL(server.url).host;
  const headers = {
    Host: host,
    Origin: `http://${host}`,
    'Content-Type': 'application/x-www-form-urlencoded',
    ...overrides,
  };
  for (const [name, value] of Object.entries(headers)) if (value === undefined) delete headers[name];
  return call(server.port, { method: 'POST', path: '/pair', headers, body });
}

function cookieOf(response) {
  assert.equal(response.cookies.length, 1);
  const [pair] = response.cookies[0].split(';');
  const separator = pair.indexOf('=');
  return { raw: response.cookies[0], name: pair.slice(0, separator), value: pair.slice(separator + 1) };
}

test('binds 127.0.0.1 on an ephemeral port and reports the bound URL', async (t) => {
  const { server } = await start(t);
  assert.match(server.url, /^http:\/\/127\.0\.0\.1:\d+\/$/);
  assert.equal(server.server.address().address, '127.0.0.1');
  assert.ok(server.port > 0);
});

test('refuses to bind anywhere but IPv4 loopback', async () => {
  await assert.rejects(
    startWebServer({ host: '0.0.0.0', handleRead: () => {}, log: () => {} }),
    /loopback/,
  );
});

test('redirects an unpaired root request to the pairing form without invoking the handler', async (t) => {
  const { server, reads } = await start(t);
  for (const method of ['GET', 'HEAD']) {
    const res = await call(server.port, { method, path: '/' });
    assert.equal(res.status, 303, method);
    assert.equal(res.headers.location, '/pair', method);
    assert.equal(res.body, '', method);
    assert.deepEqual(res.cookies, [], method);
    assert.equal(res.headers['cache-control'], 'no-store', method);
  }
  // The redirect discloses no coordination payload and never runs the read
  // handler, so the pairing boundary is unchanged.
  assert.deepEqual(reads, []);
});

test('refuses protected non-root reads before pairing without invoking the handler', async (t) => {
  const { server, reads } = await start(t);
  for (const path of ['/repos/alpha', '/items/alpha-open', '/catalog/notes']) {
    for (const method of ['GET', 'HEAD']) {
      const res = await call(server.port, { method, path });
      assert.equal(res.status, 401, `${method} ${path}`);
      assert.equal(res.body, '', `${method} ${path}`);
      assert.deepEqual(res.cookies, [], `${method} ${path}`);
      assert.equal(res.headers['cache-control'], 'no-store', `${method} ${path}`);
    }
  }
  assert.deepEqual(reads, []);
});

test('following the unpaired root redirect reaches the data-free form', async (t) => {
  const { server } = await start(t);
  const root = await call(server.port, { path: '/' });
  assert.equal(root.status, 303);
  assert.equal(root.headers.location, '/pair');
  assert.equal(root.body, '');
  const form = await call(server.port, { path: root.headers.location });
  assert.equal(form.status, 200);
  assert.match(form.headers['content-type'], /text\/html/);
  assert.match(form.body, /<form method="post" action="\/pair">/);
  assert.doesNotMatch(form.body, /protected-payload/);
});

test('pairs with the terminal code and sets a host-only session cookie', async (t) => {
  const { server, code, reads } = await start(t);
  assert.ok(code && code.length >= 20);
  const paired = await postPair(server, `code=${encodeURIComponent(code)}`);
  assert.equal(paired.status, 303);
  assert.equal(paired.headers.location, '/');
  const cookie = cookieOf(paired);
  assert.match(cookie.name, /^pi_web_[0-9a-f]{16}$/);
  assert.ok(cookie.value.length >= 40);
  assert.match(cookie.raw, /; HttpOnly/);
  assert.match(cookie.raw, /; SameSite=Strict/);
  assert.match(cookie.raw, /; Path=\//);
  assert.doesNotMatch(cookie.raw, /Domain=/i);
  assert.doesNotMatch(cookie.raw, /;\s*Secure/i);

  const read = await call(server.port, { path: '/', headers: { Cookie: `${cookie.name}=${cookie.value}` } });
  assert.equal(read.status, 200);
  assert.equal(read.body, 'protected-payload');
  assert.equal(read.headers['cache-control'], 'no-store');
  assert.equal(reads.length, 1);
});

test('rejects bad pairing attempts without consuming the code', async (t) => {
  const { server, code } = await start(t);
  const encoded = encodeURIComponent(code);
  const attempts = [
    ['wrong code', 'code=not-the-code', {}, 403],
    ['missing Origin', `code=${encoded}`, { Origin: undefined }, 403],
    ['foreign Origin', `code=${encoded}`, { Origin: 'http://evil.example' }, 403],
    ['extra field', `code=${encoded}&extra=1`, {}, 400],
    ['duplicate code', `code=${encoded}&code=${encoded}`, {}, 400],
    ['missing code', 'other=1', {}, 400],
    ['empty body', '', {}, 400],
    ['wrong content type', `code=${encoded}`, { 'Content-Type': 'text/plain' }, 415],
  ];
  for (const [label, body, overrides, status] of attempts) {
    const res = await postPair(server, body, overrides);
    assert.equal(res.status, status, label);
    assert.deepEqual(res.cookies, [], label);
    assert.equal(res.headers['cache-control'], 'no-store', label);
  }
  const paired = await postPair(server, `code=${encoded}`);
  assert.equal(paired.status, 303);
});

test('rejects spoofed Host, proxy headers, credential URLs, and oversized bodies', async (t) => {
  const { server, code, host } = await start(t);
  const encoded = encodeURIComponent(code);

  const spoofed = await call(server.port, {
    method: 'POST',
    path: '/pair',
    headers: { Host: 'evil.example', Origin: `http://${host}`, 'Content-Type': 'application/x-www-form-urlencoded' },
    body: `code=${encoded}`,
  });
  assert.equal(spoofed.status, 400);

  for (const name of ['X-Forwarded-For', 'X-Forwarded-Host', 'Forwarded', 'X-Real-IP']) {
    const res = await postPair(server, `code=${encoded}`, { [name]: '127.0.0.1' });
    assert.equal(res.status, 400, name);
  }

  const query = await call(server.port, {
    method: 'POST',
    path: `/pair?code=${encoded}`,
    headers: { Host: host, Origin: `http://${host}`, 'Content-Type': 'application/x-www-form-urlencoded' },
    body: `code=${encoded}`,
  });
  assert.equal(query.status, 400);

  const oversized = await postPair(server, `code=${'x'.repeat(5000)}`);
  assert.equal(oversized.status, 413);
  assert.deepEqual(oversized.cookies, []);

  const paired = await postPair(server, `code=${encoded}`);
  assert.equal(paired.status, 303);
});

test('expires the terminal code after five minutes', async (t) => {
  let now = 1_000_000;
  const { server, code } = await start(t, { clock: () => now });
  const encoded = encodeURIComponent(code);
  now += 5 * 60 * 1000;
  const res = await postPair(server, `code=${encoded}`);
  assert.equal(res.status, 403);
  assert.deepEqual(res.cookies, []);
});

test('two concurrent valid redemptions create at most one session', async (t) => {
  const { server, code } = await start(t);
  const body = `code=${encodeURIComponent(code)}`;
  const [first, second] = await Promise.all([postPair(server, body), postPair(server, body)]);
  const created = [first, second].filter((res) => res.status === 303);
  const refused = [first, second].filter((res) => res.status !== 303);
  assert.equal(created.length, 1);
  assert.equal(refused.length, 1);
  assert.equal(refused[0].status, 403);
  assert.deepEqual(refused[0].cookies, []);
  const cookie = cookieOf(created[0]);
  const read = await call(server.port, { path: '/', headers: { Cookie: `${cookie.name}=${cookie.value}` } });
  assert.equal(read.status, 200);
});

test('authenticates repeated reads across separate connections', async (t) => {
  const { server, code, reads } = await start(t);
  const paired = await postPair(server, `code=${encodeURIComponent(code)}`);
  const cookie = cookieOf(paired);
  const headers = { Cookie: `${cookie.name}=${cookie.value}` };
  for (let i = 0; i < 3; i += 1) {
    const res = await call(server.port, { path: '/', headers });
    assert.equal(res.status, 200);
  }
  const [one, two] = await Promise.all([
    call(server.port, { path: '/', headers }),
    call(server.port, { path: '/', headers }),
  ]);
  assert.equal(one.status, 200);
  assert.equal(two.status, 200);
  const head = await call(server.port, { method: 'HEAD', path: '/', headers });
  assert.equal(head.status, 200);
  assert.equal(head.body, '');
  assert.equal(reads.length, 6);
});

test('restart invalidates the previous session and code', async (t) => {
  const first = await startWebServer({
    handleRead: async (req, res) => res.end('protected-payload'),
    notify: () => {},
    log: () => {},
  });
  const firstHost = new URL(first.url).host;
  const code = first.pairing.code;
  const paired = await call(first.port, {
    method: 'POST',
    path: '/pair',
    headers: { Host: firstHost, Origin: `http://${firstHost}`, 'Content-Type': 'application/x-www-form-urlencoded' },
    body: `code=${encodeURIComponent(code)}`,
  });
  assert.equal(paired.status, 303);
  const cookie = cookieOf(paired);
  await first.close();

  const second = await startWebServer({
    handleRead: async (req, res) => res.end('protected-payload'),
    notify: () => {},
    log: () => {},
  });
  t.after(() => second.close());
  const reused = await call(second.port, {
    path: '/repos/alpha',
    headers: { Cookie: `${cookie.name}=${cookie.value}` },
  });
  assert.equal(reused.status, 401);
  const stale = await postPair(second, `code=${encodeURIComponent(code)}`);
  assert.equal(stale.status, 403);
});

test('rejects alternate write routes and unsupported methods', async (t) => {
  const { server, code } = await start(t);
  const paired = await postPair(server, `code=${encodeURIComponent(code)}`);
  const cookie = cookieOf(paired);
  const headers = { Cookie: `${cookie.name}=${cookie.value}` };
  for (const method of ['POST', 'PUT', 'DELETE', 'PATCH']) {
    const res = await call(server.port, { method, path: '/', headers });
    assert.equal(res.status, 405, method);
    assert.equal(res.headers.allow, 'GET, HEAD', method);
  }
  const getPair = await call(server.port, { method: 'GET', path: '/pair', headers });
  assert.equal(getPair.status, 200);
  assert.match(getPair.headers['content-type'], /text\/html/);
  assert.match(getPair.body, /<form method="post" action="\/pair">/);
  for (const method of ['PUT', 'DELETE', 'PATCH']) {
    const res = await call(server.port, { method, path: '/pair', headers });
    assert.equal(res.status, 405, method);
    assert.equal(res.headers.allow, 'GET, HEAD, POST', method);
  }
});

test('sends no-store responses without CORS or framing allowances', async (t) => {
  const { server } = await start(t);
  const res = await call(server.port, { path: '/' });
  assert.equal(res.headers['cache-control'], 'no-store');
  assert.equal(res.headers['x-content-type-options'], 'nosniff');
  assert.equal(res.headers['x-frame-options'], 'DENY');
  assert.equal(res.headers['access-control-allow-origin'], undefined);
});

test('keeps the terminal code and session token out of access logs', async (t) => {
  const { server, code, logs } = await start(t);
  const paired = await postPair(server, `code=${encodeURIComponent(code)}`);
  const cookie = cookieOf(paired);
  const read = await call(server.port, { path: '/', headers: { Cookie: `${cookie.name}=${cookie.value}` } });
  assert.equal(read.status, 200);
  const joined = logs.join('\n');
  assert.match(joined, /POST \/pair 303/);
  assert.ok(!joined.includes(code));
  assert.ok(!joined.includes(cookie.value));
  assert.ok(!joined.includes(cookie.name));
  assert.ok(!joined.toLowerCase().includes('cookie'));
});
