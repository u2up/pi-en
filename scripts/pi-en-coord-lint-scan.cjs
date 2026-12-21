'use strict';

const fs = require('node:fs');
const { spawnSync } = require('node:child_process');
const { homedir } = require('node:os');

// Bash resolves the checkout and repo selection, then runs the separate
// coverage helper. Only counts go to stdout; diagnostics stream to stderr in
// the same order as in the original linter.
const [allRepos, explicitRepo, strict, warnLegacy, bash] = process.argv.slice(2);
// Latin-1 strings here represent bytes, not text in a particular locale.
// Keep paths and the selected repo off argv so they retain the same raw bytes
// as filenames and YAML IDs, regardless of the host's character encoding.
const [projectRoot, selectedRepo, activeScripts] = fs.readFileSync(0, 'latin1').split('\0');
const bytes = value => Buffer.from(value, 'latin1');
let failures = 0;
let warnings = 0;
function fail(message) {
  process.stderr.write(bytes(`pi-en-coord-lint: FAIL: ${message}\n`));
  failures++;
}
function warn(message) {
  process.stderr.write(bytes(`pi-en-coord-lint: WARN: ${message}\n`));
  warnings++;
}

const itemDirs = ['issues', 'requirements', 'todos', 'decisions', 'notes'];
const generatedId = /^[A-Z0-9]+-[A-Z0-9]{1,4}-[0-9]{8}-[0-9]{6}-[0-9]{3}$/;
const behaviorId = /^[A-Z0-9]+-BHV-[0-9]{8}-[0-9]{6}-[0-9]{3}$/;
const importMarker = /Imported[ \t\r\f\v]+(from|requirement)|REQUIREMENTS\.md|USE_CASES\.md|source_refs:/i;
const posixImportMarker = String.raw`Imported[[:space:]]+(from|requirement)|REQUIREMENTS\.md|USE_CASES\.md|source_refs:`;
const yamlSuffix = /\.ya?ml$/;
const asciiSpace = /[ \t\r\f\v]/;
const leadingSpace = /^[ \t\r\f\v]*/;
const trailingSpace = /[ \t\r\f\v]*$/;
const trim = value => value.replace(leadingSpace, '').replace(trailingSpace, '');
const nonAscii = /[\x80-\xff]/;
const baseName = file => file.slice(file.lastIndexOf('/') + 1);
const cLocale = category => ['C', 'POSIX'].includes(
  process.env.LC_ALL || process.env[category] || process.env.LANG || 'C',
);
const byteRegex = cLocale('LC_COLLATE') && cLocale('LC_CTYPE');

// The original checks use POSIX ranges and grep's locale-specific case
// folding. Batch each predicate over distinct lines, keeping the raw bytes
// as keys. The C/POSIX locale needs no subprocess for these checks.
function matchingLines(values, regex, posixPattern = regex.source) {
  const lines = [...new Set(values)];
  if (!lines.length || byteRegex) return new Set(lines.filter(line => regex.test(line)));
  const input = bytes(lines.join('\n') + '\n');
  const result = spawnSync('grep', [regex.ignoreCase ? '-aiE' : '-aE', posixPattern], {
    input, maxBuffer: input.length + 65536,
  });
  if (result.status === 1) return new Set();
  if (result.status !== 0) throw result.error ?? new Error(`grep failed: ${result.stderr}`);
  return new Set(result.stdout.toString('latin1').slice(0, -1).split('\n'));
}

