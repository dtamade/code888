#!/usr/bin/env python3
# R-B5 — L3 真实使用门：真 tmux TUI + 真编码任务 + 工具真写盘
#
# 为什么：R-B4 证明 bare/TUI 入口吃 config 自动装配，但那是本地 mock + 单句
# 回显。R-B5 是 code888 第一次「像真人一样用」：起真 tmux 会话 → 真 TUI →
# 下真编码任务 → 真 LLM 调 WriteFile → 文件真出现 → /quit 干净退出。
# 2026-11-11 手工实证（真端点 + 活流 + 信任档位确认）见 docs/plans/ROADMAP.md
# §0 与 progress.md R-B5 轮次；本门把场景固化为可回归证据。
#
# 纪律（AGENTS.md「默认公网 LLM 当 CI 门测」禁令）：
#   * 本门默认走**本地 mock LLM server**（零公网零真 key），不挂 test-full-inner、
#     不进 release-check；只作 `FULL=1 make check-tui-real-use` 可选手动门。
#   * `--real` 才用用户本机 `~/.code888/config.toml` + key_file 的真端点
#     （一次性手工实证用，绝不进 CI）。
#
# 安全语义（真实使用抓到的事实，非缺陷）：TUI 默认 read-only 会让 WriteFile
# 被拒；门显式写 `permission.profile = "full-access"` 并在启动时送 `y` 确认
# （ResolveTrustedProfileOverride / launch.policy.pas），复现真人授权路径。
#
# 用法: python3 scripts/check_tui_real_use.py [--bin ...] [--real]
# 退出: 0 全绿 / 1 断言失败 / 2 基建错误
import argparse
import os
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

BIN_DEFAULT = "build/bin/code888"
PROOF_NAME = "hello.txt"
PROOF_CONTENT = "HELLO_FROM_REAL_LLM"
DUMMY_KEY = "sk-rb5-dummy"

# 真 Tencent 兼容非流式响应：直接发 tool_calls 让模型「决定」写文件
def _tool_body(content, name=PROOF_NAME):
    import json
    args = json.dumps({"path": name, "content": content})
    return json.dumps({"choices": [{
        "message": {"role": "assistant", "content": "",
                    "tool_calls": [{"id": "call_rb5", "type": "function",
                                   "function": {"name": "WriteFile",
                                                "arguments": args}}]},
        "finish_reason": "tool_calls"}],
        "usage": {"prompt_tokens": 1, "completion_tokens": 1,
                  "total_tokens": 2}}).encode()


def _sh(args, **kw):
    return subprocess.run(args, capture_output=True, text=True, timeout=60, **kw)


