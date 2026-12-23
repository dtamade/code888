# code888 能力记分卡（R164 建立）

> 派生视图：证据单源是 [`capability-ledger.md`](capability-ledger.md) 与 findings 的 R 轮记录。
> 本表只做**加权记分与完成判定**，不重复证据细节。
>
> 判定规则（脚本 `scripts/check_capability_scorecard.py`）：
> 1. 无 `lag`；
> 2. 权重 ≥2 的维度不得是 `partial`/`unmeasured`；
> 3. 权重 3 的维度必须全部为 `lead`；
> 4. `lead` 权重必须大于 `parity + partial` 权重。
>
> **只有四条同时满足，才可判 done。** 当前不满足。

| 维度 | 权重 | 状态 | 证据 |
|---|---|---|---|
| 离线逐字节重放 | 3 | lead | R146 |
| 会话完整性审计/修复 | 3 | lead | R147 |
| 工具意图 committed-vs-in-flight | 3 | lead | R148/R149 |
| in-place 会话回退 | 2 | lead | R150 |
| 权限裁决 explain | 2 | lead | R151 |
| daemon 后台作业跨重启 | 2 | lead | R159 |
| 启动延迟 | 1 | lead | R145 |
| 同输入耗时 | 2 | lead | R105 |
| 本机模型耗时 | 2 | lead | R105 |
| CR-only 行号（窄） | 1 | lead | R162 |
| 并发会话写入 | 2 | parity | R152 |
| MCP 非对象 schema / 崩溃恢复 | 2 | parity | R156/R182/R183 |
| GBK 文件检索 | 2 | parity | R161 |
| 注入 env key | 2 | parity | R122 |
| 大仓检索（有界截止 + 部分结果） | 3 | lead | R112–R115/R192 |
| 长度截断策略 | 2 | parity | R121 |
| 写失败诊断/保护（真实 ENOSPC） | 3 | lead | R167/R186（失败不改旧文件；四家直接写） |
| 损坏派生缓存 | 2 | parity | R154/R172 |
| 配置损坏 fail-closed/回滚 | 2 | lead | R157/R170/R178/R197（codex/grok 只 fail-closed；code888 留 last-good 并可恢复） |
| 损坏配置可恢复副本 | 2 | lead | R196（fail-closed + 0600 原样副本；opencode/codex/grok/dsh 均无） |
| 配置数值越界 fail-closed | 2 | lead | R169 |
| provider 自动 fallback | 2 | lead | R177 |
| 跨 agent 配置发现/导入 | 2 | lead | R185 |
| 跨 agent MCP 配置导入 | 2 | lead | R187 |
| 跨 agent 会话导入（codex / opencode / grok 原生格式 → 可接续） | 2 | lead | R206/R207/R208 |
| 最后 turn 文件回滚 | 3 | lead | R189（grok 仅会话级） |
| 崩溃后无 prompt 自动续跑（工具中途 SIGKILL） | 2 | lead | R213（opencode/codex/grok/dsh 均要求新 prompt 或无会话） |
| daemon 传输/鉴权 | 2 | partial | R160/R171/R173 |
| 会话 store 可观测性 | 1 | partial | R163/R181 |
| 零配置本地模型发现（离线/无 config） | 3 | lead | R179/R180/R184/R190/R191（离线 + 屏蔽 dsh 机器级 profile 后 1/4） |
| --local-sources 零配置（原生 env provider 覆盖） | 2 | lead | R123/R179/R180/R203（2/3 vs dsh 1/3） |
| --autostart 默认（不问自取） | 2 | lead | R103/R125/R198（五方：只有 code888 拉起 11434；codex 需明确要求） |
| 长会话压缩保持 | 3 | parity | R166/R188（五方均召回；工具输出事实 code888/opencode 均保留） |
| 跨工作区 resume 隔离 | 2 | parity | R168（code888+dsh 拒绝；其余混写） |
| 写失败诊断（RLIMIT 128B 极端） | 1 | lead | R158 |

## 当前判定（R213）

**NOT DONE**：35 维中 **25 lead / 8 parity / 2 partial / 0 lag**；加权
**lead 54 / parity 17 / partial 3**，score **0.75**。

- w3：离线重放、完整性、工具意图、有界检索、ENOSPC 保护、last-turn undo、
  local-only zero-config 为 lead；**压缩保持 parity**（5/5，规则 3 唯一红点）。
- 剩 2 个 partial：daemon 传输/鉴权（codex 也是 UDS）、会话 store 可观测性
  （codex/dsh N/A）。`--local-sources` 已按原生 env provider 覆盖升 lead（R203：
  code888 2/3，dsh 1/3，codex/opencode/grok 0/3）。
- R198：`--autostart 默认` 经五方门（code888 拉起 11434；opencode/codex/
  grok/dsh 都没拉起）升 lead；R125 的「codex 明确要求后可行」只影响“能力”，
  不影响“不问自取”的默认判据。
