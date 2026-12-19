#!/usr/bin/env python3
"""空机器上「零配置」两侧同测（R124）。

## 两侧是什么

| 侧 | 产品 | 机制 |
|---|---|---|
| A | code888 | **自动采用本机模型**（R123 实测只有它会这么做） |
| B | opencode | **内置免费档**（`big-pickle`，远端服务） |

R100 曾把这一档裁为「code888 落后」。R123 补出 A 侧之后，这一格需要重新量：
**同一台空机器、同一句 prompt，两侧各自第一句话有没有回复、代价多少。**

## 「空机器」的两种形态，必须分开测

1. **空机器 + 有本机模型**（R123 的场景）——A 侧应当直接可用，B 侧走外网。
2. **空机器 + 没有本机模型**（R100 的场景）——A 侧 blocked，B 侧走外网。

把两种混着说，就是「拿不同条件比不同产品」的老问题。

## 量什么

- `first_reply`：第一句话有没有得到回复（不看内容好坏）
- `elapsed`：命令耗时
- `egress`：**外部**（非回环）连接数——这是两侧的真实代价差
- `model_used`：实际用的模型（本机 / 远端）

用法：python3 probes/zero_config_sides.py [--only code888,opencode]
"""
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = "/home/dtamade/projects/code888"
LOCAL_PORT = 11434
CANARY = "LOCAL-DISCOVERED-OK"
PROMPT = "Say the single word the server returned."
HITS = []


