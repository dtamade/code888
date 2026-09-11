# testing.md — code888 测试体系

> 门测入口 `make test`（全绿：**46 个测试二进制 / 17 门测目标**）；通过条目数
> 唯一记录 = [`plans/ROADMAP.md`](./plans/ROADMAP.md) §8，本页不复制数字
> （计数法见 [`design-conventions.md`](./design-conventions.md) §6.3）。
> 测试框架唯一来源：`nextpas.core.test`（禁止手写第二套框架）。

## 1. 运行方式

```bash
make test          # 全部门测（编译 + 执行 + 断言汇总）
make test-<mod>    # 单模块，如 make test-session
make test-phase1   # Phase 1 门测（条目数见 ROADMAP §8）
make test-server   # server 门测（rpc/transport/agent/daemon）
```

所有测试经由 `tests/<module>/<lpr>` 编译为 `build/bin/test_*` 运行；输出统一
`N passed, 0 failed, 0 skipped`（N = 通过**用例数** = `T.Test(` 注册条目数，
非断言数）。任一目标非 0 失败即门测红。

## 2. 清单（make test 顺序；条目数见 ROADMAP §8）

| 目标 | 二进制 | 覆盖 |
|------|--------|------|
| test-protocol | test_protocol | 类型层：Message/Part/ToolSpec/Event/快照序列化 |
| test-session | test_session | 会话域：记录/加载/预算/计数对齐/workspace 绑定 |
| test-provider | test_provider | 门面 + 注册表 + 适配器（fake/replay/openai/anthropic）+ SSE（61 条 T.Test 条目） |
| test-permission | test_permission | 权限裁决：白名单/路径前缀/Net 三元组/批准缓存 |
| test-git | test_git | git 封装（core 侧本地） |
| test-workspace | test_workspace | 工作树域：attach/应用/meta |
| test-worktree | test_worktree | worktree 操作 |
| test-tools | test_tools | 工具：注册/规格/结果回填 |
| test-hooks | test_hooks | 钩子：PreToolUse/PostToolUse/生命周期 |
| test-config | test_config | 配置加载/合并/默认值 |
| test-tui | test_theme / test_scrollback / test_render / test_layout / test_scroll / test_selection / test_tree / test_session / test_sel_session / test_blockrender / test_motion / test_syntax / test_slash / test_complete / test_promptlib / test_app / test_foldpersist / test_loop | TUI：主题/渲染/布局/滚动/树/会话/子视图/动效/语法/补全/slash/工作台等 |
| test-server | test_rpc / test_transport / test_agent / test_daemon | JSON-RPC 路由/transport 帧/方法处理与错误映射/daemon 生命周期 |
| test-version | test_version | 常量单源 pin：身份/区间/容量/渲染/阈值 + 有序步进不变量 |
| test-promptlib-contract | test_promptlib_contract | 词库契约结构面（消费侧 test_promptlib 另在 test-tui 内） |
| test-worktree-util | test_worktree_util | 无状态工具函数契约面 |
| test-worktree-store | test_worktree_store | 注册表契约缝隙面（CRUD/集成在 test-worktree） |

## 3. 断言风格

```pascal
T.ExpectEq(Actual, Expected, '描述');   // 等值
T.ExpectTrue(Pred, '描述');             // 谓词
```

断言必须带**描述**（失败时一眼定位）。测试直接 `uses nextpas.core.test`；
不依赖公网 LLM——provider 测试用 fake/replay 脚本数据。

## 4. 测试数据

- `tests/fixtures/`：provider 脚本、worktree 样例、配置文件
- 测试自建临时目录，结束后清理；不写死 `$HOME` 之外路径

## 5. 规则

- 新模块门测放 `tests/<module>/`，注册进 Makefile `test-<mod>` 目标
- 修改 CONTRACT 行为 → 先改测试再改实现（红→绿）
- 基准：`nextpas.core.bench`（不在门测路径内）；**性能回归门 `make bench-check`**（解析 bench 输出 + 阈值断言，阈值依据 PERFORMANCE.md §4.1，提交/发布前跑）
