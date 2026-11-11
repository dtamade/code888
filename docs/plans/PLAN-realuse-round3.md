# 长期机制第 3 轮设计（权限拒后「一键重跑」）

## 侦察修正（2026-11-11，复用优先）
本仓 `runtime.turn.BreakpointPassed` **已存在**：「断点命中 → `breakpoint/decide
--approve` → 本次一次性放行工具执行」这条链 R-B1/R-A3 已验过，不是缺口。
真缺口是**权限档位拒**（`[Authorizing] PermissionDenied ... not trusted`，
R-B5 真 tmux 实拍）：断点根本没命中，`esAuthorizing` 错误让 turn 进暂停终态，
没有 decide 可救；R-B7 banner 说「/profile 授权后重试」= 用户手打重来。
**且本仓已有 `session recover --retry`**（cli.sessionops：用户显式批准的重跑、
按 journal 末条 intent + tool_ledger 台账重放 in-flight 工具意图），
`retry refused` 门禁齐全。故第 3 轮**不造新续跑机制**，正确方向 =
把 TUI 失败 banner 接到既有恢复能力（一键 `r` 触发同语义重跑），
零新产品机制、优先复用、比四家更严（带台账 + 显式批准 + 门证）。

## 真人不爽（真 tmux 已复现）
R-B5/R-B7 链路：工具被 read-only 拒 → 真模型刷 reasoning → R-B7 banner
常驻显示 `✖ 1 工具失败 · action: /profile 授权或改路径后重试`。
**真人照做授权后，当前 turn 不会续跑**——得手打重来一遍。
banner 文案里的「重试」等于承认这个缺口。

## 四家对照（2026-11-11 只读）
| 仓 | 恢复语义 | 借鉴/拒绝 |
|---|---|---|
| deepseek-harness `packages/core/session/src/repair.ts` | **架构级契约**：`TOOL_NOT_STARTED` / `TOOL_OUTCOME_UNKNOWN` 具名码 + 模型可见恢复指引（只读/幂等才重试、有副作用先验证外部状态或问用户、绝不盲目重试）；crash/fork 共用同一套合成事件 | **借**：具名恢复码 + 「不盲目重试」的安全判据 + 机器可证。拒绝照搬 TS 事件合成 |
| opencode | `permission.asked` → `permission.replied` 事件对，批准驱动工具继续 | 借「批准即续跑」的事件对语义；拒绝 Effect/插件栈 |
| codex | exec policy / approval 后同一 turn 执行循环 | 借「同 turn 续跑」结论 |
| grok-build | Action→Effect→TaskResult 显式失败 | 借「失败是显式结果」 |
| **code888 现状** | `breakpoint paused` / `user denied` 暂停终态；`session.recover` 有录制但无「工具失败→具名恢复码→模型可见指引」层 | 缺口 |

## 失败优先判据（先红）
真 tmux：`--provider replay` + `WriteFile` 被 read-only 拒 → `✖ N 工具失败`
banner 出现 → **按 `r`（TUI 恢复键）→ 断言同会话重跑且工具真写盘**
（现在必红：banner 无恢复键、turn 已暂停）。本地 mock、零公网零真 key。
复用 `session recover --retry` 的「显式批准 + 台账」语义，不新造机制。

## 落地切分（一次一模块，待门结束）
- 刀 A（tui.session / loop）：失败 banner 增恢复键 `r`，经既有
  `session recover --retry` 同语义（显式批准 + journal intent + tool_ledger
  台账）触发重跑；**不碰 runtime.turn 的暂停终态**（它是正确 fail-closed），
  不造第二套恢复。借 dsh「不盲目重试」：仅在用户显式按键时触发。
- 刀 B（banner 文案）：动作从「授权后重试（用户手打）」升级为
  「授权后按 r 重跑」；R-B7 常驻/无 TTL 语义零变。
- 刀 C（真 tmux 门）：批准 → 同 turn 续跑 → 工具真写盘 → 五面 verify。
- 刀 D：四家对照入 reference-codebases / CONTRACT / ROADMAP / progress。

## 纪律
公网 LLM 不进 CI；门默认本地 mock；不改阈；不拿旧基线冒充；
门跑期间零工作区写入（前两次发布门毁在这条，已记入 AUDIT-FULL.md）；
`v0.1.0` tag 不动。

