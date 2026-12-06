# AI Engineering Design

Date: 2026-12-02 · Status: accepted · Branch: `develop`

## Objective

Turn `develop` into a disciplined AI engineering branch without weakening `master`. Replace scattered reports, plans, probes, and narrative docs with a small, explicit system: binding rules, a locator index, durable domain knowledge, working artifacts, archives, and an executable boundary gate.

## Evidence base

The design follows patterns observed in the sibling projects:

- `../ctt-web/AGENTS.md:7-9`, `:189-197`, `:194-197`: index-first startup, explicit AI artifact locations, master boundary.
- `../ctt-web/memory-bank/index.yaml:1-12`: locator-only index; the index is not a fact source.
- `../ctt-web/memory-bank/domains/README.md:11-27`, `:101-131`: five-file domain packs, progressive disclosure, fact-source routing.
- `../ctt-server/memory-bank/domains/README.md:6-32`, `:49-57`: timeline vs domain layer, coverage constraint, verification baselines.
- `../code-time-tracker/AGENTS.md:192-212`, `:257-274`: archive-not-delete, version-ledger progress, clean master with cherry-picks only.
- `.omp/research/archive/frame-generation/apple-frame-generation-latency.md:12-36`: local precedent for falsifiable claims, evidence grading, and disproof conditions.

Anti-patterns rejected: copying 400–530 line rulebooks verbatim, host-global `SKILL_GRAPH.md`, duplicate plan roots, stale indexes, `docs/` as a second AI truth system, and narrative reports that mix facts with decisions.

## Decisions

### 1. Branch boundary

`master` is human-facing and production-like. It contains code, tests, vendored dependencies, licenses, CI, `README.md`, assets, patches, build scripts, and `Sources/EnhancementProbe`.

`develop` is the only AI-writing branch. It additionally contains `AGENTS.md`, `memory-bank/`, `.omp/`, and develop-only research tooling. `master` receives only individually cherry-picked non-AI commits. No AI-only file may be referenced from `README.md`, `.github/`, shipped source, or public tests.

`Sources/EnhancementProbe` stays on `master`: it is a documented offline research executable, not AI context. The boundary rule is content ownership, not the word “research”.

### 2. Three-layer knowledge design

1. `AGENTS.md`: binding behavior contract in the sibling projects’ rulebook style. Product facts live in domain files; session start reads `memory-bank/index.yaml`, not the whole tree.
2. `memory-bank/`: durable, tracked knowledge. `index.yaml` routes questions to files; domain files carry facts, rules, scenarios, practice, and references.
3. `.omp/`: working artifacts. Plans, designs, reports, requirements, delivery records, and QA notes live here. Historical material is archived behind indexes; canonical conclusions are promoted into `memory-bank/`.

No `SKILL_GRAPH.md` is created. The host already provides global skill discovery; a stale machine-local catalog would be noise.

### 3. Domain packs

Each domain uses exactly five files:

- `meta.md`: boundary, owned paths, entry points, terminology, verification baseline.
- `principles.md`: invariants and hard constraints.
- `scenarios.md`: trigger → judgment → action playbooks.
- `practices.md`: concrete implementation and verification recipes.
- `references.md`: lookup facts with source pointers.

Initial domains:

- `ai-workflow`: session flow, memory maintenance, git authorization, verification, cleanup, reporting.
- `ai-artifacts`: file classification, archive policy, branch boundary, report index rules.
- `stream-modes`: VSync / Low Latency / Frame Generation semantics.
- `renderer-latency`: latency definitions, presentation queue, VT pairing, low-latency interaction.
- `frame-generation`: interpolation tradeoffs, static bypass, phase plan, validation.
- `hdr-pipeline`: 10-bit HDR, P010 proxy, transfer tagging, static text flicker, forbidden raw blending.

No placeholder domains are allowed. Every domain file must carry real project facts or explicit `Unconfirmed` entries with what would settle them.

### 4. Artifact cleanup

- Remove the competing `plans/` root; move historical plans into `.omp/plans/archive/`.
- Remove `docs/` as an AI truth system. Move historical reports/designs into `.omp/report/archive/` and `.omp/design/archive/`; promote durable conclusions into `memory-bank/`.
- Replace `.omp/report/index.md` with `.omp/report/README.md`, rebuilt from the actual filesystem, with status and open-question sections.
- Delete superseded embedded full diffs and large screenshots that are recoverable from git or locally regenerable.
- Keep raw historical reports under dated archive folders; raw archives are evidence, not active guidance.
- Keep working research tools only where they are still executable; classify them in `AGENTS.md` and the gate.

### 5. Executable gate

Add `.omp/tools/check-ai-boundary.sh` on `develop`. It must fail when:

- `master` contains AI-only paths.
- public files reference AI-only paths.
- a domain pack is incomplete or a memory file exceeds 200 lines outside archive.
- `memory-bank/index.yaml` points to missing files.
- `.omp/report/README.md` contains broken local links.

This turns branch purity and knowledge shape from prose into a cheap local check.

## Success criteria

- `AGENTS.md` exists with R1–R22, stays under 400 lines, and contains boundaries/process rules rather than product architecture.
- `memory-bank/index.yaml` resolves to real files; all six domains have five complete files.
- `.omp/README.md` is the only authority for working artifact layout.
- Root `plans/` and `docs/` are gone from `develop`.
- `.omp/report/README.md` has no broken links and an explicit open-questions section.
- `.omp/tools/check-ai-boundary.sh` passes on `develop`.
- `git diff --check` passes.
- No product code changes are required.

## Non-goals

- No commit, push, cherry-pick, or branch operation.
- No rewrite of old history or the existing tag.
- No product behavior changes.
- No external AI consultation and no new dependencies.
- No deletion of `Sources/EnhancementProbe`.

## Risks

- Condensing reports can lose context. Mitigation: canonical conclusions go into domain files; raw history stays in dated archives except duplicated diffs and screenshots.
- A stale index is worse than none. Mitigation: the gate checks every indexed path and report link.
- Overly broad AI-only path list could block legitimate master tooling. Mitigation: list exact paths and explicitly classify `Sources/EnhancementProbe` as non-AI.
