# workspace/permission/README.md

> **状态**：M4 DONE · 门测 `make test-permission` · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../../plans/ROADMAP.md`](../../plans/ROADMAP.md) §1.3
> code888/workspace/permission — 权限裁决导航（Phase 0）

## 1. 模块职责

`workspace/permission` 是 code888 的**权限裁决器**：在工具真正执行前，根据 `ToolSpec` 声明的 **`PermissionClass`** 做出允许 / 拒绝 /（可选）需确认的决定。公开主入口是 **`Decide`**。

**核心原则：裁决只看 `PermissionClass`，不看工具名。**

这意味着：

- 同 class 的工具走同一策略路径，无法靠改名绕过
- 新工具只需声明正确 class，不必改裁决主干
- 策略变更集中在本模块 + config，不散落 tools 实现

具体职责：

1. **`Decide(spec[, ctx]) → PermissionDecision`** — 纯裁决入口
2. **按 class 分支** — Pure / Read / Write / Exec / Net / Meta 各策略
3. **Write/Net 默认更严**；**Exec 必须白名单**
4. **错误** — `PermissionDenied` 必须含**工具名与 class**（名仅用于诊断，不参与分支）
5. **与逻辑根协作** — 路径类检查相对父 Workspace 逻辑根（只读上下文），**不 chdir**

**不做**：

- 不执行工具（tools）
- 不定义 `PermissionClass` 枚举源头（protocol 定义，本模块消费）
- 不管理 worktree lifecycle / git 句柄
- 不拥有 cwd；不因裁决失败 Cancel Agent 或删树
- 不按工具名写死 if name = 'ReadFile' 主路径

---

## 2. 核心概念

### 2.1 PermissionClass（来自 protocol）

```pascal
type PermissionClass = (Pure, Read, Write, Exec, Net, Meta);
```

| class | 含义 | 默认裁决倾向 | 与 D6 并行 |
|-------|------|--------------|------------|
| Pure | 无副作用计算 | 自动允许 | 可并行 |
| Read | 只读 | 路径在逻辑根策略内则允许 | 可并行 |
| Write | 写入 | **更严**路径策略 | 串行 |
| Exec | 执行命令 | **必须白名单** | 串行 |
| Net | 网络 | **更严**域名/策略 | 串行 |
| Meta | 元操作（压缩历史等） | 常需确认 / 信任 | 串行 |

### 2.2 ToolSpec（消费方输入）

```pascal
type ToolSpec = record
  name       : string;           // 仅错误信息 / 审计
  input      : JSONSchema;       // 及实际调用 input 由 ctx 携带
  class      : PermissionClass;  // Decide 主键
  sideeffect : SideEffect;
end;
```

### 2.3 PermissionDecision

```pascal
type PermissionDecision = record
  allowed : boolean;
  reason  : string;     // 拒绝时必须可读；含 name + class
  need_confirm : boolean; // Meta 等可选
end;
```

### 2.4 Decide

```pascal
function Decide(spec: ToolSpec): PermissionDecision;
// 或
function Decide(spec: ToolSpec; ctx: PermissionContext): PermissionDecision;

type PermissionContext = record
  logical_root   : Path;          // 来自父 Workspace；只读
  exec_allowlist : TArray<string>;
  net_allowlist  : TArray<string>;
  trust          : TrustLevel;
  profile        : PermissionProfile;  // D-Deep7：显式档位；ppUnspecified=未启用
  write_allowlist: TArray<string>;     // D-Deep7：workspace 档写路径白名单；空=根内全量
  // 实际调用参数（path/cmd/url）供 class 内检查
  call_input     : JSONValue;
end;

type PermissionProfile = (ppUnspecified, ppReadOnly, ppWorkspace, ppFullAccess);
```

### 2.5 裁决流程（概念）

```
ToolSpec
  → 读取 class（忽略 name 主分支）
  → M11 override（deny 先 / allow 次；用户显式授权）
  → D-Deep7 profile 派生（显式档位主导 trust：
      read-only → trust=false + Write/Exec/Net 整类拒；
      workspace/full-access → trust=true；未启用 → 原样）
  → case class of
      Pure → allow
      Read → CheckPath(read 策略)
      Write → CheckPath(write 更严) [+ 写白名单 + 受保护元数据]
      Exec → CheckExecAllowlist
      Net → CheckNetAllowlist（更严）
      Meta → trust / need_confirm
      else → deny
  → PermissionDecision
