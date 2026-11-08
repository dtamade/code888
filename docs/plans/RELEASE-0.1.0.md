# code888 0.1.0 — 发布完成定义（冻结）

> **本文件是 0.1.0「完成」的唯一判据**。完成 ≠ 无限打磨；完成 =
> 范围冻结 + 发布门在冻结 HEAD 上 RC=0 + 发布物可复现 + 未纳入本版的项
> 明确移到后继版本，不再作为「当前未完」挂账。
> 决策真源仍是各模块 CONTRACT；历史流水见 `ROADMAP.md` §8 与 `progress.md`。

## 1. 本版范围（冻结）

- **模块主干**：M1–M13 全部 DONE（protocol / session / provider / permission /
  git / workspace / worktree+tools / hooks / config / cli / server / tui，含各自
  收口与深化刀，见 `ROADMAP.md` §1.3）。
- **稳定性/安全/完整性链**：R921–R951 全部收口——SSRF DNS 后验与重定向
  接管（R931）、RFC 3986 URL 解析（R932）、外发脱敏覆盖裸密钥/URL 凭据
  （R933）、测试临时目录唯一性（R934/R941）、IPv6 URL 敏感 query（R935）、
  状态行错误面消毒（R936）、脱敏热路径词首快门 2.8x（R937/R940）、
  飞行记录真源对账与崩溃恢复（R926–R930）、MCP 工具目录 schema 类型门
  （R943）、发布门全链修复（R944–R951）。
- **编辑器整改弧**：R986 合入 main（63 卡 44 DONE / 余项见 §3 后继）。

## 2. 完成判据（全部满足才算完成）

| # | 判据 | 证据 |
|---|---|---|
| 1 | `FULL=1 make release-check` 在冻结 HEAD 上 **RC=0 / `release-check: PASS`** | `r951-release.log`（产品最终代码 `eb400d1b`）；冻结声明后复跑见 §4 |
| 2 | 发布物逐字节可复现 | `package reproducible byte-identical (sha256 b86db5e0b21d8e4e81c7f121f67817d7a5111e904f0197165d514e70f58dbe38)`；`build/code888-0.1.0.tar.gz` |
| 3 | 安装/version/--help 双跑一致 | `install DESTDIR staging double-run` + `code888 0.1.0 (phase6)` 一致 + `help double-run identical (73 lines)` |
| 4 | core 消费检出干净且只读稳定 | `core tree clean (code888-core-main)` + `core worktree list stable (35 entries, read-only)` |
| 5 | 发布专属重型门全绿 | crash matrix 四阶段 / server e2e / smoke-tui / pty-fast / idle-cpu / stress-setmeta lost=0 / cancel-feeder / bench-check `fail=0` |
| 5b | **真机可用性（拿到就能用）** | `sh e2e/accept-0.1.0.sh` 在全新隔离 HOME、无 API key 下 **18/18 PASS**：version/help/doctor json、fake 一问一答、session list(plain+json)/state/verify(`ok=TRUE errors=0`)/replay/export 脱敏、server schema/permission/worktree/mcp/workflow/completion、`-c` 续接后再次 verify；负控坏二进制 RC=91、二跑幂等、临时 HOME 自动清理。daemon RPC 路径与 TUI 起屏另由 `scripts/check-server-e2e.sh` / `scripts/smoke_tui.py` 覆盖（本次人工复核：RPC-first analyze `fake-reply` RC=0、`session verify ok=TRUE`、TUI 进入备用屏渲染不崩） |
| 6 | 静态门全绿 | docs-check / gen-test-count / check-core / check-modules / check-duplication / check-followup / check-codelink-anchors / check-cli-contract / check-test-tempdir / check-core-resolve-single / check-release-filter / check-session-open-cpu |
| 7 | 工作台干净、无未提交改动 | `git status --porcelain` 为空 |
| 8 | 版本标签 | `v0.1.0` tag 指向冻结 HEAD（见 §4） |
| 9 | 完成定义自洽 | `RELEASE-0.1.0.md` 链接可读（`make docs-check`）、`e2e/accept-0.1.0.sh` 可执行且 `sh -n` 通过 |

## 3. 明确不属于本版（后继，不阻塞 0.1.0 完成）

这些项是**功能扩展 / 上游协作 / 可观测性改良 / 编辑器深化**，不是 0.1.0 的
缺陷或发布阻断。把它们留在「当前轮未完成」是错的；全部登记为后继版本：

| 项 | 性质 | 为何不阻塞 0.1.0 |
|---|---|---|
| **M14 codelink 适配轨** | 外部依赖（hub 五问 Q-H1…Q-H5 原文未到 + staging 联调窗口未约） | 远程接入增强，属 0.2 里程碑；本仓不代 hub 补写原文（`docs/plans/codelink-anchors.md` 已冻结回执） |
| **core `landing/mcp-schema-20261108`** | 上游反哺（core main 有他人在途脏文件 + 存量 `core-module-registry.md 186>184` 门红） | R943 已在本仓 `SetToolDir` 收口「任何非空坏 schema 不落库」；core 侧只是让上游也具名拒绝，`landing-check` RC=0、Ready 待窗口 |
| **`McpWireListToolDefs` 异常文案通用化** | 可观测性改良 | 失败行为已 fail-closed，仅错误文案较笼统；需 stdio fake 基建 |
| **编辑器 16 TODO / 3 BLOCKED / T3.2 拆分等** | 深化（非本版验收项） | 编辑器整改弧已合入且发布门通过；站位表 `docs/tui/STATUS.md` 为唯一后续排期源 |
| **core `text.buffer` 小文档编辑 8KB 重打包** | 上游性能候选 | R948 已按 T-17 附生成器输出重标定门限；core rope 优化属上游任务 |
| **T-23 跨进程 `session list` 选择值可见性延迟** | 已登记边界（R951） | 数据不丢（析构/turn 落盘），仅跨进程读到上一值窗口；非数据完整性问题 |

## 4. 冻结与标签

- 冻结 HEAD：本文件提交后的 HEAD（发布门在此 HEAD 上复跑 RC=0 后打
  `v0.1.0`）。产品代码最终态 = `eb400d1b`；其后至冻结 HEAD 的提交均为
  文档/台账（`git diff --stat` 只含 `docs/`），不改变任何被测内容，因此
  `r951-release.log` 的 RC=0 与冻结 HEAD 对发布门等价。
- 冻结纪律：0.1.0 打 tag 后，**主线不再以「修门/打磨」为节奏**；后续工作
  以 §3 的后继项按里程碑立项，或由用户新目标驱动，不再产生
  `docs(progress): 重审计检查点` 这类零代码提交。

## 5. 一句话

**0.1.0 完成 = 上面 8 条判据全绿 + `v0.1.0` 标签落地；M14 / core landing /
编辑器 TODO 是 0.2 及以后，不是本版未完。**
