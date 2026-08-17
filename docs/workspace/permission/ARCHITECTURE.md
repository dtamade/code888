# workspace/permission ARCHITECTURE.md

> code888/workspace/permission — 权限裁决架构（Phase 0）

## 1. 模块位置

```
Surfaces → Runtime（Authorizing 阶段）
                ↓
            tools 执行前
                ↓
        ★ workspace/permission
           Decide(spec, ctx)
                │
                ├─ 只读 PermissionClass（protocol）
                ├─ 只读 logical_root（父 workspace）
                └─ 只读 allowlist（config）
                
并行兄弟：git（只读门面）· worktree（lifecycle）—— 本模块不调用它们
```

permission 是 workspace 域 L3 子模块，**安全裁决平面**：

- **上**：runtime / tools / 父 workspace 薄封装
- **下**：protocol 类型；config 策略数据
- **横向**：与 git/worktree **解耦**（无 uses 循环）

**核心原则**：`Decide` 只看 `PermissionClass`；工具名仅出现在拒绝理由；无 chdir；无删树。

---

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| Decide | 主入口；返回 `PermissionDecision` |
| class 策略表 | Pure…Meta 六路（+ 未知拒绝） |
| 路径检查 | Read/Write 相对 logical_root |
| Exec 白名单 | 强制；未命中 deny |
| Net 白名单 | 默认更严 |
| Meta 确认/信任 | need_confirm 或 trust 门闩 |
| Profile 顶层档位（D-Deep7） | 显式档位派生 trust；read-only 整类拒；写白名单收窄 workspace |
| 错误形状 | PermissionDenied(name, class) |

**禁止**：

- `if spec.name = ...` 作为允许/拒绝主路径
- 执行命令、写文件、Open git、CreateWorktree
- 修改 cwd / LogicalRoot
- 在 deny 时发 RemoveWorktree 或杀 Agent
- 缓存「一次允许永久允许」而不文档化（默认每次 Decide 独立，纯函数倾向）

---

## 3. 核心类型

```pascal
// 定义于 protocol，本模块消费
type PermissionClass = (Pure, Read, Write, Exec, Net, Meta);

type ToolSpec = record
  name       : string;
  input      : JSONSchema;
  class      : PermissionClass;
  sideeffect : SideEffect;
end;

type PermissionDecision = record
  allowed      : boolean;
  reason       : string;
  need_confirm : boolean;
end;

type PermissionContext = record
  logical_root    : Path;
  exec_allowlist  : TArray<string>;
  net_allowlist   : TArray<string>;
  trust           : TrustLevel;
  profile         : PermissionProfile;  // D-Deep7；ppUnspecified=未启用
  write_allowlist : TArray<string>;     // D-Deep7；空=根内全量
  call_input      : JSONValue;
end;

function Decide(spec: ToolSpec; ctx: PermissionContext): PermissionDecision;
```

### 3.1 类型角色

| 类型 | 角色 | 所有者 |
|------|------|--------|
| `PermissionClass` | 裁决主键 | protocol |
| `ToolSpec` | 声明 + class | protocol / tools 注册 |
| `PermissionContext` | 环境只读输入 | 父 workspace / config 填充 |
| `PermissionDecision` | 裁决输出 | 本模块 |
| `EPermissionDenied` | 错误契约 | 本模块 |

### 3.2 与父/兄弟

- 父可暴露 `workspace.Decide` 转发
- git/worktree **不**调用 Decide；工具写磁盘前由 runtime 调 Decide

---

## 4. 数据流

```mermaid
flowchart TD
    SPEC[ToolSpec] --> DEC[Decide]
    CTX[PermissionContext] --> DEC
    DEC --> OV{override?}
    OV -->|deny| D1[allowed=false]
    OV -->|allow| A0[allowed=true]
    OV -->|无| PROF{profile 派生}
    PROF -->|read-only| RO[trust=false;<br/>Write/Exec/Net 整类拒]
    PROF -->|workspace/full-access| WT[trust=true]
    PROF -->|未启用| OLD[原语义]
    RO --> C{PermissionClass}
    WT --> C
    OLD --> C
    C -->|Pure| A1[allowed=true]
    C -->|Read| P1[CheckPath read]
    C -->|Write| P2[CheckPath write 更严<br/>+ 写白名单 + 受保护]
    C -->|Exec| E1[CheckExecAllowlist]
    C -->|Net| N1[CheckNetAllowlist 更严]
    C -->|Meta| M1[trust / need_confirm]
    C -->|未知| D1
    P1 --> OUT[PermissionDecision]
    P2 --> OUT
    E1 --> OUT
    N1 --> OUT
    M1 --> OUT
    A1 --> OUT
    A0 --> OUT
    D1 --> OUT
```

