# R37 — Zed 1.32.0 异步历史 load 回归

## 环境与操作

2026-12-12，Zed `1.32.0+stable.402.53049128656d3c46bf910399794d78b2ae83c10e`；私有 Xvfb `:153`（1920×1200）、隔离 HOME/CODE888_HOME、XDG 路径与 `--user-data-dir=/tmp/code888-r37-zed/data`，软件 GPU。用户全局配置保持。

- 代理为 R37 worktree 的 `build/bin/code888 acp`，离线 replay provider；`tee` 录制双向 JSONL。
- 通过 External Agents → code888 输入 `R37 Zed seed`，收到 `R37 Zed seed reply`，正常退出。
- 基于该真实 seed 的 WAL 离线扩展至 4105 条消息/4112 个事件；新增消息为 `r37-zed-message-N`，角色奇数 user/偶数 assistant，文本 `R37 restored history message N of 4105`。夹具来源与冷启动前指纹见 `fixture-provenance.json`，不代表 4105 次真人交互。
- 同一隔离 user-data 完全冷启动，实际发送 `session/load`；UI 恢复尾部历史，截图 `cold-restored.png`。
- load 完成后、续答之前核对 WAL 与 meta SHA256 完全不变。
- 点击输入框并提交 `continue after async history restore`；同一 session 收到 `R37 continued after async history load` 与 `stopReason=end_turn`，截图 `restored-continued.png`。
- seed/cold 两次 Zed 均正常退出（RC=0）；其 ACP、tee 与私有 Xvfb 已退出。

## 原帧断言

`requests-cold.jsonl` 包含 initialize(v1)、load、prompt。逐条核对成功 load 响应之前的 4105 条历史更新：sessionId、messageId、角色、文本及顺序均与离线固定 WAL 一致，随后匹配 `{}`。同 session prompt 的终响应为 end_turn，assistant 正文与预期一致。完整端到端路径 **1 通过 / 0 失败 / 0 跳过**。

- requests-cold SHA256：`9e3cd5648977f2456ff869726f31b0cf05e3b5e609600e6476b5ae0ade26a270`
- responses-cold SHA256：`22a5aec2a76e607f488b83334fa19f303ceab516b96abad6b3e304ca632534c0`

归档的 5 个原帧/来源文件与 3 张截图均与自建环境逐字节相等。全部历史身份/顺序由原帧核对；UI 只核对尾部及续答可见区域。Zed 本轮验收正常恢复与续答，load 的定向取消由确定性 Pascal 门和真实 stdio 验收；本轮未操作 Zed 的 load 取消 UI，也未扩展长历史混合工具 UI 覆盖。

本次客户端验收后，busy 诊断/说明和 EOF 停止准入/全取消同锁收口；正常恢复、回放与 owner 逻辑保持。最终构建、ACP全套和直接受影响的stdio EOF/取消路径另有验证，其余稳定路径沿用18场景通过证据。完整红绿、生命周期与静态证据见 [`../acp-load-cancel-r37.log`](../acp-load-cancel-r37.log)。
