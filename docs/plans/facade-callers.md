# facade 调用方清单与迁移（facade-trim）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 来源：`docs/plans/five-phase-89ebc79139045f9fdf4351c9433fa4b6.md` §6
> （`protocol/workspace门面加“新代码直用子域”注，ws*/wo*定删除轮次并附facade-callers.md迁移清单`）。
> 行为判定以 `sh scripts/check-modules.sh` exit code 为准，本文只注映射；调用方本轮不改代码，仅迁移清单落盘。
> 范围：只收敛 `src/code888.workspace.pas`、`src/code888.protocol.pas` 两门面注释与本清单，不改调用方语义与物理布局。

## 1. workspace 门面（`src/code888.workspace.pas`：仅透传 `workspace.core`）

- 直用规则：状态机/Command/Event 直用 `code888.workspace.core`；只读语义直用 `workspace.git`；
  lifecycle IO 直用 `workspace.worktree`；权限裁决直用 `workspace.permission`。
- 删除轮次：`ws*`（9）+`wo*`（9）共 18 别名 deprecated 保留一轮，下一轮删除
  （`REMOVAL_IN next-round`）；其余 `am*/rec*/tl*/rk*/wek*` 与函数为稳定薄转发，无下线项。
- 调用方（10，含门面自检命令见 §3；`ws-ops` 两处为装配者取门面薄别名，属合法不记为例外）：
  - `src/code888.cli.parse.pas:12` → 已直用子域者保持，新 `TWorkspace` 取 `workspace.core`
  - `src/code888.cli.worktreeops.pas:19`（另直用 `worktree`/`worktree.store`）→ 同上
  - `src/code888.cli.analyze.pas:41`（另直用 `workspace.permission`）→ 同上
  - `src/code888.cli.pas:16`（另直用 `permission`/`worktree`/`worktree.store`）→ 同上
  - `src/code888.cli.support.pas:14`（另直用 `permission`/`worktree`/`restore`；`wsBoundWorktree` 经门面）→ 别名改 `workspace.core.wsBoundWorktree`
  - `src/code888.workspace.restore.pas:26`（`ws-ops`；`woAttach`/`woBindWorktree`/`wsBoundMain`/`wsBoundWorktree` 经门面）→ 别名改 `workspace.core` 同名值
  - `src/code888.workspace.worktree.pas:38`（`ws-ops`；另直用 `core`/`permission`/`store`/`util`）→ 新代码直用 `core`
  - `tests/workspace/test_workspace.lpr:11`（`ws*`/`wo*` 全量经门面）→ 下轮改 `workspace.core`
  - `tests/workspace/test_worktree.lpr:17`（另直用 `worktree`/`store`/`util`）→ 下轮改 `workspace.core`
  - `tests/phase1/test_phase1.lpr:41`（另直用 `permission`/`git`/`worktree`/`store`/`restore`）→ 下轮改 `workspace.core`

## 2. protocol 门面（`src/code888.protocol.pas`：仅重导出 `types/validate/fold/codec`）

- 直用规则：域模型/构造/映射直用 `protocol.types`；校验直用 `protocol.validate`；
  流折叠直用 `protocol.fold`；编解码直用 `protocol.codec`。
- 删除轮次：本门面无 deprecated 别名，无下线项（`REMOVAL_IN n/a`）。
- 调用方（104，外加门面自身 1；复现：`grep -rln "code888\.protocol[,;]" src tests benchmarks --include="*.pas" --include="*.lpr"`）：
  - `src` 74（含 `runtime.*`/`provider.*`/`tools.*`/`session.*`/`server.*`/`hooks`/`cli`/`tui.*`/`workspace.core`/`workspace.permission`/`shared.jsonscalar` 全经门面；较 101 版 +3：`tools.assemble`/`tools.converters`/`runtime.ports` 三个新单元经门面取类型，属合法不记为例外）
  - `tests` 28（`protocol/session/tools/workspace/git/phase1/hooks/runtime/server/tui/review` 门测全经门面）
  - `benchmarks` 2（`phase1/bench_phase1.lpr`、`tui/bench_tui.lpr`）
  - 外部直用子域 0（仅 `types/validate/fold/codec/pas` 五文件内部互引）；新代码按直用规则建新边，老边保留兼容。

## 3. 验证

1. `grep -rn "删除轮次\|REMOVAL_IN" src/code888.workspace.pas src/code888.protocol.pas` 有命中（`workspace` 18 别名 `REMOVAL_IN next-round`，`protocol` 为 `n/a`）。
2. `sh scripts/check-modules.sh; echo $?` 须 `0`（`workspace` 仍仅 `→workspace.core`，`protocol` 仍仅 `→types/validate/fold/codec`）。
3. `make test-protocol test-workspace test-worktree` 绿；门面零拷贝（`inline` 透传，无额外分配）。
