#!/usr/bin/env python3
"""一个可执行的 `ollama` 替身：只为验证「已装未启动 → 自动拉起」这条路径。

为什么需要它：code888 的自动拉起只做一件事——在 PATH 上找到名为 `ollama`
的可执行文件，然后执行 `ollama serve`，再等 11434 可用。真 ollama 的其余
行为（模型管理、下载）与这条路径无关。

真 ollama 未安装时（本机 github 资产已是 .tar.zst，不再提供安装脚本所取的
.tgz），这是唯一能验证该路径且不往用户机器装 1.7GB 二进制的办法。

**边界**：它证明 code888 会去找、会去起、会等端口、会说明。它不证明与
某个具体 ollama 版本兼容。
"""
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 11434
MODEL = "ollama-standin-model"
REPLY = "PONG"


class H(BaseHTTPRequestHandler):
    def _send(self, code, payload):
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path.startswith("/api/tags"):
            self._send(200, {"models": [{"name": MODEL, "model": MODEL}]})
        elif self.path.startswith("/v1/models"):
            self._send(200, {"object": "list",
                             "data": [{"id": MODEL, "object": "model"}]})
        else:
            self._send(404, {"error": "not found"})

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n:
            self.rfile.read(n)
        if self.path.startswith("/v1/chat/completions"):
            self._send(200, {
                "id": "chatcmpl-standin", "object": "chat.completion",
                "model": MODEL,
                "choices": [{"index": 0,
                             "message": {"role": "assistant", "content": REPLY},
                             "finish_reason": "stop"}],
                "usage": {"prompt_tokens": 8, "completion_tokens": 1,
                          "total_tokens": 9}})
        else:
            self._send(404, {"error": "not found"})

    def log_message(self, *a):
        pass


def main():
    args = sys.argv[1:]
    if not args or args[0] != "serve":
        # 真 ollama 不带参数会进交互式 REPL；替身只支持 serve。
        print("usage: ollama serve", file=sys.stderr)
        return 2
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), H)
    print("standin ollama listening on %d" % PORT, flush=True)
    srv.serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main())
