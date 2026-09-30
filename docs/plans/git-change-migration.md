# git 变更随迁立项书——move 三段式（capture→apply→discard）capability 侦察

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 状态：**立项侦察完成（2026-08-26 刀 96）**——三家对照深读 + core 能力盘点 +
> code888 触点面自查 + v1 方向草案。本文档是变更随迁弧线的唯一入口；
> 后续实现刀按 §5 刀序推进并回填状态。
>
> 裁决（2026-09-08）：**已落地转正**——实现为 `session.migration`
> 三段式（capture/apply/discard 经 core `WorkdirPatchText/ApplyPatch`）+
> `MoveSessionWithChanges` + e2e-move-changes.py，本文件转档案保留设计过程。
> 上游依赖：多根模型（[multi-root-migration.md](./multi-root-migration.md)，K90–K95 已收官）
> ——move 只在同项目内发生，变更随迁是其可选增强，不是跨项目通道。

## 0. 背景与动机

K92 move 域操作 + K93/K94/K95 多根呈现与身份归一收官后，move 的用户旅程剩最后一块：
**会话从目录 A 迁到目录 B 时，A 里未提交的工作区变更（含 staged）是否跟过去**。
场景实例：主仓里改了一半代码，想把会话连同改动迁到 linked worktree 继续；
或同一项目下换个子目录深耕。没有随迁时 move 只搬会话档案，工作区变更留在原地——
用户须自己 `stash` / 手工搬运。opencode 把这一步产品化成 `moveChanges` 开关
（control-plane/move-session.ts），code888 对齐它即可闭环多根弧线的最后挂账。

## 1. 三家对照（深读结论）

### 1.1 opencode——三段式编排 + git CLI patch 管道（唯一完整实现，主锚）

**编排层**（control-plane/move-session.ts，148 行）：

1. `moveChanges := input.moveChanges && source.directory ≠ destination.directory`
   （显式开关；同目录不随迁）；
2. **capture（源）**：源非 git 仓 → `CaptureChangesError` 中止（move 不发生）；
   空 patch → 跳过 apply/discard（纯位置迁移）；
3. **apply（目标）**：patch 非空才做；目标非 git 仓 / 冲突 → `ApplyChangesError`，
   **中止且源保留**（capture 已做、discard 未做——源零损伤）；
4. 发布 `SessionEvent.Moved`（位置迁移的审计事实先落账）；
5. **discard（源）**：patch 非空才做；失败 → `ResetSourceChangesError`
   （**move 已完成、事件已发**——此错误是事后警告不是回滚）。

顺序的关键：**破坏性操作（discard 源）排在确认目标拿到变更之后**；
三个错误分型各自独立，调用方可以精确区分「没搬成」「搬成了源没清干净」。

**机制层**（core/src/git.ts Git.change，全部 spawn git CLI）：

- **capture** = `git diff --binary HEAD -- <scope>`（tracked 含 staged，--binary 保
  二进制可重放）⊕ `git ls-files --others --exclude-standard -z -- <scope>`
  （untracked，排除 gitignored）⊕ 逐 untracked 文件
  `git diff --binary --no-index -- /dev/null <file>` 造新增 patch
  （exit 0/1 都算成功——no-index 有差异返回 1）；拼接为 ChangeSet（纯 patch 文本）。
  scope = 会话目录相对仓根路径（仓根本身 → `.` 全仓）。
- **apply** = `git apply -`（stdin 喂 patch，cwd=目标）。git CLI apply **天然原子**
  （全有或全无，先整包校验再落盘）——这是其安全性的隐形支柱。
- **discard** = `git checkout [-- | HEAD --] <scope>`（index=preserve 用前者：
  只恢复工作区、index 的 staged 状态保留；reset 用后者：两者都重置）
  ⊕ `git clean -fd -- <scope>`（untracked=remove；**不带 -x，ignored 不动**）。

### 1.2 codex——无变更迁移概念（拒）

会话记录携带 cwd 元数据，resume_picker 提供两态软过滤（All/Cwd）；跨 cwd resume
直接换 cwd 打开，无 move、无变更搬运。检索 core/src 无 stash/apply-patch 的会话级
用法（turn_diff_tracker 是轮内 diff 展示，不同物）。借鉴点：无。

### 1.3 grok-build——无证据（如实录）

仓内未检索到会话跨目录迁移或工作区变更随迁机制（与其无会话 picker 一致，
K84/K89 已录两次，本刀第三次确证）。

### 1.4 对照裁决

