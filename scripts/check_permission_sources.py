#!/usr/bin/env python3
"""check_permission_sources.py — LR-68 layer precedence / project denylist."""
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")


def run(home, cwd, args):
    env = dict(os.environ, HOME=home, CODE888_HOME=os.path.join(home, ".code888"))
    return subprocess.run([BIN] + args, cwd=cwd, env=env, capture_output=True,
                          text=True, timeout=30)


def main() -> int:
    home = tempfile.mkdtemp(prefix="code888-perm-")
    proj = tempfile.mkdtemp(prefix="code888-proj-")
    os.makedirs(os.path.join(proj, ".code888"), exist_ok=True)
    with open(os.path.join(proj, ".code888", "config.toml"), "w") as f:
        f.write('permission.profile = "full-access"\n')
    r = run(home, proj, ["analyze", "hi"])
    if r.returncode != 3 or "denied in project layer" not in (r.stderr + r.stdout):
        print("FAIL: project-layer permission.profile not refused:",
              r.returncode, (r.stderr + r.stdout)[:300])
        return 1
    # user layer is accepted (no project override here)
    os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
    with open(os.path.join(home, ".code888", "config.toml"), "w") as f:
        f.write('permission.profile = "workspace"\n')
    r = run(home, ROOT, ["analyze", "hi"])
    if r.returncode not in (0, 2):
        print("FAIL: user permission profile rejected:", r.returncode,
              (r.stderr + r.stdout)[:300])
        return 1
    print("PASS: check-permission-sources")
    return 0


if __name__ == "__main__":
    sys.exit(main())
