# 事件循环与运行时集成（M13 · S23 EVENTLOOP）

> 状态：活跃（设计 + 实现，S23 已落地）· 门测 `make test-loop`
> 关联：README.md（总线架构）· CONTRACT.md（D27 双路径）· WORKBENCH.md
> 权威落点：core `TApp`（轮询主循环）+ `code888.tui.runtimeport`（运行时桥）

## 0. 目标

把 S8 的 `TuiAppLoop` 接到**真运行时**：键盘/鼠标 → 会话 UI → 运行时 turn 的
闭环，全部行为在门测外可离线验证（桥 + 镜像纯逻辑）。

## 1. 结构

```
core TApp.Run ──► DoPollEvent(evKey/evMouse/…)  ──► TuiSession.ApplyEvent /
                    ApplyMouse / ApplyAction ──► TTuiEffect ──► IRuntimePort
                       │                                        │
   TApp.OnTick (空闲)  ─┼──► TRuntimePortBridge.PollSnapshot      │
                       │         （锁内换引用快照）                │
                       ▼                                        ▼
                   TuiSession.SetSnapshot                 TRuntime（池任务线程）
                                                         turn 跑 RunTurnText
                                                         每 delta → 镜像更新
```

> S24/K94 换绑同步缝：`efResumeSession`/`efNewSession` 经桥换绑后，
> `EffectToPort` 即经与 OnTick 同一 `PumpSnapshot` 缝同步换装（下帧
> Render 即见，不等双闲 tick）；无推新即无操作。实现见
> `code888.tui.loop`，门测 `TestResumeSwitchSyncPull`。

## 2. 三仓对照（强制）

| 项 | codex | grok-build | opencode | 我们（采纳） |
|----|-------|------------|----------|--------------|
| 事件源 | crossterm EventStream；多消费者 EventBroker（pause/resume 重建流） | pager（xai-ratatui）+ Tauri | Bun 单线程 async 事件链 | core `TApp` 轮询 DoPollEvent（终端语义已由 core 解析） |
| 后台 turn | tokio::spawn + 广播（broadcast/watch）回 UI | 独立 agent 进程通道 | 进程内静态方法链 | `IThreadPool` 任务线程 + 线程安全快照镜像 |
| 快照传递 | 完整消息快照重建 | 全消息流 | http 拉取 | **共享数组引用 swap**（TSession P8 安全模式，零拷贝） |
| 取消 | Abort 令牌（顶层任务） | Channel 取消 | AbortController | `TRuntime.RequestCancel`（打断 token + 原子置态） |

- **借鉴 codex**：turn 与 UI 主循环彻底分离，UI 只消费「快照/事件」；
  主循环永不阻塞在 agent 推理上。
- **借鉴 grok**：pager 与 agent 进程解耦（我们 = 线程而非进程，Pascal 代价低）。
- **拒绝 opencode 的整树协程模型**：Pascal 无纤程栈便利；线程池 + 锁一次搞定。
- 不 uses 任何对照仓（AGENTS.md 强制）。

## 3. 运行时桥：TRuntimePortBridge（新件）

职责（仅此一个对象跨线程，`code888.tui.runtimeport`）：

- **持有**：`TSession` + `TRuntime` + `TProjectRegistry` + `IGitManager` + `nextpas.core.sync.TMutex` + 停机/忙/折叠缓存/重试 note
- **NewBound(sessionId) —— 完整装配链（UI 线程同步，FBusy 守卫 + LOldSession/LOldRuntime 回滚）**：
  1. `OpenOrCreateSession / LoadSessionById`（外桶回退：本桶无则全域 `LoadSessionById` 扫描；异常→`ECore` 静默 nil，空 id→新建）
  2. `TRuntime.BindSession` + `ApplyConfig(FConfig)`（agent.*/provider.retry.*/runtime.* 等全键生效，nil→跳过）
  3. `PermissionProfileFromConfig` 提取 + `EnablePhase3ToolsWithProfile`（`FProfileOverride` 优先 config，`ppUnspecified`→默认，`BuildDefaultPermissionContext` 单源）
  4. **工作树恢复**：`FSession.Root` 空→`unavailable/no logical root`；否则 `BoundWorktreeId` 非空→`bound_worktree` + `IsGitRepoPath(Root)` 校验（非 git→`unavailable/not a git repository`，`ECore`→fail-closed）；无绑定→`IsGitRepoPath`→`bound_main`/`unavailable`
  5. `SetLogicalRoot`（恢复成功→`FWs.Root`/`bound_worktree` 路径，失败回退 `FSession.Root`/`FRoot`；`CanonicalRoot` 经 `PathRealPath` 填充，`ECore`→空退化）
  6. `CompareResumeExecContext` + `RecordExecContext`（`sandbox_profile`/`sandbox_mode` 双值漂移→`FExecContextNote` 独立于工作树 note，不吞告知；记录刷新为当前 config 值）
  7. `ResolveConfiguredProvider` + `SetProvider` + `SetAssistantStreamCallback(@BridgeDelta)`/`SetTurnRestartCallback`/`SetRetryNoteCallback`（流式与重试通道装配）
  8. `SetMirror` + `LoadUiFoldCache`（`ui.json` 一次读，`TuiTryFoldIdsFromJson` 容错，`kFoldMaxBytes` 限流）
