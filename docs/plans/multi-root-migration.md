# 多根模型立项书——会话跨根迁移（move）前置设计侦察

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 状态：**立项侦察完成（2026-08-25 刀 89）**——三家对照深读 + code888 触点面自查 + v1 方向草案。
> 本文档是多根/会话迁移弧线的唯一入口；后续实现刀按 §5 刀序推进并回填状态。
>
> 裁决（2026-09-08）：**已落地转正**——K90–K95 收官（注册表装配 +
> `MoveSession` 域操作 + picker 跨根迁移出口），本文件转档案保留设计过程。

## 0. 背景与动机

K84 起 picker 会话操作弧线逐刀闭环：rename（K84 子模态→K85 绑定中→K87 busy 放行）、
delete（K62 两段式）。唯一挂账 **move 跨根迁移**在 K84 明确拒做：「单根模型无目标域」——
不是不想做，是缺地基。本刀补齐地基设计：code888 从单根升级为多根模型后，
move 才有合法的源域与目标域。

## 1. 三家对照（深读结论）

### 1.1 opencode——同项目跨目录迁移（最完整，主锚）

核心发现：**opencode 的 move 不是跨项目迁移，而是同项目内跨目录迁移**。

- **项目身份 = git 仓库**。`Project.resolve(directory)`：`git.repo.discover` →
  以 `repo.commonDirectory` 缓存 → 身份取 `remote URL ?? root ?? ID.global`
 （project.ts:110-121）。即：一个 git 仓库（含其全部 worktree，共享 common dir）
  = 一个 Project；非 git 目录落入 `ID.global` 全局项目。
- **目录登记表**。`ProjectDirectories.Service`：`list/get/contains/create/remove`
 （directories.ts:47-57），按 projectID 登记 1..N 个工作目录（主 worktree +
  linked worktree + 子目录均可）。
- **MoveSession 语义**（control-plane/move-session.ts，148 行小模块）：
  1. `DestinationProjectMismatchError`——源/目标 projectID 不同**直接拒绝**
    （跨项目 move 不存在，错误信息 "Destination directory belongs to another project"）；
  2. 可选 `moveChanges`（git 变更随迁三段式）：
     `git.change.capture(源)` → `git.change.apply(目标)` → 发布 `SessionEvent.Moved` →
     `git.change.discard(源, index=preserve, untracked=remove)`；
     三段各自失败分型：CaptureChangesError（源非 git 仓）/ ApplyChangesError
    （目标非 git 仓或冲突）/ ResetSourceChangesError；
  3. 无 git 变更时纯位置迁移：发布 Moved 事件携带新 directory + subdirectory 相对路径。

### 1.2 codex——cwd 元数据软过滤（弱键控对照）

会话记录携带 cwd 元数据；`resume_picker.rs` 提供 `cwd_filter`（All/Cwd 两态切换）。
会话全局可见、跨 cwd 可 resume——**没有 move 概念**，因为键控是展示层过滤而非
存储隔离。借鉴点：picker 的 cwd 过滤交互形态（若 code888 多根列表需要过滤态）。

### 1.3 grok-build——无会话-工作区键控证据

仓内未检索到会话按工作目录分桶或迁移机制（与其无会话 picker 一致，K84 已录）。
诚实记录：此面无锚。

## 2. code888 现状自查（单根假设清单）

**存储层已多根就绪**：会话磁盘布局 `Home/sessions/<WorkspaceKey>/<SessionId>/`
（session.pas:336-339），物理上按根分桶互不干扰。

缺口全在模型与服务层：

| # | 触点 | 现状 | 多根含义 |
|---|---|---|---|
| 1 | `EncodeWorkspaceKey(FRoot)` ×15（cli×4/session×6/runtimeport×5） | 物理根直编键 | 键需两层化：项目键+目录键 |
| 2 | 桥 `FRoot` 单值（runtimeport:60/:266/:311） | 启动定死一物理根 | 需根注册表+当前根概念 |
| 3 | picker `ListRecent(Home, WKey)` 单键列表 | 只见当前根会话 | 需跨键聚合/项目分组 |
| 4 | meta.Root/WorkspaceKey 单值字段 | 无项目归属 | 增 ProjectID（旧档回填策略） |
| 5 | `SetLogicalRoot`（git/权限绑定） | 单根绑定 | 项目级绑定（common dir） |
| 6 | 无 move 域操作 | — | 新增（重键迁移+Moved 事件） |

已有可复用地基：core `IGitManager`（worktree 发现/初始化，workspace 恢复链路
M7×D19 在用）——项目身份解析不必新造 git 面。

## 3. 设计方向（v1 草案）

### 3.1 项目身份（对齐 opencode，复用 core）

