#!/usr/bin/env python3
"""权限不足的条目是否会让整个搜索失效（R135）。

## 为什么测这个

R134 发现「一个符号链接环让整个 Grep 失败」。同一类问题还有一个更常见的
来源：**读不到的条目**。

真实工作区里普遍存在读不了的文件/目录：
- root 拥有的文件（系统包、docker 卷、sudo 装的东西）
- 另一个用户创建的目录
- 挂载点、FUSE 目录
- 权限被 700 锁住的子目录

只要其中一个让整个搜索失败，用户在**任何**这样的仓库里都搜不到东西。

## 判据

语料：普通文件（含 NEEDLE）、不可读文件（含 NEEDLE）、不可读目录
（里面也有 NEEDLE）。

1. **不可读条目不能让搜索整体失败** —— 普通文件的命中必须返回；
2. **要如实说明有东西没读到**（否则用户以为「只有这些」）；
3. 不可读文件本身不能崩、不能挂死。

用法：python3 probes/unreadable_entries.py [--bin build/bin/code888]
"""
import argparse
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def make_corpus(base):
    src = os.path.join(base, "src")
    os.makedirs(src)
    with open(os.path.join(src, "visible.txt"), "w") as f:
        f.write("alpha\nNEEDLE_VISIBLE here\n")
    secret = os.path.join(src, "locked.txt")
    with open(secret, "w") as f:
        f.write("NEEDLE_LOCKED inside a file we cannot read\n")
    os.chmod(secret, 0)
    locked_dir = os.path.join(src, "locked_dir")
    os.makedirs(locked_dir)
    with open(os.path.join(locked_dir, "hidden.txt"), "w") as f:
        f.write("NEEDLE_IN_LOCKED_DIR\n")
    os.chmod(locked_dir, 0)
    return src


def cleanup_perms(base):
    """恢复权限，否则 rmtree 删不掉。"""
    for d, dirs, files in os.walk(base):
        for name in dirs + files:
            p = os.path.join(d, name)
            try:
                os.chmod(p, stat.S_IRWXU)
            except OSError:
                pass


def run_tool(bin_path, work, tool, tool_input, timeout=180):
    home = tempfile.mkdtemp(prefix="ur-")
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
    crashed = False
    try:
        subprocess.run([bin_path, "--tools", "--profile", "full-access",
                        "analyze", "--local", "--provider", "replay",
                        "--model", "replay", "x"],
                       capture_output=True, text=True, env=env, cwd=work,
                       timeout=timeout, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        crashed = True
    elapsed = time.monotonic() - t0

    text, err = None, None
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
                    if not part.get("ok", True):
                        err = part.get("error")
        break
    shutil.rmtree(home, ignore_errors=True)
    return crashed, elapsed, text, err


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=os.path.join(ROOT, "build/bin/code888"))
    args = ap.parse_args()
    bin_path = os.path.abspath(args.bin)
    if not os.access(bin_path, os.X_OK):
        print("FAIL: unreadable binary not executable: %s" % bin_path)
        return 91

    base = tempfile.mkdtemp(prefix="urc-")
    fails = []

    def check(cond, label, detail=""):
        if cond:
            print("ok: unreadable %s" % label)
        else:
            fails.append(label)
            print("FAIL: unreadable %s%s" % (label, (" — " + str(detail)[:260]) if detail else ""))

    try:
        make_corpus(base)

        # ① 搜索不能让不可读条目打断整体
        crashed, secs, text, err = run_tool(bin_path, base, "Grep",
                                            {"pattern": "NEEDLE"})
        check(not crashed, "grep terminates with unreadable entries",
              "%.1fs" % secs)
        check(text is not None and "NEEDLE_VISIBLE" in (text or ""),
              "the readable match is still returned", f"text={text!r} err={err!r}")

        # ② 必须说明有东西没读到（不能默默少给）
        low = (text or "").lower()
        said = any(k in low for k in ("permission", "denied", "unreadable",
                                      "could not read", "skipped"))
        check(said,
              "says that some entries could not be read",
              repr(text)[:260])

        # ③ Glob 同样不能失败
        crashed, secs, text2, err2 = run_tool(bin_path, base, "Glob",
                                              {"pattern": "**/*.txt"})
        check(not crashed, "glob terminates with unreadable directories",
              "%.1fs" % secs)
        check(text2 is not None and "visible.txt" in (text2 or ""),
              "glob still lists what it can reach",
              f"text={text2!r} err={err2!r}")
    finally:
        cleanup_perms(base)
        shutil.rmtree(base, ignore_errors=True)

    if fails:
        print("\nFAILED: unreadable-entries — %s" % ", ".join(fails))
        return 2
    print("\nPASS: unreadable-entries (a locked file or dir does not break search)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
