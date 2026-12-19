import { execFile } from 'node:child_process';
import { isAlias, isMap, isScalar, isSeq, parseDocument, visit } from 'yaml';

const roots = ['PROJECT.md', 'repos', 'requirements', 'decisions', 'notes', 'todos'];
const catalogTypes = new Map([
  ['requirements', ['functional-requirement', 'quality-requirement', 'constraint-requirement']],
  ['decisions', ['decision']], ['notes', ['note']], ['todos', ['todo']],
]);
const issueDirectories = new Map([
  ['open', ['open', 'claimed']], ['blocked', ['blocked']],
  ['done', ['done']], ['closed', ['closed']],
]);
const issueFlagKeys = ['reviewed', 'verified', 'verification_blocked'];
const itemTypeCodes = {
  issue: 'ISS', 'functional-requirement': 'FRQ', 'quality-requirement': 'QRQ',
  'constraint-requirement': 'CRQ', todo: 'TODO', decision: 'DEC', note: 'NOTE',
};
const historyIdPattern = /^[a-z0-9][a-z0-9._-]*$/i;
const generatedIdPattern = /^[A-Z0-9]+-([A-Z0-9]{1,4})-[0-9]{8}-[0-9]{6}-[0-9]{3}$/;
const repoPattern = /^[a-z][a-z0-9._-]*[a-z0-9]$/;
const oidPattern = /^(?:[a-f0-9]{40}|[a-f0-9]{64})$/;
// The coordination ref writer requires exactly 40 hex digits, even when
// the coordination checkout itself uses 64-digit Git object IDs.
const implementationCommitPattern = /^[a-f0-9]{40}$/i;
const recordBytes = 256 * 1024;
const batchBytes = 32 * 1024 * 1024;
const recordCount = 10_000;

function gitReader(cwd) {
  const env = { ...process.env, GIT_NO_LAZY_FETCH: '1', GIT_ALLOW_PROTOCOL: '' };
  // Use this checkout even when the caller exports repository overrides.
  for (const key of ['GIT_COMMON_DIR', 'GIT_OBJECT_DIRECTORY', 'GIT_ALTERNATE_OBJECT_DIRECTORIES']) {
    delete env[key];
  }
  return (args, maxBuffer, input) => new Promise((resolve, reject) => {
    const child = execFile('git', ['--git-dir=.git', '--no-replace-objects', '--no-optional-locks', ...args], {
      cwd, env, maxBuffer, encoding: 'buffer', timeout: 30_000,
    }, (error, stdout) => {
      if (error) reject(new Error(`Unable to read coordination snapshot with git ${args[0]}`));
      else resolve(stdout);
    });
    // Git may exit early on a failed read; the callback and batch framing
    // below check the actual result rather than relying on stdin completion.
    child.stdin.on('error', () => {});
    child.stdin.end(input);
  });
}

function treeEntries(tree) {
  const entries = [];
  for (const line of tree.toString('utf8').split('\0')) {
    if (!line) continue;
    const tab = line.indexOf('\t');
    const path = line.slice(tab + 1);
    const [mode, type, oid] = line.slice(0, tab).split(' ');
    if (!['100644', '100755'].includes(mode) || type !== 'blob' || path.includes('\ufffd')) continue;
    if (!oidPattern.test(oid)) throw new Error('Invalid coordination Git tree entry');
    entries.push({ path, oid });
  }
  return entries;
}

const blobRequests = (entries) => entries.map(({ oid }) => `${oid}\n`).join('');

