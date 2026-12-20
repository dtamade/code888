#!/usr/bin/env python3
"""边界输入的检索行为（R134）：超长行、二进制、符号链接环、深目录。

用 replay 驱动（零模型零网络），直接看工具回给模型的结果文本。

## 每条判据

1. **超长单行**（文件 > 1 MiB 且只有一行）：命中必须被找到。
   修前实测：2.4 MB 单行里 NEEDLE 明明存在，返回空 —— 模型会据此断定
   「不存在」。这是假阴性。
2. **二进制**：必须拒收并说明（不能把 NUL 内容当文本回给模型）。
3. **符号链接环**：不能挂死、不能无限展开。
4. **深目录**（40 层）：不能崩，且能找到底部的文件（或有明确深度上限说明）。

用法：python3 probes/boundary_inputs.py [--bin build/bin/code888]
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


def make_corpus(base):
    src = os.path.join(base, "src")
    os.makedirs(src, exist_ok=True)
    # 1) 小文件（对照）
    with open(os.path.join(src, "normal.txt"), "w") as f:
        f.write("alpha\nNEEDLE_SMALL here\nomega\n")
    # 2) 超长单行：2.4 MB 一行，needle 在 1.2 MB 处（超出任何 1 MiB 内部上限）
    with open(os.path.join(src, "longline.txt"), "w") as f:
        f.write("A" * 1_200_000 + "NEEDLE_DEEP" + "B" * 1_200_000)
    # 3) 二进制：含 NUL
    with open(os.path.join(src, "bin.dat"), "wb") as f:
        f.write(bytes(range(256)) * 64)
    # 4) 符号链接环
    os.symlink(os.path.join(src, "loopB"), os.path.join(src, "loopA"))
    os.symlink(os.path.join(src, "loopA"), os.path.join(src, "loopB"))
    os.symlink(src, os.path.join(src, "selflink"))
    # 5) 深目录 40 层
    p = os.path.join(src, "deep")
    for i in range(40):
        p = os.path.join(p, "d%d" % i)
    os.makedirs(p, exist_ok=True)
    with open(os.path.join(p, "leaf.txt"), "w") as f:
        f.write("DEEP_LEAF_VALUE\n")
    return src


def run_tool(bin_path, work, tool, tool_input, timeout=120):
    home = tempfile.mkdtemp(prefix="bd-")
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
    try:
        p = subprocess.run([bin_path, "--tools", "--profile", "full-access",
                            "analyze", "--local", "--provider", "replay",
                            "--model", "replay", "x"],
                           capture_output=True, text=True, env=env, cwd=work,
                           timeout=timeout, stdin=subprocess.DEVNULL)
        rc = p.returncode
        crashed = False
    except subprocess.TimeoutExpired:
        rc = None
        crashed = True
    elapsed = time.monotonic() - t0

    # R134：replay 提供方会**重复**同一组 delta，工具因此被调用多次，
    # 最后一轮往往是空结果。取**第一个非空**结果才是这次工具调用的答案。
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
    return rc, crashed, elapsed, text


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=os.path.join(ROOT, "build/bin/code888"))
    args = ap.parse_args()
    bin_path = os.path.abspath(args.bin)
    if not os.access(bin_path, os.X_OK):
        print("FAIL: boundary binary not executable: %s" % bin_path)
        return 91

    base = tempfile.mkdtemp(prefix="bdc-")
    make_corpus(base)
    fails = []

    def check(cond, label, detail=""):
        if cond:
            print("ok: boundary %s" % label)
        else:
            fails.append(label)
            print("FAIL: boundary %s%s" % (label, (" — " + detail[:260]) if detail else ""))

    try:
        # ① 对照组：小文件必须命中（证明探针有效）
        rc, crashed, secs, text = run_tool(bin_path, base, "Grep",
                                           {"pattern": "NEEDLE_SMALL"})
        check(text is not None and "NEEDLE_SMALL" in text,
              "small file match found (control)", str(text)[:200])

        # ② 超长单行：命中必须找到
        rc, crashed, secs, text = run_tool(bin_path, base, "Grep",
                                           {"pattern": "NEEDLE_DEEP"})
        check(text is not None and "NEEDLE_DEEP" in text,
              "match beyond 1 MiB in one long line is found", str(text)[:200])

        # ③ 二进制：必须明确拒收/跳过，且不把 NUL 当文本回灌
        rc, crashed, secs, text = run_tool(bin_path, base, "ReadFile",
                                           {"path": "src/bin.dat"})
        low = (text or "").lower()
        check(text is not None and ("binary" in low or "\x00" not in (text or "")),
              "binary file is refused or reported, not echoed as text",
              str(text)[:200])

        # ④ 符号链接环：Glob 不能挂死
        rc, crashed, secs, text = run_tool(bin_path, base, "Glob",
                                           {"pattern": "**/leaf.txt"})
        check(not crashed,
              "glob through a symlink loop terminates", "%.1fs" % secs)

        # ⑤ 深目录：两种都算合格——(a) 真的找到，(b) **明说深度上限没搜到底**。
        # 不合格的只有一种：静默返回「没有」，让用户以为文件不存在。
        t5 = text or ""
        found = "leaf.txt" in t5
        told = ("stopped at" in t5 and "not searched" in t5)
        check(found or told,
              "deep dir: found, or told the depth limit stopped the walk",
              str(text)[:240])
    finally:
        shutil.rmtree(base, ignore_errors=True)

    if fails:
        print("\nFAILED: boundary-inputs — %s" % ", ".join(fails))
        return 2
    print("\nPASS: boundary-inputs (long line / binary / symlink loop / deep dir)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
