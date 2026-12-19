import { createServer } from 'node:http';
import { defaultCodeTtlMs, PairingState } from './pairing.mjs';

const formLimit = 4096;
const proxyHeaders = [
  'forwarded', 'x-forwarded-for', 'x-forwarded-host', 'x-forwarded-proto',
  'x-forwarded-port', 'x-real-ip', 'x-client-ip',
];

function securityHeaders(extra = {}) {
  return {
    'Cache-Control': 'no-store',
    'Content-Security-Policy': "default-src 'none'; style-src 'self'; img-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'",
    'Referrer-Policy': 'same-origin',
    'X-Content-Type-Options': 'nosniff',
    'X-Frame-Options': 'DENY',
    ...extra,
  };
}

// A plain pairing form with no coordination data, no stylesheet, and no
// script. GET /pair is a read route; POST /pair remains the only mutation.
function renderPairPage() {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="same-origin">
<title>Pair pien web</title>
</head>
<body>
<h1>Pair pien web</h1>
<p>Enter the one-time pairing code printed in the terminal that started the server.</p>
<form method="post" action="/pair">
<label>Pairing code <input type="text" name="code" autocomplete="off" autofocus></label>
<button type="submit">Pair</button>
</form>
</body>
</html>
`;
}

function authorityFor(host, port) {
  return host.includes(':') ? `[${host}]:${port}` : `${host}:${port}`;
}

// Read a request body with a hard byte ceiling. Oversized requests stop
// buffering immediately and reject so the caller can answer and close.
function readLimited(req, limit) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    let settled = false;
    const cleanup = () => {
      req.off('data', onData);
      req.off('end', onEnd);
      req.off('error', onError);
      req.off('aborted', onAbort);
    };
    const finish = (error, body) => {
      if (settled) return;
      settled = true;
      cleanup();
      if (error) reject(error);
      else resolve(body);
    };
    const onData = (chunk) => {
      size += chunk.length;
      if (size > limit) {
        req.pause();
        finish(Object.assign(new Error('Request body too large'), { code: 'E_TOO_LARGE' }));
        return;
      }
      chunks.push(chunk);
    };
    const onEnd = () => finish(null, Buffer.concat(chunks));
    const onError = (error) => finish(error);
    const onAbort = () => finish(Object.assign(new Error('Request aborted'), { code: 'E_ABORTED' }));
    req.on('data', onData);
    req.on('end', onEnd);
    req.on('error', onError);
    req.on('aborted', onAbort);
  });
}

/**
 * Start a loopback-only coordination web server with a one-time pairing
 * boundary. The injected `handleRead` runs only after a request presents the
 * session cookie, so unauthenticated callers can never observe read data.
 *
 * @param {object} options
 * @param {number} [options.port] TCP port, 0 for an ephemeral port.
 * @param {string} [options.host] Loopback address; defaults to 127.0.0.1.
 * @param {(req, res, context) => void|Promise<void>} options.handleRead
 *   Protected GET/HEAD handler. Only invoked for authenticated requests.
 * @param {() => number} [options.clock] Millisecond clock for code expiry.
 * @param {(info: {url: string, code: string}) => void} [options.notify]
 *   Called once after the listener starts with the URL and terminal code.
 * @param {number} [options.codeTtlMs] Override the code lifetime.
 * @param {(line: string) => void} [options.log] Access log sink. Lines contain
 *   only the method, path, and status, never headers or form values.
 * @returns {Promise<{server: import('node:http').Server, url: string,
 *   port: number, pairing: PairingState, close: () => Promise<void>}>}
 */
export async function startWebServer({
  port = 0,
  host = '127.0.0.1',
  handleRead,
  clock = () => Date.now(),
  notify = () => {},
  codeTtlMs = defaultCodeTtlMs,
  log = (line) => process.stderr.write(`${line}\n`),
} = {}) {
  if (typeof handleRead !== 'function') throw new TypeError('handleRead must be a function');
  // Loopback is not a security boundary between local processes, but the
  // pairing boundary still only ever listens on the IPv4 loopback address.
  if (host !== '127.0.0.1') throw new RangeError('host must be the loopback address 127.0.0.1');

  const pairing = new PairingState({ clock, codeTtlMs });
  let authority = null;

  const respond = (res, status, { headers = {}, body = '' } = {}) => {
    res.writeHead(status, securityHeaders(headers));
    res.end(body);
  };
  const reject = (res, status, allow) => {
    respond(res, status, { headers: allow ? { Allow: allow } : {} });
  };

  const server = createServer((req, res) => {
    const url = new URL(req.url ?? '/', `http://${authority ?? 'localhost'}`);
    res.on('finish', () => log(`${req.method} ${url.pathname} ${res.statusCode}`));
    handle(req, res, url).catch(() => {
      if (res.headersSent) res.destroy();
      else respond(res, 500);
    });
  });

  async function handle(req, res, url) {
    const badProxy = proxyHeaders.find((name) => req.headers[name] !== undefined);
    if (badProxy) return reject(res, 400);
    if (req.headers.host !== authority) return reject(res, 400);

    if (url.pathname === '/pair') {
      if (req.method === 'GET' || req.method === 'HEAD') {
        return respond(res, 200, {
          headers: { 'Content-Type': 'text/html; charset=utf-8' },
          body: renderPairPage(),
        });
      }
      if (req.method !== 'POST') return reject(res, 405, 'GET, HEAD, POST');
      return pair(req, res, url);
    }

    if (req.method !== 'GET' && req.method !== 'HEAD') return reject(res, 405, 'GET, HEAD');
    if (!pairing.authorize(req.headers.cookie)) {
      // The root URL is the documented entry point, so an unpaired visitor
      // is sent to the data-free form instead of a bare 401. Other protected
      // paths keep returning 401 so no read data can leak before pairing.
      if (url.pathname === '/') {
        return respond(res, 303, { headers: { Location: '/pair', 'Content-Length': '0' } });
      }
      return reject(res, 401);
    }

    for (const [name, value] of Object.entries(securityHeaders())) res.setHeader(name, value);
    await handleRead(req, res, { session: true, url });
  }

  async function pair(req, res, url) {
    // The code travels in the POST body only. Reject a query string so no
    // credential can end up in a URL that might be logged or shared.
    if (url.search) return reject(res, 400);
    if (req.headers.origin !== `http://${authority}`) return reject(res, 403);

    const contentType = (req.headers['content-type'] ?? '').toLowerCase();
    if (!contentType.startsWith('application/x-www-form-urlencoded')) return reject(res, 415);

    let body;
    try {
      body = await readLimited(req, formLimit);
    } catch (error) {
      const status = error.code === 'E_TOO_LARGE' ? 413 : 400;
      res.once('finish', () => req.destroy());
      return respond(res, status, { headers: { Connection: 'close' } });
    }

    const params = new URLSearchParams(body.toString('utf8'));
    const names = [...params.keys()];
    if (names.length !== 1 || names[0] !== 'code' || params.getAll('code').length !== 1) {
      return reject(res, 400);
    }

    const token = pairing.redeem(params.get('code'));
    if (!token) return reject(res, 403);

    res.setHeader('Set-Cookie', `${pairing.cookieName}=${token}; HttpOnly; SameSite=Strict; Path=/`);
    respond(res, 303, { headers: { Location: '/', 'Content-Length': '0' } });
  }

  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(port, host, () => {
      server.off('error', reject);
      resolve();
    });
  });

  const address = server.address();
  const boundPort = typeof address === 'object' && address ? address.port : port;
  authority = authorityFor(host, boundPort);
  const url = `http://${authority}/`;
  pairing.begin();

  try {
    notify({ url, code: pairing.code });
  } catch (error) {
    pairing.invalidate();
    await new Promise((resolve) => server.close(resolve));
    throw error;
  }

  let closed = false;
  return {
    server,
    url,
    port: boundPort,
    pairing,
    close: () => {
      if (closed) return Promise.resolve();
      closed = true;
      pairing.invalidate();
      return new Promise((resolve, reject) => {
        server.close((error) => (error ? reject(error) : resolve()));
        server.closeAllConnections?.();
      });
    },
  };
}
