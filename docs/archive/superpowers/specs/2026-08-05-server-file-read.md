# M12 S9 files 磁盘读取设计

> 2026-08-05 · turn/run files 对齐 CLI @file：未打开文档从磁盘读

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | @file 磁盘读 + cwd 相对 | 磁盘回退 | 无边界读取 |
| opencode | @file 读 + workspace root 校验 | root 内才读 | — |

**落定**：
- `files:[uri]` 解析顺序：S7 文档表命中 → 用文档内容（不碰磁盘）；未命中 → 磁盘读
- `file:///abs/path` → 路径；必须位于 session root 内（前缀校验，对齐 M4 CheckPath 语义，薄编排不引权限模块）→ 才 `ReadFileText`
- 越界/不存在/读失败 → 跳过（injected 不计数）；响应不变（`{assistant, injected}`）
- 逻辑根 = create 时的 root 参数（Snapshot.Root）

## 2. 验证

- 门测 +3：磁盘文件注入（injected=1 + 内容可达）；root 外跳过；不存在跳过
- mutation：去磁盘回退 → 门测红

## 3. 文件

- `src/code888.server.agent.pas`（磁盘回退 + root 校验 + file:// 解析）
- `tests/server/test_agent.lpr` +3
- CONTRACT/ROADMAP

## 4. 不做

- daemon/socket、token 截断、uri 相对化
