#!/usr/bin/env bash
# Check AI structure and branch boundary. Run on develop.
set -uo pipefail

root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
cd "$root"
fail=0

ai_re='^(AGENTS\.md|SKILL_GRAPH\.md|memory-bank/|\.omp/|Tools/relight/|Tools/gen-fsrcnnx\.py|Tools/hdr-idle-watchdog\.sh|Tools/check-ai-boundary\.sh)'

if git show-ref --verify --quiet refs/heads/master; then
  leaked=$(git ls-tree -r --name-only master | grep -E "$ai_re" || true)
  if [[ -n "$leaked" ]]; then
    echo "FAIL: master contains AI-only paths"
    echo "$leaked"
    fail=1
  else
    echo "PASS: master has no AI-only paths"
  fi
else
  echo "FAIL: local master branch is missing"
  fail=1
fi

python3 - <<'PY' || exit 1
from pathlib import Path
import re
import sys

fail = False

def bad(message):
    global fail
    print("FAIL: " + message)
    fail = True
# AGENTS.md must be a substantive but bounded rulebook.
agents = Path("AGENTS.md")
if not agents.exists():
    bad("AGENTS.md is missing")
else:
    agents_text = agents.read_text()
    agents_lines = agents_text.splitlines()
    if len(agents_lines) > 400:
        bad(f"AGENTS.md has {len(agents_lines)} lines (limit 400)")
    for number, line in enumerate(agents_lines, 1):
        if len(line) > 200:
            bad(f"AGENTS.md:{number} exceeds 200 chars")
    rule_count = len(re.findall(r"^#{2,3} R\d+", agents_text, re.M))
    if rule_count < 20:
        bad(f"AGENTS.md has only {rule_count} numbered rules")

# The retired stream-mode name must not reappear in memory.
for path in Path("memory-bank").rglob("*.md"):
    if "Compatibility" in path.read_text():
        bad(f"retired stream mode name in {path}")

# Locator paths must exist.
index = Path("memory-bank/index.yaml")
if not index.exists():
    bad("memory-bank/index.yaml is missing")
else:
    for raw in index.read_text().splitlines():
        m = re.match(r"^\s*path:\s*(.+?)\s*$", raw)
        if m and not Path(m.group(1)).exists():
            bad("index points to missing path: " + m.group(1))

# Domain packs must be complete and active files must stay bounded.
required = {"meta.md", "principles.md", "scenarios.md", "practices.md", "references.md"}
domains = sorted(p for p in Path("memory-bank/domains").iterdir() if p.is_dir())
if not domains:
    bad("no domain packs found")
for domain in domains:
    missing = required - {p.name for p in domain.iterdir() if p.is_file()}
    if missing:
        bad(f"domain pack {domain} missing: {', '.join(sorted(missing))}")

for path in Path("memory-bank").rglob("*.md"):
    if "archive" in path.parts:
        continue
    lines = path.read_text().splitlines()
    if len(lines) > 200:
        bad(f"{path} has {len(lines)} lines (limit 200)")
    for number, line in enumerate(lines, 1):
        if len(line) > 120:
            bad(f"{path}:{number} exceeds 120 chars")

# Retired roots must be gone.
for retired in (Path("plans"), Path("docs"), Path(".omp/report/index.md")):
    if retired.exists():
        bad("retired path still exists: " + str(retired))

# Markdown links in AI indexes must resolve locally.
for name in (Path(".omp/README.md"), Path(".omp/report/README.md")):
    if not name.exists():
        bad("missing index: " + str(name))
        continue
    for target in re.findall(r"\[[^\]]+\]\(([^)]+)\)", name.read_text()):
        if target.startswith(("http://", "https://", "#")):
            continue
        clean = target.split("#", 1)[0]
        if clean and not (name.parent / clean).exists():
            bad(f"broken link in {name}: {target}")

# SKILL_GRAPH.md must be unique and point at existing SKILL.md files.
graph = Path("SKILL_GRAPH.md")
if not graph.exists():
    bad("SKILL_GRAPH.md is missing")
else:
    graph_text = graph.read_text()
    rows = re.findall(
        r"^\| `([^`]+)`(?:（目录 `([^`]+)`）)? \| (内置|用户|配置) \|",
        graph_text,
        re.M,
    )
    names = [row[0] for row in rows]
    if not names:
        bad("SKILL_GRAPH.md has no skill rows")
    if len(names) != len(set(names)):
        bad("SKILL_GRAPH.md has duplicate skill names")
    roots = {
        "内置": Path("~/.omp/plugins/node_modules/superpowers/skills").expanduser(),
        "用户": Path("~/.agents/skills").expanduser(),
        "配置": Path("~/.config/opencode/skills").expanduser(),
    }
    for name, directory, source in rows:
        directory = directory or re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")
        if not (roots[source] / directory / "SKILL.md").exists():
            bad(f"SKILL_GRAPH.md points to missing source: {source}/{directory}/SKILL.md")

# Public files must not reference AI-only files.
forbidden = [
    "AGENTS.md", "SKILL_GRAPH.md", "memory-bank/", ".omp/", "plans/", "docs/",
    "Tools/relight/", "Tools/gen-fsrcnnx.py",
    "Tools/hdr-idle-watchdog.sh", "Tools/check-ai-boundary.sh",
]
public = [Path("README.md")]
if Path(".github").exists():
    public.extend(p for p in Path(".github").rglob("*") if p.is_file())
for path in public:
    try:
        text = path.read_text()
    except UnicodeDecodeError:
        continue
    for token in forbidden:
        if token in text:
            bad(f"public file references AI-only path: {path}: {token}")

if not fail:
    print("PASS: AI structure checks")
sys.exit(1 if fail else 0)
PY
python_status=$?
if [[ $python_status -ne 0 ]]; then
  fail=1
fi

if [[ $fail -ne 0 ]]; then
  exit 1
fi
echo "PASS: AI boundary gate"
