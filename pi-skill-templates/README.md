# Bundled Pi-en skills

This directory is the canonical source of Pi-en workflow skills. Every skill
lives in `<name>/SKILL.md` with `name` and `description` frontmatter. Add future
skills here; the role-manager package's `pi.skills` manifest discovers them
without adding extension code or editing a registry.

## Distribution versus selection

- **Common availability:** Every bundled skill is discoverable whenever the
  role-manager package is loaded, including without an active role. Pi loads
  full instructions only when needed or explicitly invoked with `/skill:name`.
- **Per-role recommendation:** Add a skill name to `skills` in a bundled role
  file under `role-manager/roles/`. Project role overrides can select different
  names. This is additive guidance, not access control; other skills remain
  available. Keep mandatory rules in the role body or applicable `AGENTS.md`.

The architect currently recommends `issue-decomposition`. Coordination and
flake-integration skills are common workflows available to any role. Names
should be stable and descriptive to avoid collisions with user/project skills;
normal Pi discovery, diagnostics, and package filtering still apply.

## Package layouts

In source checkouts, `role-manager/skills` is a relative link to this directory.
The manifest declares `./skills` explicitly so Pi traverses this linked root.
Nix and non-Nix packaging replace the link with an embedded directory; the
installed package needs no sibling mount for discovery inside the sandbox.
Non-Nix support payloads also retain the canonical templates for coordination
scaffolding. Disabling role-manager auto-loading disables this discovery path
unless the package is loaded through another explicit setting.

The coordination initializer also copies the `agent-coordination` templates
into the project's coordination checkout. Those project-owned copies can be
updated through the coordination rules-upgrade helper; updating Pi-en alone
does not overwrite them. The bundled skill instructs agents to follow the
project's coordination rules; exposing customized nested skills requires an
explicit Pi skill path and may cause a name-collision diagnostic if both copies
are registered.

## Validation

Run `bash tests/role-manager-package.sh` after changes. It uses Pi's real resource
loader to check source, standalone Nix-style, and non-Nix-style layouts, skill
metadata, architect selection, and native package skill opt-out.

## Codex coordination guidance

The direct Codex adapter points the agent to the coordination checkout's
`AGENTS.md` and project-owned agent-coordination skill, or the bundled skill
when no project-owned copy exists. It does not load the Pi role-manager
extension or change `.agents/skills` automatically. This explicit context is
needed because launching at the implementation root does not automatically
load instructions nested inside `.pi-en/coordination`. Existing coordination
copies change only through the explicit rules-upgrade helper.
