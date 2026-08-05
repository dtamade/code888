# M12 S7 LSP textDocument 文档注册表设计

> 2026-08-05 · D24 VSCode 双路径的 LSP 侧最小闭环

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| opencode | LSP server + document 状态（编辑器语义） | 文档注册表 + capabilities 声明 | 语法级语义（hover/def）——code888 无解析器需求 |
| codex | 无 LSP | — | — |

**落定**：
- 文档 = **server 级注册表**（LSP 语义：didOpen 无 sessionId；VSCode 窗口 = 进程 = D24 语义）
- `initialize` capabilities 扩展 `textDocumentSync: {openClose: true, change: 2(full)}`
- 通知：`textDocument/didOpen`（params.text 全量）、`textDocument/didChange`（contentChanges 末项 text 全量替换）、`textDocument/didClose`（移除）；缺/坏 uri → 静默忽略（通知无响应）
- 请求 `code888/documents` → `{documents:[{uri,length}]}`（D24 插件查询 + 测试可观察）
- 内容不进 runtime 消息（S8 turn 上下文注入另行设计）

## 2. 验证

- 门测 +4：capabilities 含 textDocumentSync；didOpen → documents 返回；didChange/didClose 更新/移除；坏 uri 忽略
- mutation：去 didOpen 注册 → documents 测试红

## 3. 文件

- `src/code888.server.agent.pas`
- `tests/server/test_agent.lpr` +4
- CONTRACT/ROADMAP

## 4. 不做

- 语法语义/诊断、daemon、文档内容注入 turn（S8）
