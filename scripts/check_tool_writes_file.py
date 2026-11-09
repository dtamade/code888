#!/usr/bin/env python3
# R-A5 — daemon `--provider <name>` 正向能力门（0.2 优先级①第四片：末跳闭环）
#
# 为什么：R-A2 把「replay → 授权面 → 事件轨 → 五面 verify」钉成离线门，
# 但 CLI `analyze --local` 的 AutoApprovePlanCallback 只批 TOOL_PLAN，
# 其余工具 fail-closed 拒绝 —— 门验的是「授权面一致」，不是「副作用写盘」。
# R-A4 把「env-only CODE888_PROVIDER 不劫持 daemon 装配」钉成负向证据门。
# R-A5 补上真实产品能力缺口：把 TAgentServer 已有的 provider 注入能力
# （FProviderOverride / EnsureProvider）经 daemon CLI 显式 `--provider` 暴露，
# 于是「provider 发 tool_use → 断点命中 → 真人 decide --approve → 工具真写盘」
# 这条末跳第一次成为可执行、可回归的正向证据。
#
# 设计契约（四家对照：codex --oss/--oss_provider、opencode --model
# provider/model[#variant]、grok-build/dsh config/profile；本仓借「CLI 显式
# 覆盖 + 名字校验」，不抄配置层）：
#   * `--provider <name>` 是**显式旗标**；`CODE888_PROVIDER` env-only 仍不
#     劫持装配（R-A4 负向门继续绿，语义不冲突）。
#   * 不带旗标时 fake 兜底逐字不变（fail-closed 默认）。
#   * 坏名 / 缺密钥由 ResolveNamedProvider 抛错，绝不静默回落。
#
# 本门三条腿（真 daemon UDS，零公网、零 API key、无 SIGKILL）：
#   1) 正向：--provider replay + tool_use + breakpoint/set + decide --approve
#      → WriteFile 真写 PROOF.txt 内容 TOOL_REALLY_RAN → 读回断言
#   2) 负控 NEG1：不带 --provider → fake-reply，无 tool_use，PROOF 不写盘
#   3) 负控 NEG2：--provider replay 但 decide --deny → 断点拒绝，PROOF 不写盘
#
# 机制事实（事件轨 + 叶语义实证，别当假设）：
#   * ServerBreakpointConfirm: PushHit → EmitEvent → 30s PollHit 等决窗口；
#     decide 的 id = breakpoint/set 的 id（ConfirmAsk AName =
#     kBreakpointHitPrefix + BreakHit.Id）；DecideHit 要求 hit 已 PushHit
#     且未 Decided → decide 需在窗口内持续重试覆盖竞态。
#   * decide 必须走「拥有会话」的连接（另一连接未 bind → unknown session）。
#   * 恒定 replay 靠 turn/cancel 收敛（不 SIGKILL）；flightrec 第二轮
#     expected_mismatch 是恒定重放固有对账，本门只断言「真写盘」正向事实，
#     不强求恒定重放 flightrec 全绿（诚实边界，与 R-A2 同口径）。
#
# 用法: python3 scripts/check_tool_writes_file.py [--bin build/bin/code888]
# 退出: 0 三条腿全绿 / 1 断言失败 / 2 基建错误
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

_HERE = os.path.dirname(os.path.abspath(__file__))
# 副本做负控时 __file__ 在缓存目录：回退到 CWD/scripts 与仓库 scripts/，
# 保证 import 基建不失真（同 R-A1/R-A3 的门可复制纪律）。
for _p in (_HERE, os.path.join(os.getcwd(), "scripts"),
           "/home/dtamade/projects/code888/scripts"):
    if os.path.exists(os.path.join(_p, "check_server_e2e.py")):
        sys.path.insert(0, _p)
        break
import check_server_e2e as E  # noqa: E402

PROOF_NAME = "PROOF.txt"
PROOF_CONTENT = "TOOL_REALLY_RAN"
SESSION = "s1"
BP_ID = "bp1"


def _fixture(home: str) -> str:
    fix = os.path.join(home, "fixture.json")
    json.dump({"deltas": [
        {"kind": "tool_use_start", "tool_id": "c1",
         "tool_name": "WriteFile", "tool_index": 0},
        {"kind": "tool_use_end", "tool_id": "c1",
         "tool_name": "WriteFile", "tool_index": 0,
         "tool_input": json.dumps({"path": PROOF_NAME,
                                   "content": PROOF_CONTENT})},
        {"kind": "message_end", "finish_reason": "tool_calls", "done": True},
    ]}, open(fix, "w", encoding="utf-8"))
    return fix


