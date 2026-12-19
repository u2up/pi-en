# Pi-en role-manager package

This is the Pi role-manager resource package for Pi-en role template support.

It currently provides:

- a documented role file schema (`ROLE_FILE_SCHEMA.md`);
- reusable schema validation helpers (`lib/role-schema.mjs`);
- role discovery, precedence, and active-role prompt helpers
  (`lib/role-loader.mjs`);
- a lightweight Pi extension that loads base, global/common, coordination,
  and project role files, reports warnings without failing Pi startup,
  provides `/role`, `/role-clear`, `/role-defaults`, `/role-cycle`, and
  `/role-new`, registers
  the terminating `role_cycle_done` tool, applies active-role
  model/thinking/tool settings, injects only the active role body into the
  system prompt, and decorates the interactive UI with active-role status;
- base roles for `architect`, `developer`, `builder`, `tester`, and
  `reviewer`, each with its intended tool allowlist:
  - `architect`: `read`, `grep`, `find`, `ls`, `bash`, `edit`, `write`;
  - `developer`: `read`, `grep`, `find`, `ls`, `edit`, `write`, `bash`;
  - `builder`: `read`, `grep`, `find`, `ls`, `bash`, `edit`;
  - `tester`: `read`, `grep`, `find`, `ls`, `bash`, `edit`, `write`;
  - `reviewer`: `read`, `grep`, `find`, `ls`, `bash`.

Try it locally from this repository with:

```bash
pi -e ./role-manager
```

Inside the `pi-en` devshell, `pi-en` loads the Nix-packaged role manager by
default when the package path exists. The package remains inactive until a role
is selected, restored from session state, or requested through supported
environment variables. Opt out for one run with:

```bash
PI_EN_ROLE_MANAGER_AUTO=0 pi-en
```

You can still install that package path into project-local Pi settings. If you
use an installed-package workflow and want to avoid also passing the per-run
extension flag, keep using the opt-out variable:

```bash
pi-en-bwrap install -l "$PI_EN_ROLE_MANAGER_PACKAGE"
PI_EN_ROLE_MANAGER_AUTO=0 pi-en
```

Role merge order is base package roles, global agent roles, common agent
roles, coordination workspace roles, and project `.pi/roles`, with later
sources overriding earlier sources by `name`. Discovery runs on session start,
so Pi's normal `/reload` flow refreshes role files.

The loader reads active role state from `role-manager-state` custom session
entries, or from `PI_ROLE_MANAGER_ACTIVE_ROLE` / `PI_ACTIVE_ROLE` / `PI_ROLE`
when no session state has been recorded. Use:

```text
/role                       open an interactive role selector
/role <name>                activate a role in the current session
/role-clear                 clear the role and restore previous settings
/role-defaults              show the session override, saved preset, and winner
/role-defaults use-current  capture the live runtime for this session only
/role-defaults clear        drop the session override and reapply the preset
/role-defaults save         save the live runtime as the checkout preset
/role-defaults remove       delete the preset and this session's override
/role-cycle <name> <goal>   activate a role and run one bounded cycle here
/role-new <name> <goal>     start a fresh session and run one cycle there
```

### Role defaults

A saved role preset lives once per implementation checkout at
`<checkout>/.pi-en/role-defaults.json` and stores only `version`, `provider`,
`model`, and `thinking` (one of `off`, `minimal`, `low`, `medium`, `high`,
`xhigh`). The checkout is the mounted project root inside Pi-en and the Git
worktree root of the Pi context directory otherwise, so two checkouts never
share a preset and no user or agent settings are edited.

Resolution order for an active role is the session override, the saved preset,
the role's frontmatter, then the pre-role Pi model/thinking. Provider and model
are resolved as a pair through Pi's model registry, so a preset that names a
different provider that is not installed warns and falls back instead of
silently keeping a foreign model. Existing sessions that used a different
provider keep working through that fallback.

- `/role-defaults` prints the session override, the saved preset and its path,
  and which source is effective. It writes nothing.
- `/role-defaults use-current` captures the live provider/model/thinking in
  memory. It survives role switches in that session, becomes the winning
  source, and is never written to role-manager session entries or settings. A
  reload, resume, or `/role-new` starts fresh and resolves the saved preset or
  normal role defaults again, even if Pi recorded the effective model change.
- `/role-defaults clear` drops only the in-memory override and reapplies the
  saved preset or normal role defaults to the active role.
- `/role-defaults save` captures the live tuple afresh, writes the preset
  atomically, then drops any older override and uses the saved values here.
  A missing live model or unsupported thinking level reports an error instead
  of writing a partial preset.
