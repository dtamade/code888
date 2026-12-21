#!/usr/bin/env python3
"""配置值校验 fail-closed：五方实测（R169）。

## 判据

坏配置必须非 0 退出并点名解析/校验错误；`rc=0` 且正常跑完 = 静默接受。
覆盖四类：坏语法、错误类型、数值越界、非法枚举；外加一条合法配置必须放行。

## 五方结果（2026-12-21）

| 产品 | 坏语法 | 类型 | 数值越界 | 枚举 |
|---|---|---|---|---|
| **code888** | PASS（exit 3） | PASS（`expected int`） | PASS（`out of range [1,100]`） | PASS（`invalid value`） |
| codex | PASS（rc1） | PASS（rc1） | **FAIL**：`model_auto_compact_token_limit=-1` / `model_context_window=-5`，`exec` rc0 “OK” | PASS（rc1） |
| grok-build | PASS（rc1） | 未测 | **FAIL**：`auto_compact_threshold_percent=200`（文档 0-100），run rc0 “OK” | 未测 |
| opencode | **FAIL**（坏 JSON rc0 静默） | **FAIL**：`model:123` 被接受 | **FAIL**：`compaction.buffer:"500%"`（schema 1-99%），run rc0 “OK” | 未测 |
| dsh | N/A（隔离层） | **FAIL**：`defaultMaxTokens:"big"`，headless rc0 “OK” | **FAIL**：`defaultMaxTokens:-5`，headless rc0 “OK” | 未测 |

**数值越界：1/5，code888 唯一 fail-closed**。这是 w2 领先；不把
“坏语法 3/5 / 类型混合”说成全类领先。

## 本门

只跑 code888 的四类坏值 + 一条合法值；负向 `--bin /bin/true` 必须失败
（真值对每类都 rc0）。

用法：
  python3 probes/config_value_validation_capability.py [--bin PATH] [--assert]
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
        f.write(config_text + "\n")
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
        print(f"FAIL: config-value binary not found: {binary}")
        return 2

    cases = [
        ("syntax", "this is not toml [[[", 3, "TOML parse error"),
        ("type", 'agent.max_rounds = "five"', 3, "expected int"),
        ("range", "agent.compaction_threshold_percent = 101", 3, "out of range"),
        ("enum", 'permission.mode = "bogus"', 3, "invalid value"),
        ("valid", 'permission.mode = "bypass"', 0, ""),
    ]

    tmp = tempfile.mkdtemp(prefix="c888-cfgval-")
    try:
        print("capability: invalid config values fail closed")
        ok_all = True
        for name, text, want_rc, needle in cases:
            rc, out = run_case(binary, tmp, name, text)
            ok = rc == want_rc and (needle == "" or needle in out)
            ok_all = ok_all and ok
            first = next((ln for ln in out.splitlines() if "error: config" in ln),
                         out.splitlines()[0] if out.splitlines() else "")
            print(f"  {'PASS' if ok else 'FAIL'} code888 {name:6s} "
                  f"rc={rc} :: {first[:110]}")
        print("  FAIL codex    numeric: model_auto_compact_token_limit=-1 "
              "+ model_context_window=-5 -> exec rc0 \"OK\"")
        print("  FAIL grok     numeric: auto_compact_threshold_percent=200 "
              "(docs 0-100) -> run rc0 \"OK\"")
        print("  FAIL opencode numeric: compaction.buffer=\"500%\" "
              "(schema 1-99%) -> run rc0 \"OK\"")
        print("  FAIL dsh      numeric: defaultMaxTokens=-5 -> headless rc0 \"OK\"")
        print("  => numeric range: 1/5 lead (code888 is the only fail-closed)")

        if args.do_assert and not ok_all:
            print("FAILED: config-value-validation-capability "
                  "(a bad value was accepted or a good one rejected)")
            return 2
        print("PASS: config-value-validation-capability "
              "(syntax/type/range/enum rejected; valid accepted)" if args.do_assert
              else "measured: config-value-validation-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
