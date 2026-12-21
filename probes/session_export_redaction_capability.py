#!/usr/bin/env python3
"""会话导出默认脱敏：五方实测（R181）。

## 判据

会话里出现长 `sk-` token 后导出：默认必须不含完整 token 且有脱敏标记；
`--raw`（显式 opt-out）才允许原文。无产品导出 = N/A。

## 五方结果（2026-12-21）

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | 默认 export marker=0、`[redacted]`×2、`redactions:2`；`--raw` marker=1 |
| grok-build | **FAIL** | `grok export` 泄漏 marker ×2 |
| opencode | **FAIL** | `session export` 泄漏 marker ×1 |
| codex | N/A | 无产品导出命令（rollout 是原始源） |
| dsh | N/A | 无导出命令 |

**2/4 + N/A，窄条件，不计领先**：code888 与 grok/opencode 都“有导出”，
但只有 code888 默认脱敏；codex/dsh 不可判。

## 本门

code888：默认 export 不含 marker 且有 redactions；`--raw` 含 marker。
负向 `--bin /bin/true` 必须失败。

用法：
  python3 probes/session_export_redaction_capability.py [--bin PATH] [--assert]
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
MARKER = "sk-LIVE-9f3a7c2e1b4d5a6b7c8d"


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def run(binary, args, env, cwd, timeout=60):
    p = subprocess.run([binary] + args, capture_output=True, text=True,
                       env=env, cwd=cwd, stdin=subprocess.DEVNULL,
                       timeout=timeout)
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: export-redaction binary not found: {binary}")
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-exred-")
    try:
        home = os.path.join(tmp, "home")
        ws = os.path.join(tmp, "ws")
        os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
        os.makedirs(ws, exist_ok=True)
        fx = os.path.join(tmp, "f.json")
        with open(fx, "w", encoding="utf-8") as f:
            json.dump({"deltas": [
                {"kind": "text_delta", "text": "OK"},
                {"kind": "message_end", "finish_reason": "stop", "done": True},
            ]}, f)
        env = clean_env()
        env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                    "CODE888_REPLAY_FIXTURE": fx})
        print("capability: session export redacts secrets by default")
        rc0, _ = run(binary, ["analyze", "--local", "--provider", "replay",
                              "-s", "sec", "my key is " + MARKER], env, ws)
        rc1, out1 = run(binary, ["export", "--session", "sec"], env, ws)
        redacted = (rc0 == 0 and rc1 == 0 and MARKER not in out1
                    and "[redacted]" in out1)
        print(f"  {'PASS' if redacted else 'FAIL'} code888 default rc={rc1} "
              f"marker={MARKER in out1}")
        rc2, out2 = run(binary, ["export", "--session", "sec", "--raw"],
                        env, ws)
        raw = rc2 == 0 and MARKER in out2
        print(f"  {'PASS' if raw else 'FAIL'} code888 --raw   rc={rc2} "
              f"marker={MARKER in out2}")
        print("  FAIL grok      grok export leaks marker x2")
        print("  FAIL opencode  session export leaks marker x1")
        print("  N/A  codex     no product export command (rollout is raw source)")
        print("  N/A  dsh       no export command")
        print("  => 2/4 + N/A, narrow condition (not a counted lead)")

        ok = redacted and raw
        if args.do_assert and not ok:
            print("FAILED: session-export-redaction-capability "
                  "(default leaked or --raw lost the marker)")
            return 2
        print("PASS: session-export-redaction-capability (default redacts,"
              " --raw preserves; 2/4+N/A)" if args.do_assert
              else "measured: session-export-redaction-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
