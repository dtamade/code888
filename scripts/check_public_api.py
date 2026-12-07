#!/usr/bin/env python3
"""check_public_api.py — public-section drift gate (LR-53).

Hashes normalized `public` sections of the shipped front-door classes. A change
fails until the baseline is reviewed and updated with --update.
"""
import hashlib
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
BASELINE = ROOT / "scripts" / "public-api.baseline.json"
UNITS = [
    ("code888.tui.session", "src/code888.tui.session.pas"),
    ("code888.tui.loop", "src/code888.tui.loop.pas"),
    ("code888.tui.app", "src/code888.tui.app.pas"),
    ("code888.tui.editor", "src/code888.tui.editor.pas"),
    ("code888.server.agent", "src/code888.server.agent.pas"),
]


def public_block(path: pathlib.Path) -> str:
    text = path.read_text(encoding="utf-8")
    lines = text.splitlines()
    out = []
    in_public = False
    depth = 0
    for line in lines:
        stripped = line.strip()
        if re.match(r"^public$", stripped):
            in_public = True
            continue
        if in_public and re.match(r"^(private|protected|published)$", stripped):
            break
        if in_public:
            if stripped.startswith("end;"):
                break
            # normalize whitespace and line comments for stable hashing
            s = re.sub(r"\{.*?\}", "", line)
            s = re.sub(r"//.*$", "", s).strip()
            if s:
                out.append(s)
    return "\n".join(out)


def main() -> int:
    update = "--update" in sys.argv
    current = {}
    for name, rel in UNITS:
        p = ROOT / rel
        if not p.exists():
            print(f"FAIL: missing public unit: {rel}")
            return 1
        current[name] = hashlib.sha256(public_block(p).encode("utf-8")).hexdigest()
    if update:
        BASELINE.write_text(json.dumps(current, indent=2, sort_keys=True) + "\n")
        print(f"PASS: public-api baseline updated ({len(current)} units)")
        return 0
    if not BASELINE.exists():
        print("FAIL: public-api baseline missing (run with --update after review)")
        return 1
    baseline = json.loads(BASELINE.read_text())
    bad = [k for k in current if baseline.get(k) != current[k]]
    if bad:
        print("FAIL: check-public-api (public section changed; review and update baseline):")
        for k in bad:
            print("  -", k)
        return 1
    print(f"PASS: check-public-api ({len(current)} units)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
