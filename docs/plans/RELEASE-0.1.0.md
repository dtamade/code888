# code888 0.1.0 — 发布完成定义（历史）

> **历史文档**：本文件是 0.1.0 时点的完成判据，当前发布口径见
> [`RELEASE-0.2.0.md`](./RELEASE-0.2.0.md)。0.2.0 的整改单源见
> [`../remediation.md`](../remediation.md) 顶部 Launch Readiness。
>
> **本文件是 0.1.0「完成」的唯一判据**。完成 ≠ 无限打磨；完成 =
> 范围冻结 + 发布门在冻结 HEAD 上 RC=0 + 发布物可复现 + 真机可用 +
> 未纳入本版的项明确移到后继版本，不再作为「当前未完」挂账。
> 决策真源仍是各模块 CONTRACT；历史流水见 `ROADMAP.md` §8 与 `progress.md`。

## 1. 本版范围（冻结）

- **模块主干**：M1–M13 全部 DONE（protocol / session / provider / permission /
  git / workspace / worktree+tools / hooks / config / cli / server / tui，见
  `ROADMAP.md` §1.3）。
- **稳定性/安全/完整性链**：R921–R951 全部收口——SSRF DNS 后验与重定向
  接管（R931）、RFC 3986 URL 解析（R932）、外发脱敏覆盖裸密钥/URL 凭据
  （R933）、测试临时目录唯一性（R934/R941）、IPv6 URL 敏感 query（R935）、
  状态行错误面消毒（R936）、脱敏热路径词首快门 2.8x（R937/R940）、
  飞行记录真源对账与崩溃恢复（R926–R930）、MCP 工具目录 schema 类型门
  （R943）、发布门全链修复（R944–R951）。
- **编辑器整改弧**：R986 合入 main；随后并发 editor 深化 R990/R991
  （`overlay.state` / `reference.state` / `session.editor` 共享骨架）与 R992
  （已完成的 LSP 全弧接入命令面板，PTY 验收）一并纳入冻结。
- **真机可用性验收**：`e2e/accept-0.1.0.sh`（`make accept-0.1.0`）。

## 2. 完成判据（全部满足才算完成）

| # | 判据 | 证据 |
|---|---|---|
| 1 | `FULL=1 make release-check` 在冻结 HEAD 上 **RC=0 / `release-check: PASS`** | **`40af81d7` 上 `v010-FINAL2-release.log` RC=0 / PASS**（本版判据达成）；历史 `r951-release.log` 产品代码态亦 RC=0 |
| 2 | 发布物逐字节可复现 | `package reproducible byte-identical (sha256 b9011ba68b8c3646cc4675dcebff62c0e7eecf818f24fe87575c781f3e9fe89a)` @ 完整门 `40af81d7`；`build/code888-0.1.0.tar.gz`（发布脚本本体单跑曾得 `316f2d36…`，差异来自 R992 合入后重打包） |
| 3 | 安装/version/--help 双跑一致 | `install DESTDIR staging double-run` + `code888 0.1.0 (phase6)` 一致 + `help double-run identical (73 lines)` |
| 4 | core 消费检出干净且只读稳定 | `core tree clean (code888-core-main)` + `core worktree list stable (read-only)` |
| 5 | 发布专属重型门全绿 | crash matrix 四阶段 / server e2e / smoke-tui / pty-fast / idle-cpu / stress-setmeta lost=0 / cancel-feeder / bench-check `fail=0` |
| 5b | **真机可用性（拿到就能用）** | `sh e2e/accept-0.1.0.sh` 在全新隔离 HOME、无 API key 下 **18/18 PASS**：version/help/doctor json、fake 一问一答、session list(plain+json)/state/verify(`ok=TRUE errors=0`)/replay/export 脱敏、server schema/permission/worktree/mcp/workflow/completion、`-c` 续接后再次 verify；负控坏二进制 RC=91、二跑幂等、临时 HOME 自动清理。daemon RPC 路径与 TUI 起屏另由 `scripts/check-server-e2e.sh` / `scripts/smoke_tui.py` 覆盖（本次人工复核：RPC-first analyze `fake-reply` RC=0、`session verify ok=TRUE`、TUI 进入备用屏渲染不崩） |
| 6 | 静态门全绿 | docs-check / gen-test-count / check-core / check-modules / check-duplication / check-followup / check-codelink-anchors / check-cli-contract / check-test-tempdir / check-core-resolve-single / check-release-filter / check-session-open-cpu |
| 7 | 工作台干净、无未提交改动 | `git status --porcelain` 为空 |
| 8 | 版本标签 | `v0.1.0` tag 指向冻结 HEAD（见 §4/§6） |
| 9 | 完成定义自洽 | 本文件链接可读（`make docs-check`）、`e2e/accept-0.1.0.sh` 可执行且 `sh -n` 通过 |

## 3. 明确不属于本版（后继，不阻塞 0.1.0 完成）

这些项是**功能扩展 / 上游协作 / 可观测性改良 / 编辑器深化**，不是 0.1.0 的
缺陷或发布阻断。把它们留在「当前轮未完成」是错的；全部登记为后继版本：

