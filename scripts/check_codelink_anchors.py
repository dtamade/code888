#!/usr/bin/env python3
"""codelink 三锚一致性门（R903 沉淀）——把「回执给 hub 的数值/判定/语义」钉死。

背景：codehub888 `docs/proposals/codelink-v1-shim.md` §8.1 的 Q-C1/Q-C2/Q-C3
三锚以 `外部原文待对齐` 标记为开工门。本仓 R903 产出
`docs/plans/codelink-anchors.md` 作为单源回执。**文档里的行号会随代码演进失效**
（任何上方插入即漂移），所以真正需要锁的是**符号与取值**，不是行号。

本门锁三类事实：
  A. 出站口径数值（Q-C3）：退避基数/上限、心跳缺省与合法域、抖动窗、存活上限。
  B. 判定语义（Q-C3）：租户 fail-closed 判定、回退链注释、归一化越界回落。
  C. 移交边界（Q-C2）与回环冻结（Q-C1）：出站拒绝文案 + 两处 Exit(3)、
     protocolVersion 单源、两条门测在册。

设计取舍：
  - 只做**符号/字面**断言，不做行号断言（行号漂移是常态，锁行号会天天假红）。
  - 数值改动（如把 15s 改成 10s）必须同时改本门与协作函——这正是要拦的静默分叉。
  - 不依赖编译产物、不建会话、零落盘；毫秒级。

用法:  scripts/check_codelink_anchors.py [--verbose]
返回 0 = 三锚与文档声明一致；非 0 = 有漂移。
"""
import argparse
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# (文件, 正则, 说明) —— 正则按「符号 + 取值」匹配，容忍空白差异。
CHECKS = [
    # ── A. Q-C3 数值口径 ────────────────────────────────────────────
    ("src/code888.server.relay.pas",
     r"kRelayBackoffBaseSec\s*=\s*1\b", "退避基数 = 1s"),
    ("src/code888.server.relay.pas",
     r"kRelayBackoffMaxSec\s*=\s*60\b", "退避上限 = 60s"),
    ("src/code888.server.relay.pas",
     r"kRelayHeartbeatSec\s*=\s*15\b", "心跳缺省 = 15s"),
    ("src/code888.server.relay.pas",
     r"kRelayJitterWindowMs\s*=\s*500\b", "抖动窗 = 500ms"),
    ("src/code888.server.relay.pas",
     r"kRelayHeartbeatMinSec\s*=\s*1\b", "心跳下界 = 1s"),
    ("src/code888.server.relay.pas",
     r"kRelayHeartbeatMaxSec\s*=\s*120\b", "心跳上界 = 120s"),
    ("src/code888.server.relay.pas",
     r"kRelayLivenessCapSec\s*=\s*120\b", "存活上限 = 120s"),

    # ── B. Q-C3 判定/归一化语义 ─────────────────────────────────────
    ("src/code888.server.relay.pas",
     r"function\s+RelayBackoffSecParam\b",
     "参数化退避曲线存在（1,2,4…cap）"),
    ("src/code888.server.relay.pas",
     r"function\s+RelayJitterMs\b", "确定性抖动核存在"),
    ("src/code888.server.relay.pas",
     r"function\s+RelayLivenessExpired\b", "存活到期判定存在"),
    ("src/code888.server.relay.link.pas",
     r"kRelayLinkTenantHeader\s*=\s*'X-Code888-Tenant'", "租户头名单源"),
    ("src/code888.server.relay.link.pas",
     r"\(AIssuedTenant\s*<>\s*''\)\s*and\s*\(AIssuedTenant\s*=\s*ARouteTenant\)",
     "租户 fail-closed：空/越租即拒"),
    ("src/code888.server.relay.link.pas",
     r"flag\s*>\s*env", "回退链注释：flag > env > 缺席"),
    ("src/code888.server.relay.link.pas",
     r"procedure\s+RelayLinkNormalizeConfig\b", "生效值归一化存在"),
    ("src/code888.server.relay.link.pas",
     r"BackoffBaseSec\s*>\s*AConfig\.BackoffMaxSec",
     "Base>Max 收敛为 Max"),
    ("src/code888.server.relay.link.pas",
     r"function\s+RelayLinkPingDueFor\b", "生效心跳到期判据存在"),
    ("src/code888.server.relay.dial.pas",
     r"function\s+RelayDialLoopbackOk\b", "回环自检存在"),

    # ── C. Q-C2 移交边界：daemon 只接回环 ───────────────────────────
    ("src/code888.cli.serverops.pas",
     r"outbound relay moved to codelink", "出站拒绝文案在位"),
    ("src/code888.cli.serverops.pas",
     r"hub\.enabled", "config 出站请求同样拒绝"),
    ("src/code888.server.schema.pas",
     r"kServerProtocolVersion\s*=\s*1\b", "Q-C1 protocolVersion 单源 = 1"),
]

# 结构性事实（存在性/计数/门测名）
STRUCT = [
    ("docs/plans/codeServer888.md", r"§14\s*回环冻结契约",
     "Q-C1 §14 回环冻结节在册"),
    ("tests/server/test_loopback_freeze.lpr", None,
     "Q-C1 冻结门测文件在册"),
    ("tests/server/test_http.lpr", r"daemon never dials \(P0-2\)",
     "Q-C2 『daemon never dials』门测在册"),
    ("docs/plans/codelink-anchors.md", r"Q-C1",
     "R903 三锚回执文档在册"),
    ("docs/plans/codelink-anchors.md", r"Q-C2",
     "R903 三锚回执文档在册"),
    ("docs/plans/codelink-anchors.md", r"Q-C3",
     "R903 三锚回执文档在册"),
]


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8", errors="replace") as f:
        return f.read()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--verbose", action="store_true")
    args = ap.parse_args()

    failures = []
    for path, pattern, desc in CHECKS:
        try:
            text = read(path)
        except OSError as e:
            failures.append(f"{desc}: 读不到 {path} ({e})")
            continue
        if not re.search(pattern, text):
            failures.append(f"{desc}: {path} 未匹配 /{pattern}/")
        elif args.verbose:
            print(f"ok   {desc}")

    for path, pattern, desc in STRUCT:
        try:
            text = read(path)
        except OSError as e:
            failures.append(f"{desc}: 读不到 {path} ({e})")
            continue
        if pattern is None:
            if args.verbose:
                print(f"ok   {desc}")
            continue
        if not re.search(pattern, text):
            failures.append(f"{desc}: {path} 未匹配 /{pattern}/")
        elif args.verbose:
            print(f"ok   {desc}")

    # 出站拒绝必须两处（显式旗标 + config），单处即漏面。
    body = read("src/code888.cli.serverops.pas")
    n_refuse = len(re.findall(r"outbound relay moved to codelink", body))
    if n_refuse < 2:
        failures.append(
            f"出站拒绝只出现 {n_refuse} 处（应 ≥2：显式旗标 + hub.enabled）")
    elif args.verbose:
        print(f"ok   出站拒绝 {n_refuse} 处（≥2）")

    if failures:
        print("check-codelink-anchors: FAILED")
        for f in failures:
            print("  FAIL " + f)
        return 1

    print(f"check-codelink-anchors: PASS "
          f"({len(CHECKS)} 符号 + {len(STRUCT)} 结构 + 出站双面)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
