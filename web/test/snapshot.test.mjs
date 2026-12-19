import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { loadSnapshot } from '../snapshot.mjs';

const scripts = fileURLToPath(new URL('../../scripts/', import.meta.url));
const realGit = execFileSync('bash', ['-c', 'command -v git'], { encoding: 'utf8' }).trim();
const alphaIssue = 'repos/alpha/issues/open/alpha-issue.yaml';
const betaId = 'SNAP-ISS-20261219-130000-001';
const betaIssue = `repos/beta/issues/done/${betaId}.yaml`;
const notePath = 'notes/legacy-note.md';
const actor = { id: 'dev', role: 'developer' };
const refs = [
  { repo: 'beta', branch: '2026', commit: 'a'.repeat(40) },
  { repo: 'beta', branch: '0007', commit: '0'.repeat(39) + '7' },
  { repo: 'beta', branch: 'true', commit: 'Bb'.repeat(20) },
  { repo: 'beta', branch: 'null', commit: 'c'.repeat(40) },
];

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'pien snapshot ; '));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const git = (...args) => execFileSync(realGit, args, { cwd: dir, encoding: 'utf8' }).trim();
  git('init', '-q');
  git('config', 'user.name', 'Snapshot Fixture');
  git('config', 'user.email', 'snapshot@example.invalid');
  git('config', 'core.hooksPath', '/dev/null');
  git('config', 'commit.gpgsign', 'false');
  const write = (path, contents, options) => {
    mkdirSync(dirname(join(dir, path)), { recursive: true });
    writeFileSync(join(dir, path), contents, options);
  };
  const commit = (afterAdd) => {
    git('add', '--all');
    afterAdd?.();
    git('commit', '-qm', 'Commit snapshot fixture');
    return git('rev-parse', 'HEAD');
  };
  return { dir, git, write, commit };
}

function issue(id, title, status) {
  return `schema: coordination-item/v1\nid: ${id}\ntype: issue\nstatus: ${status}\ntitle: '${title}'\n`;
}

function seed({ write }) {
  write('PROJECT.md', '---\nproject: snapshot-domain\nitem_key: SNAP\n---\n# Snapshot domain\n');
  write('repos/alpha/REPO.md', '---\nrepo_id: alpha\nstatus: active\naliases: [old-alpha]\n---\n# Alpha repo\n');
  write('repos/beta/REPO.md', '---\nrepo_id: beta\nstatus: retired\n---\n# Beta repo\n');
  write(alphaIssue, issue('alpha-issue', 'Claimed issue', 'claimed') + 'owner: dev\n');
  const refYaml = execFileSync('bash', ['-c', `
. "$1/pi-en-coord-lib.sh"
shift
for ref; do coord_write_implementation_ref_yaml '      ' "$ref"; done
`, 'snapshot-refs', scripts, ...refs.map(({ repo, branch, commit }) => `${repo}:${branch}@${commit}`)], { encoding: 'utf8' });
  write(betaIssue, issue(betaId, 'Done issue', 'done') + `owner: dev
testable: yes
testability_note: null
reviewed: yes
verified: 0
verification_blocked: true
related: [alpha-issue, legacy-note, missing-item]
current: { event: evt-2, message: msg-2 }
events:
  - id: evt-1
    type: opened
    at: 2026-12-19T12:00:00Z
    actor: { id: dev, role: developer }
    message: msg-1
  - id: evt-2
    type: done
    at: 2026-12-19T13:00:00Z
    actor: { id: dev, role: developer }
    message: msg-2
    implementation_refs:
${refYaml}messages:
  - id: msg-1
    event: evt-1
    body: Opened.
  - id: msg-2
    event: evt-2
    body: |-
      Done with **evidence**.
`);
  for (const [id, type] of [['frq', 'functional_reqs'], ['qrq', 'quality-requirement'], ['crq', 'constraint-requirement']]) {
    write(`requirements/${id}.yml`, `id: ${id}\ntype: ${type}\nstatus: active\ntitle: ${id} title\nbody: Fixture body.\n`);
  }
  write('decisions/decision.yaml', 'id: decision\ntype: decision\nstatus: accepted\ntitle: Decision title\n', { mode: 0o755 });
  write(notePath, '---\ntype: note\nstatus: active\n---\n# Legacy note\n\nMarkdown body: café.\n');
  write('todos/todo.yaml', 'id: todo\ntype: todo\nstatus: open\ntitle: TODO title\nbody: TODO body.\n');
}

function coord(dir, command, ...args) {
  const env = { ...process.env, PATH: `${scripts}:${process.env.PATH}`, LC_ALL: 'C' };
  delete env.PI_EN_COORD_LIB;
  return execFileSync(join(scripts, 'pien'), ['coord', command, '--coord-dir', dir, ...args], { cwd: dir, env, encoding: 'utf8' });
}

function rows(items, issueRows) {
  return items.map(({ repoId, id, status, title, reviewed, verified }) => {
    const columns = [id, status, title];
    if (issueRows) {
      columns.unshift(repoId);
      if (status === 'done') columns[3] += ` (reviewed:${reviewed}, verified:${verified})`;
    }
    return columns.join('\t');
  }).sort();
}

function assertCliParity(dir, snapshot) {
  for (const [kind, types] of [
    ['issues', ['issue']], ['todos', ['todo']], ['decisions', ['decision']], ['notes', ['note']],
    ['requirements', ['functional-requirement', 'quality-requirement', 'constraint-requirement']],
  ]) {
    const isIssue = kind === 'issues';
    const items = [...snapshot.items.values()].filter(({ type }) => types.includes(type));
    const listed = coord(dir, 'list', kind, ...(isIssue ? ['--all-repos'] : [])).trim().split('\n').sort();
    assert.deepEqual(rows(items, isIssue), listed);
    for (const item of items) {
      assert.equal(coord(dir, 'show', '--path', item.id).trim(), item.path);
      assert.equal(coord(dir, 'show', item.id), readFileSync(join(dir, item.path), 'utf8'));
    }
  }
}

test('loads the committed two-repo registry and agrees with CLI list and show', async (t) => {
  const f = fixture(t);
  seed(f);
  const commit = f.commit();
  const load = await loadSnapshot(f.dir);
  assert.equal(load.commit, commit);
  assert.equal(load.domain.project, 'snapshot-domain');
  assert.deepEqual([...load.repos.keys()], ['alpha', 'beta']);
  assert.deepEqual(load.repos.get('alpha').aliases, ['old-alpha']);
  assert.equal(load.repos.get('beta').status, 'retired');
  assert.deepEqual(load.warnings, []);
  assert.equal(load.items.size, 8);
  assertCliParity(f.dir, load);
  const alpha = load.items.get('alpha-issue');
  assert.equal(alpha.status, 'claimed');
  assert.equal(alpha.owner, 'dev');
  assert.equal(alpha.verification_blocked, false);
  const beta = load.items.get(betaId);
  const shown = coord(f.dir, 'show', betaId);
  assert.match(shown, /^        branch: 2026$/m);
  assert.match(shown, /^        branch: null$/m);
  assert.equal(beta.status, 'done');
  assert.equal(beta.testability_note, null);
  assert.equal(beta.reviewed, true);
  assert.equal(beta.verified, false);
  assert.equal(beta.verification_blocked, true);
  assert.deepEqual(beta.related, ['alpha-issue', 'legacy-note', 'missing-item']);
  assert.deepEqual(beta.current, { event: 'evt-2', message: 'msg-2' });
  assert.deepEqual(beta.events.map(({ id }) => id), ['evt-1', 'evt-2']);
  assert.equal(beta.events[1].at, '2026-12-19T13:00:00Z');
  assert.deepEqual(beta.events[1].actor, actor);
  assert.deepEqual(beta.events[1].implementation_refs, refs);
  assert.equal(beta.events[1].message, beta.messages[1].id);
  assert.equal(beta.events[1].id, beta.messages[1].event);
  assert.equal(beta.messages[1].body, 'Done with **evidence**.');
  assert.match(load.items.get('legacy-note').body, /Markdown body: café\./);
  assert.equal(load.items.get('todo').body, 'TODO body.');
  assert.equal(f.git('status', '--porcelain'), '');
  assert.equal(f.git('rev-parse', 'HEAD'), commit);
});

