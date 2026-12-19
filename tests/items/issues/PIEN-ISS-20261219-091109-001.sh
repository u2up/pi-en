#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
cd "$repo_root"

# Fake Pi harness in the spirit of tests/role-manager-commands.sh. An
# in-process ExtensionAPI plus a deterministic model registry exercises the
# /role-defaults commands without any live provider call.
REPO_ROOT="$repo_root" node --input-type=module <<'NODE'
import assert from "node:assert/strict";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createJiti } from "/usr/local/lib/node_modules/@earendil-works/pi-coding-agent/node_modules/jiti/lib/jiti.mjs";
import { ROLE_MANAGER_STATE_CUSTOM_TYPE } from "./role-manager/lib/role-loader.mjs";

const repoRoot = process.env.REPO_ROOT;
const jiti = createJiti(import.meta.url);
const roleManager = (await jiti.import("./role-manager/extensions/role-manager.ts")).default;

const previousEnv = {
  PI_CODING_AGENT_DIR: process.env.PI_CODING_AGENT_DIR,
  PI_EN_BWRAP_COMMON_AGENT_DIR: process.env.PI_EN_BWRAP_COMMON_AGENT_DIR,
  PI_EN_COORD_ROLE: process.env.PI_EN_COORD_ROLE,
  PI_EN_COORD_DIR: process.env.PI_EN_COORD_DIR,
  PI_ACTIVE_ROLE: process.env.PI_ACTIVE_ROLE,
  PI_ROLE_MANAGER_ACTIVE_ROLE: process.env.PI_ROLE_MANAGER_ACTIVE_ROLE,
  PI_EN_INSIDE_SANDBOX: process.env.PI_EN_INSIDE_SANDBOX,
};

const tmp = mkdtempSync(join(tmpdir(), "pi-en-role-defaults-cmd-"));

// The extension resolves the store from ctx.cwd unless the environment claims
// the sandbox mount. Drop the ambient flag so the fixtures below are read.
delete process.env.PI_EN_INSIDE_SANDBOX;
delete process.env.PI_EN_BWRAP_COMMON_AGENT_DIR;
delete process.env.PI_EN_COORD_DIR;
delete process.env.PI_EN_COORD_ROLE;
delete process.env.PI_ACTIVE_ROLE;
delete process.env.PI_ROLE_MANAGER_ACTIVE_ROLE;
process.env.PI_CODING_AGENT_DIR = join(tmp, "agent");
mkdirSync(process.env.PI_CODING_AGENT_DIR, { recursive: true });

const modelTemplate = {
  api: "anthropic-messages",
  baseUrl: "",
  reasoning: true,
  input: ["text"],
  cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
  contextWindow: 1000,
  maxTokens: 100,
};

function model(provider, id, name) {
  return { provider, id, name, ...modelTemplate };
}

const models = [
  model("anthropic", "original", "Original"),
  model("anthropic", "target", "Target (role)"),
  model("openai", "preset-model", "Preset"),
  model("openai", "preset-model-2", "Preset 2"),
  model("openai", "override-model", "Override"),
];

function roleMarkdown({ name, marker, provider, model: roleModel, thinking, tools }) {
  const lines = [
    "---",
    `name: ${name}`,
    `description: Project ${name}`,
    "icon: 🧪",
  ];
  if (thinking) lines.push(`thinking: ${thinking}`);
  if (tools) lines.push(`tools: ${JSON.stringify(tools)}`);
  if (provider) lines.push(`provider: ${provider}`);
  if (roleModel) lines.push(`model: ${roleModel}`);
  lines.push(`coordCommitter: ${name}`, "---", "", `# Project ${name}`, "");
  for (const section of [
    "Mission",
    "Allowed actions",
    "Forbidden actions",
    "One-cycle workflow",
    "Expected final report",
    "Coordination behavior",
  ]) {
    lines.push(`## ${section}`, "", `${marker} ${section}.`, "");
  }
  return `${lines.join("\n")}\n`;
}