采纳 opencode 全套语义（三段式顺序 + 三错误分型 + scope 相对化 + index=preserve/
untracked=remove 默认 + ignored 不动）；**实现载体不用 git CLI**——code888 底座
纪律（AGENTS.md §2）禁止旁路 shell，git 面一律走 nextpas.core（libgit2 绑定）。
由此产生一个 opencode 没有的问题：libgit2 `git_apply` **不具备 git CLI 的原子性**
（见 §4 R1），须自建安全网。

## 2. core 能力盘点（缺口表）

| # | 三段式需求 | core 现状 | 缺口与反哺量级 |
|---|---|---|---|
| 1 | tracked diff（vs HEAD，含 staged，scope 过滤） | `IGitRepositoryExt.DiffWorkingTreeEx('HEAD', Options.Paths)` ✅ 已有（M5+） | **零反哺**——Hunks（Header + 前缀行 ' '/'+'/'-'）足以拼 unified patch |
| 2 | untracked 清单（排 ignored） | `StatusEntries(IncludeUntracked)` ✅ 已有 | **零反哺**——gsWtNew 且非 gsIgnored |
| 3 | 新增文件 patch 构造 | 无（opencode 走 `/dev/null` no-index 技巧） | **code888 侧拼串**——unified 格式从字节直构，无需 git 面 |
| 4 | patch 应用 | ffi 仅 `GIT_EAPPLYFAIL` 错误码，**无 `git_apply` 绑定**（系统 libgit2 有符号，nm 实证） | **中**——ffi ~30 行 + binding 动态装订 + `IGitRepositoryExt.ApplyPatch` + 门测 |
| 5 | discard 恢复（pathspec checkout） | ffi 已有 `git_checkout_options`（含 `paths: git_strarray`），**无 `git_checkout_tree` 绑定** | **中**——ffi ~20 行 + `CheckoutPaths(ARef, APaths)`（FORCE + pathspec） |
| 6 | untracked 删除（clean -fd 等价） | 无 clean API；但 StatusEntries 可列 → fs 直删 | **零 core 反哺**——code888 侧 `RemoveAll`，ignored 天然不在清单 |
| 7 | 二进制变更表达 | `TGitDiffFile` 无 Binary 标志；无 GIT_DIFF_SHOW_BINARY/`git_patch_to_buf` 面 | **v1 不反哺**——检测到二进制 delta 即拒（R2），binary patch 列 v2 |

备选路径否决记录：

- **stash**：libgit2 无 stash API（refs 层手工构造过于裸）；且 stash 是全仓粒度，
  无法 scope 到会话目录；pop 与 index 交互语义复杂。opencode 也不用。
- **format-patch/bundle**：commit 级工具，不适用未提交工作区。
- **快照式 ChangeSet**（记完整文件字节、apply 直写）：无冲突检测，会**静默覆盖**
  目标目录同名未提交修改；patch 式上下文失配即明确报错，失败模式更诚实。否决。
- **HEAD blob 读**（快照式配套）：IGitRepository 无 blob 面——随方案否决不反哺。

## 3. 设计方向（v1 草案）

### 3.1 语义映射（对齐 opencode，逐条）

| opencode | code888 v1 |
|---|---|
| `moveChanges` 显式开关 | picker Ctrl+O 子模态增「随迁变更」toggle（K99）；默认关（现状行为零回归） |
| capture 失败 → CaptureChangesError | 同名分型（session 域枚举/异常，K98 定型） |
| 空 patch → 纯位置迁移 | 同（Diff 空 + 无 untracked → 走 K92 原路径） |
| apply 失败 → ApplyChangesError 中止源保留 | 同 + **目标 clean 前置守卫**（R1d） |
| Moved 事件先于 discard | K92 `RecordMoved`/重键序不变，discard 挂其后 |
| discard 失败 → ResetSourceChangesError 事后警告 | 同（桥层投影为瞬态提示，不回滚） |
| index=preserve / untracked=remove | 固定为此组合（v1 不暴露双参数——少即多） |
| `--binary` 二进制全支持 | **v1 拒绝**：delta 含二进制 → CaptureChangesError 明示「含二进制变更」（R2 挂账 v2） |

### 3.2 patch 文本管线（code888 侧拼装）

capture 产物 = 标准 unified patch 文本（ChangeSet = string）：

1. `DiffWorkingTreeEx('HEAD', [scope])` → 逐 File 拼头
   `diff --git a/<path> b/<path>` + index 行省略（git apply 不要求）+
   `--- a/<old>+++ b/<new>` + Hunk.Header + Hunk.Lines；
2. untracked 逐文件：fs 读字节 → 若含 NUL 字节判二进制（快速预筛，权威判定仍靠
   core delta 标志 v2）→ 否则按 unified 格式造 `--- /dev/null / +++ b/<path>` +
   `@@ -0,0 +1,N @@` + 全 '+' 行；
