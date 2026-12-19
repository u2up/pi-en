#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
REPO_ROOT="$repo_root" node --input-type=module <<'NODE'
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, existsSync, chmodSync, symlinkSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';

const root = process.env.REPO_ROOT;
const tmp = mkdtempSync(join(tmpdir(), 'pien-agents-'));
const baseEnv = { ...process.env, GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null' };
for (const key of Object.keys(baseEnv)) {
  if (/^(PIEN_|PI_EN_|PI_ACTIVE_ROLE|PI_ROLE_MANAGER_)/.test(key)) delete baseEnv[key];
}
const project = join(tmp, 'project "quoted" \\path');
const capture = join(tmp, 'capture');
const bin = join(tmp, 'bin');
const minimal = join(tmp, 'minimal');
mkdirSync(project); mkdirSync(bin); mkdirSync(minimal);
function call(command, args, { cwd = project, env = {}, status = 0 } = {}) {
  const result = spawnSync(command, args, {
    cwd, env: { ...baseEnv, ...env }, encoding: 'utf8', timeout: 30000,
  });
  assert.equal(result.error, undefined, String(result.error));
  assert.equal(result.status, status, `${command} ${args.join(' ')}\n${result.stdout}\n${result.stderr}`);
  return result;
}
function pien(args, options) { return call(join(root, 'pien'), args, options); }
function records() { return readFileSync(capture, 'utf8').split('\0').slice(0, -1); }
function resetCapture() { rmSync(capture, { force: true }); }
const stub = `#!/bin/bash
printf '%s\\0' "$PWD" "\${PIEN_AGENT:-}" "\${PI_EN_COORD_AGENT_ID:-}" "\${PI_EN_COORD_ROLE:-}" "\${PI_EN_COORD_DIR:-}" "$@" > "$PIEN_TEST_CAPTURE"
exit "\${PIEN_TEST_EXIT:-0}"
`;
writeFileSync(join(bin, 'codex'), stub); chmodSync(join(bin, 'codex'), 0o755);
const codexEnv = { PATH: `${bin}:${baseEnv.PATH}`, PIEN_AGENT: 'codex', PIEN_TEST_CAPTURE: capture };
try {
  // An independent Git root is essential even when TMPDIR is inside the repo.
  call('git', ['init', '-q', project]);
  call('git', ['config', 'user.name', 'Agent Integration Test']);
  call('git', ['config', 'user.email', 'agents@example.invalid']);
  writeFileSync(join(project, 'source.txt'), 'initial implementation\n');
  call('git', ['add', 'source.txt']);
  call('git', ['commit', '-qm', 'Initial implementation']);
  mkdirSync(join(project, 'nested'));
  pien(['Inspect this project'], { cwd: join(project, 'nested'), env: codexEnv });
  assert.deepEqual(records(), [project, 'codex', '', '', join(project, '.pi-en/coordination'), 'Inspect this project']);
  // A relative PATH entry must select the caller's binary, not one under the Git root.
  for (const dir of ['bin', 'nested/bin']) mkdirSync(join(project, dir));
  writeFileSync(join(project, 'nested/bin/codex'), stub, { mode: 0o755 });
  writeFileSync(join(project, 'bin/codex'), '#!/bin/bash\nexit 99\n', { mode: 0o755 });
  pien(['Inspect via relative PATH'], {
    cwd: join(project, 'nested'), env: { ...codexEnv, PATH: `bin:${baseEnv.PATH}` },
  });
  assert.deepEqual(records(), [project, 'codex', '', '', join(project, '.pi-en/coordination'), 'Inspect via relative PATH']);
  pien(['run', '--agent', 'codex', '--', '--agent', 'pi'], { env: { ...codexEnv, PIEN_AGENT: 'pi' } });
  assert.deepEqual(records().slice(5), ['--agent', 'pi']);
  pien(['--', '--help'], { env: codexEnv });
  assert.deepEqual(records().slice(5), ['--help']);
  pien(['--', '--', '--agent', 'pi'], { env: codexEnv });
  assert.deepEqual(records().slice(5), ['--', '--agent', 'pi']);
  pien(['Inspect'], { env: { ...codexEnv, PIEN_TEST_EXIT: '23' }, status: 23 });

  for (const args of [
    ['roles', 'serial'], ['roles', 'serial', '--agent', 'codex'],
    ['shell'], ['sandbox'], ['sandbox', 'shell'], ['raw'], ['--raw'],
    ['--runtime', 'host'], ['run', '--flake', '.#agent'], ['--devshell=agent'],
    ['--runtime', 'host', '--agent', 'codex'],
  ]) {
    resetCapture();
    const result = pien(args, { env: codexEnv, status: 2 });
    assert.match(result.stderr, /not supported for agent 'codex'/);
    assert.equal(existsSync(capture), false, 'unsupported feature launched a worker');
    assert.equal(existsSync(join(project, '.pi-en')), false, 'unsupported feature created state');
  }
  for (const args of [['--agent', 'unknown'], ['--agent'], ['--agent=']]) {
    resetCapture();
    pien(args, { env: codexEnv, status: 2 });
    assert.equal(existsSync(capture), false);
  }
  // Supply only installation/core coordination dependencies. No coding agent,
  // Bubblewrap, Nix, Node, jq, or Python is present on this PATH.
  const utilities = 'bash git env realpath sed grep awk find sort mkdir cp rm chmod ln dirname basename mktemp tar date cut tr head tail wc diff cat touch mv cmp readlink rmdir'.split(' ');
  for (const name of utilities) {
    const path = call('bash', ['-c', 'command -v "$1"', 'test', name]).stdout.trim();
    symlinkSync(path, join(minimal, name));
  }
  const minimalEnv = { PATH: minimal, PIEN_AGENT: 'codex' };
  const missing = pien(['Inspect'], { env: minimalEnv, status: 127 });
  assert.match(missing.stderr, /codex was not found/);
  pien(['coord', 'status', '--help'], { env: minimalEnv });
  const prefix = join(tmp, 'installed');
  call(join(root, 'scripts/pi-en-install-non-nix'), ['--check-deps', '--prefix', prefix], { env: minimalEnv });
  assert.equal(existsSync(join(prefix, 'bin/pi-en-codex')), true);
  call(join(prefix, 'bin/pien'), ['coord', 'status', '--help'], { env: minimalEnv });
  call(join(prefix, 'bin/pien'), ['Inspect installed project'], { env: codexEnv });
  assert.deepEqual(records().slice(5), ['Inspect installed project']);

  // A real helper lifecycle shared by differently identified Pi/Codex workers.
  pien(['coord', 'init', '--root', join(tmp, 'remotes'), '--project', 'demo', '--repo-id', 'demo', '--agent-id', 'seed'], { env: minimalEnv });
  const coord = join(project, '.pi-en/coordination');
  mkdirSync(join(project, 'designs'));
  for (const args of [
    ['coord', 'requirements', 'generate', '--output', 'generated.md'],
    ['coord', 'requirements', 'coverage', '--output', 'generated.md'],
  ]) {
    const result = pien(args, { env: minimalEnv, status: 127 });
    assert.match(result.stderr, /requires node on PATH/);
    assert.equal(existsSync(join(project, 'generated.md')), false);
  }
  const created = pien(['coord', 'new', '--repo-id', 'demo', '--testable', 'no', '--testability-note', 'Protocol integration fixture', 'Mixed agent issue'], { env: minimalEnv });
  const itemPath = created.stdout.trim().split('\n').at(-1);
  const id = readFileSync(join(coord, itemPath), 'utf8').match(/^id: (.+)$/m)[1];
  pien(['coord', 'push', '-m', 'Create mixed agent issue'], { env: minimalEnv });
  const worker = (agent, identity, role) => ({ ...minimalEnv, PIEN_AGENT: agent, PI_EN_COORD_AGENT_ID: identity, PI_EN_COORD_ROLE: role });
  pien(['coord', 'claim', '--repo-id', 'demo', id], { env: worker('pi', 'pi-worker', 'developer') });
  const commit = call('git', ['rev-parse', 'HEAD']).stdout.trim();
  const branch = call('git', ['branch', '--show-current']).stdout.trim();
  pien(['coord', 'done', '--repo-id', 'demo', '--implementation-ref', `demo:${branch}@${commit}`, id], { env: worker('pi', 'pi-worker', 'developer') });
  pien(['coord', 'close', '--repo-id', 'demo', id], { env: worker('codex', 'codex-reviewer', 'reviewer'), status: 1 });
  pien(['coord', 'review', '--repo-id', 'demo', '--pass', '--result', 'Inspected committed implementation', id], { env: worker('codex', 'codex-reviewer', 'reviewer') });
  pien(['coord', 'verify', '--repo-id', 'demo', '--pass', '--result', 'Protocol fixture checks passed', id], { env: worker('codex', 'codex-tester', 'tester') });
  pien(['coord', 'close', '--repo-id', 'demo', id], { env: worker('pi', 'human-closer', 'reviewer') });
  const closed = readFileSync(join(coord, `repos/demo/issues/closed/${id}.yaml`), 'utf8');
  for (const text of ['status: closed', 'reviewed: true', 'verified: true', 'id: pi-worker', 'id: codex-reviewer', 'id: codex-tester', `commit: ${commit}`]) assert.ok(closed.includes(text), text);
  // Lint needs Node for its scan; keep the rest of the fixture Node-free.
  const nodeBin = join(tmp, 'node-bin');
  mkdirSync(nodeBin);
  symlinkSync(process.execPath, join(nodeBin, 'node'));
  pien(['coord', 'lint', '--repo-id', 'demo', '--project-root', project], {
    env: { ...minimalEnv, PATH: `${nodeBin}:${minimalEnv.PATH}` },
  });

  // Startup guidance is invocation-local and uses project-owned rules/skill.
  const configBefore = call('git', ['status', '--porcelain'], { cwd: coord }).stdout;
  pien(['Inspect assigned issue'], { env: { ...codexEnv, PI_EN_COORD_AGENT_ID: 'codex-reviewer', PI_EN_COORD_ROLE: 'reviewer' } });
  const args = records().slice(5);
  assert.equal(args[0], '-c');
  const context = JSON.parse(args[1].slice('developer_instructions='.length));
  assert.ok(context.includes(join(coord, 'AGENTS.md')));
  assert.ok(context.includes(join(coord, '.pi/skills/agent-coordination/SKILL.md')));
  assert.ok(context.includes('Active role: reviewer'));
  assert.ok(context.includes('claim\nhas pushed successfully'));
  assert.equal(args.at(-1), 'Inspect assigned issue');
  assert.equal(call('git', ['status', '--porcelain'], { cwd: coord }).stdout, configBefore);
  mkdirSync(join(project, '.pi/roles'), { recursive: true });
  const override = join(project, '.pi/roles/reviewer.md');
  writeFileSync(override, '# Project reviewer\n');
  pien(['Review'], { env: { ...codexEnv, PI_EN_COORD_ROLE: 'reviewer' } });
  assert.ok(JSON.parse(records()[6].slice('developer_instructions='.length)).includes(override));
  resetCapture();
  pien(['Review'], { env: { ...codexEnv, PI_EN_COORD_ROLE: '../bad' }, status: 2 });
  assert.equal(existsSync(capture), false);
  pien(['Review'], { env: { ...codexEnv, PI_EN_COORD_ROLE: 'unknown-role' }, status: 2 });
  assert.equal(existsSync(capture), false);
  call(join(prefix, 'bin/pien'), ['Review installed'], { env: { ...codexEnv, PI_EN_COORD_ROLE: 'tester' } });
  assert.ok(JSON.parse(records()[6].slice('developer_instructions='.length)).includes(join(prefix, 'share/pi-en/role-manager/roles/tester.md')));
  console.log('pien agent integration tests passed');
} finally {
  rmSync(tmp, { recursive: true, force: true });
}
NODE
