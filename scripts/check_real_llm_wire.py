#!/usr/bin/env python3
# R-B1 — 真 LLM wire 端到端门（0.2 北极星「真实使用驱动」第一块可执行证据）
#
# 为什么：0.1.0 全部验收（accept-0.1.0 / accept-real-chain / R-A5 正向门 / 发布门）
# 走的都是 fake provider 或 replay fixture —— 它们**绕过整个真 provider 适配器**
# （HTTP 出站、SSE 解析、tool_calls 折叠、错误分类）。四家（codex / opencode /
# grok-build / deepseek-harness）是每天被真人用真 LLM 跑真任务的产品；
# 本仓此前没有一条门证明「真 provider 链路真的能干活」。
#
# 本门在**零公网、零真 API key** 的硬约束下把「真实使用」推到物理极限：
#   本地 mock LLM server（Python stdlib http.server，绑 127.0.0.1 随机端口）吐
#   **真 OpenAI SSE**（tool_calls 分两片 + finish_reason=tool_calls + [DONE]）；
#   daemon `--provider openai_compat` 经
#     CODE888_OPENAI_API_KEY=<dummy> + CODE888_OPENAI_BASE_URL=http://127.0.0.1:P/v1
#     + CODE888_OPENAI_STREAM=1
#   走真 `TOpenAICompatProvider` → DefaultLLMTransport → 真 HTTP POST
#   `/v1/chat/completions`（Authorization: Bearer + Content-Type: application/json）
#   → 真 ParseOpenAISSE → 真 FoldStreamDeltas → tool_use → breakpoint 命中 →
#   decide --approve → WriteFile **真写 PROOF.txt** → 读回断言。
#   这就是「只差一把真钥匙」的可执行证据：换 BASE_URL 到真厂 + 换真 key 即生产链路。
#
# 三条腿：
#   1) 正向：真 HTTP + 真 SSE tool_calls → 请求确实到达 mock、头正确 → 工具真写盘读回
#   2) 负控 NEG1：SSE 只回纯文本（无 tool_use）→ 不写盘（证明写盘来自工具而非兜底）
#   3) 负控 NEG2：decide --deny → 断点拒绝、不写盘
#   另：无 key（CODE888_OPENAI_API_KEY 不设）→ ResolveNamedProvider fail-closed，
#       daemon 首轮 turn 报缺 key 且零 HTTP 请求（装配层负控，见 _leg_no_key）
#
# 诚实边界：mock 是本地进程、非真实模型；本门证明的是「真 provider 适配器 +
# 真 wire + 真工具面」全链路可跑，不是「真模型智能」。真实 LLM 任务仍需一把真
# key + 真人反馈（0.2 后继）。恒定 SSE 靠 turn/cancel 收敛（不 SIGKILL）。
#
# 用法: python3 scripts/check_real_llm_wire.py [--bin build/bin/code888]
# 退出: 0 三条腿全绿 / 1 断言失败 / 2 基建错误
import argparse
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

_HERE = os.path.dirname(os.path.abspath(__file__))
# 脚本在临时 cwd 下执行，默认 --bin 必须是绝对路径
_ROOT = os.path.dirname(_HERE)
for _p in (_HERE, os.path.join(os.getcwd(), "scripts"),
           os.path.join(_ROOT, "scripts")):
    if os.path.exists(os.path.join(_p, "check_server_e2e.py")):
        sys.path.insert(0, _p)
        break
import check_server_e2e as E  # noqa: E402

PROOF_NAME = "PROOF.txt"
PROOF_CONTENT = "REAL_LLM_WROTE_THIS"
SESSION = "s1"
BP_ID = "bp1"
DUMMY_KEY = "sk-local-mock-not-a-real-key"


