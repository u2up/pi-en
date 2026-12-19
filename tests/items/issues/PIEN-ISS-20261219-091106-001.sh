#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
cd "$repo_root"

# Fake Pi harness in the spirit of tests/role-manager-commands.sh: a minimal
# in-process ExtensionAPI with a deterministic model registry so activation,
# rejected selection, and first-prompt checks need no live provider.
REPO_ROOT="$repo_root" node --input-type=module <<'NODE'
import assert from "node:assert/strict";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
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

const tmp = mkdtempSync(join(tmpdir(), "pi-en-role-activate-"));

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

function writePreset(root, preset) {
  mkdirSync(join(root, ".pi-en"), { recursive: true });
  writeFileSync(
    join(root, ".pi-en", "role-defaults.json"),
    JSON.stringify({ version: 1, ...preset }),
  );
}

function removePreset(root) {
  rmSync(join(root, ".pi-en", "role-defaults.json"), { force: true });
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
  const rejectSelection = options.rejectSelection ?? (() => false);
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
      if (rejectSelection(nextModel)) return false;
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

  return {
    entries,
    commands,
    tools,
    notifications,
    sentUserMessages,
    state,
    ctx,
    emit,
  };
}

function roleEntry(harness) {
  return harness.entries.find(
    (entry) => entry.customType === ROLE_MANAGER_STATE_CUSTOM_TYPE,
  );
}

const originalBaseline = {
  provider: "anthropic",
  model: "original",
  thinkingLevel: "low",
  tools: ["read", "edit"],
};

