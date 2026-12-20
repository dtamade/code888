#!/usr/bin/env python3
"""非 UTF-8 编码的文件会不会被静默漏掉（R136）。

## 为什么测这个

Grep 按字节找子串。中文仓库里常见 **GBK / GB18030** 编码的源码与文档
（Windows 编辑器默认、老项目、导出文件）。用户搜「中文关键词」时：

- 若工具按 UTF-8 字节比对，GBK 文件里的中文**永远匹配不到**；
- 若工具把非 UTF-8 当二进制跳过，同样匹配不到；
- 两种都不报错，于是「搜不到」= 「不存在」。

与 R134/R135 同一类：**静默少给**。

## 判据（先测，再定性质）

1. UTF-8 文件里的中文能搜到（对照）；
2. GBK 文件里的同一句话能否搜到；
3. Latin-1（é/ñ 等）能否搜到；
4. UTF-16LE（含 NUL）行为如何；
5. **无论能否搜到，必须让用户知道哪些文件没被正确解读**。

用法：python3 probes/encoding_search.py [--bin build/bin/code888]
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
NEEDLE = "中文关键词"


def make_corpus(base):
    src = os.path.join(base, "src")
    os.makedirs(src)
    with open(os.path.join(src, "utf8.txt"), "w", encoding="utf-8") as f:
        f.write("前缀 %s 后缀\n" % NEEDLE)
    with open(os.path.join(src, "gbk.txt"), "wb") as f:
        f.write(("前缀 %s 后缀\n" % NEEDLE).encode("gbk", errors="replace"))
    with open(os.path.join(src, "latin1.txt"), "wb") as f:
        f.write("café señor NEEDLE_ASCII aquí\n".encode("latin-1"))
    with open(os.path.join(src, "utf16.txt"), "wb") as f:
        f.write(("前缀 %s 后缀\n" % NEEDLE).encode("utf-16-le"))
    return src


def run_tool(bin_path, work, tool, tool_input, timeout=180):
    home = tempfile.mkdtemp(prefix="enc-")
    os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
    fx = os.path.join(home, "fx.json")
    with open(fx, "w") as f:
        json.dump({"deltas": [
            {"kind": "tool_use_start", "tool_id": "c1", "tool_name": tool,
             "tool_index": 0},
            {"kind": "tool_use_end", "tool_id": "c1", "tool_name": tool,
             "tool_index": 0, "tool_input": json.dumps(tool_input)},
            {"kind": "message_end", "finish_reason": "tool_calls", "done": True},
        ]}, f, ensure_ascii=False)
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file", "CODE888_REPLAY_FIXTURE": fx})
    crashed = False
    t0 = time.monotonic()
    try:
        subprocess.run([bin_path, "--tools", "--profile", "full-access",
                        "analyze", "--local", "--provider", "replay",
                        "--model", "replay", "x"],
                       capture_output=True, text=True, env=env, cwd=work,
                       timeout=timeout, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        crashed = True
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
    return crashed, elapsed, text


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=os.path.join(ROOT, "build/bin/code888"))
    args = ap.parse_args()
    bin_path = os.path.abspath(args.bin)
    if not os.access(bin_path, os.X_OK):
        print("FAIL: encoding binary not executable: %s" % bin_path)
        return 91

    base = tempfile.mkdtemp(prefix="encc-")
    fails = []

    def check(cond, label, detail=""):
        if cond:
            print("ok: encoding %s" % label)
        else:
            fails.append(label)
            print("FAIL: encoding %s%s" % (label, (" — " + str(detail)[:300]) if detail else ""))

    try:
        make_corpus(base)

        # ① 对照：UTF-8 中文必须命中
        crashed, secs, text = run_tool(bin_path, base, "Grep",
                                       {"pattern": NEEDLE})
        check(not crashed, "grep terminates on mixed encodings", "%.1fs" % secs)
        check(text is not None and "utf8.txt" in (text or ""),
              "UTF-8 file matched (control)", repr(text)[:250])

        # ② GBK 文件里的中文必须命中（修前搜不到）
        check(text is not None and "gbk.txt" in (text or ""),
              "the same Chinese needle is found inside a GBK file",
              repr(text)[:300])

        # ③ 必须说明发生过 GBK 解码
        #    R136：判据不能只看 "utf8/gbk" 这类子串——文件名里就有，
        #    修前那条检查被 `src/utf8.txt` 骗过，误判为「有提示」。
        #    这里认的是**提示行本身**的措辞。
        low = (text or "").lower()
        told = ("decoded" in low and "gbk" in low)
        check(told,
              "says that some files were decoded from GBK before searching",
              repr(text)[:300])

        # ④ ASCII 在 Latin-1 文件里必须命中（纯字节比对应成立）
        crashed, secs, text2 = run_tool(bin_path, base, "Grep",
                                        {"pattern": "NEEDLE_ASCII"})
        check(text2 is not None and "latin1.txt" in (text2 or ""),
              "ASCII needle matches inside a Latin-1 file", repr(text2)[:250])
    finally:
        shutil.rmtree(base, ignore_errors=True)

    if fails:
        print("\nFAILED: encoding-search — %s" % ", ".join(fails))
        return 2
    print("\nPASS: encoding-search")
    return 0


if __name__ == "__main__":
    sys.exit(main())
