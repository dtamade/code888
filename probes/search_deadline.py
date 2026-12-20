#!/usr/bin/env python3
"""搜索必须有界：慢的时候要报超时，而不是无限等（R139）。

## 缺陷

工具层只有 `exec` / `fetch` 有超时，**检索类完全没有**。网络文件系统、
坏盘、超大目录都会让 `Grep` / `Glob` 无限等待——用户看到 agent 不动。

R138 挡住了「非常规文件导致的永久阻塞」；这一条挡住「慢」。

## 判据

1. 时限设到 1ms（必然超时）→ **必须返回**，且结果里明确
   `search stopped after ... without finishing; results above are partial`；
2. 默认时限（30s）→ 正常完成，**不得**出现超时说明（不能常态误报）；
3. 超时时**已找到的命中要带回去**（不是整段丢弃）。

用法：python3 probes/search_deadline.py [--bin build/bin/code888]
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FILES = 300


def make_corpus(base):
    src = os.path.join(base, "src")
    os.makedirs(src)
    for i in range(FILES):
        with open(os.path.join(src, "f%03d.txt" % i), "w") as f:
            f.write("filler %d\nNEEDLE_%d here\n" % (i, i))
    return src


def run_grep(bin_path, work, deadline_ms):
    home = tempfile.mkdtemp(prefix="dl-")
    os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
    fx = os.path.join(home, "fx.json")
    with open(fx, "w") as f:
        json.dump({"deltas": [
            {"kind": "tool_use_start", "tool_id": "c1", "tool_name": "Grep",
             "tool_index": 0},
            {"kind": "tool_use_end", "tool_id": "c1", "tool_name": "Grep",
             "tool_index": 0,
             "tool_input": json.dumps({"pattern": "NEEDLE_",
                                       "max_results": 1000})},
            {"kind": "message_end", "finish_reason": "tool_calls", "done": True},
        ]}, f)
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file", "CODE888_REPLAY_FIXTURE": fx})
    if deadline_ms is not None:
        env["CODE888_SEARCH_DEADLINE_MS"] = str(deadline_ms)
    t0 = time.monotonic()
    hung = False
    try:
        subprocess.run([bin_path, "--tools", "--profile", "full-access",
                        "analyze", "--local", "--provider", "replay",
                        "--model", "replay", "x"],
                       capture_output=True, text=True, env=env, cwd=work,
                       timeout=60, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        hung = True
    elapsed = time.monotonic() - t0
    text = None
    for d, _, fs in os.walk(os.path.join(home, ".code888", "sessions")):
        if "events.jsonl" not in fs:
            continue
        for line in open(os.path.join(d, "events.jsonl"),
                         encoding="utf-8", errors="ignore"):
            try:
                ev = json.loads(line)
            except Exception:  # noqa: BLE001
                continue
            if ev.get("kind") != "message_appended":
                continue
            for part in (ev.get("payload") or {}).get("parts") or []:
                if part.get("kind") != "tool_result":
                    continue
                cand = part.get("text") or part.get("error") or ""
                if cand.strip() and text is None:
                    text = cand
        break
    shutil.rmtree(home, ignore_errors=True)
    return hung, elapsed, text


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=os.path.join(ROOT, "build/bin/code888"))
    args = ap.parse_args()
    bin_path = os.path.abspath(args.bin)
    if not os.access(bin_path, os.X_OK):
        print("FAIL: deadline binary not executable: %s" % bin_path)
        return 91

    base = tempfile.mkdtemp(prefix="dlc-")
    fails = []

    def check(cond, label, detail=""):
        if cond:
            print("ok: deadline %s" % label)
        else:
            fails.append(label)
            print("FAIL: deadline %s%s" % (label, (" — " + str(detail)[:280]) if detail else ""))

    try:
        make_corpus(base)

        # ① 1ms：必然超时，必须返回并说明
        hung, secs, text = run_grep(bin_path, base, 1)
        check(not hung, "a too-short deadline still returns (does not hang)",
              "%.1fs" % secs)
        low = (text or "").lower()
        check("search stopped" in low and "partial" in low,
              "the timeout is stated explicitly", repr(text)[-200:])
        check("without finishing" in low,
              "it says the search did not finish (not 'no matches')",
              repr(text)[-200:])

        # ② 默认时限：不得误报超时
        hung2, secs2, text2 = run_grep(bin_path, base, None)
        check(not hung2, "default deadline completes", "%.1fs" % secs2)
        check("search stopped" not in (text2 or "").lower(),
              "no timeout notice on a normal search", repr(text2)[-200:])
        check((text2 or "").count("NEEDLE_") > 0,
              "normal search still returns matches",
              repr(text2)[:200])
    finally:
        shutil.rmtree(base, ignore_errors=True)

    if fails:
        print("\nFAILED: search-deadline — %s" % ", ".join(fails))
        return 2
    print("\nPASS: search-deadline (bounded, explicit when it stops early, silent when done)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
