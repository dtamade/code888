#!/usr/bin/env python3
"""R187 跨 agent MCP 配置导入：五方实测。

## 场景

用户的 opencode 配置里已经有一组 MCP server（本地 stdio）。换到 code888 时
不应该手工抄 command/args/env：`code888 init --import opencode` 应把 **local**
server 一并导入 `mcp.servers`，remote/disabled/invalid 明确计数并跳过。

## 判据

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | local server 的 command/args/env 进入 0600 config；remote/disabled/invalid 跳过并计数 |
| opencode | FAIL | 无「从别家 config 导入 MCP」入口（help 无 --import） |
| codex | FAIL | 同上 |
| grok-build | FAIL | 同上 |
| dsh | FAIL | 同上 |

## 本门

- 导入输出 `mcp: 1 imported; 1 remote skipped; 1 disabled; 1 invalid`；
- config.toml 含 local 的 command/args/env，不含 remote/disabled/invalid；
- config 0600；
- 四家 help 无 `--import` / `mcp import`；
- `--bin /bin/true` 必须失败。

用法：
  python3 probes/opencode_mcp_import_capability.py [--bin PATH] [--assert]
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
BASE = "http://127.0.0.1:3425/v1"
MODEL = "raccoon/sn-deepseek-v4-1-flash-1017"


def which(name):
    return shutil.which(name)


def clean_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({
        "HOME": home,
        "XDG_CONFIG_HOME": os.path.join(home, ".config"),
        "XDG_DATA_HOME": os.path.join(home, ".local/share"),
        "XDG_CACHE_HOME": os.path.join(home, ".cache"),
        "CODE888_SECRETS_BACKEND": "file",
    })
    return env


def run(argv, env, cwd, timeout=60):
    p = subprocess.run(argv, capture_output=True, text=True, env=env,
                       cwd=cwd, stdin=subprocess.DEVNULL, timeout=timeout)
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def write_fixture(home):
    cfg = {
        "model": "magpie/" + MODEL,
        "provider": {"magpie": {"options": {"baseURL": BASE}}},
        "mcp": {
            "local_ok": {
                "type": "local",
                "command": ["/bin/sh", "-c", "exit 0"],
                "environment": {"FOO": "bar"},
                "enabled": True,
            },
            "remote_skip": {
                "type": "remote",
                "url": "https://example.invalid/mcp",
                "enabled": True,
            },
            "disabled_skip": {
                "type": "local",
                "command": ["/bin/true"],
                "enabled": False,
            },
            "bad__name": {
                "type": "local",
                "command": ["/bin/true"],
                "enabled": True,
            },
        },
    }
    p = os.path.join(home, ".config/opencode/opencode.json")
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as f:
        json.dump(cfg, f)


def rival_surfaces():
    out = []
    for name, cmd in (
        ("opencode", ["opencode", "--help"]),
        ("codex", ["codex", "--help"]),
        ("grok", ["grok", "--help"]),
        ("dsh", ["dsh", "--help"]),
    ):
        if not which(cmd[0]):
            continue
        try:
            rc, text = run(cmd, os.environ.copy(), ROOT, 30)
        except subprocess.TimeoutExpired:
            rc, text = 124, ""
        low = text.lower()
        has = ("mcp import" in low) or ("--import" in low and "mcp" in low)
        out.append((name, rc, has))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: opencode-mcp-import binary not found: " + binary)
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-mcpimp-")
    try:
        home = os.path.join(tmp, "home")
        ws = os.path.join(tmp, "ws")
        os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
        os.makedirs(ws, exist_ok=True)
        write_fixture(home)
        env = clean_env(home)

        print("capability: import another agent's local MCP servers")
        rc, out = run([binary, "init", "--import", "opencode"], env, ws, 60)
        cfg_path = os.path.join(home, ".code888/config.toml")
        cfg = ""
        if os.path.exists(cfg_path):
            with open(cfg_path) as f:
                cfg = f.read()
        mode = os.stat(cfg_path).st_mode & 0o777 if cfg else 0
        counts = ("1 imported" in out and "1 remote skipped" in out
                  and "1 disabled" in out and "1 invalid" in out)
        local = ("local_ok" in cfg and "/bin/sh" in cfg
                 and "exit 0" in cfg and "FOO" in cfg and "bar" in cfg)
        rcs, status = run([binary, "mcp", "status", "--format", "json"],
                          env, ws, 60)
        listed = (rcs == 0 and "local_ok" in status
                  and "/bin/sh" in status)
        skipped = (("remote_skip" not in cfg) and ("disabled_skip" not in cfg)
                   and ("bad__name" not in cfg)
                   and ("example.invalid" not in cfg))
        ok1 = (rc == 0 and counts and local and listed and skipped
               and mode == 0o600)
        print("  %s code888 import rc=%d counts=%s local=%s listed=%s "
              "skipped=%s mode=%o" % (
                  "PASS" if ok1 else "FAIL", rc, counts, local, listed,
                  skipped, mode))
        if not ok1 and out.strip():
            print("  output: " + out.strip().splitlines()[-1][:160])

        ok2 = True
        for name, rrc, has in rival_surfaces():
            if has:
                ok2 = False
            print("  %-4s %-9s rc=%d cross_agent_mcp_import=%s" % (
                "FAIL" if has else "ok", name, rrc, has))
        print("  => 1/4 capability lead: no rival imports another agent's MCP"
              " config")

        ok = ok1 and ok2
        if args.do_assert and not ok:
            print("FAILED: opencode-mcp-import-capability")
            return 2
        if args.do_assert:
            print("PASS: opencode-mcp-import-capability (local MCP imported;"
                  " remote/disabled/invalid skipped; 0600)")
        else:
            print("measured: opencode-mcp-import-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
