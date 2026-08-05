# M12 S8 文档注入 turn 设计

> 2026-08-05 · D24 VSCode 插件把已打开文档内容交给 agent

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| opencode | @file 引用在 server 层解析并注入 prompt | server 层组装，不侵入 runtime 消息模型 | — |
| codex | agent SDK 上下文参数 | 请求级可选参数 | — |

**落定**：
- `code888/turn/run` params 可选 `files: [uri,...]`
- server 从 S7 文档表取内容，组装块：`<file uri=...>\n内容\n</file>`，多文件 + 用户文本拼接为一条 `RunTurnText`（runtime 零改动，薄编排）
- 未打开文档 → 跳过（LSP 语义：只处理已打开文档）；响应 `{assistant, injected: N}`（向后兼容加字段）
- 注入格式：服务端实现细节，文档化即可

## 2. 验证

- 门测 +3：files 注入（provider 收到内容 + injected=N）；未打开文档跳过；空 files 正常 turn
- mutation：去注入组装 → 门测红

## 3. 文件

- `src/code888.server.agent.pas`（files 解析 + 组装 + injected）
- `tests/server/test_agent.lpr` +3（专用记录 provider）
- CONTRACT/ROADMAP

## 4. 不做

- 磁盘读未打开文档、目录注入、token 截断策略（S9）
