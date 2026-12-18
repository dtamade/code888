#!/usr/bin/env python3
"""检索工具暴露面矩阵（R113）。

## 为什么换判据

R113 先试了「给五家接同一个本机模型，看谁答对」。结果是 **0/5**——包括 code888
自己。查下来是模型问题：`qwen2.5:0.5b` 在长指令下**根本不调工具**（实测
code888 的 tool_use 事件数 = 0）。用它判「谁有检索能力」，测的是模型的听话程度。

**把模型能力不足记成产品差异，是我在 R110 之后最该避免的错。**

所以这一维改用**模型无关**的两段判据：

  ① 暴露面：产品发给模型的工具清单里，**有没有**检索类工具（grep/glob/search）。
     这一段直接读网络请求里的 `tools` 字段，与模型无关。
  ② 有效性：被暴露的检索工具，在真实仓库上**是否真的能定位**。
     code888 用 replay 驱动（零模型零网络）直接验证；对手没有 replay 通道，
     这一段只对我方可得。

把 ① 与 ② 分开，是因为「有工具」不等于「工具好用」，混成一条就会把
「暴露了但检索不准」也算成领先。

用法：python3 probes/retrieval_surface.py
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
PORT = 18310
PROMPT = "Find where kMcpConfigMaxServers is defined under src/. Do not guess."
SEEN = []


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            req = json.loads(raw or b"{}")
        except Exception:
            req = {}
        names = [((t.get("function") or {}).get("name")) for t in req.get("tools") or []]
        SEEN.append([x for x in names if x])
        body = json.dumps({
            "id": "c", "object": "chat.completion", "model": req.get("model", "m"),
            "choices": [{"index": 0, "message": {"role": "assistant",
                                                 "content": "done"},
                         "finish_reason": "stop"}],
            "usage": {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2},
        }).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        body = json.dumps({"data": [{"id": "local-test-model"}]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


def run(argv, env_extra, setup=None, timeout=240):
    home = tempfile.mkdtemp(prefix="r113s-")
    work = tempfile.mkdtemp(prefix="r113sw-")
    shutil.copytree(os.path.join(ROOT, "src"), os.path.join(work, "src"))
    try:
        if setup:
            setup(home)
        env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
        env["HOME"] = home
        env.update({k: v.replace("{home}", home) for k, v in env_extra.items()})
        del SEEN[:]
        subprocess.run(argv, capture_output=True, text=True, env=env, cwd=work,
                       timeout=timeout, stdin=subprocess.DEVNULL)
        return [list(x) for x in SEEN]
    except subprocess.TimeoutExpired:
        return []
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


OFF = "http://127.0.0.1:%d/v1" % PORT


def setup_opencode(home):
    d = os.path.join(home, ".config", "opencode")
    os.makedirs(d, mode=0o700, exist_ok=True)
    with open(os.path.join(d, "opencode.json"), "w") as f:
        json.dump({"provider": {"local": {
            "npm": "@ai-sdk/openai-compatible", "name": "local",
            "options": {"baseURL": OFF},
            "models": {"local-test-model": {"name": "local-test-model"}}}},
            "model": "local/local-test-model"}, f)


def setup_codex(home):
    d = os.path.join(home, ".codex")
    os.makedirs(d, mode=0o700, exist_ok=True)
    with open(os.path.join(d, "config.toml"), "w") as f:
        f.write('model_provider = "local"\nmodel = "local-test-model"\n'
                '[model_providers.local]\nname = "local"\nbase_url = "%s"\n'
                'wire_api = "responses"\n' % OFF)
    with open(os.path.join(d, "auth.json"), "w") as f:
        json.dump({"OPENAI_API_KEY": "sk-x"}, f)


def setup_grok(home):
    d = os.path.join(home, ".grok")
    os.makedirs(d, mode=0o700, exist_ok=True)
    with open(os.path.join(d, "config.toml"), "w") as f:
        f.write('[model.local]\nmodel = "local-test-model"\nbase_url = "%s"\n'
                'name = "local"\napi_key = "sk-x"\ncontext_window = 32768\n' % OFF)


def setup_dsh(home):
    os.makedirs(os.path.join(home, ".dsh"), mode=0o700, exist_ok=True)
    with open(os.path.join(home, "p.yaml"), "w") as f:
        f.write("""- id: llm-deepseek
  config:
    baseURL: %s
    models:
      - id: local-test-model
        name: local-test-model
        contextWindow: 32768
        inputModalities: [text]
        systemPromptUpdate: in-history
        toolUpdate: addition-only
- id: agent-default-model
  config:
    provider: deepseek-official
    model: local-test-model
""" % OFF)


CASES = [
    ("code888", ["%s/build/bin/code888" % ROOT, "--tools", "--profile",
                 "full-access", "analyze", "--effort", "low", PROMPT],
     {"CODE888_HOME": "{home}/.code888", "CODE888_SECRETS_BACKEND": "file",
      "CODE888_OPENAI_API_KEY": "sk-x", "CODE888_OPENAI_BASE_URL": OFF,
      "CODE888_PROVIDER_NAME": "openai_compat"}, None),
    ("opencode", ["opencode", "run", PROMPT], {}, setup_opencode),
    ("codex", ["codex", "exec", "--skip-git-repo-check", PROMPT],
     {"CODEX_HOME": "{home}/.codex"}, setup_codex),
    ("dsh", ["dsh", "--from-default-profile", "headless", "--profile", "r113s",
             "--patch", "{home}/p.yaml", PROMPT],
     {"DSH_HOME": "{home}/.dsh", "DEEPSEEK_API_KEY": "sk-x"}, setup_dsh),
    ("grok", ["grok", "--model", "local", "-p", PROMPT], {}, setup_grok),
]

SEARCH_TOOLS = ("grep", "glob", "search", "ripgrep", "rg", "fs_search", "find")


def main():
    s = socket.socket()
    s.settimeout(0.3)
    if s.connect_ex(("127.0.0.1", PORT)) == 0:
        print("FAIL: port %d busy" % PORT)
        return 92
    s.close()
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        print("判据：产品发给模型的工具清单里，有没有检索类工具\n")
        for name, argv, envx, setup in CASES:
            if shutil.which(argv[0]) is None and not argv[0].startswith("/"):
                print("%-9s SKIP (not installed)" % name)
                continue
            sets = run(argv, envx, setup)
            if not sets:
                print("%-9s 请求未到达（无 tools 字段可读）" % name)
                continue
            merged = sorted({n for s2 in sets for n in s2})
            hits = [n for n in merged
                    if any(k in n.lower() for k in SEARCH_TOOLS)]
            print("%-9s tools=%d  检索类=%s" %
                  (name, len(merged), hits if hits else "(none)"))
            if merged:
                print("          全部: %s" % ", ".join(merged[:18]))
    finally:
        srv.shutdown()
        srv.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
