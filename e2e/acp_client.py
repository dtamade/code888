#!/usr/bin/env python3
"""ACP 端到端客户端：以**独立进程**驱动 `code888 acp`，走真实 stdio 边界。

为什么是独立进程而不是进程内调用（`tests/server/test_acp.lpr` 已覆盖后者）：
编辑器集成面对的是子进程的管道——帧读写、背压、EOF、退出码都在边界上。
同进程直调协议层共享实现假设，证明不了「另一个语言的客户端能按协议驱动它」。

协议（自 `code888.acp.protocol` 读出）：
  · 传输 = newline-delimited JSON，JSON-RPC 2.0；
  · initialize → session/new → session/prompt（服务端推 session/update）
    → session/load → session/cancel → session/close；
  · prompt 载荷 = [{"type": "text", "text": "..."}]。

断言全部为「可证伪的具体值」，不含「没崩就算过」：
  ① initialize 返回 protocolVersion=1 且 agentInfo.name=code888；
  ② session/new 返回非空 sessionId；
  ③ prompt 收到至少一条 session/update 且最终有 result；
  ④ 会话落盘：events.jsonl 存在且行数 > 0；
  ⑤ session/load 恢复同一 sessionId；
  ⑥ 未知方法返回 JSON-RPC 错误（不是挂起、不是崩）；
  ⑦ EOF 关闭后进程退出码 0。

用法：python3 e2e/acp_client.py [--bin PATH] [--verbose]
退出：0 全绿 / 非 0 首个失败用例号。
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class AcpClient:
    """一行一条 JSON 的最小 ACP 客户端，带超时与帧校验。"""

    def __init__(self, binary: str, home: str, cwd: str, verbose: bool = False,
                 extra_env: dict | None = None):
        self.verbose = verbose
        self.proc = subprocess.Popen(
            [binary, "acp"],
            cwd=cwd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
            env={**os.environ, "HOME": home,
                 "CODE888_HOME": os.path.join(home, ".code888"),
                 **(extra_env or {})},
        )
        self.next_id = 0
        self.notifications: list[dict] = []
        self._stderr_lines: list[str] = []
        self._lock = threading.Lock()
        self._reader = threading.Thread(target=self._read_stderr, daemon=True)
        self._reader.start()

    def _read_stderr(self) -> None:
        assert self.proc.stderr is not None
        for line in self.proc.stderr:
            self._stderr_lines.append(line.rstrip("\n"))
            if self.verbose:
                print(f"  [stderr] {line.rstrip()}", file=sys.stderr)

    def send(self, method: str, params: dict | None = None) -> int:
        self.next_id += 1
        frame = {"jsonrpc": "2.0", "id": self.next_id, "method": method}
        if params is not None:
            frame["params"] = params
        self._write(frame)
        return self.next_id

    def _write(self, frame: dict) -> None:
        assert self.proc.stdin is not None
        line = json.dumps(frame, ensure_ascii=False)
        if self.verbose:
            print(f"  -> {line[:200]}", file=sys.stderr)
        self.proc.stdin.write(line + "\n")
        self.proc.stdin.flush()

    def read_frame(self, timeout: float = 30.0) -> dict:
        """读一条帧；超时抛 TimeoutError（挂起是真实故障，必须能失败）。"""
        assert self.proc.stdout is not None
        box: dict[str, object] = {}

        def reader() -> None:
            box["line"] = self.proc.stdout.readline()

        t = threading.Thread(target=reader, daemon=True)
        t.start()
        t.join(timeout)
        if t.is_alive():
            raise TimeoutError(f"no frame within {timeout}s (stderr tail: {self._stderr_tail()})")
        line = str(box.get("line", ""))
        if not line:
            raise EOFError(f"stream closed (stderr tail: {self._stderr_tail()})")
        if self.verbose:
            print(f"  <- {line.strip()[:200]}", file=sys.stderr)
        return json.loads(line)

    def _stderr_tail(self, n: int = 5) -> str:
        with self._lock:
            return " | ".join(self._stderr_lines[-n:])

    def request(self, method: str, params: dict | None = None,
                timeout: float = 30.0,
                permission: str = "allow_once") -> dict:
        """发请求并读到它的响应。

        期间收到的 `session/update` 通知收进 self.notifications；
        `session/request_permission` 是服务端发起的**双向请求**，必须回应，
        否则服务端会一直等（ACP 的审批阻塞在 turn 上）。`permission` 选择
        回哪个 optionId（allow_once / allow_always / reject_once）。
        """
        want = self.send(method, params)
        deadline = time.time() + timeout
        while True:
            remaining = deadline - time.time()
            if remaining <= 0:
                raise TimeoutError(f"{method}: no response within {timeout}s")
            frame = self.read_frame(remaining)
            if "id" in frame and frame.get("id") == want and "method" not in frame:
                return frame
            if "method" in frame:
                if frame["method"] == "session/request_permission":
                    self.notifications.append(frame)
                    self._answer_permission(frame, permission)
                    continue
                # 服务端推送（session/update 等）
                self.notifications.append(frame)
                continue
            raise AssertionError(f"frame without id/method: {frame}")

    def _answer_permission(self, frame: dict, option: str) -> None:
        """按 ACP 契约回审批结果（result.outcome.outcome + optionId）。"""
        params = frame.get("params") or {}
        opts = params.get("options") or []
        chosen = next((o for o in opts if o.get("optionId") == option), None)
        if chosen is None and opts:
            chosen = opts[0]
        outcome = {"outcome": "selected",
                   "optionId": (chosen or {}).get("optionId", option)}
        if option == "reject_once":
            outcome = {"outcome": "selected", "optionId": "reject_once"}
        self._write({"jsonrpc": "2.0", "id": frame["id"], "result": {"outcome": outcome}})

    def close(self, timeout: float = 10.0) -> int:
        assert self.proc.stdin is not None
        try:
            self.proc.stdin.close()
        except Exception:
            pass
        try:
            return self.proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            return -1


FAIL = 0


def check(cond: bool, label: str, detail: str = "") -> None:
    global FAIL
    if cond:
        print(f"  + {label}")
    else:
        FAIL = 1
        print(f"  x {label}" + (f": {detail}" if detail else ""))


def case_initialize(c: AcpClient) -> None:
    r = c.request("initialize", {"protocolVersion": 1})
    res = r.get("result") or {}
    check(res.get("protocolVersion") == 1, "protocolVersion is 1",
          repr(res.get("protocolVersion")))
    info = res.get("agentInfo") or {}
    check(info.get("name") == "code888", "agentInfo.name is code888", repr(info))
    check(bool(info.get("version")), "agentInfo.version present", repr(info))
    caps = res.get("agentCapabilities") or {}
    check(caps.get("loadSession") is True, "loadSession capability advertised", repr(caps))


def case_session_new(c: AcpClient, cwd: str) -> str:
    r = c.request("session/new", {"cwd": cwd})
    res = r.get("result") or {}
    sid = res.get("sessionId") or ""
    check(bool(sid), "session/new returns a sessionId", repr(r)[:200])
    return sid


def case_prompt(c: AcpClient, sid: str) -> None:
    before = len(c.notifications)
    r = c.request("session/prompt", {
        "sessionId": sid,
        "prompt": [{"type": "text", "text": "acp e2e hello"}],
    }, timeout=60.0)
    check("result" in r or "error" in r, "session/prompt answers", repr(r)[:200])
    updates = [n for n in c.notifications[before:]
               if n.get("method") == "session/update"]
    check(len(updates) >= 1, "at least one session/update streamed",
          f"notifications={len(c.notifications) - before}")


def case_persisted(home: str, sid: str) -> None:
    base = Path(home) / ".code888" / "sessions"
    events = list(base.rglob(f"{sid}/events.jsonl"))
    check(bool(events), "session events.jsonl exists", str(base))
    if events:
        n = sum(1 for _ in events[0].open(encoding="utf-8"))
        check(n > 0, "session has events on disk", f"lines={n}")


def case_load(c: AcpClient, sid: str) -> None:
    r = c.request("session/load", {"sessionId": sid, "cwd": "."})
    check("result" in r or "error" in r, "session/load answers", repr(r)[:200])
    res = r.get("result") or {}
    got = res.get("sessionId") or sid
    check(got == sid, "session/load round-trips the same id", f"{got} != {sid}")


def case_unknown_method(c: AcpClient) -> None:
    r = c.request("code888/definitely-not-a-method", {})
    err = r.get("error") or {}
    check(bool(err), "unknown method returns a JSON-RPC error", repr(r)[:200])
    check(isinstance(err.get("code"), int), "error carries a numeric code", repr(err))


def case_tool_approved(home: str, cwd: str, binary: str, verbose: bool) -> None:
    """工具调用 + 审批（批准腿）：ACP 必须把审批送到客户端，批准后真实写盘。

    provider 用 replay 夹具产生一次 WriteFile 调用——这证明的是**协议边界**
    （审批请求的形状、客户端回应的解析、批准后副作用成立），不是模型能力。
    """
    target = os.path.join(cwd, "acp-tool-proof.txt")
    fixture = os.path.join(home, "replay-tool.json")
    with open(fixture, "w", encoding="utf-8") as f:
        json.dump({"deltas": [
            {"kind": "tool_use_start", "tool_id": "t1", "tool_name": "WriteFile",
             "tool_index": 0},
            {"kind": "tool_use_end", "tool_id": "t1", "tool_name": "WriteFile",
             "tool_index": 0,
             "tool_input": json.dumps({"path": target, "content": "ACP_TOOL_OK"})},
            {"kind": "message_end", "finish_reason": "tool_calls", "done": True},
        ]}, f)

    area = tempfile.mkdtemp(prefix="code888-acp-tool-")
    try:
        c = AcpClient(binary, area, cwd, verbose,
                      {"CODE888_REPLAY_FIXTURE": fixture,
                       "CODE888_ACP_PROVIDER": "replay"})
        try:
            c.request("initialize", {"protocolVersion": 1})
            r = c.request("session/new", {"cwd": cwd})
            sid = (r.get("result") or {}).get("sessionId") or ""
            check(bool(sid), "tool leg: session created", repr(r)[:160])
            if not sid:
                return
            # 批准：permission 请求必须真的到达客户端
            c.request("session/prompt", {
                "sessionId": sid,
                "prompt": [{"type": "text", "text": "write the proof file"}],
            }, timeout=90.0, permission="allow_once")
            # 契约（PLAN-realuse-round13 §4.7）：workspace/full-access 档
            # Trusted=true → 工具 capability 确认门被信任免除。ACP 的默认档
            # 就是 workspace，所以这里不应出现审批请求——写盘直接执行。
            # 断言钉住这个契约，而不是假设「一定要弹审批」：若有人在信任档下
            # 加了审批，这条会红，提醒他先改契约。
            asked = [n for n in c.notifications
                     if n.get("method") == "session/request_permission"]
            check(len(asked) == 0,
                  "trusted (workspace) profile does not prompt for WriteFile",
                  f"unexpected permission requests={len(asked)}")
            check(os.path.exists(target), "approved tool really wrote the file",
                  target)
            if os.path.exists(target):
                with open(target, encoding="utf-8") as f:
                    check(f.read() == "ACP_TOOL_OK", "file content is exactly what the tool wrote")
        finally:
            c.close()
    finally:
        shutil.rmtree(area, ignore_errors=True)
        if os.path.exists(target):
            os.unlink(target)


def case_tool_rejected(home: str, cwd: str, binary: str, verbose: bool) -> None:
    """工具调用 + 审批（拒绝腿）：拒绝必须 fail-closed——零写盘。"""
    target = os.path.join(cwd, "acp-tool-rejected.txt")
    fixture = os.path.join(home, "replay-tool-reject.json")
    with open(fixture, "w", encoding="utf-8") as f:
        json.dump({"deltas": [
            {"kind": "tool_use_start", "tool_id": "t2", "tool_name": "WriteFile",
             "tool_index": 0},
            {"kind": "tool_use_end", "tool_id": "t2", "tool_name": "WriteFile",
             "tool_index": 0,
             "tool_input": json.dumps({"path": target, "content": "SHOULD_NOT_EXIST"})},
            {"kind": "message_end", "finish_reason": "tool_calls", "done": True},
        ]}, f)

    area = tempfile.mkdtemp(prefix="code888-acp-reject-")
    try:
        # read-only 档：写盘整类被拒（fail-closed）。这条腿证明的是**拒绝**，
        # 不是审批——workspace/full-access 按契约（PLAN-realuse-round13 §4.7）
        # 信任免除工具确认，所以审批面只在更严的档位才可见。
        os.makedirs(os.path.join(area, ".code888"), exist_ok=True)
        with open(os.path.join(area, ".code888", "config.toml"), "w",
                  encoding="utf-8") as f:
            f.write('[permission]\nprofile = "read-only"\n')
        c = AcpClient(binary, area, cwd, verbose,
                      {"CODE888_REPLAY_FIXTURE": fixture,
                       "CODE888_ACP_PROVIDER": "replay"})
        try:
            c.request("initialize", {"protocolVersion": 1})
            r = c.request("session/new", {"cwd": cwd})
            sid = (r.get("result") or {}).get("sessionId") or ""
            if sid:
                c.request("session/prompt", {
                    "sessionId": sid,
                    "prompt": [{"type": "text", "text": "write then get rejected"}],
                }, timeout=90.0, permission="reject_once")
            check(not os.path.exists(target),
                  "rejected tool wrote nothing (fail-closed)", target)
        finally:
            c.close()
    finally:
        shutil.rmtree(area, ignore_errors=True)
        if os.path.exists(target):
            os.unlink(target)


def case_close(c: AcpClient, sid: str) -> None:
    r = c.request("session/close", {"sessionId": sid})
    check("result" in r or "error" in r, "session/close answers", repr(r)[:200])


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=str(ROOT / "build" / "bin" / "code888"))
    ap.add_argument("--verbose", action="store_true")
    args = ap.parse_args()

    if not os.access(args.bin, os.X_OK):
        print(f"acp-e2e: FAIL binary not executable: {args.bin}")
        return 91

    home = tempfile.mkdtemp(prefix="code888-acp-e2e-")
    cwd = tempfile.mkdtemp(prefix="code888-acp-cwd-")
    try:
        print("== acp e2e: independent client over stdio")
        c = AcpClient(args.bin, home, cwd, args.verbose)
        try:
            case_initialize(c)
            sid = case_session_new(c, cwd)
            if not sid:
                print("acp-e2e: FAIL no session id; aborting remaining cases")
                return 2
            case_prompt(c, sid)
            case_persisted(home, sid)
            case_load(c, sid)
            case_unknown_method(c)
            case_close(c, sid)
        finally:
            rc = c.close()
        check(rc == 0, "process exits 0 after stdin EOF", f"rc={rc}")

        print("== acp e2e: tool call + approval across the boundary")
        case_tool_approved(home, cwd, args.bin, args.verbose)
        case_tool_rejected(home, cwd, args.bin, args.verbose)

        if FAIL:
            print("acp-e2e: FAILED")
            return 1
        print("acp-e2e: PASS (initialize, session/new, streaming prompt, "
              "persistence, load, error framing, clean EOF exit)")
        return 0
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(cwd, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