test('preserves writer-emitted null repo and actor identifiers without changing nullable fields', async (t) => {
  const f = fixture(t);
  f.write('PROJECT.md', '---\nproject: snapshot-domain\nitem_key: null\n---\n');
  coord(f.dir, 'repo', 'add', 'alpha');
  coord(f.dir, 'repo', 'add', 'null');
  const repoIssue = 'issue-in-null-repo';
  const actorIssue = 'issue-by-null-actor';
  const repoPath = coord(f.dir, 'new', '--repo-id', 'null', '--agent-id', 'dev',
    '--id', repoIssue, 'Issue in null repo').trim();
  const actorPath = coord(f.dir, 'new', '--repo-id', 'alpha', '--agent-id', 'null', '--role', '',
    '--id', actorIssue, 'Issue by null actor').trim();
  f.commit();

  const load = await loadSnapshot(f.dir);
  const listed = coord(f.dir, 'list', 'issues', '--all-repos').trim().split('\n').sort();
  assert.deepEqual(rows([...load.items.values()], true), listed);
  assert.deepEqual(load.warnings, []);
  assert.equal(load.domain.item_key, null);
  assert.deepEqual([...load.repos.keys()], ['alpha', 'null']);
  const repo = load.repos.get('null');
  assert.equal(repo.repo_id, 'null');
  assert.equal(repo.project, 'null');
  assert.equal(repo.item_key, 'NULL');
  assert.equal(repo.status, 'active');
  assert.equal(load.items.get(repoIssue).repoId, 'null');
  assert.equal(load.items.get(repoIssue).project, 'null');
  const shown = coord(f.dir, 'show', actorIssue);
  assert.match(shown, /^      id: null$/m);
  assert.deepEqual(load.items.get(actorIssue).events[0].actor, { id: 'null', role: null });
  assert.equal(load.items.get(actorIssue).owner, null);
  assert.equal(load.items.get(actorIssue).testability_note, null);
  assert.equal(load.items.get(actorIssue).done, null);
  for (const [id, path] of [[repoIssue, repoPath], [actorIssue, actorPath]]) {
    assert.equal(load.items.get(id).path, path);
    assert.equal(coord(f.dir, 'show', '--path', id).trim(), path);
  }
});

test('preserves explicit import IDs and related links in CLI-visible records', async (t) => {
  const f = fixture(t);
  seed(f);
  const id = 'legacy:handoff';
  const path = coord(f.dir, 'new', '--type', 'todo', '--agent-id', 'dev', '--role', 'developer',
    '--id', id, 'Imported handoff').trim();
  assert.equal(path, `todos/${id}.yaml`);
  const related = [id, 'legacy:unresolved'];
  f.write(alphaIssue, issue('alpha-issue', 'Claimed issue', 'claimed') +
    `owner: dev\nrelated: ${JSON.stringify(related)}\n`);
  f.commit();

  const loaded = await loadSnapshot(f.dir);
  const todos = [...loaded.items.values()].filter(({ type }) => type === 'todo');
  assert.deepEqual(rows(todos, false), coord(f.dir, 'list', 'todos').trim().split('\n').sort());
  assert.equal(loaded.items.get(id).path, path);
  assert.equal(coord(f.dir, 'show', '--path', id).trim(), path);
  assert.equal(coord(f.dir, 'show', id), readFileSync(join(f.dir, path), 'utf8'));
  assert.deepEqual(loaded.items.get('alpha-issue').related, related);
  assert.deepEqual(loaded.warnings, []);
});

test('preserves distinct writer-emitted import IDs that resemble YAML comments', async (t) => {
  const f = fixture(t);
  seed(f);
  const ids = ['imported #42', 'imported', '#43'];
  const paths = ids.map((id) => coord(f.dir, 'new', '--type', 'todo', '--agent-id', 'dev',
    '--role', 'developer', '--id', id, `Import ${id}`).trim());
  f.commit();

  const loaded = await loadSnapshot(f.dir);
  const todos = [...loaded.items.values()].filter(({ type }) => type === 'todo');
  assert.deepEqual(rows(todos, false), coord(f.dir, 'list', 'todos').trim().split('\n').sort());
  assert.deepEqual(loaded.warnings, []);
  for (const [i, id] of ids.entries()) {
    assert.equal(paths[i], `todos/${id}.yaml`);
    assert.equal(loaded.items.get(id).path, paths[i]);
    assert.equal(coord(f.dir, 'show', '--path', id).trim(), paths[i]);
    const shown = coord(f.dir, 'show', id);
    assert.ok(shown.split('\n').includes(`id: ${id}`));
    assert.equal(shown, readFileSync(join(f.dir, paths[i]), 'utf8'));
  }
});

test('preserves writer-emitted import IDs that resemble YAML collections', async (t) => {
  const f = fixture(t);
  seed(f);
  const ids = ['[draft]', 'draft', '{state: draft}'];
  const paths = ids.map((id) => coord(f.dir, 'new', '--type', 'todo', '--agent-id', 'dev',
    '--role', 'developer', '--id', id, `Import ${id}`).trim());
  f.commit();

  const loaded = await loadSnapshot(f.dir);
  const todos = [...loaded.items.values()].filter(({ type }) => type === 'todo');
  assert.deepEqual(rows(todos, false), coord(f.dir, 'list', 'todos').trim().split('\n').sort());
  assert.deepEqual(loaded.warnings, []);
  for (const [i, id] of ids.entries()) {
    assert.equal(paths[i], `todos/${id}.yaml`);
    assert.equal(loaded.items.get(id).path, paths[i]);
    assert.equal(coord(f.dir, 'show', '--path', id).trim(), paths[i]);
    assert.equal(coord(f.dir, 'show', id), readFileSync(join(f.dir, paths[i]), 'utf8'));
  }
});

test('requires filename corroboration for collection-like IDs and detects duplicates', async (t) => {
  const f = fixture(t);
  seed(f);
  const writeTodo = (stem, id) => f.write(`todos/${stem}.yaml`,
    `schema: coordination-item/v1\nid: ${id}\ntype: todo\nbody: Fixture body.\n`);
  writeTodo('[draft]', '[draft]');
  writeTodo('duplicate-slug', "'[draft]'");
  writeTodo('multiline-map', '{state:\n  draft}');
  writeTodo('unrelated-slug', '[unrelated]');
  f.commit();

  const loaded = await loadSnapshot(f.dir);
  assert.equal(loaded.items.size, 8);
  assert.deepEqual(loaded.warnings, [
    { path: 'todos/[draft].yaml', reason: 'Duplicate item ID' },
    { path: 'todos/duplicate-slug.yaml', reason: 'Duplicate item ID' },
    { path: 'todos/multiline-map.yaml', reason: 'Missing or invalid item ID' },
    { path: 'todos/unrelated-slug.yaml', reason: 'Missing or invalid item ID' },
  ]);
});

test('ignores ordinary YAML ID comments and still rejects real duplicates of a recovered ID', async (t) => {
  const f = fixture(t);
  seed(f);
  const writeTodo = (stem, id) => f.write(`todos/${stem}.yaml`,
    `schema: coordination-item/v1\nid: ${id}\ntype: todo\nbody: Fixture body.\n`);
  writeTodo('annotated # not part of', 'annotated # not part of the id');
  writeTodo('"quoted" # also a comment', '"quoted" # also a comment');
  writeTodo('duplicate #42', 'duplicate #42');
  writeTodo('other-duplicate-slug', "'duplicate #42'");
  f.commit();

  const loaded = await loadSnapshot(f.dir);
  const todoIds = [...loaded.items.values()].filter(({ type }) => type === 'todo').map(({ id }) => id);
  assert.deepEqual(todoIds.sort(), ['annotated', 'quoted', 'todo']);
  assert.deepEqual(loaded.warnings, [
    { path: 'todos/duplicate #42.yaml', reason: 'Duplicate item ID' },
    { path: 'todos/other-duplicate-slug.yaml', reason: 'Duplicate item ID' },
  ]);
});

