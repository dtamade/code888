#!/usr/bin/env python3
"""非常规文件（FIFO/socket/设备）会不会让工具永久卡死（R138）。

## 缺陷

工作区里放一个 **FIFO**（命名管道），`Grep` 与 `ReadFile` 都会**永久阻塞**：
打开一个没有写者的管道会一直等，而工具层没有超时——整个 turn 卡死，
用户看到的是 agent 不动了。

**这比报错更糟**：没有任何信息，用户不知道是卡了还是慢。

## 门怎么判

1. **Grep 遇到 FIFO 必须在限时内返回**（不挂起）；
2. 返回里要**说明跳过了非常规文件**（没说就是静默少给）；
3. 普通文件仍能命中（对照）；
4. **ReadFile 读 FIFO 必须明确拒绝**，且报出文件类型；
5. `Glob` 不受影响（它只列名不读内容）。

用法：python3 probes/special_files.py [--bin build/bin/code888]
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
LIMIT = 45  # 秒：远大于正常搜索，但远小于「永久」


def make_corpus(base):
    src = os.path.join(base, "src")
    os.makedirs(src)
    with open(os.path.join(src, "ok.txt"), "w") as f:
        f.write("alpha\nNEEDLE_VISIBLE here\n")
    os.mkfifo(os.path.join(src, "pipe.fifo"))
    return src


def run_tool(bin_path, work, tool, tool_input, timeout=LIMIT):
    home = tempfile.mkdtemp(prefix="sp-")
    os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
    fx = os.path.join(home, "fx.json")
    with open(fx, "w") as f:
        json.dump({"deltas": [
            {"kind": "tool_use_start", "tool_id": "c1", "tool_name": tool,
             "tool_index": 0},
            {"kind": "tool_use_end", "tool_id": "c1", "tool_name": tool,
             "tool_index": 0, "tool_input": json.dumps(tool_input)},
            {"kind": "message_end", "finish_reason": "tool_calls", "done": True},
        ]}, f)
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file", "CODE888_REPLAY_FIXTURE": fx})
    t0 = time.monotonic()
    hung = False
    try:
        subprocess.run([bin_path, "--tools", "--profile", "full-access",
                        "analyze", "--local", "--provider", "replay",
                        "--model", "replay", "x"],
                       capture_output=True, text=True, env=env, cwd=work,
                       timeout=timeout, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        hung = True
    elapsed = time.monotonic() - t0

    text, err, ok = None, None, None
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
                    text, err, ok = cand, part.get("error"), part.get("ok")
        break
    shutil.rmtree(home, ignore_errors=True)
    return hung, elapsed, text, err, ok


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=os.path.join(ROOT, "build/bin/code888"))
    args = ap.parse_args()
    bin_path = os.path.abspath(args.bin)
    if not os.access(bin_path, os.X_OK):
        print("FAIL: special binary not executable: %s" % bin_path)
        return 91

    base = tempfile.mkdtemp(prefix="spc-")
    fails = []

    def check(cond, label, detail=""):
        if cond:
            print("ok: special %s" % label)
        else:
            fails.append(label)
            print("FAIL: special %s%s" % (label, (" — " + str(detail)[:300]) if detail else ""))

    try:
        make_corpus(base)

        # ① Grep 不能挂起
        hung, secs, text, err, ok = run_tool(bin_path, base, "Grep",
                                             {"pattern": "NEEDLE"})
        check(not hung, "grep returns instead of hanging on a FIFO",
              "%.1fs (limit %ds)" % (secs, LIMIT))
        # ② 普通文件仍命中
        check(text is not None and "NEEDLE_VISIBLE" in (text or ""),
              "the regular file is still searched", repr(text)[:250])
        # ③ 必须说明跳过了非常规文件
        low = (text or "").lower()
        check("special" in low and "not searched" in low,
              "says special files were skipped rather than searched",
              repr(text)[:300])

        # ④ ReadFile 读 FIFO：拒绝且点名类型
        hung2, secs2, text2, err2, ok2 = run_tool(
            bin_path, base, "ReadFile", {"path": "src/pipe.fifo"})
        check(not hung2, "ReadFile refuses a FIFO instead of blocking on it",
              "%.1fs" % secs2)
        refused = (ok2 is False) and ("not a regular file" in (err2 or ""))
        check(refused, "ReadFile names the reason (not a regular file)",
              repr(err2)[:300])

        # ⑤ Glob 只列名，不受影响
        hung3, secs3, text3, _, _ = run_tool(bin_path, base, "Glob",
                                             {"pattern": "**/*.txt"})
        check(not hung3 and "ok.txt" in (text3 or ""),
              "glob still lists regular files", repr(text3)[:250])
    finally:
        shutil.rmtree(base, ignore_errors=True)

    if fails:
        print("\nFAILED: special-files — %s" % ", ".join(fails))
        return 2
    print("\nPASS: special-files (a FIFO neither hangs the search nor is silently searched)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