### 4.1 Runtime 集成时序

```mermaid
sequenceDiagram
    participant RT as runtime
    participant PERM as permission
    participant T as tools
    participant WS as 父 workspace

    RT->>WS: 取 LogicalRoot / trust（只读）
    RT->>PERM: Decide(spec, ctx)
    Note over PERM: 分支仅依赖 class
    alt denied
        PERM-->>RT: allowed=false, reason(name,class)
        RT-->>RT: ToolResult error [Authorizing]
    else allowed 且 need_confirm
        PERM-->>RT: need_confirm=true
        RT->>RT: TUI/用户确认
    else allowed
        PERM-->>RT: allowed=true
        RT->>T: execute（相对 logical_root）
    end
```

### 4.2 路径检查（Read/Write）

```mermaid
flowchart LR
    IN[call_input.path] --> NORM[规范化]
    NORM --> REL{相对 logical_root?}
    REL -->|逃逸 .. 出根| DENY[deny]
    REL -->|在根内| CLS{class}
    CLS -->|Read| ROK[较宽策略]
    CLS -->|Write| WOK[更严：只读区/信任]
```

### 4.3 Exec 白名单

```mermaid
flowchart TD
    IN[Spec.Input / call_input] --> P[ExecCommandPrincipal 首 token + base]
    P --> WL{在 exec_allowlist?}
    WL -->|否| DENY[deny + reason 含 command]
    WL -->|是| OK[allow]
    NOTE[Spec.Name 仅进 reason 绝不进白名单键]
```

### 4.4 Net host 白名单

```mermaid
flowchart TD
    IN[call_input / Spec.Input] --> U[可选提取 url 字段]
    U --> H[NetHostFromInput]
    H --> M{精确或 .suffix 子域?}
    M -->|否| DENY[deny]
    M -->|是| OK[allow]
```

查询串 / 路径中偶然出现 allowlist 字符串 **不得** 放行。

### 4.5 Profile 顶层档位（D-Deep7）

```mermaid
flowchart TD
    CFG[config.toml<br/>permission.profile] --> PARSE[ParsePermissionProfile]
    PARSE -->|空| U[ppUnspecified<br/>未启用=旧语义]
    PARSE -->|read-only| RO[ppReadOnly]
    PARSE -->|workspace| WS[ppWorkspace]
    PARSE -->|full-access| FA[ppFullAccess]
    PARSE -->|非法| RO
    RO --> D[Decide 派生: trust=false<br/>Write/Exec/Net 整类拒]
    WS --> W[Decide 派生: trust=true<br/>write_allowlist 收窄 Write]
    FA --> F[Decide 派生: trust=true<br/>清 write_allowlist=根内全量<br/>受保护元数据仍拒]
```

- profile 是**裁决语义**层，不改白名单内容（Exec/Net 白名单照旧）
- 写白名单（对照 codex `writable_roots`）由 workspace 档组装点注入；full-access 放宽到根内全量但**不豁免** `IS_PROTECTED_METADATA`（防篡改 `.git`/`.code888`）
- 注入范围（2026-08-17 更新，三入口全接线）：cli `analyze --tools`（`Ctx.Profile := ParsePermissionProfile(cfg 'permission.profile')` + workspace/full-access 启动警告）、TUI NewBound（ProfileOverride + 交互确认，D-Deep7 刀 8）、server `--tools`（`PermissionProfileFromConfig` → `BuildDefaultPermissionContext` 同源，D-Deep7 刀 9 + 刀 13）；档位语义一致，见 `plans/m13-assembly-closure.md`

---

## 5. 邻模块交界

