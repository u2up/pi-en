#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
cd "$repo_root"

REPO_ROOT="$repo_root" node --input-type=module <<'NODE'
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  ROLE_DEFAULTS_STATUS,
  readRoleDefaults,
  removeRoleDefaults,
  resolveImplementationRoot,
  writeRoleDefaults,
} from "./role-manager/lib/role-defaults.mjs";

const tmp = mkdtempSync(join(tmpdir(), "pi-en-role-defaults-"));
const coordinationDir = join(tmp, "shared-coordination");
mkdirSync(coordinationDir, { recursive: true });

function makeProject(name) {
  const root = join(tmp, name);
  mkdirSync(join(root, ".git"), { recursive: true });
  mkdirSync(join(root, "src", "nested"), { recursive: true });
  return root;
}

function defaultsPath(root) {
  return join(root, ".pi-en", "role-defaults.json");
}

function legacyPath(root) {
  return join(root, ".pi", "role-defaults.json");
}

const projectA = makeProject("project-a");
const projectB = makeProject("project-b");
const preset = {
  provider: "anthropic",
  model: "claude-sonnet-4-5",
  thinking: "medium",
};
// A shared coordination directory must never influence store resolution.
const sharedEnv = { PI_EN_COORD_DIR: coordinationDir };

// --- Resolution rules -----------------------------------------------------

assert.equal(
  resolveImplementationRoot({ cwd: join(projectA, "src", "nested"), env: {} }),
  projectA,
  "nested launch must resolve to the Git worktree root",
);

const noGitNested = join(tmp, "no-git", "nested");
mkdirSync(noGitNested, { recursive: true });
assert.equal(
  resolveImplementationRoot({ cwd: noGitNested, env: {} }),
  noGitNested,
  "outside Git the Pi context directory is used",
);

assert.equal(
  resolveImplementationRoot({
    env: { PI_EN_INSIDE_SANDBOX: "1" },
    sandboxRoot: projectA,
  }),
  projectA,
  "sandbox launches use the mounted project root",
);

// --- Round-trip and independent readers ----------------------------------

const sentinelPath = join(projectA, "sentinel.txt");
writeFileSync(sentinelPath, "do not touch\n");

const written = writeRoleDefaults(preset, {
  cwd: join(projectA, "src", "nested"),
  env: sharedEnv,
});
assert.equal(written.ok, true, written.diagnostic);
assert.equal(written.path, defaultsPath(projectA));
assert.deepEqual(written.preset, { version: 1, ...preset });

const onDisk = JSON.parse(readFileSync(defaultsPath(projectA), "utf8"));
assert.deepEqual(onDisk, { version: 1, ...preset });
assert.deepEqual(Object.keys(onDisk).sort(), [
  "model",
  "provider",
  "thinking",
  "version",
]);

const readFromRoot = readRoleDefaults({ cwd: projectA, env: sharedEnv });
const readFromNested = readRoleDefaults({
  cwd: join(projectA, "src", "nested"),
  env: sharedEnv,
});
assert.equal(readFromRoot.status, ROLE_DEFAULTS_STATUS.OK);
assert.equal(readFromNested.status, ROLE_DEFAULTS_STATUS.OK);
assert.deepEqual(readFromRoot.preset, { version: 1, ...preset });
assert.deepEqual(readFromNested.preset, readFromRoot.preset);

assert.equal(readFileSync(sentinelPath, "utf8"), "do not touch\n");

// --- Projects sharing a coordination directory stay isolated -------------

const readB = readRoleDefaults({ cwd: projectB, env: sharedEnv });
assert.equal(readB.status, ROLE_DEFAULTS_STATUS.MISSING);
assert.equal(readB.diagnostic, undefined);
assert.equal(readB.preset, undefined);
assert.equal(existsSync(join(projectB, ".pi-en")), false, "read must not create files");

// --- Missing, malformed, unsupported, unreadable -------------------------

function projectWithDefaults(name, content) {
  const root = makeProject(name);
  mkdirSync(join(root, ".pi-en"), { recursive: true });
  writeFileSync(defaultsPath(root), content);
  return root;
}