// Bash EREs can disagree with the host's grep on ranges and with its sed
// on whitespace. Use the wrapper's Bash and repo validator for both batches.
function bashPredicates(repoNames, flows) {
  const repos = [...new Set(repoNames)];
  const lists = [...new Set(flows)];
  const inputs = [...repos.map(id => `r${id}`), ...lists.map(flow => `f${flow}`)];
  if (!inputs.length) return { repoIds: new Set(), emptyFlows: new Set() };
  // NUL frames preserve byte identity and delimit values without evaluating
  // them as shell code. Bash variables themselves cannot contain NUL.
  const input = bytes(inputs.map(value => value.replaceAll('\0', '') + '\0').join(''));
  const result = spawnSync(bash, ['-c', `
    declare -F coord_repo_id_is_valid >/dev/null || exit 1
    while IFS= read -r -d '' entry; do
      if case "$entry" in
        r*) coord_repo_id_is_valid "\${entry:1}" ;;
        f*) [[ "\${entry:1}" =~ ,[[:space:]]*(,|$) ]] ;;
      esac; then printf 1; else printf 0; fi
    done
  `], { input, maxBuffer: inputs.length + 65536 });
  if (result.status !== 0 || result.stdout.length !== inputs.length) {
    throw result.error ?? new Error(`Bash lint predicates failed: ${result.stderr}`);
  }
  return {
    repoIds: new Set(repos.filter((_, i) => result.stdout[i] === 0x31)),
    emptyFlows: new Set(lists.filter((_, i) => result.stdout[repos.length + i] === 0x31)),
  };
}
function transformLines(lines, tool, args, maxExpansion = 1) {
  if (!lines.length) return [];
  const input = bytes(lines.join('\n') + '\n');
  const result = spawnSync(tool, args, { input, maxBuffer: input.length * maxExpansion + 65536 });
  if (result.status !== 0) throw result.error ?? new Error(`${tool} failed: ${result.stderr}`);
  return result.stdout.toString('latin1').slice(0, -1).split('\n');
}
const sedLines = (lines, script, maxExpansion) => transformLines(lines, 'sed', ['-E', script], maxExpansion);
function recaseLines(lines, upper) {
  if (cLocale('LC_CTYPE')) {
    return upper ? lines.map(line => line.replace(/[a-z]/g, c => c.toUpperCase()))
      : lines.map(line => line.replace(/[A-Z]/g, c => c.toLowerCase()));
  }
  // tr's byte-oriented case conversion can still depend on LC_CTYPE
  // (e.g. it doesn't turn ASCII I into i in a Turkish UTF-8 locale).
  const classes = ['[:upper:]', '[:lower:]'];
  return transformLines(lines, 'tr', upper ? classes.reverse() : classes);
}

function entries(dir) {
  try {
    return fs.readdirSync(bytes(dir), { withFileTypes: true, encoding: 'buffer' });
  } catch {
    // Like find with stderr suppressed: missing or unreadable directories do
    // not contribute entries. Do not follow symlinks when walking the tree.
    return [];
  }
}
function* walkFiles(root, suffix) {
  const dirs = [root];
  while (dirs.length) {
    const dir = dirs.pop();
    for (const entry of entries(dir)) {
      const name = entry.name.toString('latin1');
      const file = `${dir}/${name}`;
      if (entry.isDirectory()) dirs.push(file);
      if (entry.isFile() && suffix.test(name)) yield file;
    }
  }
}
function isFile(file) {
  try { return fs.statSync(bytes(file)).isFile(); } catch { return false; }
}
function isDirectory(file) {
  try { return fs.lstatSync(bytes(file)).isDirectory(); } catch { return false; }
}
function inventory() {
  const repos = isDirectory('repos')
    ? entries('repos').filter(entry => entry.isDirectory()).map(entry => `repos/${entry.name.toString('latin1')}`)
    : [];
  const roots = [...itemDirs];
  for (const repo of repos) {
    for (const entry of entries(repo)) {
      const name = entry.name.toString('latin1');
      if (entry.isDirectory() && itemDirs.includes(name)) roots.push(`${repo}/${name}`);
    }
  }
  const items = [];
  for (const root of roots) {
    if (isDirectory(root)) {
      for (const file of walkFiles(root, yamlSuffix)) items.push(file);
    }
  }
  const testDir = `${projectRoot}/tests/items`;
  const tests = isDirectory(testDir) ? [...walkFiles(testDir, /\.sh$/)] : [];
  return { repos, items, tests };
}
function orderFiles(groups) {
  if (cLocale('LC_COLLATE')) {
    for (const group of groups) group.sort();
    return;
  }
  // Preserve the host sort's collation outside the C locale. Use one batch
  // for all disjoint inventories, not a subprocess per directory or file.
  const owners = new Map(groups.flatMap(group => group.map(file => [file, group])));
  if (!owners.size) return;
  const input = bytes([...owners.keys()].join('\0') + '\0');
  const sorted = spawnSync('sort', ['-z'], { input, maxBuffer: input.length + 65536 });
  if (sorted.status !== 0) throw sorted.error ?? new Error(`sort failed: ${sorted.stderr}`);
  for (const group of groups) group.length = 0;
  for (const file of sorted.stdout.toString('latin1').slice(0, -1).split('\0')) owners.get(file).push(file);
}