3. 拼接单文本。apply 直接喂 `ApplyPatch`。

### 3.3 安全网（opencode 免费得到、code888 必须自建的两层）

- **d 守卫层**：随迁开启时要求目标目录所在仓 `IsClean`（status 零条目）——
  干净目标上不存在「覆盖别人未提交修改」的可能面，冲突域直接消失；
  不满足 → ApplyChangesError 前置分型（DestinationDirty）。
- **c 补偿层**（纵深防御）：apply 前按 patch 触及清单 fs 快照目标侧现存文件字节，
  `ApplyPatch` 失败 → 逐文件还原（新增文件删除、既有文件写回）——
  libgit2 git_apply 非 CLI 原子（逐文件落盘），补偿事务兜住半写状态。
- discard 幂等性：checkout FORCE + 删除清单取自 capture 时点的 untracked 快照
  （而非 discard 时重扫——避免误删会话迁走后新出现的 untracked 文件）。

## 4. 风险与开放问题

- **R1 apply 原子性**：~~libgit2 `git_apply` 逐文件写入，中途失败留半写状态~~
  **K97 探针实证推翻**：多文件 patch 第二 delta 必撞场景下前序 delta **未落盘**
  ——`git_diff_from_buffer` 全 buffer 解析 + `git_apply` 整包校验语义与 git CLI
  一致（core test_git「ApplyPatch partial-failure probe」钉住该行为）。
  d 守卫（目标 clean 前置）保留——它防的是「覆盖目标未提交修改」这一语义面，
  与原子性正交；c 补偿回滚降级为纵深保险（K98 实现量减半）。
- **R2 二进制变更**：~~v1 检测即拒（capture 阶段，源零扰动）；binary patch 面需
  core 反哺 GIT_DIFF_SHOW_BINARY + git_patch_to_buf，列 v2 待需求驱动~~
  **✅ K101 清偿（2026-08-26）**——功能上线即需求事件（随迁最显眼失败模式=
  真实仓必有的二进制改动整体被拒）。core 反哺 worktree `feat/binary-patch-k101`
  （9e70a87dc）+ hotfix `fix/k101-patchtext-empty`（cb1cb832c，csize_t 零差下溢
  守卫）：GIT_DIFF_SHOW_BINARY(1<<30) + git_patch_to_buf 双分支装订 +
  `IGitRepositoryExt.WorkdirPatchText`（逐 delta patch_from_diff→patch_to_buf
  连缀，buf 按 size 取段）。code888 capture 的 tracked 拼装整体切换到该单源
  ——K98 手工拼装退役（其实现期自纠过三处 bug 的问题面消除）；untracked 二
  进制仍拒（无 delta 面，NUL 直读判定保留）；submodule 指针 delta 文本可表但
  apply 面未验证，失败经 apply-conflict 显式上抛=诚实。往返字节精确由 core
  门测 26→27 与 session 门测 K101 场景双向钉住；E2E 载荷加二进制改写。
- **R3 rename/typechange delta**：TGitDiff 有 gdsRenamed/gdsTypeChange——
  unified patch 表达 rename 需 `rename from/to` 头；v1 将这两类降格为
  delete+add 双 hunk 表达（git apply 语义等效），门测固化。
- **R4 大仓性能**：DiffWorkingTreeEx 带 Paths 过滤，diff 计算限定 scope；
  untracked 快照一次扫描；无全仓遍历。bench-check 常驻回归门已有。
- **R5 busy/绑定中 move**：沿 K93 桥层守卫（绑定中 v1 拒）不变——变更随迁
  不放宽任何既有守卫，只在通过后的路径上加段。
- Q1 toggle 形态：子模态内第二编辑行 vs 前缀旗标——✅ K99 定：Ctrl+T toggle + 标题 `[x]changes(ctrl+t)` 开态标记。
- Q2 协议事件：`session_moved` 是否加 changes 标志位——✅ K100 落地（可选字段仅真时写，缺省即 false，旧档读侧宽容）。

## 5. 分刀切片建议（刀序）

