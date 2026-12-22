# testing.md — code888 测试体系（方法单源；数字单源见 ROADMAP §8）

> 门测入口与分级见 §6；计数法见 [`design-conventions.md`](./design-conventions.md) §6.3；
>
> 门测计数单源（`scripts/gen-test-count.sh --emit` 生成，`--check` 校验）：
>
<!-- GEN:TEST-COUNT:BEGIN -->
light_targets=29 light_binaries=131 ttest_entries=4416
<!-- GEN:TEST-COUNT:END -->

> 通过条目数唯一记录见 [`plans/ROADMAP.md`](./plans/ROADMAP.md) §8，本页不复制数字。
> 测试框架唯一来源：`nextpas.core.test`（禁止手写第二套框架）。

## 1. 运行方式

```bash
make test TEST_ONLY=session   # 日常子集（模块过滤；秒级快跑：make test-quick MOD=session）
make test-quick MOD=session   # 秒级快跑目标
make test-parallel MOD=session JOBS=4  # 受控并行（编译仍串行；JOBS 1..8，非法直接失败）
make check-quick               # 日常静态子集
make bench-quick               # 日常基准小窗（非门）
make smoke-quick               # 日常冒烟子集（--quick --only round1 透传）
make stress-quick              # 日常压测小轮（2 进程×5 key）
FULL=1 make test               # 全量轻门（收尾/发布，需显式放行）
FULL=1 make test-full          # 全量重门（收尾/发布，需显式放行）
FULL=1 make bench-check        # 全量性能回归门（收尾/发布；BENCH_MIN_MS<300 降档硬拒绝）
FULL=1 make release-check      # 发布重门（收尾/发布，需显式放行）
FULL=1 make release-verify     # 0.3.0 聚合发布门：dist/包/签名/SBOM/安装/安全/e2e/accept（远端缺失时 LOCAL PASS + exit 2）
make accept-0.3.0              # 0.3.0 artifact acceptance baseline（后续任务扩展）
make check-config-docs check-protocol-schema check-error-catalog check-daemon-lifecycle  # 0.2.0+ 单源/生命周期门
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
- **中门**：`FULL=1 make test`（轻门 = 全部 `test-*` 单元门测 + `check-modules`/`check-duplication`/`docs-check`/`check-core-negatives` + `gen-test-count --check`；跨模块改动、改 `uses`/门面签名、改共享单源时跑）。
- **重门**：`FULL=1 make test-full`（中门 + `bench-check`/`smoke-tui`/`check-idle-cpu`/`check-server-e2e`/`check-crash-matrix`/`stress-setmeta`/`check-cancel-feeder`，见 Makefile `test-full` 行）；`FULL=1 make release-check`（重门 + 入口构建/version 双跑/安装冒烟，仅发布前跑）。
- **安装通道**：`make check-install-channels`（静态 bootstrap 契约；`INSTALL_CHANNELS_RUN=1` 跑本地 signed/unsigned 正负控：SHA/签名/离线/只读 prefix/卸载）。（需本机 Docker；先按 `docs/user/install.md` 构建 `code888:$(VERSION)`）；验证 version/doctor/fake analyze/非 root/libgit2/git 与镜像 ≤120 MiB。
- **Auth**：`make test-auth`（注入式 fake OAuth device/poll/refresh/revoke + 内存 keyring + 0600 文件回退迁移）；`make test-init`（首启状态机：existing/force/TTY/offline/provider/profile 矩阵）；PTY `python3 probes/init_pty.py`（交互 init + TUI 首启自动）；`make check-cli-contract` 含 login→status→logout 真机链（`CODE888_SECRETS_BACKEND=file`，隔离 HOME）；PTY 隐藏输入探针 `python3 probes/auth_login_pty.py --bin build/bin/code888`。
- **基准**：`nextpas.core.bench`（不在快门/中门路径内，重型仅重门承担；共享宿主可用 `BENCH_CPUSET=7,10,14` 把 session harness 绑到空闲核，`run_bench_open.sh` 会把 cpuset 落日志）；性能回归门 `FULL=1 make bench-check`（判读值取 `BENCHSTAT` 的 median，阈值与标定记录单源 `scripts/bench-check.sh`；提交/发布前跑；`session.open` 腿经 `benchmarks/session/run_bench_open.sh` 同窗 `BENCH_REPEAT`（默认 3，硬卡 1..9）轮取最优，逐轮 log 落盘，判读仍由 gate 单源按 case 取最优，见 PERFORMANCE §4.3a）。负向红证 `make bench-check-selftest`（逐条合成越界 + 真 bench 退化注入；不进默认门）。
- **按范围选验证**：单模块改动跑该模块快门；跨模块/门面/运行时改动跑中门；发布前与公共接口变化时跑重门/发布门并扩大范围验证。
- **子进程套件前置**：`test-tui-nested` 依赖 `code888`（R884 mermaid worker 以真二进制自重入
  `--mermaid-render-child`）。干净树全量会先建该二进制；缺它时 worker 场景会等超时假红
  （R882 P1 收口实测，非代码缺陷）。
- **G16 调用规则（TUI 四项留门外）**：`check-tui-pixels`/`check-tui-resize`/`check-tui-pty`/`check-tui-snapshots`不进日常门（tmux 依赖与分钟级耗时；见 Makefile `G16 lane` 裁决注）；调用时机为 G28 验收显式调用，日常回归不重复跑。
- **崩溃矩阵（R911 起 / R914 扩）**：`FULL=1 make check-crash-matrix` = 真实 SIGKILL × `after_user`/`after_assistant`/`before_done`/`tool_inflight` 四写点；每阶段独立 fresh HOME，确定性注入（`CODE888_CRASH_STAGE` + 就绪文件，外部见文件即 `os.kill(SIGKILL)`），不用墙钟猜时点；崩溃后以产品命令 `session verify` / `session recover` / `session replay --all` 为 oracle（完整性零 error、未收尾 intent 可见、飞行记录数与阶段一致）。**R914 `tool_inflight` 阶段**用 `CODE888_REPLAY_FIXTURE`（默认关的演练 env）发 tool_use，使 SIGKILL 落在「工具 intent 已 fsync、工具未 dispatch」窗口，断言崩溃后 `session verify` 报 `tool_ledger.in_flight=1` + warn 可见 + 无 damage + 退出 0（未决非损坏）+ recover 仍可见未收尾 turn，不自动重放。负控：禁用注入探针后 ready 文件永不出现，矩阵 RC=1。仅重门承担（四阶段约 2s，但含真进程 kill）。
- **session 分片复检恒跑**：`make test-session`权威为全量单进程一次；`run-session-shards.sh`逐片复核恒跑（无跳过旋钮：分片非零即红，零命中片即红，空参数真空通过）。
- **bench 口径（T-17 起）**：判读值只取 `BENCHSTAT` 行 median（`min` 类为 Kops/s），控制台均值不参与判定；统计面经 `benchmarks/bench_stats.inc` 显式消费 `IBenchResults`（samples×iters×median/p95/p99）。未登记条目或仅均值行 `UNREGISTERED` 即红；R 回归门自检 ratio∈[1.95,3.05] 且 samples≥5（`CAL-FAIL` 即红），T/S 目标门超阈即红，WARN 只记数；`BENCH_MIN_MS<300` 降档仍硬拒绝（日常小窗走 `bench-quick`）。

## 7. 资源纪律（全量默认锁死，日常走增量子集）

- 规则引言：非必要不得全量门禁/全量基准/全量测试；全量默认锁死，需 `FULL=1` 显式放行，仅限收尾/发布；日常走增量子集；构建缓存默认受保护；多任务并行不拖死机器。
- 日常子集命令：`make test TEST_ONLY=<mod>`、`make test-quick MOD=<mod>`、`make test-parallel MOD=<mod> JOBS=1..8`（编译仍串行）、`make check-quick`、`make bench-quick`（ROUNDS=1..10 重复轮数，默认 1）、`make smoke-quick`、`make stress-quick`（2 进程×5 key，ROUNDS=1..10 重复轮数，默认 1）；非法 `JOBS`/`ROUNDS` 直接失败。
- 收尾全量表：`FULL=1 make test`、`FULL=1 make test-full`、`FULL=1 make bench-check`、`FULL=1 make bench-slow`、`FULL=1 make smoke-tui`、`FULL=1 make check-idle-cpu`、`FULL=1 make check-server-e2e`、`FULL=1 make check-crash-matrix`、`FULL=1 make stress-setmeta`、`FULL=1 make release-check`、`FULL=1 make purge`（全清持锁独占；日常用 `make clean` 只清二进制与临时并保留共享缓存）。
- 增量构建：`scripts/dep-closure.sh --all` 使用 `scripts/uses-graph.sh` 的依赖图生成 `$(BUILD)/closures.mk`。每个产物只跟踪自己的应用 `uses` 传递闭包；缺少专属闭包变量时回退到 `CODE888_SRC_ALL`。首轮生成约 4–5 秒，结构未变时 `--prev` 复用约 0.2–1 秒。Make 严格 `include` 该文件，刷新失败时保留旧片段供诊断并在编译前停止。修好依赖或生成器即可重试。
- core 状态：请求 `$(BIN_DIR)/...` 文件目标时，`scripts/build-inc.sh --refresh-core-state` 持锁采集所选 core 路径、HEAD、工作区摘要、时间和 `NEXTPAS_CORE.rev` 的哈希。仅在状态变化时替换 `$(BUILD)/.core-state`，触发 `compile-pas.sh` 复检。稳定时 Make 可直接复用二进制。纯文档目标无需刷新状态戳。
- 工作区摘要：Git 状态和已跟踪差异限定在所选 core 子树。对其 `src/` 下的未跟踪文件（含 Git 忽略项），同时记录路径与原始内容摘要，覆盖 Pascal 单元、include 和位于搜索路径内的编译中间文件。`git ls-files -z` 保留空格和换行，`git hash-object --no-filters` 按磁盘字节计算。即使 `git status` 为空也检查这些输入。枚举或内容哈希失败时拒绝缓存命中，刷新和封存返回非零。已有缓存自动按新规则核验。
- 产物指纹：Make 将 `BUILD` 和 `NEXTPAS_CORE` 传给构建脚本。`build-inc.sh` 比较应用闭包清单（纳秒 stat 快筛后核对完整内容）、编译选项、编译器版本、构建信息和 core 状态。`compile-pas.sh` 在 `$(BUILD)/.build.lock` 共享锁下检查已有产物，未命中时取得独占锁并复检。并发请求可以复用前一个请求的结果。命中 `SKIP` 时保留原指纹；`clean` 保留锁文件。
- 编译与封存：`compile-pas.sh` 在独占锁内调用 `build-inc.sh --snapshot`，将编译前的完整候选指纹写进私有目录。FPC 链接成功后，`--seal` 重新读取应用输入和 core 状态，核对通过才发布，并最后将编译前的候选指纹改名为 `$(BUILD)/.fingerprints/<名称>.fp`。`make dist` 的 `--force` 只跳过产物命中检查，仍须复检。
- 应用输入：入口文件自动纳入快照，`--` 后列出的单元、include 和辅助文件按路径、元数据与 SHA-256 内容清单核对。生成的构建信息 include 单独参与核验。直接调用时请传入完整依赖，例如 `sh scripts/compile-pas.sh <名称> <输出> <入口> <FPC 选项…> -- <依赖文件…>`。**省略清单时**，`build-inc.sh` 会把 `-Fu` 应用搜索目录下的 `*.pas`/`*.inc` 一并纳入指纹：入口能到达的源码只要有一处变化，已封存指纹即失效并重建。**提供了清单时按声明原样信任**——清单外的单元改动不在指纹覆盖内，调用方须自行保证完整性；Make 路径的清单由 `dep-closure.sh` 按 uses 图生成，实测覆盖全部被依赖的源码，故不受此限。`-FU` 相对路径会先解析成绝对路径，否则受管缓存判定与单元摘要都会错位。
- 单元复用：`lib`、`lib-bench`、`lib-dist` 各自保存 `.core-state` 和 `app-inputs.sha256`。core 状态相同且应用依赖匹配时，可跨入口复用单元。已缓存的应用单元缺少来源摘要、依赖内容改变或出现未登记的 include 路径时，只向 FPC 提供匹配的 `nextpas.core.*` 缓存，应用单元从源码重建。core 状态不匹配时从空缓存重建。`core-format=3` 使旧状态戳和旧指纹在首次使用时自动失效，无需手工清理。
- 失败处理：遇到 `application inputs changed during compilation` 或 `core inputs changed during compilation` 时，等待输入稳定后重跑原命令。编译、哈希或复检失败时丢弃暂存结果；发布改名失败时在锁内恢复原单元、清单、标记、二进制和指纹。两次采样只能发现端点差异，无法识别期间变更又还原的输入。范围限于实际进入编译门面的请求及其声明的闭包。Make 的文件目标只在时间戳决定目标过期时调用门面；**目标未过期时的复用不经过封存**（R51 实测：目标已过期、门面链接后应用源码被同 mtime 改写，立即以 `application inputs changed` 拒绝并且不发布；目标未过期时 Make 不调用门面，这是增量设计的预期边界）。见 [R48 验收记录](plans/verify/core-seal-race-r48.log)、[R49 验收记录](plans/verify/app-seal-race-r49.log)和 [R51 验收记录](plans/verify/make-timestamp-boundary-r51.log)。
- 回归与恢复：`check-modules` 运行 `tests/tooling/test_uses_graph.py` 和 `tests/tooling/test_closure_admission.py`，覆盖词法扫描、真实 ACP 闭包、生成失败与恢复、并行刷新、core 变更、哈希失败、Make 驱动的链接期改写（目标已过期时拒绝且零发布，恢复后取新值，稳定输入不再链接）以及**未声明依赖的陈旧复用**（无 `--` 清单时同尺寸同 mtime 改写单元，二次调用必须取新值而不是复用旧产物）。两条真实 FPC 测试分别修改未跟踪单元、被忽略且文件名含空格的 include，运行二进制核对新值。夹具的普通、并行和 dry-run 子进程共用隔离环境。若旧版测试已把 `src/code888.fixture.pas` 写进外层闭包，停止该目录的并行构建，将对应 `BUILD` 中的 `closures.mk` 移出后重跑原 Make 目标，即可重新生成。见 [R47 验收记录](plans/verify/core-untracked-fingerprint-r47.log)。
- 脚本节流：`--only`/`--quick`/`--seeds`（1..64）/`--events`（1..5000）/`--cycles`（1..5），空输入/超限/缺二进制 `exit 2`；每轮独立临时目录（成功即删、失败保留并打印路径）；输出缓冲 8MB 上限（截断标注）；失败保留证据文件；可复用产物加文件锁（锁内重读去重）。

## 8. L5-②+④ 跨机与混沌隔离矩阵（文档-only 冻结，不新建编排与 CI job）

- 已冻隔离：每场景独立 HOME（成功删失败留）+ TCP 一律 `bind 127.0.0.1:0` 取空闲端口 + UDS tick 唯一 sock + 每 turn 独立会话 + run-id 唯一防复用 home 撞 stale 快照 + 无外部 DB（真相为每 HOME `events.jsonl`）+ 输出 8MB 截断失败留证 + `FULL=1` 节流。
- 缺席标记：无容器网络命名空间/Compose 编排（`Dockerfile` 仅发布构建镜像）；无 `tc qdisc/iptables/toxiproxy` 故障注入 harness；真断线手段由环境提供，门测只验时序不造断线。
- CI 腿定义：CI 现行 hermetic（tools-cross + ci），不新增跨机/混沌 job；缺席全 Skip + 套件绿 + 零加时；在场手动重入（`CODE888_TEST_CROSS_HOST`/`CODE888_TEST_CHAOS` 透传）+ 落盘 `docs/plans/verify/cross-host-<date>.log`（格式以 `cross-host-TEMPLATE.log` 为准）；`cross-host.log` 缺席不得标 DONE。

## 9. CI runner（托管默认，自托管兜底；P03a）

- **默认**：`.github/workflows/ci.yml` 的 `ci` job 跑 `ubuntu-latest`；`tools-cross`（macOS/Windows）实验、默认关闭（仓库变量 `TOOLS_CROSS=true` 才跑）、`continue-on-error`，不阻断 Linux GA。`perf` job 仅在仓库变量 `PERF_RUNNER=true` 时进入 `[self-hosted, linux, perf]`。
- **自托管切换**：仓库变量 `CI_RUNNER`（CI 主 job）与 `RELEASE_RUNNER`（release job）填自托管标签串（如 `self-hosted,linux,code888`）；留空即托管 runner。`runs-on` 只读变量，不改 workflow 逻辑。
- **runner 引导**：`scripts/self-hosted-runner.sh configure --url https://github.com/<owner>/<repo> --token <registration-token> --sha256 <tarball-sha256> [--labels self-hosted,linux,code888] [--service]`。脚本要求 Linux x86_64，tarball 版本与 SHA256 双钉；`verify --dir <dir>` 检查已解包/已配置状态。registration token 只经 `--token`/`RUNNER_TOKEN` 输入，不打日志。
- **runner 主机前置**：`git`、`curl`、`tar`、C 工具链；FPC 3.3.1 由 workflow 从 `toolchain-fpc-3.3.1` release 资产安装；运行时需 `libgit2` 动态库。core 支持矩阵为 1.8–1.10（FFI 结构按 1.9 ABI 钉死），Ubuntu 24.04 自带的 1.7 低于矩阵，故 `ci`/`release` 统一用 `scripts/install-libgit2.sh` 从源码构建并安装 pinned 1.9.0（tarball SHA256 双钉，关闭 SSH/HTTPS 传输；远端 git 属 0.4 面）。
- **必需 secrets/vars**：`NEXTPAS_DEPLOY_KEY`（私有 core 只读部署 key）、`FPC331_SHA256`（FPC 资产 SHA256）、`MINISIGN_SECKEY` + `CODE888_RELEASE_PUBKEY`（release 签名）；`PERF_RUNNER`/`CI_RUNNER`/`RELEASE_RUNNER` 控制 runner 选择。
- **失败可见**：runner 缺失/secret 缺失时 job 直接红，不静默跳过；发布 workflow 无可用 runner 时以 `BLOCKED (external runner)` 记录并附自托管冒烟证据，不以手工发布冒充自动发布。
- **本地门不变**：自托管只替换 `runs-on`，`FULL=1 make test/check`、`release-verify`、`accept-0.3.0` 的本地口径与阈值不变。