// Match coord_trim's POSIX whitespace rules. Outside the C locale, batch
// the values through the same sed expression; JS \s uses a different class.
// One call handles all fields, regardless of inventory size.
function trimScalars(values) {
  const inputs = [...new Set(values)];
  const outputs = cLocale('LC_CTYPE') || !inputs.some(value => nonAscii.test(value))
    ? inputs.map(trim)
    : sedLines(inputs, 's/^[[:space:]]+//; s/[[:space:]]+$//');
  return new Map(inputs.map((value, i) => [value, outputs[i]]));
}
// The unquoted ~ case pattern in coord_yaml_unquote expands to HOME, so a
// bare ~ is historically a literal scalar, not a null marker.
const nullScalars = new Set(['', 'null', 'Null', 'NULL', Buffer.from(homedir()).toString('latin1')]);
function unquote(value) {
  if (nullScalars.has(value)) return '';
  if (value.length >= 2 && value.startsWith("'") && value.endsWith("'")) {
    return value.slice(1, -1).replace(/''/g, "'");
  }
  if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) return value.slice(1, -1);
  return value;
}
function topLevelFields(lines, awkSpace) {
  const fields = new Map();
  lines.forEach((line, i) => {
    const match = /^([^:]+):(.*)$/s.exec(line);
    if (match && !asciiSpace.test(match[1][0]) && !fields.has(match[1])) {
      const start = match[1].length + 1;
      const syntax = (awkSpace.get(line) ?? line).slice(start);
      fields.set(match[1], { value: match[2].slice(syntax.match(leadingSpace)[0].length), line: i });
    }
  });
  return fields;
}
function scalarFields(lines, awkSpace, frontmatterOnly) {
  // Match coord_item_value/coord_frontmatter_value, not general YAML: plain
  // top-level keys, or the initial --- block, first occurrence wins. Keep
  // literal inline comments and double-quoted escapes in scalar values.
  if (lines[0] !== '---') return topLevelFields(frontmatterOnly ? [] : lines, awkSpace);
  const end = lines.indexOf('---', 1);
  return topLevelFields(lines.slice(1, end === -1 ? undefined : end), awkSpace);
}

const types = new Map([
  ['issue', 'issues ISS'],
  ['functional-requirement', 'requirements FRQ functional'],
  ['quality-requirement', 'requirements QRQ quality'],
  ['constraint-requirement', 'requirements CRQ constraint'],
  ['requirement', 'requirements REQ'],
  ['todo', 'todos TODO'],
  ['decision', 'decisions DEC'],
  ['note', 'notes NOTE'],
].map(([type, info]) => {
  const [dir, code, requirementClass] = info.split(' ');
  return [type, { dir, code, requirementClass }];
}));
const aliases = new Map([
  ['issue', 'issues'],
  ['functional-requirement', 'functional functionals frq frqs'],
  ['quality-requirement', 'quality qualities qrq qrqs'],
  ['constraint-requirement', 'constraint constraints crq crqs'],
  ['requirement', 'requirements req reqs'],
  ['todo', 'todos'],
  ['decision', 'decisions dec'],
  ['note', 'notes'],
].flatMap(([canonical, names]) => {
  const req = types.get(canonical).requirementClass;
  if (req) names += ` ${req}-req ${req}-reqs ${req}_req ${req}_reqs ${canonical}s ${req}_requirement ${req}_requirements`;
  return [canonical, ...names.split(' ')].map(name => [name, canonical]);
}));
const codeAliases = new Map([
  ['issues', 'issue'], ['functional-requirements', 'functional-requirement'],
  ['quality-requirements', 'quality-requirement'], ['constraint-requirements', 'constraint-requirement'],
  ['requirements', 'requirement'], ['req', 'requirement'], ['reqs', 'requirement'],
  ['todos', 'todo'], ['decisions', 'decision'], ['dec', 'decision'], ['notes', 'note'],
]);
function normalizeTypes(values) {
  const names = [...new Set(values)];
  const unknown = names.filter(name => !aliases.has(name));
  // The old test-path helper canonicalized the fallback name again too.
  if (unknown.length && !unknown.includes('item')) unknown.push('item');
  const sanitized = byteRegex
    ? unknown.map(name => name.replace(/[^a-z0-9._-]+/g, '-').replace(/^-+|-+$/g, '').replace(/-+/g, '-'))
    : sedLines(unknown, 's/[^a-z0-9._-]+/-/g; s/^-+//; s/-+$//; s/-+/-/g');
  const canonicalByName = new Map(unknown.map((name, i) => [name, sanitized[i] || 'item']));
  const canonicalize = name => aliases.get(name) ?? canonicalByName.get(name);
  const knownCode = type => types.get(codeAliases.get(type) ?? type)?.code;
  const customTypes = [...new Set(names.map(canonicalize).filter(type => !knownCode(type)))];
  const upper = recaseLines(customTypes, true);
  const codes = byteRegex ? upper.map(name => name.replace(/[^A-Z0-9]+/g, ''))
    : sedLines(upper, 's/[^A-Z0-9]+//g');
  const customCodes = new Map(customTypes.map((type, i) => [type, codes[i].slice(0, 4) || 'ITEM']));
  return new Map(names.map(name => {
    const canonical = canonicalize(name);
    // A sanitized name can become an alias on the second canonicalization.
    const dirType = canonicalize(canonical) ?? canonical;
    return [name, {
      canonical,
      code: knownCode(canonical) ?? customCodes.get(canonical),
      dir: types.get(dirType)?.dir ?? (dirType.endsWith('s') ? dirType : `${dirType}s`),
    }];
  }));
}
function bool(value) {
  if (['yes', 'true', '1'].includes(value)) return 'yes';
  if (['no', 'false', '0'].includes(value)) return 'no';
  return '';
}
const inactive = status => status === 'closed' || status === 'superseded';

