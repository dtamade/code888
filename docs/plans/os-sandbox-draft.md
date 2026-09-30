# D29 OS sandbox 预研契约（draft）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 对照登记：design-conventions §7 **D29** · reference-codebases **§3.10**（sandbox 档位）。
> 预研日期：2026-08-16。本文件先钉死门面边界；实现排期见 §6（**已于 2026-08-16 全部收口**，见 §6 勾选 + ROADMAP §8 登记）。

## 1. 结论摘要

| 结论 | 说明 |
|------|------|
| **系统设施可用** | 本机 `/usr/bin/bwrap`（bubblewrap **0.11.0**）+ 内核 6.12（landlock LSM 可选备胎）。 |
| **core.process 零 sandbox** | `TCommand` 有 `Credential(uid,gid)` 降权 / Timeout / MaxOutput / MergeStderr / CancelToken / NewProcessGroup，但**无** namespace / mount / bwrap 概念——D29 门面是 core 反哺新单元。 |
| **注入点单一** | code888 仅 `ToolExec` 经 `RunIn`/`RunInTimeout` 调 core.process；沙箱包装在这条链上做（core 侧构造 bwrap 命令，code888 侧传 SandboxSpec）。 |
| **bwrap 嵌套容器失败是真实经验** | codex `run_bwrap_with_proc_fallback` 与 grok `bwrap_available` 探测都处理「bwrap 无 mount 权限」场景（CI/容器）——code888 门面须含 fallback 语义，且默认 **fail-closed 到最严无沙箱直跑的反面**：不可用时必须**拒绝沙箱档位请求**而非静默降级直跑（对照 grok 的 fail-open 反例，否决）。 |
| **与 permission Profile 分离** | D-Deep7（裁决语义层，已落地）≠ D29（OS 进程隔离层）。对照 grok：sandbox 档位与工具批准分离。两者组合不合并。 |

## 2. 三仓对照（2026-08-16 实证）

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 实现 | `codex-rs/linux-sandbox`：bwrap 主路径 + Landlock 遗留路径；`vendor/bubblewrap` 打包自带二进制 | **无 OS 沙箱**（"sandbox"= worktree 副本） | `xai-grok-sandbox`：ProfileName 六档 → `bwrap_reexec_for_profile` 返回 Command 交给 spawn，`__GROK_INSIDE_BWRAP` 标记防重入 |
| bwrap 参数面 | `--bind`/`--ro-bind`/`--ro-bind-data`/`--perms 000`/`--dev-bind` 等（`bwrap.rs`） | — | deny plan（`deny_write_optional`/`hook_plan`/`deny_read`）驱动参数 |
| 嵌套容器 | `run_bwrap_with_proc_fallback`（proc mount 失败 → 降级路径） | — | `bwrap_available()` 探测（`--version` + 可用性检查）；GITHUB_ACTIONS 特判；不可用 skip |
| 网络 | seccomp 内层过滤（`build_inner_seccomp_command`） | — | 档位 `restrict_network` 字段 |

**可借鉴**：codex 的 `--ro-bind-data`/`--perms 000`（绑定 fd 数据 + 零权限，防注入文件被读）；grok 的「构造 Command 返回给调用方 spawn」模式（与 core `TCommand` 形状天然吻合）+ bwrap 可用性探测与标记重入。
**否决**：grok 解析失败落 off（fail-open）；codex 的 Landlock-线程自限遗留路径（复杂且与 bwrap 双轨维护成本高）。

## 3. core 反哺面（门面边界）

新单元 `nextpas.core.process.sandbox`（替代候选名：`nextpas.core.process.sandbox.bwrap`）：

```pascal
{ 沙箱规格：纯数据，无 IO（对照 permission Profile 的「只加数据」纪律） }
TSandboxSpec = record
  RoBinds:   TStringArray;  { 只读挂载（宿主路径} -> 沙箱路径，字符串数组 'src[=dst]' 或记录）
  Writable:  TStringArray;  { 可写挂载（通常仅 workspace 逻辑根） }
  DevNull:   Boolean;       { 默认 True：/dev/null 空设备挂载 }
  Proc:      Boolean;       { 默认 False：挂载 /proc（off 可避开嵌套容器 mount proc 失败主因） }
  TempTmp:   Boolean;       { 默认 True：私有 /tmp }
  Network:   Boolean;       { 默认 False：禁网（--unshare-net；与档位 restrict_network 对齐） }
  ReadOnlyRoot: Boolean;    { 默认 True：--ro-bind / / }
end;

{ 构造包装命令：把 APath/AArgs 包进 bwrap argv（不含 spawn）。
  不执行、无 IO——纯字符串组装，可测。与 ICommand 解耦。
  判沙箱能力可用性（二进制存在 + 当前环境可 mount）→ 供调用方决定 fail/降级。 }
function BuildBwrapCommand(const ASpec: TSandboxSpec;
  const APath: string; const AArgs: array of string): TStringArray;
function BwrapAvailable: Boolean;
function BwrapVersion: string;
```

