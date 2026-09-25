# Runtime TUI 桥迁移清单（两阶段窄化）

> Plan: `docs/plans/five-phase-973665f2da09947695a94aa93be7a790.md` §11（本版 deprecated 转发，下版删除）。
> 目标：`TRuntime` 只做 DI + 生命周期；TUI 装配三窄面单源下沉 `TRuntimeCluster`；`TRuntime` 仅薄委托。

## 1. 三窄面（新单源：装配/取数下沉 `TRuntimeCluster`，`Install`/`OptimizeOnce` 归 `TRuntime` 薄委托）

| 窄面 | 新方法（单源） | 说明 |
|---|---|---|
| 装配（簇单源） | `ConfigureAssembly` | 不透明 `TConfig` 借用 + `EnableWithProfile`；零拷贝不 owns；nil 安全 |
| Provider 取数（簇单源） | `CreateConfiguredProvider` / `ConfiguredProviderName` / `CompareConfiguredProvider` | `provider.assemble` 单源 |
| Provider 安装（仅门面） | `InstallConfiguredProvider`（仅 `TRuntime`，簇侧无同名） | `SetProvider(CreateConfiguredProvider)` 一行薄委托；簇侧无 `BridgeInstallProvider` 垫片 |
| 执行上下文（簇单源）+ 优化（门面绑定） | `DescribeExecRequest` / `CompareExecContext` / 簇 `OptimizeWithProvider` + 门面 `OptimizePromptOnce` | `tools.sandbox` → `bwrap/none` 纯串；门面 `OptimizePromptOnce` = `OptimizeWithProvider(FProvider, …)` 绑定 `FProvider` 引用零拷贝，fail-soft；簇侧无 `BridgeOptimizeOnce` 垫片 |

旧 → 新映射（共 8 组：簇侧 6 垫片 + 门面侧 2 垫片；`DrainObserved` 非桥垫片不在列；旧本版保留为 `deprecated` 垫片，下版按归属删除）：

| 旧（垫片） | 新（单源） | 垫片归属 |
|---|---|---|
| `ConfigureBridge` | `ConfigureAssembly` | `TRuntime` + `TRuntimeCluster` |
| `BridgeExecRequest` | `DescribeExecRequest` | `TRuntime` + `TRuntimeCluster` |
| `CreateBridgeProvider` | `CreateConfiguredProvider` | `TRuntime` + `TRuntimeCluster` |
| `BridgeProviderName` | `ConfiguredProviderName` | `TRuntime` + `TRuntimeCluster` |
| `BridgeCompareProvider` | `CompareConfiguredProvider` | `TRuntime` + `TRuntimeCluster` |
| `BridgeCompareExec` | `CompareExecContext` | `TRuntime` + `TRuntimeCluster` |
| `BridgeInstallProvider` | `InstallConfiguredProvider`（仅门面） | 仅 `TRuntime`；簇侧无此垫片 |
| `BridgeOptimizeOnce` | `OptimizePromptOnce`（仅门面；簇侧 helper 为 `OptimizeWithProvider(AProvider, …)`，非旧名不删） | 仅 `TRuntime`；簇侧无此垫片 |

## 2. 调用清单（本版终态：生产调用全走新面，旧名仅垫片命中）

| 调用方 | 旧调用（已改） | 新调用 |
|---|---|---|
| `src/code888.tui.runtimeport.pas` `BridgeRefreshBoundWorkspace` | `BridgeExecRequest` / `BridgeCompareExec` / `BridgeInstallProvider` / `BridgeProviderName` / `BridgeCompareProvider` | `DescribeExecRequest` / `CompareExecContext` / `InstallConfiguredProvider` / `ConfiguredProviderName` / `CompareConfiguredProvider` |
| `src/code888.tui.runtimeport.pas` `NewBound` | `ConfigureBridge` | `ConfigureAssembly` |
| `src/code888.tui.runtimeport.pas` `RunOptimizeOnce` | `BridgeOptimizeOnce` | `OptimizePromptOnce` |
| `src/code888.runtime.pas` 垫片实现 | — | 8 个旧方法各一行转发新方法（无逻辑）：`ConfigureBridge`/`BridgeExecRequest`/`CreateBridgeProvider`/`BridgeProviderName`/`BridgeCompareProvider`/`BridgeCompareExec`/`BridgeInstallProvider`/`BridgeOptimizeOnce` |
| `src/code888.runtime.cluster.pas` 垫片实现 | — | 6 个旧方法各一行转发新方法（无逻辑）：`ConfigureBridge`/`BridgeExecRequest`/`CreateBridgeProvider`/`BridgeProviderName`/`BridgeCompareProvider`/`BridgeCompareExec`；无 `BridgeInstallProvider`/`BridgeOptimizeOnce` 垫片；`DrainObserved` 非桥垫片（经 `TRuntimeTestHook.Drain` 保留，下版不删） |

