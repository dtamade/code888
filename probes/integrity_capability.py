#!/usr/bin/env python3
"""会话完整性审计/修复：五方对局（R147）。

## 能力定义

**对会话的持久事件源做只读审计，并对能证明安全的两类损坏做显式修复：**
- 半写尾行：`--repair-plan` 零写给出计划，`--apply` 先备份 `.corrupt` 再截断；
- 中段坏行：拒绝修复、退出 2，绝不猜、绝不部分重写。

这与「能 resume」不是一回事：resume 只是接着跑；本能力要**判定数据是否完整**、
**修复可证明安全的损坏**、**拒绝不可证明的损坏**。

## code888 正向（必须全过）

1. replay 夹具落一条真实 turn → `session verify` `ok=TRUE errors=0 warnings=0`；
2. 尾部追加半行 → verify 报 `torn_tail`；`--repair-plan` `applied=FALSE` 且文件
   SHA 不变；`--apply` `applied=TRUE` + `events.jsonl.corrupt` 备份；post verify 0 warn；
3. 中段插入坏行 → verify exit 2（`bad_line`+`load_failed`）；`--repair-plan`
   exit 2（`refuse repair`）；文件零写、无备份。

## 四家失败（各自最近似路径）

- opencode：`session` 只有 list/delete/export/import，无 verify/repair；
- codex：`debug verify` → `unrecognized subcommand`；`doctor` 只查安装/配置/认证/运行时；
- grok-build：`sessions` 只有 list/search/delete，无 verify/repair；
- dsh：`headless --session-id` 是续跑，无 verify/repair。

`--assert-lead`：code888 三步全过 + 四家均无该路径才 PASS。任一家补上，门会红。

负向：
  python3 probes/integrity_capability.py --bin /bin/true --assert-lead
  -> FAILED（code888 无法建会话）

用法：
  python3 probes/integrity_capability.py [--bin PATH] [--assert-lead]
"""
import argparse
import glob
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
DEFAULT_RIVALS = {
    "opencode": "/home/dtamade/.opencode/bin/opencode",
    "codex": "/home/dtamade/.local/node24/bin/codex",
    "grok-build": "/home/dtamade/.grok/bin/grok",
    "dsh": "/home/dtamade/.local/bin/dsh",
}


def run(cmd, env, cwd=None, timeout=120):
    return subprocess.run(cmd, capture_output=True, text=True, env=env,
                          cwd=cwd, stdin=subprocess.DEVNULL, timeout=timeout)


def strip_code888(env):
    return {k: v for k, v in env.items() if not k.startswith("CODE888_")}


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def make_session(binary, env, ws, sid):
    p = run([binary, "analyze", "--local", "--provider", "replay",
             "-s", sid, "hi"], env, cwd=ws)
    return p.returncode == 0


def events_of(home, sid):
    hits = glob.glob(os.path.join(home, ".code888", "sessions", "*", sid,
                                  "events.jsonl"))
    return hits[0] if len(hits) == 1 else None


def positive(binary, tmp):
    home = os.path.join(tmp, "home")
    ws = os.path.join(tmp, "ws")
    os.makedirs(os.path.join(home, ".code888"), exist_ok=True)
    os.makedirs(ws, exist_ok=True)
    fixture = os.path.join(tmp, "fixture.json")
    with open(fixture, "w", encoding="utf-8") as f:
        json.dump({"deltas": [
            {"kind": "text_delta", "text": "PONG"},
            {"kind": "message_end", "finish_reason": "stop", "done": True},
        ]}, f)
    env = strip_code888(os.environ)
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_REPLAY_FIXTURE": fixture})
    steps = []

    def check(label, cond, detail):
        steps.append((label, bool(cond), detail))
        return cond

    if not check("record a real session", make_session(binary, env, ws, "healthy"),
                 "analyze --provider replay"):
        return steps

    p = run([binary, "session", "verify", "--session", "healthy"], env, cwd=ws)
    out = p.stdout + p.stderr
    if not check("healthy session verifies clean",
                 p.returncode == 0 and "ok=TRUE" in out and "errors=0" in out
                 and "warnings=0" in out,
                 out.strip().splitlines()[0] if out else ""):
        return steps

    ev = events_of(home, "healthy")
    if not check("event source located", ev is not None, str(ev)):
        return steps
    with open(ev, "ab") as f:
        f.write(b'{"seq":99,')
    p = run([binary, "session", "verify", "--session", "healthy"], env, cwd=ws)
    if not check("torn tail is reported",
                 "torn_tail" in (p.stdout + p.stderr),
                 "warn events torn_tail"):
        return steps

    h0 = sha(ev)
    p = run([binary, "session", "verify", "--session", "healthy",
             "--repair-plan"], env, cwd=ws)
    out = p.stdout + p.stderr
    if not check("repair plan is dry-run and zero-write",
                 p.returncode == 0 and "applied=FALSE" in out and sha(ev) == h0,
                 "applied=FALSE + SHA unchanged"):
        return steps

    p = run([binary, "session", "verify", "--session", "healthy", "--apply"],
            env, cwd=ws)
    out = p.stdout + p.stderr
    backup = ev + ".corrupt"
    if not check("apply repairs with a backup",
                 p.returncode == 0 and "applied=TRUE" in out
                 and os.path.exists(backup),
                 out.strip().splitlines()[-1] if out else ""):
        return steps

    p = run([binary, "session", "verify", "--session", "healthy"], env, cwd=ws)
    out = p.stdout + p.stderr
    if not check("post-repair verify is clean",
                 p.returncode == 0 and "warnings=0" in out, "warnings=0"):
        return steps

    if not check("record a second session", make_session(binary, env, ws, "mid"),
                 "analyze --provider replay"):
        return steps
    ev2 = events_of(home, "mid")
    if not check("second event source located", ev2 is not None, str(ev2)):
        return steps
    lines = open(ev2, "rb").read().splitlines(True)
    with open(ev2, "wb") as f:
        f.write(lines[0] + b"not-json\n" + b"".join(lines[1:]))
    h1 = sha(ev2)
    p = run([binary, "session", "verify", "--session", "mid"], env, cwd=ws)
    out = p.stdout + p.stderr
    if not check("mid-file corruption is an error",
                 p.returncode == 2 and "bad_line" in out and "load_failed" in out,
                 "exit 2 bad_line/load_failed"):
        return steps
    p = run([binary, "session", "verify", "--session", "mid", "--repair-plan"],
            env, cwd=ws)
    out = p.stdout + p.stderr
    if not check("mid-file corruption refuses repair with zero writes",
                 p.returncode == 2 and "refuse repair" in out
                 and sha(ev2) == h1 and not os.path.exists(ev2 + ".corrupt"),
                 "exit 2 refuse repair; no write/backup"):
        return steps
    return steps


