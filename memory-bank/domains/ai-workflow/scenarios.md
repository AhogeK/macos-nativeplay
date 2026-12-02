# AI Workflow · Scenarios

## Session start

Read `memory-bank/index.yaml`, route to the relevant domain, then verify source facts.

## User asks for a change

Classify the request as question, discussion, implementation, rule change, or report. Only implementation and explicit
rule changes authorize edits.

## Code change

Create or update the plan, implement, verify the smallest covering check, then update memory in the same round.

## User asks to commit

Search the current user turn for explicit commit or push authorization. If absent, report the file set and stop.

## Review feedback

Treat feedback as evidence about behavior. Reproduce or inspect before changing code. Do not assume the reviewer is
wrong or right.

## Workspace drift

If the tree differs from memory, check `git diff` and history first. Prefer “the user changed this” over “AI forgot”.

## Cleanup

Close started resources, remove throwaway files, run relevant gates, clear the task list, then report.

## External research

Use primary sources. Keep research separate from implementation approval. State confidence and disproof conditions.
