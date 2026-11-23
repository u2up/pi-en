# Role File Schema

Role definitions are Markdown files with YAML-style frontmatter followed by a
model-readable instruction body. The role-manager package validates this schema
before using a role file.

```markdown
---
name: architect
description: Designs architecture and implementation plans
icon: 🧭
thinking: high
tools: ["read", "grep", "find", "ls", "bash", "edit", "write"]
coordCommitter: architect
---

# Architect Role

## Mission
...
```

## Frontmatter fields

| Field | Required | Type | Purpose |
|-------|----------|------|---------|
| `name` | yes | string | Stable role id. Must match `^[a-z][a-z0-9_-]*$`. |
| `description` | yes | string | Human-readable role summary for selectors and help. |
| `icon` | no | string | Short visual marker for status, title, or selectors. |
| `thinking` | no | string | Requested Pi thinking level: `off`, `minimal`, `low`, `medium`, `high`, or `xhigh`. |
| `tools` | no | string list | Tool allowlist requested while the role is active. |
| `skills` | no | string list | Additive selection of already-discovered Pi skills by name; defaults to `[]`. |
| `coordCommitter` | no | string | Role value exported as `PI_EN_COORD_ROLE` for coordination helpers, such as `architect`. Helpers combine it with the agent ID to render actors like `pi/architect`. |
| `provider` | no | string | Optional provider override for future role activation. |
| `model` | no | string | Optional model override for future role activation. |

Unknown frontmatter fields are left in the parsed frontmatter for future or
project-specific extensions. They should not be required by the base roles.

The validator rejects a role file when `name` or `description` is missing or
empty. It also rejects malformed known fields such as a non-list `tools` value
or an unsupported `thinking` value.

## Role-selected skills

Add skills to any role's frontmatter without changing the extension:

```yaml
skills:
  - agent-coordination
  - architecture-review
```

Inline lists (`skills: ["agent-coordination"]`) also work. Names must use
lowercase letters, numbers, and single separating hyphens, at most 64
characters. Names are trimmed and deduplicated in declaration order. Invalid
lists invalidate the role; missing or empty lists preserve existing behavior.
The bundled architect selects `issue-decomposition`; other bundled roles have
no role-specific selections yet.

Skills must already be discoverable through Pi's user/project skill directories,
packages, or configured skill paths. The role-manager package manifest registers
Pi-en's bundled sources through `skills/` (linked to `pi-skill-templates/`
in source checkouts and embedded in Nix/non-Nix packages),
so these skills are available without copying them into user configuration.
A nested coordination checkout's customized skills are not automatically
registered; expose them explicitly when needed. Selection itself does not
install, copy, or scan files.

Before each agent run, the active role's names are resolved against Pi's skill
catalog. Selected names, descriptions, and SKILL.md paths are appended to role
guidance; full skill instructions remain lazy-loaded by the model as needed.
Other skills and explicit `/skill:name` commands remain available. Skills never
expand tools or role permissions. Skills marked `disable-model-invocation`
remain explicit-only and are not advertised by role selection.

Missing/explicit-only skills produce non-fatal warnings on the next agent run,
once per activation (or reload). If the runtime does not expose its catalog,
selection warns and adds no skill guidance; the role still works normally.

Role switches replace this guidance; `/role-clear` removes it. Resume and branch
navigation use the current role definition and current catalog, not stored skill
paths. Use `/reload` after editing definitions or adding skills. Role definitions
with the same name still override the entire lower-precedence definition; skill
lists are not implicitly merged. To extend a role, include its full desired list
in the overriding role file.

Already-read skill bodies can remain in conversation history after switching;
`/role-new` provides a clean session when isolation matters. Keep mandatory role
rules in the role body rather than relying on optional skill selection.

## Instruction body

The Markdown body should be concise and readable by the model. Base roles must
include these sections:

1. `## Mission`
2. `## Allowed actions`
3. `## Forbidden actions`
4. `## One-cycle workflow`
5. `## Expected final report`
6. `## Coordination behavior`

Custom roles should use the same section names unless they have a strong reason
not to. Missing body sections are warnings by default and can be treated as
errors for bundled/base roles.

## Validation and startup behavior

`role-manager/lib/role-schema.mjs` exposes the parser and validator used by the
extension. The package extension validates bundled role files during
`session_start` and reports each issue as a clear warning, for example:

```text
role-manager: roles/example.md: invalid role file: missing required frontmatter field "name"
```

Validation is intentionally non-fatal at Pi startup. Invalid role files are
skipped by the validator, warnings are shown through Pi UI notifications when a
UI is available, and startup continues.
