# AI artifact directory taxonomy

Status: in-progress · Scope: `.omp/` and AI-memory path references only.

## Objective

Make every AI artifact path answer two questions immediately: what domain it belongs to, and what
kind of artifact it is. Dates stay in document titles and content, not in directory names. Root
directories must not contain loose files.

## Multi-layer rule

```
.omp/<kind>/<category>/<topic-or-feature>/...
```

Kinds:

- `plans/` — implementation plans and ledgers.
- `design/` — accepted designs and runtime contracts.
- `report/` — reports, reviews, measurements and evidence bundles.
- `research/` — raw research sources, datasets, probes and checkpoints.
- `tools/` — scripts and CLIs.

Categories are domain names, not dates:

- `restoration/`
- `frame-generation/`
- `renderer-latency/`
- `perceptual/`
- `super-resolution/`
- `hdr/`
- `input/`
- `product/`
- `workflow/`

Archived material follows `.omp/<kind>/archive/<category>/`.

## Plan mapping

- `restoration/`: 1080p restoration, explicit CAS, native clamped-CAS runtime, neural v2/v3,
  adapter rechecks and restoration review fixes.
- `frame-generation/`: 120 Hz LLFI research, high-buffer path A/B, anti-backlog, route 2,
  SDR FPS regression and frame-generation jitter.
- `perceptual/`: AI perceptual Gate A and heavy 1x probe.
- `super-resolution/`: true super-resolution feasibility.
- `input/`: controller raw sticks.
- `product/`: native-vs-chiaki comparison.
- `workflow/`: AI engineering, AI boundary/artifact consolidation, directory taxonomy.

Existing `plans/archive/*` files move into `plans/archive/<category>/` by topic.

## Design mapping

- `restoration/`: restoration design, CAS disposition/runtime, neural v3, restoration-b data/model.
- `frame-generation/`: high-buffer VTFRC runtime, route 2 low-res flow warp.
- `workflow/`: AI engineering design.
- `design/archive/*` files move into `design/archive/<category>/` by topic.

## Steps

1. Update `AGENTS.md` R19/R23 and active memory with the multi-layer rule.
2. Move plan/design files into category subdirectories; remove loose root files.
3. Rewrite all references across `.omp/`, `memory-bank/` and `AGENTS.md`.
4. Repair SDD ledger/workspace plan-path references.
5. Run boundary, whitespace, link and path checks.

## Acceptance

- No loose files in `.omp/plans/`, `.omp/design/`, `.omp/report/`, `.omp/research/` roots except
  their README/index files.
- No date-named active directories.
- Every moved path reference resolves to a real file or directory.
- `check-ai-boundary.sh` and `git diff --check` pass.
