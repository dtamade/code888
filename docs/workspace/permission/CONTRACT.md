# workspace/permission CONTRACT.md

> code888/workspace/permission — 权限裁决契约（Phase 0）  
> 决策 **D6 / D25 / D33**；工具名→class 目录见 [`../../tools/CONTRACT.md`](../../tools/CONTRACT.md) §3。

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
  exec_allowlist : TStringArray;  // Exec 命令主名白名单；显式非空即配置值；缺失/空 → workspace/full-access 用 R-B23 默认只读集（ls/pwd/cat/head/tail/wc/grep/git/stat，git 仍过 D-Deep8 风险门），其余档位空=全 deny
  net_allowlist  : TStringArray;  // Net 域名白名单；空 = 全 deny
  trusted        : boolean;       // 信任门闩：Write 放行 / Meta 免确认
  profile        : TPermissionProfile;  // D-Deep7：显式档位；ppUnspecified=未启用
  write_allowlist: TStringArray;  // D-Deep7：workspace 档写路径白名单（绝对路径前缀；空=根内全量）
  call_input     : string;        // 工具调用参数（JSON 文本，仅供 reason/审计）
end;

type PermissionProfile = (ppUnspecified, ppReadOnly, ppWorkspace, ppFullAccess);

function ParsePermissionProfile(const s: string): PermissionProfile;  // 空→ppUnspecified；非法→ppReadOnly（fail-closed）
function PermissionProfileToStr(const p: PermissionProfile): string;

function Decide(const spec: ToolSpec; const ctx: PermissionContext): PermissionDecision;
function Decide(const spec: ToolSpec): PermissionDecision;  // 等价 DefaultPermissionContext

{ F01 增量（additive；旧字段/旧调用语义保持） }
type PermissionMode = (pmUnspecified, pmManual, pmAcceptEdits, pmPlan,
                       pmDontAsk, pmBypass, pmAuto);
type PermRuleSource = (prsUnspecified, prsSession, prsProject,
                       prsUser, prsManaged, prsRequirements);

// PermissionContext.Mode: PermissionMode（0 值=未配置，保持 0.2.0 profile 行为）
// PermRule.Source: PermRuleSource（0 值=旧配置，按 user 参与解释/排序）
// PermissionDecision.Source/Rule: 命中规则来源与原文（explain/审计）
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

1. Runtime / 本模块裁决默认走 `PermissionClass` 策略；**D33 规则层优先于 class 策略**（静态 Rules + Learned 拼接 last-match-wins），档位底线（read-only 档 Write/Exec/Net）不可被规则放宽；Exec/Net 白名单**内容**匹配仍在策略内部  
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
| **Exec** | 命令**主名** | `Spec.Input` 优先，空则 `call_input`；支持 JSON `command`/`cmd` | 首 token；含路径取 base（`/usr/bin/git` → `git`）。**禁止**用 `Spec.Name` 作白名单键（D25 工具名恒为 `Exec`）。未闭合引号 → 空主名（与执行侧 `TokenizeCommandLine` 整行非法一致 fail-closed，B127；首空格即停会漏看后续引号，故整行扫描）。**命令链 fail-closed**：含 `&`/`;`/`|`/`$()`/反引号/`>` → deny（不拆解每段；`&` 蕴含 `&&`、`|` 蕴含 `||`，后台执行 `A & B` 亦链式） |
| **Net** | **endpoint** | `call_input` 优先，空则 `Spec.Input`；支持 JSON `url` | 解析 scheme/host/port（非查询串子串）；allow 条目 host 精确或子域后缀（宽松）；deny 条目支持 `host`/`host:port`/`scheme://host[:port]` 精确匹配（对照 grok allow/deny 异构匹配）；条目带路径/查询/片段时仅 `host[:port]` 参与判定（B101，防复制粘贴 URL 静默永不命中） |
| **Read/Write** | path | `call_input.path` 优先，否则非空 `Spec.Input` | 空 path / 空 schema → **deny**；根内检查防前缀攻击（`/work/proj-evil` ⊈ `/work/proj`）；退化根 fail-closed（空根仅空对空，`/` 根仅自等，不展开覆盖） |
| **Write** | — | — | 另需 `trusted=true`（严于 Read） |
| **Meta** | — | — | 允许；`need_confirm = not trusted` |
| **Read** | path | — | 放行（根内）；`need_confirm = not trusted`（S10：未信任需确认） |

