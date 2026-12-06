# Master / Develop Branch Split Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `master` the clean public branch and `develop` the complete AI/internal development branch, replacing `main` without rewriting history.

**Architecture:** Branch from the current clean `f8ce164`. Commit the design and plan docs on `develop` first so `docs/` remains develop-only. Build `master` from the same commit with two atomic commits: branch-name updates, then AI/internal deletions. Carry only the branch-name update to `develop` via cherry-pick, push both branches, change the remote default, delete `main`, and verify.

**Tech Stack:** Git, GitHub CLI (if authenticated), Swift Package tests, existing `Tools/make-app.sh`.

**Spec:** `docs/superpowers/specs/2026-12-02-master-develop-split-design.md`

## Global Constraints

- No history rewrite of the 60 existing commits.
- Tag `v0.2.0-fg-baseline` stays at `f8ce164` and is not moved or deleted.
- The entire `docs/` directory is AI/internal content and must not exist on `master`.
- `README.md` on `master` must not advertise `docs/` or `plans/`.
- CI must trigger on `master` and `develop`; tag-triggered releases remain unchanged.
- Use the eval `commit` namespace for commits; do not use `git add` or `git commit`.
- Push only `master`, `develop`, and the default-branch/main deletion operations described here.
- Do not push or recreate the existing tag.

## Review Focus

- `docs/` on `master`: must be absent, including the design and plan docs.
- `.omp/`, `plans/`, `.omp/tools/relight/`, `.omp/tools/gen-fsrcnnx.py`, `.omp/tools/hdr-idle-watchdog.sh` on `master`: must be absent.
- `.gitignore` on `master`: must have no `.omp-report`, `.omp/report`, or `Tools/relight` rules.
- `README.md` and `.github/workflows/build.yml`: no stale `main` trigger or removed-directory reference.
- AI content on `develop`: all develop-only paths must remain present.

---

### Task 1: Create `develop` and preserve AI design docs

**Files:**
- Modify: `docs/superpowers/specs/2026-12-02-master-develop-split-design.md` (already written)
- Create: `docs/superpowers/plans/2026-12-02-master-develop-split.md`

**Interfaces:**
- Consumes: clean tree at `f8ce164`; untracked design/plan docs under `docs/`.
- Produces: local branch `develop` at a commit containing all original AI/internal paths plus the branch-split docs.

- [ ] **Step 1: Write this plan file**

Create `docs/superpowers/plans/2026-12-02-master-develop-split.md` with this plan.

- [ ] **Step 2: Create `develop` from the current clean commit**

```bash
git switch main
git switch -c develop
git status --short --branch
```

Expected: on `develop`, status shows the design and plan docs as untracked.

- [ ] **Step 3: Commit the branch-split docs on `develop`**

Use eval `commit` namespace:

```js
const d = await commit.draft({ agents: "*" });
await d.only("docs/superpowers/specs/2026-12-02-master-develop-split-design.md", "docs/superpowers/plans/2026-12-02-master-develop-split.md");
await d.take("docs/superpowers/specs/2026-12-02-master-develop-split-design.md");
await d.take("docs/superpowers/plans/2026-12-02-master-develop-split.md");
return await d.commit("docs: record master/develop branch split");
```

Expected: commit succeeds; working tree clean.

- [ ] **Step 4: Verify develop-only docs are tracked**

```bash
git ls-tree -r --name-only HEAD -- docs/superpowers/specs/2026-12-02-master-develop-split-design.md docs/superpowers/plans/2026-12-02-master-develop-split.md
```

Expected: both paths printed.

---

### Task 2: Build clean `master` tree

**Files:**
- Modify: `.github/workflows/build.yml:8`
- Modify: `README.md:202`
- Modify: `README.md:212`
- Modify: `.gitignore`
- Delete: `.omp/`, `plans/`, `docs/`, `.omp/tools/relight/`, `.omp/tools/gen-fsrcnnx.py`, `.omp/tools/hdr-idle-watchdog.sh`

**Interfaces:**
- Consumes: `develop` doc commit and original commit `f8ce164`.
- Produces: local branch `master` with two commits: branch-name update, then AI/internal deletion.

- [ ] **Step 1: Create `master` from the original commit**

```bash
git branch master f8ce164
git switch master
git status --short --branch
```

Expected: on `master`; clean tree; no `docs/` design/plan files present.

- [ ] **Step 2: Update CI and README branch references**

Apply exactly:
- `.github/workflows/build.yml`: `branches: [main]` → `branches: [master, develop]`
- `README.md` source layout: remove the `| docs/, plans/ | Design notes and measurement history |` row.
- `README.md` releasing paragraph: “for every push to `main`” → “for every push to `master` or `develop`”.

- [ ] **Step 3: Commit branch-name update alone**

Use eval `commit` namespace with only `.github/workflows/build.yml` and `README.md`.

```js
return await d.commit("chore: point CI and README at master/develop");
```

