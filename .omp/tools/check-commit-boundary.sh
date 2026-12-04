#!/usr/bin/env bash
# Reject staged commits that mix AI-only paths with public paths.
# AI-only: AGENTS.md, SKILL_GRAPH.md, memory-bank/**, .omp/**
set -uo pipefail

root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
cd "$root"

staged=$(git diff --cached --name-only --diff-filter=ACMRT)
if [[ -z "$staged" ]]; then
  exit 0
fi

ai_re='^(AGENTS\.md|SKILL_GRAPH\.md|memory-bank/|\.omp/)'
ai_count=0
public_count=0
while IFS= read -r path; do
  [[ -z "$path" ]] && continue
  if [[ "$path" =~ $ai_re ]]; then
    ai_count=$((ai_count + 1))
  else
    public_count=$((public_count + 1))
  fi
done <<< "$staged"

if (( ai_count > 0 && public_count > 0 )); then
  echo "FAIL: staged commit mixes $ai_count AI-only path(s) with $public_count public path(s)." >&2
  echo "Commit AI-only and public changes separately." >&2
  exit 1
fi

exit 0