const malformedJson = projectWithDefaults("malformed-json", "{ not json");
let result = readRoleDefaults({ cwd: malformedJson, env: {} });
assert.equal(result.status, ROLE_DEFAULTS_STATUS.MALFORMED);
assert.match(result.diagnostic, /could not parse/);
assert.equal(result.preset, undefined);

const emptyProvider = projectWithDefaults(
  "empty-provider",
  JSON.stringify({ version: 1, provider: "", model: "m", thinking: "low" }),
);
result = readRoleDefaults({ cwd: emptyProvider, env: {} });
assert.equal(result.status, ROLE_DEFAULTS_STATUS.MALFORMED);
assert.match(result.diagnostic, /provider/);

const badThinking = projectWithDefaults(
  "bad-thinking",
  JSON.stringify({ version: 1, provider: "p", model: "m", thinking: "extreme" }),
);
result = readRoleDefaults({ cwd: badThinking, env: {} });
assert.equal(result.status, ROLE_DEFAULTS_STATUS.MALFORMED);
assert.match(result.diagnostic, /thinking/);

const unsupported = projectWithDefaults(
  "unsupported-version",
  JSON.stringify({ version: 2, provider: "p", model: "m", thinking: "low" }),
);
result = readRoleDefaults({ cwd: unsupported, env: {} });
assert.equal(result.status, ROLE_DEFAULTS_STATUS.UNSUPPORTED_VERSION);
assert.match(result.diagnostic, /version 2/);

const unreadable = makeProject("unreadable");
mkdirSync(defaultsPath(unreadable), { recursive: true });
result = readRoleDefaults({ cwd: unreadable, env: {} });
assert.equal(result.status, ROLE_DEFAULTS_STATUS.UNREADABLE);
assert.ok(result.diagnostic);
assert.equal(result.preset, undefined);

// --- Paths outside the checkout are rejected -----------------------------

const escapedDir = makeProject("escaped-dir");
const outsideDir = join(tmp, "outside-dir");
mkdirSync(outsideDir, { recursive: true });
symlinkSync(outsideDir, join(escapedDir, ".pi-en"), "dir");

let escaped = writeRoleDefaults(preset, { cwd: escapedDir, env: {} });
assert.equal(escaped.ok, false);
assert.match(escaped.diagnostic, /escapes the project/);
assert.equal(existsSync(join(outsideDir, "role-defaults.json")), false);

result = readRoleDefaults({ cwd: escapedDir, env: {} });
assert.equal(result.status, ROLE_DEFAULTS_STATUS.UNREADABLE);
assert.match(result.diagnostic, /escapes the project/);

let removed = removeRoleDefaults({ cwd: escapedDir, env: {} });
assert.equal(removed.ok, false);

const brokenLink = makeProject("broken-link");
const brokenTarget = join(tmp, "missing-outside");
symlinkSync(brokenTarget, join(brokenLink, ".pi-en"), "dir");
escaped = writeRoleDefaults(preset, { cwd: brokenLink, env: {} });
assert.equal(escaped.ok, false);
assert.equal(existsSync(brokenTarget), false);

const fileLink = makeProject("file-link");
mkdirSync(join(fileLink, ".pi-en"), { recursive: true });
const outsideFile = join(tmp, "outside-file.json");
writeFileSync(outsideFile, "{}\n");
symlinkSync(outsideFile, defaultsPath(fileLink), "file");
escaped = writeRoleDefaults(preset, { cwd: fileLink, env: {} });
assert.equal(escaped.ok, false);
assert.equal(readFileSync(outsideFile, "utf8"), "{}\n");
result = readRoleDefaults({ cwd: fileLink, env: {} });
assert.equal(result.status, ROLE_DEFAULTS_STATUS.UNREADABLE);

// A chained symlink must not escape: `.pi-en -> a` with `a -> <outside>`.
const chainedLink = makeProject("chained-link");
const chainedOutside = join(tmp, "chained-outside");
mkdirSync(chainedOutside, { recursive: true });
symlinkSync(chainedOutside, join(chainedLink, "a"), "dir");
symlinkSync("a", join(chainedLink, ".pi-en"), "dir");

escaped = writeRoleDefaults(preset, { cwd: chainedLink, env: {} });
assert.equal(escaped.ok, false);
assert.match(escaped.diagnostic, /escapes the project/);
assert.equal(existsSync(join(chainedOutside, "role-defaults.json")), false);

