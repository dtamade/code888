#!/usr/bin/env python3
"""持久工具意图台账 + SIGKILL 后 in-flight 判定：五方对局（R148）。

## 能力定义（不是「能 resume」）

工具执行前先把 intent **fsync** 落盘；崩溃后产品必须回答：
**每个工具调用的副作用到底提交了没有？** 对未决项显式报 in-flight，不谎报
已提交；`recover --retry` 用 supersede 把它标记为「旧 turn 已被显式重试取代」，
而不是猜「应该执行了」或「应该没执行」。

resume 只是接着跑；本能力是**崩溃后的副作用判定**。

## code888 正向（必须全过）

复用 `scripts/check_crash_matrix.py` 的确定性注入：
`CODE888_CRASH_STAGE=tool_inflight` + ready 文件 → 外部真实 SIGKILL。

1. SIGKILL 后 `session verify --format json`：`in_flight=1`、`commits=0`、
   `warnings>=1` 且含 `unresolved_call`；
2. `session recover` 必须暴露未收尾 turn；
3. `session recover --retry <turn>`：`in_flight=0`、`superseded=1`、`errors=0`；
4. post-verify 不再有 `unresolved_call`（余下 `not_in_track` 是重试替换旧录制的
   诚实告警，不算错误）。

R149 把矩阵推到 **commit 边界**：`tool_committed` 在 commit fsync 后、turn 收尾前
SIGKILL，verify 必须 `in_flight=0`、`commits>=1`、`committed>=1`，且不得再报
`unresolved_call`——证明台账能分「已提交」与「未决」，而不只是能报 in-flight。

## 四家失败（最近似路径）

- opencode：`session` 只有 list/delete/export/import；`restart.ts` 自述
  "Recovery is at-least-once"，`file-mutation.ts` TODO 明说崩溃幂等未定义；
- codex：CLI 有 `resume`/`doctor`，无 verify/recover；`otel/README.md` 明说
  "without an exactly-once guarantee"；
- grok-build：`sessions` 只有 list/search/delete；用户指南明说
  "resume is not exactly-once"；
- dsh：`headless --session-id` 只是续跑；文档明说 "exactly-once delivery is not
  guaranteed"。

`--assert-lead`：code888 四步全过 + 四家均无 verify/recover 才 PASS。
任一家补上，门会红。

负向：
  python3 probes/tool_ledger_capability.py --bin /bin/true --assert-lead
  -> FAILED（无法建会话/SIGKILL 注入）

用法：
  python3 probes/tool_ledger_capability.py [--bin PATH] [--assert-lead]
"""
import argparse
import importlib.util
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
SOURCE_MARKERS = {
    "opencode": ("~/projects/opencode/packages/core/src/file-mutation.ts",
                 "TODO: Define crash recovery and idempotency"),
    "codex": ("~/projects/codex/codex-rs/otel/README.md",
              "without an exactly-once guarantee"),
    "grok-build": ("~/projects/grok-build/crates/codegen/xai-grok-pager/docs/"
                   "user-guide/04-slash-commands.md", "resume is not exactly-once"),
    "dsh": ("~/projects/deepseek-harness/docs/user/guide/schedule.md",
            "exactly-once delivery is not guaranteed"),
}


