#!/usr/bin/env python3
"""并行工具调用的结果必须互相独立（R140）。

## 为什么测这个

`Grep` / `Glob` / `ReadFile` 的 cap 里 `Parallel := True`——宿主可以同一轮里
并发调用它们。若实现里有**共享可变状态**，两个并发搜索会互相覆盖结果。

当前实现状态全在局部（`TWalkState` 是局部记录），实测独立。但这条性质
**没有门**：以后谁加一个单元级缓存/计数器，就会静默串结果，而单调用测试
抓不到。

## 判据

同一 assistant 消息里发出 3 个调用（Grep / ReadFile / Glob），每个用**不同
目标**：

1. 三个结果都回来（一个都不缺）；
2. 每个结果**只包含自己的内容**，不夹带别人的；
3. 进程正常结束。

用法：python3 probes/parallel_tools.py [--bin build/bin/code888]
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=os.path.join(ROOT, "build/bin/code888"))
    args = ap.parse_args()
    bin_path = os.path.abspath(args.bin)
    if not os.access(bin_path, os.X_OK):
        print("FAIL: parallel binary not executable: %s" % bin_path)
        return 91

    work = tempfile.mkdtemp(prefix="par-")
    home = tempfile.mkdtemp(prefix="parh-")
    os.makedirs(os.path.join(work, "src"))
    for name, needle in (("a.txt", "NEEDLE_ALPHA"), ("b.txt", "NEEDLE_BETA")):
        with open(os.path.join(work, "src", name), "w") as f:
            f.write("padding\n%s here\n" % needle)
    os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
    fx = os.path.join(home, "fx.json")
    with open(fx, "w") as f:
        json.dump({"deltas": [
            {"kind": "tool_use_start", "tool_id": "c1", "tool_name": "Grep",
             "tool_index": 0},
            {"kind": "tool_use_end", "tool_id": "c1", "tool_name": "Grep",
             "tool_index": 0,
             "tool_input": json.dumps({"pattern": "NEEDLE_ALPHA"})},
            {"kind": "tool_use_start", "tool_id": "c2", "tool_name": "ReadFile",
             "tool_index": 1},
            {"kind": "tool_use_end", "tool_id": "c2", "tool_name": "ReadFile",
             "tool_index": 1,
             "tool_input": json.dumps({"path": "src/b.txt"})},
            {"kind": "tool_use_start", "tool_id": "c3", "tool_name": "Glob",
             "tool_index": 2},
            {"kind": "tool_use_end", "tool_id": "c3", "tool_name": "Glob",
             "tool_index": 2,
             "tool_input": json.dumps({"pattern": "**/*.txt"})},
            {"kind": "message_end", "finish_reason": "tool_calls", "done": True},
        ]}, f)
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file", "CODE888_REPLAY_FIXTURE": fx})

    fails = []

    def check(cond, label, detail=""):
        if cond:
            print("ok: parallel %s" % label)
        else:
            fails.append(label)
            print("FAIL: parallel %s%s" % (label, (" — " + str(detail)[:260]) if detail else ""))

    try:
        subprocess.run([bin_path, "--tools", "--profile", "full-access",
                        "analyze", "--local", "--provider", "replay",
                        "--model", "replay", "x"],
                       capture_output=True, text=True, env=env, cwd=work,
                       timeout=180, stdin=subprocess.DEVNULL)

        res = {}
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
                    if part.get("kind") == "tool_result":
                        res.setdefault(part.get("id"),
                                       part.get("text") or part.get("error") or "")
            break

        check(all(k in res for k in ("c1", "c2", "c3")),
              "all three concurrent calls returned", sorted(res))
        g, rf, gl = res.get("c1", ""), res.get("c2", ""), res.get("c3", "")

        check("NEEDLE_ALPHA" in g and "NEEDLE_BETA" not in g,
              "Grep result holds only its own pattern", g[:160])
        check("NEEDLE_BETA" in rf and "NEEDLE_ALPHA" not in rf,
              "ReadFile result holds only the file it read", rf[:160])
        check("a.txt" in gl and "b.txt" in gl,
              "Glob result lists both files (full listing)", gl[:160])
    finally:
        shutil.rmtree(work, ignore_errors=True)
        shutil.rmtree(home, ignore_errors=True)

    if fails:
        print("\nFAILED: parallel-tools — %s" % ", ".join(fails))
        return 2
    print("\nPASS: parallel-tools (concurrent results stay separate)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