class FakeLocal(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        HITS.append(self.path)
        if self.path.startswith("/api/tags"):
            body = json.dumps({"models": [{"name": "local-probe",
                                           "model": "local-probe"}]}).encode()
        else:
            body = json.dumps({"data": [{"id": "local-probe"}]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            req = json.loads(raw or b"{}")
        except Exception:  # noqa: BLE001
            req = {}
        HITS.append(self.path)
        if self.path.endswith("/chat/completions") and req.get("stream"):
            chunk = {"id": "c", "object": "chat.completion.chunk",
                     "model": "local-probe",
                     "choices": [{"index": 0,
                                  "delta": {"role": "assistant", "content": CANARY},
                                  "finish_reason": None}]}
            done = {"id": "c", "object": "chat.completion.chunk",
                    "model": "local-probe",
                    "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}
            data = ("data: " + json.dumps(chunk) + "\n\n"
                    + "data: " + json.dumps(done) + "\n\n"
                    + "data: [DONE]\n\n").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        body = json.dumps({"id": "c", "object": "chat.completion",
                           "model": "local-probe",
                           "choices": [{"index": 0,
                                        "message": {"role": "assistant",
                                                    "content": CANARY},
                                        "finish_reason": "stop"}],
                           "usage": {"prompt_tokens": 1, "completion_tokens": 3,
                                     "total_tokens": 4}}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


def clean_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    for k in ("ANTHROPIC_API_KEY", "OPENAI_API_KEY", "DEEPSEEK_API_KEY",
              "XAI_API_KEY", "CODE888_CLAUDE_API_KEY", "OPENAI_BASE_URL",
              "ANTHROPIC_BASE_URL", "DEEPSEEK_BASE_URL", "XAI_BASE_URL",
              "OLLAMA_HOST"):
        env.pop(k, None)
    env["HOME"] = home
    env["CODE888_HOME"] = os.path.join(home, ".code888")
    env["CODE888_SECRETS_BACKEND"] = "file"
    env["CODEX_HOME"] = os.path.join(home, ".codex")
    env["DSH_HOME"] = os.path.join(home, ".dsh")
    return env


def egress_count(pid):
    """采样进程族的外部（非回环）连接数。"""
    try:
        import psutil
    except ImportError:
        return -1
    try:
        root = psutil.Process(pid)
        procs = [root] + root.children(recursive=True)
    except psutil.Error:
        return 0
    ext = set()
    for p in procs:
        try:
            for c in p.net_connections(kind="inet"):
                ip = c.raddr.ip if c.raddr else ""
                if ip and not (ip.startswith("127.") or ip == "::1"):
                    ext.add("%s:%d" % (ip, c.raddr.port))
        except psutil.Error:
            pass
    return len(ext)


def run(argv, timeout=900):
    home = tempfile.mkdtemp(prefix="r124h-")
    work = tempfile.mkdtemp(prefix="r124w-")
    shutil.copytree(os.path.join(ROOT, "src"), os.path.join(work, "src"))
    try:
        for sub in (".code888", ".codex", ".dsh"):
            os.makedirs(os.path.join(home, sub), mode=0o700, exist_ok=True)
        env = clean_env(home)
        del HITS[:]
        t0 = time.monotonic()
        ext = 0
        try:
            p = subprocess.Popen([a.replace("{home}", home) for a in argv],
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                 text=True, env=env, cwd=work,
                                 stdin=subprocess.DEVNULL)
            # R124：采样要真正跑到进程结束。早先用 300s 上限，opencode 恰好
            # 撞上限，于是「耗时 300.1s」既可能是它慢、也可能是我截断。
            # 这里改为把上限拉到 900s，并记录是否是被我们杀掉的。
            killed = [False]
            while p.poll() is None and (time.monotonic() - t0) < timeout:
                ext = max(ext, egress_count(p.pid))
                time.sleep(0.05)
            if p.poll() is None:
                killed[0] = True
            if p.poll() is None:
                p.kill()
            out, err = p.communicate(timeout=30)
        except Exception as e:  # noqa: BLE001
            return {"elapsed": time.monotonic() - t0, "out": "<error:%s>" % e,
                    "egress": ext, "local_hits": len(HITS), "killed": True}
        return {"elapsed": time.monotonic() - t0,
                "out": (out or "") + (err or ""), "egress": ext,
                "local_hits": len(HITS), "killed": killed[0]}
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def main():
    only = None
    if "--only" in sys.argv:
        only = set(sys.argv[sys.argv.index("--only") + 1].split(","))
    local_up = "--with-local" in sys.argv

    srv = None
    if local_up:
        s = socket.socket()
        s.settimeout(0.3)
        if s.connect_ex(("127.0.0.1", LOCAL_PORT)) == 0:
            s.close()
            print("SKIP: 端口 %d 被占用" % LOCAL_PORT)
            return 92
        s.close()
        srv = ThreadingHTTPServer(("127.0.0.1", LOCAL_PORT), FakeLocal)
        threading.Thread(target=srv.serve_forever, daemon=True).start()

    print("条件：空 HOME、无 env key、无配置；本机模型端点 %s\n"
          % ("已启动" if local_up else "未启动"))
    try:
        cases = {
            "code888": ["%s/build/bin/code888" % ROOT, "analyze", "--local",
                        PROMPT],
            "opencode": ["opencode", "run", PROMPT],
        }
        for name, argv in cases.items():
            if only and name not in only:
                continue
            if shutil.which(argv[0]) is None and not argv[0].startswith("/"):
                print("%-9s SKIP (not installed)" % name)
                continue
            r = run(argv)
            body = " ".join(r["out"].split())
            got = CANARY in r["out"]
            # R124：**「有回复」必须是非引导文案的模型输出**。
            # code888 在无模型时打印三条可执行路径，那是提示，不是回复——
            # 早先版本把提示也算成「有」，等于把 blocked 写成 success。
            blocked = ("no model is configured" in body
                       or "no-model-configured" in body
                       or "blocked" in body)
            replied = got or (not blocked and name == "opencode"
                              and "big-pickle" in body)
            print("%-9s 回复=%-5s 耗时=%5.1fs  外部连接=%-2d 本机请求=%-2d | %s"
                  % (name, ("有" if replied else "无（引导/失败）"),
                     r["elapsed"], r["egress"], r["local_hits"], body[-110:]))
            if r.get("killed"):
                print("          （被采样上限截断，耗时不可信）")
    finally:
        if srv:
            srv.shutdown()
            srv.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
