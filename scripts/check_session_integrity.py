#!/usr/bin/env python3
"""check_session_integrity.py — LR-26 permissions, quota, concurrent writers."""
import os
import stat
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
fail = []


def run(home, args, env_extra=None, timeout=30):
    env = dict(os.environ, HOME=home, CODE888_HOME=os.path.join(home, ".code888"))
    if env_extra:
        env.update(env_extra)
    return subprocess.run([BIN] + args, cwd=ROOT, env=env, capture_output=True,
                          text=True, timeout=timeout)


def find_events(home):
    base = os.path.join(home, ".code888", "sessions")
    for root, _, files in os.walk(base):
        if "events.jsonl" in files:
            return root, os.path.join(root, "events.jsonl")
    return None, None


def test_permissions():
    home = tempfile.mkdtemp(prefix="code888-si-perm-")
    r = run(home, ["analyze", "hello"])
    if r.returncode != 0:
        fail.append(f"analyze failed: {r.returncode} {r.stderr[:200]}")
        return
    d, ev = find_events(home)
    if not d:
        fail.append("no session dir/events")
        return
    dm = stat.S_IMODE(os.stat(d).st_mode)
    fm = stat.S_IMODE(os.stat(ev).st_mode)
    if dm != 0o700:
        fail.append(f"session dir mode {oct(dm)} != 0700")
    if fm != 0o600:
        fail.append(f"events mode {oct(fm)} != 0600")
    r = run(home, ["session", "verify", "--session", os.path.basename(d)])
    out = (r.stdout + r.stderr).lower()
    if any(x in out for x in ("bad_line", "unreadable", "corrupt")):
        fail.append(f"verify corruption: {r.returncode} {out[:300]}")
    elif "events=" not in out:
        fail.append(f"verify no events: {r.returncode} {out[:200]}")


def test_quota():
    home = tempfile.mkdtemp(prefix="code888-si-quota-")
    r = run(home, ["analyze", "x" * 4000], {"CODE888_SESSION_MAX_BYTES": "1000"})
    if r.returncode != 2:
        fail.append(f"quota expected exit 2, got {r.returncode}: {r.stderr[:200]}")


def test_concurrent():
    home = tempfile.mkdtemp(prefix="code888-si-conc-")
    ps = [subprocess.Popen([BIN, "analyze", "-s", "conc", "hi"], cwd=ROOT,
                           env=dict(os.environ, HOME=home,
                                    CODE888_HOME=os.path.join(home, ".code888")),
                           stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
          for _ in range(2)]
    for p in ps:
        p.wait(timeout=30)
    r = run(home, ["session", "verify", "--session", "conc"])
    out = (r.stdout + r.stderr).lower()
    if any(x in out for x in ("bad_line", "unreadable", "corrupt")):
        fail.append(f"concurrent corruption: {r.returncode} {out[:300]}")
    elif "events=" not in out:
        fail.append(f"concurrent verify no events: {r.returncode} {out[:200]}")


def main():
    for fn in (test_permissions, test_quota, test_concurrent):
        try:
            fn()
        except Exception as e:
            fail.append(f"{fn.__name__}: {e}")
    if fail:
        print("FAIL: check-session-integrity")
        for f in fail:
            print("  -", f)
        return 1
    print("PASS: check-session-integrity")
    return 0


if __name__ == "__main__":
    sys.exit(main())