- **turn 线程**（core `ThreadPool.SubmitDirect`，不建裸线程）：
  `RunTurnText/Message`；期间 `FStreamObserver` 每 delta → 锁内 `Mirror := Runtime.GetState` + 流式分流（`sdkThinkingDelta`→`FStreamThink`，`sdkTextDelta`→`FStreamText`，`FStreamPhase`） + `Version+1`
- **UI 线程** `PollSnapshot(out Snap)` / `PollStreamTail`：锁内版本号比对，变则换出 `FMirror`/`FStream*` + `FSeenVersion` 更新 → `TuiSession.SetSnapshot` / 尾块渐进
- **RunRequest / CancelRun / Resume / NewSession / ContinueRun / OptimizePrompt**：均 `FBusy`/`FOptBusy` 静默拒绝重入；`CancelRun`→`RequestCancel`（原子置态+打断 token，`CancelPending` 落 `session_state`）；`Resume`/`NewSession` 外层 `FBusy` 换绑守卫，`RunTurnAsync` 捕获 `ECore`/`Exception`→`FError`（`runtime error:` 前缀）并保 `FinishTurn`（`ClearStreamText`+`SetMirror`+`FBusy:=False`）
- **失败**：turn 异常→镜像错误串（状态条/闪线）；`ListDir`/`LoadUiFoldCache`→`ECore` 静默回退；`MoveSessionById` 需 `FRegistry`/`FGitMgr` 装配检查

## 4. 镜像一致性论证（线程安全核心）

`TSessionSnapshot` 与数组共享是设计好的（session.pas P8 快照注释）：

1. `FMessages` **从不原位改写**——只整体 SetLength 追加或换新数组；
   任何旧数组引用永远读到**一致的旧内容**（元素是 record，只读）。
2. 镜像 = 每次 delta 时在 turn 线程内新取的快照；UI 线程只持有
   **上一轮换出的旧引用**——turn 线程下一轮更新时另建新快照，
   旧引用无人再写 → 零竞态、零拷贝。
3. 非数组字段（Budget record / State）在**互斥锁内**整体赋值/读取，
   杜绝字节撕裂。
4. provider SSE 不解析：`FStreamObserver` 已由 runtime 提供 delta 事件
   （M8 S16），桥只转发快照。

## 5. 取消语义

| 用户动作 | 效果 |
|---------|------|
| Esc / /cancel | `Rt.RequestCancel`：打断重试 token + 原子置 asCancelled，**不跨线程写盘** |
| turn 线程 | 每步 `CancelPending` 自检 → 落 cancelled 事件 → 正常收尾 |
| turn 结束 | 快照镜像更新（state=Idle）→ UI 状态条复位 |

## 5.1 同步宿主的完成等待（V01）

`TuiBridgeWaitIdle(Bridge, TimeoutNs)` 复用桥线程池的完成条件变量，任务返回后再锁内读取 busy。负值等待排空；非负值传给 core 的 `WaitAllTimeout`，超时返回 False，桥和任务继续存活。调用者持有桥生命周期并串行提交，等待期间保持零新任务；桥 worker 内禁止等待自己。有限等待沿用 core 原语语义，不承诺严格整段墙钟截止。

同步测试先等待完成，再 `PollSnapshot` 检查最终状态与错误。UI 的 `OnTick/PollSnapshot` 保持非阻塞；取消请求的确认与 worker 返回分别观察。完整接口、不变量和五仓取舍见 [CONTRACT §141](CONTRACT.md#141-bridge-完成等待r21--v01)。

## 6. 切片边界

- S23 交付真事件循环 + 桥 + 主程序 `--tui` 装配；流式体验走「delta → 镜像
  → 每帧全量 SetSnapshot 重绘」（渲染管线已证 153µs/10 万行，余量 100×）。
- /resume、/quit、状态条、取消在桥内实现；右键菜单等后续交互后续片。