# Coordination Git Synchronization Protocol

The coordination repository uses ordinary Git as the synchronization and
conflict-detection mechanism.

State group names are developer-centric: `open` means developer work is needed,
`blocked` means developer work cannot proceed yet, `done` means the developer
believes the implementation is complete, and `closed` means final acceptance
after review and verification.

## Required flow

1. Pull/rebase before reading or selecting work:

   ```bash
   git pull --rebase
   ```

2. Claim one issue item by editing its YAML current-state fields:

   ```yaml
   status: claimed
   owner: <agent-id>
   updated: <timestamp>
   current:
     event: evt-XXXX
     message: msg-XXXX
   ```

3. Append a chronological `claimed` event with explicit actor/role metadata
   and a linked Markdown message under `messages:`.
4. Commit and push the claim immediately.
5. Do project work in the relevant project clone.
6. Pull/rebase the coordination repository again.
7. Update progress, blockers, links, result, or status by appending new
   events/messages and updating the top-level current-state fields.
8. When developer work is complete, move issue items to `done/`, set
   `status: done`, reset `reviewed: false` and `verified: false`, append a
   `done` event, and include structured implementation refs with `repo`,
   `branch`, and full `commit` fields where possible.
9. Reviewers and testers work from `done/`: review pass sets
   `reviewed: true`, verification pass sets `verified: true`, and either
   failure moves the item back to `open/` with a failure event explaining what
   developer work is required. Report a verification failure only for an
   observed implementation defect. For missing prerequisites, use `pien coord
   verify --block ITEM --result TEXT` with evidence instead. The reviewed done
   item stays unverified and serial automation skips it until an explicit
   `pien coord verify --resume ITEM` after the prerequisite is restored.
10. Optional integration phase: when the done reference is not reachable from
    the integration base (the developer worked on an `issue/<id>` branch),
    prepare the candidate with `pien coord integrate`, re-run the review and
    verification gate on the prepared candidate when the prepared tree changed,
    and then land with `pien coord integrate --land`. Close is blocked until the
    land is recorded. Direct-mode items carry no integration data and behave as
    before. For parallel role work, a project that sets `workspace_mode:
    issue-branch` can use `pien coord lane ITEM` to create or reuse an isolated
    issue-branch workspace (project worktree or clone plus its own coordination
    working clone) and `pien coord lane run ITEM` to run the same per-issue role
    loop inside it. Remove a lane after its work is integrated with `pien coord
    lane remove ITEM`, which preserves the `issue/<item-id>` branch.
11. Verification events should record exact commands and results. If an item is
    `testable: yes`, run or cite the matching project-repository script under
    `tests/items/.../<item-id>.sh`.
12. When an item is `done`, `reviewed: true`, and `verified: true` (and, in lane
    mode, integration has landed), move it to `closed/`, set
    `status: closed`, and append a final `closed` event.
13. Commit and push immediately.

Requirement, decision, note, and other non-issue item types may have their own
status values. They still use chronological events/messages and should link to
implementation or test evidence when relevant.

## Recommended clone settings

Run these once in each project-local coordination working clone
(`<project>/.pi-en/coordination`):

```bash
git config pull.rebase true
git config rebase.autoStash true
```

## Coordination lint policy

Full coordination lint is an integration gate, not a routine role-cycle step.
Cycles that changed no lint inputs and read-only roles run only their focused
verification; do not run full lint before every role report.

Lint inputs are:

- coordination item records;
- repo manifests and repo selection;
- item-matched test paths and executable bits under `tests/items/`;
- design `## Covers` tables;
- coordination lint code and configuration.

### Integration gate

The owning integration maintainer runs full lint once per relevant integration
candidate from the implementation checkout that owns the affected repo. For
Pi-en that is:

```bash
pien coord lint --project-root . --repo-id pi-en
```

Use the equivalent repo id and checkout for another implementation repo.
Match the coordination and implementation revisions being integrated, and use
the owning checkout to check item-test linkage and executable bits in the
correct tree. Lint does not execute tests; run them separately for verification.
Where no CI job exists, this maintainer handoff is the documented gate.

Without `--all-repos`, lint can infer the repo from the implementation
checkout. `--all-repos` validates registered repos structurally; in that mode,
lint requires repo-scoped issue scripts only for the repo explicitly selected
with `--repo-id`. It does not check script linkage in other checkouts.