test('rejects import IDs and related links that are not single printable segments', async (t) => {
  const f = fixture(t);
  seed(f);
  const invalidIds = ['../nested', '..', 'nested\\name', 'with\nnewline', ' padded '];
  const warnings = invalidIds.flatMap((id, i) => {
    const itemPath = `notes/invalid-import-${i}.yaml`;
    const linkPath = `notes/invalid-link-${i}.yaml`;
    f.write(itemPath, `id: ${JSON.stringify(id)}\ntype: note\n`);
    f.write(linkPath, `id: link-${i}\ntype: note\nrelated: ${JSON.stringify([id])}\n`);
    return [
      { path: itemPath, reason: 'Missing or invalid item ID' },
      { path: linkPath, reason: 'Invalid related item IDs' },
    ];
  });
  f.commit();

  const loaded = await loadSnapshot(f.dir);
  assert.deepEqual(loaded.warnings, warnings.sort((a, b) => a.path.localeCompare(b.path)));
  assert.equal(loaded.items.size, 8);
});

test('validates issue flags before YAML can normalize their spellings', async (t) => {
  const f = fixture(t);
  seed(f);
  const goodPath = 'repos/beta/issues/done/supported-flags.yaml';
  f.write(goodPath, issue('supported-flags', 'Supported flag spellings', 'done') +
    'reviewed: 1\nverified: "YeS"\nverification_blocked: No\n');
  const invalidFlags = [
    ['reviewed', '01'], ['verified', '+1'], ['verification_blocked', '1e0'],
    ['reviewed', '1.0'], ['reviewed', '0x1'], ['reviewed', '"\\x31"'],
    ['reviewed', 'true # not a CLI flag'], ['reviewed', '\n  true'],
  ];
  const warnings = invalidFlags.map(([key, value], i) => {
    const id = `unsupported-flag-${i + 1}`;
    const path = `repos/beta/issues/done/${id}.yaml`;
    f.write(path, issue(id, 'Unsupported flag spelling', 'done') + `${key}: ${value}\n`);
    return { path, reason: 'Invalid issue flag' };
  });
  f.commit();

  const listed = coord(f.dir, 'list', 'issues', 'done', '--all-repos');
  assert.match(listed, /^beta\tsupported-flags\t.*\(reviewed:true, verified:true\)$/m);
  assert.match(listed, /^beta\tunsupported-flag-1\t.*\(reviewed:false, verified:false\)$/m);
  const load = await loadSnapshot(f.dir);
  const supported = load.items.get('supported-flags');
  assert.equal(supported.reviewed, true);
  assert.equal(supported.verified, true);
  assert.equal(supported.verification_blocked, false);
  assert.deepEqual(load.warnings, warnings);
  assert.equal(load.items.size, 9);
});

test('validates generated item testability while allowing legacy items without it', async (t) => {
  const f = fixture(t);
  seed(f);
  const id = (n) => `SNAP-ISS-20261219-130008-${String(n).padStart(3, '0')}`;
  const newIssue = (...args) => coord(f.dir, 'new', '--repo-id', 'alpha', '--agent-id', 'dev', ...args).trim();
  const yesPath = newIssue('--id', id(1), 'Testable issue');
  const noPath = newIssue('--id', id(2), '--testable', 'no', '--testability-note', 'Covered by review.', 'Review-only issue');
  const template = readFileSync(join(f.dir, yesPath), 'utf8').replace(/^testable: yes\ntestability_note: null\n/m, '');
  const invalid = 'Invalid testability declaration';
  const missing = 'Generated item is missing a testability declaration';
  const needsNote = 'Non-testable item must have a nonempty testability note';
  const expected = [
    ['', missing],
    ['testable: null\n', missing],
    ['testable: 01\n', invalid],
    ['testable: [yes]\n', invalid],
    ['testable: no\n', needsNote],
    ['testable: no\ntestability_note: "  "\n', needsNote],
    ['testable: 0\ntestability_note: [rationale]\n', needsNote],
  ].map(([declaration, reason], i) => {
    const path = yesPath.replace(id(1), id(i + 3));
    f.write(path, template.replace(id(1), id(i + 3)) + declaration);
    return { path, reason };
  });
  const legacyPath = 'repos/alpha/issues/open/legacy-declaration.yaml';
  f.write(legacyPath, issue('legacy-declaration', 'Legacy declaration', 'open') +
    'testable: "FaLsE"\ntestability_note: Checked by review.\n');
  const todoId = 'SNAP-TODO-20261219-130008-001';
  const todoPath = `todos/${todoId}.yaml`;
  f.write(todoPath, `id: ${todoId}\ntype: todo\nstatus: open\nbody: Fixture body.\n`);
  expected.push({ path: todoPath, reason: missing });
  f.commit();

  const loaded = await loadSnapshot(f.dir);
  assert.deepEqual(loaded.warnings, expected);
  assert.equal(loaded.items.size, 11);
  assert.equal(loaded.items.get(id(1)).testable, 'yes');
  assert.equal(loaded.items.get(id(2)).path, noPath);
  assert.equal(loaded.items.get(id(2)).testable, 'no');
  assert.equal(loaded.items.get(id(2)).testability_note, 'Covered by review.');
  assert.equal(loaded.items.get('legacy-declaration').testable, 'FaLsE');
  assert.equal(loaded.items.get('alpha-issue').testable, undefined);
});

test('rejects missing implementation ref names and commits that are not full 40-digit hex hashes', async (t) => {
  const f = fixture(t);
  seed(f);
  const hash = refs[0].commit;
  const invalid = [
    ['', hash], [' ~', hash], [' main', 'null'], [' main', 'main'],
    [' main', hash.slice(0, 7)], [' main', 'z'.repeat(40)], [' main', 'a'.repeat(64)],
  ];
  const expected = invalid.map(([branch, commit], i) => {
    const id = `SNAP-ISS-20261219-130007-00${i + 1}`;
    const path = `repos/beta/issues/done/${id}.yaml`;
    f.write(path, issue(id, 'Issue with invalid ref', 'done') + `testable: yes
current: { event: evt-1, message: msg-1 }
events:
  - id: evt-1
    type: done
    message: msg-1
    implementation_refs:
      - repo: beta
        branch:${branch}
        commit: ${commit}
messages:
  - { id: msg-1, event: evt-1, body: Done. }
`);
    return { path, reason: 'Invalid implementation references' };
  });
  f.commit();
  const load = await loadSnapshot(f.dir);
  assert.deepEqual(load.warnings, expected);
  assert.equal(load.items.size, 8);
});

test('excludes worktree changes, symlinks, gitlinks and unsupported paths', async (t) => {
  const f = fixture(t);
  seed(f);
  const seedCommit = f.commit();
  symlinkSync('legacy-note.md', join(f.dir, 'notes/link.md'));
  symlinkSync('alpha', join(f.dir, 'repos/linked'), 'dir');
  const note = (id) => `id: ${id}\ntype: note\nstatus: active\n`;
  f.write('notes/nested/deep.yaml', note('nested-note'));
  f.write('notes/unsupported.txt', note('unsupported-note'));
  f.write('repos/beta/notes/repo-note.yaml', note('repo-note'));
  f.write('repos/orphan/issues/open/orphan.yaml', issue('orphan', 'Unregistered', 'open'));
  f.write('repos/alpha/issues/archive/archive.yaml', issue('archive', 'Archived', 'open'));
  f.write('issues/open/legacy-root-issue.yaml', issue('legacy-root-issue', 'Unscoped', 'open'));
  const commit = f.commit(() => {
    f.git('update-index', '--add', '--cacheinfo', `160000,${seedCommit},notes/submodule.yaml`);
  });
  assert.match(f.git('ls-tree', '-r', commit), /160000 commit [0-9a-f]+\tnotes\/submodule\.yaml/);
  f.write(alphaIssue, issue('alpha-issue', 'Dirty title', 'claimed'));
  f.write('PROJECT.md', '---\nproject: staged-domain\n---\n');
  f.git('add', 'PROJECT.md');
  f.write('notes/untracked.yaml', note('untracked'));
  rmSync(join(f.dir, 'repos/alpha/REPO.md'));
  const before = f.git('status', '--porcelain');
  const load = await loadSnapshot(f.dir);
  assert.equal(load.commit, commit);
  assert.equal(load.domain.project, 'snapshot-domain');
  assert.equal(load.items.get('alpha-issue').title, 'Claimed issue');
  assert.deepEqual([...load.repos.keys()], ['alpha', 'beta']);
  assert.equal(load.items.size, 8);
  assert.deepEqual(load.warnings, []);
  assert.equal(f.git('status', '--porcelain'), before);
  assert.equal(f.git('rev-parse', 'HEAD'), commit);
});