**项目 = git 仓库**：`ProjectKey := EncodeWorkspaceKey(gitCommonDir 或 remote 归一)`；
无 git 根 → global 桶（现状行为完全兼容——今天的单根即「单目录全局项目」）。
两级键：`ProjectKey/DirectoryKey`；旧档 `WorkspaceKey` 即 DirectoryKey，ProjectID
由 meta 回填（Load 时懒解析或首次触碰时迁移，不强制一次性升级）。

### 3.2 目录登记表

v1 用 config 显式登记（`projects.<name>.roots = [...]`），发现式（worktree list
自动并入）列 v2——显式先行符合「诚实语义」，自动发现留待验证。

### 3.3 move v1 切片（不含 git 变更随迁）

域操作 `MoveSession(Home, SrcKey, DstKey, Id)`：
1. 守卫链：空参/同键幂等/busy 拒绝（K87 内锁已备串行化）/目标键须同项目
   （对齐 opencode DestinationProjectMismatch，v1 拒跨项目）；
2. 目录原子改写（`sessions/<SrcKey>/<Id>` → `sessions/<DstKey>/<Id>`）+
   meta.Root/WorkspaceKey 重写；
3. 事件轨追加 Moved 事件（审计完整性与 delete/terminate 同纪律）；
4. 绑定中会话 move 后 runtime 重绑（换装观感连续，K71 素材复用）。

**git 变更随迁三段式（capture→apply→discard）列 v2 可选**——依赖 core git change
面的能力盘点（capture/apply/discard 是否齐备），另立侦察。

### 3.4 picker 扩展

项目分组头（现有 UpdatedAt 时间分组之上加一层）或根切换器；codex 的 All/Cwd
过滤两态作为交互参照。

## 4. 风险与开放问题

- **R1 存档兼容**：旧档无 ProjectID——懒回填 vs 读侧容忍双词表（K76 先例）；
- **R2 无 git 全局桶**：多个无 git 目录共享 ID.global 会互相可见——是否按目录
  再隔离需定夺；
- **R3 worktree 主从归属**：linked worktree 的项目归属经 common dir 天然成立，
  但「主根」概念（bound_main 语义）在多根下如何呈现；
  **✅ 归属半边已清偿（2026-08-26 刀 95）**——worktree 项目身份经 gitfile
  common dir 归一到主仓根（`TProjectResolution.IdentityRoot`），launch 装配
  消费身份根实现 worktree↔主仓双向互见；「主根呈现」（picker 内主从标注）
  属 UX 面，未做（待需求驱动）；
- **R4 busy 中 move**：turn 中换绑涉及流通道迁移，v1 直接拒绝（诚实语义），
  与 K85/K87 rename 弧线同构；
- **Q1 目标域 UX**：picker 内选目标根的交互形态（子模态列表 vs 根切换器预选）。

## 5. 分刀切片建议（刀序）

