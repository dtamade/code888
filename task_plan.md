# MC1.3 — 异步控制与单一传输出口

## 目标与当前状态

- 承接 `29436b88`（MC1.2）；本轮只推进已批准的 MC1.3，不重做 MC1.2，不宣称完整 MC1 或 App 完成。
- 2026-11-20 恢复时工作树干净。上一轮 WS 流中控制门已红，但源文件被撤去；失败日志仍在 `build/logs/mc1-owner/mc13-ws-red.log`。上一轮未完成接线不作为可用实现。
- 单一计划权威仍为 `docs/plans/ROADMAP.md` / `codeServer888.md` §6e.5；本文件为本轮恢复状态，收口时合并回主源。

## 执行顺序与验收

1. **已完成：核实已有接缝与依赖。** 并行 2 路只读复核完成；主线新首 delta 后屏障门准确红，失败清理有界。拒绝跨线程同步读写。
2. **候选已提交，集成受阻：core accepted evented 接缝。** 本地 `f3d9b97859`（`landing/mc13-accepted-http-20261120`）复用现成readiness/WS；新门9/0+heaptrc0，修正后net65/0、HTTP158/0、WS升级10/0、WS会话10/0均通过。候选不解决端到端回包预算。core主树有他人未提交改动且领先origin8提交，AGENTS限准备候选、不得自行push main；不让app提前消费。
3. **部分完成：实现并逐门复绿。** 已修普通load只取已发布owner lease，断线自然完成/跨端取消2门通过；WS流中控制1门仍红，等待core依赖正式落地后接线，不提前消费候选。失败清理有界，屏障在首delta之后。
4. **本地切片已验证收口，MC1.3集成受阻。** app修复已提交65f43781，159/20/87及负控/相关静态证据保留；当前WS红门重新验证仍0/1。core最新9/0+heaptrc0，修正后的net65/0、HTTP158/0、WS升级10/0、WS会话10/0均过，提交f3d9b97859后的landing-check也RC=0且clean。没有重跑已完成应用门；没有合main/推送，MC1.3不标完成。

## 已排除的方向与历史错误

- 同步 `IWebSocket.ReadMessage` 会自动 Pong；独立 writer 队列不能解除 core 单 I/O owner 契约。
- 当前 `ServeAcceptedHttpConn` 的同步 H1 没有 evented HostSessionContext；不能先发 101 再尝试不满足前提的 handoff。
- 不恢复上一轮含空实现、重复声明、未定义符号的实验补丁；恢复的是行为红门与证据。

## 本轮验证

- 开工 `git status --short --branch`：干净；HEAD `29436b887bb32936bbdc55ebc1d96d7ece98c45d`。
- MC1.2 的3859/0/6只属于旧提交，本轮不借用为全量结果。
- 更新：本轮 WS focused 0/1/0、RC=1；证据已保存。下一阶段是 core dependency，不继续拼接应用侧帧驱动器。
- 服务重启后已核对两工作树与落盘日志；core已重新暂存最后修正与9门版本，f3d9b97859及提交后landing-check通过。应用绿色fix65f43781已提交，WS红门与状态单独保留。后续需core主线负责人收束其dirty工作并落地候选，完成后再继续消费/预算接线；本轮所有已授权且不受该边界阻塞的局部修复已保存。

## 2026-11-21 候选更新

1. 已核对远端 `5556622d20` 和本地已提交 main `a7113fe257`。旧候选 `f3d9b97859` 相对本地 main 落后 11 个提交，改动路径与这 11 个提交无交集。
2. 已重放为 `landing/mc13-accepted-http-20261121` 的 `c90a7183c4`。相对 core main 领先 1、落后 0，补丁逐字节一致，候选工作树干净。
3. `landing-check`、相关六套 **257/0/0** 与源码契约已通过。下一步由 core 主线负责人集成，应用按 `docs/plans/ROADMAP.md` §0 继续 MC1.3。