### 4.2 deny 优先（D-Deep1）

`PermissionContext` 含可选 `exec_denylist` / `net_denylist`。裁决顺序：**deny 命中 → 直接拒**，否则走 allowlist。deny 优先于 allow，与 allowlist 是否为空无关。

### 4.3 实参来源优先级（D-Deep2）

`call_input` 为工具调用实参的权威来源；`Spec.Input`（JSON Schema）仅作 fallback 兼容简化输入。JSON 字段提取经 `nextpas.core.json`（`TryJsonParse` + `ObjectGet`），非法 JSON 安全降级为空。
**修复登记（2026-08-15）**：`ExecInputCandidate` 曾以 `Spec.Input` 优先（runtime 场景会拿 schema 当命令文本，Exec 裁决恒拒绝）；已对齐 `PathCandidate`——`call_input` 优先、`Spec.Input` 兜底（门测 `runtime exec timeout config (S12)` 覆盖回归）。

公开 helpers：`CheckPath` / `CheckExecAllowlist` / `CheckExecDenylist` / `CheckNetAllowlist` / `CheckNetDenylist` / `ExecCommandPrincipal` / `NetHostFromInput` / `PathCandidate` / `HasCommandChain` / `IsProtectedMetadataPath` / `GitCommandRisk`（D-Deep8）。

### 4.4 受保护元数据路径（D-Deep4）

`PermissionContext` 含可选 `protected_metadata_names`（默认 `['.git', '.code888']`）。**Write** 裁决时，路径任一段命中保护名 -> deny（防 agent 篡改仓库元数据 / 自身状态）。**Read** 不受限（读 `.git/config` 合法）。嵌套路径如 `sub/.git/hooks` 同样拒（分段检查）。对照 codex `forbidden_agent_metadata_write`。

### 4.5 Net endpoint port/scheme 区分（D-Deep5）

`NetEndpointFromInput` 提取 `scheme`/`host`/`port` 三元组（对照 codex `HostApprovalKey`）。条目匹配规则：
- **allow 条目**：host 精确或子域后缀（宽松，over-block 安全）；条目无 port/scheme 则不限制。
- **deny 条目**：支持 `host` / `host:port` / `scheme://host[:port]`；条目含 port 则要求 port 精确匹配；条目含 scheme 则要求 scheme 精确匹配（对照 grok allow/deny 异构匹配：deny 精确防 fail-open）。
- **R932 authority 解析（2026-11-06）**：`NetEndpointFromInput` 按 RFC 3986 与传输面 `nextpas.core.http.base.TUrl.Parse` 同形——只接受显式 `scheme://`；authority 到首个 `/`/`?`/`#`；取**最后一个** `@` 剥 userinfo 后才拆 host:port；IPv6 走 `[addr]` / `[addr]:port`，host 返回不带方括号；端口 0..65535，坏端口整条 URL 不可用（Host=''）。旧手写解析先按 `:`+数字拆端口，`https://allowed.com:443@evil.com/` 被判成 `allowed.com`（传输按 RFC 连到 evil.com，allowlist + DNS 后验同时被借道），`user:123@allowed.com` 反向把 host 判成 `user`，`[2001:db8::1]` 不可用。permission 不 `uses` core.http（模块边界），纯实现由门测 `R932 parser matches transport` 对 `TUrl.Parse` 做逐 URL 对账；任何一侧漂移即红。IPv6 allow 条目支持 `[addr]`、`[addr]:port` 与裸 `addr`（裸形仅 host，无端口）。

### 4.6 符号链接双拼写防护（D-Deep6）

`PermissionContext` 含可选 `canonical_root`（由上层 workspace 在有 IO 的上下文调 `nextpas.core.fs.PathAbs`/realpath 后填充）。permission **不自己调 IO**（不变量 §5 不变）。`CheckPath` 三参数重载做双拼写前缀检查：
- **lexical 拼写**：`PathNormalize`（纯字符串，折叠 `..`）相对 `logical_root`
- **canonical 拼写**：相对 `canonical_root`（解析符号链接后的真实根）
- 任一拼写出根 → deny（fail-closed）；`canonical_root` 为空时退化为纯 lexical（向后兼容）

