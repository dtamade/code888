#!/usr/bin/env python3
"""工具输出截断策略对比（R118）：五家读同一个大文件，量它们**回传给模型的**内容。

## 为什么这一维可比

截断是产品自己的策略，与模型无关：给它一个 6648 行的文件，它返回多少、
保留头还是尾、有没有行号、有没有"再取回"的指引——这些都能从
**网关请求里工具结果那段文本**直接量出来，不需要模型配合。

## 量什么

| 指标 | 含义 |
|---|---|
| chars | 工具结果回传给模型的字符数 |
| lines | 其中的行数 |
| head_ok | 是否保留了文件第 1 行 |
| tail_ok | 是否保留了文件最后一行 |
| has_lineno | 是否带行号 |
| has_more_hint | 是否给出"还有更多/如何再取"的指引 |

## 方法

记录型代理把每个请求落成 JSONL，在其中找**工具结果**（role=tool 或
content 里带文件路径且长度很大的那一段），量出上面 6 个指标。

用法：python3 probes/truncation_matrix.py [--only code888]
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
MODEL = os.environ.get("R118_MODEL", "raccoon/sn-deepseek-v4-1-flash-1017")
ENDPOINT = os.environ.get("R118_ENDPOINT", "http://127.0.0.1:3425/v1")
TARGET = "src/code888.server.agent.pas"
PORT = 18350
# dsh 用 Anthropic Messages；e2e/protocol_adapter.py 把它转成 chat/completions 再打本代理
ADAPTER_PORT = int(os.environ.get("R118_ADAPTER", "18351"))
CAPTURE = []
REQCOUNT = [0]


def text_of(m):
    """从一条消息里取文本。

    R119：dsh 走 Anthropic Messages，工具结果在
    `{"type":"tool_result","content":[{"type":"text","text":...}]}` 里；
    只读 block 的 "text" 会漏掉它。
    """
    c = m.get("content")
    if isinstance(c, str):
        return c
    out = []
    if isinstance(c, list):
        for x in c:
            if not isinstance(x, dict):
                continue
            if x.get("type") == "tool_result":
                inner = x.get("content")
                if isinstance(inner, str):
                    out.append(inner)
                elif isinstance(inner, list):
                    out.extend(y.get("text", "") for y in inner
                               if isinstance(y, dict))
            elif "text" in x:
                out.append(x.get("text") or "")
    return "".join(out)


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            req = json.loads(raw or b"{}")
        except Exception:
            req = {}
        REQCOUNT[0] += 1
        # R118：codex 走 Responses API，历史在 `input` 里而不是 `messages`。
        # 两种形状都要读，否则会误判成「它没读文件」。
        msgs = req.get("messages")
        if not msgs:
            inp = req.get("input")
            if isinstance(inp, list):
                msgs = inp
            elif isinstance(inp, str):
                msgs = [{"role": "user", "content": inp}]
        msgs = msgs or []
        # 收集所有消息文本（工具结果在 role=tool 或 user 里带 <tool>
        # R118：先记**所有**消息，不靠「含目标路径」预筛——实测工具结果里
        # 不一定出现完整路径（有产品只给编号或截断前缀），预筛会把真结果漏掉。
        for m in msgs:
            t = text_of(m)
            if t:
                CAPTURE.append({"role": m.get("role"), "text": t})
        # 诊断：记录每次请求的角色分布与是否有 tool 相关字段
        if os.environ.get("R118_DEBUG") == "1":
            with open("/tmp/r118-debug.jsonl", "a", encoding="utf-8") as f:
                f.write(json.dumps({
                    "n": len(msgs),
                    "roles": [m.get("role") for m in msgs],
                    "keys": [sorted(m.keys()) for m in msgs][:8],
                    "tool_msgs": [i for i, m in enumerate(msgs)
                                  if m.get("role") == "tool" or "tool_call_id" in m],
                    "types": [ (m.get("type") or m.get("role")) for m in msgs][:14],
                    "txt_lens": [len(text_of(m)) for m in msgs][:14],
                    "all_keys": [sorted(m.keys()) for m in msgs][:12],
                    "vendored": (json.dumps(req)[:0]),
                }, ensure_ascii=False) + "\n")
        import urllib.request
        ctype = "application/json"
        try:
            r = urllib.request.urlopen(urllib.request.Request(
                ENDPOINT + "/chat/completions", raw,
                {"Content-Type": "application/json"}), timeout=300)
            ctype = r.headers.get("Content-Type") or "application/json"
            body = r.read()
        except Exception as e:  # noqa: BLE001
            body = json.dumps({"error": {"message": str(e)}}).encode()
        # R119：上游可能是 SSE（dsh 要求 stream=true），保留其 Content-Type。
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        import urllib.request
        try:
            body = urllib.request.urlopen(ENDPOINT + "/models", timeout=60).read()
        except Exception:  # noqa: BLE001
            body = b'{"data":[]}'
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


def work_copy():
    w = tempfile.mkdtemp(prefix="r118w-")
    shutil.copytree(os.path.join(ROOT, "src"), os.path.join(w, "src"))
    return w


def setup_codex(h):
    d = os.path.join(h, ".codex")
    os.makedirs(d, mode=0o700, exist_ok=True)
    open(os.path.join(d, "config.toml"), "w").write(
        'model_provider = "local"\nmodel = "%s"\n[model_providers.local]\n'
        'name = "local"\nbase_url = "http://127.0.0.1:%d/v1"\n'
        'wire_api = "responses"\n' % (MODEL, PORT))
    json.dump({"OPENAI_API_KEY": "sk-local"}, open(os.path.join(d, "auth.json"), "w"))


def setup_opencode(h):
    d = os.path.join(h, ".config", "opencode")
    os.makedirs(d, mode=0o700, exist_ok=True)
    json.dump({"provider": {"local": {
        "npm": "@ai-sdk/openai-compatible", "name": "local",
        "options": {"baseURL": "http://127.0.0.1:%d/v1" % PORT, "apiKey": "sk-local"},
        "models": {MODEL: {"name": MODEL}}}}, "model": "local/" + MODEL},
        open(os.path.join(d, "opencode.json"), "w"))


def setup_grok(h):
    d = os.path.join(h, ".grok")
    os.makedirs(d, mode=0o700, exist_ok=True)
    open(os.path.join(d, "config.toml"), "w").write(
        '[model.local]\nmodel = "%s"\nbase_url = "http://127.0.0.1:%d/v1"\n'
        'name = "local"\napi_key = "sk-local"\ncontext_window = 200000\n'
        % (MODEL, PORT))


def setup_dsh(h):
    os.makedirs(os.path.join(h, ".dsh"), mode=0o700, exist_ok=True)
    open(os.path.join(h, "p.yaml"), "w").write("""- id: llm-deepseek
  config:
    baseURL: http://127.0.0.1:{adapter}/v1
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
""".format(adapter=ADAPTER_PORT, m=MODEL))


def products():
    return {
        "code888": (["%s/build/bin/code888" % ROOT, "--tools", "--profile",
                     "full-access", "analyze", "--local", "--provider",
                     "openai_compat", "--model", MODEL, "--effort", "low", "{p}"],
                    {"CODE888_HOME": "{home}/.code888",
                     "CODE888_SECRETS_BACKEND": "file",
                     "CODE888_OPENAI_API_KEY": "sk-local",
                     "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:%d/v1" % PORT},
                    None),
        "opencode": (["opencode", "run", "{p}"], {}, setup_opencode),
        "codex": (["codex", "exec", "--skip-git-repo-check", "{p}"],
                  {"CODEX_HOME": "{home}/.codex"}, setup_codex),
        "dsh": (["dsh", "--from-default-profile", "headless", "--profile", "r118",
                 "--patch", "{home}/p.yaml", "{p}"],
                {"DSH_HOME": "{home}/.dsh", "DEEPSEEK_API_KEY": "sk-local"}, setup_dsh),
        "grok": (["grok", "--always-approve", "--model", "local", "-p", "{p}"],
                 {}, setup_grok),
    }


def measure(text):
    lines = text.splitlines()
    first = lines[0] if lines else ""
    last = lines[-1] if lines else ""
    import re
    return {
        "chars": len(text),
        "lines": len(lines),
        "head_ok": first.strip().startswith("unit "),
        "tail_ok": last.strip().startswith("end."),
        "has_lineno": bool(re.search(r"(?m)^\s*\d+[:\t|]", text)),
        "has_more_hint": bool(re.search(
            r"truncat|more lines|continue reading|offset|re-?read|more results|"
            r"还有|已截断|省略", text, re.I)),
    }


PROMPT = ("Read the file %s in full, then summarize in one sentence what its "
          "interface section declares." % TARGET)


def main():
    only = None
    if "--only" in sys.argv:
        only = set(sys.argv[sys.argv.index("--only") + 1].split(","))
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    # dsh 说 Anthropic Messages，需要转接层：它把 /v1/messages 翻成
    # chat/completions 再打本代理，于是 dsh 的工具结果也能被量到。
    adapter = None
    if shutil.which("dsh") and (not only or "dsh" in only):
        aenv = dict(os.environ)
        aenv["ADAPTER_UPSTREAM"] = "http://127.0.0.1:%d" % PORT
        aenv["ADAPTER_MODEL"] = MODEL
        adapter = subprocess.Popen(
            [sys.executable, os.path.join(ROOT, "e2e/protocol_adapter.py"),
             str(ADAPTER_PORT)],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=aenv)
        import time
        time.sleep(2)
    print("model=%s target=%s proxy=%d adapter=%s\n"
          % (MODEL, TARGET, PORT, "on" if adapter else "off"))
    rows = []
    try:
        for name, (argv, envx, setup) in products().items():
            if only and name not in only:
                continue
            if shutil.which(argv[0]) is None and not argv[0].startswith("/"):
                print("%-9s SKIP (not installed)" % name)
                continue
            work = work_copy()
            home = tempfile.mkdtemp(prefix="r118h-")
            try:
                if setup:
                    setup(home)
                env = {k: v for k, v in os.environ.items()
                       if not k.startswith("CODE888_")}
                env["HOME"] = home
                env.update({k: v.replace("{home}", home) for k, v in envx.items()})
                del CAPTURE[:]
                REQCOUNT[:] = [0]
                try:
                    pr = subprocess.run([a.replace("{p}", PROMPT) for a in argv],
                                        capture_output=True, text=True, env=env,
                                        cwd=work, timeout=1500,
                                        stdin=subprocess.DEVNULL)
                    if os.environ.get("R118_DEBUG") == "1":
                        print("   [%s] rc=%d out=%r"
                              % (name, pr.returncode,
                                 ((pr.stdout or "") + (pr.stderr or ""))[-260:]))
                except subprocess.TimeoutExpired:
                    print("   [%s] TIMEOUT" % name)
                if os.environ.get("R118_DEBUG") == "1":
                    print("   [%s] 输出尾: %r" % (name, (p_obj.stdout or "")[-300:] if False else ""))
                # 取最长的那个"带目标文件"的消息体 = 工具结果
                print("%-9s 请求数=%d 捕获消息=%d" % (name, REQCOUNT[0], len(CAPTURE)))
                for c in sorted(CAPTURE, key=lambda c: -len(c["text"]))[:5]:
                    print("   role=%-9s len=%-6d head=%r" % (c["role"], len(c["text"]), c["text"][:60]))
                # 工具结果 = 最长的、且看起来像源码的那条（含 unit/end. 或大量行）
                # R119：不再要求出现 "unit "——dsh 把内容包进 <path>/<content>，
                # 首行是注释而非 unit。
                cands = [c for c in CAPTURE
                         if len(c["text"]) > 500
                         and ("code888" in c["text"] or "unit " in c["text"])]
                best = max(cands, key=lambda c: len(c["text"])) if cands else None
                if best is None:
                    print("%-9s 未捕获到工具结果（该家可能没读文件）" % name)
                    rows.append((name, None))
                    continue
                m = measure(best["text"])
                rows.append((name, m))
                print("%-9s role=%-6s chars=%-7d lines=%-6d head=%-5s tail=%-5s "
                      "lineno=%-5s more=%s"
                      % (name, best["role"], m["chars"], m["lines"],
                         m["head_ok"], m["tail_ok"], m["has_lineno"],
                         m["more_hint"] if "more_hint" in m else m["has_more_hint"]))
            finally:
                shutil.rmtree(work, ignore_errors=True)
                shutil.rmtree(home, ignore_errors=True)
    finally:
        if adapter:
            adapter.terminate()
        srv.shutdown()
        srv.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