Expected: commit contains no deleted AI paths.

- [ ] **Step 4: Delete develop-only paths and clean `.gitignore`**

Remove:
- `.omp/`
- `plans/`
- `docs/`
- `.omp/tools/relight/`
- `.omp/tools/gen-fsrcnnx.py`
- `.omp/tools/hdr-idle-watchdog.sh`

Remove these `.gitignore` lines/comments:
- `# Local historical review archives, not part of the tracked report index`
- `.omp/report/local/`
- `# Large report screenshots; keep the markdown and regenerate images locally`
- `.omp/report/**/clear-metal/`
- `# Neural grade training environment, data and model cache (Tools/relight)`
- `.omp/tools/relight/.venv/`
- `.omp/tools/relight/data/`

- [ ] **Step 5: Commit AI/internal deletion**

Use eval `commit` namespace with only the deletion paths and `.gitignore`.

```js
return await d.commit("chore: remove AI/internal artifacts from public master");
```

Expected: clean tree; `master` has exactly two new commits after `f8ce164`.

---

### Task 3: Carry branch-name update to `develop`

**Files:**
- Modified on `develop`: `.github/workflows/build.yml`, `README.md`

**Interfaces:**
- Consumes: `master` commit `chore: point CI and README at master/develop`.
- Produces: `develop` with branch-name update and all AI/internal content intact.

- [ ] **Step 1: Switch to `develop` and cherry-pick only the branch-name commit**

```bash
git switch develop
CID=$(git rev-list --max-count=1 --grep='^chore: point CI and README at master/develop$' master)
git cherry-pick "$CID"
```

Expected: no conflict; `develop` still contains all AI/internal paths.

- [ ] **Step 2: Verify cherry-picked tree**

```bash
git status --short --branch
git ls-tree -r --name-only HEAD -- docs .omp plans Tools/relight .omp/tools/gen-fsrcnnx.py .omp/tools/hdr-idle-watchdog.sh | head -20
```

Expected: clean tree; listed paths exist.

---

### Task 4: Push branches and replace `main`

**Files:** none.

**Interfaces:**
- Consumes: local `master` and `develop`.
- Produces: remote `master` and `develop`; remote default branch `master`; no remote `main`.

- [ ] **Step 1: Pre-push verification**

```bash
git log --oneline --decorate --graph --all -8
git status --short --branch
git diff --name-status master develop
```

Expected:
- `master` has two new commits after `f8ce164`.
- `develop` has design/plan docs commit plus cherry-picked branch-name commit.
- `git diff master develop` shows develop-only AI/internal paths only.

- [ ] **Step 2: Push the new branches**

```bash
git push origin master
git push origin develop
```

Expected: both refs created and accepted.

- [ ] **Step 3: Set remote default branch to `master`**

Prefer GitHub CLI:

```bash
gh repo edit --default-branch master
```

If GitHub CLI is unavailable or unauthenticated, stop this sub-step and report the exact required GitHub Settings → Branches → Default branch change. Do not delete `main` until the default branch is actually `master`.

- [ ] **Step 4: Delete remote and local `main` only after default branch is `master`**

```bash
git push origin --delete main
git branch -d main
```

Expected: no remote/local `main` remains.

---

### Task 5: Verify final repository state and build

**Files:** none.

**Interfaces:**
- Consumes: pushed `master` and `develop`.
- Produces: verified final state.

- [ ] **Step 1: Verify master tree cleanliness**

```bash
git switch master
git status --short --branch
git ls-tree -r --name-only HEAD | grep -E '^\.omp/|^docs/|^plans/|^.omp/tools/relight/|^Tools/gen-fsrcnnx\.py$|^Tools/hdr-idle-watchdog\.sh$' && exit 1 || true
grep -R "branches: \[main\]" .github/workflows/build.yml && exit 1 || true
grep -n 'docs/, plans/\|push to `main`' README.md && exit 1 || true
```

Expected: no output from grep failure checks; clean status.

- [ ] **Step 2: Verify develop retains AI/internal paths**

```bash
git switch develop
for p in .omp plans docs Tools/relight .omp/tools/gen-fsrcnnx.py .omp/tools/hdr-idle-watchdog.sh; do test -e "$p" || { echo "missing $p"; exit 1; }; done
```

Expected: all paths exist.

- [ ] **Step 3: Verify remote state**

```bash
git ls-remote --heads origin
git ls-remote --tags origin refs/tags/v0.2.0-fg-baseline
```

Expected: `origin/master`, `origin/develop`; no `origin/main`; tag still present.

- [ ] **Step 4: Run focused checks on `master`**

```bash
git switch master
swift test
Tools/make-app.sh
git status --short --branch
```

Expected: tests pass, app builds, status clean.

- [ ] **Step 5: Return to `master` and clear todos**

Expected: final checked-out branch is `master`; no stale todo entries remain.
