# MC1.3 本轮发现

## 恢复基线（2026-11-20）

- code888 工作树 `task/mc1-session-ownership-20261119`，HEAD `29436b88`，干净；main 仍为 `76e5c04f`，没有合并。
- 上轮实红 `build/logs/mc1-owner/mc13-ws-red.log`：同 WS state 回复在模型屏障释放前缺失；旧夹具屏障还位于首 delta 前，必须增强后才计新验收。
- core 固定基座 `100a94635417` 的同步 WebSocket 是单 I/O owner；已有 poll-driven WS session 需要有效 H1 session context。必须核实后续已提交 core 能力，不能继续根据分支名猜测。
- 恢复后尚无生产改动；接下来先恢复可证伪测试与依赖证据。

## 夹具设计

- `tests/server/test_http.lpr::AcceptServeProc` 已经可以真实 TCP+sniff prefix 服务一条 H1/WS 连接，复用该入口。
- 新可控 completion 第一次 `NextDelta` 返回唯一文本，第二次才发 `Entered` 并等待 `Release`。异步时由公开 `StartPushCompletion` 的通用 `LLMPumpProc` 驱动，不额外实现一套 pump；该屏障发生在首 delta 已交给 runtime 之后。
- `Cancel` 只记录已收到取消，不打开独立完成屏障。门必须在显式 `Release` 之前收到 state/cancel 各自 ID；不能因取消顺便完成流而误绿。
- 客户端按 ID 收集所有 response，不能用旧 `ClientSend` 的首响应规则，也不能丢弃乱序终态。读 timeout 只作为本次读取失败并断连，不能从半帧继续重读。

## 本轮准确红门

- `build/logs/mc13/ws-red-build-1.log`：固定 core `100a94635417` 重编 `test_http` RC=0（既有编译警告保留）。
- `build/bin/test_http --filter 'ws cancel during open stream'`：RC=1，0/1/0，约 1.29s；准确失败为 `same WS state replies before stream release: EHttpError: read deadline exceeded`。此前 create、首 delta 后第二读屏障、completion 未退出均已通过；finally 显式释放后完成有界清理。
- 新门与共享可控流夹具保留在工作树，没有生产修改。

## 五仓复核（固定 §6e.2 提交，只读 git show）

- codex `b12ac84be9b5`：`codex-rs/app-server-transport/src/transport/websocket.rs:173–228,290–329,363–369` 用异步 split sink/stream + 集中 outbound loop；`app-server/src/outgoing_message.rs:56–71,128–138,670–744` 连接 ID + 原 request ID 关联。借集中出口/关联，不把异步 split 当同步 stream 并发许可；`reserve().await` 不等于接纳时固定终态槽。
- opencode `07965844a5f5`：`packages/core/src/session/session.ts:38–50,192–234,254–257` 的明确路径归 host Scope；`packages/server/src/event-feed.ts:65–83` 有界 SSE 订阅溢出显式失败。借宿主执行寿命/隔离慢订阅者，不把 SSE 当 RPC 终态预算。
- grok-build `2bdd1d6a6369`：`crates/codegen/xai-grok-shell/src/agent/relay.rs:478–493,605–683` 集中异步写，拒其无界 channel；`leader/server.rs:379–405,1641–1705,1885–1926` namespace 请求关联，断线也有 EvictSessions/退出策略，不能泛称全部执行存活。性能/UI 维度继续以该仓为参照，预算不照搬。
- deepseek-harness `fcc0ad462172`：`packages/api/gateway/src/stream-server.ts:182–203,239–260,263–396` 串行 send + stream ID、上行完整帧字节预算；`session-controller/src/commands.ts:314–386` 接纳确认不等于执行终态。借显式接纳/溢出，不把 Promise 链当全连接有界预算。
- t3code `65accaf23cc5`：`apps/server/src/ws.ts:1989–2035,3648–3673` 协议/服务层分工；`terminal/OutputProtocol.ts:16–34,71–136` 按 client+request 的 ACK 窗口（8 chunks、终端流含 envelope 64KiB）。借请求级流控；不能笼统说它没有有界流控，也不能当成通用 RPC 终态保留槽。
- 五仓均未找到本仓固定终态槽+接纳配额同形证据，该项 N/A；据 core 的实际约束选择单一 evented I/O owner，不照搬独立阻塞 writer。

## core 依赖核查与集成边界

- 已提交 main `1083174943`，远端 main `f34e9c0318`；关键 accepted/H1/WS 接缝与旧基座无新增。不能把本地 main 当作已落远端。
- `http.server::ServeAcceptedHttpConn` 只包装 prefix 后同步 ServeConn。H1 `IHttpServerSessionFactoryWithContext` 已存在，默认 transport 解析仍为内部实现；readiness 的 context/accepted 注册也为 private。
- `UpgradeWebSocketHandoff`、`IWebSocketFrameSession`、worker push 已存在；H1→WS 预读字节的 prepend 与迁移主动推进也已有。应复用这些，补外部 accepted connection 驱动入口，不能应用侧拷贝 readiness reactor。
- 常规 worker completion MPSC 无界；WS 已编码队列 65536 字节与迁移暂存 256 条不能替代端到端回投接纳预算，且 worker Send 返回无实际排空 ACK。
- 真实 core main 状态（只读）：修改 `core/docs/path/MIXUSE-AUDIT.md`、`core/src/nextpas.core.http.middleware.auth.pas`，未跟踪 `core/.handoff/` 与两个 QUIC 文档；main 领先远端 8。未读取未跟踪内容，不触碰。
- core 根 AGENTS 要求只准备 landing 候选，不得未经当次授权自行 push main；code888 bridge 也禁止 main 脏时合并且要求 origin/main 先落。可先在独立 core landing worktree 完成实现与验证，集成需由 owner 处理这些边界。此时不向用户重复询问已经批准的技术方向。
- 已按项目脚本创建唯一候选：`/home/dtamade/projects/nextPas/.worktrees/mc13-accepted-http-20261120`，分支 `landing/mc13-accepted-http-20261120`，基线为 main 已提交 `1083174943`；不含 main 的未提交修改。已只读感知全部 worktree 的 status 与最近5提交，不改旁树。
- 最小复用方向：让既有 readiness owner 支持单条 accepted connection，复用其 completion/迁移/deadline/关闭推进循环，HTTP 保留旧同步 helper，新增明确 evented accepted 能力。避免在 app 手写帧驱动器；入口第一轮主动推进保留 prefix，不能等新的 socket 事件。
- `thread.pool` 为惰性起线程（源码64–71、217–225、267–292），不是构造即按CPU创建线程；仍需测试实际 handoff/关闭寿命，不以此声称新路径性能已验收。
- core 候选先新增 `test_http_accepted`：通过现有公开 `ServeAcceptedHttpConn` + 明确 epoll 选项，检查真实 HostSessionContext、全包prefix主动推进、迁移窗口推送、首帧回显与close。`make hygiene` RC=0。首次 focused 编译发现测试需从 enum owner 导入事件常量、TTestSuite 无 Free；仅修夹具导入/收尾，不计为行为红。
- 修正夹具后 core focused **0/2/0、RC=2**，两门均准确失败在 `accepted evented HTTP provides a real session context`，日志 `accepted-red-2.log`。
- 最小实现复用 readiness 既有 poll 循环（抽成 `RunPollLoop`），新增可选 `ITcpServerAcceptedConnection`；HTTP helper 对明确 evented backend 用该能力，threaded 原路不变。sniff/H1/WS 预读均复用 core adapter。首次修复后 focused **2/0/0、RC=0、HEAPTRC OK**，hygiene=pass；仅证明新入口两门，尚未扩大验证/评审/landing。
- core 既有 WS upgrade 扩大门 **10/0/0、RC=0、HEAPTRC OK**。既有 `test_http_server` 编译即失败：两个本来的 ITcpServerWorkerHandoff mock 缺 `PendingWork`（该接口字段此前已存在，本轮未改）。先保留失败，使用提交基线作对照后才决定最小夹具同步，不把编译失败计产品回归通过。
- 使用未改的test_http_server源码、旧core `100a94635417` 与独立build目录直接编译，精确复现同两个 `PendingWork` 编译错误，日志 `http-server-old-core-baseline.log`。已仅为同步/拒收mock补0在飞实现，不改测试断言或生产接口；后续重新执行门。

## 断发起端门的第二个真实缺口

- 新 `TestDaemonTurnSurvivesOriginDisconnect` 用真实 daemon、A断TCP、reactor断线记账、B load/state/cancel。固定旧 core 重编成功后 **0/1/0、RC=1、1.61s**，`disconnect-red-1.log`准确卡 `mc13-load`。
- 此前断线观察、provider calls=1/cancels=0、completion仍阻塞与turn未终态均通过；故不能再笼统说“断线自动取消”。根因 `HandleSessionLoad` 无条件 AcquireTicket，B 只想取得已有 owner lease，也被长 turn 挡住，无法发其后的 state/cancel。
- 最小修正：普通 load 若 registry 已有 owner，仅建立连接 lease；冷加载或 beforeMessageId fork 仍保持原 gate/持久化路径。现有 owner 的 lease 不读/修改 runtime，不需要等待执行独占；这样可在不消费新 core API 的前提下独立修复控制接续。
- 主工作树修正后，固定 `100a94635417` 重编并实跑同门 **1/0/0、71ms、RC=0**。B 在显式完成屏障未打开时 load/state/cancel 均已返回；断线task单次终态、取消归因、provider恰1和控制关停通过。尚不替代负控、现有回归或WS门。
- 将本轮load gate条件临时恢复成无条件等待，重编后同门准确 **0/1/0、RC=1、1.59s** 再卡mc13-load；现已针对性恢复条件，继续校验SHA256并重编，未清空其它改动。
- 针对性恢复后 SHA256 与负控前逐字节一致。补一条自然完成对照：仅看“cancel次数0＋仍在飞”不能排除只设置runtime取消旗而未调用completion.Cancel；没有显式B取消的场景必须在释放屏障后回Idle。原显式B取消场景保留为第二门，分别验证断线不取消与跨端取消。
- 双腿同源码实跑 **2/0/0、96ms/73ms**。临时在 `FreeDeferred` 对连接owner调用真实 `Runtime.RequestCancel` 模拟错误断线策略，重编后自然完成门准确红 **0/1/0、72ms**：B期望Inferring，实际Cancelled。仅撤掉本次插入的负控代码，继续以SHA256校验恢复。
- 独立应用审查未发现本轮窄修/双腿测试有证据的P0/P1/P2；仅只读结论，不替代回归。core三项审查修正后新门 **5/0/0、HEAPTRC OK、hygiene pass**，仍待修正后扩大回归。
- 应用冻结源码回归已结束：agent **159/0/0**、owner **20/0/0**、daemon **87/0/0**，三个RC=0，源码摘要前后一致。`app-regression.json`保存；WS新门仍红，不据此称完整server全套绿。
- core增加真实 `PreferPollWorkerHandoff=True` 的第6门，记录handler与owner线程ID，防止把callback里调用worker API当成实际worker验证；该门触发accepted owner关闭后未退出，夹具有界fail-fast，出现heaptrc退出转储，整轮无效不可计绿。前5门不作为含第6门版本的最终结果，正在取线程栈定位。
- 两次gdb取栈和断点序列证实：同一个H1 state在一次completion续进后再次进入 `H1PollSubmitCurrentRequest`，迁移释放旧state时第二个worker仍访问它，发生SIGSEGV。根因是已提交迁移但尚未替换target的窗口仍能被旧wake再次Advance；不是简单read/write并发。新增 `FPollHijackPending` 终态停驻位，inline/worker迁移提交后置位，Advance与deadline不再重入旧HTTP请求；不另写协议、不用sleep规避。
- guard后的gdb时序不再重复submit，但第6门收到echo先于迁移窗口push；追源码发现 `EndHandlerWork` 错把迁移延期窗口也关闭，早发的WS completion可落到旧H1后丢失。`FlushDeferredPushes` 区分handler完成与BindTarget迁移完成：只有后者可关闭FDeferActive；检查与关窗在原锁内。原“窗口空也必须关闭”的BindTarget规则保留。
- 两处迁移修正后，新门 **6/0/0、RC=0、HEAPTRC OK**（`accepted-worker-window-fix.log`）。冻结该版扩大回归：net server **65/0**、WS upgrade **10/0**、HTTP server **158/0**、prepend **5/0**，四套均RC=0且HEAPTRC OK；HTTP source-contract脚本门RC=0，hygiene均通过，源码摘要前后一致（`core-final-regression.json`）。脚本门没有Pascal用例summary，不把它硬计入通过数量。
- app静态批次100s外层预算到期，整体不计通过；日志已明确docs-check通过（GEN4039）、check-modules通过，随后check-duplication被终止。检查未残留本次docs循环；只续跑未完成的duplication/tempdir，保留首批超时证据，不重跑已通过目标或拼成单次完整make check。
- 静态余项300s批次在check-duplication通过后又于check-test-tempdir到期，整体RC=124。保留该批日志/JSON，不称完整make check通过；后续只补未完成的tempdir。此类长检查采用独立进程组，超时仅结束本次组，未清理共享临时目录。
- app剩余 `make check-test-tempdir` 单独运行RC=0；因此docs-check、modules、duplication、tempdir四个相关静态目标均已有通过证据，但不是单次完整make check，也没有重跑应用全量。
- core二次审查未确认P0/P1，但指出新复用契约的旧有限watchdog跨轮强关风险和基线非poll session异常漏gate/close。新增有限预算跨轮drain、抛异常session+MaxConns=1的两门，先动态复现，再做最小收口，先前244门不提前算作新增修正后的验收。
- 首轮8门为 **7/1/0**：非poll异常精确红gate应0实际1；watchdog门初版只看owner Done，静态核验发现旧watchdog先移除poll注册再关socket，owner仍可能睡到自己deadline，因此“Done未到”会假绿。已将判据改成真实peer读必须到期而非提前EOF，不放宽时间预算，也不据静态怀疑直接改产品。
- 改为真实peer观测后 **6/2/0**，准确命中提前EOF和gate漏还。最小修正：每次运行使用独立watchdog gate，收尾join后撤销旧gate、下一次运行重建；连接任务捕获非poll session执行异常后仍走原server-owned关闭/observer/gate结算。没有改时间预算或取消这两条断言。
- 最后两处修正后 focused **8/0/0、RC=0、HEAPTRC OK、hygiene pass**，见`accepted-watchdog-exception-green.log`。服务重启后日志/源码都保留；应用验证无需重跑。core后续只重跑受readiness修正影响的扩大门，前版244门不直接套给新版。
- 重启后修正版本扩大门已结束：net_server **65/0**、http_server **158/0**、ws_upgrade **10/0**、ws_session **10/0**，全部RC=0、HEAPTRC OK、hygiene pass，源码摘要前后相同（`core-v2-regression.json`）。未重跑应用已完成门。
- 额外核查普通HTTP deferred的真实worker路径：既有 `test_deferred_response` 只用默认inline且带既有shim，不能直接当成真实worker的EndHandlerWork覆盖；准备复用公开suspend/context/deferred ACK协议补消费者门，不修改其旧手写测试框架。
- 普通HTTP真实worker兼容门已补入同一core套件：handler持fence时SubmitDeferredBytes，返回后正文正确、实际排空ACK恰一次、同连接下一请求正常，handler线程与I/O owner不同。最新 focused **9/0/0、RC=0、HEAPTRC OK、hygiene pass**；仅测试源码新增，生产源码与core-v2扩大门完全相同，不重复已完成扩大门。
- core本地候选f3d9b97859已提交；提交后landing-check RC=0、9/0+heaptrc0且clean。应用绿色修复65f43781独立提交；当前WS红门在相同应用源码上重编仍0/1/0、1.31s，单独保留。22:30再次核对两侧源码摘要不变。
- 未执行main合并/推送/工作树删除。受限于code888桥接规则和core landing责任，下一阶段需要core主线负责人将候选落origin/main；现有主树dirty与8个未发布提交没有被本轮改写。已完成局部工作和仍未完成WS/预算明确分开。
- core HTTP server 夹具同步后扩大门 **158/0/0、RC=0、HEAPTRC OK**；net server为 **64/1/0**，唯一失败是其源码契约仍搜索抽取前的 `while` 字面串来定位cleanup；需要检查新共享loop的真实清理覆盖，更新结构门定位而非删除断言。原WS升级仍10/0/0。
- 独立core审查发现两个P1和一个P2：最后worker计数归零无可靠wake会挂起、shutdown时ownership可能在worker完成前取值、inline shutdown后draining未复位影响实例复用。先增加3个真实barrier/复用门重现，再改归还计数与收尾，不能把已有2门绿当寿命闭环。
- 新增3门准确复现：`accepted-lifecycle-red.log` **2/3/0**；失败分别为最后worker不返回、ownership错误、第二次ServeAccepted被draining拒绝。修复采用owner自有任务计数“先减再wake”，不依赖pool返回后才减的pending；target结束后在cleanup join handoff worker，最后读ownership并复位draining。没有用定时轮询掩盖丢wake。

## 2026-11-21 core 候选更新