- `/role-defaults remove` removes the preset and clears this session's
  override, returning an active role to its ordinary defaults. A missing
  preset still clears the override; a filesystem error leaves the preset and
  the override unchanged. If a legacy preset exists, removal records `null`
  in the new file so the legacy preset does not come back.

The coordination setup and default serial runner exclude `/.pi-en/` from
Git. A checkout without those excludes can add `/.pi-en/role-defaults.json`
locally in Git's `info/exclude`. The legacy path `.pi/role-defaults.json` is
read only when the new file is absent. To migrate an untracked legacy file,
from the checkout root, check that the new path is unused and run:

```bash
mkdir -p .pi-en
mv -n .pi/role-defaults.json .pi-en/role-defaults.json
```

Do not move a tracked legacy file unless you intend to change the project.
`save` writes only to the new path; no command rewrites or deletes the legacy
file.

Commands update an active role without a new activation, prompt, or session,
and leave the role baseline, tool selection, and cycle state alone. With no
active role they may capture, report, save, clear, or remove, but they never
change the live model or thinking. `/role-clear` is unchanged: it deactivates
the role and restores the pre-role state rather than applying the preset.

### Bundled skills

The package's native `pi.skills` manifest exposes Pi-en's skills to every role,
including when no role is active:

- `agent-coordination`: helper-first shared coordination workflows;
- `pi-en-flake-integration`: integrating Pi-en into an external project flake;
- `issue-decomposition`: drafting bounded, dependency-ordered implementation
  issues suitable for a single developer cycle.

Canonical sources live in `pi-skill-templates/`. In source checkouts,
`role-manager/skills` links to that directory. Nix and non-Nix packaging replace
that link with a self-contained `skills/` directory, so discovery works even
when the sandbox mounts only the package. The manifest declares `./skills`.
No additional discovery extension is needed. Pi's normal package skill filters
and `pi config` remain available. Auto-loading the role-manager package makes
these skills discoverable, not eagerly read. Disabling package auto-loading
also removes this discovery path unless the package is installed explicitly.

### Extensible skill selection

Role frontmatter can opt into an additive, lazy-loaded skill selection:

```yaml
skills: ["agent-coordination", "architecture-review"]
```

Add/remove names in the role file and run `/reload`; no extension code changes
are needed. Skills must already be discoverable by Pi. On the next agent run,
role-manager advertises selected skill metadata, not full instruction bodies.
Missing skills warn without blocking the role, and explicit-only skills remain
explicit-only. Other skills stay available, and tool permissions are unchanged.
Switching or clearing roles replaces/removes the selection, but cannot erase
already-read instructions from history; use `/role-new` for clean separation.
The bundled architect selects `issue-decomposition`; other bundled roles have
no role-specific selections yet. See
[`ROLE_FILE_SCHEMA.md`](ROLE_FILE_SCHEMA.md#role-selected-skills) for validation,
override, and compatibility details.

Role activation persists the active role plus the pre-role model, thinking
level, and tool selection in the Pi session. When a role requests tools, the
extension activates the requested tools that the host Pi runtime has
registered and reports a warning naming any missing tools instead of silently
ignoring them. `/role-cycle` sends a bounded
one-cycle kickoff prompt in the current session, enables `role_cycle_done` for
that cycle, and instructs the model to call it as the final action with a
structured summary. If the tool is unavailable, the prompt asks for the role's
normal prose final report instead of JSON. `/role-new` uses Pi's session
replacement API, asks Pi to keep the existing UI screen visible, records the
parent session, names the fresh session with a role prefix, and starts the
cycle from the replacement-session context. While a role is active, the
extension updates the footer status and terminal title. `/role-cycle` includes
the role's one-cycle checklist in the kickoff prompt instead of keeping a
persistent checklist above later prompts. `/role-clear` removes active role UI
decorations. While a role is active, the
extension also exports `PI_EN_COORD_ROLE` to Pi subprocesses using the role's
`coordCommitter` value, or the role name when `coordCommitter` is omitted.

## Direct Codex role guidance

`PI_EN_COORD_ROLE=reviewer pien --agent codex` loads guidance from the
implementation repository's `.pi/roles/reviewer.md`, falling back to the
bundled role. The adapter asks Codex to follow the Markdown body; it does not
load this Pi extension, enforce Pi tool lists, set thinking levels, or expose
`role_cycle_done`. Codex serial role automation is not supported yet.
Worker identity remains `PI_EN_COORD_AGENT_ID`, independently of the selected
runtime and role.
