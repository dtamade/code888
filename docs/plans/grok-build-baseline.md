# 三仓实读对标基线（tri-baseline）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 方法：只读实证（ls/head/sed/grep），不 `uses` 对照仓，不改对照仓。
> 对标对象以本文件为准；后续关键设计引用本基线节号，不另行实读举证。
> 核验日期 2026-09-24；本仓基线为 detached HEAD `f4cf89f`（`git log --oneline -5` 首行）。

## 0. 对照仓版本（可复核命令）

- `git -C ~/projects/grok-build rev-parse HEAD` = `a28ee2b2063426e8816e380ccea528b9de95e5da`
- `git -C ~/projects/codex rev-parse HEAD` = `a7b86b6201d35200280e3d24ca5ebccd8122d6ca`
- `git -C ~/projects/opencode rev-parse HEAD` = `b02acc1e30ef55f7f181fec8d2f241d26f022683`
- `cat ~/projects/grok-build/SOURCE_REV` = `e8563f8f182296ebb53cadb3e1eab7615d76408e`
- 本轮 Plan 断言“169 单元”已过时：实测 `ls src/*.pas | wc -l` = `172`；`ls tests/*/*.lpr tests/*/*/*.lpr | wc -l` = `56`（命令退出码 0）。

## 1. 对应子系统实读取证（路径证据，全部 ls 到，再读头）

| 主题 | grok-build（实读） | codex（实读） | opencode（实读） | code888 对应面 |
|------|--------------------|---------------|------------------|----------------|
| 会话/持久化/resume | `crates/codegen/xai-grok-shell/src/session/`（含 `chat_persistence.rs` 头 40 行：经 `PersistenceMsg` 通道持久化；`ChannelChatPersistence`）、`crates/codegen/xai-grok-subagent-resolution/src/resume.rs`（头 70 行实读：`validate_resume_identity` 只校验 type/persona，model 不设门；`TypeMismatch`/`PersonaMismatch` 双值错误）、`crates/codegen/xai-grok-session-events/src/`（`lib.rs log.rs tracker.rs types.rs`） | `codex-rs/rollout/src/lib.rs`（头 40 行实读：`SESSIONS_SUBDIR="sessions"`、`ARCHIVED_SESSIONS_SUBDIR="archived_sessions"`、rollout 录制/发现模块） | `packages/opencode/src/session/session.ts`（头 60 行实读：Effect Layer 服务、`SessionTable`/`PartTable` durable 模型）、`packages/opencode/src/storage/`（`schema.ts storage.ts`）、`packages/opencode/src/session/`（`processor.ts retry.ts status.ts` 等） | `src/code888.session.*.pas` + `docs/reference-codebases.md` §3.1（D19 已冻） |
| 权限/sandbox | `crates/codegen/xai-grok-sandbox/src/profiles.rs`（头 60 行实读：`SandboxProfile` 五档 + `ProfileConfig{extends,restrict_network,read_only,read_write,deny}` + deny 内核强制注释）、`crates/codegen/xai-grok-workspace/src/permission/`（含 `exec_risk.rs`） | `codex-rs/execpolicy/src/`（`policy.rs decision.rs rule.rs parser.rs`，ls 到） | `packages/opencode/src/permission/index.ts`（头 50 行实读：`evaluate` 未匹配回落 `ask`，`Service "@opencode/Permission"`） | `src/code888.workspace.permission.pas`（D-Deep7；`ppUnspecified` 保持旧语义） |
| 供应商/流/采样 | `crates/codegen/xai-grok-shell/src/sampling/`（`conversation.rs types.rs error.rs mod.rs`）、`crates/codegen/xai-grok-shell/src/agent/`（`model_providers.rs server.rs subagent/` 等） | `codex-rs/protocol/src/`（`models.rs items.rs prompts/` 等，ls 到）、`codex-rs/codex-api/` | `packages/opencode/src/provider/`（`provider.ts transform.ts error.ts auth.ts`）、`packages/llm/` | `src/code888.provider.*.pas`（`provider.pas` 单入口；不新增 registry/retry 单元） |
| 工具 | `crates/codegen/xai-grok-tools/src/`（`registry/`、`implementations/` 含 `memory lsp` 等、`mcp_elicitation/`、`tool_taxonomy.rs versions.rs retry.rs`） | `codex-rs/execpolicy/` + `codex-rs/core/src/` 工具执行面（ls 到） | `packages/opencode/src/tool/*.ts` 计 25 个（`ls … | wc -l`=25，退出码 0；含 `registry.ts skill.ts task.ts external-directory.ts`） | `src/code888.tools.*.pas` + `src/code888.workspace.permission.pas` |
| TUI | `crates/codegen/xai-grok-pager/src/`（`app/` 70+ 文件含 `event_loop.rs mouse.rs status_line.rs`、`scrollback/`、`slash/`、`minimal/`，ls 到） | `codex-rs/tui/src/`（`app.rs cli.rs clipboard_copy.rs clipboard_paste.rs` 等，ls 到） | `packages/tui/` + `packages/ui/` + `packages/opencode/src/cli/tui/`（ls 到包名） | `src/code888.tui.*.pas` + `src/code888.tui.runtimeport.pas`（调用方迁移面） |
| worktree/多工作区 | `crates/codegen/xai-fast-worktree/src/`（`api.rs discovery.rs auto_gc.rs db/ git/ copy/ btrfs/`，ls 到）、`.grok/worktrees` 约定 | `codex-rs` 内 git/worktree utils（`codex-rs` 计 113 项，`ls | wc -l`=113） | `packages/opencode/src/worktree/` + `packages/opencode/src/project/`（ls 到） | `src/code888.cli.worktreeops.pas` + workspace worktree 面（D26） |
| server/daemon/鉴权/HEADLESS | `crates/codegen/xai-grok-shell/src/agent/server.rs`、`headless.rs`、`leader/`、`relay/`（ls 到） | `codex-rs/app-server/` + `codex-rs/exec-server/` + `codex-rs/app-server-protocol/`（ls 到） | `packages/opencode/src/server/server.ts`（及 `routes/ auth.ts mdns.ts`）、`packages/opencode/src/cli/`（ls 到） | `src/code888.server.*.pas` + `src/code888.cli.serverops.pas` |
| 配置/密钥 | `crates/codegen/xai-grok-shell/src/config/`（`mod.rs reloader.rs watcher.rs tests.rs`）、`crates/codegen/xai-grok-config/` | `docs/config.md`、`codex-rs/config/` | `packages/opencode/src/config/`（ls 到） | `src/code888.config.pas` + `src/code888.runtime.env.pas` |

