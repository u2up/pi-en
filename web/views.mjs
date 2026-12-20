import MarkdownIt from 'markdown-it';

// Catalog route kinds map to the coordination item types they display. Keep
// the keys identical to the snapshot reader's catalog roots.
export const catalogKinds = new Map([
  ['requirements', ['functional-requirement', 'quality-requirement', 'constraint-requirement']],
  ['decisions', ['decision']],
  ['notes', ['note']],
  ['todos', ['todo']],
]);

// Issue statuses follow the reader's issue directories. Filters may group
// multiple statuses without adding a column to the overview.
const issueStatuses = ['open', 'claimed', 'blocked', 'done', 'closed'];
export const issueStatusFilters = new Map([
  ['not-closed', { label: 'not closed', matches: (item) => item.status !== 'closed' }],
  ...issueStatuses.map((status) => [status, { label: status, matches: (item) => item.status === status }]),
]);

const htmlEscapes = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };

/** Escape a value for HTML text and quoted attribute contexts. */
export function escapeHtml(value) {
  return String(value ?? '').replace(/[&<>"']/g, (character) => htmlEscapes[character]);
}

const schemePattern = /^([a-z][a-z0-9+.-]*):/i;

// Accept only relative same-origin references plus the ordinary remote link
// schemes. Reject protocol-relative URLs, control characters, and active
// schemes such as javascript:, data:, and vbscript:.
export function isSafeLink(value) {
  const url = String(value ?? '').trim();
  if (!url) return false;
  if (/[\u0000-\u0020\u007f]/.test(url)) return false;
  if (url.startsWith('//') || url.startsWith('\\')) return false;
  if (/^[./#?]/.test(url)) return true;
  const scheme = schemePattern.exec(url);
  if (!scheme) return true;
  return ['http', 'https', 'mailto'].includes(scheme[1].toLowerCase());
}

const markdown = new MarkdownIt({ html: false, linkify: false, typographer: false, breaks: false });
markdown.validateLink = isSafeLink;
// Never embed an image source. Coordination Markdown must not fetch remote
// assets, so render the alt text as inert escaped content instead.
markdown.renderer.rules.image = (tokens, index) => {
  const token = tokens[index];
  return escapeHtml(token.content || token.attrGet('alt') || '');
};

/** Render untrusted Markdown with raw HTML and remote embeds disabled. */
export function renderMarkdown(text) {
  if (text == null) return '';
  const source = String(text);
  if (!source.trim()) return '';
  return markdown.render(source);
}

const domainName = (snapshot) => snapshot.domain?.project || 'Unnamed domain';

function layout({ title, commit, domain, body }) {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="same-origin">
<title>${escapeHtml(title)}</title>
<link rel="stylesheet" href="/style.css">
</head>
<body>
<header class="site">
<nav>
<a href="/">Overview</a>
<a href="/catalog/requirements">Requirements</a>
<a href="/catalog/decisions">Decisions</a>
<a href="/catalog/notes">Notes</a>
<a href="/catalog/todos">TODOs</a>
</nav>
<p class="domain">${escapeHtml(domain?.project ?? 'Unnamed domain')}</p>
</header>
<main>
${body}
</main>
<footer class="site">
<p>Commit <code>${escapeHtml(commit)}</code></p>
</footer>
</body>
</html>
`;
}

function statusLabel(status) {
  return `<span class="label status-${escapeHtml(status)}">${escapeHtml(status)}</span>`;
}

function issueFlags(item) {
  const flags = [
    ['reviewed', item.reviewed, 'reviewed', 'unreviewed'],
    ['verified', item.verified, 'verified', 'unverified'],
  ];
  const labels = flags.map(([key, value, on, off]) =>
    `<span class="label ${value ? on : off}">${value ? on : off}</span>`);
  if (item.verification_blocked) labels.push('<span class="label verification-blocked">verification-blocked</span>');
  return labels.join(' ');
}

function issueCounts(items, repoId) {
  const counts = Object.fromEntries(issueStatuses.map((status) => [status, 0]));
  for (const item of items.values()) {
    if (item.type === 'issue' && item.repoId === repoId && item.status in counts) counts[item.status] += 1;
  }
  return counts;
}

function issueRows(snapshot, repoId) {
  return [...snapshot.items.values()]
    .filter((item) => item.type === 'issue' && item.repoId === repoId)
    .sort((a, b) => a.id.localeCompare(b.id));
}

function itemLink(item) {
  return `<a href="/items/${encodeURIComponent(item.id)}">${escapeHtml(item.id)}</a>`;
}

/** Overview page: domain, registered repositories, status counts, catalogs. */
export function renderOverview(snapshot) {
  const repos = [...snapshot.repos.keys()].sort((a, b) => a.localeCompare(b));
  const repoRows = repos.map((id) => {
    const repo = snapshot.repos.get(id);
    const counts = issueCounts(snapshot.items, id);
    return `<tr>
<td><a href="/repos/${encodeURIComponent(id)}">${escapeHtml(id)}</a></td>
<td>${escapeHtml(repo.status ?? 'active')}</td>
${issueStatuses.map((status) => `<td>${counts[status]}</td>`).join('')}
</tr>`;
  }).join('\n');
  const catalogRows = [...catalogKinds.keys()].map((kind) => {
    const types = catalogKinds.get(kind);
    const count = [...snapshot.items.values()].filter((item) => types.includes(item.type)).length;
    return `<li><a href="/catalog/${encodeURIComponent(kind)}">${escapeHtml(kind)}</a> (${count})</li>`;
  }).join('\n');
  const warnings = snapshot.warnings?.length
    ? `<h2>Warnings</h2><ul class="warnings">${snapshot.warnings.map((warning) =>
      `<li><code>${escapeHtml(warning.path)}</code>: ${escapeHtml(warning.reason)}</li>`).join('')}</ul>`
    : '';
  const body = `<h1>${escapeHtml(domainName(snapshot))}</h1>
<h2>Repositories</h2>
${repos.length ? `<table class="repos">
<thead><tr><th>Repository</th><th>Status</th>${issueStatuses.map((status) =>
    `<th>${escapeHtml(status)}</th>`).join('')}</tr></thead>
<tbody>${repoRows}</tbody>
</table>` : '<p class="empty">No repositories registered.</p>'}
<h2>Catalogs</h2>
<ul class="catalogs">${catalogRows}</ul>
${warnings}`;
  return layout({ title: domainName(snapshot), commit: snapshot.commit, domain: snapshot.domain, body });
}

/** Repository issue queue with a status filter and separate state labels. */
export function renderRepo(snapshot, repoId, statusFilter) {
  const repo = snapshot.repos.get(repoId);
  const repoUrl = `/repos/${encodeURIComponent(repoId)}`;
  const allIssues = issueRows(snapshot, repoId);
  const filterLinks = [
    `<a href="${repoUrl}">all</a>`,
    ...Array.from(issueStatusFilters, ([filter, { label, matches }]) =>
      `<a href="${repoUrl}?status=${filter}">${label} (${allIssues.filter(matches).length})</a>`),
  ].join(' | ');
  const selected = issueStatusFilters.get(statusFilter);
  const issues = selected ? allIssues.filter(selected.matches) : allIssues;
  const rows = issues.map((item) => `<tr>
<td>${itemLink(item)}</td>
<td>${escapeHtml(item.title)}</td>
<td>${statusLabel(item.status)}</td>
<td>${escapeHtml(item.owner ?? '')}</td>
<td>${issueFlags(item)}</td>
</tr>`).join('\n');
  const manifest = [
    ['Repository', repo.repo_id ?? repoId],
    ['Status', repo.status ?? 'active'],
    ['Aliases', Array.isArray(repo.aliases) && repo.aliases.length ? repo.aliases.join(', ') : ''],
    ['Remotes', Array.isArray(repo.remotes) && repo.remotes.length ? repo.remotes.join(', ') : ''],
  ].filter(([, value]) => value !== '' && value !== undefined && value !== null);
  const body = `<h1>Repository ${escapeHtml(repoId)}</h1>
<dl class="manifest">${manifest.map(([key, value]) =>
    `<dt>${escapeHtml(key)}</dt><dd>${escapeHtml(value)}</dd>`).join('')}</dl>
<p class="filters">Filter: ${filterLinks}</p>
${issues.length ? `<table class="issues">
<thead><tr><th>ID</th><th>Title</th><th>Status</th><th>Owner</th><th>Flags</th></tr></thead>
<tbody>${rows}</tbody>
</table>` : '<p class="empty">No issues match this filter.</p>'}`;
  return layout({
    title: `Repository ${repoId}`,
    commit: snapshot.commit,
    domain: snapshot.domain,
    body,
  });
}

function renderRefs(snapshot, refs) {
  if (!Array.isArray(refs) || !refs.length) return '';
  const entries = refs.map((ref) => {
    const repo = snapshot.repos.has(ref.repo)
      ? `<a href="/repos/${encodeURIComponent(ref.repo)}">${escapeHtml(ref.repo)}</a>`
      : `<span class="unresolved">${escapeHtml(ref.repo)}</span>`;
    return `<li>${repo} <code>${escapeHtml(ref.branch)}</code> <code>${escapeHtml(ref.commit)}</code></li>`;
  });
  return `<ul class="refs">${entries.join('')}</ul>`;
}

function renderRelated(snapshot, related) {
  if (!Array.isArray(related) || !related.length) return '';
  const entries = related.map((id) => (snapshot.items.has(id)
    ? `<a href="/items/${encodeURIComponent(id)}">${escapeHtml(id)}</a>`
    : `<span class="unresolved">${escapeHtml(id)}</span>`));
  return `<p class="related">Related: ${entries.join(', ')}</p>`;
}

function renderHistory(snapshot, item) {
  const events = Array.isArray(item.events) ? item.events : [];
  const messages = Array.isArray(item.messages) ? item.messages : [];
  if (!events.length && !messages.length) return '<p class="empty">No history.</p>';
  const byId = new Map(messages.map((message) => [message.id, message]));
  const shown = new Set();
  const entries = [];
  for (const event of events) {
    const message = event.message != null ? byId.get(event.message) : undefined;
    if (message) shown.add(message.id);
    const actor = event.actor
      ? `${escapeHtml(event.actor.id)}${event.actor.role ? ` (${escapeHtml(event.actor.role)})` : ''}`
      : '';
    entries.push(`<li class="event" id="event-${escapeHtml(event.id)}">
<header>
${statusLabel(event.type)}
<span class="event-at">${escapeHtml(event.at ?? '')}</span>
<span class="event-actor">${actor}</span>
${event.owner != null ? `<span class="event-owner">owner ${escapeHtml(event.owner)}</span>` : ''}
<span class="event-id">${escapeHtml(event.id)}</span>
</header>
${renderRefs(snapshot, event.implementation_refs)}
${message ? `<div class="message" id="message-${escapeHtml(message.id)}">${renderMarkdown(message.body)}</div>` : ''}
</li>`);
  }
  for (const message of messages) {
    if (shown.has(message.id)) continue;
    entries.push(`<li class="event"><div class="message" id="message-${escapeHtml(message.id)}">${renderMarkdown(message.body)}</div></li>`);
  }
  return `<ul class="history">${entries.join('\n')}</ul>`;
}

/** Typed item detail with metadata, Markdown body, history, and links. */
export function renderItem(snapshot, item) {
  const metadata = [
    ['Type', item.type],
    ['Status', item.status],
    ['Owner', item.owner],
    ['Category', item.category],
    ['Priority', item.priority],
    ['Testable', item.testable === undefined || item.testable === null ? '' : String(item.testable)],
    ['Testability note', item.testability_note],
    ['Repository', item.repoId],
    ['Path', item.path],
  ].filter(([, value]) => value !== undefined && value !== null && value !== '');
  const repoLink = item.repoId && snapshot.repos.has(item.repoId)
    ? `<p class="repo-link">Repository: <a href="/repos/${encodeURIComponent(item.repoId)}">${escapeHtml(item.repoId)}</a></p>`
    : '';
  const body = `<h1>${escapeHtml(item.title)}</h1>
<p class="item-id">${escapeHtml(item.id)}</p>
<dl class="metadata">${metadata.map(([key, value]) =>
    `<dt>${escapeHtml(key)}</dt><dd>${escapeHtml(value)}</dd>`).join('')}</dl>
${repoLink}
${renderRelated(snapshot, item.related)}
<section class="body">${renderMarkdown(item.body)}</section>
<section class="history-section">
<h2>History</h2>
${renderHistory(snapshot, item)}
</section>`;
  return layout({
    title: item.title,
    commit: snapshot.commit,
    domain: snapshot.domain,
    body,
  });
}

/** Domain catalog page for requirements, decisions, notes, or TODOs. */
export function renderCatalog(snapshot, kind) {
  const types = catalogKinds.get(kind);
  const items = [...snapshot.items.values()]
    .filter((item) => types.includes(item.type))
    .sort((a, b) => a.id.localeCompare(b.id));
  const rows = items.map((item) => `<tr>
<td>${itemLink(item)}</td>
<td>${escapeHtml(item.type)}</td>
<td>${statusLabel(item.status)}</td>
<td>${escapeHtml(item.title)}</td>
</tr>`).join('\n');
  const body = `<h1>${escapeHtml(kind)}</h1>
${items.length ? `<table class="catalog">
<thead><tr><th>ID</th><th>Type</th><th>Status</th><th>Title</th></tr></thead>
<tbody>${rows}</tbody>
</table>` : '<p class="empty">No items.</p>'}`;
  return layout({ title: kind, commit: snapshot.commit, domain: snapshot.domain, body });
}

/** Safe not-found page that never reflects an arbitrary path or record. */
export function renderNotFound({ commit, message = 'Not found.' }) {
  const body = `<h1>Not found</h1><p>${escapeHtml(message)}</p>`;
  return layout({ title: 'Not found', commit, body });
}

/** Generic error page without internal detail. */
export function renderError(message) {
  const body = `<h1>Error</h1><p>${escapeHtml(message)}</p>`;
  return layout({ title: 'Error', commit: null, body });
}

export const stylesheet = `:root { color-scheme: light dark; }
body { font-family: system-ui, sans-serif; margin: 0 auto; max-width: 64rem; padding: 1rem; line-height: 1.5; }
header.site, footer.site { border-bottom: 1px solid currentColor; margin-bottom: 1rem; }
footer.site { border-top: 1px solid currentColor; border-bottom: none; margin-top: 2rem; }
nav a { margin-right: 0.75rem; }
table { border-collapse: collapse; width: 100%; }
th, td { border: 1px solid currentColor; padding: 0.25rem 0.5rem; text-align: left; }
.label { display: inline-block; border: 1px solid currentColor; border-radius: 0.5rem; padding: 0 0.4rem; font-size: 0.85em; }
.verification-blocked { font-weight: bold; }
.unresolved { text-decoration: line-through; }
.history { list-style: none; padding-left: 0; }
.event { border-left: 2px solid currentColor; margin-bottom: 0.75rem; padding-left: 0.75rem; }
.event header > * { margin-right: 0.5rem; }
dl.metadata, dl.manifest { display: grid; grid-template-columns: max-content 1fr; gap: 0 1rem; }
dl dt { font-weight: bold; }
.warnings { color: firebrick; }
`;
