// Resolve only against Pi's catalog: do not scan files, install packages, or
// bypass the runtime's discovery, trust, and resource precedence decisions.
export function resolveRoleSkills(role, catalog) {
  const requested = [...new Set(role.skills ?? [])];
  if (requested.length === 0) return { skills: [], warnings: [] };
  if (!Array.isArray(catalog)) {
    return {
      skills: [],
      warnings: [`role-manager: role ${role.name}: skill catalog unavailable; role skill guidance was not added`],
    };
  }

  const skills = [];
  const warnings = [];
  for (const name of requested) {
    const skill = catalog.find((entry) => entry.name === name);
    if (!skill) {
      warnings.push(`role-manager: role ${role.name} requested missing skill: ${name}; make it discoverable by Pi and /reload`);
    } else if (skill.disableModelInvocation) {
      warnings.push(`role-manager: role ${role.name} requested explicit-only skill: ${name}; use /skill:${name} explicitly`);
    } else {
      skills.push(skill);
    }
  }
  return { skills, warnings };
}

export function formatRoleSkillsPrompt(skills) {
  if (skills.length === 0) return "";
  return `\n\n### Role-selected skills

These skills are relevant to the active role, not an exclusive allowlist.
Read a skill's SKILL.md with an already permitted tool when the task needs it;
do not load all skill bodies merely because this role is active. Other skills
remain available. Skills do not expand role permissions or allowed tools.
Only the current role's selection applies; previously read instructions may
remain in conversation history but do not activate an inactive role.

${skills.map((skill) => `- ${JSON.stringify(skill.name)}: ${JSON.stringify(skill.description)}; SKILL.md: ${JSON.stringify(skill.filePath)}`).join("\n")}`;
}