读取方式证据：上表“头 N 行实读”四处为 `sed/head` 真读（resume/chat_persistence/rollout-lib/session.ts/permission-index/sandbox-profiles）；其余为 `ls` 目录举证 + `wc -l` 计数（命令退出码均为 0）。

## 2. 布局基线（隔离决策输入）

- grok-build：`Cargo.toml [workspace]` 成员含 `crates/codegen`（`ls | wc -l`=83）、`crates/common`（`ls | wc -l`=12），另有 `crates/build` 缺席（`ls` 报无此目录）、`prod/mc`、`bin/protoc`；`grep -c '"crates/' Cargo.toml`=162（含 patch 段，原始计数不解释为成员数）。
- codex：`codex-rs/` 计 113 项（`ls | wc -l`=113）。
- opencode：`packages/` 计 32 项（`ls | wc -l`=32）。
- code888：`src/*.pas` 平铺 172 单元（`ls | wc -l`=172），无物理包目录；隔离仅靠 `scripts/check-modules.sh` 前缀正则守护（`layer()`/`core_denied()`/`wstools_denied()`，见 §3）。
- 结论引用点：物理隔离决策以本节四组计数为输入；本轮不交付物理隔离（见 Plan 第 2 条处置）。

## 3. 隔离基线（guard 现状）