function makeProject(name) {
  const root = join(tmp, name);
  mkdirSync(join(root, ".git"), { recursive: true });
  mkdirSync(join(root, ".pi", "roles"), { recursive: true });
  return root;
}

function writeRole(root, name, options) {
  writeFileSync(
    join(root, ".pi", "roles", `${name}.md`),
    roleMarkdown({ name, marker: `PROJECT ${name}`, ...options }),
  );
}

function presetPath(root) {
  return join(root, ".pi-en", "role-defaults.json");
}

function writePreset(root, preset) {
  mkdirSync(join(root, ".pi-en"), { recursive: true });
  writeFileSync(presetPath(root), JSON.stringify({ version: 1, ...preset }));
}

function readPreset(root) {
  return JSON.parse(readFileSync(presetPath(root), "utf8"));
}

function createHarness(cwd, options = {}) {
  const entries = options.initialEntries ? [...options.initialEntries] : [];
  const builtinToolNames = options.builtinToolNames ?? [
    "read",
    "bash",
    "edit",
    "write",
    "grep",
    "find",
    "ls",
  ];
  const commands = new Map();
  const tools = new Map();
  const handlers = new Map();
  const notifications = [];
  const sentUserMessages = [];
  const state = {
    currentModel: models[0],
    thinkingLevel: "low",
    activeTools: ["read", "edit"],
    sessionFile: join(tmp, "sessions", "original.jsonl"),
  };

  const pi = {
    on(event, handler) {
      if (!handlers.has(event)) handlers.set(event, []);
      handlers.get(event).push(handler);
    },
    registerCommand(name, commandOptions) {
      commands.set(name, commandOptions);
    },
    registerTool(tool) {
      tools.set(tool.name, tool);
    },
    appendEntry(customType, data) {
      entries.push({ type: "custom", customType, data });
    },
    sendUserMessage(content, messageOptions) {
      sentUserMessages.push({ content, options: messageOptions });
    },
    getSessionName() {
      return state.sessionName;
    },
    getThinkingLevel() {
      return state.thinkingLevel;
    },
    setThinkingLevel(level) {
      state.thinkingLevel = level;
    },
    getActiveTools() {
      return [...state.activeTools];
    },
    getAllTools() {
      const builtinTools = builtinToolNames.map((name) => ({
        name,
        description: name,
        parameters: {},
        sourceInfo: { source: "builtin" },
      }));
      return [...builtinTools, ...tools.values()];
    },
    setActiveTools(active) {
      state.activeTools = [...active];
    },
    async setModel(nextModel) {
      state.currentModel = nextModel;
      return true;
    },
  };

  const ui = {
    notify(message, type) {
      notifications.push({ message, type });
    },
    async select(_title, choices) {
      return choices[0];
    },
    theme: {
      fg(_color, text) {
        return text;
      },
    },
    setStatus() {},
    setWidget() {},
    setTitle() {},
  };

  const ctx = {
    get model() {
      return state.currentModel;
    },
    cwd,
    hasUI: options.hasUI ?? true,
    modelRegistry: {
      find(provider, id) {
        return models.find((entry) => entry.provider === provider && entry.id === id);
      },
      getAll() {
        return models;
      },
    },
    sessionManager: {
      getBranch() {
        return entries;
      },
      getEntries() {
        return entries;
      },
      getSessionFile() {
        return state.sessionFile;
      },
    },
    ui,
    isIdle() {
      return true;
    },
    async waitForIdle() {},
    shutdown() {},
    async newSession() {
      return { cancelled: true };
    },
  };

  async function emit(event, payload = {}) {
    for (const handler of handlers.get(event) ?? []) {
      await handler(payload, ctx);
    }
  }

  roleManager(pi);

  return { entries, commands, tools, notifications, sentUserMessages, state, ctx, emit };
}

function latestRoleEntry(harness) {
  return [...harness.entries]
    .reverse()
    .find((entry) => entry.customType === ROLE_MANAGER_STATE_CUSTOM_TYPE);
}

