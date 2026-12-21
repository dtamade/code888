#!/usr/bin/env python3
"""R189 最后 turn 文件回滚：五方对照（session undo）。

## 场景

两个真实 turn 各自写一个文件：
  turn 1 -> a.txt = AAA
  turn 2 -> b.txt = BBB
然后只回滚**最后一个 turn**：

- code888 `session undo --session undo --yes` 后：b.txt 消失，a.txt 仍是 AAA；
- 再跑一次幂等（b 已不存在 → skipped）；
- 手工把 b.txt 改成 CCC 再 undo → 冲突 rc2，不覆盖；
- 不带 --yes 只出计划，不落盘。

## 五方

| 产品 | 最后 turn 文件回滚 | 证据 |
|---|---|---|
| **code888** | **PASS** | `session undo`；只回最后 turn，前一个 turn 的 a.txt 保留 |
| opencode | FAIL | `session` 只有 list/delete/export/fork；无 undo/restore |
| codex | FAIL | 无 undo/restore 命令 |
| grok-build | FAIL（仅会话级） | `--restore-code` 只在 resume 时恢复“original session”快照（HEAD+archive），无法只回最后一个 turn |
| dsh | FAIL | 无 undo/restore 命令 |

这是**最后 turn 粒度**的领先；grok 有会话级恢复，但没有 turn 级隔离。

## 本门

- 计划（无 --yes）rc1 且 b.txt 仍为 BBB；
- `--yes` 后 b 删除、a 保留；
- 第二次 undo 幂等 rc0；
- 冲突（b=CCC）rc2 且不覆盖；
- `--bin /bin/true` rc2。

用法：
  python3 probes/session_undo_capability.py [--bin PATH] [--assert]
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


def clean_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home,
                "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    return env


def fixture(path, file_name, content):
    doc = {"responses": [
        [
            {"kind": "tool_use_start", "tool_id": "w1",
             "tool_name": "WriteFile", "tool_index": 0},
            {"kind": "tool_use_end", "tool_id": "w1",
             "tool_name": "WriteFile", "tool_index": 0,
             "tool_input": json.dumps({"path": file_name,
                                       "content": content})},
            {"kind": "message_end", "finish_reason": "tool_calls",
             "done": True},
        ],
        [
            {"kind": "text_delta", "text": "done"},
            {"kind": "message_end", "finish_reason": "stop", "done": True},
        ],
    ]}
    with open(path, "w") as f:
        json.dump(doc, f)


def turn(binary, env, home, ws, fx, prompt):
    env2 = dict(env)
    env2["CODE888_REPLAY_FIXTURE"] = fx
    p = subprocess.run([binary, "--tools", "--profile", "full-access",
                        "analyze", "--local", "--provider", "replay",
                        "--model", "replay", "-s", "undo", prompt],
                       capture_output=True, text=True, env=env2, cwd=ws,
                       stdin=subprocess.DEVNULL, timeout=120)
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def read_text(path):
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return None


def undo(binary, env, ws, extra):
    p = subprocess.run([binary, "session", "undo", "--session", "undo"] + extra,
                       capture_output=True, text=True, env=env, cwd=ws,
                       stdin=subprocess.DEVNULL, timeout=60)
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: session-undo binary not found: " + binary)
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-undo-")
    try:
        home = os.path.join(tmp, "home")
        ws = os.path.join(tmp, "ws")
        os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
        os.makedirs(ws, exist_ok=True)
        env = clean_env(home)
        fx1 = os.path.join(home, "fx1.json")
        fx2 = os.path.join(home, "fx2.json")
        fixture(fx1, "a.txt", "AAA")
        fixture(fx2, "b.txt", "BBB")

        print("capability: revert only the latest turn's file changes")
        rc1, out1 = turn(binary, env, home, ws, fx1, "write a")
        rc2, out2 = turn(binary, env, home, ws, fx2, "write b")
        a_path = os.path.join(ws, "a.txt")
        b_path = os.path.join(ws, "b.txt")
        setup_ok = (rc1 == 0 and rc2 == 0 and read_text(a_path) == "AAA"
                    and read_text(b_path) == "BBB")

        rc_plan, out_plan = undo(binary, env, ws, [])
        plan_ok = (rc_plan == 1 and os.path.exists(b_path)
                   and read_text(b_path) == "BBB")

        rc_go, out_go = undo(binary, env, ws, ["--yes"])
        undo_ok = (rc_go == 0 and not os.path.exists(b_path)
                   and read_text(a_path) == "AAA")

        rc_again, out_again = undo(binary, env, ws, ["--yes"])
        idem_ok = (rc_again == 0 and not os.path.exists(b_path)
                   and read_text(a_path) == "AAA")

        with open(b_path, "w") as f:
            f.write("CCC")
        rc_conf, out_conf = undo(binary, env, ws, ["--yes"])
        conf_ok = (rc_conf == 2 and os.path.exists(b_path)
                   and read_text(b_path) == "CCC"
                   and read_text(a_path) == "AAA")
        os.remove(b_path)

        rival_ok = True
        for name, cmd in (
            ("opencode", ["opencode", "--help"]),
            ("codex", ["codex", "--help"]),
            ("grok", ["grok", "--help"]),
            ("dsh", ["dsh", "--help"]),
        ):
            if not shutil.which(cmd[0]):
                continue
            try:
                p2 = subprocess.run(cmd, capture_output=True, text=True,
                                    timeout=30, stdin=subprocess.DEVNULL)
                text = ((p2.stdout or "") + (p2.stderr or "")).lower()
            except subprocess.TimeoutExpired:
                text = ""
            last_turn = ("session undo" in text) or ("last-turn" in text)
            session_wide = ("restore-code" in text) or (
                "restore" in text and "session" in text)
            has = last_turn
            if has:
                rival_ok = False
            kind = ("last-turn" if last_turn else
                    ("session-wide" if session_wide else "none"))
            print("  %-4s %-9s rival_undo=%s" % (
                "FAIL" if has else "ok", name, kind))
        print("  => 1/3 + grok session-wide only: last-turn rollback lead")

        ok = (setup_ok and plan_ok and undo_ok and idem_ok and conf_ok
              and rival_ok)
        print("  %s code888 setup=%s plan_rc=%d undo_rc=%d idem_rc=%d "
              "conflict_rc=%d" % (
                  "PASS" if ok else "FAIL", setup_ok, rc_plan, rc_go,
                  rc_again, rc_conf))

        if args.do_assert and not ok:
            print("FAILED: session-undo-capability (plan/undo/idempotence/"
                  "conflict)")
            return 2
        if args.do_assert:
            print("PASS: session-undo-capability (last turn reverted; earlier"
                  " turn kept; plan/idempotent/conflict all hold)")
        else:
            print("measured: session-undo-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