| 序 | 刀 | 内容 | 验收 | 状态 |
|---|---|---|---|---|
| 1 | K96 | 本立项书：三家对照 + 能力盘点 + 方向草案 | 文档评审 | **✅ 2026-08-26**（本文档） |
| 2 | K97 | core 反哺①：ffi `git_apply`/`git_diff_from_buffer` 绑定 + `IGitRepositoryExt.ApplyPatch`/`CheckoutPaths` + core 门测 | core test_git 套件 + **worktree 流程（规则 7 强制）** | **✅ 2026-08-26**——worktree `feat/git-apply-checkout-k97`（39f46491a）：binding 双分支装订（static/dyn）+ ffi GIT_APPLY_LOCATION_* + backend ApplyPatch（全 buffer 先解析后应用）/CheckoutPaths（peel tree+FORCE+pathspec）；门测 20→24（apply 落盘/冲突 raise/**R1 原子性探针：第二 delta 失败前序未写=整包校验实证，R1 悲观假设推翻**/checkout 恢复）HEAPTRC 净。侦察修正：立项书估的 git_checkout_tree 绑定其实已存在（CheckoutBranch 在用），实际反哺仅 apply 管线两符号——量级更小；待合并回 core main（main 有他仓未提交改动，按规则 7 停下确认中） |
| 3 | K98 | code888 三段式域函数（TChangeSnapshot/capture/apply/discard + d 守卫 + 错误三分型）+ 门测先行红 | session 门：真实临时仓直测 | **✅ 2026-08-26**——`CaptureChangeSnapshot`（DiffWorkingTreeEx('HEAD',[scope]) hunks 连缀 unified patch + StatusEntries(gsWtNew) 逐文件 /dev/null hunk；hunks 空=二进制/typechange 拒、NUL 预筛拒、非 git 拒）/`ApplyChangeSnapshot`（d 守卫=快照触及路径在目标侧有未提交状态即拒 apply-dirty + EGitError→ESessionOpFailed 转译）/`DiscardChangeSnapshot`（CheckoutPaths('HEAD',tracked) + untracked fs 直删，按 capture 时点清单）；实现期自纠三处：libgit2 Header 自带尾换行双换行、untracked 字节误当行拆、行数 off-by-one。辨别①′untracked 断链②′d 守卫断链确定性红恢复；test-session 49→**51**；c 补偿层未实装（K97 探针证原子性，降级纵深保险随 K99 视需要）|
| 4 | K99 | 编排接线：MoveSession 随迁变体 + 桥 toggle 出口 + picker Ctrl+O 子模态扩展 + pty E2E（改一半代码→带变更迁移→worktree 里继续） | tui 门 + pty E2E | **✅ 2026-08-26**——`MoveSessionWithChanges`（同目标跳三段→capture→apply→MoveSession（守卫拒→目标侧 discard 回滚）→源 discard 最后；EGitError 静默容错不回滚已成 move）；桥 `MoveSessionById` 四参随迁分支 + picker Ctrl+T toggle（标题 `[x]changes(ctrl+t)`）。E2E 揪出脚本自身 `\x14` 重复注入行（toggle 1→0 假象，产品输入层无罪）与 test-tui K93 mock 三参旧签名（补齐+新增开关断言组）；门测 test-session **52**（碰撞回滚场景：d 守卫拒二次随迁=守卫真实性实证）+ test-tui **120** + pty E2E 三轮全绿。多根 v2 收官；挂账 v2：binary patch / session_moved changes 标志位 / discard 失败可见性投影 |
| 5 | K100 | 迁移诚实性收尾：三态投影 + session_moved changes 审计 | session/tui 门 + pty E2E | **✅ 2026-08-26**——`TSessionMoveOutcome` 三态（smoMoved/smoMovedSourceDirty/smoFailed）；残留检测 = discard 后二次 capture 复检（git 面 raise 与 fs 面 DeleteFile 布尔静默同权诚实）；RecordMoved 可选 `"changes":true` 仅真时写（旧档读侧宽容）；UI 复用 SetCopyHint 前插段投影部分成功。test-session **53** / tui-session **94** / `make e2e-move-changes` 绿（脚本收编入仓）。辨别两轮红恢复（复检短路 / 标志漏传）|
| 6 | v2 | ~~binary patch（core GIT_DIFF_SHOW_BINARY + git_patch_to_buf 反哺）~~ | 另立 | **✅ K101 清偿 2026-08-26**（见 §4 R2 回填：core WorkdirPatchText 单源 + capture 切换 + untracked 二进制维持拒；session_moved changes 标志位 ✅ K100、discard 失败可见性 ✅ K100）——随迁弧线挂账全清 |

## 6. 结论

变更随迁的正确粒度是 opencode 已验证的三段式编排（capture→apply→Moved→discard，
破坏性最后）；code888 的差异全在实现载体——git CLI 换 libgit2 绑定，代价是失去
CLI apply 的免费原子性，以「目标 clean 前置守卫 + 补偿回滚」双层安全网偿还。
core 反哺集中在两个薄方法（ApplyPatch/CheckoutPaths，ffi 基建大半已在），
其余（patch 拼装、untracked 管理、错误分型、UX toggle）全部 code888 域内自足。
按 §5 刀序推进，每刀独立闭环可交付。
