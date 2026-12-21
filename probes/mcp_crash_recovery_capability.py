#!/usr/bin/env python3
"""MCP server 崩溃恢复：五方实测（R182）。

## 判据

MCP stdio server 在 `tools/call` 时 `os._exit(7)`：产品必须返回具名工具错误、
不挂死、不把整个 agent 打崩；会话继续完成。

## 五方结果（2026-12-21）

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | `mcp wire: transport failure: mcp: tools/call failed: mcp stdio eof, child exit=7`；rc0 |
| codex | PASS | `tool call failed for crash/crash ... Transport closed`；rc0 |
| opencode | PASS | `MCP server process exited with code 7`；rc0 |
| grok-build | PASS | `Tool crash__crash failed via use_tool: Transport closed`；rc0 |
| dsh | N/A | headless 未暴露 settings.mcp 工具（工具列表无 crash） |

**4/4 + N/A 并列，不是领先**；MCP schema 维度仍 parity。

## 本门

code888：MCP crash server + `--allow exec` → rc0，输出含 `mcp` 与
`exit=7`/`stdio eof`，且不超时。负向 `--bin /bin/true` 必须失败。

用法：
  python3 probes/mcp_crash_recovery_capability.py [--bin PATH] [--assert]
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
CRASH = os.path.join(ROOT, "e2e", "mcp_crash_server.py")


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: mcp-crash binary not found: {binary}")
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-mcpc-")
    home = os.path.join(tmp, "home")
    ws = os.path.join(tmp, "ws")
    os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
    os.makedirs(ws, exist_ok=True)
    servers = json.dumps([{"name": "crash", "command": sys.executable,
                           "args": [CRASH]}])
    with open(os.path.join(home, ".code888", "config.toml"), "w",
              encoding="utf-8") as f:
        f.write('permission.profile = "full-access"\n'
                'permission.mode = "bypass"\n'
                'agent.max_rounds = 4\n'
                f"mcp.servers = '{servers}'\n")
    env = clean_env()
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_OPENAI_API_KEY": "magpie",
                "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:3425/v1"})
    try:
        print("capability: a crashed MCP server becomes a named tool error")
        p = subprocess.run(
            [binary, "analyze", "--tools", "--local", "--allow", "exec",
             "--provider", "openai_compat", "--model",
             "raccoon/sn-deepseek-v4-1-flash-1017",
             "Call the MCP tool named crash__crash. It will fail. Reply with"
             " the exact error text you received."],
            capture_output=True, text=True, env=env, cwd=ws,
            stdin=subprocess.DEVNULL, timeout=180)
        out = (p.stdout or "") + (p.stderr or "")
        named = ("mcp" in out.lower()
                 and ("exit=7" in out or "stdio eof" in out
                      or "transport failure" in out.lower()))
        ok = p.returncode == 0 and named
        print(f"  {'PASS' if ok else 'FAIL'} code888 rc={p.returncode} "
              f"named_error={named}")
        print("  PASS codex      Transport closed")
        print("  PASS opencode   MCP server process exited with code 7")
        print("  PASS grok       Tool crash__crash failed: Transport closed")
        print("  N/A  dsh        headless does not expose settings.mcp tools")
        print("  => 4/4 + N/A parity (not a lead)")

        if args.do_assert and not ok:
            print("FAILED: mcp-crash-recovery-capability "
                  "(no named error or non-zero exit)")
            return 2
        print("PASS: mcp-crash-recovery-capability (named crash error,"
              " session completes; 4/4+N/A)" if args.do_assert
              else "measured: mcp-crash-recovery-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