def load_crash_matrix():
    path = os.path.join(ROOT, "scripts", "check_crash_matrix.py")
    spec = importlib.util.spec_from_file_location("c888_crash_matrix", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def strip_code888(env):
    return {k: v for k, v in env.items() if not k.startswith("CODE888_")}


def run_json(binary, args, home, work, extra_env=None):
    env = strip_code888(os.environ)
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888")})
    if extra_env:
        env.update(extra_env)
    p = subprocess.run([binary, *args], cwd=work, env=env,
                       capture_output=True, text=True, timeout=120,
                       stdin=subprocess.DEVNULL)
    return p


def positive(binary, tmp, cm):
    steps = []

    def add(label, ok, detail):
        steps.append((label, bool(ok), detail))
        return ok

    root = os.path.join(tmp, "crash")
    os.makedirs(root, exist_ok=True)
    try:
        home, work = cm.crash_at(binary, root, "tool_inflight")
    except BaseException as e:  # noqa: BLE001 - any injection failure is red
        add("SIGKILL at tool_inflight", False, f"{type(e).__name__}: {e}")
        return steps
    add("SIGKILL at tool_inflight", True, "ready file -> real SIGKILL")

    p = run_json(binary, ["session", "verify", "--session", "crash",
                          "--format", "json"], home, work)
    try:
        doc = json.loads(p.stdout)
    except Exception:  # noqa: BLE001
        doc = {}
    tl = doc.get("tool_ledger") or {}
    warns = [f.get("code") for f in doc.get("findings", [])
             if f.get("severity") == "warn"]
    if not add("verify reports the unresolved intent",
               p.returncode == 0 and tl.get("exists") is True
               and tl.get("in_flight") == 1 and tl.get("commits") == 0
               and "unresolved_call" in warns,
               f"in_flight={tl.get('in_flight')} commits={tl.get('commits')} "
               f"warns={warns}"):
        return steps

    # R149：把矩阵推到 commit 边界——commit 已 fsync 后崩溃，必须报「已提交」
    # 而不是继续挂在 in-flight。两个边界分得清，台账才有判定力。
    root2 = os.path.join(tmp, "committed")
    os.makedirs(root2, exist_ok=True)
    try:
        home2, work2 = cm.crash_at(binary, root2, "tool_committed")
    except BaseException as e:  # noqa: BLE001
        add("SIGKILL after tool commit", False, f"{type(e).__name__}: {e}")
        return steps
    add("SIGKILL after tool commit", True, "ready file -> real SIGKILL")
    p = run_json(binary, ["session", "verify", "--session", "crash",
                          "--format", "json"], home2, work2)
    try:
        doc3 = json.loads(p.stdout)
    except Exception:  # noqa: BLE001
        doc3 = {}
    tl3 = doc3.get("tool_ledger") or {}
    warns3 = [f.get("code") for f in doc3.get("findings", [])
              if f.get("severity") == "warn"]
    if not add("committed call is not left in-flight",
               p.returncode == 0 and tl3.get("in_flight") == 0
               and tl3.get("commits", 0) >= 1
               and tl3.get("committed", 0) >= 1
               and "unresolved_call" not in warns3,
               f"in_flight={tl3.get('in_flight')} commits={tl3.get('commits')} "
               f"committed={tl3.get('committed')} warns={warns3}"):
        return steps

    p = run_json(binary, ["session", "recover", "--session", "crash"], home, work)
    rec = (p.stdout or "").strip()
    m = re.match(r"(\S+)\s", rec)
    turn = m.group(1) if m else ""
    if not add("recover exposes the unfinished turn",
               p.returncode == 0 and turn != ""
               and "prompt=crash at tool_inflight" in rec,
               rec.splitlines()[0] if rec else ""):
        return steps

    fixture = os.path.join(root, "fixture-tool_inflight.json")
    p = run_json(binary, ["session", "recover", "--session", "crash",
                          "--retry", turn], home, work,
                 extra_env={"CODE888_REPLAY_FIXTURE": fixture})
    if not add("recover --retry resolves the intent",
               p.returncode == 0, f"retry {turn} rc={p.returncode}"):
        return steps

    p = run_json(binary, ["session", "verify", "--session", "crash",
                          "--format", "json"], home, work)
    try:
        doc2 = json.loads(p.stdout)
    except Exception:  # noqa: BLE001
        doc2 = {}
    tl2 = doc2.get("tool_ledger") or {}
    warns2 = [f.get("code") for f in doc2.get("findings", [])
              if f.get("severity") == "warn"]
    add("post-retry ledger has no unresolved call",
        p.returncode == 0 and doc2.get("counts", {}).get("errors") == 0
        and tl2.get("in_flight") == 0 and tl2.get("superseded") == 1
        and tl2.get("committed", 0) >= 1 and "unresolved_call" not in warns2,
        f"in_flight={tl2.get('in_flight')} superseded={tl2.get('superseded')} "
        f"committed={tl2.get('committed')} warns={warns2}")
    return steps


def rival_absent(name, binary, tmp):
    env = strip_code888(os.environ)
    env["HOME"] = os.path.join(tmp, "rival-" + name)
    os.makedirs(env["HOME"], exist_ok=True)

    def help_of(args):
        p = subprocess.run([binary, *args], capture_output=True, text=True,
                           env=env, timeout=30, stdin=subprocess.DEVNULL)
        return p.returncode, (p.stdout + p.stderr), (p.stdout + p.stderr).lower()

    if name == "opencode":
        rc, out, low = help_of(["session", "--help"])
        ok = rc == 0 and "export" in low and "import" in low \
            and "verify" not in low and "recover" not in low
        detail = "session export/import; no verify/recover (recovery is at-least-once)"
    elif name == "codex":
        rc, out, low = help_of(["--help"])
        ok = rc == 0 and "resume" in low and "doctor" in low \
            and "verify" not in low and "recover" not in low
        detail = "resume/doctor; no verify/recover (no exactly-once guarantee)"
    elif name == "grok-build":
        rc, out, low = help_of(["sessions", "--help"])
        ok = rc == 0 and "list" in low and "search" in low \
            and "verify" not in low and "recover" not in low
        detail = "sessions list/search/delete; no verify/recover (resume is not exactly-once)"
    elif name == "dsh":
        rc, out, low = help_of(["headless", "--help"])
        ok = rc == 0 and "--session-id" in low \
            and "verify" not in low and "recover" not in low
        detail = "headless --session-id resume; no verify/recover (no exactly-once delivery)"
    else:
        return False, "unknown rival"

    marker = SOURCE_MARKERS.get(name)
    if marker:
        path, text = os.path.expanduser(marker[0]), marker[1]
        if os.path.exists(path):
            body = open(path, encoding="utf-8", errors="replace").read()
            if text in body:
                detail += f"; source: {marker[0]} «{text}»"
    return ok, detail


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert-lead", action="store_true")
    for name, path in DEFAULT_RIVALS.items():
        ap.add_argument("--" + name, dest=name, default=path)
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: tool-ledger-capability binary not found: {binary}")
        return 2
    rivals = {n: getattr(args, n) for n in DEFAULT_RIVALS}
    cm = load_crash_matrix()

    tmp = tempfile.mkdtemp(prefix="c888-tool-ledger-")
    try:
        steps = positive(binary, tmp, cm)
        print("capability: durable tool-intent ledger with an in-flight verdict after SIGKILL")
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
                print("FAILED: tool-ledger-capability code888 positive steps failed")
                return 1
            missing = [n for n, ok in rival_ok.items() if not ok]
            if missing:
                print(f"FAILED: tool-ledger-capability rival path found/changed: {missing}")
                return 1
            print("PASS: tool-ledger-capability (code888 distinguishes committed"
                  " from in-flight after SIGKILL; four rivals have no product verdict)")
            return 0
        print("measured: tool-ledger-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
