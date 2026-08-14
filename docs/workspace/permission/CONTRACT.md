# workspace/permission CONTRACT.md

> code888/workspace/permission — 权限裁决契约（Phase 0）  
> 决策 **D6 / D25**；工具名→class 目录见 [`../../tools/CONTRACT.md`](../../tools/CONTRACT.md) §3。

## 1. 模块职责

对 `ToolSpec` 做 **PermissionClass 裁决**（`Decide`）。  
**只认 class，不看工具名**（名称仅用于错误信息与审计）。

## 2. 公开类型

类型权威在 **protocol**（`PermissionClass` / `ToolSpec`）。本模块消费之并定义裁决输出/上下文：

```pascal
// 与 protocol 一致
type PermissionClass = (pcPure, pcRead, pcWrite, pcExec, pcNet, pcMeta);

type PermissionDecision = record
  allowed      : boolean;  // 是否放行
  reason       : string;   // 拒绝时必含 工具名 + class（§5）
  need_confirm : boolean;  // 放行但要求用户确认（Meta 默认；trusted 可免）
end;

{ 环境只读输入：由父 workspace / config 填充 }
type PermissionContext = record
  logical_root   : string;        // 当前逻辑根；空 = 无根（仅允许相对路径）
  exec_allowlist : TStringArray;  // Exec 命令主名白名单；空 = 全 deny
  net_allowlist  : TStringArray;  // Net 域名白名单；空 = 全 deny
  trusted        : boolean;       // 信任门闩：Write 放行 / Meta 免确认
  call_input     : string;        // 工具调用参数（JSON 文本，仅供 reason/审计）
end;

function Decide(const spec: ToolSpec; const ctx: PermissionContext): PermissionDecision;
function Decide(const spec: ToolSpec): PermissionDecision;  // 等价 DefaultPermissionContext
```

## 3. 目录映射（D25，供人读；裁决仍只看 class）

| 工具 name（目录） | class | 并行（D6） |
|-------------------|-------|------------|
| ReadFile, ListDir, GitStatus, GitDiff | Read | 可并行 |
| WriteFile | Write | 串行 |
| Exec | Exec | 串行；**白名单** |
| FetchUrl | Net | 串行 |
| （系统压缩等） | Meta | 串行 |

实现 **禁止** `if name = 'ReadFile'` 式裁决；测试可注册假名同 class 验证「不看名」。

## 4. 不变量

1. Runtime / 本模块裁决 **只认 `PermissionClass`**，不看工具名（Exec/Net 白名单**内容**匹配除外）  
2. Write / Net / Exec / Meta 默认严于 Read / Pure  
3. **Exec 必须白名单**（配置或硬表）；非白名单 → denied  
4. 未知 class → denied  
5. `Decide` 为纯函数：无 IO、无会话状态（默认每次独立裁决）  
6. Read/Write 路径检查相对 `logical_root`；绝对路径逃逸 / `..` 出根 → denied（`PathNormalize` 折叠后前缀比较）；若上层提供 `canonical_root` 则双拼写检查（符号链接防护，D-Deep6）  
7. JSON 字段提取经 `nextpas.core.json`（纯内存解析，无 IO）；手写字符串扫描不得出现在裁决路径  
8. 改前读本 CONTRACT  

### 4.1 内容匹配细则（深化）

| class | 白名单 / 路径键 | 来源 | 规则 |
|-------|-----------------|------|------|
| **Exec** | 命令**主名** | `Spec.Input` 优先，空则 `call_input`；支持 JSON `command`/`cmd` | 首 token；含路径取 base（`/usr/bin/git` → `git`）。**禁止**用 `Spec.Name` 作白名单键（D25 工具名恒为 `Exec`）。**命令链 fail-closed**：含 `&&`/`\|\|`/`;`/`\|`/`$()`/反引号/`>` → deny（不拆解每段） |
| **Net** | **endpoint** | `call_input` 优先，空则 `Spec.Input`；支持 JSON `url` | 解析 scheme/host/port（非查询串子串）；allow 条目 host 精确或子域后缀（宽松）；deny 条目支持 `host`/`host:port`/`scheme://host[:port]` 精确匹配（对照 grok allow/deny 异构匹配） |
| **Read/Write** | path | `call_input.path` 优先，否则非空 `Spec.Input` | 空 path / 空 schema → **deny**；根内检查防前缀攻击（`/work/proj-evil` ⊈ `/work/proj`） |
| **Write** | — | — | 另需 `trusted=true`（严于 Read） |
| **Meta** | — | — | 允许；`need_confirm = not trusted` |
| **Read** | path | — | 放行（根内）；`need_confirm = not trusted`（S10：未信任需确认） |

### 4.2 deny 优先（D-Deep1）

`PermissionContext` 含可选 `exec_denylist` / `net_denylist`。裁决顺序：**deny 命中 → 直接拒**，否则走 allowlist。deny 优先于 allow，与 allowlist 是否为空无关。