```

---

## 3. 公开入口

| 入口 | 说明 |
|------|------|
| `Decide` | **主入口**；只按 class 裁决 |
| `ParsePermissionProfile` | D-Deep7：档位词面解析（空→未启用；非法→read-only） |
| `PermissionProfileToStr` | 档位词面输出 |
| `CheckPath` | Read/Write 内部或测试暴露 |
| `WriteAllowRoot` | 写白名单条目归一（相对按逻辑根解析，绝对原样） |
| `CheckExecAllowlist` | Exec 内部 |
| `CheckNetAllowlist` | Net 内部 |

父 workspace 可提供薄封装 `workspace.Decide` → 本模块。

完整不变量见 **[CONTRACT.md](CONTRACT.md)**。架构见 **[ARCHITECTURE.md](ARCHITECTURE.md)**。

Unit：`code888.workspace.permission`。

---

## 4. 典型用法

### 4.1 Runtime 在执行前 Decide

```pascal
decision := Permission.Decide(spec, ctx);
if not decision.allowed then
begin
  // ToolResult.error 阶段 Authorizing
  raise EPermissionDenied.Create(decision.reason);
  // reason 含 spec.name 与 class 文本
end;
Tools.Execute(call);  // 路径相对 logical_root，不 chdir
```

### 4.2 同 class 不同名 — 同策略

```pascal
// ReadFile 与 ReadFile2 只要 class=Read，Decide 主干相同
// 禁止：if spec.name = 'ReadFile' then ...
```

### 4.3 Exec 白名单

```pascal
ctx.exec_allowlist := ['git', 'fpc'];
spec.name := 'Exec';           // D25 目录名；不进白名单键
spec.input := 'git status';    // 或 {"command":"git status"}
// 主名 git → allow；rm → denied
// 禁止：靠改 name='git' 绕过
```

### 4.4 Write 严于 Read

```pascal
// 同一路径：Read 可能 allow，Write 可能 deny（只读区 / 信任不足）
```

### 4.5 与 Workspace 取消无关

```pascal
// Decide=deny  ≠  RemoveWorktree
// Decide=deny  ≠  Cancel Agent
// 仅阻止本次工具执行
```

### 4.6 Subagent / isolation

```pascal
// permission 不创建 worktree
// Subagent isolation=none 时仍 Decide；共享逻辑根上下文
```

### 4.7 PermissionProfile（D-Deep7）

```pascal
// config.toml:  permission.profile = "workspace"
// 显式档位主导 trust；read-only 整类拒绝 Write/Exec/Net（不查白名单）

ctx := DefaultPermissionContext;
ctx.Profile := ParsePermissionProfile('workspace');  // cli 从 config 键装载
ctx.WriteAllowlist := ['/work/proj/src'];            // workspace 档写白名单

// read-only 语义示例（fail-closed 降级）：非法值也落这档
ctx.Profile := ParsePermissionProfile('bogus');      // → ppReadOnly
```

---

## 5. 依赖与边界

```
protocol（PermissionClass / ToolSpec 形状）
        ↑ 消费类型
tools / runtime
        ↓ Decide
workspace/permission（本模块）
        ↑ ctx.logical_root
父 workspace（只提供上下文，不实现策略表）
```

| 邻模块 | 方向 | 说明 |
|--------|------|------|
| [protocol](../../protocol/README.md) | ← 类型 | class / ToolSpec |
| [父 workspace](../README.md) | ↔ | 编排入口；提供 logical_root |
| [git/](../git/README.md) | 无 | 不裁决 git 句柄 |
| [worktree/](../worktree/README.md) | 无 | 不驱动状态机 |
| `tools` | ← 调用前 | 必须先 Decide |
| `runtime` | ← | Authorizing 阶段 |
| `config` | ← | 白名单 / 严策略开关 |
| `tui` | → 可选 | need_confirm 时展示 |

**依赖方向**（module-registry）：允许 protocol；truth=focused-runtime。

### 5.1 补丁规则

1. 先读 CONTRACT
2. 新增 class 分支必须同步 protocol 与 focused-gate 矩阵
3. 禁止引入「按工具名」主路径特例（审计日志可记 name）
4. 不把文件系统写操作放进 Decide

---

## 6. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | class、不变量、PermissionDenied |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 裁决流、矩阵、邻接、不变量 |
| [tests/focused-gate.md](tests/focused-gate.md) | Decide 全 class 门测 |
| [../README.md](../README.md) | 父编排 |
| [../git/README.md](../git/README.md) | 边界：只读门面 |
| [../worktree/README.md](../worktree/README.md) | 边界：lifecycle |
| [../../protocol/README.md](../../protocol/README.md) | PermissionClass 定义 |
| [../../design-conventions.md](../../design-conventions.md) | D6 并行；权限只看 class |
| [../../module-registry.md](../../module-registry.md) | permission L3 |
| [../../tools/README.md](../../tools/README.md) | 执行方（若存在） |
| [../../runtime/README.md](../../runtime/README.md) | Authorizing |

---

本文件作为 workspace/permission 导航。主入口名 **Decide**；类型与 CONTRACT / protocol 一致；与父模块及兄弟模块互相链接。