对照 codex `normalized_and_canonical_candidates`（`permissions.rs:1460-1479`）：codex 在 permission 内直接调 `canonicalize`（IO），code888 改为上层提供 canonical——比 codex 更分层干净（permission 仍纯函数）。

### 4.7 PermissionProfile 顶层维度（D-Deep7，2026-08-14 对照登记 · **落地 2026-08-15**）

> 对照：codex `SandboxMode::ReadOnly/WorkspaceWrite/DangerFullAccess` 分层（profile 组合决策维度）、
> `writable_roots`（workspace 档写白名单）。code888 `Decide` 纯函数无 IO 已领先
> （codex 裁决内含 canonicalize IO）；profile **只加数据不加 IO**，决议仍只认 `PermissionClass`（不变量 §1 不变）。

- **Profile 维度**：`read-only` / `workspace` / `full-access`（枚举 `TPermissionProfile`，0 值 = `ppUnspecified` 未启用）——纯数据 + TOML（config 层链，M9，键 `permission.profile`；cli schema 枚举校验坏值 → 退出码 3）。
- **`Ctx.Trusted` 并入 profile 派生**（显式档位**覆盖** ctx.Trusted，防组装点误放开）：
  - `ppReadOnly` → Trusted=false（一切 `need_confirm`）
  - `ppWorkspace` / `ppFullAccess` → Trusted=true（信任免除确认）
  - `ppUnspecified`（未启用）→ Trusted 原样（**兼容旧行为**；默认 DefaultPermissionContext 仍是 Trusted=false，fail-closed 不变）
- **写白名单**：workspace 档可用 config 键 `tools.write_allowlist`（上下文字段 `write_allowlist`）收窄 Write 到指定路径前缀（空=根内全量）；full-access 无视之（根内全量）。
  白名单条目按相对逻辑根解析：相对条目（`src`）先接 `LogicalRoot` 再归一（`WriteAllowRoot`），
  与 `CheckPath` 相对路径语义一致；绝对条目原样。
- **映射裁决表（D-Deep7）**：

| Profile | Read | Write | Exec | Net | Meta |
|---------|------|-------|------|-----|------|
| `read-only` | 放行（根内）+需要确认 | deny（整类，不查白名单） | deny（整类） | deny（整类） | `need_confirm` |
| `workspace` | 放行 | 写白名单内直放（空=根内） | 白名单直放 | 白名单直放 | 直放 |
| `full-access` | 放行 | 根内直放 | 白名单直放 | 白名单直放 | 直放 |

- **fail-closed 降级**：`permission.profile` **显式配置但值非法**（模块级 `ParsePermissionProfile`）→ 降级 `read-only`（对照 codex 违禁回落 read_only；grok-build 解析失败落 off 是 fail-open 反例，否决）。TOML 键**未配置/空** → `ppUnspecified` 未启用（兼容旧行为，非 read-only——避免无 profile 的历史配置整个失效）。
- **缺键迁移（K1.1）**：`ppUnspecified` 当前保持旧语义（裁决零变化），但 verdict 携 `ProfileDeprecated=True` 纯标志 + `PermissionProfileWarning` 文面单源 + `ExportPermRules` 审计行 `profile_status: unspecified-deprecated`（`permission rules` 可观测、可计数）。迁移截止以 `code888.version` 的 `CODE888_PERMISSION_DEPRECATION_DUE`（当前 `0.2.0`）为准，期满缺键按 `read-only` 收紧；改值先改 pin（version CONTRACT §5）。
- **受保护元数据不豁免**：full-access 的「根内直放」**不绕开 §4.4**——`.git`/`.code888` 等任一段命中仍 deny（防篡改，对照 codex `ProjectRoots` 保护 `.codex`）。
- **显式配置 `workspace`/`full-access` 需确认意图**（防误配放开权限）：cli 直跑无交互渠道，落地为启动 stderr 警告一次（`warning: permission.profile=…`）；**TUI 已落地交互确认**（2026-08-17 刀 8：进 TUI 前终端正常模式 y/N 确认，拒绝/EOF/空 → 降级 `read-only` fail-closed，见 launch.ConfirmTrustedProfile）；**server 无交互渠道，落地为启动 stderr 警告一次**（刀 9：cli 层 WarnTrustedServerProfile，对齐 analyze 文案）。
- `--allow`（M11）在 profile 之上：用户显式授权的 class 可放开 read-only 的整类拒绝（deny 类 override 仍最先）。
- 注入范围（2026-08-17）：cli `analyze --tools` 已接线 + **TUI 已接线**（NewBound `ProfileOverride`：cl i/TUI 装配同源 `PermissionProfileFromConfig`；TUI 交互确认后的生效档位经 `TRuntimeBridge.ProfileOverride` 覆盖 config 提取值）+ **server 已接线**（刀 9：TAgentServer 持 config，ApplyEntryTools 权限上下文与 cli/TUI 同源 `BuildDefaultPermissionContext`——档位从 config 提取（nil → ppUnspecified 与旧行为等价，坏值 → read-only fail-closed）+ 白名单键；daemon/lsp config 由 cli 透传，多连接共享只读）；三入口档位语义一致。挂账：无（D-Deep7 注入范围全闭）。

