#!/usr/bin/env python3
"""check_migration.py — LR-44 session_format=1 write + future-version refusal."""
import json
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
home = tempfile.mkdtemp(prefix="code888-mig-")
env = dict(os.environ, HOME=home, CODE888_HOME=os.path.join(home, ".code888"))
r = subprocess.run([BIN, "analyze", "hello"], cwd=ROOT, env=env,
                   capture_output=True, text=True, timeout=30)
if r.returncode != 0:
    print("FAIL: analyze:", r.returncode, r.stderr[:200]); sys.exit(1)
metas = []
for root, _, files in os.walk(os.path.join(home, ".code888", "sessions")):
    if "meta.json" in files:
        metas.append(os.path.join(root, "meta.json"))
if not metas:
    print("FAIL: no meta.json"); sys.exit(1)
meta = metas[0]
doc = json.load(open(meta))
if doc.get("session_format") != 1:
    print("FAIL: session_format not 1:", doc.get("session_format")); sys.exit(1)
doc["session_format"] = 2
json.dump(doc, open(meta, "w"))
sid = os.path.basename(os.path.dirname(meta))
r = subprocess.run([BIN, "session", "state", "--session", sid], cwd=ROOT, env=env,
                   capture_output=True, text=True, timeout=30)
out = (r.stdout + r.stderr).lower()
if r.returncode == 0 or not ("unsupported session format" in out or "session unreadable" in out):
    print("FAIL: future format not refused:", r.returncode, out[:300]); sys.exit(1)
print("PASS: check-migration")
