#!/usr/bin/env node
// Generate dependency license notices for the bundled Web runtime.
//
// Usage:
//   node scripts/pi-en-web-license-notices.mjs web/node_modules
//
// The release build uses this to produce web/LICENSE.notices so a non-Nix
// install can ship the pinned production dependencies with their notices and
// without running npm.
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

const nodeModules = process.argv[2];
if (!nodeModules || !existsSync(nodeModules) || !statSync(nodeModules).isDirectory()) {
  process.stderr.write('pi-en-web-license-notices: pass a node_modules directory\n');
  process.exit(2);
}

function sortedDirents(dir) {
  return readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name));
}

/** List top-level package directories, expanding scopes and skipping .bin. */
function packageDirs(root) {
  const dirs = [];
  for (const entry of sortedDirents(root)) {
    if (!entry.isDirectory() || entry.name === '.bin') continue;
    if (entry.name.startsWith('@')) {
      const scope = join(root, entry.name);
      for (const scoped of sortedDirents(scope)) {
        if (scoped.isDirectory()) dirs.push(join(scope, scoped.name));
      }
      continue;
    }
    dirs.push(join(root, entry.name));
  }
  return dirs;
}

/** Return the first top-level LICENSE/COPYING file text, if present. */
function licenseText(dir) {
  for (const name of readdirSync(dir).sort()) {
    if (!/^(licen[cs]e|copying)/i.test(name)) continue;
    const path = join(dir, name);
    if (statSync(path).isFile()) return readFileSync(path, 'utf8');
  }
  return null;
}

function licenseLabel(pkg) {
  if (typeof pkg.license === 'string') return pkg.license;
  if (pkg.license && typeof pkg.license.type === 'string') return pkg.license.type;
  if (Array.isArray(pkg.licenses)) {
    return pkg.licenses.map((entry) => entry.type ?? entry).filter(Boolean).join(' OR ') || 'see below';
  }
  return 'see below';
}

const lines = ['pi-en Web dependency license notices', '='.repeat(35), ''];
for (const dir of packageDirs(nodeModules)) {
  let pkg;
  try {
    pkg = JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8'));
  } catch {
    continue;
  }
  const name = pkg.name || dir.split('/').pop();
  const text = licenseText(dir);
  lines.push(`${name} ${pkg.version ?? 'unknown'} (${licenseLabel(pkg)})`);
  lines.push('-'.repeat(60));
  lines.push((text ?? 'No license text was included in this package.').trimEnd());
  lines.push('');
}

process.stdout.write(`${lines.join('\n')}\n`);
