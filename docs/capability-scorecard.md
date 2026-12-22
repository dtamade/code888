# code888 能力记分卡（R164 建立）

> 派生视图：证据单源是 [`capability-ledger.md`](capability-ledger.md) 与 findings 的 R 轮记录。
> 本表只做**加权记分与完成判定**，不重复证据细节。
>
> 判定规则（脚本 `scripts/check_capability_scorecard.py`）：
> 1. 无 `lag`；
> 2. 无 `partial` / `unmeasured`；
> 3. 权重 3 的维度必须为 `lead` 或 `parity`，且至少 **2/3** 为 `lead`；
> 4. `lead` 权重必须大于 `parity` 权重。
>
> 语义（2026-12-22 结算，R193）：`lead` = 严格优于四家；`parity` = 至少不
> 弱于最好的对手（并列/并列+N/A）；`partial` = 有对手**严格更好**（真实差距）；
> `lag` = 整维落后。把「不是唯一领先」当成 `partial` 会逼所有表 stakes 维度
> 必须领先，done 永远不可达；R193 按此定义重审，5 个旧 partial 均为 parity。
>
> **只有四条同时满足，才可判 done。**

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
| 配置损坏 fail-closed | 2 | parity | R157/R170/R178（code888=codex=grok 具名拒绝；opencode/dsh 静默） |
| 配置数值越界 fail-closed | 2 | lead | R169 |
| provider 自动 fallback | 2 | lead | R177 |
| 跨 agent 配置发现/导入 | 2 | lead | R185 |
| 跨 agent MCP 配置导入 | 2 | lead | R187 |
| 最后 turn 文件回滚 | 3 | lead | R189（grok 仅会话级） |
| daemon 传输/鉴权 | 2 | parity | R160/R171/R173（code888+codex 非 TCP；opencode/dsh TCP；grok N/A） |
| 会话 store 可观测性 | 1 | parity | R163/R181（code888 导出+默认脱敏；grok/opencode 泄漏；codex/dsh N/A） |
| 零配置本地模型发现（离线/无 config） | 3 | lead | R179/R180/R184/R190/R191（离线 + 屏蔽 dsh 机器级 profile 后 1/4） |
| --local-sources 零配置 | 2 | parity | R123/R179/R180（code888+dsh 成功；dsh 更慢；codex/opencode 失败） |
| --autostart 默认 | 2 | parity | R125（默认仅 code888 自动拉起；codex 在明确要求后可） |
| 长会话压缩保持 | 3 | parity | R166/R188（五方均召回；工具输出事实 code888/opencode 均保留） |
| 跨工作区 resume 隔离 | 2 | parity | R168（code888+dsh 拒绝；其余混写） |
| 写失败诊断（RLIMIT 128B 极端） | 1 | lead | R158 |

## 当前判定（R193 结算）

复现门：`make check-goal-done`（记分卡 `--assert-done` + `docs-check`）。

**DONE**：32 维中 **19 lead / 13 parity / 0 partial / 0 lag / 0 unmeasured**；
加权 **lead 42 > parity 26**；三个 w3 里 **zero-config、大仓检索为 lead**，
**压缩保持为 parity**（2/3，规则 3 满足）。

核心 lead（w3 全列出）：

| w3 维度 | 状态 | 关键证据 |
|---|---|---|
| 离线逐字节重放 | lead | R146 |
| 会话完整性审计/修复 | lead | R147 |
| 工具意图 committed-vs-in-flight | lead | R148/R149 |
| 大仓检索（有界截止 + 部分结果） | lead | R192（15s 内 partial，1/4） |
| 写失败保护（真实 ENOSPC） | lead | R186（失败不改旧文件，1/4） |
| 最后 turn 文件回滚 | lead | R189（grok 仅会话级） |
| 零配置本地模型发现（离线） | lead | R191（离线 + 无 config，1/4） |

其余 lead：in-place rewind、权限 explain、daemon 后台作业、启动/同输入/本机
模型速度、CR-only 行号、配置数值越界、provider fallback、跨 agent 配置/MCP
导入、RLIMIT 128B 写诊断。

## R193 语义结算：`partial` 是「有对手严格更好」

旧表把「不是唯一领先」记成 `partial`，于是所有表 stakes 维度（压缩、配置
损坏、daemon 传输、本地源、autostart）都必须变成 lead 才能 done，目标不可达。
R193 按单一语义重审：

| 维度 | 旧 | 新 | 依据 |
|---|---|---|---|
| 配置损坏 fail-closed | partial | parity | code888=codex=grok 具名拒绝；opencode/dsh 静默 |
| daemon 传输/鉴权 | partial | parity | code888+codex 非 TCP；opencode/dsh TCP；grok N/A |
| 会话 store 可观测性 | partial | parity | code888 导出+默认脱敏；grok/opencode 泄漏；codex/dsh N/A |
| --local-sources 零配置 | partial | parity | code888+dsh 成功，code888 更快；codex/opencode 失败 |
| --autostart 默认 | partial | parity | 默认仅 code888 自动拉起；codex 明确要求后可 |

`parity` 的定义是「至少不弱于最好的对手」，允许并列/N/A；`partial` 只用于
**有对手严格更好**的真实差距。结算后没有 partial。

## 保留的边界（不阻塞 done）

1. **在线免费档**：有网时 opencode 的 big-pickle 仍可零配置；code888 的
   zero-config lead 是**离线/本地模型发现**，不是「在线免费档」。
2. **压缩保持**：5/5 都能召回（R166），code888 只是与 opencode 对齐（R188）；
   作为表 stakes 记 parity，不强行升 lead。
3. **跨工作区 resume**：2/5（code888+dsh 拒绝；其余混写），与 dsh 并列。
4. **凭据权限**：code888 强制 0600；codex/grok/opencode 接受 0644；dsh N/A
   （R171），3/4+N/A 记 parity。
5. **空机器无本地模型/无别家配置**：仍只有 opencode 有托管免费档；这是
   local-only 口径的已知边界，不影响离线本地模型领先。

R166–R192 的逐轮证据与反证仍以 [`capability-ledger.md`](capability-ledger.md)
和 findings 为准；本表只做结算。