### Explicit full checks

An explicit full check remains available, and `--require-done-or-closed` stays
a separate strict release option:

```bash
pi-en-coord-lint --coord-dir .pi-en/coordination --project-root . \
  --repo-id pi-en
pi-en-coord-lint --coord-dir .pi-en/coordination --project-root . \
  --require-done-or-closed
```

The lint helper checks issue status-directory consistency, closed item review
and verification flags, new-format ID/type consistency, `testable` metadata,
and item-matched test script linkage.

Coordination lifecycle helpers do not yet validate local candidates before
changing items; PIEN-ISS-20261218-184008-001 adds that guard. Until it lands,
keep full lint as the authoritative validation path for item metadata.

### Updating installed rules

Installed rule files are defaults copied by `pi-en-coord-init`; the rules
committed in the coordination repository remain authoritative. Start with a
read-only preview and review the diff:

```bash
pien coord rules upgrade --preview
```

Applying the upgrade replaces all four installed rule files (`AGENTS.md`,
`docs/SYNC_PROTOCOL.md`, `docs/ITEM_FORMAT.md`, and
`.pi/skills/agent-coordination/SKILL.md`), including committed customizations.
In customized domains, merge the relevant policy changes selectively and
commit them instead of applying the upgrade. If you intend to adopt all four
bundled defaults, run `pien coord rules upgrade`. Apply requires a clean
worktree and commits the changes in the coordination repository. No CI vendor
dependency is involved.

### Refreshing an external project

`pien update` refreshes only the Pi-en tool (the CLI and the coordination
lint scanner). It does not update rules already copied into the coordination
clone, pull coordination content, or update vendored `scripts/`. Run this
sequence from the root of the implementation checkout whose item tests you
want to check:

1. Update the Pi-en tool from the outer terminal or project devshell.
   `pien update` is blocked inside the Bubblewrap sandbox. The Nix-store
   `pien` shadows a prefix install inside a devshell, so update the
   installation the project actually launches.
   - Inside `mkPiShell`, `pien update` requires `PI_EN_NIX_SHELL=1`. With no
     arguments it only refreshes the project's `pi-en` flake input lock;
     `--url` or `--ref` can also change `flake.nix`. A consuming Nix project
     can run `nix flake update pi-en` to refresh the lock instead. After either
     Nix update, exit any old devshell and start a fresh project devshell
     before continuing. Updating the lock does not change the Nix-store paths
     on the old shell's `PATH`.
   - Outside Nix, `pien update` updates the installed prefix. For Git
     installs it reuses the recorded ref. A pinned tag or `COMMIT@BRANCH`
     will not advance to a newer `main`; pass `--ref` explicitly to select a
     newer ref, and `--url` if changing the source.

     For archive installs, bare `pien update` does not reuse the archive
     source. Use `pien update --ref REF` for the desired release, adding
     `--repo OWNER/REPO` for a fork (the default is `u2up/pi-en`), or run
     `pien update --artifact-url URL` again with the desired archive URL.

     For installs from a local checkout or unpacked archive, rerun
     `./scripts/pi-en-install-non-nix --prefix PREFIX` from the updated source
     root, using the same prefix as the existing install.
2. Fetch current coordination content:

   ```bash
   pien coord pull
   ```

3. Preview rule changes, then
   [apply or selectively merge them](#updating-installed-rules):

   ```bash
   pien coord rules upgrade --preview
   ```

4. If the project vendors coordination helpers under `scripts/`, refresh
   them from the selected Pi-en release or revision before linting: lint
   prefers the project-local requirements coverage generator when executable.
   With Node.js on `PATH`, validate coordination state and item-test linkage:

   ```bash
   pien coord lint --project-root .
   ```

   Add `--repo-id ID` if lint cannot infer the owning repo.

## Conflict handling

Git conflicts are the locking mechanism. If two agents claim, mark done,
review, verify, close, or otherwise update the same item, resolve the rebase or
push conflict conservatively.

- Preserve factual updates from both sides when possible.
- Preserve chronological order in `events:` and `messages:`.
- Ask the user when ownership or stale-claim behavior is ambiguous.
- Never force-push or rewrite public coordination history.
- Keep commits small so conflicts remain easy to inspect.
