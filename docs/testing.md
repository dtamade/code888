# testing.md — code888 测试体系

> 门测入口 `make test`（全绿：**16 个二进制 / 511 项断言**，见下文清单）。
> 测试框架唯一来源：`nextpas.core.test`（禁止手写第二套框架）。

## 1. 运行方式

```bash
make test          # 全部门测（编译 + 执行 + 断言汇总）
make test-<mod>    # 单模块，如 make test-session
make test-phase1   # Phase 1 门测（55 项）
make test-server   # server 门测（rpc/transport/agent/daemon）
```

所有测试经由 `tests/<module>/<lpr>` 编译为 `build/bin/test_*` 运行；输出统一
`N passed, 0 failed, 0 skipped`。任一目标非 0 失败即门测红。

## 2. 清单（make test 顺序）

| 目标 | 二进制 | 断言数 | 覆盖 |
|------|--------|-------:|------|
| test-protocol | test_protocol | 50 | 类型层：Message/Part/ToolSpec/Event/快照序列化 |
| test-session | test_session | 36 | 会话域：记录/加载/预算/计数对齐/workspace 绑定 |
| test-provider | test_provider | 60 | 门面 + 注册表 + 适配器（fake/replay/openai/anthropic）+ SSE |
| test-permission | test_permission | 60 | 权限裁决：白名单/路径前缀/Net 三元组/批准缓存 |
| test-git | test_git | 19 | git 封装（core 侧本地） |
| test-workspace | test_workspace | 50 | 工作树域：attach/应用/meta |
| test-worktree | test_worktree | 49 | worktree 操作 |
| test-tools | test_tools | 38 | 工具：注册/规格/结果回填 |
| test-hooks | test_hooks | 19 | 钩子：PreToolUse/PostToolUse/生命周期 |
| test-config | test_config | 17 | 配置加载/合并/默认值 |
| test-tui | test_tui_theme | 6 | TUI 主题 |
| test-server | test_rpc | 9 | JSON-RPC 路由/编解码 |
| test-server | test_transport | 7 | transport 帧（content-length） |
| test-server | test_agent | 29 | TAgentServer：方法处理/session 池/错误映射 |
| test-server | test_daemon | 7 | daemon：多连接/gate/关闭清理 |
| test-phase1 | test_phase1 | 55 | Phase 1 验收打包 |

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
- 基准：`nextpas.core.bench`（不在门测路径内）