- `git ls-remote --exit-code origin refs/heads/main` 确认远端为 `5556622d206d61e8dbca2fa48522ba7b79e31269`。本地 main 已提交基线为 `a7113fe25779e7c2fbf8725cda13796693a127ef`，另有他人在主工作树处理的改动。旧候选相对当前本地 main 落后 11 个提交。
- 在 `/home/dtamade/projects/nextPas/.worktrees/mc13-accepted-http-20261121` 将 `f3d9b97859` 重放为 `c90a7183c4e415904bb59025cbafc73ba3f57aff`。新候选仅比本地 main 多一提交，15 个路径的二进制 diff 逐字节相同，基线卫生门及候选 `git diff --check main...HEAD` 已通过。
- 固定应用 core `100a94635417` 的 `make check-core` 通过，191 项能力全部存在。应用 WebSocket 接线仍待 core 候选进入 `origin/main` 并完成能力登记。
- `c90a7183c4` 的八条验证命令均退出 0。`landing-check` 内含新专项 **9/0/0**，其余 HTTP server 158、TCP server 65、WS 升级 10、WS 会话 10、H1 prepend 5，六套共 **257/0/0** 且 heaptrc 全绿。另两条为 HTTP source-contracts 与反哺同家族测试登记检查。验证前后源码摘要、HEAD 和 main 一致。完整证据在候选下的 `build/logs/mc13-replay/results.json`。

## 2026-11-21 隔离发布候选