def _free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def _sse_tool_calls(log):
    """返回 handler 类：真 OpenAI SSE（tool_calls 分片），记录每次请求。"""
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_POST(self):
            n = int(self.headers.get("Content-Length", "0"))
            body = self.rfile.read(n)
            log.append({
                "path": self.path,
                "auth": self.headers.get("Authorization", ""),
                "ctype": self.headers.get("Content-Type", ""),
                "body": body.decode(errors="replace"),
            })
            tool_args = json.dumps({"path": PROOF_NAME,
                                    "content": PROOF_CONTENT})
            frames = [
                {"choices": [{"delta": {"tool_calls": [
                    {"index": 0, "id": "call_real1", "type": "function",
                     "function": {"name": "WriteFile",
                                  "arguments": tool_args[:12]}}]}}]},
                {"choices": [{"delta": {"tool_calls": [
                    {"index": 0, "function": {"arguments": tool_args[12:]}}]}}]},
                {"choices": [{"delta": {}, "finish_reason": "tool_calls"}]},
            ]
            payload = b"".join(
                b"data: " + json.dumps(f).encode() + b"\n\n" for f in frames
            ) + b"data: [DONE]\n\n"
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            self.wfile.flush()
    return H


def _sse_text_only(log):
    """返回 handler 类：真 OpenAI SSE 但只回纯文本（无 tool_use）。"""
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_POST(self):
            n = int(self.headers.get("Content-Length", "0"))
            body = self.rfile.read(n)
            log.append({"path": self.path,
                        "auth": self.headers.get("Authorization", ""),
                        "ctype": self.headers.get("Content-Type", ""),
                        "body": body.decode(errors="replace")})
            frames = [
                {"choices": [{"delta": {"content": "just-a-text-reply"}}]},
                {"choices": [{"delta": {}, "finish_reason": "stop"}]},
            ]
            payload = b"".join(
                b"data: " + json.dumps(f).encode() + b"\n\n" for f in frames
            ) + b"data: [DONE]\n\n"
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            self.wfile.flush()
    return H


