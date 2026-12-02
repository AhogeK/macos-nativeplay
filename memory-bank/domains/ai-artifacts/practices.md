# AI Artifacts · Practices

## Classification check

Use exact path rules from `AGENTS.md` R2. When a path is ambiguous, decide by consumer:

- shipped to public users or CI → non-AI;
- used to reason, plan, review, or investigate → AI-only.

## Archive move

Move files with their date folder intact. Prefix files from different retired roots when names collide. Add an archive
README before finishing.

## Report condensation

1. Extract claims, evidence, decision, and disproof conditions.
2. Promote durable facts to the owning domain.
3. Move raw report to archive.
4. Delete only duplicated full diffs, logs, or screenshots that are recoverable.
5. Update the report index.

## Deletion safety

Before deleting, verify the content is either duplicated in git history, promoted to memory, or regenerable. Never
delete the only copy of a unique conclusion.
