#!/usr/bin/env python3
"""check_scc.py — uses-graph SCC drift gate (LR-49/50).

Fails on any cyclic component not explicitly accepted in
scripts/scc-allowlist.txt. The two accepted 0.x components are documented
debt for the server/provider split tasks; new cycles are blocked.
"""
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
ALLOW = ROOT / "scripts" / "scc-allowlist.txt"


def load_allow():
    allowed = []
    if ALLOW.exists():
        for line in ALLOW.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line and not line.startswith("#"):
                allowed.append(frozenset(line.split()))
    return allowed


def main() -> int:
    raw = subprocess.check_output(["sh", str(ROOT / "scripts" / "uses-graph.sh"), "edges"],
                                  text=True, cwd=ROOT)
    graph = {}
    for line in raw.splitlines():
        parts = line.split()
        if len(parts) >= 2:
            graph.setdefault(parts[0], set()).add(parts[1])
            graph.setdefault(parts[1], set())
    index = 0
    stack = []
    on_stack = set()
    idx = {}
    low = {}
    comps = []

    def strong(v):
        nonlocal index
        idx[v] = index
        low[v] = index
        index += 1
        stack.append(v)
        on_stack.add(v)
        for w in graph.get(v, ()):
            if w not in idx:
                strong(w)
                low[v] = min(low[v], low[w])
            elif w in on_stack:
                low[v] = min(low[v], idx[w])
        if low[v] == idx[v]:
            comp = []
            while True:
                w = stack.pop()
                on_stack.remove(w)
                comp.append(w)
                if w == v:
                    break
            if len(comp) > 1:
                comps.append(frozenset(comp))

    for v in list(graph):
        if v not in idx:
            strong(v)
    allowed = load_allow()
    bad = [c for c in comps if c not in allowed]
    if bad:
        print("FAIL: check-scc (new cyclic component(s)):")
        for c in bad:
            print("  -", " ".join(sorted(c)))
        return 1
    print(f"PASS: check-scc ({len(comps)} accepted component(s), no new cycles)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
