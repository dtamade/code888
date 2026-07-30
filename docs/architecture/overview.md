# code888 架构总览

> **第一公理**：在 **nextpas.core** 上生长 agent 语义。  
> 路径与反哺：[`../nextpas-core-bridge.md`](../nextpas-core-bridge.md)。

## 1. 两层 + 五平面

```text
code888.*     agent 语义 + 自写协议适配
      ↓ 只 uses facade
nextpas.core.*   唯一能力底座（http git tui toml fs json process …）
      ↓
平台 / libgit2 / OS     （仅 core 内部）
```

五平面（依赖朝下）：

```text
Surfaces (cli / tui / server)
    ↓ Command / Snapshot
Runtime
    ↓
Session · Tools · Workspace · Provider · Config · Hooks
    ↓
Protocol（最稳，纯数据）
    ↓
nextpas.core.*
```

## 2. 交界

| 从 | 到 | 契约 |
|----|-----|------|
| Surface | runtime | RunTurn / Cancel / GetState / CliCommand |
| runtime | workspace | WorkspaceCommand |
| runtime | provider | **TLLMProvider only**（其下 core.http） |
| tui | core.tui | 呈现；agent 仍经 runtime |
| * | core | 已登记 facade only |

## 3. 不变量

1. 底层能力 **不**在 code888 再实现第二套  
2. **无**厂商 SDK；LLM 协议适配自写  
3. Agent 不 chdir；Git 只经 **core.git**  
4. 通用缺口 **反哺 core**  
5. grok/codex **不是**依赖  

## 4. 相关

| 文档 | 用途 |
|------|------|
| [design-conventions.md](../design-conventions.md) | §0 公理、D1–D28 |
| [module-registry.md](../module-registry.md) | 依赖表（含 core） |
| [nextpas-core-bridge.md](../nextpas-core-bridge.md) | 底座细则 |
| [plans/vendor-protocols.md](../plans/vendor-protocols.md) | 协议适配器登记 |