def _leg(bin_path, tag, sse_factory, approve, expect_http, expect_write):
    """一条腿：起 mock LLM server + daemon，跑 turn，返回 (ok, detail)。"""
    home = tempfile.mkdtemp(prefix="rb1wire-")
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, exist_ok=True)
    os.chmod(cfg, 0o700)
    with open(os.path.join(cfg, "config.toml"), "w", encoding="utf-8") as f:
        f.write('permission.profile = "full-access"\n')
    proof = os.path.join(home, PROOF_NAME)
    port = _free_port()
    log = []
    srv = HTTPServer(("127.0.0.1", port), sse_factory(log))
    th = threading.Thread(target=srv.serve_forever, daemon=True)
    th.start()
    sock = os.path.join(cfg, "codeServer888.sock")
    env = dict(os.environ)
    env["HOME"] = home
    env["CODE888_HOME"] = cfg
    env["CODE888_OPENAI_API_KEY"] = DUMMY_KEY
    env["CODE888_OPENAI_BASE_URL"] = "http://127.0.0.1:%d/v1" % port
    env["CODE888_OPENAI_STREAM"] = "1"
    p = None
    c = None
    try:
        p = subprocess.Popen(
            [bin_path, "server", "daemon", "--uds", sock, "--tools",
             "--provider", "openai_compat"],
            stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env=env)
        assert E.wait_sock(sock), "daemon socket never appeared"
        tok = open(os.path.join(cfg, "server.auth")).read().strip()
        assert tok, "server.auth token missing"
        c = E.RpcClient(sock)
        r = c.rpc("code888/auth", {"token": tok})
        assert '"result":null' in r, f"auth failed: {r[:160]}"
        r = c.rpc("initialize")
        assert "capabilities" in r, f"initialize failed: {r[:160]}"
        r = c.rpc("code888/session/create",
                  {"id": SESSION, "root": home}, want=2)
        assert '"result":{"id":"' + SESSION + '"' in r, \
            f"create failed: {r[:160]}"
        r = c.rpc("code888/breakpoint/set",
                  {"sessionId": SESSION, "id": BP_ID, "tool": "WriteFile"})
        assert '"ok":true' in r, f"breakpoint/set failed: {r[:160]}"

        tid = c.id + 1
        c.s.sendall(E.frame(json.dumps(
            {"jsonrpc": "2.0", "id": tid, "method": "code888/turn/run",
             "params": {"sessionId": SESSION, "text": "write proof"}})))
        c.id = tid

        # 断点命中 → decide（覆盖 PushHit 竞态；text-only 腿不会命中，
        # 发几次 expired 属预期，不影响「不写盘」断言）
        won = False
        if expect_write:
            for _ in range(30):
                time.sleep(0.3)
                r = c.rpc("code888/breakpoint/decide",
                          {"sessionId": SESSION, "id": BP_ID,
                           "approved": approve}, want=1)
                if '"first":true' in r or '"ok":true' in r:
                    won = True
                    break

        time.sleep(1.5)
        exists = os.path.exists(proof)
        content = open(proof, encoding="utf-8").read().strip() if exists else ""

        c.rpc("code888/turn/cancel", {"sessionId": SESSION}, want=1)
        time.sleep(0.3)
        c.rpc("code888/control/shutdown")
        c.close(); c = None
        # 关停耗时实测在 0.01s–8s 间波动（同机同二进制，见 findings R73）：
        # 只报 rc=-9 无法区分「超时」与「崩溃」。这里给出真实耗时与 daemon
        # stderr 尾部，让下一次偶发失败自带证据，而不是只给一个 -9。
        t_shut = time.time()
        rc = E.wait_exit(p)
        shut_s = time.time() - t_shut
        tail = E.drain_stderr(p)
        p = None
        assert rc == 0, (
            "daemon shutdown rc=%s after %.1fs (limit 10s)%s%s"
            % (rc, shut_s,
               ("; " + E.LAST_EXIT_DIAG) if rc == -9 and E.LAST_EXIT_DIAG else "",
               (": " + tail) if tail else ""))

        # 正向：真 HTTP 请求确实到达 + wire 形状正确 + 真写盘读回
        if expect_http:
            assert log, "NO real HTTP request reached mock LLM server"
            first = log[0]
            assert first["path"].endswith("/chat/completions"), \
                f"wrong wire path: {first['path']}"
            assert first["auth"] == "Bearer " + DUMMY_KEY, \
                f"Authorization header wrong: {first['auth']!r}"
            assert first["ctype"] == "application/json", \
                f"Content-Type wrong: {first['ctype']!r}"
            assert '"model"' in first["body"] and '"messages"' in first["body"], \
                "outbound body missing model/messages"
        if expect_write:
            assert won, "breakpoint decide never won (no tool_use from SSE)"
            assert exists, "PROOF.txt NOT written (real wire leg failed)"
            assert content == PROOF_CONTENT, f"PROOF content wrong: {content!r}"
            return True, (f"{len(log)} real HTTP requests, Bearer+JSON wire OK, "
                          f"WriteFile really wrote '{content}', "
                          f"shutdown rc=0 in {shut_s:.1f}s")
        assert not exists, \
            f"PROOF.txt must NOT be written ({tag}); content={content!r}"
        return True, (f"PROOF absent (fail-closed), {len(log)} HTTP requests, "
                      f"shutdown rc=0 in {shut_s:.1f}s")
    except AssertionError as ex:
        return False, str(ex)
    finally:
        srv.shutdown()
        if c is not None:
            try:
                c.close()
            except Exception:
                pass
        if p is not None:
            if p.poll() is None:
                p.kill()
            p.wait(timeout=5)
        shutil.rmtree(home, ignore_errors=True)