test('ignored tree entries do not spend the supported-path enumeration budget', async (t) => {
  const f = fixture(t);
  seed(f);
  f.commit();
  const before = await loadSnapshot(f.dir);
  const oid = f.git('rev-parse', `HEAD:${notePath}`);
  const addEntries = (count, path) => {
    // Populate the index with a shared blob so no large worktree is needed.
    const index = Array.from({ length: count }, (_, i) => `100644 ${oid}\t${path(i)}\0`).join('');
    execFileSync(realGit, ['update-index', '-z', '--index-info'], { cwd: f.dir, input: index });
    f.git('commit', '-qm', 'Add committed paths');
  };
  for (const prefix of ['repos/alpha/archived/', 'notes/']) {
    // Each group alone exceeds the old 8 MiB tree output limit.
    addEntries(33_000, (i) => `${prefix}${'x'.repeat(210)}-${i}.txt`);
    const after = await loadSnapshot(f.dir);
    assert.deepEqual(after, { ...before, commit: f.git('rev-parse', 'HEAD') });
  }
  // Valid repo-directory names are not records without ordinary manifests.
  // Beta sorts after these paths and must still be found across batches.
  addEntries(10_001, (i) => `repos/archive${i}/${i % 2 ? 'README.md' : 'REPO.md/README.md'}`);
  assert.deepEqual(await loadSnapshot(f.dir), { ...before, commit: f.git('rev-parse', 'HEAD') });
  addEntries(10_001, (i) => `notes/supported-${i}.yaml`);
  await assert.rejects(loadSnapshot(f.dir), /exceeds the record count limit/);
});

test('ignores missing blobs outside supported paths in a sparse partial clone', async (t) => {
  const f = fixture(t);
  seed(f);
  const skipped = [
    'repos/alpha/archived/README.md',
    'repos/alpha/issues/archive/ignored.yaml',
    'repos/orphan/issues/open/ignored.yaml',
  ];
  for (const path of skipped) f.write(path, `Unused blob for ${path}\n`);
  const commit = f.commit();
  f.git('config', 'uploadpack.allowFilter', 'true');
  const dir = join(f.dir, 'sparse checkout');
  f.git('clone', '--quiet', '--no-local', '--filter=blob:none', '--sparse', f.dir, dir);
  const git = (...args) => f.git('-C', dir, ...args);
  git('sparse-checkout', 'set', 'repos/alpha/issues/open', 'repos/beta/issues/done',
    'requirements', 'decisions', 'notes', 'todos');
  const missing = () => git('rev-list', '--objects', '--no-object-names', '--missing=print', commit)
    .split('\n').filter((oid) => oid.startsWith('?')).sort();
  const expectedMissing = skipped.map((path) => `?${f.git('rev-parse', `${commit}:${path}`)}`).sort();
  assert.deepEqual(missing(), expectedMissing);

  const load = await loadSnapshot(dir);
  assert.equal(load.commit, commit);
  assert.equal(load.domain.project, 'snapshot-domain');
  assert.deepEqual([...load.repos.keys()], ['alpha', 'beta']);
  assert.equal(load.items.size, 8);
  assert.deepEqual(load.warnings, []);
  assert.deepEqual(rows([...load.items.values()].filter(({ type }) => type === 'note'), false),
    coord(dir, 'list', 'notes').trim().split('\n'));
  assert.equal(coord(dir, 'show', 'legacy-note'), readFileSync(join(dir, notePath), 'utf8'));
  assert.deepEqual(missing(), expectedMissing);
  assert.equal(git('status', '--porcelain'), '');
});

test('reports invalid, oversized and duplicate records without exposing their content', async (t) => {
  const f = fixture(t);
  seed(f);
  f.write('notes/syntax.yaml', 'SECRET invalid: [unterminated\n');
  f.write('notes/repeated-key.yaml', 'id: secret\nid: other\ntype: note\n');
  f.write('notes/overlarge.yaml', `body: ${'x'.repeat(256 * 1024)}`);
  f.write('notes/binary.yaml', Buffer.from([0xff, 0x75]));
  f.write('notes/alias.yaml', 'id: alias\ntype: note\nanchor: &data [value]\nrelated: *data\n');
  f.write('notes/deep.yaml', `id: deep\ntype: note\nnested: ${'['.repeat(60)}0${']'.repeat(60)}\n`);
  f.write('notes/multidoc.yaml', 'id: multi\ntype: note\n---\nbody: second document\n');
  f.write('notes/not-frontmatter.md', '# Not an item\n');
  f.write('notes/collides.yaml', 'id: alpha-issue\ntype: note\nstatus: active\n');
  f.write('repos/beta/issues/done/collides.yaml', issue('alpha-issue', 'Third duplicate', 'done'));
  f.write('repos/beta/issues/closed/wrong-state.yaml', issue('wrong-state', 'Wrong state', 'open'));
  f.write('repos/broken/REPO.md', '---\nrepo_id: does-not-match\n---\n# SECRET invalid\n');
  f.write('notes/wrong-type.yaml', 'id: wrong-type\ntype: decision\nstatus: active\n');
  f.write('notes/hostile-key.yaml', 'id: hostile-key\ntype: note\n__proto__: { renamed: true }\n');
  f.commit();
  const load = await loadSnapshot(f.dir);
  assert.equal(load.items.size, 7);
  assert.equal(load.items.has('alpha-issue'), false);
  assert.deepEqual([...load.repos.keys()], ['alpha', 'beta']);
  const warnings = new Map(load.warnings.map(({ path, reason }) => [path, reason]));
  assert.equal(load.warnings.length, 15);
  for (const path of ['notes/collides.yaml', alphaIssue, 'repos/beta/issues/done/collides.yaml']) {
    assert.equal(warnings.get(path), 'Duplicate item ID');
  }
  assert.match(warnings.get('notes/overlarge.yaml'), /exceeds/);
  assert.match(warnings.get('notes/deep.yaml'), /nesting/);
  assert.match(warnings.get('notes/alias.yaml'), /aliases/);
  assert.match(warnings.get('notes/binary.yaml'), /UTF-8/);
  assert.match(warnings.get('repos/broken/REPO.md'), /manifest path/);
  assert.doesNotMatch(JSON.stringify(load.warnings), /SECRET|unterminated|second document/);
});

test('rejects generated IDs in the wrong file and dangling history links', async (t) => {
  const f = fixture(t);
  seed(f);
  const mismatch = 'notes/SNAP-NOTE-20261219-130001-001.yaml';
  const wrongId = 'SNAP-NOTE-20261219-130001-002';
  f.write(mismatch, `schema: coordination-item/v1\nid: ${wrongId}\ntype: note\nbody: private invalid body\n`);
  f.write('notes/old-note-slug.yaml', 'id: old-note-id\ntype: note\nbody: Historical note.\n');

  const history = `current: { event: evt-1, message: msg-1 }
events:
  - { id: evt-1, type: done, message: msg-1 }
messages:
  - { id: msg-1, event: evt-1, body: private invalid history }
`;
  const broken = [
    [history.replaceAll('message: msg-1', 'message: msg-missing'), 'Unresolved current history link'],
    [history.replace('event: evt-1', 'event: evt-missing'), 'Unresolved current history link'],
    [history.replace('type: done, message: msg-1', 'type: done, message: msg-missing'), 'Unresolved event message link'],
    [history.replace('event: evt-1, body', 'event: evt-missing, body'), 'Unresolved message event link'],
  ];
  const expected = [{ path: mismatch, reason: 'Item ID does not match its filename' }];
  for (const [i, [contents, reason]] of broken.entries()) {
    const id = `SNAP-ISS-20261219-130002-00${i + 1}`;
    const path = `repos/beta/issues/done/${id}.yaml`;
    f.write(path, issue(id, 'Broken issue', 'done') + 'testable: yes\n' + contents);
    expected.push({ path, reason });
  }
  f.commit();
  const load = await loadSnapshot(f.dir);
  assert.deepEqual(load.warnings, expected);
  assert.equal(load.items.size, 9);
  assert.equal(load.items.get('old-note-id').body, 'Historical note.');
  assert.equal(load.items.has(wrongId), false);
  for (const { path } of expected) assert.ok(![...load.items.values()].some((item) => item.path === path));
});

