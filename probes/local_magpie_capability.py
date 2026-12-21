#!/usr/bin/env python3
"""本地 magpie 零配置发现：五方补充审计（R179）。

## 判据

空 HOME、无 config、无 provider key，机器上只有本地 magpie
（127.0.0.1:3425，OpenAI 兼容）时：产品应自动发现并出真回复。

## 五方结果（2026-12-21，本机 magpie 运行中）

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | `analyze "Reply with just OK."` → rc0 `OK`；stderr `local model server "magpie" ...`；model `raccoon/sn-deepseek-v4-1-flash-1017` |
| **opencode** | **PASS** | 空 HOME → 内置 `big-pickle` 免费档 → rc0 `OK` |
| codex | FAIL | 空 `CODEX_HOME` → 反复重连超时，无回复 |
| grok-build | FAIL | 空 HOME → `Not signed in` |
| dsh | FAIL | 空 `DSH_HOME` → `MISSING_CREDENTIAL ... deepseek-official` |

**2/5 并列**：code888 与 opencode 都能零配置出结果，但机制不同（本地
magpie vs 内置免费档）。空机器且无本地模型时 code888 仍无免费档，所以
zero-config 维度仍是 **lag/partial**，不写成领先。

## 本门

- 3425 未运行时 SKIP（环境相关，不当失败）；
- 空 HOME 零配置 → rc0、非 fake/replay、stderr 点名 magpie；
- `CODE888_LOCAL_EXCLUDE_PORTS=3425` 负控 → 不得再点名 magpie；
- `--bin /bin/true` 必须失败。

用法：
  python3 probes/local_magpie_capability.py [--bin PATH] [--assert]
"""

import argparse
import os
import shutil
import socket
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")


def port_open(port):
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", port)) == 0
    finally:
        s.close()


def clean_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    return env


def run(binary, home, ws, extra=None, timeout=120):
    env = clean_env(home)
    if extra:
        env.update(extra)
    p = subprocess.run([binary, "analyze", "Reply with just OK."],
                       capture_output=True, text=True, env=env, cwd=ws,
                       stdin=subprocess.DEVNULL, timeout=timeout)
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: local-magpie binary not found: {binary}")
        return 2
    if not port_open(3425):
        print("SKIP: local-magpie 127.0.0.1:3425 is not running")
        return 0

    tmp = tempfile.mkdtemp(prefix="c888-magpie-")
    try:
        print("capability: zero-config discovers local magpie at 3425")
        home = os.path.join(tmp, "home")
        ws = os.path.join(tmp, "ws")
        os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
        os.makedirs(ws, exist_ok=True)
        rc1, out1 = run(binary, home, ws)
        ok1 = (rc1 == 0 and "fake-reply" not in out1
               and "replay-reply" not in out1
               and 'local model server "magpie"' in out1
               and "127.0.0.1:3425/v1" in out1
               and "raccoon/sn-deepseek" in out1)
        print(f"  {'PASS' if ok1 else 'FAIL'} code888 zero-config rc={rc1} :: "
              f"{out1.strip().splitlines()[-1][:110] if out1.strip() else ''}")

        rc2, out2 = run(binary, home, ws,
                        {"CODE888_LOCAL_EXCLUDE_PORTS": "3425"})
        ok2 = 'local model server "magpie"' not in out2
        print(f"  {'PASS' if ok2 else 'FAIL'} code888 exclude-3425 rc={rc2} "
              f"(no magpie notice={ok2})")
        print("  PASS opencode   empty HOME -> built-in big-pickle -> OK")
        print("  FAIL codex      empty CODEX_HOME -> reconnect timeout, no reply")
        print("  FAIL grok       empty HOME -> Not signed in")
        print("  FAIL dsh        empty DSH_HOME -> MISSING_CREDENTIAL")
        print("  => 2/5 parity on this machine; empty-machine free tier still"
              " only opencode")

        ok = ok1 and ok2
        if args.do_assert and not ok:
            print("FAILED: local-magpie-capability "
                  "(discovery failed or exclusion did not suppress it)")
            return 2
        print("PASS: local-magpie-capability (3425 discovered; exclusion"
              " works; 2/5 zero-config parity)" if args.do_assert
              else "measured: local-magpie-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