排除项（非 TUI 桥，不在迁移范围）：`TRuntimeOpsBridge`（ops 桥，`code888.runtime.ops`）、`TRuntimeBridge`（TUI 侧桥，保留）。

## 3. codemod（已应用；下版删垫片前重跑）

```sh
sed -i 's/\.ConfigureBridge(/.ConfigureAssembly(/g; s/\.BridgeExecRequest(/.DescribeExecRequest(/g; s/\.CreateBridgeProvider(/.CreateConfiguredProvider(/g; s/\.BridgeProviderName(/.ConfiguredProviderName(/g; s/\.BridgeCompareProvider(/.CompareConfiguredProvider(/g; s/\.BridgeCompareExec(/.CompareExecContext(/g; s/\.BridgeInstallProvider(/.InstallConfiguredProvider(/g; s/\.BridgeOptimizeOnce(/.OptimizePromptOnce(/g' src/code888.tui.runtimeport.pas
# 簇侧 Optimize 特例：TRuntime.OptimizePromptOnce 绑定 FProvider → 簇 OptimizeWithProvider(FProvider, …)，不做上式替换
# 下版删除范围（按归属，不可混删）：runtime.pas 删 8 垫片（声明+实现）；cluster.pas 仅删 6 垫片（无 Install/Optimize，不碰 DrainObserved/OptimizeWithProvider）
```

## 4. 验收（仅垫片命中）

```sh
# TUI 桥旧名仅命中垫片（声明 deprecated + 一行转发实现）；生产调用零命中
grep -rn 'ConfigureBridge\|BridgeExecRequest\|CreateBridgeProvider\|BridgeProviderName\|BridgeCompareProvider\|BridgeCompareExec\|BridgeInstallProvider\|BridgeOptimizeOnce' src/ | grep -v 'docs/' 
# 期望：runtime.pas 16 行（8 deprecated 声明 + 8 转发实现）+ cluster.pas 12 行（6 deprecated 声明 + 6 转发实现）；runtimeport 零命中；DrainObserved/OptimizeWithProvider 不在上式 pattern，下版保留不删
sh scripts/check-modules.sh
make test-runtime
```

## 5. 非功能证据

- 零拷贝/复用：装配 `TObject`/`TConfig`/`ILLMProvider` 均为引用借用；`profile/mode/note` 为 `const`/`out` 串透传；`Install`/`Optimize` 无逐元复制、无新增堆分配（`Optimize` 内 `DrainCompletion` 数组为既有语义）。
- 异常路径：`Describe` nil 配置 `False`；`Optimize` nil 提供方 `False`、异常吞错 `False`（与旧语义一致）；`ConfigureAssembly` 失败路径沿用 `NewBound` 新旧会话/运行时回滚。
- 分层：`runtime` 不新增 `uses`（复用既有 `provider`/`config` 面）；`tui.runtimeport` 仍仅经 `runtime` 门面 + `session` 门面，不直连 `provider.assemble`/`runtime.env`。

## 6. Ops 单跳 Phase-1（HostOps 热路径去桥；配置面垫片保留）

- 现状：`TRuntimeCluster` 直持三窄桥（`FCOpsSub/FCOpsTurn/FCOpsReq := FCOps.SubagentPart/TurnPart/RequestPart`），三宿主直取引擎持有的窄面（`TRuntimeSubagentHost.Create(LShared, FCOpsSub)`、`TRuntimeTurnHost.Create(..., FCOpsTurn)`、`TRuntimeRequestHost.Create(..., FCOpsReq)`）；不再 `FCOps as ISubagentOps/ITurnOps/IRequestOps` 二次委托。
- 垫片：`TRuntimeOpsBridge` 保留为兼容垫片（持三窄桥二次委托零业务逻辑，下版删除；单跳出口 `SubagentPart/TurnPart/RequestPart`）；配置面（`BindSession/BindRequest/SetProvider/SetTools/SetApproval/SetConfirm/SetObserver/SetRestart` 等）仍经 `FCOps` 转发，Phase-2 再下沉 `TOpsShared` 直调。
- 验收：`grep -rn 'FCOps as I' src/` 零命中；`make test-runtime` 8套件绿；`sh scripts/check-modules.sh` 绿。

## 7. 8+5 收敛（runtime-narrow：门面仅 8 方法 + 五端口转发）

> Plan: `docs/plans/five-phase-89ebc79139045f9fdf4351c9433fa4b6.md` §6（8+5 口径，初版“四方法”作废）。

主面（`TRuntime`，长期稳定）：`BindSession` / `SetProvider` / `SetTools` /
`RunTurnText` / `RunTurnMessage` / `GetState` / `Cancel` / `RequestCancel`
（`AgentState` 为 `GetState` 别名，不计第 9 个）。

五端口（`src/code888.runtime.ports.pas` 借用视图，`TRuntime` 经
`Queue/Steer/Jobs/Subagents/Assembly` 访问器持有，调用方不得 Free；
实现仍在各 `runtime.*` 单元，本单元仅一行薄转发）：

