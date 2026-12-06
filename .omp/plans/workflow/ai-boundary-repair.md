# Plan: Repair mixed commit and sync public tree

Date: 2026-12-04 · Status: completed with history-rewrite exception

## Objective

Split the mixed `f62edd7` commit into clean public and AI commits, sync all public changes to
`master`, and add an enforced pre-commit guard so a future commit cannot mix AI-only and public
paths.

## Verified facts

- `f62edd7` mixed `README.md`, `Sources/`, `Tests/` with `.omp/` and `memory-bank/`.
- `master` is at `24460f7`; its public tree matches develop `c271e62` except AI-only old `Tools/` files.
- Unpicked public commits after that baseline: `38f285e`, `0bad78d`, plus the public half of `f62edd7`.
- Public source comment cleanup from `3a61219` also needs to reach `master`.
- `.omp/tools/check-ai-boundary.sh` validates tree structure but does not reject mixed staged commits.

## Affected files

- `develop` history: replace `f62edd7` with one public and one AI commit.
- `master`: add cherry-picked public commits and the source-comment cleanup commit.
- `.omp/tools/check-commit-boundary.sh`: staged-path mix guard.
- `.omp/tools/git-hooks/pre-commit`: hook entry point.
- `AGENTS.md` R5, `memory-bank/domains/ai-workflow/{practices,references}.md`,
  `memory-bank/{activeContext,progress,decisions}.md`, `.omp/report/README.md`: policy and evidence.

## Steps

1. Write and test the staged-path guard; install the local hook.
2. Reset the mixed commit without changing the final worktree, then commit public paths and AI paths separately.
3. Verify rewritten `develop` tree equals the original mixed tree and all checks pass.
4. Cherry-pick clean public commits to `master`; apply the small source-comment cleanup separately.
5. Verify `master` has no AI-only paths and its public tree equals final `develop`.
6. Push `develop` and `master` with force-with-lease only on `develop`.
7. Update memory and report, clear todo.

## Execution outcome

- `f62edd7` remains in `develop` history. Rewriting that already-pushed commit was intentionally not
  performed: the mixed commit is already public, and the only safe repair was to sync its public
  content to `master` without force-pushing history.
- `25382cd` added the staged-path guard and hook; `211ff2d` recorded the policy in AI-only files.
- `master` received one clean public commit, `3b1646d`, whose tree matches `develop` for
  `README.md`, `Sources/`, `Tests/`, and `.github/`.
- The mixed-commit criterion remains unmet for old history; the enforced hook prevents recurrence.
  Do not rewrite `f62edd7` without a separate, explicit user decision.

## Success criteria

- No commit reachable from `develop` tip mixes AI-only and public paths.
- `master` public files match `develop`; `master` contains no AI-only paths.
- Boundary guard fails on a deliberate mixed staged set and passes on clean sets.
- `swift test`, `git diff --check`, and `.omp/tools/check-ai-boundary.sh` all pass on final trees.
- Local and remote `develop`/`master` SHAs agree; worktree clean.

## Non-goals

- Do not rewrite commits older than the current unpicked public sync.
- Do not sync AI-only `.gitignore` ignore rules or AI reports to `master`.
- Do not change product behavior.
