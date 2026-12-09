#!/usr/bin/env python3
"""A01 PTY probe: login hides the API key (no echo) and status sees file source.

Usage: python3 probes/auth_login_pty.py [--bin build/bin/code888]
"""
import argparse
import json
import os
import pty
import select
import shutil
import subprocess
import sys
import tempfile
import time

SECRET = b"sk-pty-hidden-a01"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default="build/bin/code888")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    home = tempfile.mkdtemp(prefix="code888-auth-pty-")
    env = dict(os.environ, HOME=home, CODE888_HOME=os.path.join(home, ".code888"),
               CODE888_SECRETS_BACKEND="file")
    for k in ("CODE888_OPENAI_API_KEY", "CODE888_CLAUDE_API_KEY",
              "CODE888_GEMINI_API_KEY", "CODE888_GROK_API_KEY"):
        env.pop(k, None)
    master, slave = pty.openpty()
    p = subprocess.Popen([binary, "login", "openai"], stdin=slave,
                         stdout=slave, stderr=slave, env=env, close_fds=True)
    os.close(slave)
    out = b""
    prompt = False
    sent = False
    deadline = time.time() + 10
    try:
        while time.time() < deadline and p.poll() is None:
            r, _, _ = select.select([master], [], [], 0.2)
            if not r:
                continue
            try:
                chunk = os.read(master, 4096)
            except OSError:
                break
            if not chunk:
                break
            out += chunk
            if b"API key" in out and not sent:
                prompt = True
                os.write(master, SECRET + b"\n")
                sent = True
        p.wait(timeout=5)
    finally:
        os.close(master)
    ok = True
    if not prompt:
        print("FAIL: login prompt not observed", file=sys.stderr); ok = False
    if SECRET in out:
        print("FAIL: API key was echoed", file=sys.stderr); ok = False
    if b"logged in: openai" not in out:
        print("FAIL: login success line missing: %r" % out[:200], file=sys.stderr); ok = False
    status = subprocess.run([binary, "auth", "status", "openai", "--format", "json"],
                            capture_output=True, text=True, env=env, timeout=30)
    try:
        item = json.loads(status.stdout)["providers"][0]
    except Exception as exc:  # noqa: BLE001
        print("FAIL: status json: %s %r" % (exc, status.stdout[:200]), file=sys.stderr); ok = False
    else:
        if item.get("source") != "file" or item.get("healthy") is not True:
            print("FAIL: status %r" % item, file=sys.stderr); ok = False
        if SECRET.decode() in status.stdout:
            print("FAIL: status leaks secret", file=sys.stderr); ok = False
    subprocess.run([binary, "logout", "openai"], env=env, timeout=30,
                   capture_output=True)
    shutil.rmtree(home, ignore_errors=True)
    if not ok:
        return 1
    print("PASS: auth PTY hidden input and file source")
    return 0


if __name__ == "__main__":
    sys.exit(main())
