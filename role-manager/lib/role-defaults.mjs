import {
  existsSync,
  lstatSync,
  mkdirSync,
  readFileSync,
  readlinkSync,
  realpathSync,
  renameSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { randomBytes } from "node:crypto";
import { dirname, isAbsolute, join, resolve, sep } from "node:path";
import { THINKING_LEVELS } from "./role-schema.mjs";

// Versioned on-disk contract for the implementation-checkout role defaults.
export const ROLE_DEFAULTS_VERSION = 1;
export const ROLE_DEFAULTS_FILENAME = "role-defaults.json";
export const ROLE_DEFAULTS_RELATIVE_PATH = join(".pi-en", ROLE_DEFAULTS_FILENAME);
const LEGACY_RELATIVE_PATH = join(".pi", ROLE_DEFAULTS_FILENAME);

// Pi-en mounts the selected project root read-write at this sandbox path.
export const SANDBOX_PROJECT_ROOT = "/workspace";

export const ROLE_DEFAULTS_STATUS = Object.freeze({
  OK: "ok",
  MISSING: "missing",
  MALFORMED: "malformed",
  UNSUPPORTED_VERSION: "unsupported-version",
  UNREADABLE: "unreadable",
});

const defaultFs = {
  existsSync,
  lstatSync,
  mkdirSync,
  readFileSync,
  readlinkSync,
  realpathSync,
  renameSync,
  unlinkSync,
  writeFileSync,
};

// `options.fs` is an internal seam used by tests to inject deterministic
// filesystem failures. Production callers should omit it.
function resolveFs(options = {}) {
  return { ...defaultFs, ...(options.fs ?? {}) };
}

function normalizePath(path, cwd) {
  if (!path) return undefined;
  return isAbsolute(path) ? resolve(path) : resolve(cwd, path);
}

function isWithin(root, target) {
  if (target === root) return true;
  const prefix = root.endsWith(sep) ? root : `${root}${sep}`;
  return target.startsWith(prefix);
}

function realpathOrSelf(path, fs) {
  try {
    return fs.realpathSync(path);
  } catch (_error) {
    return path;
  }
}

function findGitWorktreeRoot(cwd, fs) {
  let current = cwd;
  while (true) {
    if (fs.existsSync(join(current, ".git"))) return current;
    const parent = dirname(current);
    if (parent === current) return undefined;
    current = parent;
  }
}

/**
 * Resolve the implementation checkout that owns the role defaults.
 *
 * In Pi-en's sandbox the project is mounted at `/workspace`. Outside the
 * sandbox the Git worktree root of the Pi context directory is used, falling
 * back to that directory when it is not inside a Git worktree.
 */
export function resolveImplementationRoot(options = {}) {
  const fs = resolveFs(options);
  const env = options.env ?? process.env;

  if (env.PI_EN_INSIDE_SANDBOX === "1") {
    return normalizePath(options.sandboxRoot ?? SANDBOX_PROJECT_ROOT);
  }

  const cwd = normalizePath(options.cwd ?? process.cwd());
  return findGitWorktreeRoot(cwd, fs) ?? cwd;
}

function rejectContainment(target) {
  return {
    ok: false,
    diagnostic: `role-manager: role defaults path escapes the project: ${target}`,
  };
}

// Walk from the project root down to the target, rejecting any path component
// that is a symlink resolving outside the project. `current` is kept
// symlink-free so each `lstat` inspects only the next component. Symlink
// targets are resolved through `realpathSync`, which follows chained symlinks
// to their real location; when the chain is broken the link target is resolved
// recursively so a dangling symlink cannot be followed outside later.
function resolveSymlinkFreePath(root, target, fs, seen) {
  if (!isWithin(root, target)) return rejectContainment(target);

  const relative = target.slice(root.length).split(sep).filter(Boolean);
  let current = root;

  for (let index = 0; index < relative.length; index += 1) {
    const next = join(current, relative[index]);

    let stats;
    try {
      stats = fs.lstatSync(next);
    } catch (error) {
      if (error?.code === "ENOENT") {
        // Nothing exists from here down; the caller creates the remainder, so
        // it only has to stay lexically inside the project.
        const candidate = resolve(next, ...relative.slice(index + 1));
        return isWithin(root, candidate)
          ? { ok: true, path: candidate }
          : rejectContainment(candidate);
      }
      return rejectContainment(next);
    }

    if (!stats.isSymbolicLink()) {
      current = next;
      continue;
    }

    let linkTarget;
    try {
      linkTarget = fs.readlinkSync(next);
    } catch (_error) {
      return rejectContainment(next);
    }

    const resolvedLink = isAbsolute(linkTarget)
      ? linkTarget
      : resolve(dirname(next), linkTarget);
    if (!isWithin(root, resolvedLink)) return rejectContainment(next);

    let realNext;
    try {
      realNext = fs.realpathSync(next);
    } catch (_error) {
      // Broken chain: resolve the link target path recursively so a dangling
      // symlink cannot later be followed outside the project.
      if (seen.has(next)) return rejectContainment(next);
      seen.add(next);
      const nested = resolveSymlinkFreePath(root, resolvedLink, fs, seen);
      if (!nested.ok) return nested;
      realNext = nested.path;
    }

    if (!isWithin(root, realNext)) return rejectContainment(next);
    current = realNext;
  }

  return { ok: true, path: current };
}

function resolveContainedPath(root, relativePath, fs) {
  const rootReal = realpathOrSelf(resolve(root), fs);
  const target = resolve(rootReal, relativePath);

  if (!isWithin(rootReal, target)) return rejectContainment(target);

  const resolved = resolveSymlinkFreePath(rootReal, target, fs, new Set());
  if (!resolved.ok) return resolved;

  return { ok: true, path: resolved.path, root: rootReal };
}

function malformed(diagnostic) {
  return { valid: false, status: ROLE_DEFAULTS_STATUS.MALFORMED, diagnostic };
}

function nonEmptyString(value) {
  return typeof value === "string" && value.trim().length > 0
    ? value.trim()
    : undefined;
}

/**
 * Validate an on-disk role defaults value. Returns a clean preset containing
 * only the persisted fields when the value is valid.
 */
export function validateRoleDefaultsPreset(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    return malformed("role defaults must be a JSON object");
  }

  const version = value.version;
  if (version === undefined || !Number.isInteger(version)) {
    return malformed('role defaults "version" must be the number 1');
  }
  if (version !== ROLE_DEFAULTS_VERSION) {
    return {
      valid: false,
      status: ROLE_DEFAULTS_STATUS.UNSUPPORTED_VERSION,
      diagnostic: `unsupported role defaults version ${version}; expected ${ROLE_DEFAULTS_VERSION}`,
    };
  }

  const provider = nonEmptyString(value.provider);
  if (!provider) {
    return malformed('role defaults "provider" must be a non-empty string');
  }

  const model = nonEmptyString(value.model);
  if (!model) {
    return malformed('role defaults "model" must be a non-empty string');
  }

  const thinking = nonEmptyString(value.thinking);
  if (!thinking || !THINKING_LEVELS.includes(thinking)) {
    return malformed(
      `role defaults "thinking" must be one of ${THINKING_LEVELS.join(", ")}`,
    );
  }

  return {
    valid: true,
    status: ROLE_DEFAULTS_STATUS.OK,
    preset: { version: ROLE_DEFAULTS_VERSION, provider, model, thinking },
  };
}