function notification(harness, pattern) {
  return harness.notifications.find((notice) => pattern.test(notice.message));
}

const originalBaseline = {
  provider: "anthropic",
  model: "original",
  thinkingLevel: "low",
  tools: ["read", "edit"],
};

try {
  const projectA = makeProject("project-a");
  writeRole(projectA, "modeler", {
    provider: "anthropic",
    model: "target",
    thinking: "high",
    tools: ["read", "bash"],
  });
  writeRole(projectA, "thinker", { thinking: "minimal", tools: ["read"] });

  // --- Report with no role and no preset -----------------------------------

  const unconfigured = createHarness(projectA);
  await unconfigured.emit("session_start", { type: "session_start", reason: "startup" });
  await unconfigured.commands.get("role-defaults").handler("", unconfigured.ctx);
  assert.ok(notification(unconfigured, /role defaults:/), "report is rendered");
  assert.ok(notification(unconfigured, /session override: none/));
  assert.ok(notification(unconfigured, /saved preset: none/));
  assert.ok(notification(unconfigured, /no active role/));
  assert.equal(unconfigured.state.currentModel.id, "original", "report does not change the model");

  // --- Report with an active role and a saved preset -----------------------

  writePreset(projectA, { provider: "openai", model: "preset-model", thinking: "xhigh" });

  const active = createHarness(projectA);
  await active.emit("session_start", { type: "session_start", reason: "startup" });
  await active.commands.get("role").handler("modeler", active.ctx);
  assert.equal(active.state.currentModel.id, "preset-model");
  assert.equal(active.state.thinkingLevel, "xhigh");
  assert.deepEqual(
    latestRoleEntry(active).data.previousSettings,
    originalBaseline,
    "pre-role baseline captured",
  );

  const entriesBeforeReport = active.entries.length;
  await active.commands.get("role-defaults").handler("", active.ctx);
  assert.ok(notification(active, /saved preset: openai\/preset-model thinking=xhigh/));
  assert.ok(notification(active, /effective source: saved role preset/));
  assert.ok(notification(active, /preset path: .*role-defaults\.json/));
  assert.equal(active.state.currentModel.id, "preset-model");
  assert.equal(active.state.thinkingLevel, "xhigh");
  assert.equal(active.entries.length, entriesBeforeReport, "report must not write state");

  // --- use-current is memory-only and survives role switches ---------------

  active.state.currentModel = models.find((entry) => entry.id === "override-model");
  active.state.thinkingLevel = "medium";
  const entriesBeforeUse = active.entries.length;
  await active.commands.get("role-defaults").handler("use-current", active.ctx);
  assert.equal(active.state.currentModel.id, "override-model");
  assert.equal(active.state.thinkingLevel, "medium");
  assert.equal(
    active.entries.length,
    entriesBeforeUse,
    "use-current must not persist a role-manager session entry",
  );

  await active.commands.get("role").handler("thinker", active.ctx);
  assert.equal(active.state.currentModel.id, "override-model", "override survives a role switch");
  assert.equal(active.state.thinkingLevel, "medium");
  assert.deepEqual(active.state.activeTools, ["read"], "role tools still apply");

  await active.commands.get("role").handler("modeler", active.ctx);
  assert.equal(
    active.state.currentModel.id,
    "override-model",
    "override wins over the saved preset",
  );
  assert.equal(active.state.thinkingLevel, "medium");
  assert.deepEqual(active.state.activeTools, ["read", "bash"], "role tools still apply");

  await active.commands.get("role-defaults").handler("", active.ctx);
  assert.ok(notification(active, /session override: openai\/override-model thinking=medium/));
  assert.ok(notification(active, /effective source: session override/));
  assert.deepEqual(
    latestRoleEntry(active).data.previousSettings,
    originalBaseline,
    "baseline unchanged by commands",
  );

  // --- A fresh instance resolves only the saved preset ---------------------

  const second = createHarness(projectA);
  await second.emit("session_start", { type: "session_start", reason: "startup" });
  await second.commands.get("role").handler("modeler", second.ctx);
  assert.equal(
    second.state.currentModel.id,
    "preset-model",
    "fresh instance sees only the saved preset, not the in-memory override",
  );
  assert.equal(second.state.thinkingLevel, "xhigh");

  // --- clear drops the temporary override and reapplies the preset ---------

  const entriesBeforeClear = active.entries.length;
  await active.commands.get("role-defaults").handler("clear", active.ctx);
  assert.equal(active.state.currentModel.id, "preset-model", "clear reapplies the saved preset");
  assert.equal(active.state.thinkingLevel, "xhigh");
  assert.deepEqual(active.state.activeTools, ["read", "bash"], "clear leaves tools alone");
  assert.equal(active.entries.length, entriesBeforeClear, "clear must not write state");
  await active.commands.get("role-defaults").handler("", active.ctx);
  assert.ok(notification(active, /session override: none/));

  // --- save captures the live tuple afresh and drops the older override ----

  active.state.currentModel = models.find((entry) => entry.id === "override-model");
  active.state.thinkingLevel = "medium";
  await active.commands.get("role-defaults").handler("use-current", active.ctx);

  // Live settings change after the draft override was captured.
  active.state.currentModel = models.find((entry) => entry.id === "preset-model-2");
  active.state.thinkingLevel = "minimal";

  const entriesBeforeSave = active.entries.length;
  await active.commands.get("role-defaults").handler("save", active.ctx);
  assert.deepEqual(
    readPreset(projectA),
    { version: 1, provider: "openai", model: "preset-model-2", thinking: "minimal" },
    "save persists the fresh live tuple",
  );
  assert.equal(active.state.currentModel.id, "preset-model-2");
  assert.equal(active.state.thinkingLevel, "minimal");
  assert.equal(active.entries.length, entriesBeforeSave, "save must not write state");
  await active.commands.get("role-defaults").handler("", active.ctx);
  assert.ok(notification(active, /session override: none/), "save drops the older override");
  assert.ok(notification(active, /saved preset: openai\/preset-model-2 thinking=minimal/));
  assert.deepEqual(
    latestRoleEntry(active).data.previousSettings,
    originalBaseline,
    "baseline unchanged by save",
  );

  const third = createHarness(projectA);
  await third.emit("session_start", { type: "session_start", reason: "startup" });
  await third.commands.get("role").handler("modeler", third.ctx);
  assert.equal(third.state.currentModel.id, "preset-model-2", "new instance uses the saved tuple");
  assert.equal(third.state.thinkingLevel, "minimal");

  // --- remove clears both scopes and falls back to ordinary defaults -------

  active.state.currentModel = models.find((entry) => entry.id === "override-model");
  active.state.thinkingLevel = "medium";
  await active.commands.get("role-defaults").handler("use-current", active.ctx);

  const entriesBeforeRemove = active.entries.length;
  await active.commands.get("role-defaults").handler("remove", active.ctx);
  assert.equal(existsSync(presetPath(projectA)), false, "preset file removed");
  assert.equal(
    active.state.currentModel.id,
    "target",
    "remove falls back to the role frontmatter model",
  );
  assert.equal(
    active.state.thinkingLevel,
    "high",
    "remove falls back to the role frontmatter thinking",
  );
  assert.equal(active.entries.length, entriesBeforeRemove, "remove must not write state");
  await active.commands.get("role-defaults").handler("", active.ctx);
  assert.ok(notification(active, /session override: none/));
  assert.ok(notification(active, /effective source: role modeler frontmatter/));
  assert.deepEqual(
    latestRoleEntry(active).data.previousSettings,
    originalBaseline,
    "baseline unchanged by remove",
  );

  // --- Reload sees the removal and the ordinary role defaults --------------

  const reLoaded = createHarness(projectA, { initialEntries: [...active.entries] });
  reLoaded.state.currentModel = models[0];
  reLoaded.state.thinkingLevel = "off";
  await reLoaded.emit("session_start", { type: "session_start", reason: "reload" });
  assert.equal(reLoaded.state.currentModel.id, "target", "reload sees the removed preset");
  assert.equal(reLoaded.state.thinkingLevel, "high");

  // --- Removing a missing file still clears the local override -------------

  const noPreset = createHarness(projectA);
  await noPreset.emit("session_start", { type: "session_start", reason: "startup" });
  await noPreset.commands.get("role").handler("modeler", noPreset.ctx);
  assert.equal(noPreset.state.currentModel.id, "target");
  noPreset.state.currentModel = models.find((entry) => entry.id === "override-model");
  noPreset.state.thinkingLevel = "medium";
  await noPreset.commands.get("role-defaults").handler("use-current", noPreset.ctx);
  await noPreset.commands.get("role-defaults").handler("remove", noPreset.ctx);
  await noPreset.commands.get("role-defaults").handler("", noPreset.ctx);
  assert.ok(notification(noPreset, /session override: none/));
  assert.equal(
    noPreset.state.currentModel.id,
    "target",
    "removing a missing file still clears the local override",
  );
  assert.equal(noPreset.state.thinkingLevel, "high");

  // --- Removal does not reactivate or delete an old preset -----------------

  const oldPath = join(projectA, ".pi", "role-defaults.json");
  const oldPreset = JSON.stringify({
    version: 1, provider: "openai", model: "preset-model", thinking: "low",
  });
  writeFileSync(oldPath, oldPreset);
  const legacy = createHarness(projectA);
  await legacy.emit("session_start", { type: "session_start", reason: "startup" });
  await legacy.commands.get("role").handler("modeler", legacy.ctx);
  assert.equal(legacy.state.currentModel.id, "preset-model");
  await legacy.commands.get("role-defaults").handler("remove", legacy.ctx);
  assert.ok(notification(legacy, /legacy file left untouched/));
  assert.equal(readFileSync(oldPath, "utf8"), oldPreset);
  assert.equal(legacy.state.currentModel.id, "target");

  // --- With no active role, commands do not change live model/thinking -----

  const projectB = makeProject("project-b");
  writeRole(projectB, "modeler", {
    provider: "anthropic",
    model: "target",
    thinking: "high",
    tools: ["read", "bash"],
  });
  const idle = createHarness(projectB);
  await idle.emit("session_start", { type: "session_start", reason: "startup" });
  idle.state.currentModel = models.find((entry) => entry.id === "preset-model");
  idle.state.thinkingLevel = "xhigh";

  await idle.commands.get("role-defaults").handler("use-current", idle.ctx);
  assert.equal(idle.state.currentModel.id, "preset-model", "no-role use-current is inert");
  assert.equal(idle.state.thinkingLevel, "xhigh");
  await idle.commands.get("role-defaults").handler("clear", idle.ctx);
  assert.equal(idle.state.currentModel.id, "preset-model", "no-role clear is inert");
  await idle.commands.get("role-defaults").handler("save", idle.ctx);
  assert.equal(idle.state.currentModel.id, "preset-model", "no-role save is inert");
  assert.equal(idle.state.thinkingLevel, "xhigh");
  assert.deepEqual(readPreset(projectB), {
    version: 1,
    provider: "openai",
    model: "preset-model",
    thinking: "xhigh",
  });
  await idle.commands.get("role-defaults").handler("remove", idle.ctx);
  assert.equal(idle.state.currentModel.id, "preset-model", "no-role remove is inert");
  assert.equal(idle.state.thinkingLevel, "xhigh");
  assert.equal(existsSync(presetPath(projectB)), false);

  // --- Missing live model is an error and persists nothing -----------------

  const projectC = makeProject("project-c");
  writeRole(projectC, "modeler", {
    provider: "anthropic",
    model: "target",
    thinking: "high",
    tools: ["read", "bash"],
  });
  const noModel = createHarness(projectC);
  await noModel.emit("session_start", { type: "session_start", reason: "startup" });
  await noModel.commands.get("role").handler("modeler", noModel.ctx);
  noModel.state.currentModel = undefined;
  await noModel.commands.get("role-defaults").handler("use-current", noModel.ctx);
  await noModel.commands.get("role-defaults").handler("save", noModel.ctx);
  assert.ok(notification(noModel, /no active model/), "missing live model is reported");
  assert.equal(
    existsSync(presetPath(projectC)),
    false,
    "no partial preset is persisted without a model",
  );

  // --- Invalid arguments show usage without side effects -------------------

  const entriesBeforeInvalid = noModel.entries.length;
  await noModel.commands.get("role-defaults").handler("bogus", noModel.ctx);
  assert.ok(notification(noModel, /Usage: \/role-defaults/));
  assert.equal(noModel.entries.length, entriesBeforeInvalid);
  assert.equal(existsSync(presetPath(projectC)), false);

  // --- Injected write/remove failures keep the file and local override -----

  const projectD = makeProject("project-d");
  writeRole(projectD, "modeler", {
    provider: "anthropic",
    model: "target",
    thinking: "high",
    tools: ["read", "bash"],
  });
  const failing = createHarness(projectD);
  await failing.emit("session_start", { type: "session_start", reason: "startup" });
  await failing.commands.get("role").handler("modeler", failing.ctx);
  failing.state.currentModel = models.find((entry) => entry.id === "override-model");
  failing.state.thinkingLevel = "medium";
  await failing.commands.get("role-defaults").handler("use-current", failing.ctx);

  // An unexpected directory at the preset path makes writes and removals fail
  // without needing a mock filesystem, and holds a marker we can compare.
  mkdirSync(presetPath(projectD), { recursive: true });
  writeFileSync(join(presetPath(projectD), "marker.txt"), "keep");

  await failing.commands.get("role-defaults").handler("save", failing.ctx);
  assert.ok(notification(failing, /could not write role defaults/), "write failure is reported");
  assert.equal(readFileSync(join(presetPath(projectD), "marker.txt"), "utf8"), "keep");
  assert.equal(
    failing.state.currentModel.id,
    "override-model",
    "failed save keeps the local override",
  );
  assert.equal(failing.state.thinkingLevel, "medium");
  await failing.commands.get("role-defaults").handler("", failing.ctx);
  assert.ok(notification(failing, /session override: openai\/override-model thinking=medium/));

  await failing.commands.get("role-defaults").handler("remove", failing.ctx);
  assert.ok(notification(failing, /could not remove role defaults/), "remove failure is reported");
  assert.equal(readFileSync(join(presetPath(projectD), "marker.txt"), "utf8"), "keep");
  assert.equal(
    failing.state.currentModel.id,
    "override-model",
    "failed remove keeps the local override",
  );
  assert.equal(failing.state.thinkingLevel, "medium");

  // --- Malformed presets are reported and fall back to role defaults -------

  const projectE = makeProject("project-e");
  writeRole(projectE, "modeler", {
    provider: "anthropic",
    model: "target",
    thinking: "high",
    tools: ["read", "bash"],
  });
  mkdirSync(join(projectE, ".pi-en"));
  writeFileSync(presetPath(projectE), "{ not json");
  const malformed = createHarness(projectE);
  await malformed.emit("session_start", { type: "session_start", reason: "startup" });
  await malformed.commands.get("role").handler("modeler", malformed.ctx);
  assert.equal(malformed.state.currentModel.id, "target", "malformed preset falls back to role");
  await malformed.commands.get("role-defaults").handler("", malformed.ctx);
  assert.ok(notification(malformed, /saved preset: unavailable \(malformed\)/));
  assert.ok(notification(malformed, /could not parse role defaults JSON/));

  console.log("PIEN-ISS-20261219-091109-001 role defaults command checks passed");
} finally {
  for (const [key, value] of Object.entries(previousEnv)) {
    if (value === undefined) delete process.env[key];
    else process.env[key] = value;
  }
  rmSync(tmp, { recursive: true, force: true });
}
NODE

printf 'PIEN-ISS-20261219-091109-001 passed\n'
