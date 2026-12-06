# Memory Bank

`index.yaml` is the locator. This README explains directory shape only; durable facts live in domain files.

## Layout

- `state/` — current project state: brief, active context, progress, accepted decisions.
- `cross-cutting/` — tech stack, toolchain and system-pattern contracts shared by domains.
- `domains/<domain>/` — domain knowledge in five files: `meta`, `principles`, `scenarios`, `practices`, `references`.
- `archive/<category>/` — frozen shards superseded by active files; evidence only, never active guidance.

## Rules

- Do not place loose files in this root except `index.yaml` and this README.
- Do not create date-named directories; use category and topic names.
- When active history becomes stale, move a frozen shard to `archive/<category>/` and leave a pointer.
- Archived files are read-only and exempt from the 200-line active-file limit.
- Update `index.yaml` in the same round as any new or moved file.
