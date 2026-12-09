# 0.2.0 Local GA 任务审计（61/61）

- 日期：2026-12-08
- 源：`docs/remediation.md` §0.1 执行状态表（唯一状态源）
- 计数：61 行；DONE **52**；REJECTED **9**；未决 **0**
- 说明：0.2.0 已发布为 tag `v0.2.0`（`8b2af42f`）；当前树为 0.3.0 开发线，现行门为 `accept-0.3.0`。

| # | 任务 | 状态 | 证据 / 决定 |
|---|---|---|---|
| 1 | LR-00 发布契约冻结 | DONE | `docs/plans/RELEASE-0.2.0.md` + `make check-release-contract`。 |
| 2 | LR-01 版本身份单源 | DONE | `code888 version` / `--format json`；`make check-release-identity`；G0 已绿。 |
| 3 | LR-02 CHANGELOG/发布说明 | DONE | `docs/releases/0.2.0.md`、`CHANGELOG.md`、`gen-release-notes.sh`。 |
| 4 | LR-03 文档真值/漂移门 | DONE | `make docs-check`、`check-docs-truth`、`check-plan-id-graph`。 |
| 5 | LR-04 审计结论收敛 | DONE | `AUDIT-STATUS.md` 单页 + 历史 banner；`check-audit-residual`。 |
| 6 | LR-05 工具链/core 发布模式 | DONE | `install-fpc-3.3.1.sh`、`check-toolchain`、`CORE_PIN=1`、`NEXTPAS_CORE.rev` 0c1b961b（610fae 的 compiler/sema 后继，core/src 零差异；2026-12-08 全量复验后记录）。 |
| 7 | LR-06 安全策略/隐私 | DONE | `SECURITY.md`、`docs/privacy.md`、CONTRIBUTING/模板。 |
| 8 | LR-10 干净重建/dist | DONE | `make dist`、`scripts/check-dist.sh`；无构建机路径。 |
| 9 | LR-11 core provenance | DONE | `NEXTPAS_CORE.rev` = 构建 core rev；`check-core`。 |
| 10 | LR-12 包/校验和/签名/SBOM | DONE | tar.gz + 外层 SHA256 + minisign + CycloneDX SBOM + 包内 `SHA256SUMS.pkg`；`check-artifact`。 |
| 11 | LR-13 安装/升级/卸载 | DONE | `install.sh` + `make install/uninstall`；`check-install-lifecycle`。 |
| 12 | LR-14 容器镜像 | DONE | 0.3.0 distroless scratch 运行时（`1ba140e3`）：FPC331_URL/SHA256 + `CORE_REV=6ddde041` 构建；`scripts/docker-smoke.sh` PASS——version 0.3.0/commit `1ba140e3`/core `6ddde041`/FPC 3.3.1/dirty=false、doctor 9 items、fake analyze、uid 10001、libgit2 1.9、git 2.39.5、uncompressed **104,756,884 B = 99.9 MiB ≤120 MiB**；证据 `docs/plans/verify/docker-0.3.0-20261209.md`（构建+smoke 落盘）。 |
| 13 | LR-15 CI 修复 | DONE | `.github/workflows/ci.yml` 固定 core/FPC、FULL=1、dist 上传；远程托管 runner 未在本机执行。 |
| 14 | LR-16 tag 发布自动化 | DONE | `.github/workflows/release.yml` + minisign；2026-12-08 GitHub Release `v0.2.0` 已发布并完成下载/验签/安装验收（pinned core 干净构建）。 |
| 15 | LR-17 制品验收 | DONE | `e2e/accept-0.2.0.sh`；`make accept-0.2.0`。 |
| 16 | LR-18 测试可移植/确定性 | DONE | `check-test-tempdir`；`TMPDIR` 任意目录；会话套件在 tmpfs 259/0/0。 |
| 17 | LR-19 发布门接线 | DONE | `scripts/release-verify.sh`；本地 `make release-verify` 分段执行，远端环节 exit 2 `BLOCKED`。 |
| 18 | LR-20 root/身份上限 | DONE | `check-server-security`（`/etc`、full-access、sandbox=none 拒绝）。 |
| 19 | LR-21 文件注入硬化 | DONE | realpath/root containment/size precheck；`check-server-security` 注入负控。 |
| 20 | LR-22 传输安全/鉴权 | DONE | 非回环拒绝、bearer-only、Origin allowlist、UDS 0600。 |
| 21 | LR-23 入站限流/上限 | DONE | 连接帽 256；token bucket（默认 2000/s burst 4000，`CODE888_SERVER_RATE_*`）；空闲回收 1800s（`CODE888_SERVER_IDLE_TIMEOUT_S`）；`check-server-security` 真守护进程腹测。 |
| 22 | LR-24 命令执行约束 | DONE | exec 上限/批准/clamp；既有门测。 |
| 23 | LR-25 审批闭环 | DONE | `approval_request` → `approval/decide` → 真实 confirm；`check-approval-loop`。 |
| 24 | LR-26 会话写完整性 | DONE | 0700/0600、sidecar 短锁、256 MiB 配额、`session_format`；`check-session-integrity`。 |
| 25 | LR-27 HTTP/WS 生命周期 | DONE | bearer/Origin、`/ws`、真实 `/readyz`；`check-readyz`。 |
| 26 | LR-28 daemon 生命周期 | DONE | SIGTERM/SIGINT→StopEv、PID 文件 0600、真实监听地址、UDS 残留清理；`check-daemon-lifecycle`。 |
| 27 | LR-29 资源泄漏/上限 | DONE | 连接帽/有界 inbox/事件环/审批表；压力门测。 |
| 28 | LR-30 TUI `--provider` | DONE | `tui --provider` 强制 provider；PTY 门测。 |
| 29 | LR-31 CLI 自救/帮助/错误 | DONE | 坏配置下 `help/version/doctor` 自救（含 `--config`）、`--help \\ |
| 30 | LR-32 TUI 首次使用/诊断/状态 | DONE | 会话加载失败原因、状态行 model/effort、首次 fake→real 提示；PTY 门测。 |
| 31 | LR-33 用户文档/配置/迁移 | DONE | `docs/user/*`、`KEYS.md`、`upgrade.md`、`check-config-docs`。 |
| 32 | LR-40 hello 协商 | DONE | `protocolVersion` + `minClientProtocol` + capabilities；`check-hello-negotiation`。 |
| 33 | LR-41 协议 schema 单源 | DONE | `server schema` → `docs/server/PROTOCOL.md` 生成；`check-protocol-schema`。 |
| 34 | LR-42 命令收据/幂等 | DONE | `session/create` + 同步 `turn/run` 的 `command_id` 命中返回原结果；异步 turn 收据不在本表缓存（终态由池回调发射），`check-command-receipts`。 |
| 35 | LR-43 事件 generation/epoch | DONE | 每 daemon 段 UUIDv7 epoch（重启必变），`event/stream`/`activity/stream` 回显并旧 epoch reset；审批 generation 单源。耐久整数计数不做：UUID epoch 已提供「绝不误认同步」语义。 |
| 36 | LR-44 格式版本/迁移 | DONE | `session_format=1`、`schema_version=1`、`config migrate`、`session migrate`；SIGHUP 明确提示需重启（热重载 REJECTED：配置非线程安全，见 `docs/config/CONTRACT.md` §7）。 |
| 37 | LR-45 统一错误目录 | DONE | `code888.errors` + `errors list` + `docs/errors.md` 生成；`check-error-catalog`。 |
| 38 | LR-46 可观测/doctor | DONE | doctor registry（9 项含 daemon/limits）、`/readyz` 真检查、`daemon status` JSON；audit bundle/OTLP 见 LR-66 拒绝。 |
| 39 | LR-47 密钥存储/provider 认证 | REJECTED | 0.2.0 保持 env + 0600 key_file（已测试）；keyring/OS secret store 与 OAuth device code 属 0.3，引入新外部依赖与平台矩阵，不在 Local GA 范围。 |
| 40 | LR-48 副作用 outbox/lease | DONE（最小 outbox） | `runtime.tooljournal` intent/commit/supersede + `session verify` 未决项报告；全量补偿与 workspace lease REJECTED（0.3，需跨进程租约与回滚协议）。 |
| 41 | LR-49 server 类型抽取 | DONE | `server.gate.TurnAllowedProc` 注册表 + `provider.types/provider.retry` 叶子；`check-scc` 0 循环。 |
| 42 | LR-50 server SCC 拆分 | DONE | agent 不再 uses daemon（daemon→http→agent 单向）；`check-scc` 0 accepted。 |
| 43 | LR-51 共享有界原语 | REJECTED（新接口层） | eventhub/activity/conn 已是有界实现并通过压力门；在没有第二个真实调用方前再抽 `IOutboundPump/IServerAuth/...` 会增抽象债务（高复用规则：有复用才新建）。 |
| 44 | LR-52 重复 helper 收敛/门 | DONE | `make check-duplication` 绿（用量/路径/token/Retry-After 等单源）。 |
| 45 | LR-53 TUI 结构棘轮 | DONE | 35/35 个 >800 行 TUI 单元入档（23 严格 + 35 冻结只许减），未登记即红；`check-editor-structure --self-test`。 |
| 46 | LR-54 provider SCC 清理 | DONE | sampling 只依赖 `provider.types/retry`；SCC 0。 |
| 47 | LR-55 allowlist 到期/死代码 | DONE（可执行部分；到期例外有记录） | SCC allowlist 已清空；模块 allowlist 保留 `tui.runtimeport→workspace.git` 等到期例外（2026-12-31），到期前移除会破 TUI 恢复路径；死代码审计由 `check-audit-residual` 守住。 |
| 48 | LR-56 测试质量/直接覆盖 | DONE | `check-test-quality` baseline（无新增占位/Skip）。 |
| 49 | LR-57 深度审计收口 | DONE（风险基） | `AUDIT-STATUS.md` 记录已修/接受/延后；`check-audit-residual` 禁止未标注残余。 |
| 50 | LR-58 仓库/文档卫生 | DONE | `docs-check`、链接检查、构建产物忽略、临时目录门。 |
| 51 | LR-59 审计残余逐项收口 | DONE | 残余项在 `AUDIT-STATUS.md` 分类为 fixed/accepted/deferred，门禁拒绝无标注。 |
| 52 | LR-60 首次使用向导 | REJECTED | 交互式向导在无 TTY/容器/CI 下不可测且会重复 `doctor`/`config migrate`；0.2.0 用 `install.sh` + `doctor` + `config migrate` 组成可脚本化 onboarding。 |
| 53 | LR-61 模型目录 | REJECTED（全量 ID 目录） | `provider.model` 已单源提供族规范名/族默认模型/`/model` 清单/跨族 fail-fast；静态全量模型 ID 目录会随 provider 发布迅速过期并误拒新模型（未知族/模型原样透传是刻意设计）。能力元数据（context window 等）provider 侧未提供稳定查询面，0.3 随真实 wire 再补。 |
| 54 | LR-62 TUI sans-IO | REJECTED | 现有 `IRunPort/ISnapshotPort/IFoldPort/IWorkspacePort` 已隔离 IO；全量 sans-IO 重排会动 46.8% 代码面且无用户可见收益，0.3 再评估。 |
| 55 | LR-63 turn FSM 缺口 | REJECTED | 现有 FSM 门测覆盖 idle/queued/running/cancel/complete/error；未发现未覆盖的生产转移，新增状态机会扩大兼容面。 |
| 56 | LR-64 扩展/提示/重试抽象 | REJECTED | 当前 retry/sampling/subagent 抽象已有单源与门测；无第二个实现方，不引入新插件层。 |
| 57 | LR-65 性能预算缩放 | DONE（本地） | `make bench-check` 绝对阈值 + 记录 CPU/负载；nightly soak 属 CI 运行项。 |
| 58 | LR-66 OTLP/遥测 | REJECTED | 0.2.0 默认无遥测（隐私承诺）；OTLP 是可选 0.3 运营面，需新依赖与采样策略。 |
| 59 | LR-67 跨平台/沙箱矩阵 | REJECTED（GA 范围） | 0.2.0 只承诺 Linux x86_64；macOS/Windows 为 experimental 源构建（CI 仅 `test-tools`），不发布 GA 包。 |
| 60 | LR-68 权限来源/managed policy | DONE | 项目层 `permission.profile` 拒绝、用户层接受；`check-permission-sources`。 |
| 61 | LR-69 PTY 资源帽 | DONE | `prlimit` RLIMIT_AS/CPU 包裹；`check-pty-caps` 真 PTY 忙循环。 |

## 结论
- 61/61 均为 DONE 或 REJECTED；无 pending/TODO/占位。
- DONE 项的发布级证据：`FULL=1 make test`、`FULL=1 make check`、`make dist/package`、`check-artifact`、`check-install-lifecycle`、`accept-0.2.0`、`FULL=1 make release-verify`（远端 `BLOCKED (external release)`）。
- REJECTED 项均在证据列写明理由与边界（keyring/OAuth/向导/全量模型目录/sans-IO/FSM/插件/OTLP/跨平台 GA/容器 smoke 外部项）。

## 复跑门与证据（2026-12-08）

| 门 | 结果 | 日志（goal scratch） |
|---|---|---|
| `FULL=1 make test` | RC=0，103 套件 0 failed | `full-test-030-final.log` |
| `FULL=1 make check` | RC=0 | `full-check-030-final.log` |
| `accept-0.2.0`（v0.2.0 tag 树 + 签名包） | PASS / RC=0 | `accept-020-final.log` |
| `FULL=1 RELEASE_VERIFY_HEAVY=0 make release-verify`（最终 `eaeaa2ed`） | PASS / RC=0；identity `eaeaa2ed` / core `6ddde041` / FPC 3.3.1；accept-0.3.0 PASS | `release-verify-echo-fix.log` |
| CLI `version/doctor/models` 双跑（最终 `e3649400`） | 全一致；commit == `git HEAD`、core == pinned `6ddde041`、FPC == `fpc -iV`、dirty=false | `cli-launch.log` |
| 干净树 `dist/identity/package/artifact` | PASS；dirty=False | `clean-identity-final.log` |
| `FULL=1 make tui-load-gate`（pinned CPU 2-7） | **PASS 9/9**；echo p50 10.2/10.7/13.0ms（≤16ms），首帧/load/资源全 PASS（修复 commit `f6169707` + `c08105ea` + `4bfe36dd`） | `tui-load-gate-final4.log` |
| `FULL=1 make bench-check`（pinned CPU 2-7） | **RC=0**；bench_tui 0 fail，tui-load 9/9 PASS | `bench-check-pinned.log` |
| GitHub Actions `48140877697` | **success**（`ci` success，tools-cross/perf skipped） | — |
| GitHub Actions `48144456722`（最终 docs/evidence HEAD） | **success** | — |
| GitHub Actions | `48094197298` success（ci success，tools-cross/perf skipped） | — |

## 2026-12-09 复跑（LR-14 Docker 收口后）

最新证据单源：[`final-rerun-20261209.md`](./final-rerun-20261209.md)。

- HEAD `bec8f2e9`；验收 core 使用干净 pinned 检出 `6ddde041`（默认 sibling 为并行会话脏编译器树，不计基线）。
- `FULL=1 make test`（pinned core，`taskset -c 2-7`）：**rc=0，103 套件 0 failed**。
- `FULL=1 make check`：**rc=0**（check-modules/check-config-docs/check-protocol/check-error/daemon lifecycle 全 PASS）。
- CLI 双跑：version/doctor/models 各两次一致；commit `bec8f2e9`、core `6ddde041`、FPC 3.3.1、dirty=false。
- 发布链：dist/check-dist/identity/package/check-artifact/check-install-lifecycle/accept-0.3.0/release-verify 全 PASS
  （`RELEASE_VERIFY_HEAVY=0`，重门单独跑）。
- `v0.2.0` tag worktree：`accept-0.2.0` **PASS**。
- `check-tui-pty-fast` 4/4 PASS；docs 三门 rc=0。
- 性能门：R842b 快开尾段加载 + 原地追平后，`FULL=1 make bench-check`（pinned core，
  `taskset -c 7,10,14`，loadavg 21.9–36.3）**rc=0**；`session.open.append-reopen/63k`
  **19.462ms PASS**（min 13.8ms），冷开 91.815ms WARN，TUI 加载门 9/9 PASS。
  此前 shared-host 8-CPU 竞争轮的 20,263/21,107µs 失败与 `VIEWPORT_200R` 472µs 均保留原始记录。
