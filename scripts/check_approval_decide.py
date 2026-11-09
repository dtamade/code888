#!/usr/bin/env python3
# R-A3 — daemon `code888/approval/decide` 生产 RPC 门（0.2 优先级①第二片）
#
# 为什么：R-A2 真机勘察证明 CLI `analyze --local` 的确认回调只自动批准
# TOOL_PLAN，其余工具 fail-closed 拒绝；生产上「真人批准工具」走 daemon 的
# `code888/approval/decide` 首决 RPC（server.agent.HandleApprovalDecide →
# TApprovalRegistry.Claim）。但 check_server_e2e.py 875 行**零命中**该 RPC，
# 即发布门从没验证过这条交互确认面的核心仲裁。
#
# TApprovalRegistry.Claim 契约（server.approval.pas:43-51）：
#   同 (session,key) 首决 → acoFirst（记录 winner）；
#   后到 → acoSuperseded（带 winner 值 + 'approval already decided by first end'）；
#   表满 → acoShed。Claim 不需要预先 pending，直接发 RPC 即可验仲裁。
#
# 本门（真实 daemon UDS，零产品代码改动）：
#   1 auth → initialize → session/create（建立会话域）
#   2 首次 decide(key, approved=true)  → ok/first/approved=true
#   3 二次 decide 同 key(approved=false) → -32602 superseded + data.approved=true
#   4 另一 key 的首次 decide 独立 acoFirst（会话域隔离 + 仲裁不串）
#   5 缺 key / 缺 approved / approved 非 bool → -32602 'key and approved are required'
#   6 优雅 shutdown 退出 0
#
# 复用 check_server_e2e.py 的 daemon/RPC 基建（import 安全：main 有
# __name__ 保护），不复制第二套 helper。
#
# 用法: python3 scripts/check_approval_decide.py [--bin build/bin/code888]
# 退出: 0 全绿 / 1 断言失败 / 2 基建错误
import argparse
import json
import os
import shutil
import sys

_HERE = os.path.dirname(os.path.abspath(__file__))
# 副本做负控时 __file__ 在缓存目录：回退到 CWD/scripts 与仓库 scripts/，
# 保证 import 基建不失真（同 R-A1 的门可复制纪律）。
for _p in (_HERE, os.path.join(os.getcwd(), "scripts"),
           "/home/dtamade/projects/code888/scripts"):
    if os.path.exists(os.path.join(_p, "check_server_e2e.py")):
        sys.path.insert(0, _p)
        break
import check_server_e2e as E  # noqa: E402


def _frames(raw: str) -> list:
    """从 RpcClient.rpc 返回的 (可能多帧) 文本里抽 JSON 对象。"""
    out = []
    dec = json.JSONDecoder()
    s = raw.strip()
    i = 0
    while i < len(s):
        while i < len(s) and s[i] in " \r\n\t":
            i += 1
        if i >= len(s):
            break
        try:
            obj, j = dec.raw_decode(s, i)
            out.append(obj)
            i = j
        except json.JSONDecodeError:
            i += 1
    return out


def _resp(raw: str, req_id: int):
    for o in _frames(raw):
        if isinstance(o, dict) and o.get("id") == req_id and (
                "result" in o or "error" in o):
            return o
    return None


def run(bin_path: str) -> int:
    E.BIN = bin_path
    home = None
    p, sock, home = E.run_daemon(tools=True, with_config=True)
    ok = True
    try:
        assert E.wait_sock(sock), "daemon socket never appeared"
        tokfile = os.path.join(home, ".code888", "server.auth")
        tok = open(tokfile).read().strip()
        assert tok, "server.auth token missing"
        c = E.RpcClient(sock)
        try:
            r = c.rpc("code888/auth", {"token": tok})
            assert '"result":null' in r, f"auth failed: {r[:160]}"
            r = c.rpc("initialize")
            assert "capabilities" in r, f"initialize failed: {r[:160]}"
            r = c.rpc("code888/session/create",
                      {"id": "ap-1", "root": "/tmp"}, want=2)
            assert '"result":{"id":"ap-1"' in r, f"create failed: {r[:160]}"

            # 1) 首决：approved=true 应赢并落 winner
            rid = c.id + 1
            r = c.rpc("code888/approval/decide",
                      {"sessionId": "ap-1", "key": "k-first", "approved": True})
            o = _resp(r, rid)
            assert o is not None, f"first decide no response: {r[:200]}"
            res = o.get("result") or {}
            assert res.get("ok") is True and res.get("first") is True \
                and res.get("approved") is True, \
                f"first decide not acoFirst winner: {o}"
            print("PASS: first decide -> ok/first/approved=true")

            # 2) 后到同 key 反向决 → superseded，且回带首决 winner=true
            rid = c.id + 1
            r = c.rpc("code888/approval/decide",
                      {"sessionId": "ap-1", "key": "k-first", "approved": False})
            o = _resp(r, rid)
            assert o is not None, f"superseded decide no response: {r[:200]}"
            err = o.get("error") or {}
            assert err.get("code") == -32602, \
                f"superseded should be -32602: {o}"
            assert "already decided" in str(err.get("message", "")), \
                f"superseded message missing: {o}"
            data = err.get("data")
            if isinstance(data, str):
                try:
                    data = json.loads(data)
                except json.JSONDecodeError:
                    data = {}
            assert isinstance(data, dict) and data.get("approved") is True, \
                f"superseded data must carry first-winner approved=true: {o}"
            print("PASS: second decide -> superseded -32602 + winner approved=true")

            # 3) 另一 key 首决独立（仲裁按 (session,key)，不串）
            rid = c.id + 1
            r = c.rpc("code888/approval/decide",
                      {"sessionId": "ap-1", "key": "k-second", "approved": False})
            o = _resp(r, rid)
            assert o is not None, f"independent first decide no response: {r[:200]}"
            res = o.get("result") or {}
            assert res.get("first") is True and res.get("approved") is False, \
                f"independent key should be acoFirst with approved=false: {o}"
            print("PASS: independent key -> acoFirst approved=false (isolated)")

            # 4) 坏参数三腿：fail-closed -32602
            for bad in ({"sessionId": "ap-1", "approved": True},
                        {"sessionId": "ap-1", "key": "k"},
                        {"sessionId": "ap-1", "key": "k", "approved": "yes"}):
                rid = c.id + 1
                r = c.rpc("code888/approval/decide", bad)
                o = _resp(r, rid)
                assert o is not None, f"bad params no response: {bad} {r[:160]}"
                err = o.get("error") or {}
                assert err.get("code") == -32602, \
                    f"bad params {bad} should -32602: {o}"
                assert "key and approved are required" in str(err.get("message", "")), \
                    f"bad params message: {bad} {o}"
            print("PASS: 3 bad-param legs -> -32602 'key and approved are required'")

            r = c.rpc("code888/control/shutdown")
            assert '"result":null' in r, f"shutdown failed: {r[:160]}"
        finally:
            c.close()
        rc = E.wait_exit(p)
        assert rc == 0, f"daemon exit after shutdown rc={rc}"
        print("PASS: daemon graceful shutdown rc=0")
    except AssertionError as ex:
        print(f"FAIL: {ex}")
        ok = False
    finally:
        if p.poll() is None:
            p.kill()
        p.wait(timeout=5)
        if ok:
            shutil.rmtree(home, ignore_errors=True)
        else:
            print(f"kept HOME={home}")
    print("PASS: approval/decide production RPC gate" if ok
          else "FAIL: approval/decide gate")
    return 0 if ok else 1


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default="build/bin/code888")
    a = ap.parse_args()
    sys.exit(run(a.bin))