| 序 | 刀 | 内容 | 验收 | 状态 |
|---|---|---|---|---|
| 1 | K90 | 项目身份解析纯函数（dir→ProjectKey，git discover/global 兜底）+ 门测 | 纯函数直测 | **✅ 2026-08-25**——`ResolveProjectKeys`/`TProjectResolution` 落地 code888.session（AMgr 注入式；真实临时仓直测含子目录上浮/非 git 全局桶/空根兜底/nil 防御；辨别①′发现断链②′目录键断链确定性红恢复；test-session 44→45）。**实现注记**：v1 项目键=发现仓根 Encode（linked worktree 经 common dir 统一归属待 core git 面 common-dir 能力盘点，见 R3） |
| 2 | K91 | 目录登记表（config 装配 + contains/list）+ meta.ProjectID 懒回填 | session 门 | **✅ 2026-08-25**——`TProjectRegistry`（构建期解析+去重，构建后只读=天然线程安全；Contains/ListDirectories/ProjectKeys 首见序）+ `TSessionMeta.ProjectId`（写侧恒带、读侧宽容旧档无键）+ `TSession.SetProjectId`（K87 锁内第八入口，幂等同值零写）。**实现注记**：config 接线在消费刀落——本类只收候选根数组，避免 session 域反向依赖 config 单元；辨别①′解析断链②′落盘断链确定性红恢复；test-session 45→47。旧档 wire 字面量钉入测试作契约存证 |
| 3 | K92 | move 域操作四件套（守卫/重键/Moved 事件/绑定中拒绝） | session+phase1 门 | **✅ 2026-08-25**——`MoveSession(Home, Registry, SrcKey, Id, DstRoot)` 落 code888.session + 协议新稳定事件 `session_moved`（from_key/to_key/root）。守卫链：空参/同键幂等 True/同项目判定（SameProjectPair——注册表未登记即拒，opencode DestinationProjectMismatch 同义）/源桶缺失/目标碰撞；重键=目录 Rename 原子改写+父桶确保（新键首迁 ENOENT 缺口实现期补）+meta 换新经 Load→字段赋值→RecordMoved→SaveMeta 单咽喉零裸写。**绑定中拒绝在桥层接线（K93）——域操作保持无绑定概念（刀序表述修正，如实记录）**；辨别①′守卫断链②′meta 重键断链确定性红恢复；test-session 47→48 + protocol 门新增 session_moved 稳定性断言 |
| 4 | K93 | picker 跨根呈现 + move 子模态 UX | tui 门 + pty E2E | **✅ 2026-08-25**——桥 `SetProjectRoots` 装配（cwd+仓根上浮+config `session.project_roots`）+ `MoveSessionById` 守卫链（空参/未装配 fail-closed/**绑定中 v1 拒**/busy 纵深防御）+ `NormalizeMoveDstRoot` 规整单点；picker **Ctrl+O** 子模态（预填当前物理根改尾即得目标域、同根幂等零回调、成功行移出本桶、失败瞬态保持可重试；与 rename 互斥共用编辑器）。键位注记：Ctrl+M 字节 13 与 Enter 同源物理不可达。**跨根列表呈现延期 v2（诚实记录）**——move 后行自然离场+目标根重启可见已闭环用户旅程，聚合列与发现式登记同批评估。辨别两轮红恢复（规整断链/行移除断链）；pty E2E PASS（跨根迁移端到端：桶迁移+session_moved 审计+目标根重启可见）。test_tui_session 93→94 + test_loop 18→19 |
| 5 | K94 | 跨桶聚合列表 + 外桶恢复回退（v2 第一片） | tui 门 + pty E2E | **✅ 2026-08-25**——桥 ListRecent 注册表隶属项目 P 且 >1 目录 → 跨 P 合并最近列表（每桶 32→`SortSessionsByUpdatedDesc` 提升导出单源排序→同 id 去重取最新→剔空→帽 32；「先滤后帽」有意优于旧序）；无注册表/单目录零回归。**NewBound 恢复正确性缺陷修复**：显式 id 不在本桶 → `LoadSessionById` 全域回退（原 OpenOrCreate 只查本桶会**同 id 分叉复制**——静默数据分裂），全域无则落回本桶创建 attach 原语义；事件续写随会话身份落回源桶（不惊移）。辨别两轮红恢复（聚合断链/分叉实证）；pty E2E PASS（lab 重启聚合两行→外桶恢复→事件落回根桶源会话）。test_loop 19→20。余：git 变更随迁、common-dir 归属（R3） |
| 5 | v2 | git 变更随迁三段式（先立 capability 侦察） | 另立项 | **✅ 全弧线收口 2026-08-26**——详文 [git-change-migration.md](./git-change-migration.md)：K96 立项→K97 core 反哺（ApplyPatch/CheckoutPaths，worktree 合规合入 core main 39f46491a）→K98 三段式域函数（test-session 51）→K99 编排接线+picker Ctrl+T+pty E2E（test-session 52/test-tui 120/E2E 三轮全绿） |
| 6 | K95 | linked worktree common-dir 身份归属（R3 清偿） | session 门 | **✅ 2026-08-26**——`TProjectResolution` 增 `IdentityRoot`（项目身份根物理路径）；`WorktreeIdentityRoot` gitfile 解析（'.git' 为文件读 `gitdir: <path>`，相对按 gitfile 所在目录合成，剥 `/worktrees/<name>` 尾=common dir，`.git` 结尾取父/否则 bare 自身；submodule 等其他布局不归一——诚实语义）；launch 装配改消费 IdentityRoot（worktree 启动自动并入主仓根，双向互见；主仓场景行为不变）。**core 反哺判定：不做**——ffi 层无 `git_repository_commondir` 绑定，但单消费者不预沉（K82 判据），fs 字符串级解析已闭环且门测以 core 接口建仓+挂 worktree 全程无 git CLI。三家对照：opencode 主锚（身份链 remote URL ?? commonDir 缓存 ?? root commit，code888 桶键只需同机一致故取 commonDir 归一级）/codex cwd 软过滤无归一（拒）/grok-build 无证据（如实录）。辨别两轮确定性红恢复（①′归一断链②′过度归一负例红）；test-session 48→49 |

## 6. 结论

多根模型的正确粒度是「项目=git 仓库」（opencode 已验证该模型自洽且 move 语义
收敛）；code888 存储层零改动即可承载，改动集中在键两层化、注册表、move 域操作
与 picker 呈现四处，均为增量演进而非破坏性重构。建议按 §5 刀序推进，每刀独立
闭环可交付。
