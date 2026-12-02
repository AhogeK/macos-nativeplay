# Domain Knowledge

Domain files answer “what is true and how to act here”. Timeline files answer “what happened recently”.

## Reading order

1. `meta.md` — boundary, owned paths, verification baseline.
2. `principles.md` or `scenarios.md` — invariants or the current playbook.
3. `practices.md` — concrete procedure.
4. `references.md` — lookup facts and source pointers.
5. Current source or external primary source.

Do not read a whole domain tree. Do not use a domain file as a changelog.

## Coverage contract

Every domain must contain all five files and no placeholders:

- `meta.md`
- `principles.md`
- `scenarios.md`
- `practices.md`
- `references.md`

Create a domain only when all five files can be filled honestly from current evidence.

## Shape limits

- Active memory files: at most 200 lines.
- Prefer short lines and links over copied reports.
- Archives are exempt from the line limit and are frozen.
- A new domain must be added to `memory-bank/index.yaml` in the same round.

## Verification baseline

Every `meta.md` records:

- the date the domain was last checked against current code;
- the owned paths and their authority;
- known drift;
- which claims remain unconfirmed.

Unverified claims are leads, not facts. Mark them `Unconfirmed` and name the evidence that would settle them.

## Drift handling

When memory conflicts with code:

1. Re-read the current source.
2. Check git history for user or newer AI changes.
3. Update the memory to the verified state.
4. Add a short note to `activeContext.md`.

Do not “fix” code solely because an old report says otherwise.
