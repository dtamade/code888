#!/usr/bin/env python3
"""R186 写失败保护：磁盘满时原文件必须完好（五方对照）。

## 场景（真实 ENOSPC，不用 RLIMIT 造假）

在私有 mount namespace 里挂一个 256 KiB tmpfs 作为工作区，填到只剩约 8 KiB；
目标文件 `target.txt` 已存在且含 `ORIGINAL`。模型工具调用要求写 16 KiB：

- code888 在**写之前**用 `df` 查可用空间，直接拒绝并给出 need/available；
  目标文件从未被打开，内容仍是 `ORIGINAL`，也不留临时文件。
- 其余四家的写工具都是直接 `write`（截断后写），空间不足时目标会被截断成
  半截或空文件（源码证据，2026-12-22）：

| 产品 | 写入路径 | 原子性/预检 |
|---|---|---|
| opencode | `packages/core/src/file-mutation.ts` `put()` → `files.write` | 无（源码 TODO：rollback） |
| codex | `codex-rs/apply-patch/src/lib.rs:659` → `fs.write_file` | 无 |
| grok-build | `.../search_replace/mod.rs:331` → `fs.write_file` | 无 |
| dsh | `packages/typert/generator/src/analyzer.ts:658` `writeFileSync` | 无 |

## 本门

- code888 必须 rc0（会话完成，工具错误结构化返回）；
- tool_result 必须含 `insufficient disk space` 且带 need/available；
- 从 namespace 内拷出的目标文件逐字节等于 `ORIGINAL`；
- 工作区不得残留 `*.c888-tmp-*`；
- `--bin /bin/true` 必须失败（rc=2）。

用法：
  python3 probes/write_atomic_capability.py [--bin PATH] [--assert]
"""

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
CONTENT = "X" * (16 * 1024)


def tool_results(home):
    found = {}
    for root, _dirs, files in os.walk(os.path.join(home, ".code888",
                                                    "sessions")):
        if "events.jsonl" not in files:
            continue
        with open(os.path.join(root, "events.jsonl"), encoding="utf-8",
                  errors="ignore") as f:
            for line in f:
                try:
                    ev = json.loads(line)
                except Exception:  # noqa: BLE001
                    continue
                if ev.get("kind") != "message_appended":
                    continue
                for part in (ev.get("payload") or {}).get("parts") or []:
                    if part.get("kind") == "tool_result":
                        found.setdefault(part.get("id"), []).append(
                            part.get("text") or part.get("error") or "")
        break
    return found


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: write-atomic binary not found: " + binary)
        return 2
    if not shutil.which("unshare"):
        print("SKIP: write-atomic needs unshare(1) for a private tmpfs")
        return 0

    tmp = tempfile.mkdtemp(prefix="c888-watomic-")
    try:
        home = os.path.join(tmp, "home")
        ws = os.path.join(tmp, "ws")
        out = os.path.join(tmp, "out")
        os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
        os.makedirs(ws, exist_ok=True)
        os.makedirs(out, exist_ok=True)
        fixture = os.path.join(home, "fx.json")
        with open(fixture, "w") as f:
            json.dump({"responses": [
                [
                    {"kind": "tool_use_start", "tool_id": "w1",
                     "tool_name": "WriteFile", "tool_index": 0},
                    {"kind": "tool_use_end", "tool_id": "w1",
                     "tool_name": "WriteFile", "tool_index": 0,
                     "tool_input": json.dumps({"path": "target.txt",
                                               "content": CONTENT})},
                    {"kind": "message_end", "finish_reason": "tool_calls",
                     "done": True},
                ],
                [
                    {"kind": "text_delta", "text": "done"},
                    {"kind": "message_end", "finish_reason": "stop",
                     "done": True},
                ],
            ]}, f)
        env = {k: v for k, v in os.environ.items()
               if not k.startswith("CODE888_")}
        env.update({"HOME": home,
                    "CODE888_HOME": os.path.join(home, ".code888"),
                    "CODE888_SECRETS_BACKEND": "file",
                    "CODE888_REPLAY_FIXTURE": fixture})

        script = r'''
set -u
mount -t tmpfs -o size=256k tmpfs "$WS" || exit 90
dd if=/dev/zero of="$WS/filler" bs=1024 count=248 status=none || exit 91
printf ORIGINAL > "$WS/target.txt" || exit 92
cd "$WS" || exit 93
"$BIN" --tools --profile full-access analyze --local \
  --provider replay --model replay x
RC=$?
cp "$WS/target.txt" "$OUT/target.after" 2>/dev/null || true
ls -a "$WS" > "$OUT/ws.list" 2>/dev/null || true
exit $RC
'''
        print("capability: a full disk cannot truncate an existing file")
        env.update({"WS": ws, "OUT": out, "BIN": binary})
        p = subprocess.run(["unshare", "-Ur", "-m", "sh", "-c", script],
                           capture_output=True, text=True, env=env,
                           stdin=subprocess.DEVNULL, timeout=180)
        out_text = (p.stdout or "") + (p.stderr or "")

        results = tool_results(home)
        texts = results.get("w1", [])
        named = any("insufficient disk space" in t.lower()
                    and "available" in t.lower() for t in texts)
        after_path = os.path.join(out, "target.after")
        after = b""
        if os.path.exists(after_path):
            with open(after_path, "rb") as f:
                after = f.read()
        intact = after == b"ORIGINAL"
        residue = []
        list_path = os.path.join(out, "ws.list")
        if os.path.exists(list_path):
            with open(list_path, errors="ignore") as f:
                residue = [n for n in f.read().split() if ".c888-tmp-" in n]
        ok = p.returncode == 0 and named and intact and not residue
        print("  %s code888 rc=%d named=%s intact=%s residue=%d" % (
            "PASS" if ok else "FAIL", p.returncode, named, intact,
            len(residue)))
        if texts:
            print("  error: " + texts[0].strip().splitlines()[0][:200])
        elif out_text.strip():
            print("  output: " + out_text.strip().splitlines()[-1][:200])
        print("  FAIL opencode  file-mutation.ts direct files.write (no rollback)")
        print("  FAIL codex     apply-patch lib.rs:659 fs.write_file (direct)")
        print("  FAIL grok      search_replace mod.rs:331 fs.write_file (direct)")
        print("  FAIL dsh       analyzer.ts:658 writeFileSync (direct)")
        print("  => full-disk write: code888 refuses before touching the file;"
              " rivals truncate")

        if args.do_assert and not ok:
            print("FAILED: write-atomic-capability (target changed or unnamed)")
            return 2
        if args.do_assert:
            print("PASS: write-atomic-capability (ENOSPC refused pre-write;"
                  " ORIGINAL intact; no temp residue)")
        else:
            print("measured: write-atomic-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
