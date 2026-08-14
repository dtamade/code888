# M11 S2 cli analyze --tools 设计（runtime 首个工具装配消费者）

> 2026-08-05 · analyze 从纯对话升级为「可装配工具」

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | exec/read/write/list 等内置工具注册进 provider，默认全开 | 内置工具集合开箱即用 | 默认全开 |
| opencode | 工具在运行时装配，`run` 默认携带 | cli 侧装配点 | — |
| grok | — | — | — |

**落定**：`code888 analyze --tools <prompt…>` 布尔旗标（任意位置，`--config` 同款解析）→ `RegisterPhase3Tools`（幂等，M7 已实现 6 内置工具；exec 保持 Phase 3 拒绝桩——安全默认，显式 enable 留后续刀）→ `SetTools(ListToolSpecs)` + `SetPermissionContext(DefaultPermissionContext)`（M4）；无旗标 = 纯对话（现状不变）。

## 2. 验证

- **tools 门测 +1**：`RegisterPhase3Tools` 幂等（重复调用注册数不变）+ 6 工具可 `FindToolSpec`
- **phase1 +1**：`analyze --tools hello` → 0 + 消息落盘（fake provider 不发 tool_use，工具不执行；装配路径不炸即达意）
- mutation：删 exec 注册（在 RegisterPhase3Tools 临时去掉）→ tools 门测红
- cli 装配无外部观察点 → mutation 落在 tools 层

## 3. 文件

- `src/code888.cli.pas`（uses code888.tools + permission；`--tools` 提取 + 装配）
- `tests/tools/test_tools.lpr`、`tests/phase1/test_phase1.lpr`
- 文档：`docs/cli/CONTRACT.md`、ROADMAP

## 4. 不做

- exec 真执行（拒绝桩保持）、--provider 旗标、permission allowlist 配置面