## ✅ 第 3 轮裁定：假设被证伪，不开刀（2026-11-11）

逐层侦察把最初的「批准后不续跑」假设拆成三块，全部**已有能力**：
1. **断点批准即放行**：`runtime.turn.BreakpointPassed`（588/665/677）已实现，
   R-B1 真机 + R-A3 `breakpoint/decide` 生产 RPC 门已验；不是缺口。
2. **权限档位拒后重跑**：`cli.sessionops.CliSessionRecover --retry` 已是
   「用户显式批准的重跑」——journal 末条 intent 门禁、`retry refused`、
   `ToolLedgerSupersede` 台账、`DropResumePartial`、独立子进程续跑全在，
   注释明写「retry 是用户显式批准的重跑」。
3. **TUI 交互态**：cli 的 retry 本质是 `Sess.Free` + 起独立子进程
   （同 `--local -r` 路径），**不适合在 TUI 里直调**（会脱离会话 UI、
   且造成 L4 tui→cli 反向依赖）。TUI 里用户改完档位后按 ↑ 重发上一条
   （`efRunRequest` 既有）就是当前框架的正确形态，无需新机制。

**结论**：没有需要新增的「恢复契约」；四家（dsh `repair.ts` 崩溃/fork 恢复、
opencode 事件对、codex 同 turn 循环）对照的是**不同场景**，本仓已有对应能力。
按「不机械重构、以当前框架整体最佳形态为准、不为凑轮次造半成品」，
**第 3 轮不开产品刀**，把「假设→证伪」留档避免后人重复踩；回长期循环 ①，
由真 tmux 的下一处真实「不爽」驱动，不靠台账编靶子。

（保留本文件作为对照/证伪记录，不是待办挂账。）

## ③ 回 ① 后真 tmux 抓到的真靶子并修复（R-B8，2026-11-11）

按裁定「不编靶子、回 ①」，真起 tmux TUI + 用户级真端点（`ru3-observe.py`），
屏证据 `~/.cache/gotmp/opencode/realuse-r3-screen.txt` 抓到两处真人不爽：
1. 启动第一屏 `ws=unavailable | no ▍`（空目录无 git 时截断无解释，登记观察、本轮不动）；
2. **真 HTTPS 请求后 composer 行被 core INFO 日志污染**：
   `❯ 输入消息，Enter 发送 · Shift+Enter 换行[2026-11-11 …] [INFO] [OpenSSL] SSL Context created (Type: 0)`
   —— 用户提示被顶没。来源 `core nextpas.core.tls.openssl.context:1072`
   `TSecurityLog.Info`（默认 `TConsoleLogger` 打 stdout）。

**四家对照**：codex/opencode/grok/dsh 的 TUI 均不在交互帧里混底层 TLS INFO 日志
（日志/诊断走独立面）；本仓因 core 默认 console logger 直写 stdout 而泄漏。
**拒绝**：不改 core（AGENTS.md：core main 有他人在途脏文件不擅合）、不造第二套日志框架。
**复用既有能力**：`core nextpas.core.tls.logging.TSecurityLog.SetMinLevel(selWarning)`
（`TBaseLogger.Log`: `if ALevel < FMinLevel then Exit`）——在 `code888.tui.launch`
`Guard.Enter` 前调一次，TUI 进程内抬到 Warning：静音 Info/Debug/Trace，
**Warning/Error/Audit/Critical（握手失败等）仍可见**。零 core 改动、allowlist 登记新边。

**失败优先门** `scripts/realuse/check_tui_no_ssl_log.py`（真 tmux + 真 HTTPS）：
实现前**红**（`SSL_LOG_ON_SCREEN True` + 泄漏行），实现后**绿**（False / PASS，
`realuse-r3-loggate-screen.txt:33` composer 行完整）。
**负控**：`analyze --local --provider openai_compat`（CLI 非 TUI）仍打
`[INFO] [OpenSSL] SSL Context created` + 回 `OK` —— 零跨路径回归、未吞真错误。

证据：`make code888` RC=0；`check-modules` PASS（edges 全登记）；
真 tmux 门 RC=0；analyze 负控 RC=0。