result = readRoleDefaults({ cwd: chainedLink, env: {} });
assert.equal(result.status, ROLE_DEFAULTS_STATUS.UNREADABLE);
assert.match(result.diagnostic, /escapes the project/);

removed = removeRoleDefaults({ cwd: chainedLink, env: {} });
assert.equal(removed.ok, false);

// A dangling chained symlink must not be followed once its target exists.
const chainedBroken = makeProject("chained-broken");
const chainedBrokenTarget = join(tmp, "chained-broken-outside");
symlinkSync(chainedBrokenTarget, join(chainedBroken, "a"), "dir");
symlinkSync("a", join(chainedBroken, ".pi-en"), "dir");

escaped = writeRoleDefaults(preset, { cwd: chainedBroken, env: {} });
assert.equal(escaped.ok, false);
assert.match(escaped.diagnostic, /escapes the project/);
assert.equal(existsSync(chainedBrokenTarget), false);

// --- Atomic replacement and write failure --------------------------------

const atomic = makeProject("atomic");
writeRoleDefaults(
  { provider: "a", model: "model-1", thinking: "low" },
  { cwd: atomic, env: {} },
);
writeRoleDefaults(
  { provider: "b", model: "model-2", thinking: "high" },
  { cwd: atomic, env: {} },
);
result = readRoleDefaults({ cwd: atomic, env: {} });
assert.deepEqual(result.preset, {
  version: 1,
  provider: "b",
  model: "model-2",
  thinking: "high",
});
assert.deepEqual(
  readdirSync(join(atomic, ".pi-en")).filter((name) => name.endsWith(".tmp")),
  [],
  "atomic replacement must not leave temporary files",
);

const failing = makeProject("failing");
writeRoleDefaults(
  { provider: "keep", model: "model-keep", thinking: "low" },
  { cwd: failing, env: {} },
);
const failedWrite = writeRoleDefaults(
  { provider: "new", model: "model-new", thinking: "high" },
  {
    cwd: failing,
    env: {},
    fs: {
      writeFileSync: () => {
        throw new Error("disk full");
      },
    },
  },
);
assert.equal(failedWrite.ok, false);
assert.match(failedWrite.diagnostic, /disk full/);
result = readRoleDefaults({ cwd: failing, env: {} });
assert.deepEqual(result.preset, {
  version: 1,
  provider: "keep",
  model: "model-keep",
  thinking: "low",
});

// --- Write input validation ----------------------------------------------

const validation = makeProject("validation");
assert.equal(
  writeRoleDefaults({ provider: "", model: "m", thinking: "low" }, { cwd: validation, env: {} }).ok,
  false,
);
assert.equal(
  writeRoleDefaults({ provider: "p", model: "m", thinking: "extreme" }, { cwd: validation, env: {} }).ok,
  false,
);
assert.equal(
  writeRoleDefaults({ version: 2, provider: "p", model: "m", thinking: "low" }, { cwd: validation, env: {} }).ok,
  false,
);
assert.equal(existsSync(join(validation, ".pi-en")), false);

// --- Idempotent removal ---------------------------------------------------

const removable = makeProject("removable");
removed = removeRoleDefaults({ cwd: removable, env: {} });
assert.deepEqual(removed, {
  ok: true,
  path: defaultsPath(removable),
  removed: false,
});

writeRoleDefaults(preset, { cwd: removable, env: {} });
const firstRemove = removeRoleDefaults({ cwd: removable, env: {} });
assert.equal(firstRemove.ok, true);
assert.equal(firstRemove.removed, true);
assert.equal(existsSync(defaultsPath(removable)), false);

const secondRemove = removeRoleDefaults({ cwd: removable, env: {} });
assert.equal(secondRemove.ok, true);
assert.equal(secondRemove.removed, false);

// --- Legacy compatibility and a clean Git worktree ------------------------