- `BuildBwrapCommand` 无 IO 纯函数；spawn/超时/输出上限复用 `TCommand`（bwrap 作为 APath 交给 `TCommand.New(bwrap).Args(...)`）。
- proc fallback：`Proc=False` 为默认，规避 codex 记录的「Can't mount proc」主失败源；若仍需 proc 且挂载失败 → 返回结构化错误（`EProcessError` 子类），由 code888 侧决定 fail-closed。
- 网络：`Network=False` → `--unshare-net`（bwrap 原生，无需 seccomp 内层——比 codex 简单一倍，code888 不需要代理路由面）。
- Windows/macOS：`BwrapAvailable=False` → 调用方 fail-closed（该平台沙箱档位不可用即拒绝，不直跑）。

## 4. code888 侧接入

- `TToolContext` 加 `Sandbox: TSandboxSpec`（可选；nil/空 = 不包装）→ `ToolExec` 在 `RunInTimeout` 前判 `Sandbox` 是否为空，非空 → `TCommand.New(bwrap).Args(BuildBwrapCommand(...)).Dir(...).Timeout(...)`。
- config 键（cli schema）：`tools.sandbox`（enum `none`/`bwrap`，缺省 `none`——默认行为不变，零冲击）；`tools.sandbox_writable`（路径数组，缺省空=仅逻辑根）。
- **与 D-Deep7 关系（文档钉死）**：permission Profile 决定「能不能调某类工具」；D29 决定「调 Exec 时进程处于什么隔离」。`read-only` profile + `tools.sandbox=bwrap` 是叠加最严组合；full-access + sandbox=none 是最松组合。
- 可用性策略：`BwrapAvailable=False` 且 `tools.sandbox=bwrap` → **启动报错拒绝**（退出码 3，config 校验层前置；对照 grok fail-open 否决）。
- 门测：`BwrapAvailable` 探测（无 bwrap 环境 skip，借鉴 grok `bwrap_available` 模式）；`BuildBwrapCommand` 纯函数全平台可测（参数断言）；集成（bwrap 存在时 `ToolExec` + sandbox → 写沙箱外路径失败）。

## 5. 验收（DoD）

1. `make test-process`(core 新门测) + code888 `test-tools` 扩绿（sandbox 用例，bwrap 缺失 skip）
2. `make check-modules` + `docs-check` + ROADMAP §8 登记
3. 手工冒烟：`code888 ... --tools` + `tools.sandbox=bwrap` → Exec `touch /etc/foo` 被拒、写逻辑根成功

## 6. 排期

| 步骤 | 内容 | 状态 |
|------|------|------|
| 1 | core 反哺 `nextpas.core.process.sandbox`（worktree `feat/process-sandbox` → 自测 → FF 合回 main → 清理 worktree） | ✅ 已合入（core `1708e2364`；`IsEmptySandboxSpec` 零值判空修复 `671ff6fb6`，worktree 均已清理） |
| 2 | code888 接线：`TSandboxSpec` 入 `TToolContext` + `ToolExec` 包装 + config 键 + cli schema | ✅ 已完成（`TToolContext.Sandbox` / `InjectToolContextSandbox` / 两键 schema / 不可用退出码 3） |
| 3 | 门测 + 文档 + 登记 | ✅ 已完成（test-tools 46→48,全量 13 门测绿,check-modules/docs-check 绿;本文件 + ROADMAP §4/§8 登记） |

（2026-08-16：三步全部收口，见 ROADMAP §8 实现登记明细。）

## 7. 修订

- 2026-08-16：draft 建立——三仓实证（codex bwrap.rs/linux_run_main proc-fallback；grok bwrap_reexec/标记/探测）+ core.process 摸底（TCommand Credential 无 namespace）+ 系统设施核验（bwrap 0.11.0 已装、内核 landlock 备胎）；冻结门面边界（纯数据 TSandboxSpec + 无 IO BuildBwrapCommand + 可用性探测）；fail-closed 主张（不可用即拒绝，否决 grok 落 off）；§6 排期三步。
- 2026-08-16：实现收口——core 反哺两步（`1708e2364` 门面落地；`671ff6fb6` `IsEmptySandboxSpec` 改为 record 零值=空，修未配置上下文被误沙箱化）；code888 接线（`TToolContext.Sandbox`/`ToolExec` 包装/`ApplyConfig` 读 `tools.sandbox`+`tools.sandbox_writable`/cli schema + bwrap 不可用退出码 3）；门测 test-tools 46→48(bwrap 缺失 skip),全量 13 门测 + check-modules + docs-check 绿;手工冒烟(正常启动 / PATH 排除 bwrap → 退出码 3)。