### V02 构建生成失败取舍

| 对照仓 | 实际入口与选择 |
|---|---|
| codex `b12ac84be` | `codex-rs/code-mode-protocol/build.rs` 中schema生成用Result和`?`向上传播失败；采用依赖生成失败阻断编译。 |
| opencode `83fffc8b53` | `packages/protocol/script/build.ts` 顶层await编译命令；采用失败非零传播，保留本仓可复用闭包缓存。 |
| grok-build `2bdd1d6a` | `xai-grok-shell/build.rs` 在需要打包时返回Result、错误即停止；性能/UI锚其按需构建原则，本仓仅缺失/失效片段重建。 |
| deepseek-harness `fcc0ad46` | `scripts/run-gates.ts` 对失败/跳过依赖阻断下游并返回非零；采用失败准入，保持本仓GNU Make单源。 |
| t3code `65accaf23c` | `scripts/check-changed.ts` 复用同一影响图与已通过缓存，FAIL/TIMEOUT显式报告；采用有效缓存复用，完整GNU Make可选include案例N/A。 |

本仓选择严格include + 既有PID临时片段/成功原子替换。首次生成或刷新失败都
在执行编译前结束；生成器恢复后会自然刷新。失败时保留上次完整片段以便诊断，
只有成功生成的依赖清单参与构建。验证证据：[`closure-admission.log`](plans/verify/closure-admission.log)。
