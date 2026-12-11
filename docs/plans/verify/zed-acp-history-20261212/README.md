# R31 — Zed 跨进程 ACP 历史恢复

- 时间：2026-12-12 03:13–03:53（+0800）。
- 客户端：Zed 1.32.0，命令 `/home/dtamade/.local/bin/zed`；私有 Xvfb `:99`；隔离 `--user-data-dir`、`HOME`、`CODE888_HOME` 与 replay fixture。没有改用户全局配置。
- 目的：确认同一个 Zed 本地线程在客户端完全退出、进程重启后，是否由 `session/load` 恢复可见 transcript，并能继续对话；另单独确认工具调用及完成结果的恢复展示。

## 文本往返

真实 Zed 新建线程并发送初始文本，UI 显示 user 与 assistant 消息 `before restart`。结束 Zed 进程后用同一 user-data 重新启动，stdio 录制显示 Zed 发送 `session/load`，session id 为 `acp-01a266947df57f0381c2cc5b80346e17`。进程返回 `user_message_chunk` 和 `agent_message_chunk` 两个历史更新及 `{}`；Zed UI 重现两条消息。恢复后发送 `continue after restart`，请求成为 `session/prompt`，新 user 消息与 assistant 回复显示在同一线程。

证据：`requests-text.jsonl`、`responses-text.jsonl`、`text-before-restart.png`、`text-restored-and-continued.png`。

## 工具往返

另建真实 Zed 线程，请求读取隔离项目 `README.md`。运行时输出 `tool_call`（ReadFile，pending）与 `tool_call_update`（completed，rawOutput 含 README 文本），Zed UI 显示 ReadFile 工具行及 assistant 回复。再次完全退出并重启后，Zed 对同一 session id `acp-01a266a1300a7641827b9312996a8cfa` 发 `session/load`；ACP 在响应前再次发送 user、工具调用、完成更新（含原始 README 输出）及 assistant 更新。Zed UI 恢复 user/assistant 消息和 ReadFile 工具行；展开工具行可见 `README.md` 输入及原始输出文本。

证据：`requests-tool.jsonl`、`responses-tool.jsonl`、`tool-before-restart.png`、`tool-restored.png`、`tool-restored-details.png`。

## 结论与边界

R31 的真实客户端验收通过。观察到的行为与 ACP `session/load` 历史投影一致，没有证据支持本轮存在客户端或应用缺陷，也没有代码修复。协议端 `session/resume` 静默语义沿用 R28 测试；本轮实客户端冷启动路径实际使用 `session/load`。只覆盖一段文本 transcript 和一个只读工具调用，不代表长历史分页、所有工具类型或其他 ACP 客户端的行为。

下一项债务沿用已记录的 ACP 生命周期缺口：缺少 `session/delete` 处理器，而既有 CLI `session delete` 已有显式 `--yes`、活动租约拒绝、删除与审计流程。此项与已通过的跨进程恢复、长历史分页分别立项；实现前须先完成五仓对照和 ACP 与 CLI 删除所有权/确认语义设计。

## 运行进程与复现

完成时 Zed 与 code888 ACP 进程均已退出；由本轮启动的 Xvfb 已停止。隔离 user-data 和 fixture 曾位于 `/tmp/code888-r31-zed/`，仅保留本目录中的 ACP JSONL 与截图。真实二进制由本轮 `make code888` 生成；协议端 R28 的 13 个 ACP 场景沿用原记录，没有在本轮重复执行。
