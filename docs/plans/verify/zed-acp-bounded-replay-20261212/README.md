# R36 — Zed 1.32.0 超旧上限完整恢复

## 环境与真实操作

2026-12-12，本机Zed `1.32.0+stable.402.53049128656d3c46bf910399794d78b2ae83c10e`，私有Xvfb `:151`（1920×1200），隔离HOME/CODE888_HOME、XDG路径和 `--user-data-dir=/tmp/code888-r36-zed/data`；`ZED_ALLOW_EMULATED_GPU=1`使用软件GPU。全局用户设置保持。

- 二进制：R36 worktree `build/bin/code888 acp`，provider=replay，离线fixture，无公网模型/API key。
- 项目：`/tmp/code888-r36-zed/project`；session `acp-01a269f374657bbba5e30765253bc4b5`。
- UI选择External Agents→code888，输入 `R36 Zed seed` 并收到 `R36 Zed seed reply`，保存 `seed.png` 和seed双向原帧。正常退出所有隔离Zed/ACP/Xvfb。
- 离线基于真实WAL的user envelope扩展至4105条：保留真实前两条，3..4105使用 `r36-zed-message-N`、奇数user/偶数assistant、正文 `R36 complete history message N of 4105`；同步meta计数。`fixture-provenance.json`记录4105消息/4112事件与冷启动前WAL/meta SHA256。此为确定性历史夹具，非4105次真人交互。
- 同一隔离user-data冷启动，实际请求 `session/load`，UI恢复历史尾部（`cold-restored.png`）。代理通过 `tee requests-cold.jsonl | <binary> acp | tee responses-cold.jsonl` 录制原帧。
- load成功后，核对WAL/meta与冷启动前SHA256完全一致。UI输入 `continue after 4105 history messages`，收到 `R36 continued after 4105 restored messages`，显示见 `restored-continued.png`。随后正常退出Zed/ACP及私有Xvfb。

## 逐条原帧验收

3条冷启动请求initialize/load/prompt；4109条响应/通知。匹配load响应为 `{}`，位于0-based index 4106；此前恰有4105条同session历史更新。逐条断言前两条seed正文、后续全部messageId/角色/正文/顺序；断言恢复后同session prompt匹配 `end_turn` 和assistant正文。1条完整真实客户端用户路径通过、失败0、跳过0。

- requests-cold SHA256：`b246ba6208aa5eb80aaceeb255e622abc66b599b148e45a845c74f08e20210fd`
- responses-cold SHA256：`715b06b54ab5c865f9c87f4c94a73fca9a3148b8e5321692a17334c2da6ce9ab`

完整原帧验证所有4105条；UI验证恢复尾部、导航和续答可见区域，未逐条滚动核对全部UI，也未宣称最早历史截图。长工具混合客户端仍未覆盖，工具身份/批次边界由单元和既有短工具客户端证据验证。该existing-WAL客户端路径未改外部客户端，不使用自定义页方法、v2 replay_complete或公网服务。

技术取舍、旧host红门、全部预算与最小充分验证见 [`../acp-bounded-replay-r36.log`](../acp-bounded-replay-r36.log)。本目录保留原帧、夹具指纹与三张关键截图，临时数据完成归档字节校验后清理；所有worktree/分支保留。