/**
 * Read the stored role defaults.
 *
 * Always returns a structured result. `status: "missing"` is quiet; malformed,
 * unsupported-version, and unreadable results carry a `diagnostic` and never a
 * usable `preset`. Reading never creates or modifies a file.
 */
export function readRoleDefaults(options = {}) {
  const fs = resolveFs(options);
  const root = resolveImplementationRoot(options);
  const current = readRoleDefaultsAt(root, ROLE_DEFAULTS_RELATIVE_PATH, fs);
  if (current.disabled) {
    return { status: ROLE_DEFAULTS_STATUS.MISSING, path: current.path };
  }
  if (current.status !== ROLE_DEFAULTS_STATUS.MISSING) return current;

  const legacy = readRoleDefaultsAt(root, LEGACY_RELATIVE_PATH, fs);
  return legacy.status === ROLE_DEFAULTS_STATUS.MISSING ? current : legacy;
}

function readRoleDefaultsAt(root, relativePath, fs) {
  const contained = resolveContainedPath(root, relativePath, fs);
  if (!contained.ok) {
    return {
      status: ROLE_DEFAULTS_STATUS.UNREADABLE,
      path: resolve(root, relativePath),
      diagnostic: contained.diagnostic,
    };
  }

  const path = contained.path;
  let text;
  try {
    text = fs.readFileSync(path, "utf8");
  } catch (error) {
    if (error?.code === "ENOENT") {
      return { status: ROLE_DEFAULTS_STATUS.MISSING, path };
    }
    return {
      status: ROLE_DEFAULTS_STATUS.UNREADABLE,
      path,
      diagnostic: `could not read role defaults: ${error.message}`,
    };
  }

  let parsed;
  try {
    parsed = JSON.parse(text);
  } catch (error) {
    return {
      status: ROLE_DEFAULTS_STATUS.MALFORMED,
      path,
      diagnostic: `could not parse role defaults JSON: ${error.message}`,
    };
  }

  // Explicitly removed in this checkout, even if a legacy file still exists.
  if (parsed === null && relativePath === ROLE_DEFAULTS_RELATIVE_PATH) {
    return { status: ROLE_DEFAULTS_STATUS.MISSING, path, disabled: true };
  }

  const validation = validateRoleDefaultsPreset(parsed);
  if (!validation.valid) {
    return { status: validation.status, path, diagnostic: validation.diagnostic };
  }

  return { status: ROLE_DEFAULTS_STATUS.OK, path, preset: validation.preset };
}