- `scripts/check-modules.sh` 头 60 行实读：规则含依赖朝内（`layer()`：`protocol*=0 session/provider/config/hooks/version/shared=1 workspace/tools=2 runtime=3 cli/tui/server/promptlib=4`，注释写明与 registry L1/L2/L3 编号反向但方向一致）、RTL 禁止（范围 `src+programs+tests+benchmarks`，唯一豁免 `tests/provider/test_provider.lpr`）、`core_denied()` TC-DEP、`tui_denied()`/`wstools_denied()` allowlist。
- `docs/plans/verify/timing-baseline.txt` 实读：`time sh scripts/check-modules.sh` 基线 15.196s，复测 15.306s（+0.7%，PASS），单元数 172。
- 本轮约束：guard 只改注释映射与路径登记，不搬文件（见 Plan 第 2/7 条处置）。

## 4. 发布基线（缺席即证据）

- 缺席（`ls` 报无此文件，退出码非 0 即证据）：根 `LICENSE`、`CHANGELOG.md`、`Dockerfile`、`NEXTPAS_CORE.pin`、`scripts/check-core-pin.sh`、`scripts/gen-test-count.sh` 均不存在。
- 存在：`.github/workflows/ci.yml`（实读头 30 行：sibling clone `../nextPas/core` 或 `$HOME/projects/nextPas/core`，`make test` + `make bench-check` + `make docs-check` + `make check-modules`；pin 取码未落地）。
- `Makefile` 实测：`all: code888`；`test:` 聚合 19 门测 + `check-modules check-duplication docs-check`（`grep -n "test:"` 行 270）；无 `test-full`/`install`/`package`/`DESTDIR`/`PREFIX` 目标（`grep -n "test-full|DESTDIR|PREFIX"` 零命中）。
- `scripts/release-check.sh` 头 50 行实读：入口重编零警告 + version/help 双跑一致 + `check-modules`/`docs-check`；重型门注另跑（与 Plan 第 9 条一致）。
- 结论引用点：`release-pack-min` 以本节缺席清单为输入；LICENSE 取 Apache-2.0 本仓独立选型，CHANGELOG 取 git log，CI/Docker 走 pin 取码（见 Plan 第 4 条处置）。

## 5. 测试基线（门测边界）

- `tests/` 计 14 目录（`config fixtures phase1 promptlib protocol provider review runtime server session tools tui version workspace`）+ 56 个 lpr（`ls tests/*/*.lpr tests/*/*/*.lpr | wc -l`=56）。
- `scripts/` 计 13 项（含 `bench-check.sh check-duplication.sh check-modules.sh release-check.sh smoke_tui.py check_server_e2e.py check_idle_cpu.py check-tui-pixels.sh check-tui-resize.sh`）。
- `docs/testing.md` + `Makefile:bench-check/smoke-tui/check-idle-cpu/check-server-e2e` 为重型面；轻门为 `make test` 聚合（见 §4）。
- `make docs-check` 本轮实测退出码 0（`docs: all relative links OK`）。
- 结论引用点：`testagg-count-auto` 以本节 14 目录/56 lpr/13 脚本为输入；轻重分离（`test` vs `test-full`）以前置 light 门不含重型为界（见 Plan 第 5 条处置）。

## 6. 不确定清零清单

- Plan 诚实声明中的“`~/projects/grok-build/codex/opencode` 本轮尚未实读”清零：§1 八主题路径已 ls 到、四处头文件已真读，三仓 rev 已 pin（§0）。
- “超越结论待判”保持：本基线只给路径与现状证据，不下超越结论；超越判定留后续设计按 `docs/reference-codebases.md` §2 流程另判。
- N/A 按 §1 规则写明：grok-build 无 `Dockerfile`/`.github/workflows`（`ls` 无此文件/目录，发布走 `prod/` 内配；N/A 理由为内部发行面不在本仓对照范围）；其余主题三家均有材料，无默抄。

## 7. 后续设计引用约定

- 后续 12 任务引用本基线时注 `见 grok-build-baseline §N`（如布局引 §2、guard 引 §3、发布引 §4、门测引 §5、子系统引 §1），不再重复实读举证；对照仓演进导致路径失效时，先更新本基线 §1 后再改设计。
