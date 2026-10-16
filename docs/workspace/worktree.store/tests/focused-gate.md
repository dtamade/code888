# focused-gate.md

> code888/workspace.worktree.store — 单元门测试（契约缝隙面；
> CRUD/集成由 `tests/workspace/test_worktree` 53 条目覆盖，此处不重复）

## 目标

钉住编解码契约与版本/meta/Touch-miss 缝隙（CONTRACT §3–§4）。动工前已读 `test_worktree`
全部 Store 用例：CRUD（S4）、坏条目压实（S4）、版本校验（S17）、GC/orphan（S9）、
日志（S10）、对账（S18）、快照（S22）皆已覆盖，不重复。

## 前置条件

- FPC 工具链；`nextpas.core.test`；已读 CONTRACT §2–§5。
- 测试隔离：固定 `/tmp` 子目录，用后清理；不碰 `$HOME`，不依赖 git 仓库。

---

## 1. 编译测试

**TC-COMPILE-001**：store 单元独立编译成功。

**TC-COMPILE-002**：依赖面——core（fs/json/time）+ text 实现段，无 libgit2，无其它 code888。

---

## 2. 契约测试（`make test-worktree-store` 6 条目）

| 条目 | 钉住内容 | 对应 CONTRACT |
|------|----------|---------------|
| kind codec | 5 值往返；未知串 False + out wkUnknown | §4 |
| schema version | `WORKTREE_STORE_SCHEMA_VERSION = 1` | §2 |
| entry codec fail-closed | 空身份 False；其余缺失宽容；未知 kind→wkMain | §3.2–§3.3 |
| meta and store path | 缺键空串；Set/Get 往返；键共存；路径形状 | §3.5/§2 |
| touch miss | miss → False | §3.7 |
| upsert load failure fail-closed | 坏文件 Upsert → False + 文件不被覆空表 | §3.6 |

> **R749 注册表不可读文案单源（2026-10-15）**：`test_worktree_store` 14→15（+1 `registry-unreadable single-source`：纯面全串钉住；wire 零变）。

> **R758 主表 save/lock 文案单源（2026-10-16）**：`test_worktree_store` 15→16（+1 `store-save-lock single-source`：三纯面全串钉住；wire 零变）。

> **R759 主表 aborted 文案单源（2026-10-16）**：`test_worktree_store` 16→17（+1 `store-aborted single-source`：五纯面全串钉住；wire 零变）。

> **R760 kind 编解码双表单源（2026-10-16）**：`test_worktree_store` 17→18（+1 `kind single-source`：五常量全串钉住；wire 零变）。

> **R761 materializer 双腿单源（2026-10-16）**：`test_worktree_store` 18→19（+1 `materializer single-source`：双常量全串钉住；wire 零变）。

> **R762 条目 JSON 键双表同源（2026-10-16）**：`test_worktree_store` 19→20（+1 `entry-keys single-source`：八常量全串钉住；wire 零变）。

> **R763 日志级别十九腿单源（2026-10-16）**：`test_worktree_store` 20→21（+1 `log-level single-source`：双常量+双纯面全串钉住；wire 零变）。

> **R764 注册表 version/worktrees 键双表同源（2026-10-16）**：`test_worktree_store` 21→22（+1 `store-keys single-source`：双常量全串钉住；wire 零变）。

> **R765 操作名五叶单源（2026-10-16）**：`test_worktree_store` 22→23（+1 `op-names single-source`：五常量全串钉住；wire 零变）。

> **R766 事件名十三叶单源（2026-10-16）**：`test_worktree_store` 23→24（+1 `event-names single-source`：十三常量全串钉住；wire 零变）。

> **R767 路径段六叶单源（2026-10-16）**：`test_worktree_store` 24→25（+1 `path-names single-source`：六常量全串钉住；wire 零变）。

> **R768 日志键与明细前缀单源（2026-10-16）**：`test_worktree_store` 25→26（+1 `log-detail single-source`：八常量全串钉住；wire 零变）。

> **R769 元明细前缀五叶单源（2026-10-16）**：`test_worktree_store` 26→27（+1 `meta-detail single-source`：五常量全串钉住；wire 零变）。

> **R770 校验名与明细片段单源（2026-10-16）**：`test_worktree_store` 27→28（+1 `validation-detail single-source`：六常量全串钉住；wire 零变）。

> **口径注记**：上表 6 = 本门测**规范条目**（设计态；“5 条目”为历史笔误，本轮纠正）；实现态执行 = `tests/workspace/worktree.store/test_worktree_store.lpr`（2026-10-16 `grep -c T.Test(` 复验 28（R770 后现行；2026-10-15 旧值 14）；2026-10-16 实跑 `build/bin/test_worktree_store` 28/0/0（round-834-accept-testfull.log；须 `export NEXTPAS_CORE=...`，缺席则 2 stress 腿 fail-closed 红；14/0/0 见 round-60-verify.log）；CRUD/集成由 `test_worktree` 覆盖，此处只钉契约缝隙；实测以 `make test-worktree-store` 为准）。两者不混算。

---

## 3. 历史红记录

- 2026-09-11 首跑红：`{"id":"a","path":"/x"}` 断言 False 错——实现仅要求身份字段
  （旧文件兼容所需），注释夸大其词。修正注释 + 门测钉真实契约，复绿 5/5。
  教训：注释不是契约，门测红时先判哪边对，不迁就任何一边。
