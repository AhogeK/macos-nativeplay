# Master / Develop Branch Split Design

Date: 2026-12-02 · Status: draft · Approach: current-tree split (chosen by user)

## Intent

Prepare the repository for public/open-source use by making `master` the human-facing primary branch and `develop` the home for AI-assisted work, internal reports, plans, and experiment tooling. The current `main` branch is replaced by `master`; no history rewrite is requested.

## Goals

- `master` tree contains only code, tests, vendored dependencies, licenses, CI, and documentation intended for humans evaluating or building the open-source project.
- `develop` tree contains every AI/internal artifact currently tracked, unchanged in path and content.
- Remote default branch becomes `master`; remote `main` is removed.
- CI runs for pushes to both `master` and `develop`.
- Existing tag `v0.2.0-fg-baseline` remains at `f8ce164` and is not moved or deleted.

## Non-goals

- No rewrite of the 60 existing commits.
- No purging of AI paths from old commits reachable from `master`; the tag and old history still contain them. This is the accepted tradeoff of the chosen approach.
- No restructuring of files inside `develop`; AI/internal content stays at its current paths so links and history remain stable.
- No product-code changes.

## Constraints

- The current tree is clean at `f8ce164`; `origin/main` also points there.
- Git write authorization is limited to the branch/tag/default-branch operations described here; no push was authorized for unrelated branches.
- Destructive operations (remote `main` deletion, local `main` deletion) happen only after `master` and `develop` are pushed and verified.
- `master` must remain buildable: removing reports/plans must not reference deleted files from README or `.gitignore`.

## Approaches considered

1. **Current-tree split (chosen)** — create `master` from `main`, remove AI paths in a new commit, create `develop` from the original `main`, carry only the CI/README branch-name update to `develop`. Preserves history and tag; old commits still expose AI docs. Lowest risk and matches the user's "tree clean" choice.
2. **Orphan-root `master`** — build a clean root commit with only human-facing files; `develop` keeps full history. Makes AI content unreachable from `master`, but loses shared history and complicates release provenance.
3. **History rewrite** — rewrite all 60 commits to remove AI paths from every `master` commit. Strongest cleanliness, but risky on a pushed repository and would require recreating the released tag.

## Decisions

- Branch topology:

f8ce164 (old main, tag v0.2.0-fg-baseline)
├─ develop
│  ├─ docs: add branch split design and implementation plan
│  └─ cherry-pick the CI/README branch-name commit only
└─ master
   ├─ chore: point CI and README at master/develop
   └─ chore: remove AI/internal artifacts from master tree

- `develop` is created from the original `main` commit, so every AI path remains present there.
- Master commits are split so the branch-name update can be carried to `develop` without carrying deletions.
- `README.md` loses the `docs/`, `plans/` source-layout row and the `main` release wording becomes `master` / `develop`.
- `.github/workflows/build.yml` triggers `push` on `[master, develop]`; tag-triggered releases remain unchanged.

## File classification

### Keep on `master`

- `LICENSE`, `README.md`, `Package.swift`, `.gitignore`, `.gitmodules`
- `.github/`
- `Sources/`, `Tests/`
- `assets/`, `patches/`, `vendor/`
- `Tools/build-chiaki.sh`, `Tools/make-app.sh`, `Tools/make-demo.swift`, `Tools/make-sample.swift`, `Tools/pin-uuid.py`

### Keep only on `develop`

- `.omp/` — all reports, probes, logs, screenshots, and local-report ignore rules
- `plans/` — all implementation plans and roadmaps
- `docs/` — implementation reports, expert handoffs, learnings, superpowers specs/plans
- `.omp/tools/relight/` — neural training / teacher / extract tooling
- `.omp/tools/gen-fsrcnnx.py` — model/shader generation experiment
- `.omp/tools/hdr-idle-watchdog.sh` — internal HDR memory diagnostic
- `.gitignore` lines for `.omp/report/local/`, `.omp/report/**/clear-metal/`, `.omp/tools/relight/.venv/`, and `.omp/tools/relight/data/`

## Execution steps

1. Create `develop` from current `HEAD` first, so untracked design/plan docs become tracked AI content on `develop` and are not lost when `master` deletes `docs/`.
2. Commit the branch-split design and implementation plan on `develop`.
3. Create `master` from `f8ce164`.
4. On `master`, commit the CI/README branch-name update alone.
5. On `master`, commit deletion of all develop-only paths and master-only `.gitignore` cleanup.
6. Cherry-pick the CI/README branch-name commit onto `develop`.
7. Verify both trees with path lists and diffs.
8. Push `master` and `develop`.
9. Set remote default branch to `master` (GitHub CLI if available, otherwise report the exact manual setting).
10. Delete remote `main`, then local `main`.
11. Run focused verification on `master`; confirm clean status and remote refs.

## Verification criteria

- `git ls-tree -r --name-only master` contains none of the develop-only paths.
- `git ls-tree -r --name-only develop` contains all develop-only paths.
- `git diff --name-status master develop` shows only develop-only paths.
- `git status --short --branch` is clean on the checked-out branch.
- `git tag -l` still contains `v0.2.0-fg-baseline`, pointing to `f8ce164`.
- `origin/main` no longer exists; `origin/master` and `origin/develop` point to the new branch heads.
- CI workflow triggers `[master, develop]` and has no stale `main` trigger.
- `swift test` and `Tools/make-app.sh` pass on `master`.

## Risks

- Old reachable commits and the existing tag still contain AI docs; this was explicitly accepted.
- Deleting remote `main` changes clone defaults and external links; GitHub usually redirects branch references, but forks and bookmarks may need manual updates.
- If GitHub CLI is unavailable or unauthenticated, default-branch change must be done in repository settings; in that case the code split is still complete but the default branch change is reported as pending.
