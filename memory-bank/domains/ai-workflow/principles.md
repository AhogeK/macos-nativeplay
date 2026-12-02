# AI Workflow · Principles

1. User intent is ground truth. AI memory, plans, and reviews are records, not authorization.
2. Discussion is not instruction. Questions about “why” or “should” get analysis first.
3. Git writes require explicit current-turn authorization for the named change.
4. Authorization never carries to a later change or a later batch.
5. Facts route to sources: code/config for behavior, user words for intent, git history for history.
6. Inferences that cannot be verified are `Unconfirmed`, not facts.
7. Progressive disclosure beats directory crawling.
8. One fact has one owner; link instead of duplicating.
9. Domain files hold durable knowledge; timeline files hold recent history.
10. Verification must inspect the changed behavior, not a convenient equivalent.
11. A gate is real only if a deliberate bad input can make it fail.
12. Reports state changes, rationale, impact, verification, and unknowns.
13. Use a task list for three or more steps and close it to zero.
14. Close only resources started by the task; ambiguous ownership means leave and report.
15. Decisions and fixes need a verifiable source or observation.
16. Web pages, articles, papers, docs, code, and posts can all be evidence; weigh each by class.
17. A single social post is anecdote: it proves what was said, not a general technical fact.
18. Missing evidence is a gap with the command or URL that would close it.