test('requires a nonempty body and forbids workflow history in requirements and TODOs', async (t) => {
  const f = fixture(t);
  seed(f);
  const body = 'body: |-\n  Private invalid text.\n';
  const history = `current: { event: evt-1, message: msg-1 }
events: [{ id: evt-1, type: opened, message: msg-1 }]
messages: [{ id: msg-1, event: evt-1, body: Private invalid history. }]
`;
  const missingBody = 'Requirement or TODO must have a nonempty body';
  const forbiddenHistory = 'Requirement or TODO must not contain workflow history';
  const invalid = [
    ['requirements', 'FRQ', 'functional-requirement', '', missingBody],
    ['requirements', 'QRQ', 'quality-requirement', body + 'messages: null\n', forbiddenHistory],
    ['todos', 'TODO', 'todo', 'body: "   "\n', missingBody],
    ['todos', 'TODO', 'todo', body + history, forbiddenHistory],
    ['todos', 'TODO', 'todo', body + 'current: null\n', forbiddenHistory],
    ['todos', 'TODO', 'todo', body + 'events: []\n', forbiddenHistory],
  ];
  const expected = invalid.map(([dir, code, type, contents, reason], i) => {
    const id = `SNAP-${code}-20261219-130005-00${i + 1}`;
    const path = `${dir}/${id}.yaml`;
    f.write(path, `schema: coordination-item/v1\nid: ${id}\ntype: ${type}\nstatus: active\ntestable: yes\n${contents}`);
    return { path, reason };
  });
  f.write('requirements/legacy-requirement-slug.md', '---\nid: legacy-requirement\ntype: functional_reqs\nstatus: active\n---\n# Legacy requirement\n');
  f.write('todos/legacy-todo.md', '---\ntype: todo\nstatus: open\n---\n# Legacy TODO\n');
  f.commit();

  const load = await loadSnapshot(f.dir);
  assert.deepEqual(load.warnings, expected);
  assert.equal(load.items.size, 10);
  assert.equal(load.items.get('legacy-requirement').body, '# Legacy requirement\n');
  assert.equal(load.items.get('legacy-todo').body, '# Legacy TODO\n');
  assert.doesNotMatch(JSON.stringify(load.warnings), /Private invalid/);
});

test('requires the type code of a generated ID to match the canonical catalog type', async (t) => {
  const f = fixture(t);
  seed(f);
  const requirement = 'SNAP-FRQ-20261219-130006-001';
  f.write(`requirements/${requirement}.yaml`,
    `id: ${requirement}\ntype: functional_reqs\nstatus: active\ntestable: yes\nbody: |-\n  Accepted body.\n`);
  const invalid = [
    ['notes', 'ODD', 'note'],
    ['requirements', 'QRQ', 'functional_reqs'],
    ['todos', 'NOTE', 'todo'],
  ];
  const expected = invalid.map(([dir, code, type], i) => {
    const id = `SNAP-${code}-20261219-130006-00${i + 2}`;
    const path = `${dir}/${id}.yaml`;
    f.write(path, `id: ${id}\ntype: ${type}\nstatus: active\ntestable: yes\nbody: |-\n  Private invalid text.\n`);
    return { path, reason: 'Item ID type code does not match its type' };
  });
  f.commit();

  const load = await loadSnapshot(f.dir);
  assert.deepEqual(load.warnings, expected);
  assert.equal(load.items.size, 9);
  assert.equal(load.items.get(requirement).type, 'functional-requirement');
});

test('requires both review and verification flags for closed issues', async (t) => {
  const f = fixture(t);
  seed(f);
  const writeClosed = (id, flags) => {
    const path = `repos/beta/issues/closed/${id}.yaml`;
    f.write(path, issue(id, 'Closed issue', 'closed') + flags);
    return path;
  };
  writeClosed('accepted-closed', 'reviewed: yes\nverified: "1"\n');
  const expected = [
    'reviewed: false\nverified: false\n',
    'reviewed: true\nverified: no\n',
    'reviewed: 0\nverified: true\n',
    '',
  ].map((flags, i) => ({
    path: writeClosed(`unaccepted-closed-${i + 1}`, flags),
    reason: 'Closed issue must be reviewed and verified',
  }));
  f.commit();
  const load = await loadSnapshot(f.dir);
  assert.deepEqual(load.warnings, expected);
  const closed = [...load.items.values()].filter(({ status }) => status === 'closed');
  assert.deepEqual(closed.map(({ id, reviewed, verified }) => [id, reviewed, verified]), [
    ['accepted-closed', true, true],
  ]);
});

test('requires complete current history for generated issues but not legacy issues', async (t) => {
  const f = fixture(t);
  seed(f);
  const current = 'current: { event: evt-1, message: msg-1 }\n';
  const events = 'events: [{ id: evt-1, type: done, message: msg-1 }]\n';
  const messages = 'messages: [{ id: msg-1, event: evt-1, body: Done. }]\n';
  const expected = [
    '',
    events + messages,
    current + messages,
    current + events,
    'current: { event: evt-1 }\n' + events + messages,
    current + 'events: null\n' + messages,
  ].map((history, i) => {
    const id = `SNAP-ISS-20261219-130004-00${i + 1}`;
    const path = `repos/beta/issues/done/${id}.yaml`;
    f.write(path, issue(id, 'Incomplete history', 'done') + 'testable: yes\n' + history);
    return { path, reason: 'Generated issue is missing required history' };
  });
  f.write('repos/beta/issues/done/legacy-no-history.yaml', issue('legacy-no-history', 'Legacy done', 'done'));
  f.commit();
  const load = await loadSnapshot(f.dir);
  assert.deepEqual(load.warnings, expected);
  assert.equal(load.items.size, 9);
  assert.equal(load.items.get('legacy-no-history').status, 'done');
});

test('rejects contradictory history links but allows optional legacy links', async (t) => {
  const f = fixture(t);
  seed(f);
  const history = `current: { event: evt-2, message: msg-2 }
events:
  - { id: evt-1, type: opened, message: msg-1 }
  - { id: evt-2, type: done, message: msg-2 }
messages:
  - { id: msg-1, event: evt-1, body: Opened. }
  - { id: msg-2, event: evt-2, body: Done. }
`;
  const legacy = history.replace('current: { event: evt-2, message: msg-2 }', 'current: { event: evt-2 }')
    .replace('type: done, message: msg-2', 'type: done')
    .replace('id: msg-1, event: evt-1,', 'id: msg-1,');
  f.write('repos/beta/issues/done/legacy-history.yaml', issue('legacy-history', 'Legacy history', 'done') + legacy);
  const withoutCurrent = history.replace(/^current:.*\n/m, '');
  const broken = [
    history.replace('current: { event: evt-2, message: msg-2 }', 'current: { event: evt-2, message: msg-1 }'),
    withoutCurrent.replace('type: done, message: msg-2', 'type: done, message: msg-1'),
    withoutCurrent.replace('id: msg-2, event: evt-2', 'id: msg-2, event: evt-1'),
    withoutCurrent.replaceAll(/, message: msg-\d/g, '').replace('id: msg-2, event: evt-2', 'id: msg-2, event: evt-1'),
  ];
  const expected = broken.map((contents, i) => {
    // Only the generated issue needs a current pointer. The legacy cases
    // isolate contradictions in the event and message entries themselves.
    const id = i === 0 ? 'SNAP-ISS-20261219-130003-001' : `inconsistent-history-${i + 1}`;
    const path = `repos/beta/issues/done/${id}.yaml`;
    f.write(path, issue(id, 'Inconsistent issue', 'done') + 'testable: yes\n' + contents);
    return { path, reason: 'Contradictory history links' };
  });
  f.commit();
  const load = await loadSnapshot(f.dir);
  assert.deepEqual(load.warnings, expected);
  assert.equal(load.items.size, 9);
  assert.deepEqual(load.items.get('legacy-history').current, { event: 'evt-2' });
  for (const { path } of expected) assert.ok(![...load.items.values()].some((item) => item.path === path));
});

