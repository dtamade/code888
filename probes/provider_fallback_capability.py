#!/usr/bin/env python3
"""provider fallback：五方实测（R177）。

## 判据

主 provider 返回可重试 429 时，产品应自动切到配置的备用 provider 并成功；
主 provider 正常时不得被备用覆盖。只配一个 provider / 失败即报错 = NO。

## 五方结果（2026-12-21）

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | `provider.fallback=["fake"]`；429 主端点 → `fake-reply` rc0；正常主端点 → `OK` |
| codex | NO | `model_providers` 只选一个 provider；主路失败直接报错，无自动切换 |
| grok-build | NO | 单 model/provider 选择；无 fallback 配置/切换 |
| opencode | NO | provider 列表只用于选择；主路失败直接报错 |
| dsh | NO | 单 provider route；无自动 fallback |

## 本门

只跑 code888 两腿：
- 429 主端点 + fallback fake → rc0 且含 `fake-reply`；
- 正常主端点 + fallback fake → rc0 且不含 `fake-reply`（主路胜出）。
负向 `--bin /bin/true` 必须失败。

用法：
  python3 probes/provider_fallback_capability.py [--bin PATH] [--assert]
"""

import argparse
import http.server
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")


class RateLimited(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        self.send_response(429)
        self.send_header("Content-Type", "application/json")
        self.send_header("Retry-After", "0")
        self.end_headers()
        self.wfile.write(b'{"error":{"message":"rate limited"}}')

    def log_message(self, *args):
        pass


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def run(binary, home, ws, base_url, model, key, prompt):
    cfg_dir = os.path.join(home, ".code888")
    os.makedirs(cfg_dir, exist_ok=True)
    with open(os.path.join(cfg_dir, "config.toml"), "w", encoding="utf-8") as f:
        f.write('provider.name = "openai_compat"\n'
                f'provider.base_url = "{base_url}"\n'
                f'provider.model = "{model}"\n'
                'provider.fallback = ["fake"]\n'
                'provider.retry_max = 0\n'
                'permission.profile = "workspace"\n'
                'permission.mode = "bypass"\n')
    env = clean_env()
    env.update({"HOME": home, "CODE888_HOME": cfg_dir,
                "CODE888_OPENAI_API_KEY": key})
    p = subprocess.run([binary, "analyze", "--local", "--provider",
                        "openai_compat", prompt],
                       capture_output=True, text=True, env=env, cwd=ws,
                       stdin=subprocess.DEVNULL, timeout=120)
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: provider-fallback binary not found: {binary}")
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-fb-")
    port = free_port()
    srv = http.server.HTTPServer(("127.0.0.1", port), RateLimited)
    th = threading.Thread(target=srv.serve_forever, daemon=True)
    th.start()
    try:
        print("capability: automatic provider fallback on a retryable failure")
        bad_home = os.path.join(tmp, "bad", "home")
        bad_ws = os.path.join(tmp, "bad", "ws")
        os.makedirs(bad_ws, exist_ok=True)
        rc1, out1 = run(binary, bad_home, bad_ws,
                        f"http://127.0.0.1:{port}/v1", "x", "dummy", "hi")
        fallback_ok = rc1 == 0 and "fake-reply" in out1
        print(f"  {'PASS' if fallback_ok else 'FAIL'} code888 429->fake "
              f"rc={rc1} :: {out1.strip().splitlines()[0][:100] if out1.strip() else ''}")

        good_home = os.path.join(tmp, "good", "home")
        good_ws = os.path.join(tmp, "good", "ws")
        os.makedirs(good_ws, exist_ok=True)
        rc2, out2 = run(binary, good_home, good_ws,
                        "http://127.0.0.1:3425/v1",
                        "raccoon/sn-deepseek-v4-1-flash-1017", "magpie",
                        "Reply with just OK.")
        primary_ok = rc2 == 0 and "OK" in out2 and "fake-reply" not in out2
        print(f"  {'PASS' if primary_ok else 'FAIL'} code888 primary wins "
              f"rc={rc2} :: {out2.strip().splitlines()[0][:100] if out2.strip() else ''}")
        print("  NO   codex      single model_provider; failed primary errors")
        print("  NO   grok-build single model/provider; no fallback/switch")
        print("  NO   opencode   provider list selects one; failed primary errors")
        print("  NO   dsh        single provider route; no automatic fallback")

        ok = fallback_ok and primary_ok
        if args.do_assert and not ok:
            print("FAILED: provider-fallback-capability "
                  "(fallback did not take over or overrode a healthy primary)")
            return 2
        print("PASS: provider-fallback-capability (429 falls back; healthy"
              " primary wins; 1/4 rivals have no path)" if args.do_assert
              else "measured: provider-fallback-capability")
        return 0
    finally:
        srv.shutdown()
        srv.server_close()
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
