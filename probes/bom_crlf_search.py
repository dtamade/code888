#!/usr/bin/env python3
"""行尾与 BOM 对搜索的影响（R137）。

## 为什么测这个

同一份代码在不同系统/编辑器下会变成 CRLF、带 UTF-8 BOM、或末行没有换行。
这些变形常让行号错位、让末行被漏掉、让输出里混进 \\r。

具体要防的四种静默错误：
1. **UTF-8 BOM**（EF BB BF）——第 1 行开头多 3 字节，不影响命中但要确认；
2. **CRLF**——行号必须按逻辑行计，输出里不能带裸 `\\r`；
3. **混合行尾**（同一文件 CRLF/LF 并存）——行号仍要正确；
4. **末行无换行**——最后一行必须被搜索（常见实现把 `while I <= Length` 写错
   就丢掉末行）。

用法：python3 probes/bom_crlf_search.py [--bin build/bin/code888]
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def make_corpus(base):
    src = os.path.join(base, "src")
    os.makedirs(src)
    # 第 2 行含目标，前面放一行普通内容，便于校验行号
    with open(os.path.join(src, "bom.txt"), "wb") as f:
        f.write(b"\xef\xbb\xbf" + b"first line\nHIT_BOM here\nthird line\n")
    with open(os.path.join(src, "crlf.txt"), "wb") as f:
        f.write(b"alpha\r\nHIT_CRLF here\r\nomega\r\n")
    with open(os.path.join(src, "mixed.txt"), "wb") as f:
        f.write(b"one\r\nHIT_MIXED here\ntwo\r\n")
    # 末行无换行，且命中在最后一行
    with open(os.path.join(src, "noeol.txt"), "wb") as f:
        f.write(b"padding line\nHIT_LAST no newline at end")
    # 旧 Mac 风格：只有 CR，没有 LF
    with open(os.path.join(src, "cronly.txt"), "wb") as f:
        f.write(b"line one\rHIT_CRONLY here\rline three\r")
    return src


def run(bin_path, work, tool, tool_input, timeout=180):
    home = tempfile.mkdtemp(prefix="bom-")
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
    subprocess.run([bin_path, "--tools", "--profile", "full-access",
                    "analyze", "--local", "--provider", "replay",
                    "--model", "replay", "x"],
                   capture_output=True, text=True, env=env, cwd=work,
                   timeout=timeout, stdin=subprocess.DEVNULL)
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
    return text


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=os.path.join(ROOT, "build/bin/code888"))
    args = ap.parse_args()
    bin_path = os.path.abspath(args.bin)
    if not os.access(bin_path, os.X_OK):
        print("FAIL: bom binary not executable: %s" % bin_path)
        return 91

    base = tempfile.mkdtemp(prefix="bomc-")
    fails = []

    def check(cond, label, detail=""):
        if cond:
            print("ok: bom %s" % label)
        else:
            fails.append(label)
            print("FAIL: bom %s%s" % (label, (" — " + str(detail)[:300]) if detail else ""))

    try:
        make_corpus(base)

        # ① BOM：命中 + 行号对（BOM 在第 1 行，所以命中应在第 2 行）
        t = run(bin_path, base, "Grep", {"pattern": "HIT_BOM"})
        check(t is not None and "bom.txt:2:" in (t or ""),
              "UTF-8 BOM file: hit reported on line 2 (BOM not counted as a line)",
              repr(t)[:250])

        # ② CRLF：命中 + 行号对 + 输出不带裸 CR
        t = run(bin_path, base, "Grep", {"pattern": "HIT_CRLF"})
        ok_line = t is not None and "crlf.txt:2:" in (t or "")
        no_cr = "\r" not in (t or "")
        check(ok_line, "CRLF file: hit on line 2", repr(t)[:250])
        check(no_cr, "CRLF file: the returned line has no stray carriage return",
              repr(t)[:250])

        # ③ 混合行尾：行号仍正确
        t = run(bin_path, base, "Grep", {"pattern": "HIT_MIXED"})
        check(t is not None and "mixed.txt:2:" in (t or ""),
              "mixed CRLF/LF file: hit on line 2", repr(t)[:250])

        # ④ 末行无换行：最后一行必须被搜索
        t = run(bin_path, base, "Grep", {"pattern": "HIT_LAST"})
        check(t is not None and "noeol.txt:2:" in (t or ""),
              "last line without trailing newline is searched", repr(t)[:250])

        # ⑤ 旧 Mac CR-only：行号必须按逻辑行，输出不能带裸 CR
        t = run(bin_path, base, "Grep", {"pattern": "HIT_CRONLY"})
        check(t is not None and "cronly.txt:2:" in (t or ""),
              "CR-only (old Mac) file: hit on line 2", repr(t)[:250])
        check("\r" not in (t or ""),
              "CR-only file: no stray carriage return in the returned line",
              repr(t)[:250])
    finally:
        shutil.rmtree(base, ignore_errors=True)

    if fails:
        print("\nFAILED: bom-crlf — %s" % ", ".join(fails))
        return 2
    print("\nPASS: bom-crlf (BOM / CRLF / mixed / no trailing newline)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
