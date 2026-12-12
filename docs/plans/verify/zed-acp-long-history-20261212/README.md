# R34 — Zed 1.32.0 完整长历史冷启动

- 时间：2026-12-12 17:13–17:18（+0800）。
- 客户端：Zed `1.32.0+stable.402.53049128656d3c46bf910399794d78b2ae83c10e`；私有 Xvfb `:149`（1920×1200）、隔离 HOME/CODE888_HOME 与 `--user-data-dir`。`ZED_ALLOW_EMULATED_GPU=1` 允许本机软件渲染。全局用户设置保持。
- 二进制：R34 worktree `build/bin/code888 acp`，provider=replay，无公网模型或 API key。
- 会话：`acp-01a26985dfbe7236a9ce9155d4da9840`，项目 `/tmp/code888-r34-zed/project`。

## 操作与夹具

1. 真实 Zed 新建 External Agent 线程，发送 `R34 zed seed`，显示 `zed-seed-reply`，然后完全退出客户端与 ACP 进程。
2. 离线基于实际 `message_appended` envelope 扩展 WAL 至 2105 条消息，保留真实前两条，补入 `r34-zed-message-3..2105`，奇数 user/偶数 assistant，正文 `R34 long history message N of 2105`；同步 meta 计数。这是确定性历史夹具，2105 条并非逐轮真人交互产生。
3. 用同一隔离 user-data 冷启动 Zed。代理命令使用 `/bin/bash -o pipefail -c 'tee .../requests.jsonl | <worktree>/build/bin/code888 acp | tee .../responses.jsonl'`；stdio 原帧由真实客户端产生。
4. Zed 发送 `session/load`。在其成功响应前，代理发送完整 2105 条历史 updates。UI 可见历史尾部（`cold-restored.png`）。
5. 在恢复线程输入并提交 `continue after long cold restore`，Zed 发送同 session 的 `session/prompt`，收到 `end_turn`，UI 显示 `after long Zed restore`（`restored-continued.png`）。随后正常退出 Zed 与私有 Xvfb。

## 原帧验证

`requests.jsonl` 含 3 条真实请求（initialize/load/prompt）；`responses.jsonl` 含 2109 条响应/通知。load 响应位于 0-based index 2106：前面恰有 2105 条同 session 历史 updates，随后匹配 id 的 `result={}`。逐条断言 seed 内容、补入消息 `messageId`、角色、正文与顺序；最后验证后续 prompt 的 `end_turn` 与 assistant 正文。全部断言通过。

- requests SHA256：`f8007b9f0a064c6d72e00e58f955fe5a89cdd0b6fd034c99a0bdbd6b493a79be`
- responses SHA256：`7cc838ce70bc5c6a893052820aeb0b185ae2d25de3765f65d8e9e307d27405ad`

## 结论与限制

1 条真实客户端冷启动/续答路径通过，失败 0、跳过 0。原帧完整核对所有 2105 条；UI 截图与交互验证历史尾部和续答。未逐条滚动核对全部 UI，未宣称最早消息可见截图或长历史工具混合客户端覆盖。工具关联继续由既有 R31 短历史客户端与 R34 单元/stdio投影门覆盖。

此验收使用最后一次严格 missing-WAL meta 修正之前的二进制；该修正只影响无 WAL 分支，本夹具存在完整 WAL，host/replay 实现保持。最终代码已重新构建并由完整 stdio 门验收，客户端流程结论按影响范围复用。源码/红绿门/最终构建与限制见 [`../acp-history-r34.log`](../acp-history-r34.log)。本目录只保留原帧与三张关键截图；临时配置、数据和进程收尾后清理。