def _spawn(bin_path: str, home: str, use_flag: bool):
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, exist_ok=True)
    os.chmod(cfg, 0o700)
    with open(os.path.join(cfg, "config.toml"), "w", encoding="utf-8") as f:
        f.write('permission.profile = "full-access"\n')
    fix = _fixture(home)
    sock = os.path.join(cfg, "codeServer888.sock")
    env = dict(os.environ)
    env["HOME"] = home
    env["CODE888_HOME"] = cfg
    env["CODE888_REPLAY_FIXTURE"] = fix
    args = [bin_path, "server", "daemon", "--uds", sock, "--tools"]
    if use_flag:
        args += ["--provider", "replay"]
    p = subprocess.Popen(args, stdout=subprocess.DEVNULL,
                         stderr=subprocess.PIPE, env=env)
    return p, sock, cfg


def _decide_until_first(c, approved: bool, tries: int = 30):
    """窗口内持续重试 decide 直到首决成功（覆盖 PushHit 竞态）。"""
    for _ in range(tries):
        time.sleep(0.3)
        r = c.rpc("code888/breakpoint/decide",
                  {"sessionId": SESSION, "id": BP_ID, "approved": approved},
                  want=1)
        if '"first":true' in r or '"ok":true' in r:
            return True, r
        if "superseded" in r:
            return True, r
    return False, r


def _leg(bin_path: str, use_flag: bool, approve, tag: str):
    """一条腿：返回 (ok, detail)。调用方负责清理。"""
    home = tempfile.mkdtemp(prefix="ra5twf-")
    p = None
    c = None
    try:
        p, sock, cfg = _spawn(bin_path, home, use_flag)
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

        # 异步发 turn（不阻塞读响应）；有 flag 时进入断点等决窗口
        tid = c.id + 1
        c.s.sendall(E.frame(json.dumps(
            {"jsonrpc": "2.0", "id": tid,
             "method": "code888/turn/run",
             "params": {"sessionId": SESSION, "text": "write proof"}})))
        c.id = tid

        won = None
        if use_flag:
            won, dec = _decide_until_first(c, approve)
            assert won, f"decide never won (no pending hit): {dec[:200]}"

        # 等工具真写盘（或确认不写盘）
        time.sleep(1.3)
        proof = os.path.join(home, PROOF_NAME)
        exists = os.path.exists(proof)
        content = ""
        if exists:
            content = open(proof, encoding="utf-8").read().strip()

        # cancel 收敛恒定重放，再优雅关停（无 SIGKILL）
        c.rpc("code888/turn/cancel", {"sessionId": SESSION}, want=1)
        time.sleep(0.3)
        c.rpc("code888/control/shutdown")
        c.close()
        c = None
        rc = E.wait_exit(p)
        p = None
        assert rc == 0, f"daemon shutdown rc={rc}"

        if use_flag and approve:
            assert exists, "PROOF.txt NOT written (positive leg failed)"
            assert content == PROOF_CONTENT, \
                f"PROOF content wrong: {content!r}"
            return True, f"PROOF written & read back '{content}', shutdown rc=0"
        else:
            assert not exists, \
                f"PROOF.txt must NOT be written ({tag}); content={content!r}"
            return True, f"PROOF absent (fail-closed), shutdown rc=0"
    except AssertionError as ex:
        return False, str(ex)
    finally:
        if c is not None:
            try:
                c.close()
            except Exception:
                pass
        if p is not None:
            if p.poll() is None:
                p.kill()
            p.wait(timeout=5)
        # 失败保留 HOME 供勘察
        try:
            shutil.rmtree(home, ignore_errors=False)
        except OSError:
            print(f"kept HOME={home}")


def run(bin_path: str) -> int:
    ok = True
    legs = [
        ("POS", True, True, "positive: approve -> WriteFile really writes"),
        ("NEG1", False, True, "negative: no --provider -> fake, no write"),
        ("NEG2", True, False, "negative: decide --deny -> no write"),
    ]
    for tag, use_flag, approve, desc in legs:
        good, detail = _leg(bin_path, use_flag, approve, tag)
        if good:
            print(f"PASS [{tag}]: {desc} — {detail}")
        else:
            print(f"FAIL [{tag}]: {desc} — {detail}")
            ok = False
    if ok:
        print("PASS: --provider flag is a real product capability "
              "(tool really writes file, both negative controls hold)")
    else:
        print("FAIL: tool-writes-file gate")
    return 0 if ok else 1


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default="build/bin/code888")
    a = ap.parse_args()
    sys.exit(run(a.bin))