async function readRecords(git, entries, warnings, consume) {
  if (entries.length > recordCount) throw new Error('Coordination snapshot exceeds the record count limit');
  if (!entries.length) return;
  // Only inspect sizes for entries selected by the caller. A partial clone
  // need not have any of the blobs outside the supported paths.
  const metadataLineBytes = 64 + ' blob '.length + 20 + 1; // OID, uint64 size, newline.
  const metadata = await git(['cat-file', '--batch-check'], entries.length * metadataLineBytes, blobRequests(entries));
  const lines = metadata.toString('ascii').split('\n');
  if (lines.pop() !== '' || lines.length !== entries.length) throw new Error('Invalid coordination Git blob metadata');
  const readable = [];
  for (const [i, entry] of entries.entries()) {
    const match = /^([a-f0-9]+) blob ([0-9]+)$/.exec(lines[i]);
    if (match?.[1] !== entry.oid) throw new Error('Invalid coordination Git blob metadata');
    const size = Number(match[2]);
    if (size <= recordBytes) readable.push({ ...entry, size });
    else warnings.push({ path: entry.path, reason: 'Record exceeds 256 KiB' });
  }
  if (!readable.length) return;
  const expectedBytes = readable.reduce((sum, { oid, size }) => sum + size + oid.length + String(size).length + 8, 0);
  if (expectedBytes > batchBytes) {
    throw new Error('Coordination snapshot exceeds the record batch limit');
  }
  const output = await git(['cat-file', '--batch'], expectedBytes, blobRequests(readable));
  let offset = 0;
  for (const entry of readable) {
    const { path, oid, size } = entry;
    const header = `${oid} blob ${size}\n`;
    const start = offset + header.length;
    const end = start + size;
    if (output.toString('ascii', offset, start) !== header || output[end] !== 10) {
      throw new Error('Invalid coordination Git blob response');
    }
    offset = end + 1;
    try {
      consume(entry, output.subarray(start, end));
    } catch (error) {
      if (!(error instanceof InvalidRecord)) throw error;
      warnings.push({ path, reason: error.message });
    }
  }
  if (offset !== output.length) throw new Error('Invalid coordination Git blob response');
}

class InvalidRecord extends Error {}

function requireRecord(condition, reason) {
  if (!condition) throw new InvalidRecord(reason);
}

const isString = (value) => typeof value === 'string';
const nonempty = (value) => isString(value) && value.trim().length > 0;
const isHistoryId = (value) => isString(value) && historyIdPattern.test(value);
// Explicit import IDs need not be slugs. Keep them as single, printable
// filename segments; generated IDs are checked separately in makeItem.
const isItemId = (value) => nonempty(value) && value === value.trim() && value !== '.' && value !== '..' &&
  !/[\/\\\p{Cc}\p{Cs}\p{Zl}\p{Zp}]/u.test(value);
const isObject = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);

const mapField = (map, key) => isMap(map) ? map.get(key, true) : undefined;
const sequenceItems = (node) => isSeq(node) ? node.items : [];

function preserveText(node, { allowNullLabel = false } = {}) {
  if (!isScalar(node) || node.type !== 'PLAIN') return;
  // Writers can emit labels such as 0007, true, or null without quotes.
  // Only treat null as a label where allowed; blank and ~ remain null.
  if (typeof node.value === 'number' || typeof node.value === 'boolean' ||
      (allowNullLabel && node.value === null && /^(?:null|Null|NULL)$/.test(node.source))) {
    node.value = node.source;
  }
}

function preserveTextFields(map, keys, options) {
  for (const key of keys) preserveText(mapField(map, key), options);
}

function preserveCoordText(root) {
  // Allow the literal null only in label positions where writers can emit
  // it as text. Optional metadata, including roles and owners, stays null.
  const labels = { allowNullLabel: true };
  preserveTextFields(root, ['id', 'type', 'title', 'owner', 'category', 'status', 'priority', 'testability_note']);
  preserveTextFields(root, ['project', 'repo_id', 'requirement_key'], labels);
  const itemKey = mapField(root, 'item_key');
  // Generated item keys are uppercase; a legacy `item_key: null` is unset.
  preserveText(itemKey, { allowNullLabel: itemKey?.source === 'NULL' });
  for (const key of ['related', 'aliases', 'remotes', 'domain_generated_files']) {
    for (const node of sequenceItems(mapField(root, key))) preserveText(node, labels);
  }
  preserveTextFields(mapField(root, 'current'), ['event', 'message']);
  for (const event of sequenceItems(mapField(root, 'events'))) {
    preserveTextFields(event, ['id', 'type', 'at', 'message', 'owner']);
    const actor = mapField(event, 'actor');
    preserveTextFields(actor, ['id'], labels);
    preserveTextFields(actor, ['role']);
    for (const ref of sequenceItems(mapField(event, 'implementation_refs'))) {
      preserveTextFields(ref, ['repo', 'branch'], labels);
      preserveTextFields(ref, ['commit']);
    }
  }
  for (const message of sequenceItems(mapField(root, 'messages'))) preserveTextFields(message, ['id', 'event']);
}

