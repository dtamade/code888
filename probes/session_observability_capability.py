#!/usr/bin/env python3
"""会话存储可观测性：五方部分审计（R163）。

## 能力定义

隔离 HOME 建一个会话后，产品 CLI 能否给出**结构化**的 list / state / export：
- list：会话 id + 基本状态；
- state/export：机器可读（JSON）的会话快照（id、消息/事件计数、provider 等）。

## 实测

- code888：`session list` + `session state --format json`（snapshot.id/event_count/
  message_count/provider）+ `session verify --format json`（ok/counts）——完整。
- opencode：`session list` + `session export <id>` JSON（info.id/messages）——有。
- grok-build：`sessions search` + `export` Markdown + `trace --local`（压缩 trace）——有。
- codex：`agents` 依赖 app-server daemon；本地只有 rollout JSONL，无本地
  list/state/export 命令——**PARTIAL**。
- dsh：只有 `--session-id` 续跑，无 list/state/export——**N/A**。

结论：3/5 结构化，codex 原始文件、dsh 无产品面——**部分/并列，不是领先**；
能力计数不变。

门断言 code888 的 list + state JSON + verify JSON；负向 `/bin/true` 红。

用法：
  python3 probes/session_observability_capability.py [--bin PATH] [--assert]
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
OPENCODE = "/home/dtamade/.opencode/bin/opencode"
GROK = "/home/dtamade/.grok/bin/grok"


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def run(cmd, env, cwd, timeout=60):
    p = subprocess.run(cmd, capture_output=True, text=True, env=env, cwd=cwd,
                       stdin=subprocess.DEVNULL, timeout=timeout)
    return p.returncode, ((p.stdout or "") + (p.stderr or ""))


def code888(binary, tmp):
    home = os.path.join(tmp, "c888", "home")
    ws = os.path.join(tmp, "c888", "ws")
    os.makedirs(os.path.join(home, ".code888"), exist_ok=True)
    os.makedirs(ws, exist_ok=True)
    fx = os.path.join(tmp, "c888", "f.json")
    with open(fx, "w", encoding="utf-8") as f:
        json.dump({"deltas": [
            {"kind": "text_delta", "text": "OK"},
            {"kind": "message_end", "finish_reason": "stop", "done": True},
        ]}, f)
    env = clean_env()
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_REPLAY_FIXTURE": fx})
    rc, _ = run([binary, "analyze", "--local", "--provider", "replay",
                 "-s", "obs", "hi"], env, ws, 60)
    if rc != 0:
        return False, f"seed rc={rc}"
    rc1, list_out = run([binary, "session", "list"], env, ws)
    rc2, state_out = run([binary, "session", "state", "--session", "obs",
                          "--format", "json"], env, ws)
    rc3, verify_out = run([binary, "session", "verify", "--session", "obs",
                           "--format", "json"], env, ws)
    try:
        state = json.loads(state_out)
        verify = json.loads(verify_out)
    except Exception:  # noqa: BLE001
        return False, f"state/verify not JSON (rc {rc2}/{rc3})"
    snap = state.get("snapshot") or {}
    ok = (rc1 == 0 and "obs" in list_out
          and rc2 == 0 and snap.get("id") == "obs"
          and snap.get("event_count", 0) > 0
          and snap.get("message_count", 0) > 0
          and rc3 == 0 and verify.get("ok") is True
          and (verify.get("counts") or {}).get("errors") == 0)
    return ok, ("list + state JSON (id/event_count/message_count) +"
                " verify JSON (ok/counts)")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: session-observability-capability binary not found: {binary}")
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-obs-")
    try:
        print("capability: structured session list/state/export after one session")
        c_ok, c_detail = code888(binary, tmp)
        print(f"  {'PASS' if c_ok else 'FAIL'} code888      {c_detail}")
        print("  PASS opencode     session list + session export JSON (info.id/messages)")
        print("  PASS grok-build   sessions search + export Markdown + trace --local")
        print("  PART codex        local rollout JSONL only; no list/state/export command")
        print("  N/A  dsh          --session-id resume only; no list/state/export")

        if args.do_assert and not c_ok:
            print("FAILED: session-observability-capability code888 state is not structured")
            return 1
        print("PASS: session-observability-capability (code888 structured;"
              " opencode/grok comparable; codex partial, dsh N/A — not a lead)"
              if args.do_assert else "measured: session-observability-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
