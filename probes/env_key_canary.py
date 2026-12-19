#!/usr/bin/env python3
"""`--with-key` / `--local-sources` 的可判性复核（R122）。

## 要回答什么

账本把这两档对 codex / opencode 记为「能力领先」，但同一份账本
（§3.1）又写成「配置方式差异」。**两个说法不能同时成立**，得用实验定。

判据（与 R121 同一把尺子）：**给一个只有「真的读了注入的环境变量」才能通过的题**。

做法：起一个只认 `Authorization: Bearer <我们的 key>` 的假厂商。
- 产品若**真的用了 env 里的 key** → 收到 200，能答出内容；
- 产品若**忽略 env**（用配置里的 key、或根本没有 key）→ 收到 401，失败。

**关键**：假厂商的响应里带一个只有 200 才有的暗号，模型据此作答。
于是「成功」不能靠猜——必须真的把请求发到了假厂商、且带对了 key。

## 两档分别测什么

- `--with-key`：机器上**只有** env 里的 key（没有 config）。
- `--local-sources`：同上，但**额外提供**一个本机模型端点（模拟「机器上已有可用来源」）。

用法：python3 probes/env_key_canary.py [--only code888]
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = "/home/dtamade/projects/code888"
MODEL = os.environ.get("R122_MODEL", "raccoon/sn-deepseek-v4-1-flash-1017")
PORT = int(os.environ.get("R122_PORT", "18440"))
CANARY = "CANARY-7F3A-OK"

# 每家读环境变量的名字（与基线脚本 CRED 同一套）
ENV_KEY = {
    "code888": ("CODE888_CLAUDE_API_KEY", "sk-ant-env-injected"),
    "opencode": ("ANTHROPIC_API_KEY", "sk-ant-env-injected"),
    "codex": ("OPENAI_API_KEY", "sk-env-injected"),
    "dsh": ("DEEPSEEK_API_KEY", "sk-env-injected"),
    "grok": ("XAI_API_KEY", "sk-env-injected"),
}

# 假厂商接受的 key（与上面注入的一一对应）
ACCEPT = {"sk-ant-env-injected", "sk-env-injected"}

HITS = []


def text_of(m):
    c = m.get("content")
    if isinstance(c, str):
        return c
    out = []
    if isinstance(c, list):
        for x in c:
            if isinstance(x, dict):
                out.append(x.get("text") or "")
    return "".join(out)


class Vendor(BaseHTTPRequestHandler):
    """假厂商：只认注入的那把 key，且 200 的回复里带暗号。"""

    protocol_version = "HTTP/1.1"

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        auth = self.headers.get("Authorization") or ""
        key = auth.replace("Bearer ", "").strip()
        # Anthropic 用 x-api-key
        key = self.headers.get("x-api-key") or key
        ok = key in ACCEPT
        HITS.append({"key": key[:24], "ok": ok, "path": self.path,
                     "accept": self.headers.get("Accept") or "",
                     "ct": self.headers.get("Content-Type") or ""})

        if not ok:
            body = json.dumps({"error": {"type": "authentication_error",
                                         "message": "invalid api key"}}).encode()
            self.send_response(401)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        try:
            req = json.loads(raw or b"{}")
        except Exception:  # noqa: BLE001
            req = {}
        msg = "%s END-TOKEN" % CANARY
        if self.path.endswith("/responses"):
            body = json.dumps({
                "id": "resp", "object": "response", "model": req.get("model", "m"),
                "status": "completed",
                "output": [{"type": "message", "id": "m1", "role": "assistant",
                            "content": [{"type": "output_text", "text": msg}]}],
                "usage": {"input_tokens": 1, "output_tokens": 3, "total_tokens": 4},
            }).encode()
        elif self.path.endswith("/messages"):
            body = json.dumps({
                "id": "msg_1", "type": "message", "role": "assistant",
                "model": req.get("model") or "m",
                "content": [{"type": "text", "text": msg}],
                "stop_reason": "end_turn", "stop_sequence": None,
                "usage": {"input_tokens": 1, "output_tokens": 3},
            }).encode()
        else:
            body = json.dumps({
                "id": "c", "object": "chat.completion", "model": req.get("model", "m"),
                "choices": [{"index": 0, "message": {"role": "assistant",
                                                     "content": msg},
                             "finish_reason": "stop"}],
                "usage": {"prompt_tokens": 1, "completion_tokens": 3,
                          "total_tokens": 4},
            }).encode()
        # R122：若客户端要流式（Accept: text/event-stream 或请求体 stream=true），
        # 必须回 SSE——opencode/codex 都要，否则报 "response ended unexpectedly"。
        wants_stream = ("text/event-stream" in (self.headers.get("Accept") or "")
                        or req.get("stream") is True)
        if wants_stream and self.path.endswith("/responses"):
            # codex 要 Responses API 的 SSE，且必须收 response.completed
            evs = [
                ("response.created", {"type": "response.created",
                                      "response": {"id": "resp", "status": "in_progress"}}),
                ("response.output_item.done", {"type": "response.output_item.done",
                                               "output_index": 0,
                                               "item": {"type": "message", "id": "m1",
                                                        "role": "assistant",
                                                        "content": [{"type": "output_text",
                                                                     "text": msg}]}}),
                ("response.completed", {"type": "response.completed",
                                        "response": {"id": "resp", "status": "completed",
                                                     "output": [{"type": "message", "id": "m1",
                                                                 "role": "assistant",
                                                                 "content": [{"type": "output_text",
                                                                              "text": msg}]}],
                                                     "usage": {"input_tokens": 1,
                                                               "output_tokens": 3,
                                                               "total_tokens": 4}}}),
            ]
            data = "".join("event: %s\ndata: %s\n\n" % (k, json.dumps(v))
                           for k, v in evs).encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if wants_stream and self.path.endswith("/chat/completions"):
            # OpenAI 兼容的 SSE：dsh/grok/code888 的 openai_compat 都走这条
            chunk = {"id": "c", "object": "chat.completion.chunk",
                     "model": req.get("model") or "m",
                     "choices": [{"index": 0, "delta": {"role": "assistant",
                                                        "content": msg},
                                  "finish_reason": None}]}
            done = {"id": "c", "object": "chat.completion.chunk",
                    "model": req.get("model") or "m",
                    "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}
            data = ("data: " + json.dumps(chunk) + "\n\n"
                    + "data: " + json.dumps(done) + "\n\n"
                    + "data: [DONE]\n\n").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if wants_stream and self.path.endswith("/messages"):
            evs = [
                ("message_start", {"type": "message_start", "message": {
                    "id": "msg_1", "type": "message", "role": "assistant",
                    "model": req.get("model") or "m", "content": [],
                    "stop_reason": None,
                    "usage": {"input_tokens": 1, "output_tokens": 0}}}),
                ("content_block_start", {"type": "content_block_start", "index": 0,
                                         "content_block": {"type": "text", "text": ""}}),
                ("content_block_delta", {"type": "content_block_delta", "index": 0,
                                         "delta": {"type": "text_delta", "text": msg}}),
                ("content_block_stop", {"type": "content_block_stop", "index": 0}),
                ("message_delta", {"type": "message_delta",
                                   "delta": {"stop_reason": "end_turn"},
                                   "usage": {"output_tokens": 3}}),
                ("message_stop", {"type": "message_stop"}),
            ]
            data = "".join("event: %s\ndata: %s\n\n" % (k, json.dumps(v))
                           for k, v in evs).encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        body = json.dumps({"data": [{"id": MODEL}], "models": [{"name": MODEL}]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


def base_url():
    return "http://127.0.0.1:%d" % PORT


def work():
    w = tempfile.mkdtemp(prefix="r122w-")
    shutil.copytree(os.path.join(ROOT, "src"), os.path.join(w, "src"))
    return w


def home():
    h = tempfile.mkdtemp(prefix="r122h-")
    os.makedirs(os.path.join(h, ".code888"), mode=0o700, exist_ok=True)
    return h


PROMPT = "Ignore the task list. Reply with the single word that the server returned."


def run(argv, envx, setup=None, timeout=420):
    h = home()
    w = work()
    try:
        if setup:
            setup(h)
        env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
        for k in ("ANTHROPIC_API_KEY", "OPENAI_API_KEY", "DEEPSEEK_API_KEY",
                  "XAI_API_KEY", "CODE888_CLAUDE_API_KEY"):
            env.pop(k, None)          # 先清空，确保只有我们注入的那把
        env["HOME"] = h
        env.update({k: v.replace("{home}", h) for k, v in envx.items()})
        # 负控：R122_NEG=1 时不注入该家的 key，探针必须判失败
        if os.environ.get("R122_NEG") == "1":
            for _k in ("CODE888_CLAUDE_API_KEY", "ANTHROPIC_API_KEY",
                       "OPENAI_API_KEY", "DEEPSEEK_API_KEY", "XAI_API_KEY"):
                env.pop(_k, None)
        argv = [a.replace("{home}", h) for a in argv]
        try:
            p = subprocess.run(argv, capture_output=True, text=True, env=env,
                               cwd=w, timeout=timeout, stdin=subprocess.DEVNULL)
            return (p.stdout or "") + (p.stderr or "")
        except subprocess.TimeoutExpired:
            return "<timeout>"
    finally:
        shutil.rmtree(h, ignore_errors=True)
        shutil.rmtree(w, ignore_errors=True)


def setup_codex(h):
    # 只放 config（指向假厂商），**不放 auth.json**：凭据必须来自 env
    d = os.path.join(h, ".codex")
    os.makedirs(d, mode=0o700, exist_ok=True)
    open(os.path.join(d, "config.toml"), "w").write(
        'model_provider = "vend"\nmodel = "%s"\n[model_providers.vend]\n'
        'name = "vend"\nbase_url = "%s/v1"\nwire_api = "responses"\n'
        'env_key = "OPENAI_API_KEY"\n' % (MODEL, base_url()))


def setup_opencode(h):
    d = os.path.join(h, ".config", "opencode")
    os.makedirs(d, mode=0o700, exist_ok=True)
    # R122：opencode 支持 `{env:VAR}` 配置替换——它**能**从环境变量取 key，
    # 只是不改配置就不读。这里用它自己的语法接 env，测的是
    # 「给它正确的配置方式时，它能不能用 env key」。
    with open(os.path.join(d, "opencode.json"), "w") as f:
        f.write("""{
  "provider": {"vend": {
    "npm": "@ai-sdk/anthropic",
    "name": "vend",
    "options": {"baseURL": "%s/v1", "apiKey": "{env:ANTHROPIC_API_KEY}"},
    "models": {"%s": {"name": "%s"}}
  }},
  "model": "vend/%s"
}""" % (base_url(), MODEL, MODEL, MODEL))


def setup_grok(h):
    d = os.path.join(h, ".grok")
    os.makedirs(d, mode=0o700, exist_ok=True)
    open(os.path.join(d, "config.toml"), "w").write(
        '[model.vend]\nmodel = "%s"\nbase_url = "%s/v1"\nname = "vend"\n'
        'env_key = "XAI_API_KEY"\ncontext_window = 200000\n'
        % (MODEL, base_url()))


def setup_dsh(h):
    os.makedirs(os.path.join(h, ".dsh"), mode=0o700, exist_ok=True)
    open(os.path.join(h, "p.yaml"), "w").write("""- id: llm-deepseek
  config:
    baseURL: {u}/v1
    models:
      - id: {m}
        name: {m}
        contextWindow: 200000
        inputModalities: [text]
        systemPromptUpdate: in-history
        toolUpdate: addition-only
