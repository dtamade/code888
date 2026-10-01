> 合并注（2026-10-01 git 落地分支并入 main 时 relocated）：本文件原路径为 `docs/remediation.md`（git 专项单源，落定 commit 5dea04e）；并入时 main 侧 `docs/remediation.md` 为内核 Plan（2208 行，42 commits 演进），同路径双单源冲突。为保留双方有效内容，内核 Plan 留原路径，本 git 专项 Plan 迁至此路径，git 范围内仍为单源，主源声明以 ROADMAP 为准。

# git 变更管理彻底完成整改 Plan（现行单源 · 2026-10-01 实测修订版）

> 目标：彻底完成项目的 git 变更管理部分。范围：`workspace/git`（只读语义门面）+ `session.migration`（变更随迁三段式）+ `tools.git/tools.base`（工具面）+ `workspace.permission.gitrisk`（风险纯分类）+ `workspace/worktree*`、`workspace/restore`、`runtime.hosts/env`（git 薄消费方，只做接线收口，不扩业务）。
> 前任 `docs/remediation.md`（内核 N-series + TUI T-series，落定 `e8e6efd`）已经全部落地，历史以 `git log -- docs/remediation.md` 为准。本文件是 git 专项的新单源，执行只认本文件，进度只认 `docs/plans/ROADMAP.md`。
> 纪律：一次主攻一个 registry 模块（本 Plan 主模块恒为 `workspace/git`，先 CONTRACT 再实现再 `tests/workspace/git` 绿；`session.migration`、`tools` 为次模块，各刀主模块唯一）；core 反哺先 `git worktree add` 新 worktree，对方 main 干净才合，最后清理；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；关键设计沿 `docs/reference-codebases.md` 写借鉴/拒绝/理由，实现不 `uses` 对照仓；默认公网 LLM 不进 CI；门禁以脚本 exit code 为准。
> 对照仓版本锚点（本次实测）：`codex 92bc601ad`、`opencode b471c2b449`、`grok-build f0e3be11`（各仓 `git log --oneline -1` 实测；远端 CI 全貌 `[未验证]`）。
> 不确定项一律标 `[未验证]`，不得当事实。

## 0. 基线事实（2026-10-01 实测，本 Plan 证据底座）

- 本仓：HEAD `e8e6efd`（detached；主仓 `/home/dtamade/projects/code888 9e30559 [main]`），本 worktree `git status --porcelain` 为空（干净基线，实测）。现存 worktree 共 7 个（`git worktree list` 实测），本刀不代删分支/worktree。
- git 主文件（`wc -l` 实测）：`workspace.git 475` / `tools.git 113` / `permission.gitrisk 392` / `session.migration 677` / `worktree 2115` / `worktree.store 994` / `worktree.util 182` / `restore 170`。无 `*change*/*diff*/*commit*/*branch*/*stash*` 文件名 `.pas`（glob 实测 12 个 git/worktree/status 相关文件）。
- 公开边界：`workspace.git.IGitRepository{IsOpen,Path,Status,Diff,DiffEx,Blame,Log,IsClean,Close}` + `OpenRepository/OpenCoreRepository/GitDiscoverRepository/GitIsRepository/GitMainRoot/GitStatusKindToStr/FlagTo*Kind`（`src/code888.workspace.git.pas:55-96`）；工具侧平行 `IToolGitRepository{Status,Diff}` + `TToolGitStatusKind`（`src/code888.tools.base.pas:53-80`）；随迁 `TChangeSnapshot{Patch,TrackedPaths,UntrackedPaths}` + `Capture/Apply/Discard/MoveSession/MoveSessionWithChanges`（`src/code888.session.migration.pas:22-41`）。
- 底座合规：`src` 无真实 `uses Classes/SysUtils/Process`（grep 实测，命中全为注释）；`System.Length/Copy` 为编译器隐式单元，不算违规。`NEXTPAS_CORE.pin rev e50f4c6e date 2026-09-30`。注意：本 worktree 缺省 sibling `../nextPas/core` 不存在，裸 `make test-git` 即 `check-core FAILED`（实测 exit 1）；正确口令为 `NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-git`。
- 测试/基准：`tests/workspace/git/test_git.lpr 27 注册`（`grep T.Test( 27` 实测；focused-gate 宣称 31，差 4）；`test-workspace 55` / `test-worktree 53` / `store 8` / `util 5`。实测 `NEXTPAS_CORE=... make test-git` **27/0/0**、`test-workspace` + `test-worktree` **53/0/0**（含 worktree 全链）。bench 仅 `git.DiffEx.two-file` + `git.Blame.small`（`benchmarks/phase1/bench_phase1.lpr:143-165,606-607`），阈值 `scripts/bench-check.sh:46-47`（`12700/12650 µs` 上限表值；ROADMAP 旧文 20ms/15ms 已过期，以脚本为准）。
- core 现状（`/home/dtamade/projects/nextPas/core/src/nextpas.core.git.intf.pas` 实测）：`StatusEntries/Diff/DiffEx/DiffWorkingTree` 全部 `deprecated`（`use StatusDetailed/DiffWithOptions/DiffWorkingTreeEx`， Sunset 不早于 v3）；`StatusDetailed/DiffWorkingTreeEx/WorkdirPatchText/ApplyPatch/CheckoutPaths/Blame/RevWalk/IsClean` 俱全。本仓 `workspace.git` 仍调旧口（`StatusEntries:257` / `DiffWorkingTree:299`），有升级债。
- 文档：`docs/workspace/git/` 四件套齐全但部分过时（`README §5.2` 三缺口残留）；`session.migration` 缺四件套（写路径无主源）；`docs/plans/git-change-migration.md` 自声明档案（头注“执行入口只剩 remediation + ROADMAP”）；`docs/remediation.md` 旧版不管 git 语义（grep `migration` 仅 N5 名单一次）。
- 不确定项（不得当事实）：全量 `make test` 通过数本轮未重跑 `[未验证]`；S2 flock 是否真跨进程（未读到 `AcquireLock` 实现体）`[未验证]`；`IsClean` 默认 filter 与 Status filter 是否同口径 `[未验证]`；grok `rpc/git` 内容细节 `[未验证]`（仅文件名证据）。

