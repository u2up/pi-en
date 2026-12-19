#!/usr/bin/env node
import { execFile } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { promisify } from 'node:util';

const execFileAsync = promisify(execFile);
const webRoot = dirname(fileURLToPath(import.meta.url));

export const defaultPort = 8765;

/** Error raised for malformed command-line input. */
export class UsageError extends Error {}

/**
 * Read the shared help text. It lives in a file so the Bash wrapper can print
 * it without Node, keeping `--help` free of runtime checks.
 */
export function helpText() {
  return readFileSync(join(webRoot, 'usage.txt'), 'utf8');
}

export function parsePort(value) {
  if (value === undefined || !/^[0-9]+$/.test(value)) {
    throw new UsageError(`invalid --port: ${value ?? ''} (expected 0..65535)`);
  }
  const port = Number(value);
  if (!Number.isInteger(port) || port > 65535) {
    throw new UsageError(`invalid --port: ${value} (expected 0..65535)`);
  }
  return port;
}

function optionValue(argv, index, prefix, name) {
  const value = argv[index] === name ? argv[index + 1] : argv[index].slice(prefix.length);
  if (value === undefined || value === '') throw new UsageError(`${name} requires a value`);
  return value;
}

/**
 * Parse `--coord-dir` and `--port`. The shell wrapper normally resolves the
 * coordination directory first and passes it explicitly; this parser also
 * accepts `--coord-dir` for direct Node invocation and tests.
 */
export function parseWebArgs(argv) {
  let coordDir = null;
  let port = defaultPort;
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    if (arg === '-h' || arg === '--help') return { help: true, coordDir, port };
    if (arg === '--coord-dir' || arg.startsWith('--coord-dir=')) {
      coordDir = optionValue(argv, index, '--coord-dir=', '--coord-dir');
      if (argv[index] === '--coord-dir') index += 1;
      continue;
    }
    if (arg === '--port' || arg.startsWith('--port=')) {
      port = parsePort(optionValue(argv, index, '--port=', '--port'));
      if (argv[index] === '--port') index += 1;
      continue;
    }
    throw new UsageError(`unknown option: ${arg}`);
  }
  return { help: false, coordDir, port };
}

async function defaultGitCheck(dir) {
  await execFileAsync('git', ['-C', dir, 'rev-parse', '--verify', 'HEAD']);
}

/**
 * Validate the checkout, load the browser app, and start the loopback server.
 * Returns the server handle, or a numeric process exit code for a handled
 * setup error. The caller owns the process lifetime.
 */
export async function serve({
  coordDir,
  port = defaultPort,
  stdout = process.stdout,
  stderr = process.stderr,
  clock,
  codeTtlMs,
  log,
  checkGit = defaultGitCheck,
  importBrowser = () => import('./browser.mjs'),
} = {}) {
  if (typeof coordDir !== 'string' || !coordDir.trim()) {
    stderr.write('pi-en-web: coordination directory is required; pass --coord-dir DIR.\n');
    return 2;
  }
  const target = coordDir;

  try {
    await checkGit(target);
  } catch {
    stderr.write(`pi-en-web: not a coordination Git checkout with a commit: ${target}\n`);
    stderr.write('pi-en-web: initialize coordination first or pass --coord-dir DIR.\n');
    return 1;
  }

  let startBrowserApp;
  try {
    ({ startBrowserApp } = await importBrowser());
  } catch (error) {
    if (error?.code === 'ERR_MODULE_NOT_FOUND') {
      stderr.write(`pi-en-web: Web dependencies are not installed in ${webRoot}.\n`);
      stderr.write(`pi-en-web: run 'npm ci --prefix ${webRoot} --ignore-scripts' once.\n`);
      return 1;
    }
    throw error;
  }

  try {
    return await startBrowserApp({
      coordDir: target,
      port,
      clock,
      codeTtlMs,
      log,
      notify: ({ url, code }) => {
        stdout.write(`pi-en-web: listening at ${url}\n`);
        stdout.write(`pi-en-web: pairing code (valid for 5 minutes): ${code}\n`);
        stdout.write(`pi-en-web: pairing URL: ${url}pair\n`);
        stdout.write(
          'pi-en-web: open the pairing URL, enter the code, then press Ctrl-C here to stop.\n',
        );
      },
    });
  } catch (error) {
    if (error?.code === 'EADDRINUSE') {
      stderr.write(`pi-en-web: port ${port} is already in use.\n`);
      stderr.write('pi-en-web: choose another port with --port PORT or use --port 0 for a free port.\n');
      return 1;
    }
    throw error;
  }
}

async function main() {
  let parsed;
  try {
    parsed = parseWebArgs(process.argv.slice(2));
  } catch (error) {
    process.stderr.write(`pi-en-web: ${error.message}\n`);
    process.exit(2);
  }
  if (parsed.help) {
    process.stdout.write(helpText());
    process.exit(0);
  }

  const result = await serve({
    coordDir: parsed.coordDir ?? process.env.PI_EN_COORD_DIR,
    port: parsed.port,
  });
  if (typeof result === 'number') process.exit(result);

  const server = result;
  const shutdown = () => {
    server.close().catch(() => {}).finally(() => process.exit(0));
  };
  process.once('SIGINT', shutdown);
  process.once('SIGTERM', shutdown);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main();
}
