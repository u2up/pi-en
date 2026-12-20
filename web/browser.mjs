import { loadSnapshot } from './snapshot.mjs';
import { startWebServer } from './server.mjs';
import {
  catalogKinds,
  issueStatusFilters,
  renderCatalog,
  renderError,
  renderItem,
  renderNotFound,
  renderOverview,
  renderRepo,
  stylesheet,
} from './views.mjs';

const htmlType = 'text/html; charset=utf-8';
const cssType = 'text/css; charset=utf-8';

function send(res, status, contentType, body) {
  res.writeHead(status, { 'Content-Type': contentType, 'Content-Length': Buffer.byteLength(body) });
  res.end(body);
}

// Decode a route segment exactly once. A malformed escape sequence or an
// encoded slash resolves to no match rather than a filesystem-like path.
function decodeSegment(segment) {
  try {
    return decodeURIComponent(segment);
  } catch {
    return null;
  }
}

function notFound(res, snapshot, message) {
  send(res, 404, htmlType, renderNotFound({ commit: snapshot.commit, message }));
}

function route(res, url, snapshot) {
  if (url.pathname === '/') return send(res, 200, htmlType, renderOverview(snapshot));
  if (url.pathname === '/style.css') return send(res, 200, cssType, stylesheet);

  const segments = url.pathname.split('/');
  if (segments.length === 3 && segments[0] === '') {
    const [, section, raw] = segments;
    const id = decodeSegment(raw);
    if (id !== null) {
      if (section === 'repos') {
        if (!snapshot.repos.has(id)) return notFound(res, snapshot, 'Unknown repository.');
        const statusFilter = url.searchParams.get('status');
        if (statusFilter !== null && !issueStatusFilters.has(statusFilter)) {
          return send(res, 400, htmlType, renderError('Unsupported status filter.'));
        }
        return send(res, 200, htmlType, renderRepo(snapshot, id, statusFilter));
      }
      if (section === 'items') {
        const item = snapshot.items.get(id);
        if (!item) return notFound(res, snapshot, 'Unknown item.');
        return send(res, 200, htmlType, renderItem(snapshot, item));
      }
      if (section === 'catalog') {
        if (!catalogKinds.has(id)) return notFound(res, snapshot, 'Unknown catalog.');
        return send(res, 200, htmlType, renderCatalog(snapshot, id));
      }
    }
  }
  return notFound(res, snapshot);
}

/**
 * Start the read-only HTML browser for one coordination checkout. The
 * snapshot is re-read from the committed HEAD on every page request, so a
 * reload shows a new commit without restarting the process, and no request
 * writes to Git or syncs.
 *
 * @param {object} options
 * @param {string} options.coordDir Coordination Git checkout to read.
 * @param {number} [options.port] TCP port, 0 for an ephemeral port.
 * @param {string} [options.host] Loopback address; defaults to 127.0.0.1.
 * @param {() => number} [options.clock] Millisecond clock for code expiry.
 * @param {number} [options.codeTtlMs] Override the pairing code lifetime.
 * @param {(info: {url: string, code: string}) => void} [options.notify]
 * @param {(line: string) => void} [options.log] Access log sink.
 * @returns {Promise<object>} The pairing server handle from startWebServer.
 */
export async function startBrowserApp({
  coordDir,
  port = 0,
  host = '127.0.0.1',
  clock,
  codeTtlMs,
  notify,
  log,
} = {}) {
  if (typeof coordDir !== 'string' || !coordDir.trim()) {
    throw new TypeError('coordDir must be a nonempty string');
  }
  const handleRead = async (req, res, { url }) => {
    let snapshot;
    try {
      snapshot = await loadSnapshot(coordDir);
    } catch {
      send(res, 500, htmlType, renderError('The coordination snapshot could not be read.'));
      return;
    }
    route(res, url, snapshot);
  };
  return startWebServer({ port, host, handleRead, clock, codeTtlMs, notify, log });
}