## 1. 问题—根因—目标总表（全部有行级证据）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| G1 | `FlattenDiff` 丢文件边界：core `Files[].Hunks[]` 扁平为单一 `Hunks`（`workspace.git.pas:268-287`），`OldPath/NewPath/Status/Additions/Deletions` 丢失；`DiffEx` 路径过滤无法在门面归因，测试只以 hunk 数区分（`test_git TestDiffExOptions:543`） | 门面图省事扁平化 | 按文件分片的 `GitDiffFile` 一等结构 + 扁平 `Hunks` 保留为兼容视图（或 deprecated），文件名/状态可归因 | T2 |
| G2 | 调 deprecated core 口：`StatusEntries:257`、`DiffWorkingTree:299`（core 已 `deprecated use StatusDetailed/DiffWorkingTreeEx`，`git.intf.pas:91,96,131`）；`DiffEx` 仍走旧 `DiffEx` 而非 `DiffWithOptions` | M5 收口后未跟进 core  sunset | 全迁 `StatusDetailed/DiffWorkingTreeEx/DiffWithOptions`；旧口零调用（guard 锁定） | T2 |
| G3 | `IsClean` 不透明：`workspace.git.pas:375-379` 直委托 core（core `IsClean=Length(Status)=0`，`backend.pas:435-442`），与本模块 Status filter（`IncludeUntracked=True/Ignore=False:253-254`）是否同口径 `[未验证]`；测试仅 empty + untracked（`TestIsCleanEmpty:430/TestIsNotClean:447`），缺 staged-only/workdir-only/ignored-only 细分 | 语义委托无契约冻结 | `IsClean` 语义 CONTRACT 冻结（untracked 计入/ignored 不计入/staged 计入三句）+ 细分门测 | T3 |
| G4 | `Log` 吞错 + `Date` 恒空 + 错误无码：`RevWalk` 异常收口返空（`workspace.git.pas:354-361`，空历史与失败不可分）；`CommitDateStr` 恒返 `''`（`183-191`，自注反哺候选）；`ARCHITECTURE §7.5` 四分型（NotARepository/Closed/InvalidRef/Backend）实现仅消息串，无码/前缀断言（测试仅 `Message 非空:514`） | 失败面图省事收口 | 空仓返空与失败抛 `EGitError` 二分冻结 + `Date` 反哺或书面留空 + 错误码/前缀冻结（四分型可断言） | T3 |
| G5 | 工具面双轨 + 能力缺：`tools.base TToolGit*` 与 `workspace.git TGit*` 平行枚举/接口（`tools.base.pas:53-80` vs `workspace.git.pas:20-65`，8 状态串逐字一致）；`IToolGitRepository` 仅 `Status/Diff`，无 `DiffEx/Log/Blame/IsClean/Discover`；`ToolGitDiff` 只调 `Diff(Ref)`（`tools.git.pas:86`），无路径过滤/unified | 工具端口自立未委托门面 | 工具侧枚举/结构单源委托（workspace 侧为真源或书面二选一）+ 缺能力补透传或书面 defer（至少 `DiffEx` 裁决） | T4 |
| G6 | `GitMainRoot` CLI 旁路 + “唯一门面”失实：`RunIn(rev-parse --git-common-dir)`（`workspace.git.pas:439-450`，注释自证 core 句柄不透传 gitdir）；实现 `uses path/process/text+worktree.util:100-104` 与 CONTRACT §1 穷举（core.git 系 + base/exception）矛盾；`README §1`“唯一结构化门面” vs 写路径（`session.migration/runtime.hosts` 直调 core，不经门面） | core 缺 common-dir 原语 + 写路径另起炉灶 | CLI 消灭（下沉 core 发现原语）或书面保留 + CONTRACT `uses` 穷举订正 + “唯一门面”口径订正（读经门面/写经门面或书面分工） | T5 |
| G7 | `OpenCoreRepository` 泄漏 core 类型 + 多头直调：`OpenCoreRepository:401-409` 暴露 `core.git.IGitRepository`；`tui.runtimeport:635 Mgr.OpenRepository`、`tui.review:13 OpenCoreRepository→DiffWorkingTree`、`runtime.hosts:367`、`session.migration:191,374,528` 直调 core | 门面未收编随迁/装配路径 | 直调点逐个裁决（经门面/经 core 薄适配/书面保留），`tui.review/runtime.hosts` 走门面或书面理由；`OpenCoreRepository` 去留裁决（删或 lifecycle 装配专用） | T5 |
| G8 | 随迁三段式门面零覆盖 + 二进制不对称 + 一词两义：capture/apply/discard 在 `session.migration 677 行`（capture 宿主回填分支 `139-189`、apply 双引擎 `346-510`、discard `513-536`），git/worktree 门测零覆盖（仅 session 侧 + `e2e-move-changes`）；tracked 二进制走 `CBinPatchMark base64:69,248`，untracked 二进制直接拒（`299`）；`Apply`（worktree L1/L2/L3/three_way）vs `ApplyChangeSnapshot`（跨目录落盘 + d 守卫）无消歧互链 | 写路径落在 session 域无四件套 | `session.migration` 四件套新建 + capture/apply/discard 门测补齐 + 二进制对称裁决 + `Apply` 消歧互链 | T6 |
| G9 | 契约三处未冻结：`Close` 幂等四档“可选/允许/或”（`ARCHITECTURE §6` vs `README §3` vs `CONTRACT §3` vs `TC-EDGE-004`）；Commit ID 大小写三口径（`ARCHITECTURE §7.2` 十六进制 vs `README §2.4` 小写 vs `CONTRACT §3` 与 core 对齐）；`Apply` 消歧缺失（见 G8） | 措辞靠人工同步 | 三处 CONTRACT 唯一断言（Close 幂等 no-op；ID 小写 40hex；Apply 两义点名） | T1 |
| G10 | 文档主源缺失 + 过时：`session.migration` 无 CONTRACT/ARCHITECTURE/README/focused-gate；`git/README §5.2` 三缺口（Diff 空/Log 仅 HEAD/Date 空）与 M5 DONE 矛盾；focused-gate 宣称 31 vs 实际 27（缺 `TC-FUNC-008` 空 diff 等；`TC-INV/DEP 8` 项零机器门；`Discover/MainRoot` 无 TC 编号）；`remediation` 旧版不管 git vs 档案交执行权 contradiction | 收口后文档未联动 | 本 Plan 为主源 + `session.migration` 四件套 + git 四件套修订 + gate 矩阵补编号 | T1 |
| G11 | 进程无超时 + 大仓风险：`worktree.pas 12+ 处 RunIn` 无超时（prune/checkout/diff/show/merge-file:832/1070/1189/1218/1232/1336/1562/1638/1662/1938/1998）；`DoThreeWayMerge:1591` 逐文件 `show/show/merge-file` N×3 串行；L2 `git diff base..HEAD:1938` 全量无 scope；`guard df -B1` 第四列手解析（挂载点含空格即错 `[未验证]`） | CLI 兜底群无超时纪律 | `RunIn` 逐步迁 `Command.Timeout`（或 core 侧超时）+ 大仓 scope/上限熔断 + `df` 下沉或书面保留 | T7 |
| G12 | bench 仅两项：`DiffEx/Blame` 有（`bench_phase1:143-165`），`Status/IsClean/ApplyPatch/CheckoutPaths/WorkdirPatchText`/大仓无；阈值口径 ROADMAP 旧数（20/15ms）vs 脚本现值（12.7/12.65ms） | 回归停在只读两项 | bench 补 `Status/Apply/Checkout` 或书面 defer + 口径以 `bench-check.sh` 为准（ROADMAP 旧数订正为指向脚本） | T7 |
| G13 | 闭环缺环：“彻底完成”未定义 branch/commit/stash/push/merge/rebase 去留；现有仅 Status/Diff/DiffEx/Blame/Log/IsClean/Discover/MainRoot。codex 有 branch/merge_base/recent_commits，opencode 有 branch/defaultBranch/mergeBase/show/stats，快照 undo 独立 | 写操作禁区（CONTRACT 禁 merge/rebase/push）与“彻底”诉求冲突 | 闭环裁决书：只读 branch/commit 信息透出（core 已有则薄透）+ stash/push/merge/rebase 书面 defer（理由 + 触发条件），不 silently 塞写操作 | T8 |
| G14 | 重复未被守：`GitStatusKindToStr vs ToolGitStatusKindToStr`（8 串一致）、`TokenizeCommandLine vs ExecCommandPrincipal`（后者注释自认同语义）；`check-duplication.sh` 不覆盖 git/process 重复 | 门未覆盖 git/process | 重复单源化 + duplication 门加 git/process 规则（新增 `RunIn` 无超时即 warn 等） | T4/T7 |
| G15 | 性能暗坑：`FlattenDiff:276-287` 逐 hunk `SetLength(+1)`（N 次重分配）；`migration Apply:400-419` 行切分同样逐行增长；Status 每次全量无 in-flight 合并（codex `status.rs:20-79` 同仓合并可借鉴）；10MB patch 下行数组二次膨胀 | 正确性优先时欠的性能债 | 预分配 + 大 patch 熔断文档化 + in-flight 合并裁决（做或书面 defer） | T7 |

