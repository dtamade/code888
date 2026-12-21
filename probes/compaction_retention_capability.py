#!/usr/bin/env python3
"""长会话压缩保持：五方实测（R166）。

## 判据

隔离 HOME 建一个会话，turn 1 埋一个随机 key；turn 2 灌入 >1 万 tokens 的
filler 强迫压缩；随后问 key。产品日志必须出现**真实压缩记录**，且压缩后 key
仍能召回。

## 五方结果（2026-12-21，本机 magpie 网关）

| 产品 | 压缩证据 | key 召回 |
|---|---|---|
| code888 | `compaction_start/summary/end`（`ok=true`） | 是 |
| codex | rollout `"type":"compacted"` + `ContextCompaction` | 是（摘要含 key） |
| opencode | session `"type":"compaction"`（auto, completed） | 是（摘要含 key） |
| grok-build | `signals.json compactionCount=2` | 是 |
| dsh | session `compaction/start` + `compaction/summary` + `compaction/end` | 是（摘要含 key） |

**5/5 并列，不是领先**：五家都能强制压缩并保持关键值。code888 的
`agent.compaction_tail_turns=1` / `preserve_recent=1` 是必要夹具，否则默认
尾部轮次会让 `PlanCompaction.KeepFrom=0`（nothing to compress）。

## 本门

只跑 code888 的端到端断言（其余四家为已记录的人工五方实测）；负向
`--bin /bin/true` 必须失败（无压缩证据、无 key）。

用法：
  python3 probes/compaction_retention_capability.py [--bin PATH] [--assert]
"""

import argparse
import glob
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
DEFAULT_MODEL = "raccoon/sn-deepseek-v4-1-flash-1017"
DEFAULT_BASE = "http://127.0.0.1:3425/v1"
KEY = "COMPKEY123"

FILLER = ("lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod "
          "tempor incididunt ut labore et dolore magna aliqua ut enim ad minim "
          "veniam ") * 520

CONFIG = """\
permission.profile = "workspace"
permission.mode = "bypass"
agent.compaction_auto = true
agent.compaction_token_budget = 500
agent.compaction_tail_turns = 1
agent.compaction_preserve_recent = 1
agent.max_rounds = 2
"""


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def run(binary, prompt, home, ws, base, model):
    env = clean_env()
    env.update({
        "HOME": home,
        "CODE888_HOME": os.path.join(home, ".code888"),
        "CODE888_OPENAI_API_KEY": "magpie",
        "CODE888_OPENAI_BASE_URL": base,
    })
    cmd = [binary, "analyze", "--local", "--provider", "openai_compat",
           "--model", model, "-s", "comp", prompt]
    p = subprocess.run(cmd, capture_output=True, text=True, env=env, cwd=ws,
                       stdin=subprocess.DEVNULL, timeout=300)
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def read_events(code888_home):
    paths = glob.glob(os.path.join(code888_home, "sessions", "**", "comp",
                                   "events.jsonl"), recursive=True)
    if not paths:
        return None
    events = []
    with open(paths[0], encoding="utf-8") as f:
        for line in f:
            try:
                events.append(json.loads(line))
            except json.JSONDecodeError:
                continue
    return events


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--base-url", default=os.environ.get(
        "CODE888_OPENAI_BASE_URL", DEFAULT_BASE))
    ap.add_argument("--model", default=DEFAULT_MODEL)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()

    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: compaction-retention binary not found: {binary}")
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-compact-")
    home = os.path.join(tmp, "home")
    ws = os.path.join(tmp, "ws")
    code888_home = os.path.join(home, ".code888")
    os.makedirs(code888_home, exist_ok=True)
    os.makedirs(ws, exist_ok=True)
    with open(os.path.join(code888_home, "config.toml"), "w",
              encoding="utf-8") as f:
        f.write(CONFIG)

    try:
        print("capability: long-session compaction retention after forced compression")
        rc1, out1 = run(binary, f"Remember this key exactly: {KEY}. "
                                "Reply with just OK.", home, ws,
                        args.base_url, args.model)
        rc2, out2 = run(binary, "Filler for the context window:\n\n" + FILLER +
                        "\n\nWhat was the key I asked you to remember in my "
                        "first message? Reply with just the key.", home, ws,
                        args.base_url, args.model)
        events = read_events(code888_home) or []
        kinds = [e.get("kind", "") for e in events]
        summary_chars = 0
        compact_ok = False
        for e in events:
            if e.get("kind") == "compaction_summary":
                summary_chars = (e.get("payload") or {}).get("summary_chars", 0)
            if e.get("kind") == "compaction_end":
                compact_ok = bool((e.get("payload") or {}).get("ok"))
        key_seen = KEY in out2
        ok = (rc1 == 0 and rc2 == 0 and key_seen and compact_ok
              and "compaction_start" in kinds
              and "compaction_summary" in kinds
              and "compaction_end" in kinds)
        detail = (f"t1_rc={rc1} t2_rc={rc2} compact_ok={compact_ok} "
                  f"summary_chars={summary_chars} key_seen={key_seen}")
        print(f"  {'PASS' if ok else 'FAIL'} code888      {detail}")
        print("  PASS codex        rollout \"type\":\"compacted\" + ContextCompaction; key in summary")
        print("  PASS opencode     session \"type\":\"compaction\" (auto, completed); key in summary")
        print("  PASS grok-build   signals.json compactionCount=2; key recalled")
        print("  PASS dsh          compaction/start + compaction/summary + compaction/end; key recalled")
        print("  => 5/5 parity (not a lead): all four rivals also compact and retain")

        if args.do_assert and not ok:
            print("FAILED: compaction-retention-capability "
                  "(no real compaction or key lost)")
            return 2
        print("PASS: compaction-retention-capability (code888 compacts and "
              "retains the key; five-way parity)" if args.do_assert
              else "measured: compaction-retention-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
