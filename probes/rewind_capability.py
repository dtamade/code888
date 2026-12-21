#!/usr/bin/env python3
"""会话精确回退（rewind）：五方对局（R150）。

## 能力定义

**把同一个会话的历史精确回退到第 N 个用户 turn，保留会话身份，并在回退后
仍能审计事件源。** 不是「删整个会话」（delete），也不是「复制一份新会话」
（fork）——后两者改变或丢掉原会话，不能回答「这个会话现在还剩什么」。

## code888 正向（必须全过）

1. 用 replay 夹具跑 3 个 turn → `session state` `msgs=6`；
2. `session rewind --to 1` → `dropped=2 kept=2`；
3. `session state` `msgs=2`（同一会话 id）；
4. `session verify` `ok=TRUE errors=0`；若有 `not_in_track`，它必须与
   `counts.warnings` 同源（回退后旧录制的诚实告警，不是错误）；
5. `session replay --all` 仍自洽（`ok turns=…`）；
6. 越界 `--to 99` → exit 1 且状态不变（负向内建）。

## 四家失败（最近似路径）

- opencode：`session list/delete/export/import` —— 无 rewind；
- codex：`fork`/`resume`/`delete` —— fork 产生新会话，不是原会话回退；
- grok-build：`sessions list/search/delete` —— 无 rewind；
- dsh：`headless --session-id` 续跑 —— 无 rewind。

`--assert-lead`：code888 六步全过 + 四家均无 rewind 才 PASS。
任一家补上，门会红。

负向：
  python3 probes/rewind_capability.py --bin /bin/true --assert-lead
  -> FAILED（无法建会话）

用法：
  python3 probes/rewind_capability.py [--bin PATH] [--assert-lead]
"""
import argparse
import json
import os
import re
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


def strip_code888(env):
    return {k: v for k, v in env.items() if not k.startswith("CODE888_")}


def run(cmd, env, cwd=None, timeout=120):
    return subprocess.run(cmd, capture_output=True, text=True, env=env,
                          cwd=cwd, stdin=subprocess.DEVNULL, timeout=timeout)


def msgs_of(state_out):
    m = re.search(r"\bmsgs=(\d+)", state_out or "")
    return int(m.group(1)) if m else None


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

    def add(label, ok, detail):
        steps.append((label, bool(ok), detail))
        return ok

    for prompt in ("one", "two", "three"):
        p = run([binary, "analyze", "--local", "--provider", "replay",
                 "-s", "rw", prompt], env, cwd=ws)
        if p.returncode != 0:
            add("record three turns", False, f"analyze {prompt} rc={p.returncode}")
            return steps
    add("record three turns", True, "analyze x3")

    p = run([binary, "session", "state", "--session", "rw"], env, cwd=ws)
    before = msgs_of(p.stdout)
    if not add("state starts at six messages", before == 6,
               f"msgs={before}"):
        return steps

    p = run([binary, "session", "rewind", "--session", "rw", "--to", "1"],
            env, cwd=ws)
    out = (p.stdout or "") + (p.stderr or "")
    if not add("rewind drops two turns in place",
               p.returncode == 0 and "dropped=2" in out and "kept=2" in out,
               out.strip().splitlines()[0] if out else ""):
        return steps

    p = run([binary, "session", "state", "--session", "rw"], env, cwd=ws)
    after = msgs_of(p.stdout)
    if not add("same session now has two messages", after == 2, f"msgs={after}"):
        return steps

    p = run([binary, "session", "verify", "--session", "rw",
             "--format", "json"], env, cwd=ws)
    try:
        doc = json.loads(p.stdout)
    except Exception:  # noqa: BLE001
        doc = {}
    warns = [f for f in doc.get("findings", []) if f.get("severity") == "warn"]
    codes = [f.get("code") for f in warns]
    if not add("post-rewind audit has no errors",
               p.returncode == 0 and doc.get("ok") is True
               and doc.get("counts", {}).get("errors") == 0
               and len(warns) == doc.get("counts", {}).get("warnings")
               and all(c == "not_in_track" for c in codes),
               f"errors={doc.get('counts', {}).get('errors')} warns={codes}"):
        return steps

    p = run([binary, "session", "replay", "rw", "--all"], env, cwd=ws)
    out = (p.stdout or "") + (p.stderr or "")
    if not add("recordings remain self-consistent",
               p.returncode == 0 and out.startswith("ok turns="),
               out.strip().splitlines()[0] if out else ""):
        return steps

    p = run([binary, "session", "rewind", "--session", "rw", "--to", "99"],
            env, cwd=ws)
    p2 = run([binary, "session", "state", "--session", "rw"], env, cwd=ws)
    if not add("out-of-range rewind is refused and changes nothing",
               p.returncode == 1 and "exceeds user turns" in (p.stdout + p.stderr)
               and msgs_of(p2.stdout) == 2,
               f"rc={p.returncode} msgs={msgs_of(p2.stdout)}"):
        return steps
    return steps


def rival_absent(name, binary, tmp):
    env = strip_code888(os.environ)
    env["HOME"] = os.path.join(tmp, "rival-" + name)
    os.makedirs(env["HOME"], exist_ok=True)

    def help_of(args):
        p = subprocess.run([binary, *args], capture_output=True, text=True,
                           env=env, timeout=30, stdin=subprocess.DEVNULL)
        return p.returncode, (p.stdout + p.stderr).lower()

    if name == "opencode":
        rc, low = help_of(["session", "--help"])
        ok = rc == 0 and "delete" in low and "export" in low \
            and "rewind" not in low
        return ok, "session list/delete/export/import; no rewind"
    if name == "codex":
        rc, low = help_of(["--help"])
        ok = rc == 0 and "fork" in low and "delete" in low \
            and "rewind" not in low
        return ok, "fork/resume/delete; fork is a new session, no in-place rewind"
    if name == "grok-build":
        rc, low = help_of(["sessions", "--help"])
        ok = rc == 0 and "delete" in low and "search" in low \
            and "rewind" not in low
        return ok, "sessions list/search/delete; no rewind"
    if name == "dsh":
        rc, low = help_of(["headless", "--help"])
        ok = rc == 0 and "--session-id" in low and "rewind" not in low
        return ok, "headless --session-id resume; no rewind"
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
        print(f"FAIL: rewind-capability binary not found: {binary}")
        return 2
    rivals = {n: getattr(args, n) for n in DEFAULT_RIVALS}

    tmp = tempfile.mkdtemp(prefix="c888-rw-")
    try:
        steps = positive(binary, tmp)
        print("capability: in-place rewind of a session to the Nth user turn")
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
                print("FAILED: rewind-capability code888 positive steps failed")
                return 1
            missing = [n for n, ok in rival_ok.items() if not ok]
            if missing:
                print(f"FAILED: rewind-capability rival path found/changed: {missing}")
                return 1
            print("PASS: rewind-capability (code888 rewinds in place and stays"
                  " auditable; four rivals have no rewind)")
            return 0
        print("measured: rewind-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