### 4.8 Exec git 风险门（D-Deep8，2026-08-20 实证 · **落地 2026-08-20**）

> 对照：codex #39524（2026-08-19，`is_safe_command.rs` `Some("git") => false`——**仓库配置能让只读 git 命令执行 helper**（fsmonitor/clean-smudge filter/diff 驱动/alias=!/credential），git 参数本身不足以建立信任，`unless-trusted` 下 git 一律审批除非显式执行策略规则）+ grok-build `xai-grok-workspace/src/permission/exec_risk.rs`（`SAFE_GIT_SUBCOMMANDS` 21 只读动词 + `GIT_QUERY_UNSAFE_OPTIONS` 危险选项表 + 全局参数扫描 + 环境仓库配置扫描 `local_repo_config_has_exec_risk`——libgit2 读 `.git/config`/config.worktree/include/includeIf）。code888 采用两锚中间点：**子命令级纯分类 + 环境扫描状态字段**（permission 不调 IO——不变量 §5 不变，模式同 D-Deep6）。

- **纯函数 `GitCommandRisk(const Command): TGitCommandRisk`**（grNotGit / grReadOnly / grUnsafe）：
  - 命令首 token 必须**字面 `'git'`**；path-qualified（`/usr/bin/git`）→ `grUnsafe`（「不同二进制不得搭车只读快路径」，锚 grok fail-closed）。
  - 子命令**精确命中** 21 只读动词表（status/branch/log/diff/ls-files/show/rev-parse/blame/grep/describe/merge-base/check-ignore/check-attr/cat-file/ls-tree/show-ref/for-each-ref/rev-list/name-rev/count-objects/shortlog，锚 grok `SAFE_GIT_SUBCOMMANDS`）→ 候选；**唯一缩写不在表**（`git sta`）→ `grUnsafe`（fail-closed）。
  - 危险选项表：`--filters`/`--textconv`/`--output`/`--ext-diff`/`--open-files-in-pager`，**唯一缩写前缀**（`--text` → `--textconv`，≥3 字符，`=` 前截断）命中即 `grUnsafe`（锚 grok `GIT_QUERY_UNSAFE_OPTIONS` + `git_query_option_is_unsafe`）；`git grep` 短附加 `-O<cmd>`/`-O` 特判（锚 grok 特判）。
  - 全局参数扫描（子命令前）：仅 `--no-pager`/`-P` 建模良性；`-c`/`--config-env`/`--git-dir`/`--work-tree`/`--` 及一切未建模选项 → `grUnsafe`（config 注入/仓库重定向/未知 → fail-closed，锚 grok `git_safe_query_verb_index` 未建模 None）；**`-C` 建模良性（刀 43）**——目标由上层逐命令扫描（见下 GitTargetStatuses），仅当目标无法静态确定（裸 `-C` 缺值 / 含 `$`/反引号展开 / `-` 开头）才 `grUnsafe` fail-closed。
  - 无子命令（`git`/`git --version`）→ `grUnsafe`。