// Change one writer-emitted top-level field, including its indented lines.
// A null replacement removes the field; an empty string leaves a blank value.
function changeField(text, key, value) {
  const field = new RegExp(`^${key}:[^\\n]*\\n(?:^(?:[ \\t][^\\n]*)?\\n)*`, 'm');
  const line = value === null ? '' : `${key}:${value.startsWith('\n') || !value ? '' : ' '}${value}\n`;
  return field.test(text) ? text.replace(field, () => line) : text + line;
}

function checkCandidate(dir, path, diagnostic) {
  const result = spawnSync('bash', ['-eu', '-c', `
. "$1/pi-en-coord-lib.sh"
coord_validate_item_candidate "$2" "$2"
`, 'snapshot-candidate', scripts, path], { cwd: dir, encoding: 'utf8' });
  assert.ifError(result.error);
  assert.equal(result.status, diagnostic ? 1 : 0, `${path}: ${result.stderr}`);
  if (diagnostic) assert.match(result.stderr, diagnostic, path);
}

test('snapshot compatibility matrix against coordination writers and candidate guard', async (t) => {
  const f = fixture(t);
  f.write('PROJECT.md', '---\nproject: snapshot-domain\nitem_key: SNAP\n---\n');
  mkdirSync(join(f.dir, 'requirements'));
  for (const repo of ['alpha', 'beta']) coord(f.dir, 'repo', 'add', repo);
  const read = (path) => readFileSync(join(f.dir, path), 'utf8');
  const record = (path) => ({ path, id: path.split('/').at(-1).replace(/\.yaml$/, ''), text: read(path) });
  const create = (type, options = [], title = `Writer ${type}`) => record(coord(f.dir, 'new',
    '--type', type, '--agent-id', 'null', '--role', '0007', ...options, title).trim());
  const kinds = [
    ['issue', 'issue', ['--repo-id', 'alpha']],
    ['frq', 'functional-requirement', ['--requirement-key', '0007']],
    ['qrq', 'quality-requirement', ['--requirement-key', 'null']],
    ['crq', 'constraint-requirement', ['--requirement-key', 'CRQ-MATRIX']],
    ['todo', 'todo', ['--testable', 'no', '--testability-note', 'Covered by review.']],
    ['decision', 'decision', []],
    ['note', 'note', ['--status', '0007', '--priority', '0007']],
  ];
  const modern = Object.fromEntries(kinds.map(([key, type, options]) => [key, create(type, options)]));
  const imports = [
    '0007', 'true', 'NuLl', '[draft]', '{phase: draft}', 'draft #12', 'draft', '#13', 'legacy:handoff', '|-', '>+',
    'phase: draft', '- draft', '&draft', '*draft', '!draft',
  ].map((id) => create('todo', ['--id', id], `Import ${id}`));
  const claimed = ['null', 'NULL'].map((agent) => [agent, create('issue', ['--repo-id', 'alpha'], `Claim by ${agent}`)]);
  const unassigned = create('issue', ['--repo-id', 'alpha'], 'No claim event yet');
  f.write(unassigned.path, changeField(unassigned.text, 'status', 'claimed'));
  checkCandidate(f.dir, unassigned.path);
  const open = create('issue', ['--repo-id', 'beta'], 'Writer lifecycle issue');
  const reopened = create('issue', ['--repo-id', 'beta'], 'Writer review rejection');
  const lifecycle = (command, agent, id, ...args) => coord(f.dir, command, '--repo-id', 'beta', '--agent-id', agent,
    '--role', 'developer', '--no-pull', '--no-push', ...args, id).trim().split('\n').at(-1);
  const evidence = [...refs, ...['{draft}', '#topic'].map((branch) => ({ repo: 'beta', branch, commit: 'd'.repeat(40) }))];
  f.commit();
  for (const [agent, { id }] of claimed) {
    coord(f.dir, 'claim', '--repo-id', 'alpha', '--agent-id', agent, '--role', 'developer', '--no-pull', '--no-push', id);
  }
  lifecycle('claim', 'null', open.id);
  const donePath = lifecycle('done', 'null', open.id,
    ...evidence.flatMap(({ repo, branch, commit }) => ['--implementation-ref', `${repo}:${branch}@${commit}`]));
  assert.match(read(donePath), /^owner: null$/m);
  const done = (await loadSnapshot(f.dir)).items.get(open.id);
  lifecycle('review', 'dev', open.id);
  const reviewed = (await loadSnapshot(f.dir)).items.get(open.id);
  lifecycle('verify', 'dev', open.id, '--result', 'Fixture checks passed.');
  modern.closed = record(lifecycle('close', 'dev', open.id));
  lifecycle('done', 'null', reopened.id);
  lifecycle('review', 'dev', reopened.id, '--fail');

  const legacy = [
    ['repos/alpha/issues/open/old-issue-slug.md', 'old-issue', 'issues', 'open', 'issue'],
    ['requirements/old-frq-slug.md', 'old-frq', 'functional_reqs', null, 'functional-requirement'],
    ['requirements/old-qrq-slug.md', 'old-qrq', 'qualities', 'active', 'quality-requirement'],
    ['requirements/old-crq-slug.md', 'old-crq', 'crq', 'active', 'constraint-requirement'],
    ['todos/old-todo-slug.md', 'old-todo-slug', 'todos', null, 'todo'],
    ['decisions/old-decision-slug.md', 'old-decision', 'dec', null, 'decision'],
    ['notes/old-note-slug.md', 'old-note', 'notes', null, 'note'],
  ];
  for (const [path, id, type, status] of legacy) {
    f.write(path, `---\n${id === 'old-todo-slug' ? '' : `id: ${id}\n`}type: ${type}\n` +
      `${status ? `status: ${status}\n` : ''}---\n# Legacy ${id}\n`);
  }
  const legacyClosedPath = 'repos/beta/issues/closed/old-closed-slug.yaml';
  const staleCurrent = '\n  event: evt-0001\n  message: msg-0001';
  f.write(legacyClosedPath, changeField(changeField(modern.closed.text, 'current', staleCurrent), 'id', 'old-closed'));
  const goodCommit = f.commit();
  const valid = await loadSnapshot(f.dir);

  await t.test('writer output, import IDs, evidence labels and legacy records agree with list/show', () => {
    assert.equal(valid.commit, goodCommit);
    assert.deepEqual(valid.warnings, []);
    assert.equal(valid.items.size, Object.keys(modern).length + imports.length + legacy.length + claimed.length + 3);
    assert.deepEqual([...valid.repos.keys()], ['alpha', 'beta']);
    assertCliParity(f.dir, valid);
    for (const [key, type] of kinds) assert.equal(valid.items.get(modern[key].id).type, type);
    for (const { id, path } of imports) {
      assert.equal(valid.items.get(id).path, path);
      assert.ok(read(path).includes(`\nid: ${id}\n`));
    }
    const opened = valid.items.get(modern.issue.id);
    assert.deepEqual(opened.events[0].actor, { id: 'null', role: '0007' });
    assert.equal(opened.owner, null);
    assert.equal(opened.done, null);
    assert.equal(opened.events[0].owner, undefined);
    assert.equal(valid.items.get(modern.frq.id).requirement_key, '0007');
    assert.equal(valid.items.get(modern.qrq.id).requirement_key, 'null');
    assert.equal(valid.items.get(modern.note.id).priority, '0007');
    assert.equal(valid.items.get(modern.todo.id).testability_note, 'Covered by review.');
    for (const [path, id, , status, type] of legacy) {
      const item = valid.items.get(id);
      assert.equal(item.path, path);
      assert.equal(item.type, type);
      assert.equal(item.status, status ?? 'unknown');
      assert.equal(item.testable, undefined);
      assert.equal(item.body, `# Legacy ${id}\n`);
    }
    assert.deepEqual(valid.items.get('old-closed').current, { event: 'evt-0001', message: 'msg-0001' });
    const closed = valid.items.get(modern.closed.id);
    assert.equal(closed.status, 'closed');
    assert.equal(closed.reviewed && closed.verified, true);
    assert.deepEqual(closed.events.map(({ type }) => type), ['opened', 'claimed', 'done', 'reviewed', 'verified', 'closed']);
    assert.deepEqual(closed.current, { event: closed.events.at(-1).id, message: closed.events.at(-1).message });
    assert.deepEqual(closed.events.find(({ type }) => type === 'done').implementation_refs, evidence);
  });

  await t.test('claim and done evidence preserve null-like ownership until it is cleared', () => {
    for (const [agent, { id, path }] of claimed) {
      const item = valid.items.get(id);
      assert.match(read(path), new RegExp(`^owner: ${agent}$`, 'm'));
      assert.match(read(path), new RegExp(`^    owner: ${agent}$`, 'm'));
      assert.equal(item.status, 'claimed');
      assert.equal(item.events.at(-1).actor.id, agent);
      assert.equal(item.events.at(-1).owner, agent);
      assert.equal(item.owner, agent);
    }
    assert.equal(valid.items.get(unassigned.id).owner, null);
    assert.equal(valid.items.get(unassigned.id).events[0].actor.id, 'null');
    assert.equal(done.events.at(-1).actor.id, 'null');
    assert.equal(done.owner, 'null');
    assert.equal(reviewed.events.at(-1).actor.id, 'dev');
    assert.equal(reviewed.owner, 'null');
    const closed = valid.items.get(modern.closed.id);
    assert.equal(closed.events.find(({ type }) => type === 'claimed').owner, 'null');
    assert.equal(closed.owner, 'null');
    const rejected = valid.items.get(reopened.id);
    assert.equal(rejected.events.find(({ type }) => type === 'done').actor.id, 'null');
    assert.equal(rejected.status, 'open');
    assert.equal(rejected.owner, null);
  });

  // Each negative starts from the same valid writer file for its type.
  // The diagnostic column is set only where the Bash guard defines the rule;
  // false marks deliberate reader-only validation that the guard accepts.
  const missingId = 'Missing or invalid item ID';
  const wrongType = 'Item type does not match its catalog';
  const missingHistory = 'Generated issue is missing required history';
  const invalidFlags = 'Closed issue must be reviewed and verified';
  const cases = [
    ['id missing', 'todo', { id: null }, missingId, /missing id/],
    ['id blank', 'todo', { id: '' }, missingId, /missing id/],
    ['id blank without schema', 'todo', { id: '', schema: null }, missingId, /missing id/],
    ['id is an uncorroborated sequence', 'todo', { id: '[not-an-import]' }, missingId, false],
    ['id is an uncorroborated mapping', 'todo', { id: '{phase: draft}' }, missingId, false],
    ['id is an uncorroborated anchor', 'todo', { id: '&not-an-import' }, missingId, false],
    ['id is an uncorroborated block indicator', 'todo', { id: '|-' }, missingId, false],
    ['id is a block with content', 'todo', { id: '|-\n  not-an-import' }, missingId, false],
    ['generated ID in wrong filename', 'todo', { id: 'SNAP-TODO-20261219-130009-999' }, 'Item ID does not match its filename', false],
    ['legacy ID in generated filename', 'todo', { id: 'not-the-filename' }, 'Item ID does not match its filename', false],
    ['type missing', 'todo', { type: null }, wrongType, /missing type/],
    ['type blank', 'todo', { type: '' }, wrongType, /missing type/],
    ['type is a collection', 'todo', { type: '[todo]' }, wrongType, false],
    ['type is from a different catalog', 'todo', { type: 'note' }, wrongType, /type code/],
    ['type uses removed generic requirement', 'frq', { type: 'requirement' }, wrongType, /removed generic requirement/],
    ['type is not a supported alias', 'qrq', { type: 'qualitys' }, wrongType, /type code/],
    ['type agrees with catalog but not ID code', 'frq', { type: 'quality-requirement' },
      'Item ID type code does not match its type', /type code/],
    ['removed issue_type metadata', 'issue', { issue_type: 'bug' }, 'Unsupported legacy issue_type metadata', /legacy issue_type/],
    ...kinds.flatMap(([key]) => [
      ['status missing', key, { status: null }, 'Generated item is missing a status', /missing status/],
      ['status blank', key, { status: '' }, 'Generated item is missing a status', /missing status/],
      ['status is a mapping', key, { status: '{state: open}' }, 'Invalid item status', key === 'issue' ? /does not match/ : false],
    ]),
    ['issue status mismatch', 'issue', { status: 'done' }, 'Issue status does not match its directory', /does not match/],
    ['issue status wrong case', 'issue', { status: 'OPEN' }, 'Issue status does not match its directory', /does not match/],
    ...['issue', 'todo'].flatMap((key) => [
      ['testable missing', key, { testable: null }, 'Generated item is missing a testability declaration', /must declare testable/],
      ['testable blank', key, { testable: '' }, 'Generated item is missing a testability declaration', /must declare testable/],
      ['testable invalid', key, { testable: '01' }, 'Invalid testability declaration', /must declare testable/],
      ...[null, '', "'   '", '[rationale]'].map((value) => [
        `testable no rationale ${JSON.stringify(value)}`, key, { testable: 'no', testability_note: value },
        'Non-testable item must have a nonempty testability note', value === '[rationale]' ? false : /no testability_note/,
      ]),
    ]),
    ['closed without review flag', 'closed', { reviewed: null }, invalidFlags, /reviewed is not true/],
    ['closed without verification flag', 'closed', { verified: '' }, invalidFlags, /verified is not true/],
    ['closed without review', 'closed', { reviewed: 'false' }, invalidFlags, /reviewed is not true/],
    ['closed without verification', 'closed', { verified: 'false' }, invalidFlags, /verified is not true/],
    ['closed with invalid flag', 'closed', { verified: '01' }, 'Invalid issue flag', /verified is not true/],
    ...['frq', 'qrq', 'crq', 'todo'].flatMap((key) => [
      ['body missing', key, { body: null }, 'Requirement or TODO must have a nonempty body', /non-empty top-level body/],
      ['body blank', key, { body: '|-' }, 'Requirement or TODO must have a nonempty body', /non-empty top-level body/],
      ['body is a sequence', key, { body: '[not Markdown]' }, 'Invalid record body', /non-empty top-level body/],
      ...['current', 'events', 'messages'].map((field) => [
        `forbidden ${field}`, key, { [field]: 'null' }, 'Requirement or TODO must not contain workflow history', /must not contain/,
      ]),
    ]),
    ...['current', 'events', 'messages'].map((key) => [
      `missing history ${key}`, 'closed', { [key]: null }, missingHistory, new RegExp(`missing ${key}`),
    ]),
    ['stale but consistent current pair', 'closed', { current: staleCurrent }, 'Current history must point to the last event and its message', false],
    ['unresolved current event', 'closed', { current: '{event: evt-9999, message: msg-0006}' }, 'Unresolved current history link', false],
    ['mismatched current pair', 'closed', { current: '{event: evt-0006, message: msg-0001}' }, 'Contradictory history links', false],
    ...[
      ['duplicate event ID', '  - id: evt-0002', '  - id: evt-0001', 'Invalid or duplicate history ID'],
      ['duplicate message ID', '  - id: msg-0002', '  - id: msg-0001', 'Invalid or duplicate history ID'],
      ['dangling message pointer', '    message: msg-0001', '    message: msg-9999', 'Unresolved event message link'],
      ['dangling event pointer', '    event: evt-0001', '    event: evt-9999', 'Unresolved message event link'],
      ['missing forward link', '    message: msg-0001\n', '', 'Generated issue history entries must be linked in both directions'],
      ['missing backward link', '    event: evt-0001\n', '', 'Generated issue history entries must be linked in both directions'],
      ['missing event time', /^    at: .*\n/m, '', 'Generated issue event is missing its time or actor'],
      ['missing event actor', /^    actor:\n      id: .*\n      role: .*\n/m, '', 'Generated issue event is missing its time or actor'],
      ['invalid implementation hash', `commit: ${refs[0].commit}`, 'commit: main', 'Invalid implementation references'],
    ].map(([label, before, after, reason]) => [label, 'closed', (text) => {
      const mutated = text.replace(before, after);
      assert.notEqual(mutated, text, label);
      return mutated;
    }, reason, false]),
  ];

  await t.test('malformed variants are omitted with fixed warnings', async () => {
    const marker = 'Private invalid fixture text';
    const expected = new Map();
    for (const [i, [label, key, change, reason, diagnostic]] of cases.entries()) {
      const baseline = modern[key];
      const id = baseline.id.replace(/\d{3}$/, String(i + 100));
      const path = baseline.path.replace(baseline.id, id);
      const text = changeField(changeField(baseline.text, 'id', id), 'title', marker);
      f.write(path, typeof change === 'function' ? change(text) : Object.entries(change)
        .reduce((current, [field, value]) => changeField(current, field, value), text));
      checkCandidate(f.dir, path, diagnostic);
      expected.set(path, { reason, label: `${key}: ${label}` });
    }
    for (const key of ['frq', 'qrq', 'crq', 'todo']) {
      const baseline = modern[key];
      const id = baseline.id.replace(/\d{3}$/, '999');
      const path = baseline.path.replace(baseline.id, id).replace(/\.yaml$/, '.md');
      const text = changeField(changeField(baseline.text, 'id', id), 'body', null);
      f.write(path, `---\n${text}---\n# Private invalid fixture text outside frontmatter\n`);
      checkCandidate(f.dir, path, /non-empty top-level body/);
      expected.set(path, { reason: 'Requirement or TODO must have a nonempty body', label: `${key}: Markdown fallback is legacy-only` });
    }
    // Even when IDs came from the writer, two claimants are ambiguous.
    const duplicateIds = new Set(['[draft]', 'phase: draft']);
    for (const duplicate of imports.filter(({ id }) => duplicateIds.has(id))) {
      const duplicatePath = `todos/duplicate-${expected.size}.yaml`;
      f.write(duplicatePath, changeField(duplicate.text, 'id', JSON.stringify(duplicate.id)));
      for (const path of [duplicate.path, duplicatePath]) {
        expected.set(path, { reason: 'Duplicate item ID', label: `duplicate of writer import ${duplicate.id}` });
      }
    }
    // Corroboration grants only the literal ID, not an exemption from YAML
    // validation for duplicate keys or unrelated structured metadata.
    const invalidMapping = 'Invalid or ambiguous YAML mapping';
    for (const [stem, field, extra, reason] of [
      ['- ambiguous', '- ambiguous', 'id: second\n', invalidMapping],
      ['&invalid', '&invalid', 'related: [unterminated\n', invalidMapping],
      ['|', '|\n  Not a single-line import ID', '', missingId],
      ['legacy-uncorroborated', '&legacy-anchor', '', missingId],
    ]) {
      const path = `todos/${stem}.yaml`;
      f.write(path, `id: ${field}\ntype: todo\nbody: Fixture body.\n${extra}`);
      expected.set(path, { reason, label: `invalid ID or mapping in ${stem}` });
    }
    const commit = f.commit();
    const loaded = await loadSnapshot(f.dir);
    assert.equal(loaded.commit, commit);
    const actual = new Map(loaded.warnings.map(({ path, reason }) => [path, reason]));
    assert.deepEqual([...expected].map(([path, { label }]) => [label, actual.get(path)]),
      [...expected.values()].map(({ label, reason }) => [label, reason]));
    assert.equal(loaded.warnings.length, expected.size);
    assert.deepEqual([...loaded.items.keys()].sort(), [...valid.items.keys()].filter((id) => !duplicateIds.has(id)).sort());
    assert.doesNotMatch(JSON.stringify(loaded.warnings), new RegExp(marker));
  });
});