三仓借鉴落点（以表为准，路径见附录 A）：codex `operations.rs` 强制 `-c safe.bareRepository=explicit -c core.hooksPath=/dev/null` + `GIT_OPTIONAL_LOCKS=0` + 5s 超时 + 进程组杀死、`status.rs` 同仓 in-flight 合并、`apply.rs --check` 预检 + `--3way` + 三态解析、`worktree` 零 git 调用的 `commondir/gitdir` 回链、`fsmonitor` 三段判定；opencode `splitGitPatch/batchPatches` 整包优先 + 单文件补齐 + 超限占位 + 累计熔断（10MB cap）、`Vcs.status` NUL 切分 + `added` 补 `statUntracked`、snapshot 隔离 `--git-dir` + `alternates` 播种 + `:(top,literal)+pathspec-file-nul` + `check-ignore` 先行、`revert` 按 hash 分组批量 `checkout` + 失败逐文件回退、worktree `reset` 终态 porcelain 必须为空；grok `exec_risk.rs SAFE_GIT_SUBCOMMANDS 21 + GIT_QUERY_UNSAFE_OPTIONS + 唯一缩写前缀 + git grep -O 特判 + -C 词法链 + config 条目判定`（本仓 `gitrisk.pas` 已对齐 21/5/-C，差距在 `-c/--config-env/--git-dir/--work-tree` 全局扫描覆盖度与 `-C<dir>` 附加形，见 T5 复核）。
拒绝项保持：codex baseline 删 `.git` 重建单提交（用户仓破坏性，拒）、status 只返 bool（文件级清单不可丢，拒）、opencode `Vcs.apply` 只看 exit code（冲突归因弱于 codex 三态，拒）、grok 每 session 线程与 fail-open（拒）；`baseline` 内部草稿仓思想仅限非用户仓。

优先级（收益×风险排序）：T0 基线 > T1 文档主源（防返工）> T2 分片+新 API（错误引用不可逆先行）> T3 语义硬化（IsClean/Log/错误码）> T4 工具收敛（与 T2 并行）> T5 发现/直调（与 T6 并行）> T6 随迁硬化 > T7 进程/bench/性能 > T8 闭环裁决 > T9 总验收。