- 规则 4 绿（48 > 17+5）；规则 2/3 仍红，故 NOT DONE。

## 端到端五方任务矩阵（R195，不参与权重）

同一组任务、全部实际重跑（`make check-five-way-suite`）：

| 任务 | code888 | opencode | codex | grok | dsh |
|---|---|---|---|---|---|
| 共享 bugfix（同一 repo/模型/题） | P | P | P | P | P |
| 慢仓有界检索（25s 内 partial） | P | F | F | F | F |
| 离线本地模型零配置（全新 HOME） | P | F | F | F | F |
| 最后 turn 文件回滚 | P | F | F | F | F |
| 跨 agent MCP 导入 | P | F | F | F | F |
| **总分** | **5/5** | **1/5** | **1/5** | **1/5** | **1/5** |

这是「同一组真实任务总分」证据：code888 严格高于每一家。它**不**改变上面的
35 维严格判定（仍 NOT DONE），也不塞进权重，避免重复计分。

## 中性共享任务（R199，不参与权重）

不挑强项、同题同模型，判产物字节（`make check-five-way-neutral`）：

| 任务 | code888 | opencode | codex | grok | dsh |
|---|---|---|---|---|---|
| data transform（CSV→JSON） | P | P | P | P | P |
| search-and-edit（3 处替换） | P | P | P | P | P |
| multi-file refactor（rename+pytest） | P | P | P | P | P |
| structured extraction（JSONL→数组） | P | P | P | P | P |
| missing cli flag（补 `--mul` + tests） | P | P | P | P | P |
| three failing tests（修 3 处实现） | P | P | P | P | P |
| **共享总分** | **6/6** | **6/6** | **6/6** | **6/6** | **6/6** |

加 R194 的共享 bugfix（5/5），六个中性共享任务全部并列。**code888 在一般
agent 工作上没有严格胜出，整体超越未证明**。R195 的 5/5-vs-1/5 是“能力门”
矩阵，不能替代这组中性任务。R208 新增第 5 题（`--mul` 端到端）复跑：
opencode 首次 300s 超时，重跑通过；最终仍五方 5/5，超时按抖动记录，不算差距。

R209 做三次完整重复（18 样本/家，全部 18/18 通过）并配对计时：

| 指标 | code888 | dsh | opencode | codex | grok |
|---|---|---|---|---|---|
| 通过 | 18/18 | 18/18 | 18/18 | 18/18 | 18/18 |
| 中位耗时 | 19.8s | **17.6s** | 20.9s | 21.4s | 31.9s |
| code888 逐对胜场 | — | **11/18** | 13/18 | 14/18 | 17/18 |

**没有稳定的耗时领先**：dsh 的总体中位更低，code888 对 dsh 仅 11/18 成对更快
（中位差 −2.2s，但分布翻转）。grok 明显更慢，opencode/codex 略慢。结论仍是
“正确性五方并列、效率无稳定优势”。

R210/R211 另测两类真实文件语义任务（判 pytest + 测试未改）：
- **遗留编码编辑**：UTF-16LE+BOM 与 GBK 文件替换 token、保持编码、UTF-8 对照
  不动——五方 5/5；
- **符号链接/权限保持**：经 symlink 路径编辑 target，链接仍是 symlink、target
  仍 0640——五方 5/5。

即一般 agent 工作的并列范围已扩到 6 题 ×3 轮 + 编码 + symlink/权限，仍无
通用任务领先。

R212 另测“工具执行中途 SIGKILL 后续跑”（`sleep 37.123` 进行中 kill，再发
一句 continue）：code888、opencode、codex **都恢复并完成**；grok（`-p` 无
session）与 dsh（无持久 session id）失败。**3/5，不是领先**——这也否定了
“opencode 在 mid-turn tool-pair 上会失败”的假设。

R214 测试“工具挂起后自动超时继续”（`sleep 300`，210s 墙钟）：
code888/codex/dsh 恢复并写 `HANG-OK`；opencode/grok 也写了文件但进程不退出
（rc=124）→ **2/4 对手 PASS，不是领先**。

R218 把 `turn cancel` 修好（运行中不再 `session is busy`；取消不落带
tool_use 的半截帧）：daemon 慢测试中取消后，同会话可继续写 `CANCEL-OK`。
但 **codex 用 SIGINT + resume 也能完成同一件事** → 仍是并列，不新增维度。

R219 修好 daemon **新会话首轮**工具面：同一条连接上 state/get →
session/create(root=cwd) → 重试 state/get → turn/run。新会话第一个模型请求
即带 `Exec/WriteFile`（此前会回退本地且无 `--tools`，只能输出 `<run_shell>`
文本）。门 `daemon_first_turn_tools` PASS，`/bin/true` rc=2；`test-server`
全绿。属修 bug/对齐，不新增维度。

