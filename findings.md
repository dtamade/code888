# findings — 当前结论与未落地工作台账

> **读法**：本文件是「已知结论 + 待裁决工作」的单源台账，面向新会话接手。
> 历史结论按日期倒序累加，不删；被推翻的结论标注「已撤回」并写明原因。
> 进度流水见 [`progress.md`](progress.md)，产品路线见 [`docs/plans/ROADMAP.md`](docs/plans/ROADMAP.md)。

---

## 2026-12-16 全仓 worktree / 分支收口

### 结论

| 仓 | 收口前 | 收口后 | 说明 |
|---|---|---|---|
| **code888** | 12 个 worktree（main + 11 task） | **1 个 worktree（main）** | 11 个 task 分支全部合并进 main 后删除 |
| **nextPas/core** | 60 个 worktree / 74 个分支 | **1 个主工作树**（本仓 .worktrees 下 0 个） | A+B+C 已清，D 组保留为分支 |

### code888

- `task/r49-app-seal-race-20261214` 是唯一未合入的分支（其余 10 个已并入 main）。合入前在隔离构建目录复验：
  `check-core` 252 checked / 0 missing；`check-modules` 图 6/0/0、闭包准入 **19/0/0**（含 6 条 R49 新增用例）；`git merge --ff-only` 成功。
- main 由 `f8b61967` 前进到 `666dd160`，随后 `git push origin main` 推送成功（远端 `29110fa7..666dd160`）。
- 11 个 worktree 删除前逐一确认 `git status --porcelain` 为空，全部用 `git branch -d`（已合并安全检查通过）删除。
- 结论：code888 现在「一树一分支」，main 与 origin/main 同点，无残留。

### nextPas/core

判定口径（全部为只读与可证伪判据，不靠分支名推断）：

| 档 | 判据 | 处置 |
|---|---|---|
| A | 分支 tip 是 `origin/main` 祖先 | 删 worktree + 删分支 |
| B | 分支 tree 与某个 A 档分支完全相同（`--no-ff` landing 与 task 并存的重复） | 同上 |
| C | 全部提交已按另一 hash 收录（`git cherry origin/main` 无 `+`） | 同上 |
| D | 存在真实未落地提交或未提交改动 | 保留分支，移除 worktree |

已清理的实质内容（**全部先归档**）：

- 5 个「分支已并入 origin、但 worktree 仍有未提交改动」的活 → 逐棵树做成 `snapshot/*` 快照提交后删除 worktree 与分支：
  `task/compiler-class-record-field-20261211`（205 行）、`task/core-fs-readlink-20261210`（219/36）、
  `task/http-ws-options-init-20261210`（115）、`task/llm-chat-zero-usage-20261210`（211/11）、
  `task/net-ws-push-budget-20261211`（1135/142）。
- r16 系列 5 个分支（原本与 main 同点但带未提交改动）→ 改动已并入对应分支本身（`git update-ref` CAS 写入快照提交）：
  `task/r16-stream-contract-20261213`（6021/990）、`task/r16-http-start-stop-20261213`（462/30）、
  `task/r16-idle-stop-20261213`（235/1）、`task/r16-timer-owner-20261213`（1223/168）、
  `task/r16-allocator-lifetime-20261213`（200/2）。
- exit888 三条（目录实际落在 `/projects/nextPas/.worktrees/`，与 `/home/dtamade/projects/nextPas` 为同一文件系统 inode 的可变别名，`/projects` 是独立挂载点）→ 快照提交后移除。
- r15 系列 18 个旧 task 分支与 2 个 landing worktree → 分支归档后移除 worktree；`landing/r15-core-combined-20261211` 是 r15 全线的合并点（11 提交），task 系列是它自身的历史，因此 task 重复分支删除、两个 landing 保留。

**未落地（D 组，按指令原样保留为分支，无 worktree）**：

- compiler：`task/compiler-remediation-20261211`（11 提交）、`landing/compiler-generic-field-types-20261211`、
  `landing/compiler-generic-receiver-20261210`、`landing/compiler-generic-receiver-replay-20261214`、两个 `task/compiler-generic-*`。
- r15 合并点：`landing/r15-core-combined-20261211`（11）、`landing/r15-stream-ownership-20261211`（4）与 5 条独立 task。
- 单项：`rd3-tls-tryread`（TLS TryRead/TryWrite 实际解密，1 提交）、`rd4-imap-batch-flags`（2 提交，依赖 rd3）、
  `task/r14-core-http-20261210`、`task/exit888-*`（3 个快照分支）、`task/r16-*`（5 个快照分支）、`task/llm-t07a-usage-20261214`。

### 归档位置（可恢复）

- `~/.cache/gotmp/opencode/nextpas-cleanup-20261216/keep/nextpas-refs-20261216.bundle`（311 MB，`git bundle verify` 通过，记录完整历史，含全部清理时的引用）
- `~/.cache/gotmp/opencode/nextpas-cleanup-20261216/admin-backup/`（4 个 `/projects` 别名 worktree 的 `.git/worktrees` 管理目录原件）
- 回退 tag：`baseline/cc-20261216`（清理开始时 main 的提交）

### 遗留与风险

- nextPas `main` 相对 origin 仍是「领先 2、落后 1」（本地 `29eb86219b`，含 R48/R49 期间的 core 提交），未推送——core 是共享仓，推送需单独授权。
- 5 个 `~/.grok-gate-tmp/*` 与 1 个 `~/.cache/gotmp/opencode/core-at-eac0` detached worktree 超出本仓边界，按指令未动。
- 归档 bundle 与 admin-backup 属一次性证据，确认无需回退后可删除。

---

## 恢复基线（2026-11-20 · 历史）

- code888 工作树 `task/mc1-session-ownership-20261119`，HEAD `29436b88`，干净；main 仍为 `76e5c04f`，没有合并。
- 上轮实红 `build/logs/mc1-owner/mc13-ws-red.log`：同 WS state 回复在模型屏障释放前缺失；旧夹具屏障还位于首 delta 前，必须增强后才计新验收。
- core 固定基座 `100a94635417` 的同步 WebSocket 是单 I/O owner；已有 poll-driven WS session 需要有效 H1 session context。必须核实后续已提交 core 能力，不能继续根据分支名猜测。
- 恢复后尚无生产改动；接下来先恢复可证伪测试与依赖证据。

## 夹具设计（2026-11-20 · 历史）

- `tests/server/test_http.lpr::AcceptServeProc` 已经可以真实 TCP+sniff prefix 服务一条 H1/WS 连接，复用该入口。
