#!/usr/bin/env python3
"""离线逐字节重放能力：五方对局（R146）。

## 能力定义

**录制真实模型流 → 不起 provider、不联网 → 重新折叠并与会话真源逐字节比对。**

判据不是「有没有日志」：codex 有 rollout、grok 有 trace、opencode 有 session
export/import、dsh 有会话快照——它们都能**记录/导出**，但都没有产品命令把记录
**离线重放并校验**。这正是本探针要钉的差别。

## code888 正向（必须全过）

1. `CODE888_REPLAY_FIXTURE` 发一段 `text_delta(PONG) + message_end(stop)`，
   `analyze --provider replay -s capstone` 落一条真实 turn；
2. `session replay capstone --verify` → `ok turn=…`，退出 0；
3. `session replay capstone --all --against-session` → `ok turns=1`，退出 0；
4. 把录制体里的一个字节改掉 → `--verify` 必须 `crc_mismatch`、退出 2；
5. 还原后再次 `--verify` 必须恢复 0。

## 四家失败（各自最近似路径）

- opencode：`session` 子命令只有 list/delete/export/import，无 replay/verify；
- codex：`debug replay --help` → `unrecognized subcommand 'replay'`（退出非 0）；
- grok-build：`trace` 只做 export/upload trace，无 replay/verify；
- dsh：`headless --session-id` 是续跑，不是重放；help 里无 replay/verify。

`--assert-lead` 时，code888 五步全过且四家均无该路径才 PASS。
任一家将来补上 replay/verify，本门会红——领先消失就该红。

负向（门自身）：
  python3 probes/replay_capability.py --bin /bin/true --assert-lead
  -> FAILED: replay-capability（code888 正向步骤失败）

用法：
  python3 probes/replay_capability.py [--bin PATH] [--assert-lead]
                                      [--opencode PATH] [--codex PATH]
                                      [--grok PATH] [--dsh PATH]
"""
import argparse
import glob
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


def run(cmd, env, cwd=None, timeout=60):
    return subprocess.run(cmd, capture_output=True, text=True, env=env,
                          cwd=cwd, stdin=subprocess.DEVNULL, timeout=timeout)


def strip_code888(env):
    return {k: v for k, v in env.items() if not k.startswith("CODE888_")}


def code888_positive(binary, tmp):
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

    def step(name, p, want_rc, must=None, must_not=None):
        out = (p.stdout or "") + (p.stderr or "")
        ok = p.returncode == want_rc
        if must:
            ok = ok and any(m in out for m in must)
        if must_not:
            ok = ok and not any(m in out for m in must_not)
        steps.append((name, ok, p.returncode, out.strip().splitlines()[:1]))
        return ok, out

    p = run([binary, "analyze", "--local", "--provider", "replay",
             "-s", "capstone", "hi"], env, cwd=ws, timeout=120)
    if not step("record a real turn", p, 0)[0]:
        return steps, None

    p = run([binary, "session", "replay", "capstone", "--verify"], env,
            cwd=ws, timeout=60)
    if not step("offline byte-exact verify", p, 0, must=["ok turn="])[0]:
        return steps, None

    p = run([binary, "session", "replay", "capstone", "--all",
             "--against-session"], env, cwd=ws, timeout=60)
    if not step("batch verify against durable truth", p, 0,
                must=["ok turns=1"])[0]:
        return steps, None

    recs = glob.glob(os.path.join(home, ".code888", "sessions", "*", "capstone",
                                  ".replay", "*.json"))
    if not recs:
        steps.append(("recording exists", False, None, ["no .replay/*.json"]))
        return steps, None
    rec = recs[0]
    original = open(rec, encoding="utf-8").read()
    try:
        if "PONG" not in original:
            steps.append(("recording contains the stream", False, None,
                          ["PONG not in recording"]))
            return steps, None
        with open(rec, "w", encoding="utf-8") as f:
            f.write(original.replace("PONG", "XONG", 1))
        p = run([binary, "session", "replay", "capstone", "--verify"], env,
                cwd=ws, timeout=60)
        if not step("tampered byte is rejected", p, 2,
                    must=["crc_mismatch"])[0]:
            return steps, None
    finally:
        with open(rec, "w", encoding="utf-8") as f:
            f.write(original)

    p = run([binary, "session", "replay", "capstone", "--verify"], env,
            cwd=ws, timeout=60)
    if not step("restored recording verifies", p, 0, must=["ok turn="])[0]:
        return steps, None
    return steps, rec


def rival_absent(name, binary, tmp):
    """Return (ok, detail). ok means: no product replay/verify path found."""
    env = strip_code888(os.environ)
    env["HOME"] = os.path.join(tmp, "rival-" + name)
    os.makedirs(env["HOME"], exist_ok=True)
    if name == "opencode":
        p = run([binary, "session", "--help"], env, timeout=30)
        out = (p.stdout or "") + (p.stderr or "")
        ok = (p.returncode == 0 and "export" in out and "import" in out
              and "replay" not in out.lower())
        return ok, "session: list/delete/export/import; no replay" if ok else out[:160]
    if name == "codex":
        p = run([binary, "debug", "replay", "--help"], env, timeout=30)
        out = (p.stdout or "") + (p.stderr or "")
        ok = p.returncode != 0 and "unrecognized subcommand 'replay'" in out
        return ok, "debug replay -> unrecognized subcommand" if ok else out[:160]
    if name == "grok-build":
        p = run([binary, "trace", "--help"], env, timeout=30)
        out = (p.stdout or "") + (p.stderr or "")
        ok = (p.returncode == 0 and "export" in out.lower()
              and "upload" in out.lower() and "replay" not in out.lower())
        return ok, "trace: export/upload only; no replay/verify" if ok else out[:160]
    if name == "dsh":
        p = run([binary, "headless", "--help"], env, timeout=30)
        out = (p.stdout or "") + (p.stderr or "")
        ok = (p.returncode == 0 and "--session-id" in out
              and "replay" not in out.lower() and "verify" not in out.lower())
        return ok, "headless: --session-id resume; no replay/verify" if ok else out[:160]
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
        print(f"FAIL: replay-capability binary not found: {binary}")
        return 2
    rivals = {n: getattr(args, n) for n in DEFAULT_RIVALS}

    tmp = tempfile.mkdtemp(prefix="c888-replay-")
    try:
        steps, rec = code888_positive(binary, tmp)
        print("capability: offline byte-exact replay of a recorded model stream")
        print("code888:")
        for name, ok, rc, line in steps:
            print(f"  {'ok ' if ok else 'FAIL'} {name}"
                  f" (rc={rc}) {line[0] if line else ''}")
        c888_ok = all(ok for _, ok, _, _ in steps) and rec is not None
        if rec:
            print(f"  recording: {rec}")

        rival_ok = {}
        print("rivals (nearest path):")
        for name, path in rivals.items():
            if not os.path.exists(path):
                rival_ok[name] = False
                print(f"  FAIL {name}: binary not found: {path}")
                continue
            ok, detail = rival_absent(name, path, tmp)
            rival_ok[name] = ok
            print(f"  {'NO ' if ok else 'FAIL'} {name}: {detail}")

        if args.assert_lead:
            if not c888_ok:
                print("FAILED: replay-capability code888 positive steps failed")
                return 1
            missing = [n for n, ok in rival_ok.items() if not ok]
            if missing:
                print(f"FAILED: replay-capability rival path found/changed: {missing}")
                return 1
            print("PASS: replay-capability (code888 replays and verifies offline;"
                  " four rivals have no product path)")
            return 0
        print("measured: replay-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