| 邻模块 | 方向 | 协议 | 说明 |
|--------|------|------|------|
| `protocol` | ← | PermissionClass, ToolSpec | 类型源头 |
| [父 workspace](../ARCHITECTURE.md) | ↔ | Decide 转发；logical_root | 不实现白名单细节 |
| [git](../git/ARCHITECTURE.md) | 无 | — | 解耦 |
| [worktree](../worktree/ARCHITECTURE.md) | 无 | — | 解耦 |
| `runtime` | ← | Authorizing | 调用 Decide |
| `tools` | ← | 执行前 | 必须已 allow |
| `config` | ← | allowlist / 严开关 | 数据不反向定义 class |
| `tui` | → 可选 | 确认 UI | 仅 need_confirm |
| `hooks` | 可选 | 审计事件 | 不改 Decide 纯结果语义 |

### 5.1 依赖方向

```
runtime / tools → permission → protocol
                     ↑
                   config（策略数据）
                     ↑
              父 workspace（logical_root 上下文）
```

- **禁止** permission → git/worktree/runtime 实现
- module-registry：允许 protocol；truth=focused-runtime

### 5.2 裁决矩阵（架构级）

| class | 路径 | 白名单 | 默认 | 失败 reason 必含 |
|-------|------|--------|------|------------------|
| Pure | — | — | allow | name+class（若拒） |
| Read | 是 | — | 相对宽 | name+class |
| Write | 是更严 | — | 更严 | name+class |
| Exec | — | **必须** | deny unless listed | name+class |
| Net | URL | **更严** | deny unless listed | name+class |
| Meta | — | trust/确认 | 常需确认 | name+class |
| 未知 | — | — | **deny** | name+class |

---

## 6. 状态机说明（无业务状态机）

permission **无** worktree 式状态机；裁决是**无会话持久状态**的函数调用（默认）。

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Deciding : Decide 进入
    Deciding --> Idle : 返回 PermissionDecision
    note right of Deciding
      无内部全局「已授权工具表」作为默认
      若实现会话级 remember，须显式文档与门测
    end note
```

### 6.1 与系统生命周期的隔离

| 系统动作 | permission |
|----------|------------|
| Cancel Agent | 无状态可丢；不影响树 |
| Cancel Workspace op | 无关 |
| BindWorktree / RootChanged | 仅下次 ctx.logical_root 变 |
| Subagent isolation=none | 同父 root 上下文再 Decide |

---

## 7. 不变量

### 7.1 裁决主键

1. **只看 `PermissionClass`，不看工具名**做允许/拒绝主路径
2. 工具名可出现在 **reason / 日志**，不可出现在 `case name of`
3. 每个 `ToolSpec` 必须带 class；缺 class 视为非法 → deny

### 7.2 策略严度

4. **Write / Net 默认更严**于 Read / 宽松 Net
5. **Exec 必须白名单**；空白名单 ⇒ 全 deny
6. 未知 class ⇒ **deny**

### 7.3 错误

7. **`PermissionDenied` / decision.reason 必须包含工具名和 class**
8. 映射到 ToolResult 时阶段为 **Authorizing**

### 7.4 与工作区不变量对齐

9. 路径检查相对 **逻辑根**（当前绑定树）；**不 chdir**
10. Decide 结果 **不**触发 RemoveWorktree / 不杀 Agent
11. **Cancel Agent ≠ 丢树**；**Cancel Workspace ≠ 丢 Agent** — permission 不参与这两类取消的级联
12. **Subagent 默认 isolation=none** — permission 仍按 class 裁决，不因 subagent 自动放宽 Exec

### 7.5 纯性与工程

13. 默认 **Decide 无副作用**（不写盘、不开网）
14. 不依赖 git 门面 / worktree 状态机
15. 改动前读 CONTRACT；class 枚举变更走 protocol
16. 通用 ACL 引擎若无 agent 语义可反哺 nextpas.core；本模块保留 PermissionClass 策略

### 7.6 并行提示（D6，供 runtime 调度）

17. Pure/Read → 可并行调度提示  
18. Write/Exec/Net/Meta → 串行提示  
    （调度在 runtime；permission 只提供 class，可导出只读映射表供门测）

---

## 8. 错误示例形状

```pascal
// decision.allowed = false
// decision.reason  = 'PermissionDenied tool=RunCommand class=Exec: not in allowlist'
```

| 场景 | reason 关键信息 |
|------|------------------|
| Exec 未白名单 | name, Exec, allowlist miss |
| Write 逃逸根 | name, Write, path escape |
| 未知 class | name, class 值, unknown |
| Net 拒绝 | name, Net, domain |

---

本文件作为 workspace/permission 架构文档。实现与 focused-gate 必须以 **Decide + 只看 class** 为准。