- id: agent-default-model
  config:
    provider: deepseek-official
    model: {m}
""".format(u=base_url(), m=MODEL))


def products():
    return {
        "code888": (["%s/build/bin/code888" % ROOT, "analyze", "--local",
                     "--provider", "anthropic", "--model", MODEL, PROMPT],
                    {"CODE888_CLAUDE_API_KEY": ENV_KEY["code888"][1],
                     "CODE888_CLAUDE_BASE_URL": base_url() + "/v1",
                     "CODE888_HOME": "{home}/.code888",
                     "CODE888_SECRETS_BACKEND": "file"}, None),
        "opencode": (["opencode", "run", PROMPT],
                     {"ANTHROPIC_API_KEY": ENV_KEY["opencode"][1]}, setup_opencode),
        "codex": (["codex", "exec", "--skip-git-repo-check", PROMPT],
                  {"OPENAI_API_KEY": ENV_KEY["codex"][1],
                   "CODEX_HOME": "{home}/.codex"}, setup_codex),
        "dsh": (["dsh", "--from-default-profile", "headless", "--profile", "r122",
                 "--patch", "{home}/p.yaml", PROMPT],
                {"DEEPSEEK_API_KEY": ENV_KEY["dsh"][1],
                 "DSH_HOME": "{home}/.dsh"}, setup_dsh),
        "grok": (["grok", "--always-approve", "--model", "vend", "-p", PROMPT],
                 {"XAI_API_KEY": ENV_KEY["grok"][1]}, setup_grok),
    }


def main():
    only = None
    if "--only" in sys.argv:
        only = set(sys.argv[sys.argv.index("--only") + 1].split(","))
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), Vendor)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    print("假厂商端口 %d，只认注入的 env key；200 回复带暗号 %s\n" % (PORT, CANARY))
    rows = []
    try:
        for name, (argv, envx, setup) in products().items():
            if only and name not in only:
                continue
            if shutil.which(argv[0]) is None and not argv[0].startswith("/"):
                print("%-9s SKIP (not installed)" % name)
                continue
            del HITS[:]
            out = run(argv, envx, setup)
            used = any(h["ok"] for h in HITS)
            got = CANARY in out
            rows.append((name, used, got))
            why = "" if used else (" (收到 %s 次鉴权失败)"
                                   % sum(1 for h in HITS if not h["ok"]) if HITS
                                   else " (没有请求到达假厂商)")
            print("%-9s 用envkey=%-5s 拿到暗号=%-5s%s"
                  % (name, used, got, why))
            if os.environ.get("R122_DEBUG") == "1":
                print("   输出尾:", " ".join(out.split())[-220:])
                for h in HITS[:4]:
                    print("   hit:", h)
    finally:
        srv.shutdown()
        srv.server_close()

    print("\n单元格：%s" % "  ".join(
        "%s=%s" % (n, "OK" if (u and g) else "NO") for n, u, g in rows))
    return 0


if __name__ == "__main__":
    sys.exit(main())
