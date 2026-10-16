# focused-gate.md

> code888/workspace.worktree.util — 单元门测试

## 目标

钉住无状态语义与 fail-closed 路由（CONTRACT §3–§4）。环境相关只断言形状，不钉值。

## 前置条件

- FPC 工具链；`nextpas.core.test`；已读 CONTRACT §2–§5。

---

## 1. 编译测试

**TC-COMPILE-001**：util 单元独立编译成功。

**TC-COMPILE-002**：依赖面——仅 core（fs/os.env/process/熵源），无 code888 引用，无 SysUtils。

---

## 2. 契约测试（`make test-worktree-util` 5 条目）

| 条目 | 钉住内容 | 对应 CONTRACT |
|------|----------|---------------|
| random hex8 | 8 位十六进制；相邻两次不同 | §2 |
| scan proc cwds | 成功则非空含自身 cwd；失败 False | §3.1/§4 |
| path in cwds | 相等/父前缀命中；无关/空数组不命中 | §3.2 |
| resolve tool path | env 覆盖优先；PATH 命中绝对；全失败回原名 | §3.3 |
| tool paths | git/df 非空（不钉值） | §2 |

> **口径注记**：上表 5 = 本门测**规范条目**（设计态）；实现态执行 = `tests/workspace/worktree.util/test_worktree_util.lpr`（2026-10-15 `grep -c T.Test(` 复验 5，与表行一一对应；2026-10-15 实跑 `build/bin/test_worktree_util` 5/0/0（R60 round-60-verify.log）；实测以 `make test-worktree-util` 为准）。两者不混算。

---

## 3. 历史红记录

- 2026-09-11 首跑红（编译）：`TStringArray.Create()` 零参数非法 → 改 nil 数组传参。
  教训：动态数组构造器须带元素，空数组用 nil。
- 2026-09-11 首跑红（语义）：扫描成功但 0 条目 → 探针定位 core `platform_file_readlink`
  取 lstat size（`/proc` 链接恒 0）致 `Readlink` 回空 → 源码加空扫描转 False 熔断
  （成功恒非空不变量），复绿 5/5。core 侧为反哺候选，未在本刀修。
