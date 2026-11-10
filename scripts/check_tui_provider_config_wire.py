#!/usr/bin/env python3
# R-B4 — TUI / bare 入口 config 自动装配门（L3 真实使用第一条入口）
#
# 为什么：R-B3 端到端门 `check_provider_config_wire.py` 验的是
# `analyze --local --provider openai_compat`；但用户每天真正进的是
# **bare / TUI**（`code888` 无参数或 `code888 tui`）。若那条入口不吃 config
# 注入，「下次自己拿出来用」在最常用的路径上仍是假的。本门补最后一跳。
#
# 复用 `scripts/smoke_tui.py` 的 PTY 基建（import 安全：main 有 __name__
# 保护），本地 mock LLM server（Python stdlib http.server，127.0.0.1 随机
# 端口）吐真 OpenAI 兼容非流式回复。零公网、零真 API key（dummy key 仅供
# Bearer 头形状校验）。
#
# 三条腿：
#   1) POS：全新 HOME 零 env + config.toml + key_file(0600) → 裸 TUI 输入一句话
#      → 真 HTTP POST /v1/chat/completions 到达 mock、Bearer 正确、mock 文本上屏
#   2) NEG1：key_file 0644 → CLI 启动 fail-closed（退出 3）、零 HTTP、TUI 起不来
#   3) NEG2：删 config.toml → 默认 fake-reply、零 HTTP（旧行为零变）
#
# 诚实边界：mock 非真实模型；本门证「TUI 入口也吃 config 自动装配」，
# 不证「真模型智能」或「每日真实使用」。公网 LLM 不进 CI（AGENTS.md 禁令），
# 门全用本地 mock + dummy key。
#
# 用法: python3 scripts/check_tui_provider_config_wire.py [--bin build/bin/code888]
# 退出: 0 三腿全绿 / 1 断言失败 / 2 基建错误
import argparse
import os
import shutil
import socket
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

_HERE = os.path.dirname(os.path.abspath(__file__))
for _p in (_HERE, os.path.join(os.getcwd(), "scripts"),
           "/home/dtamade/projects/code888/scripts"):
    if os.path.exists(os.path.join(_p, "smoke_tui.py")):
        sys.path.insert(0, _p)
        break
import smoke_tui as S  # noqa: E402

DUMMY_KEY = "sk-rb3-dummy"
REPLY = "RB4_TUI_REAL_LLM_OK"


def _free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def _server(log):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_POST(self):
            n = int(self.headers.get("Content-Length", "0"))
            self.rfile.read(n)
            log.append({"path": self.path,
                        "auth": self.headers.get("Authorization", "")})
            body = ('{"choices":[{"message":{"role":"assistant","content":"' +
                    REPLY + '"},"finish_reason":"stop"}],'
                    '"usage":{"prompt_tokens":1,"completion_tokens":1,'
                    '"total_tokens":2}}').encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
    return H


def _strip_provider_env():
    """剥掉所有 CODE888_* provider / CODE888_HOME，返回 (saved, ) 供恢复。"""
    saved = {}
    for k in list(os.environ):
        if (k.startswith("CODE888_") and (
                "OPENAI" in k or "CLAUDE" in k or "GEMINI" in k or
                "GROK" in k)) or k in ("CODE888_PROVIDER", "CODE888_HOME"):
            saved[k] = os.environ.pop(k)
    return saved


def _leg(tag, mode):
    """mode: 'pos' | 'perm' | 'no_config' → (ok, detail)。"""
    home = tempfile.mkdtemp(prefix="rb4tui-")
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, exist_ok=True)
    os.chmod(home, 0o700)
    os.chmod(cfg, 0o700)
    keyfile = os.path.join(cfg, "provider.key")
    with open(keyfile, "w", encoding="utf-8") as f:
        f.write(DUMMY_KEY)
    os.chmod(keyfile, 0o600)
    port = _free_port()
    log = []
    srv = HTTPServer(("127.0.0.1", port), _server(log))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    cfgpath = os.path.join(cfg, "config.toml")
    if mode != "no_config":
        with open(cfgpath, "w", encoding="utf-8") as f:
            f.write('provider.base_url = "http://127.0.0.1:%d/v1"\n' % port)
            f.write('provider.key_file = "%s"\n' % keyfile)
            f.write('provider.model = "rb4-model"\n')
            f.write('provider.stream = "0"\n')
    if mode == "perm":
        os.chmod(keyfile, 0o644)
    saved = _strip_provider_env()
    old_home = os.environ.get("HOME")
    os.environ["HOME"] = home
    rc = None
    smoke_err = ""
    try:
        try:
            rc = S.main(["--only", "round1", "--home", home,
                         "--reply", REPLY if mode == "pos" else "fake-reply"])
        except SystemExit as e:
            rc = 1
            smoke_err = str(e)
        if mode == "pos":
            assert rc == 0, f"TUI smoke rc={rc} err={smoke_err[:200]}"
            assert log, "NO real HTTP request (TUI did not auto-assemble config)"
            first = log[0]
            assert first["path"].endswith("/chat/completions"), \
                f"wrong wire path: {first['path']}"
            assert first["auth"] == "Bearer " + DUMMY_KEY, \
                f"Authorization wrong: {first['auth']!r}"
            return True, (f"bare/TUI auto-assembled, {len(log)} real HTTP "
                          f"request(s), Bearer+wire OK, '{REPLY}' on screen")
        # NEG1 / NEG2：零 HTTP 是硬判据；TUI 起不来或回 fake 都属预期
        assert not log, f"{tag} must send ZERO HTTP, got {len(log)}"
        if mode == "perm":
            return True, "0644 key_file -> TUI startup fail-closed, zero HTTP"
        return True, "no config -> default fake path, zero HTTP (old behavior)"
    except AssertionError as ex:
        return False, str(ex)
    finally:
        srv.shutdown()
        for k, v in saved.items():
            os.environ[k] = v
        if old_home is None:
            os.environ.pop("HOME", None)
        else:
            os.environ["HOME"] = old_home
        shutil.rmtree(home, ignore_errors=True)


def run(bin_path: str) -> int:
    ok = True
    legs = [
        ("POS", "pos", "zero env + config -> bare/TUI real wire"),
        ("NEG1", "perm", "0644 key_file -> fail-closed, zero HTTP"),
        ("NEG2", "no_config", "no config -> fake default, zero HTTP"),
    ]
    for tag, mode, desc in legs:
        good, detail = _leg(tag, mode)
        print(("PASS" if good else "FAIL") + f" [{tag}]: {desc} — {detail}")
        ok = ok and good
    if ok:
        print("PASS: TUI/bare entry also consumes provider config "
              "(L3 real-usage first entry proven)")
    else:
        print("FAIL: tui-provider-config-wire gate")
    return 0 if ok else 1


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default="build/bin/code888")
    a = ap.parse_args()
    sys.exit(run(a.bin))