def _free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def run(bin_path: str, real: bool) -> int:
    if _sh(["tmux", "-V"]).returncode != 0:
        print("FAIL: tmux required")
        return 2
    home = tempfile.mkdtemp(prefix="rb5gate-")
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg)
    os.chmod(home, 0o700); os.chmod(cfg, 0o700)
    work = tempfile.mkdtemp(prefix="rb5gate-work-")
    sess = "rb5gate" + str(os.getpid())
    log = []
    srv = None
    th = None

    if real:
        # 手工实证：复制用户本机真端点配置 + key（不打印 key）
        u = os.path.expanduser("~/.code888")
        shutil.copy(os.path.join(u, "provider.key"), os.path.join(cfg, "provider.key"))
        os.chmod(os.path.join(cfg, "provider.key"), 0o600)
        base = ""  # 由 config.toml 原样带走
        with open(os.path.join(u, "config.toml"), encoding="utf-8") as f:
            cfgtext = f.read()
    else:
        # 本地 mock：真 Tencent 兼容 tool_calls 响应
        port = _free_port()
        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass
            def do_POST(self):
                n = int(self.headers.get("Content-Length", "0"))
                self.rfile.read(n)
                log.append({"path": self.path,
                            "auth": self.headers.get("Authorization", "")})
                body = _tool_body(PROOF_CONTENT)
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers(); self.wfile.write(body)
        srv = HTTPServer(("127.0.0.1", port), H)
        th = threading.Thread(target=srv.serve_forever, daemon=True)
        th.start()
        keyfile = os.path.join(cfg, "provider.key")
        with open(keyfile, "w", encoding="utf-8") as f:
            f.write(DUMMY_KEY)
        os.chmod(keyfile, 0o600)
        cfgtext = ('provider.base_url = "http://127.0.0.1:%d/v1"\n' % port +
                   'provider.key_file = "%s"\n' % keyfile +
                   'provider.model = "rb5-model"\n'
                   'provider.stream = "0"\n')
    # 真人授权路径：信任档位（启动需交互确认 y）
    cfgtext += 'permission.profile = "full-access"\n'
    with open(os.path.join(cfg, "config.toml"), "w", encoding="utf-8") as f:
        f.write(cfgtext)

    # 包装脚本：继承完整 env（TUI 需 tmux/terminfo/LANG 等），只覆盖
    # HOME/CODE888_HOME 并剥掉 CODE888_* provider env（确保装配只来自 config）。
    # 不用 `env A=... B=...` 展开整个环境（命令过长/引号易碎）。
    wrapper = os.path.join(home, "launch.sh")
    lines = ["#!/bin/sh"]
    for k in ("HOME", "CODE888_HOME", "CODE888_PROVIDER",
              "CODE888_OPENAI_API_KEY", "CODE888_OPENAI_BASE_URL",
              "CODE888_OPENAI_MODEL", "CODE888_OPENAI_STREAM",
              "CODE888_CLAUDE_API_KEY", "CODE888_GEMINI_API_KEY",
              "CODE888_GROK_API_KEY"):
        lines.append(f"unset {k}")
    lines.append(f"export HOME={shlex.quote(home)}")
    lines.append(f"export CODE888_HOME={shlex.quote(cfg)}")
    lines.append('export TERM=xterm-256color')
    lines.append(f"exec {shlex.quote(os.path.abspath(bin_path))} tui")
    with open(wrapper, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    os.chmod(wrapper, 0o700)
    # 关键：不重定向 stdout —— tmux pane 就是 TTY
    cmd = wrapper

    ok = False
    try:
        _sh(["tmux", "kill-session", "-t", sess])
        r = _sh(["tmux", "new-session", "-d", "-c", work, "-x", "120",
                 "-y", "40", "-s", sess, cmd])
        assert r.returncode == 0, f"tmux new-session failed: {r.stderr[:160]}"
        # 启动信任档位确认：等提示 → 送 y
        confirmed = False
        for _ in range(10):
            time.sleep(1)
            c = _sh(["tmux", "capture-pane", "-p", "-t", sess,
                     "-S", "-30"]).stdout
            if "permission.profile" in c or "信任档" in c:
                _sh(["tmux", "send-keys", "-l", "-t", sess, "y"])
                time.sleep(0.2)
                _sh(["tmux", "send-keys", "-t", sess, "Enter"])
                confirmed = True
                break
        time.sleep(6)
        boot = _sh(["tmux", "capture-pane", "-p", "-t", sess, "-S", "-30"]).stdout
        assert "[Idle]" in boot, "TUI did not reach Idle (boot screen missing)"
        # 下真编码任务
        task = ("Call the WriteFile tool exactly once with path " + PROOF_NAME +
                " and content " + PROOF_CONTENT + " (no spaces, no newline). "
                "Then reply DONE.")
        _sh(["tmux", "send-keys", "-l", "-t", sess, task])
        time.sleep(0.3)
        _sh(["tmux", "send-keys", "-t", sess, "Enter"])
        # 等工具真写盘
        proof = os.path.join(work, PROOF_NAME)
        deadline = time.time() + (240 if real else 60)
        while time.time() < deadline and not os.path.exists(proof):
            time.sleep(3)
        exists = os.path.exists(proof)
        content = open(proof).read().strip() if exists else ""
        final = _sh(["tmux", "capture-pane", "-p", "-t", sess, "-S", "-60"]).stdout
        assert exists, "PROOF NOT written by real TUI turn"
        assert content == PROOF_CONTENT, f"content wrong: {content!r}"
        if not real:
            assert log, "NO real HTTP request (config auto-assembly failed)"
            assert log[0]["path"].endswith("/chat/completions"), \
                f"wrong wire path: {log[0]['path']}"
            assert log[0]["auth"] == "Bearer " + DUMMY_KEY, \
                f"Authorization wrong: {log[0]['auth']!r}"
        # 干净退出
        _sh(["tmux", "send-keys", "-l", "-t", sess, "/quit"])
        time.sleep(0.3)
        _sh(["tmux", "send-keys", "-t", sess, "Enter"])
        time.sleep(3)
        alive = _sh(["tmux", "has-session", "-t", sess]).returncode == 0
        assert not alive, "TUI did not exit cleanly on /quit"
        mode = "REAL endpoint" if real else "local mock"
        print(f"PASS: real tmux TUI turn ({mode}) -> WriteFile really wrote "
              f"{PROOF_NAME}={PROOF_CONTENT}; trusted profile confirmed="
              f"{confirmed}; clean /quit")
        ok = True
    except AssertionError as ex:
        print(f"FAIL: {ex}")
        print("--- final screen ---")
        try:
            print(_sh(["tmux", "capture-pane", "-p", "-t", sess,
                       "-S", "-60"]).stdout[-1200:])
        except Exception:
            pass
    finally:
        _sh(["tmux", "kill-session", "-t", sess])
        if srv:
            srv.shutdown()
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)
    return 0 if ok else 1


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=BIN_DEFAULT)
    ap.add_argument("--real", action="store_true",
                    help="use ~/.code888 real endpoint (manual, never CI)")
    a = ap.parse_args()
    sys.exit(run(a.bin, a.real))