## 2. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  T0 基线审计 —— 无前置，低风险，全后续的前置
  → Wave 1  T1 文档主源 —— 前置 T0；措辞锁定，后续 CONTRACT 改字以此为准
  → Wave 2  T2（workspace/git 分片+新API） + T4（tools 收敛）并行 —— 前置 T1；不同文件 + 文档章节锁（T2 git 章、T4 tools 章）
  → Wave 3  T3 语义硬化单刀串行 —— 前置 T2（同文件 workspace.git.pas，先分片后语义，避免 diff 污染）
  → Wave 4  T5（发现/直调） + T6（随迁）并行 —— 前置 T3（T6 d-守卫依赖 IsClean 冻结；T5 与 T6 文件不重叠）
  → Wave 5  T7 进程/bench/性能单刀 —— 前置 T3（bench 以冻结语义为准）
  → Wave 6  T8 闭环裁决单刀 —— 前置 T2–T7（需稳定门面才能定闭环）
  → Wave 7  T9 总验收
```

排序理由：审计与文档先行防返工；分片与单源先行因错误引用不可逆；语义硬化在分片之后因同文件串行；随迁在 IsClean 冻结之后因 d-守卫是门输入；bench 在语义稳定之后；闭环裁决最后因需全量事实；验收收尾。
单模块纪律：每刀主模块唯一；跨模块只允许薄装配（接线/快照同步/文面同步），禁止业务逻辑外溢；T5 的 restore/tui/runtime 触点均为只读消费或删除转发。

## 3. 任务明细（问题→整改任务→验收标准）

### T0 存量基线审计（前置：无；主模块：无，读+记）

- 问题：G1–G15 行级证据需冻结，否则新刀与现状冲突。
- 根因：连续收 khẩu 后无“现状清单”，allowlist 与实现脱节。
- 目标形态：一份审计表：每 ID → 现状（文件:行）/本 Plan 任务号/门状态。
- 整改方案：只读；`wc -l` + `grep -n` + `NEXTPAS_CORE=... make test-git` 留痕；输出本文件 §0 定稿 + ROADMAP §8 只增一行审计行（不改旧正文）。
- 涉及范围：docs 只增审计行；不碰 src/tests。
- API/架构调整：无。
- 实现顺序：Wave 0 首刀。
- 前置依赖：无。
- 测试与验证：`NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-git` 27/0/0 + `git worktree list` + `git status --porcelain` 空 + `grep -c T.Test tests/workspace/git/test_git.lpr` 复核 27。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：§1 全行有去向；审计行进 ROADMAP §8。

### T1 文档主源与契约冻结（前置：T0；主模块：docs）

- 问题：G9/G10。
- 根因：状态只在 ROADMAP 更新，周边文档未联动；措辞靠人工同步。
- 目标形态：本 Plan 为主源；`session.migration` 四件套新建；git 四件套修订；gate 矩阵补编号；三处措辞唯一断言。
- 整改方案：
  1. 新建 `docs/session-migration/{README,CONTRACT,ARCHITECTURE}.md` + `docs/session-migration/tests/focused-gate.md`（若目录规范要求挂 `docs/session/` 下则等价落盘，本刀定位置；内容：三段式顺序 + 三错误分型 + scope 相对化 + index=preserve/untracked=remove + ignored 不动 + 10MB 熔断 + 二进制对称裁决引用 T6）。
  2. 修订 `docs/workspace/git/{CONTRACT,ARCHITECTURE,README}.md`：`Close` 冻结为幂等 no-op（第二次 no-op 不抛）；Commit ID 冻结为小写 40hex（与 core 对齐）；`Apply` 两义消歧互链（worktree Apply vs ApplyChangeSnapshot，各指对方主源）；`README §5.2` 过时三行删除（Diff 空/Log 仅 HEAD/Date 空已收口）；`CONTRACT §1 uses` 穷举订正（含 `path/process/text/worktree.util` 现状或 T5 消 CLI 后回退，二选一如实写）。
  3. 修订 `docs/workspace/git/tests/focused-gate.md`：补 `TC-FUNC-008`（干净树空 hunks）、`TC-FUNC-011/012`（Discover/MainRoot）、`TC-INV/DEP` 机器门编号（或书面“由 check-modules 覆盖+抽查命令”，不悬空）。
- 涉及范围：docs；不碰 src/tests。
- API/架构调整：无（文字冻结先行，实现后刀跟进）。
- 实现顺序：Wave 1，T0 之后。
- 前置依赖：T0。
- 测试与验证：`make docs-check` 绿；`grep -rn "Diff 空 hunks.*返回空" docs/workspace/git/README.md` 零命中；gate 矩阵行数 = 实现用例数 + 书面覆盖项（每行有去向）。
- 性能要求：无。
- 兼容性/迁移影响：纯文档；外部引用链接保持（只改字不改名）。
- 完成标准：G9 三处唯一断言落字；G10 四件套存在且 `docs-check` 绿。

### T2 门面分片与新 API（前置：T1；主模块：workspace/git）

- 问题：G1/G2。
- 根因：扁平化图省事；M5 后未跟进 core sunset。
- 目标形态：`GitDiffFile{OldPath,NewPath,Status,Additions,Deletions,Hunks}` 一等分片 + 扁平 `Hunks` 保留为兼容视图；全迁 `StatusDetailed/DiffWorkingTreeEx/DiffWithOptions`；旧口零调用。
- 整改方案：
  1. `src/code888.workspace.git.pas` 增 `TGitDiffFile/TGitDiffFiles`（字段对齐 core `TGitDiffFile`，只取展示必需子集，不泄漏 libgit2 类型）；`TGitDiff` 增 `Files` 数组并保留 `Hunks` 为扁平兼容视图（新代码用 `Files`，旧调用点逐步迁；`FlattenDiff` 改预分配 `SetLength(Len)` 单次分配，消逐个 +1）。
  2. `Status` 改 `StatusDetailed`、`Diff` 改 `DiffWorkingTreeEx`、`DiffEx` 改 `DiffWithOptions`（`AUnified<0` 保持默认 3；`APaths` 空 = 不过滤）；`scripts/check-modules.sh` 加 guard（新增 `StatusEntries(/DiffWorkingTree(` 旧口即红，注释/compat 除外）。
  3. `docs/workspace/git/CONTRACT.md` 同步分片形状与新口声明；`tools` 侧暂不动（T4 接）。
- 涉及范围：`src/code888.workspace.git.pas` + CONTRACT + 门测 + guard 脚本。
- API/架构调整：只增不删（新增 `Files` + 新口委托；旧扁平 `Hunks` 保留一版，删版号走 `REMOVAL_IN` 书面）。
- 实现顺序：Wave 2，与 T4 并行（不同文件；文档章节锁：T2 只写 git 章）。
- 前置依赖：T1（措辞符合 T1 口径）。
- 测试与验证：`NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-git` 绿 + 新增分片门测（两文件 diff 归因到文件 + 空 diff `Files` 为空不崩）+ guard 故意引用旧口即红。
- 性能要求：`bench-check` 统一句（阈值见 `scripts/bench-check.sh`，零改动）。
- 兼容性/迁移影响：旧 `Hunks` 视图保留，调用点零改；新代码用 `Files`。
- 完成标准：G1 分片可归因门测绿；G2 旧口全仓零调用（guard 绿）。

### T3 语义硬化（前置：T2；主模块：workspace/git）

- 问题：G3/G4（+ G9 落地）。
- 根因：失败面图省事收口；语义委托无契约。
- 目标形态：`IsClean` 三句冻结；`Log` 空/错二分冻结；`Date` 反哺或书面留空；错误四分型可断言；`Close` 幂等与 ID 小写按 T1 落地。
- 整改方案：
  1. `IsClean` CONTRACT 冻结：untracked 计入 dirty、ignored 不计入、staged 计入；实现核对 core 默认 filter 是否同口径（同则注记，不同则显式组装 filter，不猜测，实测为准）。
  2. `Log`：`ACount<=0` 返空保持；空仓无 HEAD 返空保持；其余 `RevWalk` 异常转 `EGitError`（空与错可分）；`Date` 走 core 时间面（若 core 有则委托并补 `uses` 登记 + registry/bridge 同步；若无则 CONTRACT 书面留空 + 反哺队列，不在仓内第二套格式化）。
  3. 错误码：`EGitError` 消息前缀冻结（`not-a-repository/closed/invalid-ref/backend` 四前缀或枚举码二选一，本刀定一种）+ 门测逐种一例。
  4. 门测补 `TC-FUNC-008`（干净树空 hunks）、IsClean 三细分（staged-only/workdir-only/ignored-only）、Log 多提交顺序/截断、`DiffEx` 非法 ref 对。
- 涉及范围：`src/code888.workspace.git.pas` + CONTRACT + 门测。
- API/架构调整：新增错误前缀/查询过程只增不改；`Close` 幂等 no-op 按 T1 落地。
- 实现顺序：Wave 3 单刀串行（与 T2 同文件，先分片后语义）。
- 前置依赖：T2。
- 测试与验证：`NEXTPAS_CORE=... make test-git` 绿（含新增 ≥5 有名单）；`Log` 空/错二分门测绿；四分型逐种绿。
- 性能要求：bench 统一句。
- 兼容性/迁移影响：`Log` 失败由静默空数组收紧为抛错（CONTRACT 写明过渡版号；调用方 `session.migration/runtime.hosts` 复核 fallback）。
- 完成标准：G3 三细分绿；G4 二分 + 前缀绿；G9 落地。

### T4 工具收敛（前置：T1；主模块：tools）

- 问题：G5/G14（工具侧）。
- 根因：工具端口自立；门未覆盖重复。
- 目标形态：工具侧枚举/结构单源委托；缺能力裁决（`DiffEx` 至少书面去向）；`check-duplication` 覆盖 git 工具重复。
- 整改方案：
  1. `src/code888.tools.base.pas` 的 `TToolGitStatusKind/TToolGitDiffHunk` 委托 `workspace.git` 真源（二选一：工具侧一行转发保留别名，或 workspace 侧为真源；本刀裁决并落 CONTRACT，调用点零改动，别名透明）。
  2. `IToolGitRepository` 缺能力裁决：`DiffEx`（路径过滤 + unified）透传或书面 defer（defer 须有理由 + 触发条件）；`Log/Blame/IsClean` 同理逐项裁决，不悬空。
  3. `scripts/check-duplication.sh` 加 git 工具重复规则（新增平行枚举即红）。
- 涉及范围：`src/code888.tools.base.pas` + `src/code888.tools.git.pas` + CONTRACT + 门脚本 + 门测。
- API/架构调整：只做委托/转发，不改工具 JSON 形状（`{path,index,workdir}` / hunk 六字段保持）。
- 实现顺序：Wave 2，与 T2 并行（不同文件；文档章节锁：T4 只写 tools 章）。
- 前置依赖：T1。
- 测试与验证：`NEXTPAS_CORE=... make test-tools test-git` 绿 + 等价覆盖门测（新旧对照各一例）+ guard 故意新增平行枚举即红。
- 性能要求：inline 零开销保持。
- 兼容性/迁移影响：调用点零改（别名透明）；JSON 形状不变。
- 完成标准：G5 每项有去向（透传/书面）；G14 工具侧重复清零且 guard 绿。

### T5 发现面与直调收口（前置：T3；主模块：workspace/git；restore/tui/runtime 薄装配豁免）

- 问题：G6/G7。
- 根因：core 缺 common-dir 原语；门面未收编装配路径。
- 目标形态：CLI 消灭或书面保留 + `uses` 穷举如实 + “唯一门面”口径订正 + 直调点逐个裁决。
- 整改方案：
  1. `GitMainRoot`：首选下沉 core（`common-dir/discover` 原语，若 core 无则开 worktree 反哺排队，不在仓内第二套实现；本刀先给裁决书 + 熔断：CLI 保留须满足“linked worktree 回归实证 + fail-soft + 超时”，否则删）；`CONTRACT §1 uses` 按实际订正。
  2. 直调裁决表（逐点去向删/经门面/书面保留）：`tui.runtimeport:635`、`tui.review:13`、`runtime.hosts:367`、`session.migration:191,374,528`、`restore:59,157`；`OpenCoreRepository` 去留裁决（删或仅 lifecycle 装配专用 + `check-modules` 门禁 cli 不得直连 core.git 保持）。
  3. `gitrisk -C/-c/--config-env/--git-dir/--work-tree` 覆盖度复核（对照 grok `exec_risk.rs:234-443`，缺口补谓词 + 门测，不扩 IO）。
- 涉及范围：`src/code888.workspace.git.pas` + `restore/worktree.util` + tui/runtime/session 薄装配（仅删转发放行，禁业务逻辑）+ guard + CONTRACT + 门测。
- API/架构调整：删除只删纯透传/旁路；保留者 CONTRACT 注明理由 + 删版号。
- 实现顺序：Wave 4，与 T6 并行（不同文件）。
- 前置依赖：T3（语义冻结后收口）。
- 测试与验证：`NEXTPAS_CORE=... make test-git test-workspace test-permission` 绿 + linked worktree 回归（`test_git TestGitMainRoot` 现有）+ guard 直调复查绿 + `grep -rn "workspace\.git" src/code888.tui.session.pas` 零检出 + 桥面 `DiffQuery/RepoDiscover` 只读复用抽查。
- 性能要求：发现面 bench 统一句（若有）。
- 兼容性/迁移影响：调用点零改或别名透明；CLI 删除走删版号。
- 完成标准：G6/G7 每点有去向（删/经门面/书面）；`uses` 穷举与实现一致；TUI 消费只经桥内 `IWorkspaceRead.DiffQuery/RepoDiscover` 只读面，会话核 `uses workspace.git` 零检出。

### T6 随迁硬化（前置：T3；主模块：session；workspace/git 只读复用）

- 问题：G8。
- 根因：写路径无四件套；门测只在 session 侧。
- 目标形态：四件套 + 三段式门测补齐 + 二进制对称 + 消歧互链 + E2E 保留。
- 整改方案：
  1. 四件套落盘（T1 已立骨架，本刀填实现细节：capture scope 相对化 + 宿主回填守卫 + 10MB 熔断 + d-守卫 + discard 取 capture 时点清单）。
  2. 门测补：capture（tracked scope/untracked 清单/空 patch）、apply（目标 dirty 前置拒 + 冲突显式错）、discard（checkout + untracked 直删 + 清单外新文件不动）、二进制对称（tracked/untracked 同策略，拒或 base64 二选一，本刀定一种并全链一致）。
  3. `Apply` 消歧：两处 CONTRACT 互链（一句点名对方主源）。
  4. `scripts/e2e_move_changes.py` 保留并纳入重门（已在 `test-full` 外，现为 `e2e-move-changes` 独立目标；本刀确认接线不丢）。
- 涉及范围：`src/code888.session.migration.pas` + 四件套 + `tests/session/` 门测 + E2E。
- API/架构调整：`TChangeSnapshot` 形状不变（加字段只增不改）；错误分型沿用 `ESessionOpFailed` 前缀（`capture/apply/apply-dirty/apply-conflict/discard`）。
- 实现顺序：Wave 4，与 T5 并行。
- 前置依赖：T3（d-守卫依赖 IsClean 冻结）。
- 测试与验证：`NEXTPAS_CORE=... make test-session`（随迁场景）绿 + `make e2e-move-changes` 绿 + 辨别红恢复（断链确定性红各一轮）+ `NEXTPAS_CORE=... make test-tui` 绿（含 `test_review` 复核接线用例）。
- 性能要求：10MB 熔断保持；大 patch 行切分预分配（见 T7）。
- 兼容性/迁移影响：二进制策略收紧走两阶段（先告警后拒绝/全量，CONTRACT 写明版号）。
- 完成标准：G8 门测 + E2E 双绿；消歧互链存在；TUI 复核接线谓词绿（`tui.review` 保持纯状态机，副作用留调用方；关闭性决策对未接受 hunks 经 `ApplyPatch(reverse)` 恢复；空差异与行帽 `kReviewMaxRows/kReviewMaxPreview` 各一例）。

### T7 进程纪律与性能门（前置：T3；主模块：workspace/worktree + benchmarks/scripts 测试面）

- 问题：G11/G12/G14（进程侧）/G15。
- 根因：CLI 兜底无超时纪律；回归停在只读两项。
- 目标形态：`RunIn` 迁超时 + 大仓熔断 + bench 补齐 + 重分配消除 + duplication 门覆盖。
- 整改方案：
  1. `worktree.pas` 内 CLI 兜底群逐点加超时（沿 `core.process Command.Timeout`，超时/输出帽/杀组三件；`rev-parse/show/merge-file/diff/prune` 一个不漏，或书面“core 侧加超时”排队）。
  2. 大仓：L2 全量加 scope/上限（沿 `DiffWorkingTreeEx Paths` + 10MB 熔断同族）；`DoThreeWayMerge` N×3 串行加批/上限或书面 defer（defer 须有触发条件）。
  3. bench：补 `Status/ApplyPatch/CheckoutPaths` 或书面 defer（defer 裁决书）；口径以 `bench-check.sh` 为准，ROADMAP 旧数改为指向脚本。
  4. 性能：`FlattenDiff` + `migration Apply` 行切分改预分配；Status in-flight 合并裁决（做或书面 defer，defer 理由参照 codex 去重语义）。
  5. `check-duplication.sh` 加 git/process 规则（新增无超时 `RunIn` 即 warn；新增平行 git 枚举即红）。
  6. `guard df` 下沉 core 或书面保留（挂载点空格问题如实注记）。
- 涉及范围：`src/code888.workspace.worktree.pas` + `guard/util` + `benchmarks/phase1` + `scripts/bench-check.sh` + Makefile 接线 + CONTRACT/PERFORMANCE 同步。
- API/架构调整：无公开 API 变更（测试/基准/内部执行面为主）。
- 实现顺序：Wave 5 单刀。
- 前置依赖：T3。
- 测试与验证：`NEXTPAS_CORE=... make test-worktree` 绿 + `make bench-check` 绿 + 超时探针（fake hang 2s 收束）+ duplication 故意新增即红/warn。
- 性能要求：阈值零改动纪律（改阈值须 bench 实测 + PERFORMANCE 留痕）。
- 兼容性/迁移影响：零行为变更（超时只换执行位置，不换语义；超时值 CONTRACT 定）。
- 完成标准：G11/G12/G15 门测/场景/实测三绿或书面 defer（无悬空）。

### T8 闭环裁决（前置：T2–T7；主模块：docs；实现薄透传豁免）

- 问题：G13。
- 根因：写禁区与“彻底”诉求冲突未裁决。
- 目标形态：闭环裁决书 + 只读透出 + 写操作书面 defer。
- 整改方案：
  1. 裁决书落 `docs/workspace/git/CONTRACT.md`（或附录）：`status→diff shards(按文件分片+capped)→commit信息→branch信息→stash/push/merge/rebase` 逐项去向。
  2. 只读透出（core 已有则薄透，不新增 FFI）：branch 信息（当前分支/默认分支回退链对齐 codex 三级 + opencode 顺序二选一）+ commit 信息（`Log` 已有，不足补 `show` 只读）；core 无则反哺排队，不在仓内自写。
  3. 写操作（commit/stash/push/merge/rebase/智能提交/自动 stash）书面 defer（理由：门面只读不变量 + worktree lifecycle 归属 + 触发条件），不得 silently 塞进 Status。
- 涉及范围：docs + 薄透传（如有）+ 门测。
- API/架构调整：新增只读查询过程（只增不改）；写操作零新增。
- 实现顺序：Wave 6 单刀。
- 前置依赖：T2–T7 全部完成标准达成。
- 测试与验证：裁决书每项有去向；只读透出门测绿；defer 项有触发条件。
- 性能要求：bench 统一句。
- 兼容性/迁移影响：零默认行为变更（新读面只增候选，不改旧语义）。
- 完成标准：G13 无悬空（透传或 defer 书面）。

### T9 总验收（前置：T0–T8；主模块：无，全仓只读验证）

- 问题：全 Plan 落地确认。
- 根因：不适用（验收刀）。
- 目标形态：§5 矩阵全绿；ROADMAP §8 同步；工作区可说明。
- 整改方案（按序执行，任一步红即停）：见 §6 执行口令。
- 涉及范围：全仓只读验证 + 文档同步。
- API/架构调整：无。
- 实现顺序：最后。
- 前置依赖：T0–T8 全部完成标准达成。
- 测试与验证：本刀即验证（命令与通过数留痕：通过/失败/跳过）+ TUI 专项：`test_review` 空态/截帽/失败收敛各一例 + 桥面 `DiffQuery/RepoDiscover` 失败收敛抽查。
- 性能要求：bench 全绿。
- 兼容性/迁移影响：本刀只验证。
- 完成标准：8 步全绿 + 矩阵无红（含 TUI 两行） + 工作区可说明。

## 4. 依赖与风险登记

| 风险 | 影响任务 | 缓解 |
|------|----------|------|
| core 反哺 worktree 长期不合，基线漂移 | T3/T5/T8 | 一次一 worktree；合前查 main 干净；即用即删；漂移先停后问（AGENTS §7） |
| 同文件串行被并行破坏（workspace.git.pas） | T2/T3/T5 | T2→T3→T5 全串行，不同刀禁止同文件并行；T4/T6 只碰各自文件 |
| CONTRACT 并发互踩 | T2/T4/T6 | 章节锁（T2 git 章、T4 tools 章、T6 session 章）；措辞符合 T1 口径 |
| Log 收紧误伤调用方 | T3 | 先 grep 全仓 `Log(` 调用方；CONTRACT 写过渡版号；session/runtime fallback 复核 |
| 垫片/别名删除误伤 | T4/T5 | 先 grep 全仓调用方；删转发前门测绿；`REMOVAL_IN` 版本书面 |
| 文档多头回潮 | T1 | 本文件 + ROADMAP 双单源；余档顶部档案声明 + `docs-check` 链接门 |
| 性能门误报（共享机负载） | T7 | `bench-repeat.sh` 3 轮取最优；阈值零改动纪律 |
| 二进制策略收紧引发随迁失败面扩大 | T6 | 两阶段版号；先告警后拒绝；E2E 载荷覆盖二进制改写 |

## 5. 覆盖矩阵（问题→任务→验收标准）

| 问题 | 任务 | 验收标准 |
|------|------|----------|
| G1 分片丢失 | T2 | 两文件 diff 归因门测绿；空 diff `Files` 为空不崩；guard 绿 |
| G2 旧口 | T2 | 全仓旧口零调用；`test-git` 绿；guard 故意引用即红 |
| G3 IsClean | T3 | staged/workdir/ignored 三细分绿；语义三句落字 |
| G4 Log/Date/错误码 | T3 | 空/错二分绿；Date 委托或书面；四分型逐种绿 |
| G5 工具双轨 | T4 | 枚举单源门测绿；DiffEx 去向书面；duplication 绿 |
| G6 CLI/口径 | T5 | CLI 消灭或书面保留；`uses` 穷举与实现一致；linked 回归绿 |
| G7 直调 | T5 | 直调表每点有去向；`OpenCoreRepository` 去留裁决；三门测绿 |
| G8 随迁 | T6 | capture/apply/discard 门测绿；二进制对称；E2E 绿；消歧互链 |
| G9 措辞 | T1 | Close 幂等/ID 小写/Apply 消歧三句落字 |
| G10 主源 | T1 | migration 四件套存在；README 过时清零；gate 编号补齐；`docs-check` 绿 |
| G11 进程 | T7 | 超时探针绿；scope/上限绿或书面；`test-worktree` 绿 |
| G12 bench | T7 | bench 补齐或 defer 裁决书；口径以脚本为准；`bench-check` 绿 |
| G13 闭环 | T8 | 裁决书无悬空；只读透出绿或反哺排队；写操作 defer 书面 |
| G14 重复门 | T4/T7 | 工具/进程重复各有 guard；故意新增即红/warn |
| G15 性能 | T7 | 预分配绿；in-flight 裁决书面；bench 零回归 |
| TUI 发现/差异只读 | T5 | 只经 `IWorkspaceRead.DiffQuery/RepoDiscover`；会话核零检出 |
| TUI 复核接线 | T6 | 纯状态机；reverse 恢复；空态/截帽各一例 |

TUI 消费映射（只指不抄，细节以 TUI 文档为准）：复核语义见 `docs/tui/CONTRACT.md §4.1`，变更页见 `docs/tui/RIGHT-TABS.md §3.2/§4`，桥面约束见 `docs/tui/ARCHITECTURE.md §6`；本文件只锁定验收谓词，不复制交互与布局细节。

## 6. 最终验收流程（与 T9 一致，此处为执行口令）

```sh
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-git test-workspace test-worktree test-session test-permission test-tools
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-tui
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make e2e-move-changes
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写 §5 对应行（格式：门测命令 + 通过数 + 日期）；全绿后同步 ROADMAP §8 与本文件状态，作者显式授权后提交（`feat(git): …`）。worktree/分支删除等待用户确认，不自行执行 `git worktree remove`。

## 附录 A 三仓锚点（路径:行，引用不搬运）

- codex：`codex-rs/git-utils/src/operations.rs:110-151` 强制 `-c safe.bareRepository=explicit -c core.hooksPath`；`status.rs:20-79` 同仓 in-flight 合并；`info.rs:89-92` `tokio::join!` 并行采集、`164-294` URL 净化、`306-351 recent_commits`、`355-369,531-706` diff-to-remote 最近基线、`413-429` 5s 超时 + `GIT_OPTIONAL_LOCKS=0`；`apply.rs:42-123` `--check` 预检 + `--3way` + `353-595` 三态解析；`branch.rs:66-118` merge_base 上游感知；`worktree.rs:36-178` 零 git 调用的 `commondir/gitdir` 回链；`worktree/src/lib.rs:62-167` 托管创建/五重 list 校验；`fsmonitor.rs:40-120` 三段判定。
- opencode：`packages/opencode/src/git/index.ts:75-92` Git Service、`93-99 kind()`、`177-194 defaultBranch`、`216-225` NUL 切分、`729-850` capture/apply/discard；`packages/opencode/src/project/vcs.ts:1-13,96-199` 分片四段 + `208-210` 三并发 + `312-314` 双并发 + `373-399` 双 mode；`packages/opencode/src/snapshot/index.ts:66-200` 隔离 `--git-dir` + `alternates` + `400-526` 按 hash 分组批量 checkout；`packages/opencode/src/worktree/index.ts:215-229,386-449,524-610` 两阶段创建/删除/终态 porcelain 验收；`packages/opencode/src/session/revert.ts:38-89` 消息级 undo；`packages/core/src/control-plane/move-session.ts` 三段式 + 三错误分型。
- grok-build：`crates/codegen/xai-grok-workspace/src/permission/exec_risk.rs:234-443` 21 动词 + 危险选项 + 缩写前缀 + `-C` 词法链 + config 条目判定（本仓 `gitrisk.pas:145-159,161-177,224-230,359-390` 已对齐，差距在全局扫描覆盖度）；`xai-fast-worktree/src/{overlay/snapshot,git/safety,git/checkout}` 隔离快照面 `[未验证细节]`；`xai-grok-workspace-types/src/rpc/{git,worktree}.rs` 传输面 `[未验证细节]`。
- 本仓冻结：`docs/nextpas-core-bridge.md §4-§5` + `docs/module-registry.md §1` 分层；`git.intf.pas:91,96,121,126,131` sunset；K97 原子性探针（整包校验）+ K101 `WorkdirPatchText` 单源。

## 附录 B 审查记录（3 轮 + 并发优化，落盘前已执行，受影响部分已修复）

- 完整性审查：§1 G1–G15 逐行对 §3/§5，初稿遗漏 G14 duplication 门与 G15 预分配，已补入 T4/T7；G13 初稿只写“补 branch”，已收敛为“裁决书 + 只读透传 + 写 defer”（防 silently 塞写操作）；T0–T9 无遗漏依赖；§5 每行有谓词。
- 一致性审查：初稿 T3/T5 同文件并行冲突（同改 `workspace.git.pas`），已改为 T2→T3→T5 全串行，T5/T6 并行（不同文件）；初稿 T6 在 T3 之前有 d-守卫输入未冻结，已调为 Wave 4（T3 之后）；初稿 bench 在语义前，已调为 Wave 5；过度设计项（自写 commit/stash/push、全量 LSP 式符号面、第二套 test/bench 框架）已压为书面 defer + 反哺排队，不在本 Plan 实现。
- 可执行性审查：每刀修改对象精确到文件:行或单元名；验证命令均为 Makefile/scripts 现存目标（含 `NEXTPAS_CORE` 必备前缀，裸 make 必红已在 §0 注记）；完成标准均为可断言谓词（门测名单 + guard/场景数）；T7/T8 defer 分支有裁决书验收，避免无法验收。
- 并发优化：Wave 2 两刀并行（workspace/git vs tools，不同文件）+ Wave 4 两刀并行（发现 vs 随迁，不同文件）；Wave 0/1/3/5/6/7 全串行；并发度 2，读多写少，写任务窄并发。主仓直写需确认，core 反哺 worktree 隔离（T3/T5/T8 按需新开）。