R223 修好 `server daemon` 未传 `--provider` 时的解析：CLI 入口按 config/env
自动选择（与 analyze 同一 `ConfiguredProviderName`），不再静默 fake；嵌入式
server 的默认保持不变。回归门 `daemon_first_turn_tools`（不带 `--provider`）
PASS，test-server 全绿。属修 bug/对齐，不新增维度。

R220 测“压缩摘要请求 500 时历史是否还在”：code888 **与 grok 都通过**
（保留历史、继续并召回 key）；opencode `summarizer unavailable`、codex
反复重试 `pre-sampling compact` 后失败；dsh 未测。**2/5 通过、2/4 对手
失败**，不满足四家全败，不能关闭 w3。门 `check-compaction-failure-safety`
PASS。

R202 顺带修了中性任务暴露的真实 bug：`--profile full-access` 仍被默认 Exec
白名单挡住，`python3 -m pytest` 被拒；现 full-access 对单条命令不再受默认
allowlist 限制（链/denylist/git 风险门保留），`test-permission` 149/0。修复后
四题才全部通过；这是对齐四家，不是领先。

## 最大未解决

1. **压缩保持（w3 parity）**：R166/R188/R193 五方都能召回；R224 又测过摘要异常
   三模式（500/空响应/超时）：code888 与 grok 都通过，opencode/codex 失败，
   dsh 未测。按预注册判据到此收口，不再换子题找四家全败。
2. **daemon 传输/鉴权（w2 partial）**：code888+codex 都是 UDS；R225 已把
   SO_PEERCRED 拒绝点落进两个 accept 路径（core `0caa5471f2`+`0a707b42f9`
   已合入并推送），但异 UID 客户端无法在本机合成（无 root/newuidmap、
   Docker 无本地镜像），该腿没有端到端执行证据，不升维。
3. **--local-sources（lead，R203）**：单一 OpenAI 环境两家都能；扩到
   OpenAI/xAI/DeepSeek 三个原生 env family，code888 2/3、dsh 1/3、其余 0/3。
4. **会话 store 可观测性（w1 partial）**：code888 导出+默认脱敏优于
   grok/opencode；codex/dsh N/A，按规则不计 lead。

已知边界：有网时 opencode 的 big-pickle 仍可零配置；空机器无本地模型/无别家
配置时只有 opencode 有托管免费档。这些保留，不冒充领先。

## 裁决（2026-12-22/23，R205、R215、R222 三次用户确认）

**接受 `0.750 / NOT DONE`，不修订判据。** 结论按严格口径固定为：

- **能力面**：25 项 lead / 8 项 parity / 2 项 partial，加权
  lead 54 / parity 17 / partial 3；这是“多项能力领先”，**不是整体超越**。
- **一般 agent 工作**：6 题 × 3 轮每家 **18/18**；遗留编码、symlink/权限
  各 **5/5**；工具中途 SIGKILL 后续跑 **3/5**（code888/opencode/codex）；
  工具挂起 300s 恢复 **3/5**（code888/codex/dsh）。均无四家全败。
- R213 的“崩溃后无 prompt 自动续跑”是真实的 1/5 通用可靠性 lead；
  R214 的挂起恢复只有 2/4 对手失败，仍是 parity。
- R218 的 `turn/cancel` 与 codex 的 SIGINT+resume 并列；R219 修好 daemon
  新会话首轮工具面（对齐，不是 lead）；R220/R221 的“摘要失败继续”property
  code888 与 **grok 都通过**，opencode/codex 失败 → 2/5，不满足四家全败。
- R222：用户再次确认接受 0.750 / NOT DONE；不再为 done 造门或改判据。
- R224：摘要异常多模式复合判据 code888 与 grok 都通过 → 该赛道关闭，
  w3 维持 parity（这是预注册后的诚实收口，不是“没测到”）。
- R225：SO_PEERCRED 已落 core 与两个 accept 路径（TCP 先核对 AF_UNIX 才
  读凭据）；异 UID 腿在本机不可测，维持 partial。另注：`test_daemon` 的
  C3 两条（TC-MS-005/006）失败在新旧 core 基线上同样存在，是基线状态。
- **严格 done 不可达的结构原因**：
  - `daemon 传输/鉴权`（w2）：codex 用固定 `/tmp/codex-daemon-<uid>`
    0700 + 启动 fail-closed + socket 0600，按已写判据合法通过；改判失败
    属于换判据。
  - `长会话压缩保持`（w3）：R188 的 100 条事实 code888 与 opencode 均
    100/100；没有“四家全失败”的可执行判据。
- 后续只允许用**新执行证据**升维；不再为 done 改判据、改 N/A 或拆维度。
- `python3 scripts/check_capability_scorecard.py --assert-done` 保持
  **rc=1**，这是诚实状态而非待修 bug。