- GitHub 分支查询确认 core `origin/main` 已独立前进到 cookie auth `3d8254adf9`，本地 `main` 的 `a7113fe257` 不在其中。两者的分歧不经本轮处理，核对仅用远端已发布提交。异步 I/O 的在途 worktree 同改 H1、readiness/runtime 等七条路径，已向相应线程说明隔离方案；没有把其未提交或未发布改动作为 MC1.3 基线。
- `landing/mc13-accepted-http-origin-20261121` @ `452d7ff2d1a3692680aca68ed11ce8460c90d7e8` 直接以 `3d8254adf937b334c6bd1b7170ba59a86e095a57` 为唯一父提交。原候选 15 路径的二进制 diff 逐字节一致；cookie auth 和本地 bigint 文档均无候选差异。
- 复验：`make landing-check BASE_REF=3d8254adf9 ...` 及六个 focused suite 共 **282/0/0**（accepted 9、HTTP 158、TCP 65、WS 升级 10、WS 会话 10、prepend 5、cookie auth 25），均 heaptrc 零未释放。HTTP 源码契约和 backfeed-contract 退出 0。当前应用只用既有 API 对候选做隔离编译与六个 HTTP/WS 兼容门，**6/0/0**；未将候选设置为应用依赖，未执行尚红的流中控制门。证据：候选 `build/logs/mc13-origin/results.json`。
- [PR #29](https://github.com/dtamade/nextPas/pull/29) 为 open、一提交、15 个路径，GitHub 报告 mergeable 但 checks unstable。候选 Linux 验证、Core CI Linux 与 Windows check 注释均为计费或支出限额导致任务未启动；core 当前远端基线的 Linux check 也有同样注释。工具取证仅查询，不能把它推断为代码失败或把本地验证代替托管 CI。已记录到 PR，未合入或推送 main。

## 2026-11-21 PR #29 合入与同 WS 控制接线

- 远端 main 在候选期间前进到 TLS handshake policy `6615a5cb26`。以该已发布提交为基线隔离重放单提交 `215cb3280d`（15 路径二进制 diff 逐字节一致），合入前本地 16 套 **361/0/0** + 源码/反哺契约 RC=0 + 应用兼容 6/0/0；GitHub merge `3ebba70302`（parents `6615a5cb26`+`215cb3280d`）。证据：候选 worktree `build/logs/mc13-origin-v2/results.json`（ok=true、source_unchanged、clean）。托管 CI 仍被计费阻断，合入依据是本地全量门，不是在线 CI。
- 应用消费检出 `/home/dtamade/projects/nextPas/.worktrees/code888-core-main` @ `3ebba70302` 干净；`make check-core` 193 能力 missing 0。能力登记两条：`unit nextpas.core.net.server;`、`unit nextpas.core.http.server;`（rev advisory）。
- 接线要点：http 定义 `TWsRpcDispatch` 回调避免 http→daemon 循环 uses；`TWsAgentSink` 生命周期=Create RetainInFlight / Closed SetRpcSinkCtx(nil)+FreeDeferred+ReleaseInFlight（漏还占位则 FFreeRequested 永悬、server 泄漏）；升级失败路径 sink 析构回滚占位+handler except 补 LServer.Free。agent `EmitRpcText` 三档单源，调用点统一传裸 JSON，FSink/FWriteFn 档内补 FramePayload 帧头保持 wire 兼容。daemon `WsRpcDaemonDispatch` 复用 `AgentHandlerDaemon`；同步响应在 reactor owner 上下文 `ASession.SendText`，deferred 终态经 EmitRpcText→FJsonRpcSinkFn→WsDaemonSinkFn→`SendTextFromWorker`（worker 上下文），两档各归其线程。
- shed 语义教训：`TurnWaitShedLocked` 必须回**入队时捕获的** `AWaiter.Sink`（S1 槽位切换后 server.FSink 可能已换）；全改经 server 出站致 agent 3 门红（H-B/F12/H-H）。恢复 Sink 优先、仅 Sink=nil（WS 等位者）经第三档后 159/0。
- 锁序/生命周期核查：core `SendTextFromWorker` 仅投 FWorkerPush 队列、事件回调不持出站锁 → 与 TurnWaitMu 无反转；`FreeDeferred`/`ReleaseInFlight` 语义与 public 可见性确认；shutdown 经 GStopEvent 回退可用；shed 快路/等位满经 AResponse 回包（WS 可达）。
- 红门转绿证据链：focused 1/0/0（68ms）→ 撤注入负控 0/1/0（1.30s，准确红在 state 读截止）→ 恢复 SHA256逐字节一致 → 复绿 1/0/0（69ms）→ 四套 358/0/6 → `make test-server` 9 套 **427/0/6、RC=0、failure_lines=0**。daemon 首轮崩溃=沙箱 TMPDIR 长路径超 UDS 108 字节（环境），短路径后 87/0。
- 未收口：WS reply 保留槽预算（core 帧会话 worker-push 只有字节上限+溢出断开）需第二次 core 反哺；pre-start cancel 被 `DoPrepare.NewTurnCancel` reset 覆盖的窄窗归 MC1.4。MC1.3  checkbox 保持未勾。
- 收尾扩大验证通过：隔离 `FULL=1 make check` **RC=0 / 369.7s**（GEN=4039、core-negatives fail-closed、web ui green）；`FULL=1 make test` **RC=0 / 929.7s / 88 套件 3862/0/6**，failure_lines=0，源码摘要前后一致、core `3ebba70302` 前后干净。较 MC1.2 终版 3859 净增 3（断线双腿+同 WS 门）。6 跳过=gated 1–6 opt-in 环境门，不计通过。证据 `build/logs/mc13/final-ws-*`，聚合 `acceptance-ws.json`。
- 收口提交 **`c84d5c0f`**（feat(server): MC1.3 同 WS 流中控制接线），10 文件同批（能力登记+allowlist+三源码+门+四文档），工作树干净。临时 runner 归档 `build/logs/mc13/verification-runner.py`、probes 临时文件已移除。MC1.3 checkbox 保持未勾（WS reply 保留槽预算待第二次 core 反哺）。

## 2026-11-21 MC1.4 入口：重试与审批安全门（定位阶段）

- MC1.3 切片收口后按 ROADMAP 进 MC1.4（server 模块）。三子项：① pre-start cancel 窄窗；② 跨重连 turn 操作幂等（operation id + schema/能力门先行）；③ 审批/取消代际绑定（旧审批 ID 对新请求无效、两端相反审批仅一生效）。
- 既有基础（非从零）：审批竞态已有 `approval-superseded`（S2 LAN 双端先到为准后到 -32602，`ApprovalRace` 结果形）；relay 去重（tenant isolation/empty fallback/local transport=local）；create/load 幂等（load 池内复用、断开重连快照零重放）；排队取消 `RequestQueuedCancel/ConsumeQueuedCancel`（命中即跳过永不跑）；跨端打断 `RegisterCancelTarget/BroadcastCancel`（Operation.CancelTarget 绑生命周期）。缺口在 **turn 操作级跨重连幂等键** 与 **取消/审批的 turn 代际绑定**。
- **pre-start cancel 窄窗精确根因**（源码核读）：turn 启动序 `server.agent.pas` AcquireTicket(3890)→TryBeginOperation(3894)→RegisterCancelTarget(3904)→ConsumeQueuedCancel(3910)→**ClearCancelled(3935)**→StartTurnMachine(3961)。`runtime.turn.pas:1899 DoPrepare` 首行 `StateMgr.NewTurnCancel`（`runtime.state.pas:239` 换新 FTurnCancel、清 FCancelEventRecorded，**不清 FState**），紧接 `SetStateByEnum(1)` asPreparing 覆盖 seCancelled。`CancelPending`(state185) 双判据 `FState=seCancelled OR token.IsCancelled` 在重置后皆假；runtime infer 只查 token 不查门表标记。故取消若落在 **ClearCancelled(3935) 之后、NewTurnCancel(1899) 之前**：HandleTurnCancel(2716) MarkCancelled 置门表标记 + RequestCancel(2726) 取消旧 token/置 seCancelled，随后被 NewTurnCancel+SetState 双重覆盖 → 丢失。3907-3909 注释声称「token 覆盖 100ns 竞态窗」有此洞（旧 token 被替换）。
- 候选修复（待五仓对照定夺，不赶半套）：A. **server 侧起跑后复检**——已核实 StartTurnMachine(3681) 经 RunTurnMachine 同步跑完首段（含 DoPrepare）才返回（3954 注释属实），返回后 turn 挂 infer 流；门表标记若被 3935 之后的取消置位则复检 `FGates.IsCancelled` 并对**新 token** 重 apply RequestCancel；纯 server 层，但 DoPrepare 已 RecordMessage（pre-start 取消仍留用户消息副作用）。B. **代际绑定 NewTurnCancel**——Operation 带 generation，CancelTarget.RequestCancel 记录所取消的 generation，DoPrepare.NewTurnCancel 按本 operation generation 判定是否保留 pre-start 取消（区分上一 turn 残留 seCancelled）；跨 server→runtime 签名，但与③审批代际同源可复用。C. NewTurnCancel 前检 pre-start pending 标志跳过 DoPrepare（最干净但需 runtime 感知 operation 边界）。
- schema/能力门落点（子项②前置）：`server.schema.pas:139` turn/run 参数现 sessionId(必)/text/files/profile/sandbox，operationId 幂等键须补 optional SF + caps 标志 + 方法集/参数快照门（test_agent schema 快照冻结，加参须同步 golden）；`approval/decide`(154) 现 key=MakeApprovalKey(tool,input) session 域、结果形 ApprovalRace（先到为准后到 -32602 approval-superseded），代际绑定须使旧 (tool,input) key 对新 turn 请求无效。
- **五仓对照定案（设计单源在 codeServer888 §6e MC1.4 子 bullet；子代理 ses_e01e1e804ffe836d8mJr56tE7C 逐条 file:line）**：②幂等走 deepseek 事件日志推导（契合 D19 事件真源，省 receipt 表）+ t3code accepted/rejected 双态重放语义，拒 codex 仅关联无去重；键=(sessionId,operationId)，operationId 落用户消息事件 source，缺省不去重向后兼容，shed 类拒绝不录持久 receipt 允重试。③代际=operation generation 单调计数（TryBeginOperation 递增绑 Operation），借 grok epoch+await 后复验/AbortAnnouncement 高水位、opencode bind-before-publish、t3code 类型化 stale 错误、deepseek turn 边界包围审批；拒 codex 静默丢弃 stale；审批 stale→-32602 approval-stale，first-answer-wins 沿用 ApprovalRace。①pre-start 五仓一致不 latch；借 t3code queued-run 一等实体/provider 启动前中断态、deepseek keepInbox 明文不 arm、grok 保留真实排队 prompt；本地采 server 起跑后按 generation 复验对新 token 重 apply（StartTurnMachine 首段同步含 DoPrepare 已核实），prepare 期 RecordMessage 副作用诚实记录。执行序 K1 schema/能力门→K2 幂等→K3 审批代际→K4 pre-start 修复，每子项红→绿→负控。
- 五仓机制矩阵要点：Q1 客户端铸 ID+服务端持久去重 opencode/deepseek/t3code 有、codex 仅 projects 层、grok N/A；Q2 代际 grok 最细（prompt_id+epoch+指针身份 await 后复验）、codex/t3code 显式 turn_id/runId 报错、opencode Job generation、deepseek turn 边界即代际；Q3 启动前取消保留五仓皆有且一致不 latch 下一轮。排除误判：t3code orchestrationV2IdTable/DedupedBodies 是 wire 压缩/带宽去重非操作幂等；deepseek openGeneration 是客户端流重同步代际非服务端操作代际；codex client_user_message_id 仅关联标记。
- **K1 精确入口（schema/能力门，已核读机制，待红门先行）**：① `server.schema.pas:139-142` turn/run 经 `WriteMethod(B,name,[SF(param,type,required)...],resultShapeName)` 声明，SF 在 :42/51、WriteMethod :61-85 发 {name,params:{field:{type,required}},result:名}；result 形（InitCaps/TurnResult/ApprovalRace）**仅名引用，schema.pas 264 行无 $defs 段**。加 `SF('operationId','string',False)`。② initialize caps 是**硬编码 JSON** `agent.pas:1776` `{"capabilities":{"textDocumentSync":{"openClose":true,"change":2}}}`（HandleInitialize 尾 RespondResult），无结构化 caps builder；加 `operationIdempotency` 布尔须扩此 JSON。**诚实约束**：K2 dedup 未实现前该 cap 必须 false（或暂不声明），不得虚报 true；K1 声明 false + 门断言 false，K2 实现 dedup 翻 true + 行为门。③ 快照门 `test_agent.lpr:670+` 是 **Pos 存在性断言**（BuildServerSchema 子串），加 operationId 须补 Pos 断言；方法集计数不因加参变。**待探明**：initialize 响应是否有精确 golden 门（test_agent/test_superset/loopback golden断言 capabilities 全串），加字段须同步；breakpoint/ide caps（TC-IDECAPS-001）在别处（非 initialize），K1 不动。④ 红门先行：先写断言 schema 含 operationId + initialize caps 含 operationIdempotency=false（当前红），再改 schema+caps 转绿，负控撤参复红。K1 只 schema/caps 声明，不实现 dedup（K2）。
- **K1 已闭环（2026-11-21，证据 build/logs/mc14/）**：caps golden 探明=**无全串精确门**（test_agent:1475 字段级 ObjectGet；scripts 各 e2e 仅 `'capabilities' in r`；fake_server.py 是 TUI 假 LSP 不相干），加字段安全；真正冻结门是 `TestSchemaSnapshotTypedParams`(test_agent:1215) 类型化参数快照 + `TestSchemaSnapshotMethodSet` 33 方法序（加参不动方法集）。红门=typed-params 加 `K17CheckParam(M,'operationId','string',False)` + 新独立门 `TestInitializeIdempotencyCapHonest`（declared && Kind=bool && **AsBool=false**，防虚报）。**红 158/2/0**（精确红在 `param present: operationId` / `operationIdempotency declared`）→ 实现（schema SF + caps JSON 扩 `operationIdempotency:false` + CONTRACT InitCaps 形表/方法映射行同步）→ **绿 160/0/0**。**双负控**：A 撤 schema 参→**159/1/0** 仅 typed-params 红（caps 门绿，各守单源）；B caps 翻 true→**159/1/0** 精确红在 `idempotency cap false until K2 dedup lands`（证守值诚实非仅存在性）。两文件 SHA256 恢复逐字节一致（`k1-schema.sha256`/`k1-agent.sha256`）后复绿。**扩大回归 make test-server 9 套 428/0/6 RC=0**（较 MC1.3 427 净增 1；grep 'failure' 3 行皆绿测试名）。静态门：check-modules PASS（allowlist body fresh edges=3327，无新 uses 边）；docs-check 首红=GEN:TEST-COUNT 4039 冻结，`gen-test-count.sh` 无参只打印、`--emit` 出块手工粘 docs/testing.md→4040 后 PASS。**Makefile 陷阱记录**：`ROOT:=$(abspath .)` 致目标全绝对路径，`make build/bin/test_agent`（相对）被判「无需做任何事」静默不重编——必须 `make "$(pwd)/build/bin/test_agent"` 或 phony 目标。
- 五仓对照已派 explore 子代理（ses_e01e1e804ffe836d8mJr56tE7C，只读）：三问=跨重连操作幂等键/审批取消代际绑定/pre-start 取消保留，逐仓 file:line +借鉴拒绝建议。返回后据此定②③方案与①修复位置，再红门先行。
- 下一步：子代理返回→定 generation 形状与 schema/能力门→红门（pre-start 取消确定性屏障复现 + 重试只回原操作 provider 恰一次 + 旧审批 ID 对新请求无效 + 相反审批仅一生效）→实现→负控→扩大验证→提交。MC1.4 未实现这些门前不得标 MC1 完成。

## 2026-11-22 MC1.4 K2 操作幂等闭环（K2a 事件推导重放 + K2b 在飞附着/gate 后复检）

- **形状定案落地**（设计单源 codeServer888 §6e，五仓对照已内嵌）：幂等=事件日志推导（D19 单源，**无第二套 receipt 表**）+ t3code accepted/rejected 双态重放语义；键=(sessionId,operationId)，缺省不去重向后兼容；shed/准入前拒绝不录持久事件允重试。代际=owner.FToken 既有单调计数（K3/K4 直接复用，不另设计数器）。
- **K2a 时序不变量**（同步面，已实现）：accepted 在两条执行路**执行前**追加（ApplyExplicitIdentity 后、StartTurnMachine/同步 RunTurnText 前）——异步首段 DoPrepare 在 StartTurnMachine 内同步录 user，accepted 必须先于 user 否则推导窗错位；起机器失败=准入后终态录 done-error（接受即可能有副作用，重放错误比重跑安全）；done 追加先于响应上线；best-effort guarded（日志失败不破响应路）。纯单元 `code888.server.opid`（payload 构造+行扫描+ReplayTurnResult 重放推导，parse+rebuild 非字符串手术）。
- **K2b 共享态落 owner**（sessions.pas，MC1.2 既有 FOperationMu 守护）：`IServerOperationAttachment{NotifyDone/NotifyError}`（传输无关，owner 域不引 rpc 类型）+ 三法 `TryAttachOperation/AdmitOperation/ResolveAdmittedOperation`；admitted 单槽（FAdmittedId/FAdmittedToken/FAdmittedAttachments，TryBeginOperation 排他⇒每 owner 至多一条在飞）；Resolve 锁内摘除锁外触发（单附件异常不影响其余）；EndOperation 安全网补 -32603不永挂。agent.pas `TOperationAttachment`（RetainInFlight/notify 后 Release，FReleased 防双触，destructor 兜底）。判定序=入口 TryAttach 先于扫描→oshAccepted 双检（登记先于 accepted 追加⇒accepted 可见则条目必曾登记）→**gate 后复检**（AcquireTicket 后、TryBeginOperation 前再跑同一判定，关排队双跑窗）。推送名 `operation-attached`（连字符，additive 不入冻结门）。
- **K2b 席位记账**（修 k2b-green2 泄漏）：threadvar `GOperationAttached`（RunTurnAsync 入口清零、TryAttachInFlight 命中置 True）；`AAsyncTurn := (not HasResp) and (not GOperationAttached)`——附着无机器终态钩子（DaemonTurnDone 永不触发），按同步口径 finally 归还 scTurn 席位+TurnStatDone，保 E-T5 恰一次配平。附着路径 Exit 经外层 finally 归票。
- **门测证据**（build/logs/mc14/）：K2a 红 160/2→绿 **162/0/0**→负控撤推导精确红 160/2→SHA256 `d288d31c…` 恢复复绿。K2b 三门隔离绿（同连接附着/跨连接附着/排队复检）；**双负控精确红**：①撤入口 TryAttach（`if False and (FAdmittedId=AOperationId)`）→附着门红；②撤 gate 后复检（`if False and TryDedupOperation(...)`）→**仅排队复检门红**（`exactly one queued same-key turn replays via post-gate recheck`），附着两门仍绿（证各守单源）；SHA256 `4e602f02…` 恢复一致复绿（连跑两次 3/0/0）。
- **排队复检门确定性构造**（TestHttpWsOperationIdQueuedRecheck，新门）：blocker turn（无 opId）占会话票阻塞探针屏障（Entered 见证⇒票已持，屏障在取票后）；orig/retry 同 opId 此后入口必 miss（barrier 未放⇒orig 不可能 Admit），各推 queue-changed（入口判定后/取票前发射＝已跑入口判定的确定性见证）；cap=3 保证三者过 daemon 门（席位先于入口判定，已核 AgentHandlerDaemon TryEnter scTurn 在 dispatch 前）。放屏障后票 FIFO 先取者执行（Admit→accepted→done→Resolve→归票，tramp 序已核）、后取者复检命中 done 重放。**池调度不保证 orig/retry 取票序⇒对称断言**：恰一方 deduped、provider 恰 2 调（blocker+执行者），序无关。撤复检则后者双跑 Calls=3 双方无 deduped 精确红。
- **caps 诚实翻 true**：K2a+K2b 行为门全绿后 agent.pas HandleInitialize caps `operationIdempotency:false→true`，test_agent 诚实门 `CheckFalse→CheckTrue`（断言 true after K2a+K2b behavior gates green）；schema.pas/test_agent schema 门注释同步。重放/附着响应=原 TurnResult+additive `deduped:true`（旧消费者忽略）；**保留窗**：会话日志修剪/压实后旧 accepted/done 痕迹消失→该键重试落回正常执行（幂等仅在保留窗内保证，CONTRACT turn/run+InitCaps 已注明）。
- **全套件游移失败根因定案**（先排除顺序依赖，再归因负载）：①顺序依赖嫌疑=GShutdownPhase 进程全局（PumpSubmitAllowed 读它，shutdown 单调推进到 psAsyncDone）——核读 ServeAcceptLoop 入口 `GShutdownPhase:=psRunning` 复位（daemon.pas:2432，注释「上一段 Done 不污染下一段」），全套件 relay-tap/http-rpc 在首个 daemon 测试前跑相位仍 psRunning⇒K2b 原位不毒化它们；subset/diag 的红是临时把 K2b 复制到 relay-tap 之前的人为排序产物，非真 bug。②负载依赖=共享机并发编译（load 10–18、4–6 ppcx64）CPU 饥饿：http-rpc 隔离跑耗时 11–24s（常态 <1s）、MC1.3 隔离 1/3 红，证纯环境饥饿非代码缺陷。**修复=deadline 型门负载鲁棒硬化**（仅放宽时间上界、断言/屏障逻辑不动）：K2b 三门 IO 1500→5000/WS 1200→5000/屏障 3→10s/槽位等待 150×20ms→400×50ms/drain 10→20s；既有 HttpRoundTrip 读截止 3→10s、MC1.3 IO_BOUND 1500→5000/WS 1200→5000/屏障 3→10s/drain 10→20s。硬化后全套件负载 ~11 **连跑两次 95/0/6 RC=0**（K2b same-conn 负载下 16–18s 仍过）。
- **扩大回归与静态门**：`make test-server` 9 套 **433/0/6、RC=0**（rpc 25/transport 13/agent 162/daemon 87/diag 7/superset 14/http 95+6skip/loopback 10/sessions 20），check-core PASS 193 能力 missing 0。check-modules PASS（allowlist body fresh edges=3333，K2 新边 agent→opid、opid→protocol/json 族经 regen 登记）；docs-check PASS；GEN ttest_entries 4040→**4045**（K1+1/K2a+2/K2b+2/排队复检+1，testing.md 手工粘 --emit 块，--check RC=0）。CONTRACT turn/run K2 语义+TurnResult deduped 键+InitCaps 翻 true 已同步。
- **临时诊断产物已清**：test_http.lpr front K2b 重复注册、relay-tap dump 断言（还原 `CheckTrue(LAsync,...)`）、TestDiagSchedTail 过程+注册全部移除（重编验证 K2b 仅原位注册、无 diag tail）。
- 收尾扩大验证 `FULL=1 make test`：**环境阻塞，非 K2 回归**。首轮 RC=2 死于第 2 目标 test-session 的 `timeout 600` 包装（Makefile:197，错误 124=超时非断言红）；test_session 隔离复跑 `timeout 1200` 仍 RC=124（load 14.36），256 测仅完成 60、**零断言失败**——单测 `T-11 fold window beyond msg cap` 负载下耗 **1132.75s** 吃尽预算（常态数秒）。test_session 测 `code888.session` 存储模块，K2 改的是 `code888.server.*`，零交集；MC1.3 基线低负载曾 FULL 绿 88 套件 3862/0/6。K2 收口门按 plan = `make test-server` 9 套 **433/0/6 RC=0**（已绿）+ 静态门全绿；FULL 绿待低负载窗复确认（后继，不阻塞 K2 提交）。MC1.4 K2 已提交 **`df4d094a`**（13 文件 +1571/−34）；K3 审批代际、K4 pre-start 修复待做。MC1.3 checkbox 仍未勾（WS reply 保留槽预算待第二次 core 反哺）。

## 2026-11-22 MC1.4 K3 审批代际闭环（generation 分区 + stale 类型化 + 全套件确定性根因硬化）

- **关键修正（推翻 K2 期「FToken 直接复用」预设）**：`TryBeginOperation` 对**每个成功排他操作**递增 FToken——state/get 快路径、session/bind/unbind、turn/cancel 全推高。对裸 FToken 校验审批代际会让 turn 中一次 state 读误判本 turn 后续 decide 全 stale。定案=owner 增 turn-only **FTurnGeneration** 高水位（FOperationMu 守护，`NoteTurnGeneration/TurnGeneration` 入 IServerSessionOwner），**仅 turn 真接受点 Note**（K2 accepted 同锚，两执行路共享；dedup 重放/附着不推高）。K4 取消代际同锚复用。
- **实现**（设计单源 codeServer888 §6e「K3 实现形状」）：approval.pas claim 键扩 (sessionId,key,generation)（纯面+Registry 增代际参；4096 帽/shed/已决不淘汰不变，代际分区条目增长更快已注 CONTRACT）+ `ApprovalStaleData` 单源；agent.pas decide optional `generation`（jnkInt，非整数→-32602 缺参同形；在场失配→-32602+approval-stale **先于 Claim 不录痕**；缺席→盖当前代际 legacy 兼容；nil owner→0）+ state 快照加性 `generation`（快照单源⇒state/get 与 stream 首帧/reset 双端同值）；schema.pas SF('generation','integer',False)+K17CheckParam；sessions.pas FTurnGeneration 两法。既有 S2 wire 逐字节不变（未跑 turn 代际 0）。
- **红→绿→三负控→SHA 恢复**（证据 build/logs/mc14/k3-*）：红 **162/3**（三门各精确首红）→绿 **165/0/0**。NC1 撤分区匹配 **164/1** 仅纯面门红；NC2 撤 Note **163/2** RPC+state 红（纯面绿）；NC3 撤 stale 校验 **164/1** 仅 RPC 红在 `stale data single-source`（迟到 decide 收 superseded 回显而非类型化 stale）。`sha256sum -c` approval `59dbc56d…`/agent `30592736…` 双成功后复绿 165/0/0。
- **全套件确定性根因硬化（本刀最大增量教训，非仅放宽上界）**：
  - **test_agent 池夹具失败路径 UAF**：NC1 首跑 load 20 下 serialized 门 5s WaitAll 超时→Check 抛 EAssertionFailed→finally 直接 Free gates/server 而池 worker 仍在飞→`UnregisterCancelTarget`（gate.pas:1046）触 freed 表 **EAccessViolation RC=217 崩套件**，污染后续门证据。修复=单源 `DrainPoolOrFail`（放屏障+WaitAllTimeout 30s，超时 Halt(1)——与既有 FinishGateCancelPool 同哲学：绝不释放仍被 worker 使用的夹具）入 6 门 finally（serialized/N16/combo/nonblocking-cancel/queued-waiter/cross-server）；完成上界 5s→20s×4。**根因实证**：load 17-18 复跑 serialized 门 4.30s 逼近旧 5s 界。断点门（Pool.Shutdown=无限 join）与 GateCancel 门（已有 FinishGateCancelPool）审计为安全无需改。**教训**：Check 失败路径的 finally 释放共享夹具=UAF；失败也要先排空再释放，排空失败 fail-fast 而非带伤继续。
  - **test_http 诊断被 FPC 实参求值序吞掉**：`CheckTrue(ReadOne, '…'+ReadError)` 恒报**旧值**（空串）——FPC 先求值拼接实参再调 ReadOne（最小 probe 实证：`Check(F,'msg: '+Side)` 打印空 Side，虽然 F 内已置值）。K2 期历史失败日志同型空尾即此因，非「异常没被捕获」。修复=四 WS 门立 `CheckRead` 两段式助手（先调用再拼新值），12 处读断言收敛；终态 kind 断言 8 处补 error code/msg/data；HttpRoundTrip 读异常从 `on E: Exception do ;`（吞）改为可见 `<read-error: …>` 标记。
  - **时间上界延续 K2 策略**（只放宽、屏障/断言不动）：WS 读 5s→15s×6、HttpRoundTrip 10s→30s（load 20+ 实证 MC1.1 turn 请求 39s 超旧界）。硬化后 load ~20 下 test_http **95/0/6** + make test-server **436/0/6** 连绿。
  - **诚实注**：k3-http2 一轮（load 21）same-conn 门曾红在 `original terminal is result`（orig 终态 error，旧诊断吞细节未捕获 error 体）；硬化后两轮全套件未复现。诊断已就位，复现即有详情——**不声称该单次瞬态已根因定案**。
- **扩大回归与静态门**：`make test-server` 9 套 **436/0/6 RC=0**（agent 162→165，余套不变：rpc 25/transport 13/daemon 87/diag 7/superset 14/http 95+6skip/loopback 10/sessions 20）；check-core 193/0；check-modules PASS（edges=3333 **无新 src 边**——sessions 接口扩参不增 uses，allowlist 无需 regen）；GEN 4045→**4048**（testing.md 粘 --emit 块，--check RC=0）；docs-check PASS。schema 冻结门不动（方法集 31+K17CheckParam additive，K1 先例）；事件 kinds 7 不变。
- **文档同步**：CONTRACT S2 后新增「审批代际 K3」条（分区/stale/缺席盖章/快照 generation/帽增长注记/交互面现状）；codeServer888 §6e K3 闭环+硬化两条 evidence bullet+FToken 复用句修正；ROADMAP §0 当前轮/下一刀（K4）；testing.md GEN。

## 2026-11-22 MC1.4 K4 pre-start 取消代际修复闭环（gate CancelSeq + 起跑后复验）

- **机制定案（设计单源 codeServer888 §6e Block A；三窗精确）**：cancel RPC `HandleTurnCancel` 恒调 `EntryRuntime.RequestCancel`（agent.pas:2750）置 token+FState 并 `MarkCancelled`（:2740），但 pre-start 窗（W0 取票后/TryBegin 前含 dedup IO、W1 TryBegin 后/登记前、W2 登记后/NewTurnCancel 前）被 **`ClearCancelled`（:4233）抹旗标 + `DoPrepare.NewTurnCancel`（turn.pas:1899→state.pas:239 重建 token、:242 复位记录位）+ `SetStateByEnum(1)`（:1900）覆盖 FState** 双重覆盖丢失⇒turn 正常完成。W0 内 `BroadcastCancel` 亦空转（RegisterCancelTarget 未跑）。
- **seq 域=gate TItem（FLock 域），非 owner**：`TItem.CancelSeq: Int64`；`MarkCancelled` 单 choke point `Inc`（两调用方 cancel RPC/queued-cancel-skip 均 bump 无害，skip 路无 turn 复验、后继 baseline 吸收历史 bump）；`ClearCancelled` 只抹旗标**不清 seq**；新公开读 `CancelSeq(AId)`（FLock+FindIndexLocked，缺席=0 **不建条目**）。待决 a=不扩 owner 应用路（µs 后继 latch 竞态记既有暴露；K4 零 sessions/runtime/turn 改动）。
- **主形（baseline+起跑后复验）**：`HandleTurnRun` 取票（`AcquireTicket`/`GateHeld`）后**立即捕获** `CancelBaseline := FGates.CancelSeq(SessId)`（先于 `TryDedup` 磁盘 IO）；`StartTurnMachine` 成功分支 `AsyncHanded:=True`/`RegActive:=False` 后复验 `if (FGates<>nil) and (CancelSeq>CancelBaseline) then Target.RequestCancel`（`Target:=Operation.CancelTarget` 在作用域）→`TSessionOperation.RequestCancel`→owner token 守护（FActive∧FToken=AToken）⇒迟到取消不误伤后继；与广播双应用幂等。**待决 b=async-only**：同步回落 `RunTurnText` 阻塞到终态、pre-start 窗保留既有暴露（诚实文档；生产 daemon 恒异步 `SetAsyncPump`）。
- **推送夹具修正（本轮关键发现，推翻 TBlockProvider 形状）**：`DoStream`（request.pas:572）**直接 QI** `FComp` 的 `ILLMCompletionPush`（无 StartPushCompletion 包装）；命中→`StartPush`→`sfSuspend` 准入线程立即归还→`StartTurnMachine` 返回 True→复验在飞跑。非推送 completion（TBlockProvider/TControlledStreamCompletion）→同步 `PullStream` 阻塞准入线程→复验事后跑⇒**不可判别**（MC1.3 WS 门绿仅因控制 RPC 在独立线程）。故夹具=**内联 test_agent.lpr 推送型屏障 provider**：completion 实现 ILLMCompletionPush，`StartPush` **自 submit 本地读-推 proc**（仿 TFakeCompletion.StartPush/TFakePumpProc fake.pas:154-200；**勿委托 StartPushCompletion**——native-first QI adaptercommon.pas:1033 对自身 QI 必递归），`NextDelta` 首 delta 后扣 120s 无限屏障（仿 TControlledStreamProbe Entered/Release/Exited；每 turn 新实例，一次性）。门缝 `SetTurnAdmitProbe(AProc: TGateCancelProc; AData: Pointer)`（agent.pas 字段 FTurnAdmitProc/Data，GateHeld 后调用，nil 零开销）+ K4 专用 job（DoneEv:IEvent 见证 RunTurnAsync 返回含复验；不触碰 TTurnJob）。
- **红→绿→三负控→SHA 恢复**（证据 build/logs/mc14/k4-*）：红 **167/1**（L1 精确红 `state during hold is Cancelled: expected "Cancelled", actual "Inferring"`；L2/L3 绿=设计矩阵 NC1 等价面）→绿 **168/0/0**（锚①扣住期 live state Cancelled + 锚② Hub 增量 Cancelled session_state 恰一次；排除 turn-cancelled/终态 FState——均不可判别）。NC1 撤复验 **167/1 仅 L1 红**；NC2 撤 `Inc(CancelSeq)` **167/1 仅 L1 红**（seq 恒 0 复验不触发）；NC3 baseline≡0 **166/2**（L1 绿；L2/L3 红在 `turn2 not cancelled`——误复验按 stale seq 取消 turn2，无限屏障保证必然应用、drain 后断言无竞态）。SHA256 恢复复绿 168/0/0。
- **诚实注（sha 基线竞态，已修复流程）**：`k4-src.sha256` 首版与 NC1 编辑同消息并行取证，agent.pas 基线（`ed3db5f4…`）实际捕获到 NC1 突变态（gate/test 未变故匹配；`sha256sum -c` 半红暴露）。按 `git diff` 核对恢复内容恰为预期 K4 增量（无 NC 残留）后复绿 168/0/0 并重建基线（`118da9e1…`）。**教训：SHA256 基线必须独立消息取证，禁止与写操作并行。**
- **扩大回归与静态门**：`make test-server` 9 套 **439/0/6 RC=0**（agent 165→168，余套不变：rpc 25/transport 13/daemon 87/diag 7/superset 14/http 95+6skip/loopback 10/sessions 20）；check-core 193/0；check-modules PASS（edges=3333 **无新 src 边**）；GEN 4048→**4051**（testing.md 粘 --emit 块）；docs-check PASS。zero schema 变化（方法集/事件 kinds 7 不动）；wire 零变化。
- **文档同步**：CONTRACT 新增「取消代际 K4」条；codeServer888 §6e K4 闭环 evidence bullet + MC1.4 勾选；ROADMAP §0 当前轮/下一刀；testing.md GEN。
- **提交**：`6f824d64`（9 文件：gate.pas/agent.pas/test_agent.lpr + §6e/CONTRACT/ROADMAP/testing/findings/progress）；docs pin 为 `64079797`。

## 2026-11-22 MC1.3 收口：WS reply 保留槽预算第二次 core 反哺（PR #34）

- **问题**：core WS 帧会话 worker-push 队列只有字节上限（64KiB）+ 溢出断开，无 reply 保留槽；通知洪泛可挤掉终态回包（MC1.3 预算边界项）。不扩大容量、不另建队列。
- **core 实现**（[PR #34](https://github.com/dtamade/nextPas/pull/34)，merge `0569429ddd`）：`TNetWsFrameSessionOptions.ReplyReserveBytes`（默认 0=行为逐字不变）+ `WithReplyReserveBytes`；纯函数 `NetWsEnqueueDecision(AUsed,AAdd,ALimit,AReserve,AProtected)` 单一配额判定（reserve>0：通知≤limit−reserve，越界丢弃+`NotificationDropCount` 不杀连接；保护帧 reply/pong/close 可用满 limit，仍溢出=既有 fail-close；reserve≥limit 钳 0；reserve=0 逐字 legacy）；`IWebSocketFrameSession.SendTextReply/SendTextReplyFromWorker/NotificationDropCount`、`IWebSocketFrameWorkerPush.SubmitSendTextReply`、`fpSendTextReply` kind（同一 completion 通道）。
- **应用接线**：`TJsonRpcSinkFn = procedure(const APayload: string; AReply: Boolean; const AUserData: Pointer)`（原签名丢 reply 标志，是本次第二个真缺陷）；`EmitRpcText` 透传 AReply；`WsDaemonSinkFn` reply→`SendTextReplyFromWorker` else `SendTextFromWorker`；http WS 升级 `WithReplyReserveBytes(NET_WS_REPLY_RESERVE_BYTES=16KiB)`；TWsAgentSink 解码错误/方法不存在、WsRpcDaemonDispatch 异常/同步响应全部 `SendTextReply`。
- **门测与负控**：core `test_net_server_ws_upgrade` **14/0/0**——12 断言配额边界、确定性保留槽（reserve=limit⇒50 通知全弃、reply 唯一送达帧、drops=50、无溢出）、24MiB 慢消费者洪泛（reply 送达+drops>0+overflow=0）、无保留槽 fail-close（同一洪泛 overflow=1、reply 丢失）。**结构负控 reply-as-notification 精确红在「reply is the only delivered frame」13/1，回退后 14/0**。全家族：net.server **104/0/0**（65+15+10+14）、http **102/0/0**（9+48+45）。
- **应用证据**：test_agent **169/0/0**（+1 门 `third-tier sink carries reply flag`）；test_http **95/0/6**；`make test-server` 9 套 **440/0/6 RC=0**；check-core **193/0**（消费检出 `0569429ddd`，src dirty 0）；check-modules edges=3333；GEN 4051→**4052**；docs-check PASS。
- **运维注**：原 `code888-core-main` 检出 worktree 元数据丢失（`.git/worktrees/code888-core-main-20261121` 不存在）→ `git worktree add .worktrees/code888-core-main 0569429ddd` 重建（旧目录移存 `.broken-20261122`，未删）。服务重启后 shell PATH 丢 fpc：`export PATH=/opt/fpcupdeluxe/fpc/bin/x86_64-linux:/opt/fpcupdeluxe/fpc/bin:$PATH`。
- **提交**：应用消费 `b9643a4f`（4 src/test + 4 docs）。

## 2026-11-22 MC1.5 运行负控与扩大验证（四组负控各自精确红）

- **方法**：§6e MC1.5 四组运行负控只在**隔离 worktree** `nextPas`-app `../mc15-neg-20261122`（分支 `task/mc15-neg-20261122`，基 `cfe3cfde`）逐个「临时改→重编→跑目标套件→记录精确红面→恢复→核 diff 双空→重编复绿」；主工作树与他人文件未触碰。
- **① 退回每请求 owner**：daemon 两处 `TAgentServer.Create` 的 `ASessions` 实参改 nil（TCP + reactor 装配）→ test_daemon **85/2**，精确红 `turn survives origin disconnect (MC1.3)` + `cancel after origin disconnect (MC1.3)`；其余 85 绿。恢复后 87/0。
- **② 撤异步移交**：`Ctx^.Server.SetAsyncPump(GAsyncPump, GPool)` → `SetAsyncPump(nil, nil)`（控制与长 turn 同线程排队）→ **84/3**，精确红 `turn not starve dispatch (C6 TC-MS-009)` + `turn threads bounded by pool (C9)` + `abandoned pools reaped bounded (SHUT)`。恢复后 87/0。
- **③ 连接关闭取消在飞任务**：reactor detach 调 `Ctx^.Server.CancelAllOwnedForTest`（临时方法：`FSessions.SnapshotOwners` 在飞 owner `GetPayload.Runtime.RequestCancel`）→ **85/2**，同两断线门红在 `B sees original runtime still inferring after A disconnected`（实际值 `Cancelled`——断线即取消的等价暴露面）。恢复后 87/0。
- **④ 撤操作去重**：`if TryDedupOperation(...) then Exit;` → 只调用不短路（保留 operationId 解析，仅忽略命中）→ test_agent **167/2**，精确红 `turn/run operationId dedup (MC1.4 K2a)` + `turn/run operationId replay across reload (MC1.4 K2a)`。恢复后 169/0。
- **恢复证据**：每次恢复后 `git status --porcelain` 与 `git diff --stat` 均空（逐字节零残留），重编后 test_agent **169/0/0**、test_daemon **87/0/0**；隔离树 `make test-server` 9 套 **440/0/6 RC=0**（扩大验证）。证据 `mc15-neg-20261122/build/logs/mc15-nc{a,b,c,d}.log` + `mc15-test-server.log`。
- **结论**：四组运行负控各自命中对应判据门（无跨门连带、无崩溃污染），恢复逐字节干净——MC1.5 闭环，MC1 系列（MC1.0/1.1/1.2/1.3/1.4/1.5）契约闭环。
- FULL=1 make test 全绿仍待低负载窗（test-session T-11 环境饥饿定案沿用，与 K3 零交集）。MC1.3 checkbox 仍未勾（WS reply 保留槽预算待第二次 core 反哺）。MC1.4 checkbox 未勾（K4 pre-start 取消待做）。**K3 已提交 `e453a3b2`**（12 文件 +541/−79，含门硬化与文档；提交后工作树干净）。

## 2026-11-22 MC2 同步恢复闭环（分页 cursor / 快照全文 / hub epoch / 发布屏障）

- **缺陷 1 分页 cursor 越页**：`TEventHub.Since` 原来在循环后保持 `Result := R^.Seq`（高水位）；一页被 `LMax` 截断时客户端拿到的 cursor 已跳到尾，后续页整段跳过。修复=cursor 落「本页最后一条」`AAfter + N`，`N=0` 保持高水位（心跳语义不变）。红 169/1（`page cursor advances by page size: expected 17`）→绿；130 条/每页 16 逐页断言 seq/identity 与 9 页。
- **缺陷 2 `>64KiB` payload 环内清空**：内存帽 `kEventHubMaxPayloadBytes=65536` 保持不变（超限只留 kind，防 256 环放大）；但 reset/首帧快照必须能补取全文——新增 `messageList:[{id,role,text}]`（按 part 顺序拼接 `pkText`），旧 `messages` 计数保留兼容。红门同时断言环内大 payload 为空与快照全文等于原 71KiB 文本。
- **缺陷 3 reset 快照缺正文/审批详情**：`BuildStateSnapshotJson` 原只有 `messages:<Int>` 计数。加性新增：`approvals:[{key,generation,owner,approved}]`（`TApprovalRegistry.ClaimsForSession` 会话切片）与 `pendingApprovals:[{id,key,tool,seq,decided,approved}]`（`TBreakpointTable.HitsForSession` 在飞断点命中，含已决未取走）。两表各加纯函数（`ApprovalClaimsOf`/`BreakpointHitsOf`）+ 锁包装，按 session 隔离。
- **缺陷 4 daemon 重启同值 cursor**：新 hub seq 从 1 起，旧 cursor 恰等于新 seq 时 `Since` 返回「已追平」→客户端误判心跳，永久丢 `session_start`。修复=`TEventHub.Epoch`（UUID v7 实例代际，创建即定）；`event/stream` 回复恒带 `epoch`，请求 optional `epoch` 回送——旧 epoch 先于 cursor 判别，必 `reset=true`+快照；空 epoch（旧客户端）逐字保持既有语义。`TUdsStreamClient`/TUI 驱动记住首帧 epoch、重连回送，换会话/链路清空。
- **缺陷 5 快照/发布竞态**：`HandleEventStream` 原 cursor 先取、快照后建；窗内 Publish 的事件同时进快照与下一帧回放（重复应用）。修复=`CaptureSnapshotWithCursor` seqlock：建快照前后 `CursorOf` 相等才接受（`snapshotExact=true`），期间有 Publish 则重试（最多 16 次，快照与 cursor 同步前移）；极端持续发布退回 C0 并标 `snapshotExact=false`（宁重不丢，客户端按 seq/身份幂等应用）。回复增 `snapshotExact`；测试缝 `SetSnapshotProbe`（nil 零开销）把 Publish 确定性卡在快照建后、cursor 复验前。
- **门测与证据**（`build/logs/mc2/`）：缺陷 2/3 红 172/2（`messageList array present`/`approvals array present`）→绿 **175/0/0**；`>256` 溢出 reset 重建、重启同值 cursor、发布屏障 before/during/after 各一门；`test-server` 9 套 **446/0/6 RC=0**（agent 169→175）、`test_loop` **151/0/0**、check-core **194/0**（新增 id.uuid 消费）、check-modules PASS（edges=3334）、GEN 4052→**4058**、docs-check PASS、check-duplication PASS。
- **负控（隔离 `mc2-neg-20261122`，恢复逐字节一致后 175/0/0 + 151/0/0）**：NC1 撤分页→仅分页门 174/1；NC2 撤正文列表→三条内容门 172/3（快照/溢出/重启，均依赖 `messageList`）；NC3 撤审批两表→仅审批门 174/1；NC4 撤 epoch 判别→仅重启门 174/1（`stale epoch resets at same-value cursor`）；NC5 撤 seqlock→仅屏障门 174/1（`barrier cursor advanced to publish tail: expected 10`）；NC6 撤客户端 epoch 回送→test_loop 150/1（`stream reconnect carries hub epoch`）；NC7 正文置空→三条内容门 172/3（各红在全文断言，证非存在性假绿）。
- **诚实边界**：客户端（TUI）目前只把快照投影到 queue/stale，`messageList`/审批字段是为 MC3/MC4 读面预留；本轮只证协议与 server 重建完整，不声称 UI 已按正文重绘。`FULL=1 make test` 全绿仍待低负载窗（test-session T-11 环境饥饿），托管 CI 计费阻断。
- **提交**：`5fdfe50e`（15 文件 +959/−21；提交后工作树干净）。

## 2026-11-22 MC2b 取消部分输出（R-B82 方案 A，三切片）

- **策略修订（关键）**：§132 原策略 2「默认把带取消标记的部分回答从下一轮模型输入过滤」经五仓源码核对推翻——codex/opencode/grok-build/deepseek-harness/t3code **全部保留**部分文本进下一轮上下文（codex 另补 `<turn_aborted>`；deepseek 测试断言 "the model sees what the user saw"），无一家过滤。用户 2026-11-22 裁决：跟五仓共识保留，撤销过滤。本仓选择 safe-prefix（deepseek `interruptedBlocks` 规则）：只保留 text/thinking，工具调用一律不入消息——因此**不需要**悬空工具合成结果，也没有 incomplete tool args 可执行风险。
- **protocol `3cfa30cb`**：`TMessage.Cancelled` 加性（true 才写键，正常 wire 逐字节不变；旧 payload=False；非 bool 拒载）；`FoldStreamDeltasPartial` 按流顺序保留 text/thinking、空白/空前缀 False（不补造空回答）、`Cancelled=True`/`mpCommentary`。红=编译期 6 处未知标识（门先写），绿 91/0/0。
- **runtime `20f516e1`**：取消收尾统一 `TryFoldPartialOnCancel`（`FResult` 仍 False，compact/subagent 契约不变）；turn 机器 `TakeResult=False+CancelPending` 时 `RecordCancelledPartial`；`session.core.CloneMessage` 补拷 `Cancelled`（关键根因：AppendMessage 克隆丢新字段，导致下一轮 provider 看不到标记）。空文本取消不落空回答，`session_state{Cancelled,user_cancel}` 仍是持久终态。红=`cancelled partial message recorded`；首绿后还抓到 `next request sees cancelled flag` 红（CloneMessage），修后 24/0/0。NC1 撤折叠、NC2 撤落消息各自精确红，逐字节恢复复绿。
- **tui `ac3e45ee`**：树标记由 assistant.Cancelled 消息归属其根（`TurnCancelled`），跨下一轮/重启仍在；旧 State='Cancelled' 保留 legacy 回退。红=`message marker survives next turn`（旧实现只读瞬态 State）；绿 271/0/0。NC 撤消息标记精确红。
- **验证**：`test_protocol` 91/0/0、`test_runtime` 24/0/0、`test_tui_session` 271/0/0；GEN 4058→**4063**。审计/回放：文本与标记同 payload 落 events.jsonl，导出/历史原样保留。
- **诚实边界**：真 tmux 流中 Ctrl+C 未在本轮重跑（R-B81 同路径已有真机证据）；FULL 全量绿仍待低负载窗；托管 CI 计费阻断。

## 2026-11-23 MC3 活动视图第一切片（runtime 观察者）

- **目标契约**：server CONTRACT §9.44（持久事实与活动视图分工、身份/版本、有界、迟到终态、慢端隔离）；runtime 只先落“引擎持有当前生成内容”的纯状态与观察者。
- **纯单元 `code888.runtime.activity`**：`TActivityState`（TurnId/Attempt/Seq/State/Blocks/Closed/Cancelled/Truncated）；块身份 `a<attempt>b<n>`/`a<attempt>t<n>`（同 attempt 稳定，不与持久 message/block 混淆）；事件 `aekBegin/aekAttempt/aekBlockBegin/aekBlockAppend/aekBlockEnd/aekEnd`；有界 64KiB/块 + 256KiB/轮 + 128 块，超限 `UTF8SafeTruncate` 且显式 Truncated；终态后 delta 一律拒绝（零事件、Seq 不涨）。
- **runtime 接线**：`TOpsShared` 持活动状态+锁，`TRequestOpsPart.Observe` **无 raw observer 也维护**；`TRuntime.ActivitySnapshot` 深拷贝、`SetActivityObserver` 锁外派发且观察者异常吞掉（不得回卷事实/打断 turn）；`DoPrepare` 开始、`RequestMachine.DoBuild` 经可选 `IActivityHost` QI 标 attempt（测试替身零改）、`TTurnMachine.StopNow` 单点终态（含异常路径）；`BindSession` 清空防跨会话残留。
- **门测**：`test_activity` **5/0/0**（块/版本、attempt 重置、迟到 delta、UTF-8 上限安全、快照独立）；`test_runtime` 24→**25/0/0**（推送流中途快照立即见 `half answer`+open，终态 Closed/Idle，observer begin/end 各一次；R-B82 取消路径也断言活动 Cancelled）；`test-server` 9 套 **446/0/6 RC=0**；`test_phase1` **243/0/0**（隔离 HOME；4 个 CLI 失败是用户 `~/.config` 的 openai 配置污染，非代码）。
- **NC（隔离 `mc3-neg-20261123`）**：NC1 撤 `ActivityApplyObserved` → 两活动门 **23/2**，均红在 `one live block: expected 1 actual 0`；NC2 撤 `ActivityEndObserved` → 两终态门 **23/2**（`activity closed at terminal`/`terminal activity closed`）；恢复后 **25/0/0**，`git status` 空。证据 `build/logs/mc3/`。
- **诚实边界**：server 活动投影/订阅/出站、订阅 ACK、慢端独立 inbox、delta 合批与性能预算未做；本切片不声称端到端活动推送完成。

## 2026-11-23 MC3 第二切片（server 活动投影拉取面）

- **方法**（append-only）：`code888/activity/get{sessionId!}` → ActivitySnapshot；`code888/activity/stream{sessionId!,cursor?,max?}` → `{cursor,reset,ack,heartbeat,snapshot?,events:[]}`。schema 33→35 方法，方法集/顺序冻结门与 `kServerMethodCount` 同步。
- **语义**：快照取自 owner runtime `ActivitySnapshot`（锁内深拷贝，与 live Seq 同源）；`cursor<=0` ack+首帧快照；`cursor==Seq` 心跳；落后/超前 reset+完整快照替换。生成中即可取当前内容，不等整轮完成；无增量环，故不声称 delta 订阅完成。
- **实现**：`code888.server.activity` 纯编解码/params（max 钳 1..256）；agent `ActivityJsonOf` + 两 handler + 会话作用域白名单/分发。
- **门测**：`test_agent` 175→**176/0/0**（推送流中途 `activity/get` 见 `k4-push-reply`；stream ack+快照；同 cursor 心跳；完成后旧 cursor 回 reset+closed/Idle）；`make test-server` 9 套 **447/0/6 RC=0**；check-modules PASS（edges=3353）；GEN 4070。
- **诚实边界**：推送订阅/活动事件环、订阅 ACK 后唯一判别事件、每订阅独立有界 inbox、delta 合批、慢端隔离与预算门未做——MC3 未完成。

## 2026-11-23 MC3 第三切片（每连接活动 inbox / 多订阅者 / 慢端隔离）

- **多订阅者**：`runtime.activity` 增 `IActivitySink`；`TOpsShared` 由单观察者扩为 `AddActivitySink/RemoveActivitySink`（数组+id，接口引用持有；`SetActivityObserver` 保留兼容）。派发锁外逐订阅者调用，异常吞掉，互不影响。
- **每连接有界 inbox**：`code888.server.activity.TActivityInbox`（`IActivitySink`）256 事件/64KiB；`OnActivity` 只锁内追加不阻塞；溢出丢最老并置 `Dropped`，`Drain` 返回 `Reset=True` 让客户端取快照重锚。`ResetTo(Seq)` 订阅首帧以快照 Seq 为基线。
- **stream 接线**：首帧（cursor<=0）订阅+ack+快照+基线；后续从本连接 inbox 增量交付（`events[]`）并前移 cursor；同尾心跳；缺口/溢出/超前 reset+完整快照。`TAgentServer.Destroy` 先退订（payload 接口保生命周期），修双重释放（inbox 由接口引用管理）。
- **门测**：`test_agent` 176→**177/0/0**（活动投影门改为增量+心跳+超前 reset；新增 inbox backpressure 纯门：正常游标 2 条连续性 + 300 条溢出 reset 零部分 delta）；`test_runtime` **25/0/0**；GEN 4070→**4071**。
- **未做**：服务端主动推送帧/订阅后唯一判别通知、delta 合批、预算校准；不得据本切片声称 MC3 完成。

## 2026-11-23 MC3 第四切片（主动推送帧，ack 后启用）

- **形状**：`activity/stream` 首帧返回 `ack=true` + `subscriptionId` + 快照；`TActivityInbox.EnablePush` 在响应构造返回后调用，保证「ACK 后才发布」。每个 runtime 活动事件批经 `PushActivity` 发 `code888/activity` JSON-RPC 通知（`{sessionId,subscriptionId,events:[...]}`，事件含 seq/turnId/attempt/kind/blockId/blockKind/text/toolName/toolInput/state/cancelled/truncated）。
- **慢端**：推送用既有 `IConnSink.TryEnqueue`（有界、满即丢并记统计）；inbox 仍保留事件，客户端按 cursor 拉取可补；溢出 inbox 置 reset。推送不阻塞 runtime（`OnActivity` 只锁内入队，回调锁外；sink 满快速返回）。
- **门测**：`activity server projection` 增加 ack subscriptionId 与推送帧断言（`method":"code888/activity"`、`kind":"end"`）；`test_agent` **177/0/0**、`test-server` 9 套 **448/0/6 RC=0**、GEN 4071。
- **未做**：delta 合批（每批一帧）、订阅后唯一判别通知的独立门、预算校准；MC3 仍未完成。

## 2026-11-23 MC3 预算校准第一段（纯 activity 基线 + inbox O(n²) 修复）

- **基准**：新增 `benchmarks/activity/bench_activity.lpr`（无 daemon/连接，确定性）：
  `activity.State.apply-text` / `apply-100k` / `Inbox.10k` / `Snapshot.copy`；Makefile `bench-activity-bin`/`bench-activity`。
- **首个真实缺陷**：`TActivityInbox.OnActivity` 逐条 `SetLength(FEvents,N+1)` + 溢出每次前移整数组 = O(n²)；10k 事件批实测 **3.225 s/op**。改为一次扩容 + 顺序写 + 一次 `Copy` 裁剪 → **3.25 ms/op（约 1000×）**。
- **本机基线（load≈5.7，44 核，BENCH_MIN_MS=100/10 样本；不冻结门限）**：
  `apply-text` median 2.58ms/2000（≈1.29µs/delta）、`apply-100k` 184.2ms、`Inbox.10k` 3.25ms、`Snapshot.copy` 226.8µs/128 块。
- **边界**：连接面 1/2/8/32（idle CPU/唤醒、控制 p95、增量可见延迟、队列字节峰值、线程数、10 万 delta 堆、下一帧）未做；门限未冻结，不声称预算达标。


## 2026-12-11 R15 ACP 空闲关闭

- `acp.protocol` 提交 prompt 即登记 session 身份；host 返回后解除该占用，响应写入结束后才解除整个 job。两个生命周期分别保护 close 准入与 EOF server 存活。
- `acp.host.CloseSession` 在 session-map 锁内移除堆对象，锁外解除 observer 并销毁；单读循环及单 worker 是当前准入前提。关闭不写磁盘，load/resume 可重新装载。
- 证据 `docs/plans/verify/iacp-close.log`：旧实现新增单元门 10/2/0 → 12/0/0；真实 CLI 七场景通过，覆盖活动/排队 busy、其他空闲 session、重复 close、历史字节不变与两种恢复。构建依赖只读 core `a038c292ab`，不声称最新 core 或远程 CI 已验。
- 下一债务 I01a-e：`cli.acpops` 在 EOF 排空返回 false 后仍 `Srv.Free`，worker 可能继续使用 server；先完成安全 join 再回 I01a-d。
- I01a-d 的设计结论：工具执行结果保存有界 old/new 事实，ACP 消费同一来源；授权通过前不捕获文件内容，同文件多次写入分别归属各 call。引用与完整边界在 remediation 卡。


## 2026-12-11 R16 ACP EOF 所有者生命周期

- `TAcpServer.Drain` 是 EOF 收口单源：2 秒自然完成→停止 prompt/permission 准入→活动取消→排队 cancelled→10 秒诊断→实际 job/响应写入 join。`cli.acpops` 显式 `Pool.Shutdown` 后才 `Srv.Free`。
- 旧 CLI 在真实 EOF 活动权限+排队场景产生 queued session 更新；同一路径修后八场景全过。生产 Drain 的短诊断窗口+慢 host/输出屏障单元覆盖旧超时越界；撤 join 精确 12/2/0，恢复 14/0/0。证据 `docs/plans/verify/iacp-eof.log`。
- 锁顺序：JobsMu 串行停止状态与权限注册/发布，PendingMu 只护权限结果；取消/host 执行位于 JobsMu 外，阻塞任务完成前所有者持续存活。EndJob 事件后复取 JobsMu，保证最终锁释放已结束。
- 安全边界：本层不提供硬退出时限；不可协作 IO 由监督者杀进程。core 与公用线程池实现未改，继续只读 a038c292ab 验证。
- 下一刀 I01a-d：protocol 先完成 additive 有界文件变更类型/codec/旧消息兼容门，再串行 tools→ACP。权限通过后的执行点捕获 old/new，避免跨调用归因和未授权读取。


## 2026-12-11 R17 protocol 文件变更事实

- 选 owned JSON 快照保存 FileChanges，规避 session.CloneMessage 对 record 内可变数组的共享风险。typed 数组仅限临时编解码；普通消息副本由 string COW 隔离，RecordMessage→LoadSession 实测保留。
- 单源 `protocol.filechanges`：64 files、4096B path、64KiB/侧、256KiB 总 decoded text/path、2MiB wire；unknown 侧文本空、create/delete 缺席侧已知为空，坏类型/NUL/UTF-8/超帽拒绝。Part view 在 owned 字符串复制前验证 wire 长度。
- Part/独立结果统一 EmitToolResultFields，缺快照零键（旧字节不变）；构造/清理清空字段，模型 wire 仅用原结果正文。OpenAI/Anthropic mock 真实请求都排除 private before/after 标记。
- 证据 `docs/plans/verify/ifilefacts-protocol.log`：protocol97、session定向1、provider252、runtime25、tools405、ACP14，全0失败；移除旧像编码95/2精确红→恢复97/0；实际CLI八场景6+2通过。首次60秒整组超时rc124，按原脚本120秒场景预算只补未完两项；未把中止记成整组成功。
- 复用审视：agent 文件变更 schema 属 protocol，JSON/UTF-8/异常均复用 core；无底层能力副本或 core 改动。allowlist与core-required-symbols已登记。
- 下一债务 I01a-d2：ToolWriteFile 用 WriteFileText 后仅回 written bytes，ToolApplyPatch 只回 applied，尚未产事实。先真实连续覆盖失败门，沿已授权执行点捕获；runtime.RunOneToolCall 与 ACP 映射继续在后续模块验证透传与显示。完整卡见 remediation。

- 模块守卫同步：新增纯叶 filechanges→types，validate/codec 可依赖该叶，fold/facade原直连不变；49边生产谓词矩阵已接 test-protocol，未知protocol叶依赖code888也拒绝。最终 check-modules 380 units/3728 edges PASS。


## 2026-12-11 R18 tools 执行文件事实

- `tools.filechanges` 复用 core 的 Lstat/Open/ReadAllLimited/BytesToString/UTF8ValidString，所有预算/schema 来自 protocol.filechanges；fs/patch 共享收集/发布，无 JSON/IO/编码通用副本，无 core 源码变更。
- WriteFile 在已授权路径内捕获原像，写后填实际文本；ApplyPatch 每次已完成操作单独记录，后项失败仍返回已完成事实。不可读/二进制/坏UTF8/超帽整侧 unknown，无空白伪完整 diff；dry-run/零应用失败无字段。
- 失败优先额外发现并修复：patch 的 OrigEOL 在新建分支继承上一文件；core.ReadFileText 会剥UTF8 BOM/解码UTF16，呈现前像必须单独走原字节受限读取。BOM原像保持，UTF16侧显式unknown。
- 证据 `docs/plans/verify/ifilefacts-tools.log`：tools416+k8 7+真实runtime拒绝1=424/0/0；旧像中和负控6/5/0，恢复全绿；core233/缺0、381 units/3738 edges、GEN4310、docs检查通过。仅本地增量验收，无新CI/编辑器UI证据。
- 派生：I01a-d3 `runtime.turn.RunOneToolCall` 错误重建抹掉 partial FileChanges；I01a-d4 `tools.flock.PatchFirst`/runtime.filelane 仅首目标锁，需全目标排序取锁/取消清理与跨会话屏障门。先d3再d4，随后ACP投影；完整卡在remediation。


## 2026-12-11 R19 runtime 执行结果归一化

- `runtime.turn` 两份执行后重建错误收敛为私有 NormalizeInvokedToolResult；Boolean/Ok/error fallback、call id、阶段正文语义保持，先保存owned FileChanges再构造错误并回填。成功路径只设id，截断与Part/Event/恢复自然透传。
- 八个RunTurnText真路用生产ApplyPatch/WriteFile；仅测试适配器改变Boolean/错误文本/长正文，快照来自实际变更。部分成功后失败、履约True失败、False空错三路先红4/3；成功/连续写/dry-run/拒绝/截断均验证，释放后改磁盘再LoadSession仍保留原快照。
- 证据 `docs/plans/verify/ifilefacts-runtime.log`：丢快照负控5/3/0；逐字节恢复后phase1 252/runtime25/parallel8/ACP14=299/0/0；文档/模块守卫通过，GEN4318，381 units/3738 edges。无core更改/新CI/全项目门/新Zed证据。
- 复用审视：runtime只保存已有owned值，零新JSON/IO/编码或公开API；五仓决策单源runtime CONTRACT §6，采用codex错误仍传committed_delta与四仓结果显示分层。
- 下一刀I01a-d4补强根因：现PatchFirstPath跳过devnull，纯删除无锁；后续目标无锁；锁表只做词法normalize、lane未消费LogicalRoot，相对/绝对及跨根身份未统一。完整卡已补tools→runtime串行分层、全目标排序/去重/取消清槽与双会话屏障完成标准；ACP投影依赖该卡。


## 2026-12-11 R20 指定全量门结果

- de06cb37干净树按默认core29afb32fbe执行`FULL=1 make test && FULL=1 make check`；test rc2，58个可见摘要2689/1/0，唯一async turn的idle断言失败，后续目标未执行。session内建复检PASS不重复计入可见数量，原&&短路。
- 同二进制定向async turn1/0/0、完整test_loop151/0/0；测试/bridge两文件与9de83571哈希相同，磁盘IO压力有只读观测。证据指向WaitIdle固定循环与持久IO时序，失败瞬间worker栈未验证；未据此擅自判定产品无缺陷。
- 独立FULL=1 make check rc0（ACP8场景、usage/bg、CLI docs零漂移/双负控、配置94/34、模块381/3738、duplication等），CLI193/docstruth补验rc0；version/usage双跑一致，dirty=false。证据单源`docs/plans/verify/full-de06cb37.log`，含完整输出哈希与诚实退出状态。
- 五项旧skeptic缺口在29110fa7及后继已有修复；本轮实际ACP隔离/并发新建/跨进程恢复重跑通过，CLI文档与历史CI48581978779/9de83571记录在位。当前提交无新远程CI证明。
- 产品下一刀I01a-d4保持；全量test稳定性为未解决验收限制。当前只增加证据/文档，无通用能力、core反哺或行为迁移。


## 2026-12-11 R21 / V01 完成等待机制闭环

- 真实RunRequest/provider屏障扣住worker，旧WaitIdle仍因5000次1ms轮询耗尽而返回，busy=True；诊断0/1/0。复核core.thread.pool的RunNode→finally FinishNode→pending=0广播与WaitAll同锁谓词，通知已有、测试未消费。原R20精确阻塞栈未知，历史证据不改写。
- `tui.runtimeport.TuiBridgeWaitIdle`复用pool完成等待后锁内检查busy；测试WaitIdle改调该入口再取快照。有限超时不取消，结果与turn成功分开，owner/串行提交由调用方保证，UI继续轮询。原ECore/Exception重复turn-error分支收敛，ECore继承core Exception且原分类器保持，实测tbeTurnCore与最终错误快照。
- 证据 `docs/plans/verify/tui-completion.log`：矩阵3/0/0；旧轮询负控0/1/0，test_loop源码SHA256恢复前后一致3219d383…，恢复后完整bridge154/0/0、CLI构建rc0。静态文档/模块/结构门通过，GEN4321，runtimeport4341L/99M未增长。全量后继另记，无新远程CI/浏览器/Zed UI证明。
- 复用审视：完成同步/计时/互斥全部来自core facade；零新同步状态、类方法或字段，无core改动。五仓取舍单源TUI CONTRACT §141，事件循环说明同步，配置/协议/会话无迁移。
- 产品下一刀仍为I01a-d4：tools纯提取先复用ParseUnifiedPatch（create/update取NewPath、delete取OldPath，匹配ToolApplyPatch实际写目标），再runtime根路径身份/全目标排序取锁/单预算/失败取消归还。现有BuildChangeSet与ToolApplyPatch各有同形目标选择，实施时收敛为一个领域目标函数，避免再写header扫描器。完成形态与双会话屏障门在remediation卡。

- R21后继完整验收：1eb2cdf4默认core29afb，两步均rc0；test110可见套件4168/0/6（GEN4321），check含ACP八场景与CLI docs双负控PASS；session内建复验不重复计入。源码bd37e945…与core前后稳定。启动双跑同字节、dirty=false，CLI193/followup补门rc0，core-record刷新已验证rev/date。证据 `docs/plans/verify/full-1eb2cdf4.log`；R20原失败和栈限制继续保留，无新CI。


## 2026-12-11 R22 tools实际补丁目标单源

- PatchTargetPaths直接复用ParseUnifiedPatch，不再新增header扫描；delete旧路径/create或update新路径与ToolApplyPatch、ChangeSetBuild共用TryPatchTargetPath。成功精确去重保首次顺序，操作数组/事实仍保留重复；错误/32文件/1MiB超帽无部分集合。ChangeSetBuild旧版会给缺+++文件生成空Path已被真实失败门证实，当前False且保现有执行目标错误文面。
- 六门含混合create/update/delete/同目标二次写、旧新header不同仍与实际写盘和FileChanges一致、纯删除、后项错误、预算、CRLF/点段/tab拼写；纯面不自行归一/读文件/授权，后继runtime使用实际根身份。证据 `docs/plans/verify/patch-targets.log`：红0/1→绿6/0，首目标负控3/3、遗漏delete4/2，SHA931ca932…恢复后tools422+k8 7+phase1 252=681/0/0，CLI构建rc0；GEN4327、文档/模块守卫通过，无新uses边/core改动/CI。
- 复用审视：新能力属于工具补丁领域，同一单元内三消费方单源；解析/路径/IO沿已有core facade，无通用算法/锁副本。五仓单源tools CONTRACT §16。runtime.filelane仍PathHeld:string且AcquireBudget仍只用PathExtractPatchFirst，无全目标隔离宣称；下一红门与串行/worker/root/wave/取消释放矩阵已细化至remediation卡，ROADMAP/progress同向。


## 2026-12-11 R23 runtime全目标路径锁

- 双实际RunTurnText→权限→lane→生产ApplyPatch，holder在已过lane的Invoke边界扣住；旧首目标锁对第二目标和纯删除均Waiters=0/竞争Invoke=True，稳定0/2红。完整目标改为共享FileLanePaths，实际执行快照root用于串行与worker；core StringsUnique形成全序唯一词法键，同一锁不会因重复/点段/相对绝对拼写被递归获取。
- lane只记录预分配集合中已成功持有的前缀，获取失败/取消/拒绝hook异常与实际Invoke异常均先放全部路径再还门。8态真实竞争包括相对绝对、不同根同名、逆序、部分获取取消与并行ReadFile；3低层门验证规划同键、超时/异常重试/重复释放/坏patch。补门发现旧PathExtractSingle.Trim裁掉真实文件名前导空格，现消费原始path并统一表键边界。
- 证据 `docs/plans/verify/runtime-path-locks.log`：原0/2→矩阵8/0；旧首目标第二目标/删除、缺root别名三负控各0/1，SHA4ccf0391…恢复后runtime306+phase1 252+ACP14+agent192=764/0/0、真实ACP8场景通过。模块381/3743边、core234缺0、GEN4338，CLI构建/文档门通过。R21完整门仍是1eb2cdf4的历史冻结验证，本轮按直接影响验收，无新CI/core改动/浏览器或Zed证据。
- 复用审视：领域目标取tools.patch单源，通用path/排序去重/互斥/条件等待均core facade；零通用算法/锁副本。词法身份显式不覆盖符号链接/硬链接和外部写入。低层PathHeld→PathsHeld/PathCount与wave.Path→Paths迁移同轮完成，默认CLI/config/session兼容。
- 下一债务I01a-d5来自`acp.host.EmitToolResult`的实际字段缺口：仅ok/text/error→status/rawOutput，未消费已经过codec/执行/事件拥有的file_changes。完整卡含真实逐call连续写失败门、未知/截断/部分失败/删除边界、负控与Zed验收；三进度主源同向。


## 2026-12-11 R24 ACP执行事实投影与实客户端缺口

- acp.toolresult纯叶复用protocol.filechanges严格decoder/预算；host根取实际runtime.ToolLogicalRoot；不读磁盘，部分失败已完成操作与重复顺序保持。无facts字节兼容，未知/超帽/越根明确降级；20/0/0与真实CLI九场景绿，去content负控四红并恢复。
- 首次负控无效根因为uses图把 `code888.action` 字符串当单元，已有闭包刷新失败后make继续SKIP；词法扫描增加字符串/双单引号转义及嵌套注释，6项脚本门含实际ACP闭包/replay依赖。重做负控真实四红，修复后图382单元/3751边。Make失败准入残余列V02，避免以手工清缓存掩盖。
- 实Zed1.32批准写入显示before/after红绿，ApplyPatch纯删除红行，事件/实际磁盘一致。UI停止延迟turn成功落Cancelled，下一prompt无assistant且事件轨无第二user；host入口读到上一轮CancelEvent后返回，I01a-f以生产权限屏障红门起步。完整UI历史恢复仍未验收。证据单源 `docs/plans/verify/acp-file-diffs.log` 与 `docs/plans/verify/zed-acp-diff/`。


## 2026-12-11 R25 回合取消所有权

- 真实WriteFile权限屏障后cancel再prompt，旧host把下一次直接结算cancelled且无第二user，三断言红。取消信号从session移至每个已接收prompt；protocol的jobs锁保护取消、结算与撤销身份，active/queued/idle同源，host借只读signal。runtime新token创建后的Preparing事件再次检查；无delta时只取本次消息避免旧答案fallback。
- 21/0/0及真实CLI十二场景通过；旧原生产host/protocol负控四红并hash恢复，恢复后重新make test-acp/CLI全绿，完整原文/源码状态记录 `docs/plans/verify/acp-cancel.log`。第一次单元AV来自旧idle断言失败后的测试finally先free server，已改join顺序，失败证据保留。
- 真实Zed点击stop后同线程继续显示fake-reply，第二user/Preparing/Idle实际落轨，见 `docs/plans/verify/zed-acp-cancel/`；该成功assistant事件带cancelled=true属于额外观察，尚未定位provider/runtime标志根因，不纳入本轮行为修复宣称。完整UI历史恢复仍未验收。
- 下一债务V02：Make可选include在已有闭包刷新失败时继续用非空旧值，导致旧产物SKIP；词法提取已R24修，失败准入仍待真实Make门驱动处理。五项旧ACP意见现行源码/真实场景/CLI文档与历史CI证据均在，当前开发不重跑全门或新推CI。


## 2026-12-11 R26 / V02 构建失败准入

- 使用完整生产Makefile和真实dep-closure/uses-graph在最小Pascal夹具运行实际make code888；依赖缺失时旧可选include报生成失败后仍调用编译出口，首次/已有/半写失败三门红（1/3/0）。严格include后4/0/0；同生产include退回可选负控1/3/0，Makefile SHA f1d13c94…逐字节恢复。
- 原子生成机制已存在且保持：PID临时片段、成功mv、失败清tmp，旧完整片段供诊断；生成器恢复后新依赖进入实际编译参数。有效片段复用及两进程并发刷新无半读片段。真实FPC构建与恢复后的正式模块门随后记录于 `docs/plans/verify/closure-admission.log`。
- 五仓取舍主源docs/testing.md：codex代码生成Result、opencode顶层await、grok按需Result、deepseek依赖失败阻下游、t3影响图有效缓存。复用GNU Make已具备的严格include与原子生成，无新算法/core改动/缓存删除开关。
- 后继I01a-g来自R25实际Zed事件：完整成功回复携cancelled=true，已定位MakeMessage和FinishAssistantMessage未初始化新增普通Boolean。先半截取消→同变量完整fold失败门再修构造单源，完整卡/ROADMAP/progress同向；该根因仍待失败门确认。


## 2026-12-11 R27 / I01a-g 消息默认值

- 基线d8b0f898；原生产源码四门2/2/0：新构造/成功完整fold复用原本通过，Finish未完成build与Fold早期错误的out输出保留Cancelled=True。三个构造/输出入口收敛Default(TMessage)，部分取消显式True保持。唯一Zed异常逐栈来源未被确定复现，既有事实不自动改写。
- 四门4/0/0；实际异步runtime屏障取消→续答→flush→释放runtime/session→LoadSession，旧半截True/新完整False与消息存在均通过1/0/0。夹具首次WaitAll参数编译错误、后续finally触碰已释放provider导致AV均保留；真实API改WaitAllTimeout、独立Release:IEvent持有至清理后复绿。原生产types/fold负控再现2/2/0，两源hash完全恢复；消费者/真实ACP门收口中。
- 复用/五仓选择单源protocol CONTRACT §13，零core变化。ACP脚本取消续答读取实际events，继承用户HOME，仅保留应用CODE888_HOME隔离。没有新增CLI/config/wire字段。
- 派生I01a-h：host.LoadSession只有加载+SetupRuntime，protocol load/resume共用后直接回{}；旧fresh-load门丢弃响应前更新，仅证明runtime恢复，UI历史尚无投影。完整卡含load回放/resume静默分离、原生产红门、只读/权限/执行边界及真实Zed独立验收；ROADMAP同向。


## 2026-12-11 R28 / I01a-h ACP 历史回放

- 原真实fresh-process load返回成功且历史帧为空（11场景通过/1失败）；根因是host仅绑定runtime、客户端request丢弃前置通知。load与resume现在由内部只读策略参数分开，目标active/queued拒绝，其他会话可继续。
- acp.replay只消费SnapshotOf消息窗，两遍校验/投影，4096updates和4MiB源字段/编码对象双预算；文本与工具映射各自单源，typed结果经protocol codec转既有diff呈现，无文件读取/审批/执行/事件追加。
- 单元26/0/0；禁生产load回放负控25/1/0、真实CLI三断言红，protocol源码SHA9be47728…精确恢复后重建26/0/0及原12场景绿，追加真实超预算load失败门后13场景绿。完整命令与输出见docs/plans/verify/acp-history.log。空历史、失败零帧/未注册runtime、原工具diff、消息id、重复load/events不变/外部编辑不被重做均有断言。
- 边界：session保留消息窗，不承诺完整长历史分页；图片仅提示、系统消息不回放、不透明metadata不透传；无新Zed跨进程UI证明，旧R24/R25实客户端证据保持原范围。无core改动/推送/新CI。
- 下一债务I01a-i来自真实边界失败：MakeTextMessage与TryMakeTextMessage坏role出口仍漏Cancelled，R27没有覆盖便捷入口。ACP夹具用MakeMessage确定输入以隔离模块；后续在protocol唯一构造器收敛，禁止投影修写旧事实。五仓/复用选择单源ACP主契约，完整卡见remediation。


## 2026-12-12 R29 / I01a-i 文本便捷消息默认值

- MakeTextMessage委托MakeMessage；TryMakeTextMessage入口Default(TMessage)，未知role错误字面保持。全角色门同时检查内容、phase、预算、Cancelled与codec省略键。
- 原源码红门与生产负控均1/2/0；恢复types源码SHA256 cee877cd…后三门3/0/0。直接消费者19套693/0/0与真实ACP13场景通过；恢复时从会话记录取回负控/结果，原独立scratch日志已不可用，证据文件明确来源与限制：docs/plans/verify/text-message-defaults.log。
- 无公开签名/配置/wire变化，旧持久记录不改写；复用与五仓取舍单源protocol CONTRACT §13，无core反哺需求。下一步沿相邻工具构造入口取得真实失败证据，尚未宣称存在新缺陷。


## 2026-12-12 R30 / I01a-j 工具调用错误元数据默认值

- 原源码复用带坏参数`InputError`的旧TToolCall后调用MakeToolCall创建合法新调用，真实protocol测试0/1/0，残留文案为`arguments are not valid JSON`。R30负控删除唯一清空赋值后三门2/1/0，新构造门准确失败；恢复types SHA256 `b67af66c…`。
- 最小修复在MakeToolCall显式清空InputError；保留空输入归一`{}`及Id/Name/Status。显式invalid/incomplete/length三类解析错误经Part codec保真；protocol/provider/runtime直接消费者18套669/0/0。
- 五仓默认值/已提交事实的架构取舍沿用protocol CONTRACT §13；无wire/API/config/core变化。完整红/绿/负控和消费者输出见`docs/plans/verify/tool-call-defaults.log`。
- 下一项选择已有明确未验收边界：R28 ACP load协议端验证绿，但真实Zed跨进程UI历史可见性未验证；下一轮先跑客户端验收，不推断应用端或客户端故障。

## 2026-12-12 R31 / 真实 Zed 跨进程 session/load 验收

- 使用 Zed 1.32.0、私有 Xvfb、隔离 user-data 与 stdio tee 录制器，完整退出后同目录重启。实际请求为 `session/load`；ACP 在返回 `{}` 前回放 user/assistant 文本更新，UI 恢复显示，随后 `session/prompt` 在同线程成功。
- 独立 ReadFile 对话的真实新进程 `session/load` 回放 user、`tool_call`、`tool_call_update(completed, rawOutput)` 和 assistant。Zed UI 显示工具行，展开后显示 `README.md` 参数和输出。
- 没有发现历史恢复端缺陷，不改产品代码。证据为 `docs/plans/verify/zed-acp-history-20261212/` 的完整stdio帧与截图；仅覆盖文本和单个ReadFile工具，不据此宣称全部客户端/长历史均验收。
- 下一项：I01a-k ACP `session/delete` 缺失处理器；复用现有 CLI 删除、活跃锁、索引及审计真源，实施前完成五仓对照和ACP owner/确认语义设计。长历史分页独立OPEN。

## 2026-12-12 R32 / I01a-k ACP session/delete

- 原始协议单元门在旧实现 `0/1/0`，真实stdio请求准确返回 `-32601 method not found: session/delete`。实现了 capability、请求路由/错误映射与 host 生命周期接线，session facade 透传确认模式；磁盘删除、租约、索引和审计继续复用已有唯一真源。
- 外部共享租约场景首轮红于 `external lease refusal changed session files`。根因是 clean loaded owner 删除前无条件刷新 meta 时间戳；修成 `FlushAndAck(SessionAwaitAckMode)` 后，固定旧时间戳并对 session 目录全文件快照逐字节断言。拒绝时 owner 卸载但历史保留，释放外部租约后可重新删除。
- 真实stdio覆盖 active/queued、通知/null id、加载/未加载、workspace 重名/owner消歧、未知/重复、外部租约、存储失败重试、索引/audit、删除后恢复/提示失败及旁会话。存储失败夹具在删除开始前拒绝写入，目录字节未变且权限修复后重试成功；既有递归删除若中途 I/O 失败不保证事务回滚。最终 `make check-acp`：test_acp 28/0/0，stdio 17/17，通过；check-core 234项、缺0。证据 `docs/plans/verify/acp-delete.log`；测试计数4359→4361。
- 五仓取舍与 owner 生命周期落 ACP 主文档；session facade 的内部确认模式桥接明确记录。无 core/CLI/config/wire 其他改动、无远程CI/推送。
- 新下一刀 I01a-l 有实证：R28 受保留消息窗和4096 updates/4MiB预算约束；R31 Zed 真实路径只验短 transcript/一个工具历史。先主攻 session 模块检查 WAL/cursor/page 现货并写超窗门；若缺口成立，再单独接 ACP load 多页和真实客户端验收。诊断/plan 视图独立。

## R33 — session 语义历史页（I01a-l session 前置，2026-12-12）

- **证据结论**：`SessionEventListPaged` / export 页是在物理 WAL 行上分页；`events.idx` 只供重放快开且留存内存窗状态。两者均无法恢复 compact/rollback 后完整且有序的消息 transcript。长历史必须把 durable event source 经过既有 fold reducer 投影后再按消息分页。
- **设计取舍**：借五仓持久语义投影、load 与 resume 分离、单点 attach policy、明确页预算、cursor 竞态门测；拒绝 raw-WAL 行分页、照搬外仓 wire、引入第二旁车/marker reducer/跨仓依赖。打开时固定 ≤64 MiB WAL 前缀；reader 持有 source views；页边按 ≤256 个消息与 ≤4 MiB payload 源字节解码；cursor 绑定 reader token，成功可重放，失败不推进。
- **验证和限制**：compact 900 + 后续 append 1300 + rollback drop 100 得到 2100 条（m1401..m3500）；21 个 100-message 页身份连续，无重复/遗漏。测试覆盖打开后的追加隔离、foreign cursor、精确终页、oversized payload、预算上限与坏 message payload 延迟 fail-closed；reader 不改 meta、不建 events.idx。`make test-session` 在最终纯逻辑精简前 262/0/0 + 13/13 shard；最后修改只去掉无消费者的 source ordinal 存储，最终重建的 focused 门 1/0/0，包含新增 payload 腿。core hard gate 235 checked/0 missing；module graph 383 units，edges=3760。
- **仍 OPEN**：该交付只是 session 前置 API，不承诺 ACP 端到端。ACP cursor 续读触发、每次 response 的 update completion、4096/4 MiB ACP 输出配额、Zed 长历史恢复尚未实现或验收。下一轮单独推进 ACP，不扩展到 diagnostics/plan。

## R34 — ACP 完整长历史 load（2026-12-12）

- **真源与原子性**：ACP `session/load` 通过 R33 reader 获取固定 WAL 前缀的完整语义 transcript，数组与 reader 入口共用投影；跨页累计 4096 updates / 4 MiB source / 4 MiB encoded，全部预检后公开结果并注册 fresh owner。后页失败零历史帧，resume 静默。复用说明与五仓取舍单源 `docs/ide/ACP.md`，无新 WAL/parser/fold 或 core 反哺。
- **新增边界修正**：空持久会话尚无 WAL；有效 meta 显式提供两个整数零计数才允许空 reader。legacy meta 解析的默认零值不足以证明空历史，先有 0/1/0 红门再修复；非空/未知/缺字段/错类型均失败，读取不写 meta/WAL。facade 只透出既有页类型/预算，无迁移。
- **有效负控**：2105 条在内存 2000+256 slack 内，无法独立证明旧截窗路径错误。补 2305 条夹具，旧 Snapshot host 精确只回 2000 条，最终生产 host 完整回放并续答。负控独立构建，无生产源码替换。真实 stdio 保留 2105 并加 2305，另有四类原子拒绝门。
- **验收**：ACP 全套 33/0/0、session 聚焦 2/0/0；真实 stdio 18 场景及最后扩展历史组通过；test-only 页边工具身份断言最终1/0/0、窗外坏后页真实host拒绝通过。文档/CLI193/模块383/单源静态门RC=0，计数4368。真实 Zed 1.32.0 冷启动原帧 2105 updates → load `{}`，同线程续答 end_turn/UI 可见；UI核对历史尾部，全部身份/角色/顺序由原帧逐条验证。夹具从真实 seed 离线扩展，未宣称 2105 次实交互或长历史工具客户端全覆盖。证据 `docs/plans/verify/acp-history-r34.log` 和 `docs/plans/verify/zed-acp-long-history-20261212/README.md`。
- **后继 I01a-m**：4097 updates 或 >4 MiB transcript 仍整体拒绝；ACP v1 load response 无 cursor，当前 Zed 使用完整 load 成功边界。后续需能力协商、固定快照生命周期、完成/重试/去重与旧客户端降级设计；本轮仅登记，尚无实现或客户端支持承诺。诊断/plan 视图独立。

- **提交后最终态核验**：实现提交 `4c3962be` 与7个源码/测试指纹完全一致，core仍为干净的 `70a0d258b32172aa0bcb6aa0ec63a5ec655e7a0c`。补跑最终测试断言状态的 ACP 全套33/0/0、core235/0；此前最后test-only扩展只聚焦复验的记录已由本次全套补齐。后续改动仅限收尾文档，沿用session/stdio/Zed与模块静态门结论。

## R35 — I01a-m 能力核验（2026-12-12）

- **可验证协议边界**：官方v1 load成功代表完整历史重放，session/list的nextCursor用于会话列表；v2整体Preview，resume(start)与replay_complete提供整段重放及完成信号，custom/future cursor的schema容纳能力没有同时定义有界页大小/next token/重试协议。v2还整体改变prompt完成、patch/upsert与capability，独立迁移可保持语义完整。
- **实际客户端**：本仓归档Zed1.32.0连接为v1、没有自定义history capability；只据该连接限定结论，其他版本/配置未验证。五仓的专用API页、内部页、重连cursor和schema兼容层均不能证明本扩展已有可见消费入口。
- **取舍**：推荐专用协商历史页扩展与一个明确受控客户端成对实施，标准v1完整load/静默resume及原全局预算继续保持；客户端页暂存/重试去重/终页可见提交、快照变化与最终runtime准入需要一并设计。客户端范围保持时I01a-m继续OPEN，v2迁移另立项。三路线和所有源码/官方链接主源 `docs/ide/ACP.md`「超预算历史接续能力核验」。
- **证据与交付范围**：四组只读断言4/0/0，7个R34源/测试指纹与五仓HEAD核对通过，产品/build差异为空；本轮只改ACP设计、remediation、ROADMAP和项目日志，不新增API/config/CLI/产品界面，不改core或对照仓。`make check-core docs-check check-docs-truth`与`git diff --check`通过（core235/0、生成计数4368、相对链接有效）。无需功能CHANGELOG/示例迁移条目。R34已有门测和实际客户端结论按未变范围沿用，新扩展仍未实现/验收。

## R36 — I01a-m 标准v1两遍有界回放（2026-12-12）

- **关键选择**：标准v1完整load可流式发送，不需要外部客户端页协议。把完整工作量与当前缓冲分层，第一遍固定快照完整校验/投影并仅存描述，第二遍按同快照/逻辑根重物化发送；R35独立扩展优先建议据此修订。现有Zed1.32.0直接消费4105更新后同线程续答成功。
- **不变量与预算**：单批4096 updates/4 MiB源与编码；整段65536/64 MiB源与编码/4096批次，固定WAL64 MiB。消息不可切断，超批次页沿完整消息减半，单消息超限/总预算/坏后页都不发布计划。host完整预检后注册fresh owner；Plan借用reader，先销毁plan再reader。旧数组/聚合API保持旧预算，所有入口共用ProjectMessages，无重复parser/fold或core反哺。
- **验证**：旧R34真实4097条红门为update limit；新plan4/0/0，补空历史/不可分割后ACP全38/0/0，最后test-only跨batch工具身份focused1/0/0。生产stdio18场景通过：旧上限以上更新数/source/encoded成功；新总65537/编码>64MiB/窗外后页坏payload零更新、未注册owner、WAL不变。真实Zed冷启动4105原帧全序→{}，WAL/meta不变、尾部UI/续答可见，1条用户路径1/0/0。证据主源 `docs/plans/verify/acp-bounded-replay-r36.log` 与 `zed-acp-bounded-replay-20261212/README.md`。
- **限制与后继**：固定WAL/语义views仍驻留，批次只是附加投影缓冲受限，未宣称RSS/交互时延硬限。load两遍仍同步占stdio读循环，prompt取消无法中断load；I01a-n先建立确定性屏障门和请求/worker/owner/EOF契约再实施。v2、主动按需翻页和诊断/plan独立。配置/CLI/存储无需迁移，预算行为变化已写README/ACP/CHANGELOG。

- **收尾证据**：文档/状态/CLI契约/依赖图/差异门全部RC=0，CLI193一致、module383/edges3761、测试计数4373、core235/0。当前code888/core/其他worktree保持可说明状态，交付仅本地提交、不合并/推送/删除。

## R37 — I01a-n 异步load与请求取消（2026-12-12）

- **根因与选择**：原HandleLine→LoadSession两遍同步占读循环，manual executor同生产入口0/1/0（预期0帧/实际3）。统一prompt/load/resume的单worker与128请求登记使读循环继续处理取消/权限/旁会话生命周期。五仓来源、取舍与API迁移单源ACP.md；继续复用Event/Mutex、唯一host owner、ProjectMessages及session reader，无通用算法/core反哺。
- **生命周期**：typed request ID留存至终响应写完，host清理后HostReleased释放busy；终响应屏障抓到首版提前释放ID（7/1/0），修正后8/0/0。Cancel/TryComplete线性裁决；fresh owner在全部发送及成功裁决后发布，warm取消保留已有owner。EOF关闭准入与全取消同一jobs锁；排队取消不进host、活动协作退出、终响应结束再释server/pool。首帧前全量预检和R36配额保持。
- **证据**：ACP最终48/0/0，stdio18/18（fresh/warm/retry/reader/EOF新子路径及既有预算/权限/close/delete回归），Zed4105原帧全量顺序→{}、WAL/meta不变、UI尾部/续答end_turn，1/0/0。close旧测试同步等旁load时持有权限应答，依单worker改为先应答权限后等全部终响应，定向及全套通过。最后EOF同锁修正与静态验收末段见`docs/plans/verify/acp-load-cancel-r37.log`；客户端归档`zed-acp-load-cancel-20261212/`，八文件字节比对通过，自建进程退出。
- **依赖与限制**：core外部70a0d258b3→ddc5fe71cc（HTTP abort能力），src干净，final build/check-core235/0消费当前检出，不改core-record、不消费新符号。无硬时延/RSS/阻塞输出强停承诺；未操作Zed load取消UI，unit/stdio承担该路径。CLI/config/格式无迁移；内部host追加control，计划入口可选event。
- **后继I01a-o**：源码CliAcp的ReadLn整行、HandleLine全串JsonParse、闭包保留prompt/load参数缺输入/累计排队字节帽；128任务数仍无法推出内存字节上限。记录源码风险，未宣称实测OOM。下一轮五仓/core现货及同读取入口超长/未换行/累计队列失败门先行，预算/回收语义确定后再实现；v2、主动翻页、diagnostics/plan独立。

- **最终收口**：EOF同锁后ACP48/0/0及stdio两组2/0/0；此前完整18场景和Zed正常恢复沿稳定范围复用。docs/truth/CLI193/modules383与3763边、图门6/0/0+闭包4/0/0均RC0，生成4383。源码、测试、证据、文档同次本地提交；worktree与分支保留，无合并/推送。

## 2026-12-13 R38 / I01a-o ACP 输入帧与未完成请求字节预算（DONE）

- **冻结契约**：单帧 4 MiB 原始字节（LF 不计，CRLF 的 CR 计入）；EOF 前无 LF 的完整末帧合法。超帽在 stdio 读取时 fatal，stderr 诊断、退出码 2，不解析截断帧、不重同步。prompt/load/resume 共用 16 MiB 未完成请求额度，和 128 job 帽独立；同一 jobs 锁内准入，超额返回 `-32000`。job 持有 prompt/cwd，`EndJob` 在终响应成功或失败后清载荷并恰好还账。此额度不等于进程 RSS 硬帽。
- **实现与复用**：ACP私有4KiB读取器复用 core `platform_console_read`、`TBytesBuilder`、`BytesToString`，保留 chunk 后缀并在追加前检查帧帽；Windows closed-pipe 的 `PLATFORM_ERR_PIPE` 经 `platform_error_capture_last` 识别为 EOF。core 能力与 app 依赖已登记，core main 未修改。显式 `HandleLine(AFrameBytes)` 不得低报实际行长度。
- **五仓选择**：codex 的业务累计拒绝、opencode 的解析前检查、grok-build/t3code 的分块后缀各按真实入口借鉴；拒绝将通知淘汰语义用于已接收请求；deepseek-harness SDK 内部帧帽未核实，保持 N/A。完整检出版本、源码事实与理由以 `docs/ide/ACP.md` 为唯一主源。
- **证据**：初版旧实现 ACP 48/2/0、真实 stdio 超帧 rc=0；低报回归先红52/1/0。最终 `test_acp` **53/0/0**，真实 `make check-acp` **20/20**，包括保持 stdin 打开的无 LF 超限即时退出；core **242 checked / 0 missing**，CLI契约193一致，模块图383/3766/3761/12，生成计数4388。最终文档/link门和 `git diff --check` 通过。Windows runtime 未实测。细节见 `docs/plans/verify/acp-input-budget-r38.log`。
- **后继候选 I01a-p**：core `TJsonDocument.Parse` 按 `AInput.Len div 4` 预分配 `TJsonNode` 数组；当前 `SizeOf(TJsonNode)=40`，稀疏4MiB ACP帧可请求约40MiB节点数组。已有512深度与16MiB输入帽未将该估算限制到 ACP 最大帧内。该数组申请量由源码和 `SizeOf` 得出，进程RSS峰值尚未测。下一轮先使用 core allocator 量化稀疏/密集输入，再做五仓对照和预算API设计；如需修改 core，必须在独立 worktree 完成、通过自测并先落 `origin/main`。当前只登记候选，不冻结设计或实现。

## R39 / I01a-p ACP JSON parser allocation budget (DONE)

- **预算与生命周期**：ACP `HandleLine` 每次同步 `JsonParseWith(TStringView)` 使用独立 `TBoundedAllocator`，同一 JSON 文档最多 64 MiB 同时存活 allocator 请求载荷。该数值排除 wrapper/header、输入 string 与运行时固定开销，不是 RSS 或进程总量硬帽。解析输入 view 去掉外层 `<=32` 空白，原始4 MiB frame计费不变；借用view仅在同步调用期间有效，异步job继续持有owned文本。
- **错误契约**：bounded allocator拒绝或parser `out of memory` 返回 `-32000` / `JSON parser allocation budget exceeded`；失败的外层JSON-RPC对象未完成，request ID不可信，使用`id:null`。语法错误与非对象根保持`-32700`，拒绝后进程继续处理后续帧。无CLI/config/ACP wire/会话格式迁移。
- **量化**：256 MiB profile：4 MiB 尾空白稀疏帧 PeakBytes **41,946,368**；2,000,056 B / 1,000,000项密集数组 **60,002,704**；2,400,056 B / 1,200,000项 **72,002,704**。峰值计入realloc旧/新块同时存活请求。单位门同时验证成功及失败Doc释放后的ActiveBytes均为0。选择64 MiB以容纳测量的1M节点请求峰值并拒绝1.2M节点目标。
- **五仓与core**：codex `b12ac84be`、opencode `8c74af2695`、grok-build `2bdd1d6a`、deepseek-harness `fcc0ad46`、t3code `65accaf23c` 的源码事实、适用边界和借鉴/拒绝理由见 `docs/ide/ACP.md`。选择ACP入口局部注入现有core API；不复制parser、不更改core全局策略。本轮core checkout `ddc5fe71cc` source clean，`origin/main=70a0d258b3`；未改core，并登记消费符号和模块依赖。
- **验证**：`make test-acp` **55/0/0**；`PYTHONUNBUFFERED=1 make check-acp` **21/21场景**，2,400,056 B dense JSON body资源拒绝后同一进程成功处理initialize。静态组件门通过：core **252 checked / 0 missing**、测试注册 **4390**、CLI **193一致**、模块图 **383/3770/3765/12**；docs-check/docs-truth/check-cli-docs/check-modules均通过。证据与命令见 `docs/plans/verify/acp-json-budget-r39.log`。
- **遗留与后继**：未测进程RSS、Windows/macOS运行时或真实Zed UI。R39只trim parser输入外层空白；core parser对结构内部空白仍按`AInput.Len div 4`估算初始node capacity，源算法可令大块结构内空白继续触发较大节点表请求。R39的4MiB尾空白测量来自未裁剪的core直接调用，生产形状的内部空白输入尚未直接量化。下一候选为core通用parser降低稀疏JSON节点表过度预分配；先在独立core worktree复现/量化、完成五仓对照和设计，再评估实现；应用侧消费须等能力进入`origin/main`。

## 2026-12-13 R40 / core JSON parser 结构内空白分配评估

- 使用 core `TBoundedAllocator`（256 MiB cap）直接测量相同的3节点文档：紧凑 `{"x":0}` 为7 B、node capacity 32、PeakBytes 2,304；冒号后填充空格至4 MiB后 node capacity 1,048,576、PeakBytes 41,946,368。两次均成功、拒绝0，`Done` 后 ActiveBytes=0。指标是 allocator 请求载荷，不是RSS；R39的尾空白数据仍单独保留。
- 打开并比较五仓对应解析/输入边界源码：codex可借 record 字节帽，t3code可借预缓冲Content-Length门，opencode/grok-build/deepseek-harness显示完整文本解析与消息形状验证；没有直接可移植的节点表估算算法。文件、行号和取舍见 `docs/plans/verify/core-json-whitespace-r40.log`。
- 推荐验证“按非空白字节数/4估算”候选：稠密JSON保持当前估算，稀疏结构内空白缩回初始容量；其线性预扫及空白字符串对估算的影响须与按需增长方案一起测解析时间、PeakBytes、稠密数组与OOM/字符串搬迁契约。设计未冻结；未改 core/产品代码，未建 core worktree。待用户确认后再开隔离实施与基准阶段。

## 2026-12-13 R41 / core JSON parser 节点容量估算

- 在独立 worktree `nextPas/.worktrees/json-node-estimate-20261213` 对比 `AInput.Len div 4`、非空白字节 `/4`、非空白字节 `/2`、按需几何增长。三节点4MiB内部空白输入的 PeakBytes 从41,946,368降至2,304。JSON-RPC 1M/1.2M节点数组从60,002,464/72,002,464降至40,004,328/48,004,328；30万条、每条10空格的字符串从39,003,328降至18,003,328。所有profile分配均成功；指标为allocator同时存活请求载荷，不代表RSS。
- `/4` 在含空格字符串样本估算不足并多走几何扩容；纯按需增长使1.2M节点的旧/新块搬迁峰值达到125,830,144 B。选 `/2`，保留最小capacity32与现有AddNode增长语义。CPU2固定亲和、三轮交错的核心 bench 中位数区间重叠，无延迟提升或回归的确定性结论。
- 先红后绿：新增稀疏结构空白容量和字符串空白保真门，旧实现失败于capacity（expected32/got16384）；清理fixture后无heap leak。最终parser42/0/0、builder38/0/0、robustness21/0/0，均`[HEAPTRC] OK`。JSON文档坐标checker 7处引用/2份文档通过，`make hygiene`和`git diff --check`通过。未跑全JSON族/整仓测试、RSS或非Linux运行时。
- core本地提交 `5b99074688`（`fix(json): estimate node capacity without whitespace`），worktree `task/json-node-estimate-20261213` 保留；core main仍`ddc5fe71cc`，未landing/推送。ACP尚未消费该变化；必须等core进入`origin/main`并完成required-symbol登记后再改app。详细测量与限制见 `docs/plans/verify/core-json-node-estimate-r41.log`。

## 2026-12-13 R42 / core JSON parser landing 候选准备

- 从 R41 `5b99074688` 建立独立候选 `landing/json-node-estimate-20261213-r41`，提交 `eac0fbed7b` 以 core 本地 main `ddc5fe71cc` 为唯一父提交；候选 clean、相对本地 main ahead 1 / behind 0。`origin/main=70a0d258b3`；本地 main 另有 1 个 origin 未包含的既有提交 `ddc5fe71cc feat(http): expose peer-disconnect abort token for suspended responses`，故候选相对 origin/main 含 2 个提交。
- `make landing-check` 的 hygiene 与候选检查通过；parser 42/0/0、HEAPTRC OK。path-limited diff 只有预设的五个 JSON owner 路径，`git diff --check` 通过。
- code888 记录 worktree 的 `make docs-check check-docs-truth` 2/2 Make 目标通过、0失败、0跳过（29 light targets、130 light binaries、4390测试注册、相对链接与文档truth通过）；`git diff --check` 通过。该轮只改文档，未重跑产品套件。
- 对 core 50 个已登记 worktree 的路径审计结果：R41 目标路径冲突 0；1 个已有 unavailable external worktree，未触碰。其他 AI 的工作、未跟踪内容、worktree 与分支均保留。
- 本轮记录提交后，R41 候选已于 2026-12-13 06:38 以 `git merge --ff-only landing/json-node-estimate-20261213-r41` 快进合入 core 本地 `main`，HEAD=`eac0fbed7b`。主工作树合并后 parser **42/0/0**、builder **38/0/0**、robustness **21/0/0**，三套均 HEAPTRC OK 且 hygiene 通过。
- `origin/main` 的本地 tracking ref 仍为 `70a0d258b3`；本地 main 相对它包含既有 HTTP peer-disconnect 提交和 R41，共 2 个提交。未推送、未删除 worktree/分支；core 变化尚未发布，app 仍等待 origin 发布及 required-symbol 登记。详细记录见 `docs/plans/verify/core-json-node-estimate-r41.log` 的 R42 段。

## 2026-12-13 R43 / R41 origin-only landing candidate

- 实时远端查询确认 `origin/main=70a0d258b32172aa0bcb6aa0ec63a5ec655e7a0c`，本地 tracking ref 相同。本地 main 比 origin 多 HTTP peer-disconnect `ddc5fe71cc` 与 R41 两个提交。
- 为避免候选携带既有 HTTP 提交，基于 `origin/main` 新建 worktree `/home/dtamade/projects/nextPas/.worktrees/json-node-estimate-origin-20261213` / 分支 `landing/json-node-estimate-origin-20261213`，只 cherry-pick R41；候选提交 `6b5023ed39`，5 个 JSON owner 路径。
- `make landing-check BASE_REF=origin/main ... FOCUS=core/tests/nextpas.core.json/test_json_parser` 通过，parser 42/0/0、HEAPTRC OK、hygiene pass；`make -C core/tests/architecture/source_contracts test` RC=0；`git diff --check` 通过。候选 ahead=1/behind=0 且干净。
- 创建前审计 51 个登记 worktree，R41 路径冲突 0；1 个既存 unavailable worktree 保持未触碰。未 push、未改 core main、未清理任何 AI worktree 或分支。推送仍待单独授权；应用继续等待 origin 发布及 required-symbol 登记。证据见 `docs/plans/verify/core-json-node-estimate-r41.log` 的 R43 段。
- 收尾远端复核曾遇一次 HTTP `Empty reply from server`；随后 15 秒有界 `git ls-remote` 重试退出 0，仍返回 `70a0d258b32172aa0bcb6aa0ec63a5ec655e7a0c`，与本地 tracking ref 和候选父提交一致。未 fetch 或写远端。候选 worktree 保留，推送仍等待明确授权。

## 2026-12-13 R44 / R41 published to origin/main

- 经用户授权，候选 `landing/json-node-estimate-origin-20261213`（`6b5023ed39404e263e76129b134148f1d5148a97`）以 `70a0d258b32172aa0bcb6aa0ec63a5ec655e7a0c` 为父提交，通过普通快进推送到远端 `main`。推送后 live `ls-remote` 与 `fetch origin main` 均确认 `origin/main=6b5023ed39404e263e76129b134148f1d5148a97`。候选仅改五个 JSON owner 路径，没有强制推送。
- 候选 landing gate parser **42/0/0**、HEAPTRC OK、hygiene pass；architecture source-contract suite RC=0；`git diff --check` pass。发布 worktree上的 code888 `check-core` 为 **252 checked / 0 missing**。
- R41 是 parser 内部实现调整，无新增符号；现有 JSON facade / `JsonParseWith` / allocator 条目已覆盖实际消费面，本轮不增加重复 required-symbol 行，也未修改 app 源码。
- Worktree 审计 52 项，R41 路径冲突 0；10 个既存 dirty/untracked 与 1 个 unavailable worktree 保持原状。远端候选、代码888记录 worktree和 task worktree均保留。core 本地 main 保持 `eac0fbed7b`，与已发布的 cherry-pick commit 图分叉（ahead 2/behind 1）；没有擅自重置或合并本地分支。详细证据见 `docs/plans/verify/core-json-node-estimate-r41.log` R44。

## 2026-12-13 R45 / ACP parser budget consumer after core R41

- Published R41 reduced the measured 1.2M-node JSON allocator peak to ~48 MB, below ACP's unchanged 64 MiB budget. R39's 2.4 MB real-process fixture therefore became valid input and correctly dispatched to `no/such`, making the old `id:null/-32000` assertion stale.
- A fresh isolated ACP unit build against published core reproduced 2 stale assertions (**53 passed / 2 failed / 0 skipped**): sparse-peak still expected ≥40 MiB, and the 1.2M-node request no longer exceeded the budget. E2E first reproduced the latter as `method not found`.
- Updated ACP unit and stdio fixtures to 1.7M scalar nodes (3,400,057-byte real frame, below 4 MiB); revised allocation profile bounds to reflect R41. Final isolated `test-acp` **55/0/0**, sparse 4 MiB peak 4,808 B, dense 3,400,056-byte peak 68,004,448 B; final `check-acp` RC=0 including allocation rejection and same-process recovery. Production budget stays 64 MiB; no app/core production API changed.
- Evidence and commands: `progress.md` R45, `docs/plans/verify/core-json-node-estimate-r41.log` R45, and `docs/plans/verify/acp-json-budget-r39.log` R45.
- Next debt candidate (to enter the roadmap): Makefile target freshness omits external `nextpas.core` HEAD. `build-inc.sh` fingerprints core HEAD only when invoked, but `make -n ... test-acp` skipped the test binary recipe after core advanced. Reproduce this with an isolated build, then make the external-revision invalidation a separately tested build-system task.


## 2026-12-13 R46 / Make external-core freshness audit

- **基线与隔离**：R45 已快进后的 code888 HEAD `5425f8c82afaf6c485cf930a15511d63ffac1b0f`；R46 worktree `.worktrees/r46-core-make-invalidation-20261213` / `task/r46-core-make-invalidation-20261213`，初始干净。其余 R33–R45 worktree 均只读检查且干净；不触碰 core 分叉与对照仓。
- **根因证据**：`Makefile` 二进制显式规则仅依赖 app 的 `CLOSURE_<target>`（传递 Pascal 闭包）；R45 实证是 core HEAD 更新、app 源未变时 Make 跳过 `compile-pas.sh`。脚本 `build-inc.sh` 已在被调用时比较 core path/HEAD/dirty hash/commit time/`NEXTPAS_CORE.rev`；失效发生在 Make 调用之前，故无需再发明第二份依赖指纹算法。
- **五仓对照（检查时均为 clean）**：codex `b12ac84be`（Rust Cargo workspace，包依赖图驱动重编；外部可变 core 检出 N/A）；opencode `8c74af2695`（Turbo `transit` 把 workspace 依赖纳入 task hash，变化使下游缓存失效，最接近本问题）；grok-build `2bdd1d6a`（Cargo workspace 与 compiler incremental cache，外部 Pascal checkout N/A）；deepseek-harness `fcc0ad46`（显式 gate DAG，失败/跳过依赖阻断下游；任务级缓存无 Make 等价）；t3code `65accaf23c`（`vp run -r --cache` 与共享影响图/有效缓存复用；完整 GNU Make include 场景 N/A）。不引入这些仓为构建依赖。
- **设计选择**：用 `build-inc.sh` 已有 core-state 函数原子维护按 BUILD 隔离的状态戳；一个 Make 调用只检查一次，状态未变时不更新时间戳、让二进制及现有增量缓存自然命中；拒绝无条件 phony prerequisite（会让 `make -n` 每次安排产物配方）；core 身份/脏态变更时戳变新，所有由 `CLOSURE_<artifact>` 导出的编译产物目标重新进入 `compile-pas.sh`，既有指纹完成最终判断。状态戳与编译共用现有 build lock；无需大批复制依赖或逐 target 维护双份列表。
- **红测范围**：扩展 `tests/tooling/test_closure_admission.py` 的生产 Makefile 夹具，使用真实 `compile-pas.sh/build-inc.sh`、临时 Git core 与可观测 FPC stub；静态 `check-core` 不创建 stamp；同 core 二次构建不增加 FPC 调用并可由既有指纹显示 SKIP；只改 core commit 或 tracked dirty 内容时必须重编且 app 源 SHA256 不变。旧 Make 在 core commit 后输出“已是最新”，FPC 调用数仍为 1，精确复现红点。
- **限制/未决**：测试只用 Linux/GNU Make 与 FPC stub；之后验证真实 ACP/session 目标以确认生产编译入口，测试本身不执行真实 FPC 全构建。R46 不碰 nextpas.core，不改变公开 API、预算、帧或 wire 行为。


## 2026-12-13 R46 / Make external-core freshness delivered

- **根因修复**：实际 `$(BIN_DIR)/...:` 编译输出目标现在依赖当前 `BUILD` 的 `.core-state`。`build-inc.sh --refresh-core-state` 复用原有 core path/HEAD/dirty hash/mtime/`NEXTPAS_CORE.rev` 事实，在既有 build lock 下比较并原子替换；状态相同不更新时间戳，状态变化才让 Make 进入 `compile-pas.sh`。wrapper 目标与静态目标保持原有路径。
- **测试**：`tests/tooling/test_closure_admission.py` 的真实生产夹具覆盖 `check-core` 不建状态戳、稳定 HEAD、fingerprint `SKIP`、core 新 commit、tracked dirty 内容与稳定 dirty 状态；最终 **5/0/0**。旧实现的 **1→1** FPC 调用红证保留在 progress。
- **真实验证**：隔离 `BUILD=build/r46-integration` + core 本地 main：`test-acp` **55/0/0**，`check-core` **252 checked / 0 missing**；`check-acp` **21/21 场景**，稳定 code888 复用输出 `SKIP code888 (incremental, fingerprint match)`。
- **文档/限制**：同步 `docs/testing.md`、`docs/plans/ROADMAP.md`、`CHANGELOG.md` 与 R46 证据日志。验证范围为 Linux/GNU Make/FPC 与 ACP 受影响路径；未改 nextpas.core，未跑全量 release 门。`make -n` 对 force-only refresh recipe 的额外打印属于 dry-run 不执行状态比较的已记录限制。
- **下一债务**：`build-inc.sh` 的 core dirty hash 不含未跟踪文件内容；先做 R47 红测，确认未跟踪 core 源被消费时是否可导致假 `SKIP`，再决定是否扩展 hash。

- **验收纠错**：第一次带外层 `BUILD=build/r46-integration` 执行 `check-modules` 时，递归 `make` 将命令行变量经 `MAKEFLAGS` 传入临时 fixture，导致 fixture 的 `build/closures.mk`/binary 路径指向外部构建目录；生产门尚未执行到错误路径。测试 `make` helper 现在移除 `MAKEFLAGS`/`MAKEOVERRIDES` 并强制使用 fixture 自己的 `build`，修复后独立套件和组合 `check-modules` 均 **5/0/0、RC=0**。

## 2026-12-14 R47 / core 编译输入的内容指纹

- `scripts/build-inc.sh` 原来依靠 Git 状态和 `diff HEAD`。修改同一路径的未跟踪单元或被忽略的 include，既可以保持状态清单不变，也可以完全不出现在 diff 中。R46 的 `.core-state` 和目标指纹因此会同时命中旧值。
- 对照与选择：codex `b12ac84be` 的 `codex-rs/code-mode-protocol/build.rs` 和 grok-build `2bdd1d6a` 的 `crates/codegen/xai-grok-markdown/build.rs` 显式声明重跑输入；opencode `8c74af2695` 在 `turbo.json` 通过 `transit` 传播依赖哈希；deepseek-harness `fcc0ad46` 的 `scripts/run-gates.ts` 传播阻断性错误。这些入口没有外部 Pascal 源目录的内容指纹实现。采用 t3code `65accaf23c` 的 `scripts/check-changed.ts` 路径与原始字节一起计入缓存键、`scripts/test-cached.ts` 按 NUL 枚举文件的做法。沿用本仓 Make 和 Git，不引入外部构建系统。
- 取舍：Git 仓库可包含 `core/` 子目录，目录里的 `.git/` 标记不足以识别仓库根。按所选 core 限定状态和 diff；新增内容枚举只覆盖 `src/`。FPC 能读取被忽略且名字含空格的 include，因此 Git 状态为空也要检查。缓存契约见 [测试说明 §7](docs/testing.md#7-资源纪律全量默认锁死日常走增量子集)。
- 同轮修复：并行和 dry-run 夹具曾继承外层 `BUILD`，将临时闭包写入真实目录。所有 Make 子进程统一使用 `make_env`。两条真实 FPC 回归、构建目录隔离与失败注入见 [R47 验收记录](docs/plans/verify/core-untracked-fingerprint-r47.log)。
- R48：临时编译器替身读入版本 1 后在封存前将 core 推进到版本 2，下一轮错误地跳过编译，产物仍为 1。复现仅在临时仓进行，后续验收标准见 [路线图 §0](docs/plans/ROADMAP.md)。

## 2026-12-14 R48 / 编译期间 core 输入一致性

- `scripts/compile-pas.sh` 持有应用编译锁，但外部 core 写者不使用该锁。旧脚本把 FPC 输出直接写到目标，`scripts/build-inc.sh --seal` 完全按编译结束时的状态回写。`Makefile` 文件目标还会按时间戳短路；单纯删除指纹无法阻止下一次复用。`dist` 同一条 shell 配方还会继续执行后续命令。
- `docs/testing.md` §7 是构建契约来源。对照 t3code `65accaf23c` `scripts/check-changed.ts` 的输入二次检查、codex `b12ac84be` `codex-rs/cloud-config/src/cache.rs` 的 `publish_if_current`、grok-build `2bdd1d6a` `crates/codegen/xai-grok-config/src/cache_file.rs` 的同目录暂存/替换；deepseek-harness `fcc0ad46` `scripts/build.ts` 仅成功后写记录，opencode `8c74af2695` `turbo.json` 用 `transit` 把依赖纳入键。采用现有 core 状态单源、成功才发布和上游报错阻断；t3code 在漂移时仍返回成功的策略不适合后续会立即执行产物的 Make 目标。保留既有编译锁，避免引入新任务图或依赖外部写者配合。
- RED：真实 FPC 包装器在成功链接并执行临时程序后、退出前只修改夹具文件，恢复其原 mtime，分别触发 HEAD 改变和同 HEAD 被忽略的 include 改变。测试覆盖旧的 `.ppu` 不能伪装成恢复成功；不靠 sleep 或真实 core 写入。旧 Make 两种漂移都误报成功，dist 也吞掉退出码。处理目标包括显式二进制、每次走脚本的 wrapper 和 `dist`。
- FPC 3.3.1 对照：`-FUlib` 编译本轮临时 `localfoo` 后原地从 1 改成 2 并恢复 mtime，第二次 FPC 仅链接，运行仍为 1。把 `-FU` 定位到私有输出目录，并将已验收的 `-Fulib` 放到 `-Fusrc` 之前，可在输入稳定时复用单元、源码较新时将重编结果写入私有目录。故拒绝只保护 `.fp` 或只暂存最终二进制，失败批次的单元也应隔离。
- 结果：`build-inc.sh` 的同一份 `core-format=2` 状态用于 Make、编译前快照、单元缓存和指纹；`compile-pas.sh` 在独占锁内复检，按原快照封存。只回退二进制与指纹仍会留下已替换的 `.ppu` / `.o`，三项改名故障复现了这一点。将单元和状态标记一并备份、指纹最后发布后，五类故障均保留原文件摘要。详见 [R48 验收记录](docs/plans/verify/core-seal-race-r48.log)。
- 后续风险：两次采样覆盖端点差异。应用闭包的 `srcstat` 和完整内容清单仍在链接后采集。使用 `tests/tooling/test_closure_admission.py` 的 `recording_fpc(core, app)`，只改入口并恢复 mtime，第二次 `SKIP app_revision`，入口已为 2 而程序仍打印 1。已列入路线图 R49 候选。

## 2026-12-14 R49 / 应用源码闭包与编译产物一致性

- R48 的 `scripts/build-inc.sh --seal` 以编译前 core 快照为准，但应用闭包和构建信息只在链接后采集。`scripts/compile-pas.sh` 还允许 FPC 读取与当前 core 匹配的旧单元，源码恢复 mtime 时需要验证重试用的 `.ppu`。`scripts/dep-closure.sh` 是 Make 的依赖清单来源；本轮沿用调用方声明的闭包和入口。
- 对照：t3code `65accaf23c` `scripts/check-changed.ts:319–336,605–617` 对路径与原始内容求键，任务结束重算；采纳前后比较，漂移时返回失败，因为下游会立即执行产物。opencode `8c74af2695` `turbo.json:14–25,45–54` 让传递依赖参与键，复用本仓已有闭包。codex `b12ac84be9` `codex-rs/cloud-config/src/cache.rs:185–196` 的 `publish_if_current` 与 grok-build `2bdd1d6a63` `crates/codegen/xai-grok-config/src/cache_file.rs:106–143` 的暂存改名对应现有锁内发布；deepseek-harness `fcc0ad4621` `scripts/build.ts:181–188` 成功才记账，采用失败传播、保留旧有效记录。五家均无 Pascal 单元复用方案，恢复行为用真实 FPC 验证。
- RED 后决策：封存前只比较元数据无法发现同大小同 mtime 的修改；采用编译前生成完整候选指纹、以同一份头和内容清单在链接后复检、原候选最后改名。仅阻止封存仍会让 FPC 从已有共享缓存链接旧单元；在专用单元目录记录已接纳的应用依赖内容，改变时仅保留匹配的 core 单元可读，应用单元与记录一起走 R48 的发布回退。拒绝每次 `-B` 全编或按整个目标隔离共享 core 单元。
- 共享目录的已验收记录 `app-inputs.sha256` 与单元一起发布和回退。编译器可能从没有提供闭包的探针留下的 `.ppu` 读取旧值，include 也可能改用另一种路径写法；两项实测均为源码 2、程序 1。已存在的单元缺少对应摘要或出现未登记的 include 时，保守地仅复用匹配的 core 单元。新增且没有旧 `.ppu` 的单元可直接编译，保留其他目标已验收的记录。
- 结论：真实 FPC 的六个新增回归均通过，应用变化时重试得到新值，稳定输入复用产物。核验范围为进入 `compile-pas.sh` 的请求、入口、声明的闭包、构建信息和 core。Make 的文件目标仍可按时间戳直接复用；此边界留作候选，本轮收口。见 [R49 验收记录](docs/plans/verify/app-seal-race-r49.log)。
