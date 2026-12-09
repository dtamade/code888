#!/usr/bin/env python3
"""A04 PTY probe: interactive init prompts, existing-config guard, cancel/error.

Usage: python3 probes/init_pty.py [--bin build/bin/code888]
"""
import argparse
import os
import pty
import select
import shutil
import subprocess
import sys
import tempfile
import time


def read_until(master, needle, timeout=10):
    out = b""
    end = time.time() + timeout
    while time.time() < end:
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
        if needle in out:
            return out, True
    return out, False


def run_pty(binary, args, home, steps, timeout=20):
    env = dict(os.environ, HOME=home, CODE888_HOME=os.path.join(home, ".code888"),
               CODE888_SECRETS_BACKEND="file")
    for k in ("CODE888_OPENAI_API_KEY", "CODE888_CLAUDE_API_KEY",
              "CODE888_GEMINI_API_KEY", "CODE888_GROK_API_KEY",
              "CODE888_AUTH_DEVICE_URL", "CODE888_AUTH_TOKEN_URL"):
        env.pop(k, None)
    master, slave = pty.openpty()
    p = subprocess.Popen([binary] + list(args), stdin=slave, stdout=slave,
                         stderr=slave, env=env, close_fds=True)
    os.close(slave)
    out = b""
    ok = True
    try:
        for needle, text in steps:
            chunk, found = read_until(master, needle, timeout)
            out += chunk
            if not found:
                ok = False
                break
            os.write(master, text)
        end = time.time() + timeout
        while time.time() < end and p.poll() is None:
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
        p.wait(timeout=5)
    finally:
        os.close(master)
    return out, p.returncode, ok, env


def run_tui_auto(binary, home, timeout=30):
    """Fresh tui must run init before the full-screen loop."""
    env = dict(os.environ, HOME=home, CODE888_HOME=os.path.join(home, ".code888"),
               CODE888_SECRETS_BACKEND="file")
    for k in ("CODE888_OPENAI_API_KEY", "CODE888_CLAUDE_API_KEY",
              "CODE888_GEMINI_API_KEY", "CODE888_GROK_API_KEY"):
        env.pop(k, None)
    master, slave = pty.openpty()
    p = subprocess.Popen([binary, "tui"], stdin=slave, stdout=slave,
                         stderr=slave, env=env, close_fds=True)
    os.close(slave)
    out = b""
    prompts = True
    try:
        for needle, text in ((b"Select provider:", b"1\n"),
                             (b"Select permission profile:", b"2\n")):
            chunk, found = read_until(master, needle, 10)
            out += chunk
            if not found:
                prompts = False
                break
            os.write(master, text)
        # Wait for the config write (init completed) before stopping the TUI.
        cfg = os.path.join(home, ".code888", "config.toml")
        end = time.time() + timeout
        while time.time() < end and not os.path.isfile(cfg):
            r, _, _ = select.select([master], [], [], 0.2)
            if r:
                try:
                    chunk = os.read(master, 4096)
                except OSError:
                    break
                out += chunk
        p.terminate()
        try:
            p.wait(timeout=5)
        except subprocess.TimeoutExpired:
            p.kill(); p.wait(timeout=5)
    finally:
        os.close(master)
    return out, prompts, os.path.isfile(os.path.join(home, ".code888", "config.toml"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default="build/bin/code888")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    ok = True

    home = tempfile.mkdtemp(prefix="code888-init-pty-")
    out, rc, prompts, env = run_pty(binary, ["init"], home, [
        (b"Select provider:", b"1\n"),
        (b"Select permission profile:", b"2\n"),
    ])
    cfg = os.path.join(home, ".code888", "config.toml")
    if not prompts or rc != 0:
        print("FAIL: fresh interactive init rc=%s out=%r" % (rc, out[-300:]), file=sys.stderr)
        ok = False
    if not os.path.isfile(cfg):
        print("FAIL: fresh init did not write config", file=sys.stderr)
        ok = False
    else:
        text = open(cfg, encoding="utf-8").read()
        if "provider.model" not in text or "permission.profile" not in text:
            print("FAIL: config shape %r" % text, file=sys.stderr)
            ok = False
    out, rc, _, _ = run_pty(binary, ["init"], home, [])
    if rc != 0 or b"existing config" not in out:
        print("FAIL: existing config guard rc=%s out=%r" % (rc, out[-300:]), file=sys.stderr)
        ok = False

    home2 = tempfile.mkdtemp(prefix="code888-init-pty-bad-")
    out, rc, _, _ = run_pty(binary, ["init"], home2, [
        (b"Select provider:", b"99\n"),
    ])
    if rc == 0 or os.path.exists(os.path.join(home2, ".code888", "config.toml")):
        print("FAIL: invalid choice should fail without config rc=%s" % rc, file=sys.stderr)
        ok = False

    home3 = tempfile.mkdtemp(prefix="code888-init-pty-offline-")
    out, rc, _, _ = run_pty(binary, ["init", "--provider", "openai", "--offline"], home3, [])
    if rc == 0 or b"needs network" not in out:
        print("FAIL: offline real init rc=%s out=%r" % (rc, out[-300:]), file=sys.stderr)
        ok = False

    home4 = tempfile.mkdtemp(prefix="code888-init-pty-tui-")
    out, prompts, wrote = run_tui_auto(binary, home4)
    if not prompts or not wrote:
        print("FAIL: tui first-run auto init prompts=%s config=%s out=%r"
              % (prompts, wrote, out[-300:]), file=sys.stderr)
        ok = False

    shutil.rmtree(home, ignore_errors=True)
    shutil.rmtree(home2, ignore_errors=True)
    shutil.rmtree(home3, ignore_errors=True)
    shutil.rmtree(home4, ignore_errors=True)
    if not ok:
        return 1
    print("PASS: init PTY fresh/existing/invalid/offline")
    return 0


if __name__ == "__main__":
    sys.exit(main())
