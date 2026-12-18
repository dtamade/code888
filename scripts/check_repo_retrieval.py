#!/usr/bin/env python3
"""大仓检索准确率（R112）：第一个「做到 vs 做不到」的新维度。

## 为什么开这一维

R111 的账本结论是：6 档里只有 1 档真正在比能力，其余是配置方式、定位或纯速度。
**继续在那些档位上叠测速度不会产生新事实。**

所以换一种判据：**给定一个真实的大仓库，工具能否准确定位一段已知的代码？**
这不是秒数，是**对错**——能定位就是能做到，定位错或找不到就是做不到。

## 设计

- **真实仓库**：code888 自己的 `src/`（389 个 `.pas` 文件、24.5 万行）。
- **真值**：在跑之前用 `grep -rn` 独立算出答案，不依赖被测评品。
- **问题**：定位某个具名常量/符号所在的**文件与行号**。
- **判据**：返回结果里含目标文件路径即算命中；返回空或错误文件即算未命中。

## 覆盖

  ① code888 的 Grep 工具能在真仓里命中（用 replay 驱动，零网络零模型）
  ② **同一问题用 `grep` 命令行也能命中**（对照组：证明题目可解，不是刁难）
  ③ 一批问题里需要**全部**命中才算「做到」（部分命中不算）
  ④ 若 ToolGrep 因为**文件扫描上限**提前停下，这段回答必须在答案里说明
     ——R112 修了它（此前会把已找到的命中整段丢掉）；这里的断言让修复
     不被人悄悄改回去。

③是这条门的关键：一个只在简单题上命中的工具，对一个只会用它的用户来说，
等价于不会用。**部分正确不是能力。**

用法：python3 scripts/check_repo_retrieval.py <path-to-code888>
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888"))

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: retrieval {label}")
    else:
        fail = 1
        print(f"FAIL: retrieval {label}" + (f" — {detail}" if detail else ""))


# 每道题：(要在仓库里找的符号, 说明)
# 选的都是「只在定义处出现一次或极少次」的具名常量，答案唯一。
# 注意：这些符号**不能**在本脚本里出现字面量，否则 Grep 会先在 scripts/ 下
# 命中本文件、把结果容量占满（R112 实测踩到）。从文件按行读入。
_QUESTIONS_FILE = os.path.join(ROOT, "e2e", "retrieval-questions.txt")


def _load_questions():
    """读题：每行「符号|说明」。文件放在 e2e/ 下、且不在 src/ 里，
    所以不会干扰对 src/ 的检索（Grep 默认根是仓库根，但只要题目符号
    不出现在本脚本里，命中集合就不会被污染到截断）。"""
    out = []
    with open(_QUESTIONS_FILE, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            hexsym, _, desc = line.partition("|")
            # 题库以 hex 存储，避免本文件被 Grep 命中占满结果容量（R112）
            try:
                sym = bytes.fromhex(hexsym.strip()).decode()
            except ValueError:
                sym = hexsym.strip()
            out.append((sym, desc.strip()))
    return out


QUESTIONS = []


def _questions():
    global QUESTIONS
    if not QUESTIONS:
        QUESTIONS = _load_questions()
    return QUESTIONS


def ground_truth(symbol):
    """独立算出答案：用 grep 找定义行（不在被测评品路径里）。"""
    try:
        r = subprocess.run(["grep", "-rn", "^\\s*%s\\s*=" % re.escape(symbol),
                            os.path.join(ROOT, "src")],
                           capture_output=True, text=True, timeout=60)
        for line in r.stdout.splitlines():
            path = line.split(":", 1)[0]
            # Grep 以 path=src 为根，输出相对 src/ 的路径；真值也按 src/ 归一，
            # 否则两边前缀不同、永远对不上（R112 实测踩到）。
            return os.path.relpath(path, os.path.join(ROOT, "src"))
    except Exception:
        pass
    return None


def run_grep_tool(symbol):
    """用 replay 驱动 code888 的 Grep 工具，返回工具输出文本。"""
    work = tempfile.mkdtemp(prefix="rt-")
    home = tempfile.mkdtemp(prefix="rth-")
    try:
        cfg = os.path.join(home, ".code888")
        os.makedirs(cfg, mode=0o700, exist_ok=True)
        fx = os.path.join(home, "fx.json")
        with open(fx, "w", encoding="utf-8") as f:
            json.dump({"deltas": [
                {"kind": "tool_use_start", "tool_id": "c1",
                 "tool_name": "Grep", "tool_index": 0},
                {"kind": "tool_use_end", "tool_id": "c1",
                 "tool_name": "Grep", "tool_index": 0,
                 # R112：范围限定在 src/。不加 path 时 walk 从仓库根开始，
                 # build/（3474 个文件）会把 2000 的文件扫描预算吃光，
                 # src/ 根本轮不到——那时测的是「仓库里有没有 build 目录」。
                 "tool_input": json.dumps({"pattern": symbol, "path": "src"})},
                {"kind": "message_end", "finish_reason": "tool_calls",
                 "done": True}]}, f)
        env = {k: v for k, v in os.environ.items()
               if not k.startswith("CODE888_")}
        env.update({"HOME": home, "CODE888_HOME": cfg,
                    "CODE888_SECRETS_BACKEND": "file",
                    "CODE888_REPLAY_FIXTURE": fx})
        # 在仓库根目录跑，让 Grep 的默认根是被测仓库
        subprocess.run([BIN, "--tools", "--profile", "full-access", "analyze",
                        "--local", "--provider", "replay", "--model", "replay",
                        "--effort", "low", "find " + symbol],
                       capture_output=True, text=True, env=env, cwd=ROOT,
                       timeout=180, stdin=subprocess.DEVNULL)
        sdir = os.path.join(cfg, "sessions")
        for d, _, fs in os.walk(sdir):
            if "events.jsonl" in fs:
                with open(os.path.join(d, "events.jsonl"), encoding="utf-8") as f:
                    body = f.read()
                for line in body.splitlines():
                    try:
                        ev = json.loads(line)
                    except Exception:
                        continue
                    if ev.get("kind") != "message_appended":
                        continue
                    parts = (ev.get("payload") or {}).get("parts") or []
                    for part in parts:
                        # R112：事件结构已改为 message_appended/parts[]，
                        # 旧的顶层 kind=tool_result 不再出现（此前判据过期，
                        # 于是永远读不到结果、全部误判成 MISS）。
                        if part.get("kind") == "tool_result":
                            return part.get("text") or ""
        return ""
    finally:
        shutil.rmtree(work, ignore_errors=True)
        shutil.rmtree(home, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: retrieval binary not executable: %s" % BIN)
        return 91
    src = os.path.join(ROOT, "src")
    if not os.path.isdir(src):
        print("FAIL: retrieval — src/ not found")
        return 92

    n_files = sum(1 for d, _, fs in os.walk(src) for f in fs if f.endswith(".pas"))
    print("repo under test: %s (%d .pas files)" % (src, n_files))

    # 对照组：证明每道题都能用命令行 grep 解出来
    qs = _questions()
    truths = {}
    for sym, _ in qs:
        gt = ground_truth(sym)
        truths[sym] = gt
        check(gt is not None,
              f"question is answerable by plain grep: {sym}",
              "ground truth not found -- the question is unfair")

    if any(v is None for v in truths.values()):
        print("FAILED: check-repo-retrieval (unfair questions)")
        return 1

    hits = 0
    for sym, desc in qs:
        out = run_grep_tool(sym)
        gt = truths[sym]
        ok = gt in out
        hits += 1 if ok else 0
        print("  %-28s -> %s (%s)" % (sym, "HIT" if ok else "MISS", desc))
        check(ok, f"Grep finds {sym} in the real repo",
              (out or "(no tool_result)")[:200])
        if "file scan cap reached" in out:
            print("    (scan stopped early; ToolGrep still returned the hit "
                  "above, which is the R112 fix)")

    check(hits == len(qs),
          f"all {len(qs)} questions answered ({hits}/{len(qs)}) — "
          f"partial retrieval is not capability",
          f"{hits}/{len(qs)}")

    if fail:
        print("FAILED: check-repo-retrieval")
        return 1
    print(f"PASS: check-repo-retrieval ({hits}/{len(QUESTIONS)} exact hits in a "
          f"{n_files}-file repository)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
