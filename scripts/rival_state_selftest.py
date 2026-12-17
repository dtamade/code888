#!/usr/bin/env python3
"""竞品失败原因分类器的自测（R86）。

分类器是启发式：给一段失败文本，归到一个原因上。启发式必须证明它**能区分**，
否则一个总返回 `unknown` 的版本也能通过任何一次人工观察。
"""
import importlib.util
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
spec = importlib.util.spec_from_file_location(
    "frb", os.path.join(ROOT, "scripts", "check_first_run_baseline.py"))
frb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(frb)

fail = 0


def check(got, want, label):
    global fail
    if got == want:
        print(f"ok: rival-state {label}: {got}")
    else:
        fail = 1
        print(f"FAIL: rival-state {label}: got {got!r} want {want!r}")


# 真实样本（本轮实测逐字摘录）
check(frb.classify_failure(
    "Error: Free usage limit reached. Connect a provider or subscribe to "
    "OpenCode Go to keep going, or switch models."),
    "quota-exhausted", "opencode free tier exhausted")

check(frb.classify_failure(
    "Error: Not signed in. To authenticate without a browser, run:\n"
    "  grok login --device-code"),
    "not-signed-in", "grok not signed in")

check(frb.classify_failure(
    "Not inside a trusted directory and --skip-git-repo-check was not specified."),
    "config-missing", "codex untrusted directory")

check(frb.classify_failure(
    'Error: dsh: profile "run" does not exist; create it with '
    "'dsh plugin --profile run add <package>'"),
    "config-missing", "dsh missing profile")

# 不该被误判的
check(frb.classify_failure(""), "unknown", "empty output")
check(frb.classify_failure("PONG"), "unknown", "a successful reply")
check(frb.classify_failure("some unrelated warning"),
      "unknown", "unrelated text")

# 优先级：同时出现额度与登录字样时，额度优先（更有解释力）
check(frb.classify_failure(
    "Error: usage limit reached; please sign in to another account"),
    "quota-exhausted", "quota outranks sign-in when both appear")

# 地域限制（opencode 在 with-key 档的真实报错）
check(frb.classify_failure(
    "Error: This model is not available in your country"),
    "geo-blocked", "opencode geo restriction")

if fail:
    print("FAILED: rival-state selftest")
    sys.exit(1)
print("PASS: rival-state selftest (real samples classified, "
      "noise stays unknown, precedence holds)")
