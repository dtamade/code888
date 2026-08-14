# M12 S10 注入截断设计

> 2026-08-05 · 文档/文件注入的上下文预算（S9 无上限会爆 prompt）

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| opencode | token 预算管理（截断+标记） | 字节预算 + 截断标记 | 精确 token 计数（无 tokenizer） |
| codex | context window 管理 | 单文件上限 | — |
| 本项目 tools S4 | MAX_OUTPUT_BYTES + `...[truncated]` 标记 | 截断格式对齐 | — |

**落定**：
- `MAX_INJECT_BYTES_PER_FILE = 32768`（32 KB/文件）
- `MAX_INJECT_BYTES_TOTAL = 131072`（128 KB/次 turn 总预算；超限后续文件跳过）
- 截断标记 `...[truncated: N more bytes]`（对齐 tools 格式）
- 文档表内容与磁盘回退**统一**在组装点截断

## 2. 验证

- 门测 +2：40KB 文档 → 截断标记 + 注入内容 < 原文；两个 80KB 文档 → injected=1（总预算）
- mutation：去截断 → 门测红

## 3. 文件

- `src/code888.server.agent.pas`（TruncateInject + 总预算）
- `tests/server/test_agent.lpr` +2
- CONTRACT/ROADMAP

## 4. 不做

- 真实 token 计数、截断策略配置化