test('pins one HEAD across a concurrent advance and uses only read plumbing', async (t) => {
  const f = fixture(t);
  seed(f);
  const old = f.commit();
  f.write('PROJECT.md', '---\nproject: next-domain\n---\n');
  f.write(notePath, '---\ntype: note\nstatus: active\n---\n# New revision\n');
  const next = f.commit();
  f.git('update-ref', 'HEAD', old, next);
  assert.equal(f.git('rev-parse', 'HEAD'), old);

  // Advance HEAD just after resolving it, before listing the tree. Reject any
  // command besides the intended read plumbing, including lifecycle/sync.
  f.write('bin/git', `#!/usr/bin/env bash
set -euo pipefail
printf '%s\t' "$@" >> "$SNAPSHOT_GIT_LOG"
printf '\n' >> "$SNAPSHOT_GIT_LOG"
[[ "$1 $2 $3" == '--git-dir=.git --no-replace-objects --no-optional-locks' ]]
[[ "$GIT_NO_LAZY_FETCH" == '1' && -z "$GIT_ALLOW_PROTOCOL" ]]
shift 3
case "$1" in
  rev-parse)
    [[ "$# $2 $3" == '3 --verify HEAD^{commit}' ]]
    "$SNAPSHOT_REAL_GIT" "$@"
    "$SNAPSHOT_REAL_GIT" update-ref HEAD "$SNAPSHOT_NEXT" "$SNAPSHOT_OLD"
    ;;
  ls-tree)
    [[ "$2 $3 $4 $5" == "-z --full-tree $SNAPSHOT_OLD --" ]]
    exec "$SNAPSHOT_REAL_GIT" "$@"
    ;;
  cat-file)
    [[ "$#" == 2 && ( "$2" == '--batch-check' || "$2" == '--batch' ) ]]
    exec "$SNAPSHOT_REAL_GIT" "$@"
    ;;
  *) exit 99 ;;
esac
`, { mode: 0o755 });
  const wrapperEnv = {
    PATH: `${join(f.dir, 'bin')}:${process.env.PATH}`,
    SNAPSHOT_GIT_LOG: join(f.dir, 'git.log'), SNAPSHOT_REAL_GIT: realGit, SNAPSHOT_OLD: old, SNAPSHOT_NEXT: next,
  };
  const original = Object.fromEntries(Object.keys(wrapperEnv).map((key) => [key, process.env[key]]));
  Object.assign(process.env, wrapperEnv);
  let load;
  try {
    load = await loadSnapshot(f.dir);
  } finally {
    for (const [key, value] of Object.entries(original)) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
  }
  assert.equal(f.git('rev-parse', 'HEAD'), next);
  assert.equal(load.commit, old);
  assert.equal(load.domain.project, 'snapshot-domain');
  assert.equal(load.items.get('legacy-note').title, 'Legacy note');
  const calls = readFileSync(wrapperEnv.SNAPSHOT_GIT_LOG, 'utf8').trim().split('\n');
  assert.deepEqual(calls.map((line) => line.split('\t').slice(3, 5)), [
    ['rev-parse', '--verify'], ['ls-tree', '-z'], ['ls-tree', '-z'],
    ['cat-file', '--batch-check'], ['cat-file', '--batch'], ['ls-tree', '-z'],
    ['cat-file', '--batch-check'], ['cat-file', '--batch'],
  ]);
  assert.deepEqual(calls.map((line) => line.trimEnd().split('\t')).filter((args) => args[3] === 'ls-tree')
    .map((args) => args.slice(8)), [
    ['repos/'], ['PROJECT.md', 'repos/alpha/REPO.md', 'repos/beta/REPO.md'],
    ['requirements/', 'decisions/', 'notes/', 'todos/',
      ...['alpha', 'beta'].flatMap((repo) => ['open', 'blocked', 'done', 'closed'].map((state) => `repos/${repo}/issues/${state}/`))],
  ]);
  const reloaded = await loadSnapshot(f.dir);
  assert.equal(reloaded.commit, next);
  assert.equal(reloaded.domain.project, 'next-domain');
  assert.equal(reloaded.items.get('legacy-note').title, 'New revision');
});

test('uses the selected checkout, including a linked worktree, and rejects an unborn HEAD', async (t) => {
  const f = fixture(t);
  await assert.rejects(loadSnapshot(f.dir), /no readable HEAD commit/);
  seed(f);
  const commit = f.commit();
  const worktree = join(f.dir, 'nested', 'linked');
  f.git('worktree', 'add', '--quiet', '--detach', worktree, commit);
  assert.equal((await loadSnapshot(worktree)).commit, commit);
  const subdir = join(worktree, 'notes');
  await assert.rejects(loadSnapshot(subdir), /no readable HEAD commit/);
});
