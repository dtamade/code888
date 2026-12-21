#!/usr/bin/env python3
"""重复配置键：五方实测（R178）。

## 判据

同一配置键出现两次：必须非 0 退出并点名 duplicate/parse；`rc=0` 且静默
last-wins = FAIL。

## 五方结果（2026-12-21）

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | TOML duplicate → exit 3，`duplicate key` |
| codex | PASS | doctor rc1，config could not be loaded |
| grok-build | PASS | rc1，`TOML parse error ... duplicate key` |
| opencode | **FAIL** | JSON `"model"` 重复 → rc0，静默 last-wins（`bad/x`） |
| dsh | **FAIL** | YAML `defaultMaxTokens` 重复 → headless rc0 “OK” |

**3/5，不是领先**；配置损坏维度仍 partial，能力计数仍 8。

## 本门

只跑 code888：duplicate → exit 3 + `duplicate key`；合法 → rc0。
负向 `--bin /bin/true` 必须失败。

用法：
  python3 probes/config_duplicate_key_capability.py [--bin PATH] [--assert]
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


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def run_case(binary, tmp, name, config_text):
    home = os.path.join(tmp, name, "home")
    ws = os.path.join(tmp, name, "ws")
    os.makedirs(os.path.join(home, ".code888"), exist_ok=True)
    os.makedirs(ws, exist_ok=True)
    with open(os.path.join(home, ".code888", "config.toml"), "w",
              encoding="utf-8") as f:
        f.write(config_text)
    fx = os.path.join(tmp, name, "fixture.json")
    with open(fx, "w", encoding="utf-8") as f:
        json.dump({"deltas": [
            {"kind": "text_delta", "text": "OK"},
            {"kind": "message_end", "finish_reason": "stop", "done": True},
        ]}, f)
    env = clean_env()
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_REPLAY_FIXTURE": fx})
    p = subprocess.run([binary, "analyze", "--local", "--provider", "replay",
                        "-s", "x", "hi"], capture_output=True, text=True,
                       env=env, cwd=ws, stdin=subprocess.DEVNULL, timeout=60)
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: duplicate-key binary not found: {binary}")
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-dup-")
    try:
        print("capability: duplicate config keys are rejected")
        rc1, out1 = run_case(binary, tmp, "dup",
                             "agent.max_rounds = 1\nagent.max_rounds = 2\n")
        dup_ok = rc1 == 3 and "duplicate key" in out1
        print(f"  {'PASS' if dup_ok else 'FAIL'} code888 duplicate rc={rc1} :: "
              f"{out1.strip().splitlines()[0][:110] if out1.strip() else ''}")
        rc2, _ = run_case(binary, tmp, "valid", "agent.max_rounds = 1\n")
        valid_ok = rc2 == 0
        print(f"  {'PASS' if valid_ok else 'FAIL'} code888 valid     rc={rc2}")
        print("  PASS codex     duplicate TOML -> config could not be loaded")
        print("  PASS grok      duplicate TOML -> rc1 TOML parse error")
        print("  FAIL opencode  duplicate JSON -> rc0, last-wins (bad/x)")
        print("  FAIL dsh       duplicate YAML -> headless rc0 OK")
        print("  => 3/5 parity (not a lead)")

        ok = dup_ok and valid_ok
        if args.do_assert and not ok:
            print("FAILED: config-duplicate-key-capability "
                  "(duplicate accepted or valid rejected)")
            return 2
        print("PASS: config-duplicate-key-capability (duplicate rejected,"
              " valid accepted; 3/5 parity)" if args.do_assert
              else "measured: config-duplicate-key-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