/**
 * Atomically write the role defaults for the implementation checkout.
 *
 * Accepts `{ provider, model, thinking }` (and an optional `version` that must
 * equal 1). Writes a temporary sibling first and replaces the target with a
 * rename so a failure cannot truncate an existing preset. Persists only the
 * versioned contract fields.
 */
export function writeRoleDefaults(preset, options = {}) {
  const fs = resolveFs(options);
  const root = resolveImplementationRoot(options);
  const lexicalPath = resolve(root, ROLE_DEFAULTS_RELATIVE_PATH);

  const input = {
    version: preset?.version ?? ROLE_DEFAULTS_VERSION,
    provider: preset?.provider,
    model: preset?.model,
    thinking: preset?.thinking,
  };
  const validation = validateRoleDefaultsPreset(input);
  if (!validation.valid) {
    return { ok: false, path: lexicalPath, diagnostic: validation.diagnostic };
  }

  const result = writeRoleDefaultsFile(root, validation.preset, fs);
  return result.ok ? { ...result, preset: validation.preset } : result;
}

function resolveWritableRoleDefaults(root, fs) {
  const contained = resolveContainedPath(root, ROLE_DEFAULTS_RELATIVE_PATH, fs);
  if (!contained.ok) return contained;

  // Do not write through a new-path symlink to the legacy file, which may
  // be tracked. A legacy symlink pointing at the canonical file is fine.
  if (contained.path !== join(contained.root, ROLE_DEFAULTS_RELATIVE_PATH)) {
    const legacy = resolveContainedPath(root, LEGACY_RELATIVE_PATH, fs);
    if (legacy.ok && contained.path === legacy.path) {
      return { ok: false, diagnostic: "role defaults path aliases the legacy preset" };
    }
  }

  return contained;
}

function writeRoleDefaultsFile(root, value, fs) {
  const contained = resolveWritableRoleDefaults(root, fs);
  if (!contained.ok) {
    return {
      ok: false,
      path: resolve(root, ROLE_DEFAULTS_RELATIVE_PATH),
      diagnostic: contained.diagnostic,
    };
  }

  const path = contained.path;
  const parent = dirname(path);

  try {
    fs.mkdirSync(parent, { recursive: true });
  } catch (error) {
    return {
      ok: false,
      path,
      diagnostic: `could not create role defaults directory: ${error.message}`,
    };
  }

  // Re-check after creating the directory in case path resolution changed.
  const recheck = resolveWritableRoleDefaults(root, fs);
  if (!recheck.ok || recheck.path !== path) {
    return {
      ok: false,
      path,
      diagnostic: recheck.diagnostic ?? "role defaults path changed during write",
    };
  }

  const tempPath = join(
    parent,
    `${ROLE_DEFAULTS_FILENAME}.${process.pid}.${randomBytes(6).toString("hex")}.tmp`,
  );
  const content = `${JSON.stringify(value, null, 2)}\n`;

  try {
    fs.writeFileSync(tempPath, content, { mode: 0o600 });
    fs.renameSync(tempPath, path);
  } catch (error) {
    try {
      fs.unlinkSync(tempPath);
    } catch (_cleanupError) {
      // The temporary file may not exist; ignore cleanup failures.
    }
    return {
      ok: false,
      path,
      diagnostic: `could not write role defaults: ${error.message}`,
    };
  }

  return { ok: true, path };
}

/**
 * Remove the stored role defaults. Leave a local opt-out if the legacy file
 * would otherwise become active again. Never remove the legacy file.
 */
export function removeRoleDefaults(options = {}) {
  const fs = resolveFs(options);
  const root = resolveImplementationRoot(options);
  const contained = resolveWritableRoleDefaults(root, fs);
  if (!contained.ok) {
    return {
      ok: false,
      path: resolve(root, ROLE_DEFAULTS_RELATIVE_PATH),
      diagnostic: contained.diagnostic,
    };
  }

  const path = contained.path;
  const legacy = resolveContainedPath(root, LEGACY_RELATIVE_PATH, fs);
  if (!legacy.ok || (legacy.path !== path && fs.existsSync(legacy.path))) {
    if (readRoleDefaultsAt(root, ROLE_DEFAULTS_RELATIVE_PATH, fs).disabled) {
      return { ok: true, path, removed: false };
    }
    const result = writeRoleDefaultsFile(root, null, fs);
    return result.ok ? { ...result, removed: true, legacySuppressed: true } : result;
  }

  try {
    fs.unlinkSync(path);
  } catch (error) {
    if (error?.code === "ENOENT") return { ok: true, path, removed: false };
    return {
      ok: false,
      path,
      diagnostic: `could not remove role defaults: ${error.message}`,
    };
  }

  return { ok: true, path, removed: true };
}