- **上下文新字段 `GitConfigStatus: TGitConfigStatus`**（gcsUnknown/gcsClean/gcsRisky，0 值 gcsUnknown）：环境仓库配置执行风险，**上层在有 IO 的上下文扫描后填充**（pattern 同 §4.6 canonical_root——permission 不调 IO，不变量 §5 不变）。
- **`-C` 目标逐命令扫描（刀 43 落地，2026-08-20）**：纯函数 `GitCommandInfo(ACommand): TGitCommandInfo`（= `GitCommandRisk` 分类 + `CTarget` 词法链：子命令前全部 `-C` 操作数按**顺序 chdir 语义**拼接——绝对操作数重置、相对操作数 `/` 拼接，锚 grok `git_effective_cwd` + `join_cwd`；操作数静态性锚 grok `is_static_path_operand`：非空、非 `-`、非 `-` 开头、无 `$`/`` ` ``）；`GitCommandRisk` 为薄包装保留。**上下文字段 `GitTargetStatuses: TGitTargetStatusArray`**（词法 CTarget → 状态；permission `GitTargetStatus` 纯查表，**缺条 = 未验证 → gcsUnknown fail-closed**——会话根状态不得被 `-C` 目标误用）。**runtime 单点 `PrepareDecisionContext(Spec, Input)`**（主循环/子代理循环共用，取代原两处 `PermCtx := FPermCtx; PermCtx.CallInput := ...`）：`GitCommandInfo` 有 CTarget → 目标仓库状态经 **memo 缓存**（`GitTargetStatusFor`，上限 16 淘汰最旧；绝对目标原样、相对目标按逻辑根解析、无逻辑根回退会话根）填充进 `GitTargetStatuses`。三入口（cli/TUI/server）都经 runtime 工具循环 → 自动覆盖。
- **环境仓库配置扫描（刀 42 落地，2026-08-20）**：runtime 新增公开 `ScanGitRepoConfigStatus(ARoot): TGitConfigStatus`（libgit2 `DiscoverRepository` → `ConfigEntries`（include/includeIf/worktree 解析合并视图，core k42 反哺）→ 逐条 `GitConfigEntryIsExecRisk` 纯谓词判定；**语义**：空根 → `gcsUnknown`（未扫描）；非 git 目录（discover 未命中）→ `gcsClean`（锚 grok 未命中 = false）；发现命中但打开失败 / 任何异常 → `gcsRisky` fail-closed（锚 grok 其他错误 = true）；无风险键 → `gcsClean`）。**纯谓词 `GitConfigEntryIsExecRisk(Name, Value)`** 风险键集（锚 grok `local_git_config_entry_is_exec`）：`core.fsmonitor` 非 git 布尔字面量（true/yes/on/1/false/no/off/0）非空值 = 命令路径；`diff.external`；`diff.<driver>.command/.textconv/.external`；`alias.<21 表动词> = !cmd`（只遮蔽只读快路径的 alias 才算风险；写动词 alias 不遮蔽本门）。**注入单点**：`TRuntime.SetPermissionContext` 钩子——调用方显式填 `gcsClean/gcsRisky` 则尊重；`gcsUnknown` 且会话根非空 → 钩子扫描会话根填充（cli analyze/TUI/server 三入口都经此单点，装配前自动补扫描）；只读诊断 `PermissionGitConfigStatus`。**只读快路径覆盖率对齐 grok**（grok 对会话根 `local_repo_config_has_exec_risk`）。
- **`StrategyExec` git 门**（allowlist 命中后、一般 Exec「白名单即门」语义不动）：
  - `grUnsafe` → 放行但 **`need_confirm := True`（即使 `Trusted`）**——锚 codex unless-trusted；`--allow exec`（M11 class override）在前置分支整类放行 = codex「显式执行策略规则」。
  - `grReadOnly` 无 `-C` → `GitConfigStatus` = `gcsClean` 才维持原语义（Trusted 免确认）；`gcsUnknown`（未扫描，默认 fail-closed）/`gcsRisky` → `need_confirm := True`（刀 42 会话根语义）。
  - `grReadOnly` 带 `-C`（刀 43）→ 查 `GitTargetStatuses`（词法 CTarget）：`gcsClean` 才免确认；**缺条/`gcsRisky` → `need_confirm := True`**（fail-closed——目标仓库未验证或确有风险都不得走快路径；会话根干净不搭车）。
  - `grNotGit` → 不变。denylist/命令链/空命令/白名单未命中依次在前（原顺序不动）；read-only profile 的 Exec **整类拒绝**在本策略之前（§4.7），不受影响。
- **`need_confirm` 消费**：runtime 审批流已接线（`Decision.NeedConfirm → 审批`，S10 审批流程）——本门是真实安全修复而非仅数据面。
- 挂账清项（刀 42）：**环境仓库配置扫描** ✅（core.git `ConfigEntries` 反哺 k42/k42b + runtime `ScanGitRepoConfigStatus` + `SetPermissionContext` 钩子三入口接线；只读快路径覆盖率对齐 grok）。
- 挂账清项（刀 43）：**`-C` 目标仓库命令级扫描** ✅（`GitCommandInfo` 词法链 + `GitTargetStatuses` 逐目标表 + `PrepareDecisionContext` 单点 memo 填充；`git -C <dir>` 只读快路径覆盖率对齐 grok `git_effective_cwd`）。

### 4.9 pattern 规则层（D33，2026-09-12 实证 · **落地 2026-09-12**）

> 对照：opencode `permission/index.ts`（`evaluate` 通配匹配 + last-match-wins + 缺省 ask + `once/always` outcomes + `external_directory`/`doom_loop` 安全阀）。code888 取规则形状，**拒其纯规则无档位**——枚举档位保留作底（D-Deep7 不动）。

- **类型**：`TPermRule{Tool, Match, Decision}`（allow/deny/confirm 三决策）；`Tool` 工具名通配（大小写不敏感），`Match` 裁决主体通配（Exec=命令行、Read/Write=路径、Net=endpoint、其余=工具名；大小写敏感）；`*`/`?` glob 纯函数 `PermWildcardMatch`。
- **顺序**：M11 class override → D33 规则（静态在先、Learned 在后，last-match-wins）→ 档位底线 → class 策略。deny 即拒；confirm 即放行待确认；allow 过档位底线（read-only 档 Write/Exec/Net 不放宽）即放行。
- **学习**：`LearnPermRule` 同 Tool+Match 去重覆盖（always/never 会话内；once=放行不 Learn；reject-always=Learn deny）；`ExportPermRules` 行协议审计导出（`permission rules` 输出面）。
- **越界门**：`ExternalAsk` 开时根外路径由拒绝转放行待确认（对照 `external_directory` ask）；默认关零行为变化。
- **doom 门**：`NotePermCall` 维护同调用计数；`DoomThreshold>0` 且达阈值 → 强制确认（对照 `doom_loop`）；默认 0 关闭。
- 无命中时旧路径逐字保留（D33 落地时 101 门测中 91 旧用例零修改全绿；现 120 全绿，见 focused-gate）。

### 4.10 K4 close 纯谓词（2026-09-29 落地）

> 对照：grok-build `xai-grok-sandbox/{profiles,deny,network_policy,child_net,hook_write_deny}.rs`
> + `pager/app/consent.rs can_accept`。code888 取纯判定形状，拒其平台强制面——
> 内核强制在 core facade（`TSandboxPolicy`/`PolicyForProfile`），本单元只做纯查询。

- **deny 查询**：`SandboxDenyHit(Policy, Path)`——`Deny` 任一条 `PathWithinRoot` 即 True；
  空路径 True（fail-closed）；空 deny 表 False。deny-wins 在 core `SpecFromPolicy` 内已剔除，
  本谓词为调用前可读查询，不替执行。
- **restrict_network 谓词**：`SandboxPolicyRestrictsNetwork` 直读策略；
  `SandboxRestrictNetworkEffective(Ext)`——显式开关优先，否则跟 `Base` 的
  `PolicyForProfile`（除 `sbpOff` 外恒 True，与路径无关）。执行经
  `runtime.env InjectToolContextPerTool → SpecFromPolicy`（`Network := not Restrict`）。
- **consent 门**：`ConsentLegible(Title, Body)`——标题非空且 ≤78 列 / 正文非空且
  ≤2000B 且 ≤12 行（列数按字节近似，UTF-8 高估即更严）；`ConsentCanAccept`——
  `Allowed and NeedConfirm and LegiblePainted` 三与，任一假即 False（fail-closed）。
  TUI 三视图（`tui.session.view.{permission,plan,question}`）只组装 view-model 并调用此二门，
  不自建第二套可读性判定。
- **hook 写拒锁**：`HookWriteDenyEnforced(Profile)`——仅 `ppFullAccess` 豁免（对照
  `profile_enforces_hook_write_deny` 的 Devbox|Off 豁免；本仓 devbox 无映射）；
  `HookWriteDenyLocked`——强制且 `IsProtectedMetadataPath` 即 True，空路径强制时 True。
- **TUI 三视图**：`permission/plan/question` 各一薄单元（view-model + `CanAccept` + `Legible`），
  渲染仍走 `view.confirm`；`question` 另有 `SelectionOk`（选项数>0 且选中界内）。
  全纯函数，无 IO；非法输入 fail-closed。

### 4.11 git 风险叶拆分（N5；`code888.workspace.permission.gitrisk` 单源）

- `TGitCommandRisk`/`TGitCommandInfo`/`TGitConfigStatus`/`TGitTargetStatus`（+数组）与
  `ExecCommandPrincipal`/`GitCommandInfo`/`GitCommandRisk`/`GitConfigEntryIsExecRisk`
  实现单源 = `code888.workspace.permission.gitrisk`（ws-base 叶，纯字符串判定，无 IO；
  仅 `nextpas.core.*`，永不反指 `workspace.permission`）；本单元仅类型别名 + `inline` 薄转发，
  `StrategyExec` 语义不变（`case` 标签用全限定 `gitrisk.gr*`——typed const 不可作 case 标签，
  故本单元不设值别名，值引用仍为 `gr*`/`gcs*` 全局标识）。
- 保留/拆分：签名恒同；21 只读动词表 + 危险选项表随实现下沉 gitrisk 叶；门测定点不变。

### 4.5 F01 模式/来源/优先级（2026-12-09）

- **规则优先级**：`deny > confirm(ask) > allow` 恒定（不再单纯 last-match-wins）。
  同效果内来源优先级 `requirements > managed > user > project > session`；
  同来源按表序后写覆盖（兼容旧 last-match 行为）。`unset` 来源按 user 参与排序。
- **模式**（`permission.mode`；未配置 = 0 值保持 0.2.0 profile 行为）：
  | 模式 | 语义 |
  |---|---|
  | `manual` | 默认人工确认（同旧行为） |
  | `accept-edits` | 根内且非 `.git`/`.code888` 的 Write 命中确认时自动放行；根外/受保护路径仍确认 |
  | `plan` | Write/Exec/Net 整类拒绝（规则 allow 不放宽），Read/Pure/Meta 按原裁决 |
  | `dont-ask` | 任何需要确认的裁决直接拒绝（fail-closed） |
  | `bypass` | 除 deny 规则与策略硬拒（受保护元数据/越界等）外放行且免确认；可越过旧 read-only 档 |
  | `auto` | manual + 可选 reviewer；reviewer 默认关，本版不自动放行 |
- **来源**：配置行支持可选前缀 `requirements|managed|user|project|session`；
  项目层规则由 `ClassifyProjectRules` 标为 `project`（allow 仍须已接受）；
  `LearnPermRule` 标 `session`。`PermRuleToStr` 输出保持不变（来源只进 explain/审计）。
- **explain**：`PermissionDecision.Source/Rule` 回填命中规则；
  `code888 permission explain` 输出 `allowed/need_confirm/trusted/source/rule/reason`。
- **grant 持久化**：本版 persist 设计为后续切片（当前 always 键仍为会话级审批表）；
  explain/规则矩阵与模式已落地，持久化不得绕过 deny 规则。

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
| [../../design-conventions.md](../../design-conventions.md) | D6 / D25 / D33 |

---

本文件作为 workspace/permission 层稳定契约。