function preserveLiteralItemId(root, yaml, stem) {
  const node = mapField(root, 'id');
  const plainWithComment = isScalar(node) && node.type === 'PLAIN' && node.comment != null;
  const flowCollection = (isSeq(node) || isMap(node)) && node.flow;
  if (!plainWithComment && !flowCollection) return;
  const [start, end] = node.range;
  const lineStart = yaml.lastIndexOf('\n', start - 1) + 1;
  const newline = yaml.indexOf('\n', start);
  const lineEnd = newline < 0 ? yaml.length : newline;
  // coord-new writes literal `id: ${id}`. A comment or flow collection is
  // part of the ID only when the complete writer line matches the filename.
  if (end <= lineEnd && (!plainWithComment || /^[ \t]*#/.test(yaml.slice(end, lineEnd))) &&
      yaml.slice(lineStart, lineEnd).replace(/\r$/, '') === `id: ${stem}`) {
    root.set('id', stem);
  }
}

function flagSpelling(node, key, yaml) {
  if (node == null || (isScalar(node) && node.value === null)) return null;
  // Preserve the single-line spelling that the CLI examines rather than
  // YAML's decoded value (e.g. 01 and 1e0 both decode to 1).
  // An empty string represents an unsupported spelling, not a missing flag.
  if (!isScalar(node) || node.comment != null) return '';
  const [start, end] = node.range;
  const lineStart = yaml.lastIndexOf('\n', start - 1) + 1;
  if (yaml.slice(lineStart, start).trimEnd() !== `${key}:`) return '';
  const spelling = yaml.slice(start, end);
  return node.type === 'QUOTE_SINGLE' || node.type === 'QUOTE_DOUBLE' ? spelling.slice(1, -1) : spelling;
}

function parseRecord(bytes, { markdown, issue = false, stem }) {
  let text;
  try {
    text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
  } catch {
    throw new InvalidRecord('Record is not UTF-8');
  }
  let yaml = text;
  let body;
  if (markdown) {
    const frontmatter = /^---\r?\n([\s\S]*?)^---\r?$(?:\n|$)/m.exec(text);
    requireRecord(frontmatter?.index === 0, 'Missing Markdown frontmatter');
    yaml = frontmatter[1];
    body = text.slice(frontmatter[0].length);
  }
  let data;
  let testable = null;
  try {
    const doc = parseDocument(yaml, { schema: 'core', stringKeys: true, prettyErrors: false });
    requireRecord(isMap(doc.contents) && !doc.errors.length && !doc.warnings.length, 'Invalid or ambiguous YAML mapping');
    visit(doc, (_key, node, parents) => {
      requireRecord(parents.length <= 40, 'YAML nesting is too deep');
      requireRecord(!isAlias(node) && !node?.tag, 'YAML aliases and explicit tags are not supported');
      if (node?.key) {
        requireRecord(!['__proto__', 'constructor', 'prototype', '<<'].includes(node.key.value), 'Unsupported YAML mapping key');
      }
    });
    preserveCoordText(doc.contents);
    if (stem !== undefined) {
      preserveLiteralItemId(doc.contents, yaml, stem);
      testable = flagSpelling(mapField(doc.contents, 'testable'), 'testable', yaml);
    }
    data = doc.toJS({ maxAliasCount: 0 });
    if (issue) {
      for (const key of issueFlagKeys) data[key] = flagSpelling(mapField(doc.contents, key), key, yaml);
    }
  } catch (error) {
    if (error instanceof InvalidRecord) throw error;
    throw new InvalidRecord('Invalid or excessively nested YAML');
  }
  if (body !== undefined) data.body ??= body;
  requireRecord(data.body == null || isString(data.body), 'Invalid record body');
  return { data, testable };
}

function manifestKind(path) {
  if (path === 'PROJECT.md') return 'domain';
  const [root, repoId = '', file, ...rest] = path.split('/');
  if (root === 'repos' && repoPattern.test(repoId) && !repoId.includes('..') && file === 'REPO.md' && !rest.length) {
    return 'repo';
  }
}

function itemLocation(path, repos) {
  const parts = path.split('/');
  const file = parts.at(-1);
  const stem = /^(.+)\.(ya?ml|md)$/.exec(file)?.[1];
  if (!stem) return;
  const [root, repoId, issues, state] = parts;
  if (parts.length === 2 && catalogTypes.has(root)) return { stem, repoId: null, types: catalogTypes.get(root) };
  if (parts.length === 5 && root === 'repos' && repos.has(repoId) && issues === 'issues' && issueDirectories.has(state)) {
    return { stem, repoId, types: ['issue'], states: issueDirectories.get(state) };
  }
}

function canonicalType(type) {
  if (!isString(type)) return;
  const key = type.toLowerCase();
  const requirement = /^(functional|quality|constraint)(?:[-_](?:req|requirement)s?)?$/.exec(key)?.[1];
  if (requirement) return `${requirement}-requirement`;
  const aliases = { issues: 'issue', todos: 'todo', notes: 'note', decisions: 'decision', dec: 'decision',
    functionals: 'functional-requirement', qualities: 'quality-requirement', constraints: 'constraint-requirement',
    frq: 'functional-requirement', frqs: 'functional-requirement',
    qrq: 'quality-requirement', qrqs: 'quality-requirement', crq: 'constraint-requirement', crqs: 'constraint-requirement' };
  return Object.hasOwn(aliases, key) ? aliases[key] : key;
}

function coordinationFlag(spelling, reason) {
  if (spelling === null) return null;
  const flag = spelling.toLowerCase();
  if (['true', 'yes', '1'].includes(flag)) return true;
  requireRecord(['false', 'no', '0'].includes(flag), reason);
  return false;
}

function validateHistory(item, requiresHistory) {
  if (requiresHistory) {
    requireRecord(item.current?.event != null && item.current?.message != null &&
      item.events != null && item.messages != null, 'Generated issue is missing required history');
  }
  const historyIds = { events: new Set(), messages: new Set() };
  for (const [key, ids] of Object.entries(historyIds)) {
    if (item[key] == null) continue;
    requireRecord(Array.isArray(item[key]), 'Invalid event or message history');
    for (const entry of item[key]) {
      requireRecord(isObject(entry) && isHistoryId(entry.id) && !ids.has(entry.id), 'Invalid or duplicate history ID');
      ids.add(entry.id);
      if (key === 'messages') {
        requireRecord(isString(entry.body) && (entry.event == null || isHistoryId(entry.event)), 'Invalid history message');
      } else {
        requireRecord(nonempty(entry.type) && (entry.message == null || isHistoryId(entry.message)) &&
          (entry.at == null || isString(entry.at)), 'Invalid history event');
        if (entry.actor != null) {
          requireRecord(isObject(entry.actor) && nonempty(entry.actor.id) &&
            (entry.actor.role == null || isString(entry.actor.role)), 'Invalid history actor');
        }
        if (entry.implementation_refs != null) {
          requireRecord(Array.isArray(entry.implementation_refs) && entry.implementation_refs.every((ref) =>
            isObject(ref) && nonempty(ref.repo) && nonempty(ref.branch) &&
            isString(ref.commit) && implementationCommitPattern.test(ref.commit)), 'Invalid implementation references');
        }
      }
    }
  }
  requireRecord(item.current == null || (isObject(item.current) &&
    [item.current.event, item.current.message].every((ref) => ref == null || isHistoryId(ref))), 'Invalid current history links');
  const resolves = (ref, key) => ref == null || historyIds[key].has(ref);
  requireRecord(resolves(item.current?.event, 'events') && resolves(item.current?.message, 'messages'),
    'Unresolved current history link');
  requireRecord((item.events ?? []).every(({ message }) => resolves(message, 'messages')), 'Unresolved event message link');
  requireRecord((item.messages ?? []).every(({ event }) => resolves(event, 'events')), 'Unresolved message event link');

  // Legacy records may omit pointers. When a pair is specified, all ways
  // of naming it (including current) must agree on one event and one message.
  const messagesByEvent = new Map();
  const eventsByMessage = new Map();
  const link = (event, message) => {
    if (event == null || message == null) return;
    requireRecord((messagesByEvent.get(event) ?? message) === message &&
      (eventsByMessage.get(message) ?? event) === event, 'Contradictory history links');
    messagesByEvent.set(event, message);
    eventsByMessage.set(message, event);
  };
  link(item.current?.event, item.current?.message);
  for (const { id, message } of item.events ?? []) link(id, message);
  for (const { id, event } of item.messages ?? []) link(event, id);

  if (requiresHistory) {
    // Lifecycle writers append paired entries and advance current to the
    // last event. The list order is authoritative, not the timestamp text.
    requireRecord(item.events.every(({ message }) => message != null) &&
      item.messages.every(({ event }) => event != null), 'Generated issue history entries must be linked in both directions');
    const latest = item.events.at(-1);
    requireRecord(latest && item.current.event === latest.id && item.current.message === latest.message,
      'Current history must point to the last event and its message');
    requireRecord(item.events.every(({ at, actor }) => nonempty(at) && actor != null),
      'Generated issue event is missing its time or actor');
  }
}

function makeItem(data, id, path, { stem, repoId, types, states }, testableSpelling) {
  const code = generatedIdPattern.exec(id)?.[1];
  const generated = code !== undefined;
  requireRecord(id === stem || (!generated && !generatedIdPattern.test(stem)), 'Item ID does not match its filename');
  const type = canonicalType(data.type);
  requireRecord(types.includes(type), 'Item type does not match its catalog');
  requireRecord(!Object.hasOwn(data, 'issue_type'), 'Unsupported legacy issue_type metadata');
  requireRecord(!generated || code === itemTypeCodes[type], 'Item ID type code does not match its type');
  const testable = coordinationFlag(testableSpelling, 'Invalid testability declaration');
  requireRecord(!generated || testable !== null, 'Generated item is missing a testability declaration');
  requireRecord(testable !== false || nonempty(data.testability_note), 'Non-testable item must have a nonempty testability note');
  requireRecord(!generated || data.status != null, 'Generated item is missing a status');
  requireRecord(data.status == null || nonempty(data.status), 'Invalid item status');
  requireRecord(['title', 'owner', 'category'].every((key) => data[key] == null || isString(data[key])), 'Invalid item text metadata');
  requireRecord(data.related == null || (Array.isArray(data.related) && data.related.every(isItemId)), 'Invalid related item IDs');
  if (type === 'todo' || type.endsWith('-requirement')) {
    // parseRecord also supplies the body of legacy Markdown items.
    requireRecord(nonempty(data.body), 'Requirement or TODO must have a nonempty body');
    requireRecord(!['current', 'events', 'messages'].some((key) => Object.hasOwn(data, key)),
      'Requirement or TODO must not contain workflow history');
  } else {
    validateHistory(data, generated && type === 'issue');
  }
  const status = data.status ?? 'unknown';
  const item = { ...data, id, type, status, repoId, path };
  item.title = data.title || /^# (.+)$/m.exec(data.body ?? '')?.[1] || '(untitled)';
  if (states) {
    requireRecord(states.includes(status), 'Issue status does not match its directory');
    for (const key of issueFlagKeys) item[key] = coordinationFlag(data[key], 'Invalid issue flag') ?? false;
    requireRecord(status !== 'closed' || (item.reviewed && item.verified), 'Closed issue must be reviewed and verified');
  }
  return item;
}

/**
 * Read one committed coordination checkout, without syncing or consulting its
 * worktree. `domain` and the values in `repos` (by repo ID) and `items` (by
 * item ID) are parsed metadata, not trusted HTML. Issues are scoped to repos
 * with valid manifests; catalogs are direct children of the domain roots.
 * An absent/invalid PROJECT.md yields a null domain. Warnings contain paths
 * and fixed reasons, not YAML.
 *
 * Unlike the writer's line-based candidate guard, the reader checks parsed
 * YAML structure, generated filenames and history links, and duplicate IDs.
 * It accepts any nonempty Markdown body string, including legacy frontmatter
 * records, rather than requiring the writer's `|-` layout. Legacy catalogs
 * may omit status; schema-less legacy records may use a filename ID, and
 * legacy history may omit links. Unresolved related-item IDs stay visible.
 * YAML must be bounded and unambiguous: writer spelling is retained for
 * textual labels, and flow/comment-like IDs need filename corroboration.
 */
export async function loadSnapshot(coordDir) {
  if (!nonempty(coordDir)) throw new Error('A coordination checkout directory is required');
  const git = gitReader(coordDir);
  let commit;
  try {
    commit = (await git(['rev-parse', '--verify', 'HEAD^{commit}'], 1024)).toString('ascii').trim();
    if (!oidPattern.test(commit)) throw new Error('Invalid commit ID');
  } catch {
    throw new Error('Coordination checkout has no readable HEAD commit');
  }

  const warnings = [];
  const repos = new Map();
  const items = new Map();
  let domain = null;
  const tree = await git(['ls-tree', '-rz', '--full-tree', commit, '--', ...roots], 8 * 1024 * 1024);
  const entries = treeEntries(tree);
  await readRecords(git, entries.filter(({ path }) => manifestKind(path)), warnings, ({ path }, bytes) => {
    const { data } = parseRecord(bytes, { markdown: true });
    requireRecord(data.item_key == null || nonempty(data.item_key), 'Invalid manifest item key');
    if (path === 'PROJECT.md') {
      requireRecord(nonempty(data.project), 'Missing or invalid domain project');
      domain = data;
    } else {
      const repoId = path.split('/')[1];
      requireRecord(data.repo_id === repoId, 'Repository ID does not match its manifest path');
      requireRecord(data.status == null || nonempty(data.status), 'Invalid repository status');
      for (const key of ['aliases', 'remotes', 'domain_generated_files']) {
        const value = data[key];
        requireRecord(value == null || (Array.isArray(value) && value.every(nonempty)), 'Invalid repository manifest list');
      }
      repos.set(repoId, { ...data, status: data.status ?? 'active' });
    }
  });
  if (!domain && !warnings.some(({ path }) => path === 'PROJECT.md')) {
    warnings.push({ path: 'PROJECT.md', reason: 'Missing domain manifest' });
  }

  const candidates = entries.flatMap((entry) => {
    const location = itemLocation(entry.path, repos);
    return location ? [{ ...entry, location }] : [];
  });
  const seen = new Map();
  await readRecords(git, candidates, warnings, ({ path, location }, bytes) => {
    const { data, testable } = parseRecord(bytes, {
      markdown: path.endsWith('.md'), issue: Boolean(location.states), stem: location.stem,
    });
    const legacyFallback = data.schema == null && !generatedIdPattern.test(location.stem);
    const id = data.id ?? (legacyFallback ? location.stem : undefined);
    requireRecord(isItemId(id), 'Missing or invalid item ID');
    if (seen.has(id)) {
      items.delete(id);
      const firstPath = seen.get(id);
      if (firstPath) warnings.push({ path: firstPath, reason: 'Duplicate item ID' });
      seen.set(id, null);
      throw new InvalidRecord('Duplicate item ID');
    }
    seen.set(id, path);
    items.set(id, makeItem(data, id, path, location, testable));
  });
  return { commit, domain, repos, items, warnings };
}