try {
  // --- An instance with no selected role does not apply the preset ----------

  const projectA = makeProject("project-a");
  writeRole(projectA, "modeler", {
    provider: "anthropic",
    model: "target",
    thinking: "high",
    tools: ["read", "bash"],
  });
  writeRole(projectA, "thinker", { thinking: "minimal", tools: ["read"] });
  writePreset(projectA, {
    provider: "openai",
    model: "preset-model",
    thinking: "xhigh",
  });

  const idle = createHarness(projectA);
  await idle.emit("session_start", { type: "session_start", reason: "startup" });
  assert.equal(idle.state.currentModel.id, "original", "no role selected keeps the model");
  assert.equal(idle.state.thinkingLevel, "low", "no role selected keeps thinking");

  // --- Explicit role switch uses the saved preset ---------------------------

  const explicit = createHarness(projectA);
  await explicit.emit("session_start", { type: "session_start", reason: "startup" });
  await explicit.commands.get("role").handler("modeler", explicit.ctx);
  assert.equal(explicit.state.currentModel.id, "preset-model", "preset model beats role model");
  assert.equal(explicit.state.thinkingLevel, "xhigh", "preset thinking beats role thinking");
  assert.deepEqual(explicit.state.activeTools, ["read", "bash"], "role tools preserved");
  assert.equal(process.env.PI_EN_COORD_ROLE, "modeler", "coordination identity preserved");
  assert.deepEqual(
    roleEntry(explicit).data.previousSettings,
    originalBaseline,
    "pre-role baseline captured before the preset is applied",
  );

  // --- A fresh environment-selected worker uses the same preset -------------

  process.env.PI_ROLE_MANAGER_ACTIVE_ROLE = "modeler";
  const worker = createHarness(projectA);
  await worker.emit("session_start", { type: "session_start", reason: "startup" });
  // Checked immediately after session start, before any turn or prompt.
  assert.equal(worker.state.currentModel.id, "preset-model", "worker applies preset at startup");
  assert.equal(worker.state.thinkingLevel, "xhigh", "worker thinking set before first prompt");
  assert.ok(
    worker.state.activeTools.includes("role_cycle_done"),
    "environment-selected worker keeps role_cycle_done active",
  );
  const workerState = roleEntry(worker);
  assert.deepEqual(workerState.data.previousSettings, originalBaseline);
  assert.equal(workerState.data.envSelected, true, "env baseline persisted for later reloads");
  delete process.env.PI_ROLE_MANAGER_ACTIVE_ROLE;
  assert.equal(process.env.PI_EN_COORD_ROLE, "modeler");

  // --- Session resume and /reload read the current on-disk preset -----------

  writePreset(projectA, {
    provider: "openai",
    model: "preset-model-2",
    thinking: "minimal",
  });
  const resumed = createHarness(projectA, { initialEntries: explicit.entries });
  resumed.state.currentModel = models[0];
  resumed.state.thinkingLevel = "off";
  resumed.state.activeTools = ["ls"];
  await resumed.emit("session_start", { type: "session_start", reason: "reload" });
  assert.equal(resumed.state.currentModel.id, "preset-model-2", "reload uses current preset model");
  assert.equal(resumed.state.thinkingLevel, "minimal", "reload uses current preset thinking");

  // --- Removing a previously active preset does not leave it behind --------

  const withPreset = createHarness(projectA);
  await withPreset.emit("session_start", { type: "session_start", reason: "startup" });
  await withPreset.commands.get("role").handler("thinker", withPreset.ctx);
  assert.equal(withPreset.state.currentModel.id, "preset-model-2");
  assert.equal(withPreset.state.thinkingLevel, "minimal");

  removePreset(projectA);
  const restored = createHarness(projectA, { initialEntries: withPreset.entries });
  restored.state.currentModel = models[0];
  restored.state.thinkingLevel = "off";
  await restored.emit("session_start", { type: "session_start", reason: "reload" });
  assert.equal(
    restored.state.currentModel.id,
    "original",
    "removed preset model falls back to the pre-role model",
  );
  assert.equal(
    restored.state.thinkingLevel,
    "minimal",
    "role thinking still applies after the preset is removed",
  );

  // --- Invalid or unavailable presets warn and fall back --------------------

  const projectInvalid = makeProject("project-invalid");
  writeRole(projectInvalid, "modeler", {
    provider: "anthropic",
    model: "target",
    thinking: "high",
    tools: ["read", "bash"],
  });
  mkdirSync(join(projectInvalid, ".pi-en"));
  writeFileSync(join(projectInvalid, ".pi-en", "role-defaults.json"), "{ not json");

  const capturedWarnings = [];
  const originalWarn = console.warn;
  console.warn = (...args) => capturedWarnings.push(args.join(" "));
  process.env.PI_ROLE_MANAGER_ACTIVE_ROLE = "modeler";
  const headless = createHarness(projectInvalid, { hasUI: false });
  await headless.emit("session_start", { type: "session_start", reason: "startup" });
  console.warn = originalWarn;
  delete process.env.PI_ROLE_MANAGER_ACTIVE_ROLE;

  assert.equal(headless.state.currentModel.id, "target", "malformed preset keeps role model");
  assert.equal(headless.state.thinkingLevel, "high", "malformed preset keeps role thinking");
  assert.ok(
    capturedWarnings.some((warning) => /role defaults/.test(warning)),
    `headless warning missing: ${capturedWarnings.join(" | ")}`,
  );

  const projectMissingModel = makeProject("project-missing-model");
  writeRole(projectMissingModel, "modeler", {
    provider: "anthropic",
    model: "target",
    thinking: "high",
    tools: ["read", "bash"],
  });
  writePreset(projectMissingModel, {
    provider: "anthropic",
    model: "ghost",
    thinking: "xhigh",
  });

  const missingModel = createHarness(projectMissingModel);
  await missingModel.emit("session_start", { type: "session_start", reason: "startup" });
  await missingModel.commands.get("role").handler("modeler", missingModel.ctx);
  assert.equal(missingModel.state.currentModel.id, "target", "unavailable preset model falls back");
  assert.equal(
    missingModel.state.thinkingLevel,
    "high",
    "unavailable preset model must not apply preset thinking",
  );
  assert.ok(
    missingModel.notifications.some((notice) =>
      /model not found for saved role preset/.test(notice.message),
    ),
    "unavailable preset model is reported",
  );

  // --- Rejected model selection falls back without leaking thinking --------

  const projectReject = makeProject("project-reject");
  writeRole(projectReject, "modeler", {
    provider: "anthropic",
    model: "target",
    thinking: "high",
    tools: ["read", "bash"],
  });
  writePreset(projectReject, {
    provider: "openai",
    model: "preset-model",
    thinking: "xhigh",
  });

  const rejected = createHarness(projectReject, {
    rejectSelection: (nextModel) => nextModel.id === "preset-model",
  });
  await rejected.emit("session_start", { type: "session_start", reason: "startup" });
  await rejected.commands.get("role").handler("modeler", rejected.ctx);
  assert.equal(rejected.state.currentModel.id, "target", "rejected preset model falls back");
  assert.equal(
    rejected.state.thinkingLevel,
    "high",
    "rejected preset model must not leave preset thinking behind",
  );
  assert.ok(
    rejected.notifications.some((notice) =>
      /could not select saved role preset model/.test(notice.message),
    ),
    "rejected preset selection is reported",
  );

  // --- /role-clear restores the baseline and keeps the preset --------------

  writePreset(projectA, {
    provider: "openai",
    model: "preset-model",
    thinking: "xhigh",
  });
  const cleared = createHarness(projectA);
  await cleared.emit("session_start", { type: "session_start", reason: "startup" });
  await cleared.commands.get("role").handler("modeler", cleared.ctx);
  await cleared.commands.get("role-clear").handler("", cleared.ctx);
  assert.equal(cleared.state.currentModel.id, "original", "role-clear restores pre-role model");
  assert.equal(cleared.state.thinkingLevel, "low", "role-clear restores pre-role thinking");
  assert.deepEqual(cleared.state.activeTools, ["read", "edit"], "role-clear restores tools");
  assert.ok(
    existsSync(join(projectA, ".pi-en", "role-defaults.json")),
    "role-clear must not delete the saved preset",
  );

  // --- A second project without a preset keeps its existing defaults -------

  const projectB = makeProject("project-b");
  writeRole(projectB, "modeler", {
    provider: "anthropic",
    model: "target",
    thinking: "high",
    tools: ["read", "bash"],
  });
  const noPreset = createHarness(projectB);
  await noPreset.emit("session_start", { type: "session_start", reason: "startup" });
  await noPreset.commands.get("role").handler("modeler", noPreset.ctx);
  assert.equal(noPreset.state.currentModel.id, "target", "no-preset project uses role model");
  assert.equal(noPreset.state.thinkingLevel, "high", "no-preset project uses role thinking");

  // --- Session override wins over the saved preset (next-issue path) -------

  const projectOverride = makeProject("project-override");
  writeRole(projectOverride, "modeler", {
    provider: "anthropic",
    model: "target",
    thinking: "high",
    tools: ["read", "bash"],
  });
  writePreset(projectOverride, {
    provider: "openai",
    model: "preset-model",
    thinking: "xhigh",
  });

  const overridden = createHarness(projectOverride, {
    initialEntries: [
      {
        type: "custom",
        customType: ROLE_MANAGER_STATE_CUSTOM_TYPE,
        data: {
          activeRoleName: "modeler",
          previousSettings: originalBaseline,
          runtimeOverride: {
            provider: "openai",
            model: "override-model",
            thinking: "medium",
            source: "session override",
          },
        },
      },
    ],
  });
  await overridden.emit("session_start", { type: "session_start", reason: "startup" });
  assert.equal(overridden.state.currentModel.id, "override-model", "override beats preset");
  assert.equal(overridden.state.thinkingLevel, "medium", "override thinking beats preset");

  // An override that sets only the model still uses the next source's thinking.
  const overrideModelOnly = createHarness(projectOverride, {
    initialEntries: [
      {
        type: "custom",
        customType: ROLE_MANAGER_STATE_CUSTOM_TYPE,
        data: {
          activeRoleName: "modeler",
          previousSettings: originalBaseline,
          runtimeOverride: {
            provider: "openai",
            model: "override-model",
            source: "session override",
          },
        },
      },
    ],
  });
  await overrideModelOnly.emit("session_start", {
    type: "session_start",
    reason: "startup",
  });
  assert.equal(overrideModelOnly.state.currentModel.id, "override-model");
  assert.equal(
    overrideModelOnly.state.thinkingLevel,
    "xhigh",
    "preset thinking fills an override that declares no thinking",
  );

  console.log("PIEN-ISS-20261219-091106-001 role activation checks passed");
} finally {
  for (const [key, value] of Object.entries(previousEnv)) {
    if (value === undefined) delete process.env[key];
    else process.env[key] = value;
  }
  rmSync(tmp, { recursive: true, force: true });
}
NODE

printf 'PIEN-ISS-20261219-091106-001 passed\n'
