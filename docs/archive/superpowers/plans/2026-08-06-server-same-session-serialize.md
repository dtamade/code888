# M12 S13 server 同 sessionId 跨连接串行互斥 — 实施计划

> 目标：兑现 S12「driver 独占/互斥（S13 待定）」——同 sessionId 跨连接 create/turn **全局 FIFO 串行** + 锁内 reload（后到者看到先到者结果）。
> 依据：`docs/reference-codebases.md` §3.5；设计见 `docs/archive/superpowers/specs/2026-08-06-server-same-session-serialize.md`。

## 步骤（每步皆验证）

### 1. 设计定型 + 预提交 specs
- 已写入并预提交 `docs/archive/superpowers/specs/2026-08-06-server-same-session-serialize.md`
- 本次一并提交 `docs/archive/superpowers/plans/2026-08-06-server-same-session-serialize.md`（本文档）

### 2. TDD RED：test_agent 串行门测
- `tests/server/test_agent.lpr` 新增：
  - `TBlockProvider`（测试本地，`TInterfacedObject, TLLMProvider`）：`ChatCompletion` 首轮阻塞在 `IEvent.Wait`，`Release` 方法放行
  - `TestSameSessionSerialized`：共享 GateTable + 两 TAgentServer（`IThreadPool` Submit 并行）+ TBlockProvider；A 阻塞 turn → B turn 等待（`WaitAllTimeout` 短超时 False）→ 释放 → A/B 依次完成 → 断言消息数与磁盘事件行数
- test_agent 需补 `nextpas.core.thread` + `nextpas.core.thread.init` uses（S12 经验：program uses 顺序）
- run：`make test-server` → 新门测**红**（无锁时 B 不等 A，并发执行，断言失败）

### 3. GREEN：核心实现
- 新单元 `src/code888.server.gate.pas`：
  - `TSessionGate` record（Mut/Cond/Next/Grant）+ `TSessionGateTable` class（FItems 数组 + FLock + GateOf/Acquire/Release，排号制，条目懒建永不删）
- `src/code888.server.agent.pas` 改造：
  - `Create` 加 `AGates: TSessionGateTable = nil`；`FEntries` 条目加 `LoadedEvents`
  - `CreateOrGet` 记录 LoadedEvents；抽 `BindSessionAndTools` 公共过程（hooks+tools+bind）
  - create 分支：acquire → CreateOrGet → release
  - turn 分支：acquire → reload 判定（`CountEventLinesOnDisk > LoadedEvents`）→ ReloadEntry → SetProvider+RunTurnText → finally release
  - `ReloadEntry` 复用 public bind 过程（旧 Sess/Rt/Hooks Free → OpenOrCreateSession → 重建 + hooks 重注册）
- `src/code888.server.daemon.pas`：`RunAgentDaemon` 建 GateTable，`ServeAgentConnection` 传参；`ServeConnDirect` 传递
- `src/code888.cli.pas`：stdio 模式建 GateTable 传入

### 4. FAIL → PASS
- `make build` + `make test_serve` → test_daemon 6 绿 + test_agent S13 门测绿（RED 转 GREEN）
- 全量 `make test`：全绿（无回归）

### 5. Mutation 验证
- mutation A：去 turn 的 `Acquire/Release` → 串行门测**红**（并发交错）
- mutation B：去 reload（锁在但不确定重载）→ 串行门测**红**（B 看不到 A 结果）
- 恢复 → 绿

### 6. 文档同步 + 提交
- CONTRACT §1.5 加 **S13 DONE** 行（含三仓对照结论 + 门测数 + mutation）；未实现行更新
- ROADMAP M12 行（S1-S13 DONE）+ changelog
- `git commit -m "feat(server): same-session serialize across connections (M12 S13)"`

## 风险 / 注意
- reload 后用新 Rt，`Handle` 后续代码引用 `FEntries[Ent].Rt` 须取新实例（用局部 var 或重查）
- `CountEventLinesOnDisk` 每次 turn 前读盘（性能权衡，CONTRACT 记录优化项）
- exception 路径：acquire 后必须 finally release（防死锁）
- state/get 不 acquire（读视图语义，CONTRACT 写明非磁盘最新）