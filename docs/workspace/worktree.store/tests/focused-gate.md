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

## 2. 契约测试（`make test-worktree-store` 5 条目）

| 条目 | 钉住内容 | 对应 CONTRACT |
|------|----------|---------------|
| kind codec | 5 值往返；未知串 False + out wkUnknown | §4 |
| schema version | `WORKTREE_STORE_SCHEMA_VERSION = 1` | §2 |
| entry codec fail-closed | 空身份 False；其余缺失宽容；未知 kind→wkMain | §3.2–§3.3 |
| meta and store path | 缺键空串；Set/Get 往返；键共存；路径形状 | §3.5/§2 |
| touch miss | miss → False | §3.7 |
| upsert load failure fail-closed | 坏文件 Upsert → False + 文件不被覆空表 | §3.6 |

---

## 3. 历史红记录

- 2026-09-11 首跑红：`{"id":"a","path":"/x"}` 断言 False 错——实现仅要求身份字段
  （旧文件兼容所需），注释夸大其词。修正注释 + 门测钉真实契约，复绿 5/5。
  教训：注释不是契约，门测红时先判哪边对，不迁就任何一边。