| 端口 | 归属单元 | 旧门面 → 新端口（兼容垫片保留一轮，REMOVAL_IN next-round） |
|---|---|---|
| `Queue` | `runtime.queue`（+ `inbox` 经簇） | `PendingQueueCount`→`Count`、`AdmitTurnText`→`AdmitText`、`AdmitTurnMessage`→`AdmitMessage`、`RunNextQueued`→`RunNext`、`RestoreQueuedInputs`→`Restore` |
| `Steer` | `runtime.steer` | `SteerTurnText`→`SteerText`、`SteerBox`→`Box`、`Interject`→`Interject`、`SetCancelPreference`/`CancelPreference` 同名 |
| `Jobs` | `runtime.jobs` | `BackgroundJobCount`→`Count`、`BackgroundJobAt`→`At`、`WaitBackgroundJob`→`Wait`、`CancelBackgroundJob`→`Cancel`、`PromoteBackgroundJob`→`Promote` |
| `Subagents` | `runtime.subagent` | `SubagentCount`→`Count`、`GetSubagent`→`At`、`ResetSubagents`→`Reset` |
| `Assembly` | `runtime.compact` + 簇装配（cluster 归 assembly） | 装配八面（`ConfigureAssembly`/`DescribeExecRequest`/`CreateConfiguredProvider`/`ConfiguredProviderName`/`CompareConfiguredProvider`/`CompareExecContext`/`InstallConfiguredProvider`/`OptimizePromptOnce`）+ 压缩/检查点/预算/重试/环境/回调/工具装配/会话元同名或窄名（`CurrentSessionId`→`SessionId`、`SetSandboxMode`→`SetSandboxBwrap`，其余同名） |

说明：`Bridge*` 8（门面）+ 6（簇侧）垫片补 `REMOVAL_IN next-round`，与上表垫片同轮下线；
`RunTurnText/RunTurnMessage` 与 `Bridge*` 实现已改走端口（`FQueue`/`FAssembly`），
其余垫片实现保持直连簇（行为逐行不变）；`ToolLogicalRoot` 等三只读属性为兼容读取垫，
经簇转发，下一轮随垫片删除。

验收（§4 基础上加）：

```sh
# 8+5：主面 8 方法非 deprecated，五端口访问器存在，余者均有 REMOVAL_IN 注
grep -c 'REMOVAL_IN next-round' src/code888.runtime.pas src/code888.runtime.cluster.pas
grep -n 'function Queue\|function Steer\|function Jobs\|function Subagents\|function Assembly' src/code888.runtime.pas
ls src/code888.runtime.ports.pas
make test-runtime
```

## 8. 调用方迁移落地（runtime-caller-migrate）

> 主面 8 方法（`BindSession`/`SetProvider`/`SetTools`/`RunTurnText`/
> `RunTurnMessage`/`GetState`/`Cancel`/`RequestCancel`）直调保留，不经端口；
> 其余生产调用一律走端口（`FRuntime.Assembly/Queue/Steer/Jobs/Subagents`）。

| 调用方 | 旧门面 | 新端口 |
|---|---|---|
| `src/code888.tui.runtimeport.pas` 装配/对比/回调/会话守卫 | `SetLogicalRoot`/`DescribeExecRequest`/`CompareExecContext`/`InstallConfiguredProvider`/`ConfiguredProviderName`/`CompareConfiguredProvider`/`ConfigureAssembly`/`OptimizePromptOnce`/`SetAssistantStreamCallback`/`SetTurnRestartCallback`/`SetRetryNoteCallback`/`SetConfirmCallback`/`CurrentSessionId`/`SetSessionTitle` | `Assembly.*` 同名（`CurrentSessionId`→`Assembly.SessionId`） |
| `src/code888.tui.runtimeport.pas` `AppendStreamDelta` | `AgentStateToStr(FRuntime.AgentState)`（deprecated 别名） | `FRuntime.GetState.State`（主面快照串，`SnapshotOf` 引用拷贝无堆分配） |
| `tests/runtime/test_steer.lpr` | `SteerTurnText`/`SteerBox`/`PendingQueueCount`/`RunNextQueued` | `Steer.SteerText`/`Steer.Box`/`Queue.Count`/`Queue.RunNext` |
| `src/code888.cli.pas` / `src/code888.server.facade.pas` | —（无 runtime 直接调用；逻辑分别在 `cli.analyze` / `server.agent` 子单元） | 无改动 |

验收（节选文件内旧名零命中，主面 8 方法除外）：

```sh
grep -n 'FRuntime\.\|Rt\.' src/code888.tui.runtimeport.pas tests/runtime/test_steer.lpr | grep -v 'Assembly\.\|Queue\.\|Steer\.\|Jobs\.\|Subagents\.\|BindSession\|SetProvider\|SetTools\|RunTurn\|GetState\|Cancel\|Free\|FRuntime <> nil\|FRuntime :=\|FRuntime:'
NEXTPAS_CORE=$HOME/projects/nextPas/core make test-runtime
sh scripts/check-modules.sh
```
