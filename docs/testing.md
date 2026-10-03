# testing.md — code888 测试体系（方法单源；数字单源见 ROADMAP §8）

> 门测入口与分级见 §6；计数法见 [`design-conventions.md`](./design-conventions.md) §6.3；
> 通过条目数唯一记录见 [`plans/ROADMAP.md`](./plans/ROADMAP.md) §8，本页不复制数字。
> 测试框架唯一来源：`nextpas.core.test`（禁止手写第二套框架）。

## 1. 运行方式

```bash
make test          # 中门（定义见 §6；日常跨模块改动跑本门）
make test-full     # 重门（定义见 §6；仅发布前与公共接口变化时跑）
make release-check # 发布重门（定义见 §6；仅发布前跑）
make test-<mod>    # 快门（单模块，如 make test-session；改哪块验哪块）
```

所有测试经由 `tests/<module>/<lpr>` 编译为 `build/bin/test_*` 运行；输出统一
`N passed, 0 failed, 0 skipped`（计数法单源见 [`design-conventions.md`](./design-conventions.md) §6.3，本节不重定义）。
任一目标非 0 失败即门测红。

## 2. 清单（make test 顺序；条目数见 ROADMAP §8）

| 目标 | 二进制 | 覆盖 |
|------|--------|------|
| test-protocol | test_protocol | 类型层：Message/Part/ToolSpec/Event/快照序列化 |
| test-session | test_session | 会话域：记录/加载/预算/计数对齐/workspace 绑定 |
| test-provider | test_provider | 门面 + 注册表 + 适配器（fake/replay/openai/anthropic）+ SSE |
| test-permission | test_permission | 权限裁决：白名单/路径前缀/Net 三元组/批准缓存 |
| test-git | test_git | git 封装（core 侧本地） |
| test-workspace | test_workspace | 工作树域：attach/应用/meta |
| test-worktree | test_worktree | worktree 操作 |
| test-tools | test_tools | 工具：注册/规格/结果回填 |
| test-runtime | test_runtime / test_sched / test_coord 等 | 调度与编排：steer/jobs/team/interject/compact/checkpoint/plan/retry/**sched**/workflow/coord |
| test-hooks | test_hooks | 钩子：PreToolUse/PostToolUse/生命周期 |
| test-config | test_config | 配置加载/合并/默认值 |
| test-tui | test_theme / test_scrollback / test_render / test_layout / … / test_memo / … | TUI：主题/渲染/布局/滚动/树/会话/子视图/动效/语法/补全/slash/工作台/**memo**等 |
| test-server | test_rpc / test_transport / test_agent / test_daemon / test_superset / test_http | JSON-RPC 路由/transport 帧/方法处理与错误映射/daemon 生命周期/superset 行/**http**承载 |
| test-phase1 | test_phase1 | Phase 1 空壳门测 |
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

## 6. 三级门与按范围选验证（频繁全量降载单源）

- **快门**：`make test-<mod>`（单模块；改哪块验哪块，日常默认）。
- **中门**：`make test`（轻门 = 全部 `test-*` 单元门测 + `check-modules`/`check-duplication`/`docs-check`/`check-core-negatives` + `gen-test-count --check`；跨模块改动、改 `uses`/门面签名、改共享单源时跑）。
- **重门**：`make test-full`（中门 + `bench-check`/`smoke-tui`/`check-idle-cpu`/`check-server-e2e`/`stress-setmeta`/`check-cancel-feeder`，见 Makefile `test-full` 行）；`make release-check`（重门 + 入口构建/version 双跑/安装冒烟，仅发布前跑）。
- **基准**：`nextpas.core.bench`（不在快门/中门路径内，重型仅重门承担）；性能回归门 `make bench-check`（解析 bench 输出 + 阈值断言，阈值依据 PERFORMANCE.md；提交/发布前跑）。
- **按范围选验证**：单模块改动跑该模块快门；跨模块/门面/运行时改动跑中门；发布前与公共接口变化时跑重门/发布门并扩大范围验证。
- **G16 调用规则（TUI 四项留门外）**：`check-tui-pixels`/`check-tui-resize`/`check-tui-pty`/`check-tui-snapshots`不进日常门（tmux 依赖与分钟级耗时；见 Makefile `G16 lane` 裁决注）；调用时机为 G28 验收显式调用，日常回归不重复跑；本轮 Makefile/scripts 零改动。
- **session 分片 fail-open 说明与修提案**：`make test-session`权威为全量单进程一次；`run-session-shards.sh`逐片复核仅 INFO（多进程复跑残留计入本片，见脚本头注），Makefile 再以 `|| true` 吞一次；分片红不判红门，门测只看全量；修提案（另刀）：待临时家目录唯一命名稳定后，去 `|| true` 并令分片非零即红，另补分片覆盖率断言；本轮脚本零改动，仅文档立约。
- **bench 快体缺口提案**：`bench-check`双轨——`bench_phase1`/`bench_tui`全量进门，`bench_turn`/`bench_turn_real`/`bench_reactor`仅 `BENCH_FAST` 快体经 `iters` 行进门，重型波形只打印不进门；重复取最优降误报；阈值生成器仅预警永不为门；缺口提案（另刀）：重型定期跑留痕（`docs/plans/verify/` 日志加机器指纹）或书面延期触发条件；本轮阈值零改动。
