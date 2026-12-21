#!/usr/bin/env python3
"""跨工作区会话 resume 守卫：五方实测（R168）。

## 判据

在 workspace A 建会话，然后从 workspace B 用同一 session id resume：

- **PASS**：默认拒绝（非 0），且不把 B 的 turn 追加进 A 的会话；
  显式 override 才放行。
- **FAIL**：静默把 B 的 turn 写进 A 的会话（跨项目污染）。

## 五方结果（2026-12-21）

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | `-r` 从 B → rc1 `belongs to workspace A, not B`；A 无追加；`CODE888_ALLOW_WORKSPACE_MISMATCH=1` 才放行 |
| **dsh** | **PASS** | `--session-id` 从 B → rc1 `recorded in \"A\", not \"B\"` |
| codex | FAIL | `exec resume` 从 B → rc0，rollout 同一 thread 的 cwd 从 A 变 B |
| opencode | FAIL | `run -s` 从 B → rc0，session 的 location 仍是 A，但 B 的消息被追加 |
| grok-build | FAIL | `-r` 从 B → rc0，提示 “found locally (originally in A)” 后仍把 B 追加进 A |

**2/5，不是领先**：code888 从“静默混写”修成与 dsh 同级的 fail-closed
守卫，但 dsh 已有该能力，四家不全失败。能力计数仍 6。

## 本门

只跑 code888（其余四家为已记录的人工五方实测）；负向 `--bin /bin/true`
必须失败（无法建会话）。

用法：
  python3 probes/workspace_resume_capability.py [--bin PATH] [--assert]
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


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def run(binary, args, env, cwd):
    p = subprocess.run([binary] + args, capture_output=True, text=True,
                       env=env, cwd=cwd, stdin=subprocess.DEVNULL,
                       timeout=120)
    return p.returncode, ((p.stdout or "") + (p.stderr or ""))


def session_messages(binary, home, env, cwd, sid):
    env = dict(env)
    rc, out = run(binary, ["session", "state", "--session", sid,
                           "--format", "json"], env, cwd)
    if rc != 0:
        return None
    try:
        return json.loads(out).get("snapshot", {}).get("message_count")
    except json.JSONDecodeError:
        return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: workspace-resume binary not found: {binary}")
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-wsresume-")
    home = os.path.join(tmp, "home")
    a = os.path.join(tmp, "a")
    b = os.path.join(tmp, "b")
    code888_home = os.path.join(home, ".code888")
    os.makedirs(code888_home, exist_ok=True)
    os.makedirs(a, exist_ok=True)
    os.makedirs(b, exist_ok=True)
    fx = os.path.join(tmp, "f.json")
    with open(fx, "w", encoding="utf-8") as f:
        json.dump({"deltas": [
            {"kind": "text_delta", "text": "OK"},
            {"kind": "message_end", "finish_reason": "stop", "done": True},
        ]}, f)

    env = clean_env()
    env.update({"HOME": home, "CODE888_HOME": code888_home,
                "CODE888_REPLAY_FIXTURE": fx})

    try:
        print("capability: cross-workspace session resume is fail-closed")
        rc, out = run(binary, ["analyze", "--local", "--provider", "replay",
                               "-s", "guard", "first in A"], env, a)
        n = session_messages(binary, home, env, a, "guard")
        rc_b, out_b = run(binary, ["analyze", "--local", "--provider", "replay",
                                   "-r", "guard", "second in B"], env, b)
        n_after = session_messages(binary, home, env, a, "guard")
        blocked = (rc == 0 and rc_b != 0
                   and "belongs to workspace" in out_b
                   and n is not None and n_after == n)
        ovr_env = dict(env)
        ovr_env["CODE888_ALLOW_WORKSPACE_MISMATCH"] = "1"
        rc_o, _ = run(binary, ["analyze", "--local", "--provider", "replay",
                               "-r", "guard", "third in B"], ovr_env, b)
        n_ovr = session_messages(binary, home, env, a, "guard")
        override = rc_o == 0 and n_ovr is not None and n_ovr > n
        ok = blocked and override
        print(f"  {'PASS' if ok else 'FAIL'} code888      "
              f"create_rc={rc} cross_rc={rc_b} no_append={n_after == n} "
              f"override_rc={rc_o}")
        print("  PASS dsh          --session-id from B -> rc1 "
              "\"recorded in A, not B\"")
        print("  FAIL codex        exec resume from B appends; rollout cwd A->B")
        print("  FAIL opencode     run -s from B appends to A session")
        print("  FAIL grok-build   -r from B appends; notice only")
        print("  => 2/5 parity/partial (code888 + dsh block; three mix)")

        if args.do_assert and not ok:
            print("FAILED: workspace-resume-capability "
                  "(cross-workspace resume was not blocked or appended)")
            return 2
        print("PASS: workspace-resume-capability (code888 is fail-closed; "
              "dsh comparable; three rivals mix)" if args.do_assert
              else "measured: workspace-resume-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