const migrated = makeProject("migrated");
const git = (...args) => execFileSync("git", ["-C", migrated, ...args], { encoding: "utf8" });
git("init", "-q", "--template=");
mkdirSync(join(migrated, ".git", "info"), { recursive: true });
writeFileSync(join(migrated, ".git", "info", "exclude"), "/.pi-en/\n");
mkdirSync(join(migrated, ".pi"));
const original = JSON.stringify({ version: 1, ...preset });
writeFileSync(legacyPath(migrated), original);
git("add", ".pi/role-defaults.json");
git("-c", "user.name=Role Defaults Test", "-c", "user.email=test@example.invalid",
  "commit", "-qm", "Keep a tracked legacy preset");
const options = { cwd: migrated, env: {} };
assert.equal(readRoleDefaults(options).path, legacyPath(migrated));
assert.deepEqual(readRoleDefaults(options).preset, { version: 1, ...preset });
assert.equal(existsSync(defaultsPath(migrated)), false);

const replacement = { ...preset, thinking: "high" };
assert.equal(writeRoleDefaults(replacement, options).ok, true);
assert.equal(readRoleDefaults(options).path, defaultsPath(migrated));
assert.equal(readRoleDefaults(options).preset.thinking, "high");
assert.equal(git("status", "--porcelain"), "", "saving does not dirty the checkout");

writeFileSync(defaultsPath(migrated), "{ not json");
assert.equal(readRoleDefaults(options).status, ROLE_DEFAULTS_STATUS.MALFORMED,
  "a malformed current file must not reactivate the old preset");
assert.equal(writeRoleDefaults(replacement, options).ok, true);
const failedRemove = removeRoleDefaults({ ...options, fs: {
  renameSync: () => { throw new Error("cannot replace preset"); },
} });
assert.equal(failedRemove.ok, false);
assert.equal(readRoleDefaults(options).preset.thinking, "high");
assert.equal(removeRoleDefaults(options).removed, true);
assert.equal(removeRoleDefaults(options).removed, false);
assert.equal(readRoleDefaults(options).status, ROLE_DEFAULTS_STATUS.MISSING);
assert.equal(readFileSync(legacyPath(migrated), "utf8"), original);
assert.equal(git("status", "--porcelain"), "", "removal leaves tracked files untouched");
assert.equal(writeRoleDefaults(replacement, options).ok, true);
assert.equal(readRoleDefaults(options).preset.thinking, "high", "save re-enables defaults");

const legacyOnly = makeProject("legacy-only");
mkdirSync(join(legacyOnly, ".pi"));
writeFileSync(legacyPath(legacyOnly), original);
assert.equal(removeRoleDefaults({ cwd: legacyOnly, env: {} }).removed, true);
assert.equal(readRoleDefaults({ cwd: legacyOnly, env: {} }).status, ROLE_DEFAULTS_STATUS.MISSING);
assert.equal(readFileSync(legacyPath(legacyOnly), "utf8"), original);

const alias = makeProject("legacy-alias");
mkdirSync(join(alias, ".pi"));
mkdirSync(join(alias, ".pi-en"));
writeFileSync(legacyPath(alias), original);
symlinkSync(legacyPath(alias), defaultsPath(alias));
assert.equal(writeRoleDefaults(replacement, { cwd: alias, env: {} }).ok, false);
assert.equal(removeRoleDefaults({ cwd: alias, env: {} }).ok, false);
assert.equal(readFileSync(legacyPath(alias), "utf8"), original);

// --- Sandbox nested launch shares one file --------------------------------

const sandboxRoot = join(tmp, "sandbox-project");
mkdirSync(join(sandboxRoot, ".git"), { recursive: true });
mkdirSync(join(sandboxRoot, "deep", "nested"), { recursive: true });
const sandboxEnv = { PI_EN_INSIDE_SANDBOX: "1" };
writeRoleDefaults(preset, {
  cwd: join(sandboxRoot, "deep", "nested"),
  env: sandboxEnv,
  sandboxRoot,
});
result = readRoleDefaults({ cwd: sandboxRoot, env: sandboxEnv, sandboxRoot });
assert.equal(result.status, ROLE_DEFAULTS_STATUS.OK);
assert.equal(result.path, defaultsPath(sandboxRoot));
assert.deepEqual(result.preset, { version: 1, ...preset });

console.log("PIEN-ISS-20261219-091102-001 role defaults store checks passed");
NODE

printf 'PIEN-ISS-20261219-091102-001 passed\n'
