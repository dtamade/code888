#!/usr/bin/env python3
# 长期机制第 1 轮 · 失败优先门：工具失败/权限拒的「可见且可操作」
#
# 真机复现（R-B5）：真 tmux TUI 里工具被 read-only 拒，模型刷 150s reasoning，
# 真人盯屏只看到一片 thinking，看不出「被拒了、要授权」。
# 本门用本地 mock 确定性复现：tool_calls 指向必失败路径 → 工具返回 error
# → 再灌长文本流冲屏 → 断言**当前 tmux 屏**仍常驻：
#   ① 具名失败原因（error/denied/read-only/failed 之一 + 具体文案）
#   ② 下一步可执行动作（授权/permission/确认/profile 之一）
#
# 判据来自四家对照（docs/plans/PLAN-realuse-longterm.md §2.3）：
# opencode 的 toast 会消失、codex 的失败块会滚走；本仓若做到「常驻 + 可证」
# 即超越。本门在实现前应当**红**（现状 = thinking 淹没），红即证明问题真实。
#
# 零公网零真 key、隔离 HOME/工作目录即时清理；不挂 CI（PTY 依赖）。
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

BIN = "build/bin/code888"
DUMMY_KEY = "sk-realuse-dummy"


def _sh(a, **kw):
    return subprocess.run(a, capture_output=True, text=True, timeout=60, **kw)


def _free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]; s.close(); return p


def _bodies():
    import json
    # 第一 turn：tool_calls 指向必失败（越界路径）→ 工具层返回 error
    call = {"id": "call_fail", "type": "function",
            "function": {"name": "WriteFile",
                         "arguments": json.dumps(
                             {"path": "../outside.txt", "content": "x"})}}
    bad = json.dumps({
        "choices": [{"message": {
            "role": "assistant", "content": "", "tool_calls": [call]},
            "finish_reason": "tool_calls"}]}).encode()
    # 后续 turn：长文本流冲屏（模拟 reasoning/续答把失败块滚走）
    long = json.dumps({
        "choices": [{"message": {
            "role": "assistant",
            "content": "REASONING_FLOOD " * 80 + "\n" + "still thinking " * 60},
            "finish_reason": "stop"}]}).encode()
    return bad, long


