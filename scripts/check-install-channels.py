#!/usr/bin/env python3
"""D01a install-channel gate: static bootstrap contract + optional local e2e.

Static checks always run (POSIX syntax, flags, release URL, no custom domain,
macOS BLOCKED, package --from retained, docs recommend the one-command path).
--run executes scripts/install-channels.sh against build/code888-0.3.0.tar.gz
(positive unsigned, fail-closed unsigned, tampered SHA, offline, read-only
prefix).
"""
import argparse
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FAIL = []


def need(cond, desc, detail=""):
    if not cond:
        FAIL.append(desc + ((" — " + detail) if detail else ""))


def read(rel):
    path = os.path.join(ROOT, rel)
    return open(path, encoding="utf-8").read() if os.path.isfile(path) else ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--run", action="store_true")
    args = ap.parse_args()

    boot = read("scripts/install.sh")
    pkg = read("install.sh")
    harness = read("scripts/install-channels.sh")
    need(boot, "scripts/install.sh missing/empty")
    need(len(boot.splitlines()) <= 500, "bootstrap >500 lines",
         f"{len(boot.splitlines())} lines")
    need(pkg and "--from" in pkg, "package install.sh lost --from")
    need(harness, "scripts/install-channels.sh missing")
    for flag in ("--version", "--prefix", "--no-modify-path",
                 "--insecure-skip-verify", "--uninstall"):
        need(flag in boot, f"bootstrap missing {flag}")
    need("releases/download/v" in boot, "bootstrap does not use release download URL")
    need("api.github.com/repos/dtamade/code888/releases/latest" in boot,
         "latest tag resolution missing")
    need("sha256sum" in boot and "shasum" in boot, "sha256 verifier missing")
    need("minisign" in boot, "minisign verifier missing")
    need("BLOCKED (external macOS runner)" in boot, "macOS is not explicitly BLOCKED")
    need("code888.dev" not in boot and "code888.io" not in boot,
         "bootstrap invents a domain")
    need("run_harness" not in boot, "unexpected harness marker")
    for doc in ("README.md", "docs/user/install.md"):
        text = read(doc)
        need("scripts/install.sh | sh" in text,
             f"{doc} does not recommend curl|sh")
        need("releases/latest" not in text or "0.2.0" in text,
             f"{doc} has a stale primary install path")
    for rel in ("scripts/install.sh", "scripts/install-channels.sh"):
        path = os.path.join(ROOT, rel)
        if os.path.isfile(path):
            r = subprocess.run(["sh", "-n", path], capture_output=True, text=True)
            need(r.returncode == 0, f"{rel} syntax error", r.stderr.strip()[:100])
            need(os.access(path, os.X_OK), f"{rel} is not executable")

    if args.run:
        pkg_path = os.path.join(ROOT, "build", "code888-0.3.0.tar.gz")
        need(os.path.isfile(pkg_path), "local package missing for --run", pkg_path)
        if os.path.isfile(pkg_path):
            r = subprocess.run(["sh", os.path.join(ROOT, "scripts", "install-channels.sh"),
                                "--package", pkg_path],
                               capture_output=True, text=True, cwd=ROOT)
            if r.returncode != 0:
                FAIL.append("install-channels --run failed\n" + r.stdout + r.stderr)
            else:
                print(r.stdout.strip())

    if FAIL:
        print("FAIL: check-install-channels", file=sys.stderr)
        for f in FAIL:
            print("  -", f, file=sys.stderr)
        return 1
    print("PASS: check-install-channels (static%s)"
          % (" + run" if args.run else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