| 项 | 性质 | 为何不阻塞 0.1.0 |
|---|---|---|
| **M14 codelink 适配轨** | 外部依赖（hub 五问 Q-H1…Q-H5 原文未到 + staging 联调窗口未约） | 远程接入增强，属 0.2 里程碑；本仓不代 hub 补写原文（`docs/plans/codelink-anchors.md` 已冻结回执） |
| **core `landing/mcp-schema-20261108`** | **已解决（2026-11-24）**：core 修复已在消费检出 `0569429ddd`，本仓端到端门 `TestMcpBadSchemaFailClosed` 钉住 fail-closed；此前的上游反哺阻塞（core main 他人在途脏文件 + `core-module-registry.md 186>184` 门红）不再适用 | R943 已在本仓 `SetToolDir` 收口「任何非空坏 schema 不落库」；core 侧只是让上游也具名拒绝，`landing-check` RC=0、Ready 待窗口 |
| **`McpWireListToolDefs` 异常文案通用化** | 可观测性改良 | 失败行为已 fail-closed，仅错误文案较笼统；需 stdio fake 基建 |
| **编辑器 16 TODO / 3 BLOCKED / T3.2 后续拆分** | 深化（非本版验收项） | 编辑器整改弧已合入且发布门通过；站位表 `docs/tui/STATUS.md` 为唯一后续排期源 |
| **core `text.buffer` 小文档编辑 8KB 重打包** | 上游性能候选 | R948 已按 T-17 附生成器输出重标定门限；core rope 优化属上游任务 |
| **T-23 跨进程 `session list` 选择值可见性延迟** | 已登记边界（R951） | 数据不丢（析构/turn 落盘），仅跨进程读到上一值窗口；非数据完整性问题 |

## 4. 冻结与标签

- **冻结 HEAD = `40af81d7`（= `v0.1.0` tag 指向的 commit）**：含
  R986/R990/R991/R992 editor 全弧 + `e2e/accept-0.1.0.sh` 真机验收 +
  完成定义。产品代码与构建产物在此 HEAD 上由完整发布门重新编译验证
  （binary 04:43 / package 04:44 均晚于最后提交 04:29）、真机验收复跑通过。
  tag 之后的提交（含本文档的完成态滚动）默认属于 0.2，不改变 tag 指向。
- **完整发布门在 `40af81d7` 上 `FULL=1 make release-check` RC=0 / `release-check: PASS`**
  （`v010-FINAL2-release.log`：包 sha256 `b9011ba68…` 可复现、安装双跑、
  core 干净检出只读稳定、全部 `test-full` 套件绿）。第一次冻结复跑曾因
  shared host 双门并发高负载让 test-server 两条时序腿（C9 / SHUT）误红，
  隔离独占复跑 3× 85/0/0（含这两条腿全绿、门限未放宽）后，第二次无竞争
  独占门直接 RC=0。历史完整门 RC=0 见 `r951-release.log`。
- **真机可用**：`sh e2e/accept-0.1.0.sh` 18/18 PASS @ 冻结 HEAD；发布包内
  binary 与构建产物逐字节一致、解包直接跑通 `fake-reply`；daemon RPC-first
  analyze、TUI 起屏复核通过。
- `CHANGELOG.md` 是**滚动离线快照**（头部明写「真相源为 git 历史」），当前快照
  收录至 `10687391` 属既有滚动纪律，不是发布物缺陷；发布包内
  `NEXTPAS_CORE.rev` + git 历史 + 本文件共同提供可追溯性。为避免
  「改文档 → 改发布包 → 需再冻结」的循环，0.1.0 不再滚动该快照。
- 冻结纪律：0.1.0 打 tag 后，**主线不再以「修门/打磨」为节奏**；后续工作
  以 §3 的后继项按里程碑立项，或由用户新目标驱动，不再产生
  `docs(progress): 重审计检查点` 这类零代码提交。

## 5. 一句话

**0.1.0 完成 = 上面判据全绿 + `v0.1.0` 标签落地；M14 / core landing /
编辑器 TODO 是 0.2 及以后，不是本版未完。**

## 6. 最终取证（打 tag 前回填）

| 项 | 命令 | 结果 |
|---|---|---|
| 冻结 HEAD 完整门 | `FULL=1 make release-check` | **RC=0 / `release-check: PASS`** @ `40af81d7`（`v010-FINAL2-release.log`） |
| 冻结 HEAD 真机验收 | `sh e2e/accept-0.1.0.sh` | **18/18 PASS RC=0** |
| 冻结 HEAD 发布脚本 | `sh scripts/release-check.sh` | 7 节 PASS RC=0，sha256 `316f2d36…` → 完整门复打包为 `b9011ba68…` |
| 冻结 HEAD editor 增量 | overlay/reference/commands 3 门 | 5/0/0 + 8/0/0 + 7/0/0 |
| 冻结 HEAD 构建 | `make code888` | RC=0，0 warning |
| 发布包内 binary | `cmp` + 解包直接跑 | 逐字节一致 + `fake-reply` RC=0 |
| 标签 | `git tag -a v0.1.0 -F … 40af81d7` | **已落地**（annotated，`git cat-file -t v0.1.0` = tag） |

**结论：以上判据全绿 + `v0.1.0` 标签落地 → 0.1.0 完成。M14 / core landing /
编辑器 TODO 属 0.2 及以后，不是本版未完。**
