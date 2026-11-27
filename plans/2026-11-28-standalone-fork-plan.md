# Plan: Detach macOS NativePlay from the upstream fork network

Date: 2026-11-28 · Status: proposed · Owner decision required

## Objective

Make `AhogeK/macos-nativeplay` read and behave like a standalone project: remove the GitHub “forked from” banner and the Contribute/Sync fork affordances, while preserving commit history and release continuity.

## Current state

- Repository: `https://github.com/AhogeK/macos-nativeplay`
- Public, default branch `main`, origin `https://github.com/AhogeK/macos-nativeplay`
- `isFork: true`, parent `rajatonit/macos-nativeplay`
- 0 child forks, 0 stars, 0 watchers, 0 issues, 0 pull requests, 0 releases, 0 tags
- One local branch besides main may exist; verify before any destructive step
- GitHub has no in-place command/API to convert a fork to a root repository

## Recommended path: GitHub self-service “Leave fork network”

GitHub supports self-service leave-fork-network for eligible public forks. This repo appears eligible, and it preserves commit history, branch state, clones, and commit signatures.

### Steps

1. Create a local backup: `git bundle create ~/Backups/macos-nativeplay-$(date +%F).bundle --all`.
2. Verify the backup: `git bundle verify <bundle>`.
3. In a browser, open `https://github.com/AhogeK/macos-nativeplay/settings`.
4. Inside **General → Danger Zone**, select **Leave fork network**.
5. Type `macos-nativeplay` to confirm.
6. Re-check the repository header and Settings page: no “forked from” line, no Contribute/Sync fork UI.
7. If release links still point at `rajatonit/macos-nativeplay`, update them to `AhogeK/macos-nativeplay` as part of the README rewrite.

### Irreversible metadata loss

| Lost | Impact |
|---|---|
| Parent fork relationship | Intended |
| Issues, PRs, wiki, stars, watchers, comments, child forks | None here: all counts are 0; re-check immediately before acting |
| Fork-network discoverability | Intended |

The final confirmation button is an external, irreversible repository change. Do not click it until the user explicitly authorizes this exact action.

## Fallback: GitHub Support detach

If self-service is unavailable or the eligibility check is stale, ask GitHub Support to detach the fork. This is slower and requires account ownership verification. It is not the default.

## Local-only alternative

If the user only wants local tooling to stop treating upstream as special:

1. Keep the fork relationship on GitHub.
2. Remove the local `upstream` remote: `git remote remove upstream`.
3. Set `git config remote.pushDefault origin`.
4. Continue pushing only to `origin`.

This does **not** change the GitHub UI or remove the fork banner.

## Not recommended: new standalone repository by history push

Creating a fresh root repo and force-pushing all branches preserves commits but duplicates the project and forks the release/URL identity. It requires Create repository and push permissions plus explicit user authorization, and it leaves the old fork URL live unless separately archived.

## Acceptance criteria

- GitHub header no longer says “forked from”.
- Contribute/Sync fork controls absent.
- `git log` and tags unchanged.
- `origin` unchanged.
- README release/compare links target `AhogeK/macos-nativeplay`.
- Local backup verified before the action.
