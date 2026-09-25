# CHANGELOG — code888

> 真相源为 git 历史（`git log`）；叙事流水见 `docs/plans/ROADMAP.md` §8。
> 本文件为离线快照（HEAD `f4cf89f`，2026-09-24；最近 50 条），重新生成：
> `git log --format='%h %ad %s' --date=short -50`（保留本头，只换快照段）。

## 快照（HEAD f4cf89f，2026-09-24）

- f4cf89f 2026-09-24 docs(verify): record final-accept timing under loaded host + CPU-time verdict
- c766f58 2026-09-24 fix(review): correct protocol caller count 101->104, document adapter ownership
- d6ca099 2026-09-24 feat(tools,runtime,provider): close five-phase FAIL/BLOCKED, green gates
- 837138a 2026-09-24 test(tui): pin resume no-update no-op; docs(EVENTLOOP): note switch sync-pull seam
- 4e53323 2026-09-24 fix(tui): resume switch sync pull + smoke timing settle (round2/8.4b/8.6b/8.8 green)
- 59808b6 2026-09-24 test(tui): drop as-temp interface refs in fold/pump tests (heap-clean, -gh haltonnotreleased green)
- 1aaf158 2026-09-24 fix(tui): lengthen doubly-idle poll timeout to 2000ms (idle gate green)
- 48c1e46 2026-09-23 feat(remediation): five-phase closes — protocol/provider/runtime/session/tools/workspace convergence
- 8a00b75 2026-09-23 docs(sync): registry annotates K3.3/K4.5/K6 sub-units, ROADMAP §8 logs remediation closeout
- 48535c8 2026-09-23 feat(remediation): Waves 0-6 closes + R7 roots + R9 heap teardown
- a28f6a1 2026-09-23 fix(permission): StrategyNet reuses FetchUrlAllowed, dual-gate same semantics
- 816fc3c 2026-09-23 fix(tools): fetch gate uses ctx-carried tri-gate + configured caps, drop test backdoor
- 8880e6b 2026-09-23 fix(tui): S45 idle-skip restores last-frame baseline + slash submit closes menu
- 45f77fc 2026-09-23 docs(plan): K4-0 landed on core main as f07b4050cc, scratch worktrees cleaned
- 91af0ab 2026-09-23 docs(plan): K5a superseded by landed hub slimming, K5b executed as doc facet
- 7c71a46 2026-09-23 refactor(server): K5b move doc registry to agent.documents facet, zero behavior change
- 248ee41 2026-09-23 feat(sandbox): K4 profile matrix wiring + fail-closed refusal tests
- da04b2a 2026-09-23 feat(tools): K3 gated FetchUrl via core.http + permission tri-gate + config wiring
- 225e907 2026-09-22 feat(runtime): K2 split ITurnHost into chained small interfaces + host contract test
- 189577d 2026-09-22 feat(session): K1 meta/fork writes via WriteAtomic + TC-ATOMIC tests
- 7e9e7fd 2026-09-22 docs(roadmap): 登记TUI hub瘦身AC1-AC5流水（hub 3785->3703）
- ca3940d 2026-09-22 refactor(tui): 帧装配Render下沉view
- b97030c 2026-09-22 refactor(tui): dispatch消息装配ApplyMsg下沉view
- 75d1a56 2026-09-22 refactor(tui): 导航环帧装配下沉state
- 72b0176 2026-09-22 refactor(tui): 复核发现与决策下沉view
- e662b9c 2026-09-22 refactor(tui): 单击定位ModalActionAtRow下沉view
- 8de966f 2026-09-22 docs(roadmap): 登记TUI hub瘦身AB1-AB8流水（hub 4270->3785）
- 0a777f1 2026-09-22 refactor(tui): 模态动作dispatch分支下沉view
- 3c130ac 2026-09-22 refactor(tui): 鼠标事件整块下沉view
- d4ee27d 2026-09-22 refactor(tui): 视口内容与导航环整块下沉view
- 8ea4cd6 2026-09-22 refactor(tui): hover簇6件与视口首行下沉view
- 25313d5 2026-09-22 refactor(tui): 对话模态三分支整块下沉view
- 2742807 2026-09-22 refactor(tui): slash覆盖层与菜单整块下沉view
- 3efe0c0 2026-09-22 refactor(tui): 补全/计划/子代理/会话picker整块下沉view + 修合流后编译
- 2159d60 2026-09-22 merge: main合入tui-hub-slim，解3处冲突
- c7e9618 2026-09-22 refactor(tui): 复制与选中钳制小包装内联删除
- 0e77bfd 2026-09-22 refactor(tui): 跳转行与复制出口下沉export内联删除3包装
- 4438e75 2026-09-22 refactor(tui): hover槽几何与节点加粗下沉view
- 8bd807d 2026-09-22 refactor(tui): 小执行器包装内联删除下沉complete/input
- 4f4407e 2026-09-22 refactor(tui): 状态行整框与标题行Afford区下沉view/picker/state
- 3682783 2026-09-22 refactor(tui): 切换条与工作台竖边下沉view
- b7d4178 2026-09-22 refactor(tui): 侧栏四面板与todo列表整块下沉view
- 3ea9ae0 2026-09-22 refactor(tui): slash覆盖层与菜单首尾段下沉view
- 202f551 2026-09-22 refactor(tui): 悬停按钮绘制与终态直调下沉view
- 95c8ede 2026-09-22 refactor(tui): 整文替换与盒几何面下沉composer/export/input/view
- dd0ae3c 2026-09-22 refactor(tui): 滚轮锚定与复核记忆下沉view
- 26e3877 2026-09-22 refactor(tui): 编辑器输入与滚动悬停面下沉composer/view
- ae211ed 2026-09-22 refactor(tui): picker列表行块与对比进入态下沉view/state
- d13ddf5 2026-09-22 refactor(tui): 动作名表与同步面下沉export/input
- 83790ca 2026-09-22 refactor(tui): 搜索与对比段整块绘制下沉view