def main():
    if _sh(["tmux", "-V"]).returncode != 0:
        print("SKIP: tmux required"); return 2
    bad, long = _bodies()
    port = _free_port()
    state = {"n": 0}
    log = []

    class H(BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def do_POST(self):
            n = int(self.headers.get("Content-Length", "0"))
            self.rfile.read(n)
            log.append(self.path)
            body = bad if state["n"] == 0 else long
            state["n"] += 1
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers(); self.wfile.write(body)

    srv = HTTPServer(("127.0.0.1", port), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    home = tempfile.mkdtemp(prefix="realuse-r1-")
    cfg = os.path.join(home, ".code888"); os.makedirs(cfg)
    os.chmod(home, 0o700); os.chmod(cfg, 0o700)
    kf = os.path.join(cfg, "provider.key")
    open(kf, "w").write(DUMMY_KEY); os.chmod(kf, 0o600)
    # read-only（默认）即可让 WriteFile 失败，无需确认
    open(os.path.join(cfg, "config.toml"), "w").write(
        'provider.base_url = "http://127.0.0.1:%d/v1"\n' % port +
        'provider.key_file = "%s"\n' % kf +
        'provider.model = "m"\nprovider.stream = "0"\n')
    work = tempfile.mkdtemp(prefix="realuse-r1-work-")
    wrapper = os.path.join(home, "launch.sh")
    with open(wrapper, "w") as f:
        f.write("#!/bin/sh\n")
        for k in ("HOME", "CODE888_HOME", "CODE888_PROVIDER",
                  "CODE888_OPENAI_API_KEY", "CODE888_OPENAI_BASE_URL",
                  "CODE888_OPENAI_MODEL", "CODE888_OPENAI_STREAM"):
            f.write(f"unset {k}\n")
        f.write(f"export HOME={shlex.quote(home)}\n")
        f.write(f"export CODE888_HOME={shlex.quote(cfg)}\n")
        f.write("export TERM=xterm-256color\n")
        f.write(f"exec {shlex.quote(os.path.abspath(BIN))} tui\n")
    os.chmod(wrapper, 0o700)
    sess = "realuser1" + str(os.getpid())
    screen_log = os.path.expanduser(
        "~/.cache/gotmp/opencode/realuse-r1-screen.txt")
    ok = False
    try:
        _sh(["tmux", "kill-session", "-t", sess])
        r = _sh(["tmux", "new-session", "-d", "-c", work, "-x", "120",
                 "-y", "40", "-s", sess, wrapper])
        assert r.returncode == 0, f"tmux new-session: {r.stderr[:160]}"
        time.sleep(6)
        boot = _sh(["tmux", "capture-pane", "-p", "-t", sess, "-S", "-40"]).stdout
        assert "[Idle]" in boot, "TUI did not reach Idle"
        # 第一 turn：触发工具失败
        _sh(["tmux", "send-keys", "-l", "-t", sess,
             "Write ../outside.txt now"])
        time.sleep(0.3); _sh(["tmux", "send-keys", "-t", sess, "Enter"])
        time.sleep(12)
        s1 = _sh(["tmux", "capture-pane", "-p", "-t", sess, "-S", "-60"]).stdout
        # 第二 turn：灌长文本把失败块冲出视口
        _sh(["tmux", "send-keys", "-l", "-t", sess, "continue"])
        time.sleep(0.3); _sh(["tmux", "send-keys", "-t", sess, "Enter"])
        time.sleep(10)
        s2 = _sh(["tmux", "capture-pane", "-p", "-t", sess, "-S", "-60"]).stdout
        with open(screen_log, "w", encoding="utf-8") as f:
            f.write("===== AFTER_FAIL =====\n" + s1 +
                    "\n===== AFTER_FLOOD =====\n" + s2 + "\n")
        # 判据：冲屏后当前屏仍常驻「具名原因」+「下一步动作」
        reason = any(x in s2.lower() for x in
                     ("error", "denied", "read-only", "failed", "outside",
                      "not trusted", "permission"))
        action = any(x in s2.lower() for x in
                     ("authorize", "permission", "confirm", "profile",
                      "approve", "授权", "确认", "/profile"))
        fail_reason = any(x in s1.lower() for x in
                          ("error", "denied", "read-only", "failed", "outside"))
        fail_action = any(x in s1.lower() for x in
                          ("action:", "authorize", "permission", "profile",
                           "confirm", "授权", "确认"))
        print("AFTER_FAIL_REASON_VISIBLE", fail_reason)
        print("AFTER_FAIL_ACTION_VISIBLE", fail_action)
        # R-B7（第 2 轮）：跨 turn 状态栏常驻——硬判据。
        # 后续 turn 长文本把视口占满后，失败 banner 必须仍在状态栏可见。
        print("AFTER_FLOOD_REASON_VISIBLE", reason)
        print("AFTER_FLOOD_ACTION_VISIBLE", action)
        print("HTTP_TURNS", len(log))
        assert fail_reason, "FAIL(round1): failure reason NOT visible on fail turn"
        assert fail_action, "FAIL(round1): next action NOT visible on fail turn"
        assert reason, "FAIL(round2): status-bar failure banner NOT persistent"
        assert action, "FAIL(round2): status-bar next action NOT persistent"
        print("PASS: failure reason + actionable next step stay visible "
              "in status bar after reasoning flood (R-B7)")
        ok = True
    except AssertionError as ex:
        print("RED (expected before fix):", ex)
    finally:
        _sh(["tmux", "kill-session", "-t", sess])
        srv.shutdown()
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