def rival_absent(name, binary, tmp):
    env = strip_code888(os.environ)
    env["HOME"] = os.path.join(tmp, "rival-" + name)
    os.makedirs(env["HOME"], exist_ok=True)
    if name == "opencode":
        p = run([binary, "session", "--help"], env, timeout=30)
        out = (p.stdout + p.stderr).lower()
        ok = (p.returncode == 0 and "export" in out and "import" in out
              and "verify" not in out and "repair" not in out)
        return ok, "session: list/delete/export/import; no verify/repair"
    if name == "codex":
        p = run([binary, "debug", "verify", "--help"], env, timeout=30)
        out = p.stdout + p.stderr
        ok = p.returncode != 0 and "unrecognized subcommand 'verify'" in out
        return ok, "debug verify -> unrecognized; doctor is install/config health"
    if name == "grok-build":
        p = run([binary, "sessions", "--help"], env, timeout=30)
        out = (p.stdout + p.stderr).lower()
        ok = (p.returncode == 0 and "list" in out and "search" in out
              and "verify" not in out and "repair" not in out)
        return ok, "sessions: list/search/delete; no verify/repair"
    if name == "dsh":
        p = run([binary, "headless", "--help"], env, timeout=30)
        out = (p.stdout + p.stderr).lower()
        ok = (p.returncode == 0 and "--session-id" in out
              and "verify" not in out and "repair" not in out)
        return ok, "headless: --session-id resume; no verify/repair"
    return False, "unknown rival"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert-lead", action="store_true")
    for name, path in DEFAULT_RIVALS.items():
        ap.add_argument("--" + name, dest=name, default=path)
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: integrity-capability binary not found: {binary}")
        return 2
    rivals = {n: getattr(args, n) for n in DEFAULT_RIVALS}

    tmp = tempfile.mkdtemp(prefix="c888-integrity-")
    try:
        steps = positive(binary, tmp)
        print("capability: verify and safely repair a session's durable event log")
        print("code888:")
        for label, ok, detail in steps:
            print(f"  {'ok  ' if ok else 'FAIL'} {label}: {detail}")
        c888_ok = bool(steps) and all(ok for _, ok, _ in steps)

        rival_ok = {}
        print("rivals (nearest path):")
        for name, path in rivals.items():
            if not os.path.exists(path):
                rival_ok[name] = False
                print(f"  FAIL {name}: binary not found: {path}")
                continue
            ok, detail = rival_absent(name, path, tmp)
            rival_ok[name] = ok
            print(f"  {'NO  ' if ok else 'FAIL'} {name}: {detail}")

        if args.assert_lead:
            if not c888_ok:
                print("FAILED: integrity-capability code888 positive steps failed")
                return 1
            missing = [n for n, ok in rival_ok.items() if not ok]
            if missing:
                print(f"FAILED: integrity-capability rival path found/changed: {missing}")
                return 1
            print("PASS: integrity-capability (code888 verifies and repairs safely;"
                  " four rivals have no product path)")
            return 0
        print("measured: integrity-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
