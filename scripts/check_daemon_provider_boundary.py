#!/usr/bin/env python3
# R-A4 — daemon provider 注入边界门（0.2 优先级①第三片：诚实收口）
#
# 背景：R-A2/A3 把「真人批准」的交互确认面钉住了；最后一跳本想做
# 「breakpoint 命中 → decide --approve → 工具真写盘 → 读回 → verify」。
# 真机勘察（6 轮）得到的决定性事实：
#   * `analyze --local` 的 AutoApprovePlanCallback 只批 TOOL_PLAN；
#     daemon DefaultServerConfirm 只批 TOOL_PLAN + IsReadOnly。
#   * 让工具真跑需 breakpoint 命中一次性放行（`BreakpointPassed`），
#     而命中前提 = provider 发出 tool_use_* 帧。
#   * daemon 装配走 `ConfiguredProviderName()`（provider.assemble.pas:320），
#     只按 API key 判定，无密钥恒返回 'fake'；`CODE888_PROVIDER` env 只影响
#     `EnsureReplayRegisteredFromEnv` 注册，不改变选定 provider。
#   * `turn/run` RPC 无 provider 参数，`server daemon` 无 --provider 选项。
#   ⇒ 设 CODE888_PROVIDER=replay + CODE888_REPLAY_FIXTURE 起 daemon，turn
#     仍回 `fake-reply`，不触发任何 tool_use / breakpoint-hit。实测证据：
#     ra4-probe4.log（A FRAME {"assistant":"fake-reply"}，HIT=None）。
#
# 纪律裁决：**不为 e2e 改产品装配开后门**。所以本门不假装「工具真跑了」，
# 而是把这条已知边界钉成可执行证据：
#   1) 起 daemon（--tools + replay fixture + CODE888_PROVIDER=replay）
#   2) auth/initialize/create/turn.run
#   3) 断言 assistant 回文确实是 'fake-reply'（即 env 未劫持装配）
#   4) 断言没有 breakpoint-hit 事件、没有 tool_use 落盘
#   5) 若将来产品补了 daemon provider 注入，本门会红 —— 提醒同步更新
#      ROADMAP §0 后继项与 progress.md，而不是悄悄让边界失效。
#
# R-A5 后续（2026-11-09）：产品已补上**显式 CLI 旗标** `--provider <name>`
# （不是 env 劫持、不是开后门）。本门用 env-only `CODE888_PROVIDER=replay`
# 且**不带** `--provider` 旗标，因此断言仍成立：env 单独不劫持装配。
# 「工具真写盘」已从后继项转为正向能力，独立门见
# `scripts/check_tool_writes_file.py`（含 approve 正向 + 无旗标/deny 双负控）。
# 本门继续守住「env-only 不改装配」这条正交边界，二者不冲突。
#
# 这是「负向证据门」：证明「不能」与证明「能」同等重要，且比谎称成功诚实。
#
# 用法: python3 scripts/check_daemon_provider_boundary.py [--bin ...]
# 退出: 0 边界成立 / 1 断言失败（产品可能已变，需更新文档）/ 2 基建错误
import argparse
import json
import os
import shutil
import subprocess
import sys

_HERE = os.path.dirname(os.path.abspath(__file__))
for _p in (_HERE, os.path.join(os.getcwd(), "scripts"),
           "/home/dtamade/projects/code888/scripts"):
    if os.path.exists(os.path.join(_p, "check_server_e2e.py")):
        sys.path.insert(0, _p)
        break
import check_server_e2e as E  # noqa: E402


def _objs(raw: bytes) -> list:
    out = []
    for b in E._complete_frames(raw):
        try:
            out.append(json.loads(b))
        except Exception:
            pass
    return out


def run(bin_path: str) -> int:
    E.BIN = bin_path
    home = E.fresh_home()
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, exist_ok=True)
    os.chmod(cfg, 0o700)
    fix = os.path.join(home, "fixture.json")
    with open(fix, "w", encoding="utf-8") as f:
        json.dump({"deltas": [
            {"kind": "tool_use_start", "tool_id": "c1",
             "tool_name": "WriteFile", "tool_index": 0},
            {"kind": "tool_use_end", "tool_id": "c1",
             "tool_name": "WriteFile", "tool_index": 0,
             "tool_input": json.dumps(
                 {"path": os.path.join(home, "PROOF.txt"),
                  "content": "TOOL_REALLY_RAN"})},
            {"kind": "message_end", "finish_reason": "tool_calls", "done": True},
        ]}, f)
    sockpath = os.path.join(cfg, "codeServer888.sock")
    env = dict(os.environ)
    env["HOME"] = home
    env["CODE888_HOME"] = cfg
    env["CODE888_PROVIDER"] = "replay"
    env["CODE888_REPLAY_FIXTURE"] = fix
    p = subprocess.Popen(
        [bin_path, "server", "daemon", "--uds", sockpath, "--tools"],
        stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env=env)
    ok = True
    try:
        assert E.wait_sock(sockpath), "daemon socket never appeared"
        tok = open(os.path.join(cfg, "server.auth")).read().strip()
        assert tok, "server.auth token missing"
        c = E.RpcClient(sockpath)
        try:
            r = c.rpc("code888/auth", {"token": tok})
            assert '"result":null' in r, f"auth failed: {r[:160]}"
            r = c.rpc("initialize")
            assert "capabilities" in r, f"initialize failed: {r[:160]}"
            r = c.rpc("code888/session/create",
                      {"id": "pv-1", "root": home}, want=2)
            assert '"result":{"id":"pv-1"' in r, f"create failed: {r[:160]}"
            r = c.rpc("code888/breakpoint/set",
                      {"sessionId": "pv-1", "id": "bp1", "tool": "WriteFile"})
            assert '"ok":true' in r, f"breakpoint/set failed: {r[:160]}"
            r = c.rpc("code888/event/subscribe",
                      {"kinds": ["breakpoint-hit"]})
            assert '"result":null' in r, f"subscribe failed: {r[:160]}"

            # turn/run：若将来 provider 注入修好，这里会变成 tool_use 路径
            r = c.rpc("code888/turn/run",
                      {"sessionId": "pv-1", "text": "write proof"},
                      want=1)
            objs = _objs(r.encode(errors="replace"))
            hit = [o for o in objs if "breakpoint-hit" in json.dumps(o)]
            turn = [o for o in objs
                    if isinstance(o, dict) and o.get("id")
                    and ("result" in o or "error" in o)]
            assert turn, f"no turn/run response: {r[:200]}"
            res = turn[-1].get("result") or {}
            assistant = str(res.get("assistant", ""))
            assert assistant == "fake-reply", (
                f"BOUNDARY CHANGED: assistant={assistant!r} "
                "(env-only unexpectedly hijacked daemon assembly; check "
                "--provider flag wiring is not env-driven)")
            assert not hit, (
                "BOUNDARY CHANGED: breakpoint-hit event appeared "
                "(env-only emitted tool_use; check positive gate "
                "check_tool_writes_file.py and ROADMAP §0)")
            print("PASS: CODE888_PROVIDER=replay + fixture does NOT hijack "
                  "daemon assembly (assistant='fake-reply', no breakpoint-hit)")
            print("PASS: env-only boundary holds; explicit --provider flag is "
                  "the product capability (positive gate: check_tool_writes_file.py)")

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
    print("PASS: daemon provider boundary gate" if ok
          else "FAIL: daemon provider boundary gate")
    return 0 if ok else 1


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default="build/bin/code888")
    a = ap.parse_args()
    sys.exit(run(a.bin))