### 4.3 实参来源优先级（D-Deep2）

`call_input` 为工具调用实参的权威来源；`Spec.Input`（JSON Schema）仅作 fallback 兼容简化输入。JSON 字段提取经 `nextpas.core.json`（`TryJsonParse` + `ObjectGet`），非法 JSON 安全降级为空。

公开 helpers：`CheckPath` / `CheckExecAllowlist` / `CheckExecDenylist` / `CheckNetAllowlist` / `CheckNetDenylist` / `ExecCommandPrincipal` / `NetHostFromInput` / `PathCandidate` / `HasCommandChain` / `IsProtectedMetadataPath`。

### 4.4 受保护元数据路径（D-Deep4）

`PermissionContext` 含可选 `protected_metadata_names`（默认 `['.git', '.code888']`）。**Write** 裁决时，路径任一段命中保护名 -> deny（防 agent 篡改仓库元数据 / 自身状态）。**Read** 不受限（读 `.git/config` 合法）。嵌套路径如 `sub/.git/hooks` 同样拒（分段检查）。对照 codex `forbidden_agent_metadata_write`。

### 4.5 Net endpoint port/scheme 区分（D-Deep5）

`NetEndpointFromInput` 提取 `scheme`/`host`/`port` 三元组（对照 codex `HostApprovalKey`）。条目匹配规则：
- **allow 条目**：host 精确或子域后缀（宽松，over-block 安全）；条目无 port/scheme 则不限制。
- **deny 条目**：支持 `host` / `host:port` / `scheme://host[:port]`；条目含 port 则要求 port 精确匹配；条目含 scheme 则要求 scheme 精确匹配（对照 grok allow/deny 异构匹配：deny 精确防 fail-open）。

### 4.6 符号链接双拼写防护（D-Deep6）

`PermissionContext` 含可选 `canonical_root`（由上层 workspace 在有 IO 的上下文调 `nextpas.core.fs.PathAbs`/realpath 后填充）。permission **不自己调 IO**（不变量 §5 不变）。`CheckPath` 三参数重载做双拼写前缀检查：
- **lexical 拼写**：`PathNormalize`（纯字符串，折叠 `..`）相对 `logical_root`
- **canonical 拼写**：相对 `canonical_root`（解析符号链接后的真实根）
- 任一拼写出根 → deny（fail-closed）；`canonical_root` 为空时退化为纯 lexical（向后兼容）

对照 codex `normalized_and_canonical_candidates`（`permissions.rs:1460-1479`）：codex 在 permission 内直接调 `canonicalize`（IO），code888 改为上层提供 canonical——比 codex 更分层干净（permission 仍纯函数）。

### 4.7 PermissionProfile 顶层维度（D-Deep7，2026-08-14 对照登记）

> 对照：codex permission profile 分层（profile 组合决策维度）。
> code888 `Decide` 纯函数无 IO 已领先（codex 裁决内含 canonicalize IO）；profile **只加数据不加 IO**。

- **Profile 维度**：`read-only` / `workspace` / `full-access` —— 纯数据 + TOML（config 层链，M9），**决议仍只认 `PermissionClass`**（不变量 §1 不变）。
- **`Ctx.Trusted` 并入 profile 派生**：`read-only` → Trusted=false（一切 `need_confirm`）；`workspace` → Trusted=true（白名单内直接放行，见下表）；`full-access` → Trusted=true + Write 白名单放宽到根内全量。
- **映射裁决表（D-Deep7）**：

| Profile | Read | Write | Exec | Net | Meta |
|---------|------|-------|------|-----|------|
| `read-only` | 放行（根内） | deny | deny | deny | `need_confirm` |
| `workspace` | 放行 | 白名单内直放 | 白名单直放 | 白名单直放 | 直放 |
| `full-access` | 放行 | 根内直放 | 白名单直放 | deny（默认） | 直放 |

- profile 缺失 / 非法 → 降级 `read-only`（fail-closed）；显式配置 `workspace` 及以上需确认意图（防误配放开权限）。

## 5. 错误契约

- `PermissionDenied` / `decision.reason` 必须包含 **工具名** 与 **class**（审计需要名；裁决逻辑仍不靠名）
- 形状建议：`PermissionDenied tool=<name> class=<class>: <detail>`
- 映射到 ToolResult 时阶段为 **Authorizing**  

## 6. 开发契约

- 补丁不跨模块  
- 不在此实现工具 body  
- class 枚举变更同步 protocol + tools 目录  

## 7. 相关文档

| 文档 | 说明 |
|------|------|
| [../../tools/CONTRACT.md](../../tools/CONTRACT.md) | D25 目录 |
| [../../protocol/CONTRACT.md](../../protocol/CONTRACT.md) | 类型 |
| [../../design-conventions.md](../../design-conventions.md) | D6 / D25 |

---

本文件作为 workspace/permission 层稳定契约。
