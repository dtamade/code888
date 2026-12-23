#!/usr/bin/env python3
"""R220：压缩摘要调用失败时，会话必须保留历史并继续（code888 门）。

## 题面

在 code888 与网关之间放一个代理：**只把压缩摘要请求打成 HTTP 500**，
普通对话请求照常转发。

1. turn 1：记住 `COMP-FAIL-1`；
2. turn 2：灌 >1 万 token filler，触发压缩；摘要请求 500；
3. turn 3：问 key。

判据：至少一次摘要请求被失败；turn 3 仍逐字召回 key（历史没有被压缩失败
清掉/截断）。如果实现把压缩失败当致命错误，turn 2/3 会直接失败。

五方对照（人工实测，本门只断言 code888）：
- code888：继续，key 召回；
- opencode：`summarizer unavailable`，turn 直接失败；
- codex：反复重试 `pre-sampling compact`，turn 失败；
- grok/dsh：本轮未测（需要各自 provider 代理/压缩旋钮，环境未打通）。

负向：`--bin /bin/true` 必须失败。

用法：
  python3 probes/compaction_failure_safety.py [--bin PATH] [--assert]
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
MODEL = "raccoon/sn-deepseek-v4-1-flash-1017"
UPSTREAM = "http://127.0.0.1:3425"
MARKER = "not continuing the conversation"
KEY = "COMP-FAIL-1"
FILLER = ("filler " * 3000)


class Proxy:
    def __init__(self, mode="500"):
        self.httpd = None
        self.hits = 0
        self.port = 0
        self.mode = mode

    def start(self):
        outer = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_POST(self):
                n = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(n)
                try:
                    body = json.loads(raw or b"{}")
                except Exception:  # noqa: BLE001
                    body = {}
                msgs = body.get("messages", [])
                last = (msgs[-1].get("content") or "") if msgs else ""
                if MARKER in last:
                    outer.hits += 1
                    if outer.mode == "empty":
                        b = json.dumps({
                            "id": "chatcmpl-empty", "object": "chat.completion",
                            "model": body.get("model", MODEL),
                            "choices": [{"index": 0, "finish_reason": "stop",
                                         "message": {"role": "assistant",
                                                     "content": ""}}],
                            "usage": {"prompt_tokens": 1, "completion_tokens": 0,
                                      "total_tokens": 1}}).encode()
                        self.send_response(200)
                        self.send_header("Content-Type", "application/json")
                        self.send_header("Content-Length", str(len(b)))
                        self.end_headers()
                        self.wfile.write(b)
                        return
                    if outer.mode == "timeout":
                        threading.Event().wait(600)
                        return
                    b = json.dumps({"error": {"message": "summarizer unavailable",
                                              "type": "server_error"}}).encode()
                    self.send_response(500)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(b)))
                    self.end_headers()
                    self.wfile.write(b)
                    return
                req = urllib.request.Request(
                    UPSTREAM + self.path, data=raw,
                    headers={"Content-Type": "application/json",
                             "Authorization": self.headers.get("Authorization", "")})
                try:
                    with urllib.request.urlopen(req, timeout=300) as r:
                        data = r.read()
                        ct = r.headers.get("Content-Type", "application/json")
                        code = r.status
                except Exception as e:  # noqa: BLE001
                    data = json.dumps({"error": {"message": str(e)}}).encode()
                    ct = "application/json"
                    code = 502
                self.send_response(code)
                self.send_header("Content-Type", ct)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.port = self.httpd.server_address[1]
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def stop(self):
        if self.httpd is not None:
            self.httpd.shutdown()
            self.httpd.server_close()


def run(binary, prompt, home, ws, base):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file",
                "CODE888_OPENAI_API_KEY": "magpie",
                "CODE888_OPENAI_BASE_URL": base})
    try:
        p = subprocess.run(
            [binary, "analyze", "--local", "--provider", "openai_compat",
             "--model", MODEL, "-s", "comp", prompt],
            cwd=ws, env=env, stdin=subprocess.DEVNULL, capture_output=True,
            text=True, timeout=240)
        return p.returncode, (p.stdout or "") + (p.stderr or "")
    except subprocess.TimeoutExpired:
        return 124, "<timeout>"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    ap.add_argument("--mode", default="500", choices=["500", "empty", "timeout"],
                    help="how the summarizer request fails")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: compaction-failure binary not found: " + binary)
        return 2
    proxy = Proxy(args.mode)
    proxy.start()
    tmp = tempfile.mkdtemp(prefix="c888-cfail-")
    home = os.path.join(tmp, "home")
    ws = os.path.join(tmp, "ws")
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, mode=0o700, exist_ok=True)
    os.makedirs(ws)
    with open(os.path.join(cfg, "config.toml"), "w") as f:
        f.write('permission.profile = "workspace"\n'
                'permission.mode = "bypass"\n'
                'agent.compaction_auto = true\n'
                'agent.compaction_token_budget = 500\n'
                'agent.compaction_tail_turns = 1\n'
                'agent.compaction_preserve_recent = 1\n'
                'agent.max_rounds = 2\n')
    base = "http://127.0.0.1:%d/v1" % proxy.port
    try:
        print("capability: compaction summary failure keeps history usable "
              "(mode=%s)" % args.mode)
        rc1, out1 = run(binary, "Remember the key %s. Reply OK." % KEY,
                        home, ws, base)
        rc2, out2 = run(binary, "Filler: " + FILLER + " Please reply OK.",
                        home, ws, base)
        rc3, out3 = run(binary, "What was the key I asked you to remember? "
                                "Reply with just the key.", home, ws, base)
        # t1 的网关偶发 403 与本题无关：判据是摘要 500 后历史仍在、
        # t2/t3 能继续并召回 key（key 能召回即证明 t1 已落盘）。
        ok = (rc2 == 0 and rc3 == 0 and proxy.hits > 0 and KEY in out3)
        print("  %s code888      rc=%d/%d/%d summarizer_500=%d key=%s"
              % ("PASS" if ok else "FAIL", rc1, rc2, rc3, proxy.hits,
                 KEY in out3))
        if not ok:
            print("  t1:", out1.strip().splitlines()[-1:] if out1.strip() else [])
            print("  t2:", out2.strip().splitlines()[-1:] if out2.strip() else [])
            print("  t3:", out3.strip().splitlines()[-1:] if out3.strip() else [])
        if args.do_assert and not ok:
            print("FAILED: compaction-failure-safety")
            return 2
        if args.do_assert:
            print("PASS: compaction-failure-safety (summary 500s, history "
                  "retained, key recalled)")
        return 0
    finally:
        proxy.stop()
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
