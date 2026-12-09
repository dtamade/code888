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


def session_dir(home, sid):
    base = os.path.join(home, ".code888", "sessions")
    for root, dirs, _ in os.walk(base):
        for d in dirs:
            if d == sid:
                return os.path.join(root, d)
    return None


def test_delete_gc():
    """P02: delete confirmation, dry-run zero mutation, active lease refusal,
    atomic cleanup (checkpoints + index) and 0600 audit."""
    import fcntl
    import json
    home = tempfile.mkdtemp(prefix="code888-si-gc-")
    for sid in ("del-old", "del-fresh", "del-act"):
        r = run(home, ["analyze", "-s", sid, "hello"])
        if r.returncode != 0:
            fail.append(f"analyze {sid} failed: {r.returncode} {r.stderr[:200]}")
            return
    old = session_dir(home, "del-old")
    fresh = session_dir(home, "del-fresh")
    act = session_dir(home, "del-act")
    if not (old and fresh and act):
        fail.append("missing session dirs")
        return
    cp = os.path.join(old, "checkpoints")
    os.makedirs(cp)
    with open(os.path.join(cp, "cp.json"), "w") as f:
        f.write("{}")
    meta = os.path.join(old, "meta.json")
    doc = json.load(open(meta))
    doc["updated_at"] = "2020-01-01T00:00:00Z"
    json.dump(doc, open(meta, "w"))

    r = run(home, ["session", "delete", "del-fresh"])
    if r.returncode != 1 or not os.path.isdir(fresh):
        fail.append(f"delete without --yes: rc={r.returncode}")

    r = run(home, ["session", "gc"])
    if r.returncode != 1:
        fail.append(f"gc without policy rc={r.returncode}")
    r = run(home, ["session", "gc", "--older-than", "7d"])
    if r.returncode != 1 or not os.path.isdir(old):
        fail.append(f"gc without --yes: rc={r.returncode}")
    r = run(home, ["session", "gc", "--dry-run", "--older-than", "7d"])
    if r.returncode != 0 or "would delete del-old" not in r.stdout:
        fail.append(f"gc dry-run: rc={r.returncode} out={r.stdout[:200]}")
    if not os.path.isdir(old) or not os.path.isdir(cp):
        fail.append("gc dry-run mutated session/checkpoints")

    # Active lease held by this process: delete must refuse and leave data intact.
    lease = os.path.join(act, ".session.lock")
    with open(lease, "a+") as lock:
        fcntl.flock(lock, fcntl.LOCK_SH)
        r = run(home, ["session", "delete", "del-act", "--yes"])
        if r.returncode != 2 or not os.path.isdir(act):
            fail.append(f"active delete: rc={r.returncode} stderr={r.stderr[:200]}")
        r = run(home, ["session", "gc", "--dry-run", "--older-than", "1s"])
        if "del-act" in r.stdout:
            fail.append("gc dry-run planned an active session")
        fcntl.flock(lock, fcntl.LOCK_UN)

    r = run(home, ["session", "gc", "--older-than", "7d", "--yes"])
    if r.returncode != 0 or os.path.isdir(old):
        fail.append(f"gc execute: rc={r.returncode} {r.stderr[:200]}")
    if not os.path.isdir(fresh):
        fail.append("gc deleted fresh session")
    audit = os.path.join(home, ".code888", "sessions", "gc-audit.jsonl")
    if not os.path.isfile(audit):
        fail.append("gc audit missing")
    else:
        mode = stat.S_IMODE(os.stat(audit).st_mode)
        if mode != 0o600:
            fail.append(f"gc audit mode {oct(mode)} != 0600")
    r = run(home, ["session", "delete", "del-fresh", "--yes"])
    if r.returncode != 0 or os.path.isdir(fresh):
        fail.append(f"delete --yes: rc={r.returncode}")
    # Index cleanup: no surviving cached index may still cite deleted ids.
    base = os.path.join(home, ".code888", "sessions")
    for dp, _, fs in os.walk(base):
        for name in fs:
            if name.startswith("index.json"):
                text = open(os.path.join(dp, name)).read()
                for sid in ("del-old", "del-fresh"):
                    if sid in text:
                        fail.append(f"stale {sid} in {os.path.join(dp, name)}")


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
    for fn in (test_permissions, test_quota, test_concurrent, test_delete_gc):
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