def _leg_no_key(bin_path):
    """装配层负控：不设 CODE888_OPENAI_API_KEY → fail-closed、零 HTTP 请求。"""
    home = tempfile.mkdtemp(prefix="rb1nokey-")
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, exist_ok=True)
    os.chmod(cfg, 0o700)
    port = _free_port()
    log = []
    srv = HTTPServer(("127.0.0.1", port), _sse_tool_calls(log))
    th = threading.Thread(target=srv.serve_forever, daemon=True)
    th.start()
    sock = os.path.join(cfg, "codeServer888.sock")
    env = dict(os.environ)
    env["HOME"] = home
    env["CODE888_HOME"] = cfg
    env.pop("CODE888_OPENAI_API_KEY", None)  # 关键：不设
    env["CODE888_OPENAI_BASE_URL"] = "http://127.0.0.1:%d/v1" % port
    env["CODE888_OPENAI_STREAM"] = "1"
    p = None
    c = None
    try:
        p = subprocess.Popen(
            [bin_path, "server", "daemon", "--uds", sock, "--tools",
             "--provider", "openai_compat"],
            stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env=env)
        assert E.wait_sock(sock), "no sock"
        tok = open(os.path.join(cfg, "server.auth")).read().strip()
        c = E.RpcClient(sock)
        c.rpc("code888/auth", {"token": tok})
        c.rpc("initialize")
        c.rpc("code888/session/create",
              {"id": SESSION, "root": home}, want=2)
        r = c.rpc("code888/turn/run",
                  {"sessionId": SESSION, "text": "hello"}, want=1)
        # fail-closed：turn 报错（缺 key），且 mock server 零请求
        assert ("error" in r or "requires CODE888_OPENAI_API_KEY" in r), \
            f"missing key should fail-closed at turn: {r[:200]}"
        assert not log, \
            f"no-key leg must NOT send any HTTP request, got {len(log)}"
        c.rpc("code888/control/shutdown"); c.close(); c = None
        t_shut = time.time()
        rc = E.wait_exit(p)
        shut_s = time.time() - t_shut
        tail = E.drain_stderr(p)
        p = None
        assert rc == 0, ("shutdown rc=%s after %.1fs (limit 10s)%s"
                         % (rc, shut_s, (": " + tail) if tail else ""))
        return True, ("no-key -> fail-closed at turn, zero HTTP requests, "
                      "shutdown rc=0 in %.1fs" % shut_s)
    except AssertionError as ex:
        return False, str(ex)
    finally:
        srv.shutdown()
        if c is not None:
            try:
                c.close()
            except Exception:
                pass
        if p is not None:
            if p.poll() is None:
                p.kill()
            p.wait(timeout=5)
        shutil.rmtree(home, ignore_errors=True)


def run(bin_path: str) -> int:
    ok = True
    legs = [
        ("POS", _sse_tool_calls, True, True, True,
         "real openai_compat HTTP+SSE -> tool_calls -> WriteFile really writes"),
        ("NEG1", _sse_text_only, True, True, False,
         "text-only SSE (no tool_use) -> no write"),
        ("NEG2", _sse_tool_calls, False, True, False,
         "decide --deny -> no write"),
    ]
    for tag, factory, approve, expect_http, expect_write, desc in legs:
        good, detail = _leg(bin_path, tag, factory, approve,
                            expect_http, expect_write)
        print(("PASS" if good else "FAIL") + f" [{tag}]: {desc} — {detail}")
        ok = ok and good
    good, detail = _leg_no_key(bin_path)
    print(("PASS" if good else "FAIL") +
          f" [NEG3]: no API key -> fail-closed, zero HTTP — {detail}")
    ok = ok and good
    if ok:
        print("PASS: real LLM wire is a proven product capability "
              "(HTTP + SSE + tool_calls + tool write, 3 negative controls)")
    else:
        print("FAIL: real-LLM-wire gate")
    return 0 if ok else 1


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin",
                    default=os.path.join(_ROOT, "build", "bin", "code888"))
    a = ap.parse_args()
    sys.exit(run(a.bin))
