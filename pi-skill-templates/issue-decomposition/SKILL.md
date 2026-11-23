---
name: issue-decomposition
description: Decompose implementation work into dependency-ordered issues a developer can complete and validate in one role cycle, especially for pien roles serial. Use when drafting, splitting, or refining issues.
---

# Single-cycle implementation issues

## Goal

Aim for each implementation issue to be achievable and verifiable by one
developer in one role cycle, without waiting for another agent or another
interactive planning round. This is a scoping target, not a guarantee or a
reason to skip tests, hide uncertainty, or mark incomplete work done.

Use this guidance when creating or refining issues. Do not create issues or
change shared state merely because this skill is available. Follow the
project's coordination instructions and helper-first workflow; use supported
issue fields and commands rather than inventing lifecycle states.

## Decompose the work

1. Inspect the relevant interfaces, tests, and project validation commands.
2. Define one coherent, observable outcome per issue. Include its necessary
   implementation, tests, and documentation in the same issue when practical.
3. Split work if it crosses unrelated subsystems, leaves major design choices
   unresolved, requires external approval, or cannot reasonably be validated
   within one cycle. Use a bounded investigation issue when scope is unknown;
   its deliverable is evidence and a concrete follow-up plan, not speculative
   implementation.
4. Order prerequisites before dependent issues. Record dependencies explicitly
   using the project's conventions. A serial runner is not a dependency solver:
   do not assume it will reorder work or supply missing decisions automatically.
5. Keep every issue independently reviewable and testable. Avoid arbitrary
   file-count or line-count limits, splitting code from its essential tests,
   and intermediate changes that leave the repository broken.

## Issue content checklist

- **Outcome:** What observable behavior or deliverable changes, and why?
- **Scope:** What must change? What is explicitly out of scope?
- **Starting points:** Relevant paths, interfaces, constraints, and prior
  decisions. Confirm these against the repository rather than guessing.
- **Dependencies/readiness:** Required completed work, inputs, tools, and
  credentials. Make missing prerequisites visible before queuing execution.
- **Acceptance criteria:** A short list of concrete, independently checkable
  conditions. Avoid vague instructions such as "make it robust."
- **Validation:** Exact known commands or a defined manual check, expected
  results, and any justified limitations. Do not invent test commands.
- **Handoff/exception notes:** Remaining uncertainty, blocked conditions, and
  what evidence or follow-up is needed if the issue cannot finish in one cycle.

An issue is ready for serial execution when the developer can start from the
recorded context, make the bounded change, run validation, and report a result
without first needing substantial architecture decisions or unavailable inputs.
Follow the runner's documented selection and lifecycle rules; good scoping does
not itself guarantee automatic continuation or successful completion.

## Example split

Too broad: "Add authentication, migrate existing users, and deploy it."

A better dependency-ordered sequence might be:

1. Decide the authentication contract and migration policy; record the decision
   and testable interface expectations.
2. Implement the agreed credential verification interface with unit tests and
   documented failure behavior.
3. Integrate that interface into one specified request boundary, with integration
   tests and compatibility checks.
4. Implement the agreed migration with a validated rollback procedure.
5. Perform deployment only after its explicit approval and environment
   prerequisites are satisfied; do not queue it as unattended ready work while
   those prerequisites are missing.

Adjust the split to actual repository boundaries. If one step remains too broad,
refine it again before handing it to a developer.