// Use separate byte-aligned whitespace views for the original awk and sed
// checks: on non-Nix hosts, the two tools may classify U+3000 differently.
// Each tool marks all distinct non-ASCII lines in one batch. Replace the
// marked runs with ASCII spaces of the same byte length so offsets still
// index raw input and list entries can be diagnosed verbatim.
function localeSpaceLines(records, tool) {
  const lines = new Set();
  if (!cLocale('LC_CTYPE')) {
    for (const record of records) {
      for (const line of record.lines) {
        if (nonAscii.test(line)) lines.add(line);
      }
    }
  }
  if (!lines.size) return new Map();
  const raw = [...lines];
  // Protect the marker byte and NUL (some awks split records on NUL).
  const input = raw.map(line => line.replace(/[\0\x01]/g, char => char === '\0' ? '\x01n' : '\x01r'));
  const marked = tool === 'awk'
    ? transformLines(input, 'awk', [String.raw`{ gsub(/[[:space:]]+/, "\001s&\001e"); print }`], 5)
    : sedLines(input, 's/[[:space:]]+/\x01s&\x01e/g', 5);
  return new Map(raw.map((line, i) => [line, marked[i].replace(/\x01([nr])|\x01s([^\x01]*)\x01e/g,
    (_match, escaped, run) => escaped ? (escaped === 'n' ? '\0' : '\x01') : ' '.repeat(run.length))]));
}
function hasBody(lines) {
  let body = false;
  for (const line of lines) {
    if (/^body:[ \t\r\f\v]*\|-/.test(line)) body = true;
    else if (line && !asciiSpace.test(line[0])) body = false;
    else if (body && trim(line)) return true;
  }
  return false;
}
function hasSourceRefs(lines) {
  let refs = false;
  for (const line of lines) {
    if (/^source_refs:[ \t\r\f\v]*$/.test(line)) refs = true;
    else if (/^[^ \t\r\f\v-]/.test(line)) refs = false;
    else if (refs && /^[ \t\r\f\v]*-[ \t\r\f\v]*[^ \t\r\f\v]/.test(line)) return true;
  }
  return false;
}
function sliceView({ raw, syntax }, start, end) {
  return { raw: raw.slice(start, end), syntax: syntax.slice(start, end) };
}
function joinViews(views, separator) {
  return { raw: views.map(view => view.raw).join(separator), syntax: views.map(view => view.syntax).join(separator) };
}
function splitView(view, separator) {
  let start = 0;
  return view.syntax.split(separator).map(part => {
    const end = start + part.length;
    const piece = sliceView(view, start, end);
    start = end + separator.length;
    return piece;
  });
}
function relatedBehaviors(lines, awkLines, sedSpace, field) {
  if (!field) return { refs: [] };
  const sedViewAt = i => ({ raw: lines[i], syntax: sedSpace.get(lines[i]) ?? lines[i] });
  const keyEnd = 'related_behaviors:'.length;
  const valueOffset = line => keyEnd + line.slice(keyEnd).match(leadingSpace)[0].length;
  const header = sedViewAt(field.line);
  const first = sliceView(header, valueOffset(header.syntax));
  let flow = [first];
  if (first.syntax.startsWith('[')) {
    // sed detects the list, but awk collects it (even on a single line).
    // They need not agree on which headers have a bracket after whitespace.
    flow = [];
    let start = -1;
    for (let i = 0; i < awkLines.length; i++) {
      const line = awkLines[i];
      if (/^related_behaviors:[ \t\r\f\v]*\[/.test(line)) start = i;
      if (start === -1 || !line.includes(']')) continue;
      flow.push(sliceView(sedViewAt(start), valueOffset(awkLines[start])));
      for (let j = start + 1; j <= i; j++) flow.push(sedViewAt(j));
      break;
    }
  }
  const stripped = joinViews(flow.map(view => sliceView(view, 0, view.syntax.search(/^#|[ \t\r\f\v]+#|$/))), '\n');
  const value = sliceView(stripped, 0, stripped.syntax.search(/\n*$/));
  let entries;
  let flatFlow;
  if (value.syntax && value.syntax !== '[]') {
    if (!value.syntax.startsWith('[') || !value.syntax.endsWith(']')) return { problem: 'related_behaviors must be a YAML list' };
    const inner = sliceView(value, 1, -1);
    const flat = joinViews(splitView(inner, '\n').filter(view => trim(view.syntax)), ' ');
    if (!trim(flat.syntax)) return { refs: [] };
    flatFlow = flat.raw;
    entries = splitView(flat, ',');
  } else {
    entries = [];
    let inList = false;
    for (let i = 0; i < lines.length; i++) {
      const line = awkLines[i];
      if (/^related_behaviors:[ \t\r\f\v]*(#.*)?$/s.test(line)) {
        inList = true;
        continue;
      }
      if (/^[^ \t\r\f\v#]/.test(line)) inList = false;
      if (!inList) continue;
      const entry = /^[ \t\r\f\v]*-[ \t\r\f\v]*/.exec(line);
      if (entry) {
        const start = entry[0].length;
        const end = start + line.slice(start).search(/[ \t\r\f\v]+#|$/);
        entries.push(sliceView(sedViewAt(i), start, end));
        continue;
      }
      // awk's default NF only uses space and tab as field separators here.
      if (/[^ \t]/.test(lines[i]) && !/^[ \t\r\f\v]*#/.test(line)) {
        return { problem: 'related_behaviors must contain only list entries' };
      }
    }
    // The old command substitution removes trailing empty output lines.
    while (entries.length > 1 && entries.at(-1).raw === '') entries.pop();
    if (!entries.length) entries.push({ raw: '', syntax: '' });
  }
  return { flatFlow, refs: entries.map(({ raw, syntax }) => {
    const start = syntax.match(leadingSpace)[0].length;
    const ref = raw.slice(start, syntax.search(trailingSpace));
    if (ref.length >= 2 && ((ref.startsWith('"') && ref.endsWith('"')) ||
      (ref.startsWith("'") && ref.endsWith("'")))) return ref.slice(1, -1);
    return ref;
  }) };
}

function readRecord(file) {
  let lines = [];
  let readError;
  try {
    lines = fs.readFileSync(bytes(file), 'latin1').split('\n');
  } catch (error) {
    readError = error.code;
  }
  return { file, lines, readError };
}
function parseFields(record, awkSpace, manifest = false) {
  const { lines } = record;
  record.fields = topLevelFields(lines, awkSpace);
  record.scalars = manifest || lines[0] === '---' ? scalarFields(lines, awkSpace, manifest) : record.fields;
}
function normalizeScalars(records) {
  const values = new Set(['']);
  for (const { scalars } of records) {
    for (const { value } of scalars.values()) values.add(value);
  }
  const decoded = trimScalars(values);
  const quoted = [];
  for (const [raw, trimmed] of decoded) {
    const value = unquote(trimmed);
    if (value && value !== trimmed) quoted.push(value);
    decoded.set(raw, value);
  }
  // Checks for required fields trim once more inside quoted values, without
  // changing their spelling for comparisons (e.g. active requirement keys).
  const trimmedQuoted = trimScalars(quoted);
  return {
    get: (record, name) => decoded.get(record.scalars.get(name)?.value ?? ''),
    blank: value => value === '' || trimmedQuoted.get(value) === '',
  };
}
const caseFields = ['type', 'testable', 'reviewed', 'verified', 'integration_required', 'integration_landed'];
function readItem(record, scalar, awkSpace, sedSpace, lower, typeFacts) {
  const { file, lines, fields, readError } = record;
  const awkLines = awkSpace.size ? lines.map(line => awkSpace.get(line) ?? line) : lines;
  const get = name => scalar.get(record, name);
  const type = get('type');
  const facts = typeFacts.get(lower.get(type));
  const { canonical } = facts;
  const requirement = types.get(canonical)?.requirementClass;
  const issue = canonical === 'issue' || canonical === 'issues';
  return {
    file, type, requirement, issue, readError, ...facts,
    id: get('id'), status: get('status'),
    reviewed: bool(lower.get(get('reviewed'))), verified: bool(lower.get(get('verified'))),
    integrationRequired: bool(lower.get(get('integration_required'))),
    integrationLanded: bool(lower.get(get('integration_landed'))),
    testable: bool(lower.get(get('testable'))), note: get('testability_note'),
    key: get('requirement_key'), requirementClass: get('requirement_class'),
    kind: get('requirement_kind'), domain: get('domain'),
    stem: baseName(file).replace(/\.yaml$/, '').replace(/\.yml$/, ''),
    repo: /^repos\/([^/]+)\//.exec(file)?.[1],
    fields, hasBody: hasBody(awkLines),
    importLines: requirement && !hasSourceRefs(awkLines) ? lines : [],
    behaviors: relatedBehaviors(lines, awkLines, sedSpace, fields.get('related_behaviors')),
  };
}
function indexItems(items, scalar, generatedIds) {
  const byId = new Map();
  const byStem = new Map();
  const byKey = new Map();
  for (const item of items) {
    if (item.readError) fail(`${item.file} could not be read (${item.readError})`);
    const { id, stem, key } = item;
    if (id) {
      if (byId.has(id)) item.duplicateIdentity = id;
      else byId.set(id, item);
    }
    // Preserve the original ID-first lookup (including the stem fallback
    // when the later record already duplicates an ID).
    if (byStem.has(stem) && !item.duplicateIdentity) item.duplicateIdentity = id || stem;
    else byStem.set(stem, item);
    if (item.requirement && !inactive(item.status) && !scalar.blank(key) && !generatedIds.has(key)) {
      if (byKey.has(key)) item.duplicateKey = true;
      else byKey.set(key, item);
    }
  }
  return { byId, byStem };
}

const manifests = new Map();
function validateManifest(dir, record, scalar, repoIds) {
  const repo = baseName(dir);
  if (!repoIds.has(repo)) return fail(`${dir} has invalid repo id directory name`);
  if (!record) return fail(`${dir} is missing REPO.md`);
  const { file, readError } = record;
  if (readError) fail(`${file} could not be read (${readError})`);
  const id = scalar.get(record, 'repo_id');
  const status = scalar.get(record, 'status') || 'active';
  manifests.set(repo, { id, status });
  if (!id) fail(`${file} is missing repo_id`);
  else {
    if (!repoIds.has(id)) fail(`${file} has invalid repo_id ${id}`);
    if (id !== repo) fail(`${file} repo_id ${id} does not match directory ${repo}`);
  }
  if (!['active', 'inactive', 'retired'].includes(status)) fail(`${file} has invalid status ${status}`);
}

const testProbes = new Map();
function expectedTest(item, id) {
  return `${projectRoot}/tests/items/${item.dir}/${id}.sh`;
}
function probeTest(file) {
  if (!testProbes.has(file)) {
    let result = 'missing';
    if (isFile(file)) {
      result = 'not-executable';
      try {
        fs.accessSync(bytes(file), fs.constants.X_OK);
        result = 'executable';
      } catch { /* Treat inaccessible tests like Bash -x. */ }
    }
    testProbes.set(file, result);
  }
  return testProbes.get(file);
}
function validateIssue(item, repoIds) {
  const { file, fields, status, repo } = item;
  if (!fields.has('current')) fail(`${file} issue item is missing current history pointer`);
  if (!fields.has('events')) fail(`${file} issue item is missing events history`);
  if (!fields.has('messages')) fail(`${file} issue item is missing messages history`);
  if (repo) {
    if (!repoIds.has(repo)) fail(`${file} is under invalid repo id ${repo}`);
    else {
      const facts = manifests.get(repo);
      if (!facts) fail(`${file} is under unregistered repo id ${repo}`);
      else {
        if (facts.id !== repo) fail(`${file} repo manifest id ${facts.id} does not match ${repo}`);
        if (facts.status !== 'active') fail(`${file} is under non-active repo id ${repo} (status: ${facts.status})`);
      }
    }
  } else if (file.startsWith('issues/')) {
    (process.env.PI_EN_COORD_LINT_ROOT_ISSUES === 'fail' ? fail : warn)(`${file} uses root issues/ during repo-scope migration`);
  }
  const dirStatus = ['open', 'blocked', 'done', 'closed'].find(dir =>
    file.startsWith(`issues/${dir}/`) || (file.startsWith('repos/') && file.includes(`/issues/${dir}/`, 6)));
  if (!dirStatus) fail(`${file} issue item is not under a valid issues status directory`);
  else if (status !== dirStatus && !(dirStatus === 'open' && status === 'claimed')) {
    fail(`${file} status ${status} does not match issues/${dirStatus}`);
  }
  if (strict === '1' && status !== 'done' && status !== 'closed') fail(`${file} is not done or closed (status: ${status})`);
  if (status === 'closed') {
    if (item.reviewed !== 'yes') fail(`${file} is closed but reviewed is not true`);
    if (item.verified !== 'yes') fail(`${file} is closed but verified is not true`);
    if (item.integrationRequired === 'yes' && item.integrationLanded !== 'yes') {
      fail(`${file} is closed but integration has not landed`);
    }
  }
}
function validateItem(item, scalar, { generatedIds, behaviorIds, importMarkers, repoIds }) {
  const { file, id, type, canonical, status, fields, requirement } = item;
  if (!id) fail(`${file} is missing id`);
  if (!type) fail(`${file} is missing type`);
  if (!status) fail(`${file} is missing status`);
  if (fields.has('issue_type')) fail(`${file} uses legacy issue_type metadata; use category`);
  if (item.behaviors.problem) fail(`${file} ${item.behaviors.problem}`);
  for (const ref of item.behaviors.refs ?? []) {
    if (!behaviorIds.has(ref)) fail(`${file} related_behaviors entry has invalid BHV ID shape: ${ref}`);
  }
  if (item.duplicateIdentity) fail(`${file} duplicates item id ${item.duplicateIdentity}`);

  if (generatedIds.has(id)) {
    if (item.stem !== id) fail(`${file} filename stem must equal new-format id ${id}`);
    const code = id.split('-')[1];
    if (code !== item.code) fail(`${file} id type code ${code} does not match type ${type} (${item.code})`);
  } else if (warnLegacy === '1') warn(`${file} uses legacy item id ${id}`);

  if (requirement) {
    if (!file.startsWith('requirements/')) fail(`${file} requirement item must live under the root requirements directory`);
    if (scalar.blank(item.key)) fail(`${file} requirement item is missing requirement_key`);
    else if (generatedIds.has(item.key)) fail(`${file} requirement_key ${item.key} looks like a generated coordination item id; use a stable public requirement key`);
    else if (item.duplicateKey) fail(`${file} duplicates active requirement_key ${item.key}`);
    if (scalar.blank(item.kind)) fail(`${file} requirement item is missing requirement_kind`);
    if (scalar.blank(item.domain)) fail(`${file} requirement item is missing domain`);
    if (item.requirementClass !== requirement) fail(`${file} requirement_class ${item.requirementClass} does not match type ${type}`);
  } else if (canonical === 'requirement') {
    fail(`${file} uses removed generic requirement type; use functional-requirement, quality-requirement, or constraint-requirement`);
  } else if (canonical === 'todo' && !file.startsWith('todos/')) {
    fail(`${file} todo item must live under the root todos directory`);
  }
  if (requirement || canonical === 'todo') {
    const kind = requirement ? 'requirement' : 'todo';
    if (!item.hasBody) fail(`${file} ${kind} item is missing non-empty top-level body`);
    for (const history of ['current', 'events', 'messages']) {
      if (fields.has(history)) fail(`${file} ${kind} item must not contain top-level ${history} history`);
    }
  }
  if (item.issue) validateIssue(item, repoIds);
  if (!item.testable) fail(`${file} must declare testable: yes or testable: no`);
  else if (item.testable === 'yes') {
    if (!item.issue || !item.repo || item.repo === selectedRepo) {
      const test = expectedTest(item, id);
      const result = probeTest(test);
      if (result === 'missing') fail(`${file} is testable but missing ${test}`);
      else if (result === 'not-executable') fail(`${test} must be executable`);
    }
  } else if (scalar.blank(item.note)) fail(`${file} has testable: no but no testability_note`);
  if (item.importLines.some(line => importMarkers.has(line))) fail(`${file} is an imported requirement but has no source_refs entries`);
}
function validateTest(file, byId, byStem) {
  const id = baseName(file).slice(0, -3);
  const item = byId.get(id) ?? byStem.get(id);
  if (!item) return fail(`${file} does not match any coordination item id`);
  if (item.issue && item.repo && (selectedRepo ? item.repo !== selectedRepo : !(allRepos === '1' && explicitRepo === '0'))) {
    return fail(`${file} matches repo-scoped item outside selected repo; use --repo-id for that implementation repo`);
  }
  const expected = expectedTest(item, id);
  if (file !== expected) fail(`${file} must live at ${expected}`);
}

function readChunk(fd, buffer) {
  let length = 0;
  while (length < buffer.length) {
    const count = fs.readSync(fd, buffer, length, buffer.length - length, null);
    if (!count) break;
    length += count;
  }
  return length;
}

function scriptsDiffer(vendored, installed) {
  const statOptions = { bigint: true, throwIfNoEntry: false };
  const vendoredStat = fs.statSync(vendored, statOptions);
  if (!vendoredStat?.isFile()) return false;
  const installedStat = fs.statSync(installed, statOptions);
  if (!installedStat?.isFile()) return false;
  if (vendoredStat.size !== installedStat.size) return true;

  // Compare equal-sized copies without allocating memory proportional to size.
  const leftChunk = Buffer.alloc(64 * 1024);
  const rightChunk = Buffer.alloc(leftChunk.length);
  let left, right;
  try {
    left = fs.openSync(vendored, 'r');
    right = fs.openSync(installed, 'r');
    for (;;) {
      const n = readChunk(left, leftChunk);
      const m = readChunk(right, rightChunk);
      if (n !== m || !leftChunk.subarray(0, n).equals(rightChunk.subarray(0, m))) return true;
      if (n < leftChunk.length) return false;
    }
  } finally {
    if (right !== undefined) fs.closeSync(right);
    if (left !== undefined) fs.closeSync(left);
  }
}

function checkVendoredScripts() {
  if (!activeScripts) return;
  const report = process.env.PI_EN_COORD_LINT_VENDORED_SCRIPTS === 'fail' ? fail : warn;
  const scripts = `${projectRoot}/scripts`;
  // Probe known helper names even when the project directory is not listable.
  const names = entries(activeScripts).map(entry => entry.name.toString('latin1'))
    .filter(name => name.startsWith('pi-en-coord-')).sort();
  for (const name of names) {
    try {
      if (!scriptsDiffer(bytes(`${scripts}/${name}`), bytes(`${activeScripts}/${name}`))) continue;
    } catch {
      // An inaccessible path or read error prevents a reliable comparison.
      continue;
    }
    report(`vendored scripts/${name} differs from active Pi-en scripts in ${activeScripts}`);
  }
}

const { repos, items: files, tests } = inventory();
orderFiles([repos, files, tests]);
for (const removed of ['WORKSPACE.md', 'workspace', 'projects']) {
  if (fs.existsSync(removed)) fail(`${removed} uses a removed legacy coordination layout; use root item directories`);
}
const manifestRecords = new Map();
for (const dir of repos) {
  const file = `${dir}/REPO.md`;
  if (isFile(file)) manifestRecords.set(dir, readRecord(file));
}
const itemRecords = files.map(file => readRecord(file));
const records = [...manifestRecords.values(), ...itemRecords];
const awkSpace = localeSpaceLines(records, 'awk');
for (const record of manifestRecords.values()) parseFields(record, awkSpace, true);
for (const record of itemRecords) parseFields(record, awkSpace);
const scalar = normalizeScalars(records);
const repoNames = repos.map(baseName);
for (const record of manifestRecords.values()) repoNames.push(scalar.get(record, 'repo_id'));
const sedSpace = localeSpaceLines(itemRecords.filter(record => record.fields.has('related_behaviors')), 'sed');
const caseValues = [...new Set(itemRecords.flatMap(record => caseFields.map(name => scalar.get(record, name))))];
const lowered = recaseLines(caseValues, false);
const lower = new Map(caseValues.map((value, i) => [value, lowered[i]]));
const typeFacts = normalizeTypes(itemRecords.map(record => lower.get(scalar.get(record, 'type'))));
const items = itemRecords.map(record => readItem(record, scalar, awkSpace, sedSpace, lower, typeFacts));
const { repoIds, emptyFlows } = bashPredicates(repoNames, items.flatMap(({ behaviors }) =>
  behaviors.flatFlow === undefined ? [] : [behaviors.flatFlow]));
for (const dir of repos) validateManifest(dir, manifestRecords.get(dir), scalar, repoIds);
for (const item of items) {
  // Bash reported one empty-reference diagnostic and skipped the rest of
  // the list when its empty-entry predicate matched.
  if (emptyFlows.has(item.behaviors.flatFlow)) item.behaviors.refs = [''];
}
const generatedIds = matchingLines(items.flatMap(item => [item.id, item.key]), generatedId);
const behaviorIds = matchingLines(items.flatMap(item => item.behaviors.refs ?? []), behaviorId);
const importMarkers = matchingLines(items.flatMap(item => item.importLines), importMarker, posixImportMarker);
const { byId, byStem } = indexItems(items, scalar, generatedIds);
const checks = { generatedIds, behaviorIds, importMarkers, repoIds };
for (const item of items) validateItem(item, scalar, checks);
for (const test of tests) validateTest(test, byId, byStem);
checkVendoredScripts();
console.log(`${failures} ${warnings} ${items.length}`);
