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
| 最后 turn 文件回滚 | 3 | lead | R189（grok 仅会话级） |
| daemon 传输/鉴权 | 2 | partial | R160/R171/R173 |
| 会话 store 可观测性 | 1 | partial | R163/R181 |
| 零配置本地模型发现（离线/无 config） | 3 | lead | R179/R180/R184/R190/R191（离线 + 屏蔽 dsh 机器级 profile 后 1/4） |
| --local-sources 零配置 | 2 | partial | R123/R179/R180 |
| --autostart 默认 | 2 | partial | R125 |
| 长会话压缩保持 | 3 | parity | R166/R188（五方均召回；工具输出事实 code888/opencode 均保留） |
| 跨工作区 resume 隔离 | 2 | parity | R168（code888+dsh 拒绝；其余混写） |
| 写失败诊断（RLIMIT 128B 极端） | 1 | lead | R158 |

## 当前判定

- 能力领先新增**跨 agent 配置发现/导入**（R185：无 code888 config/key 时发现
  opencode 的端点，提示并一键导入；opencode/codex/grok/dsh 均不做发现/导入）；
- 能力领先新增**跨 agent MCP 配置导入**（R187：同一命令把 opencode 的 local
  MCP server（command/args/env）导入 `mcp.servers`；remote/disabled/invalid
  计数跳过；四家均无从别家导入 MCP 的入口）；
- 能力领先新增**最后 turn 文件回滚**（R189：`session undo --last --yes` 只回
  最后一个 user turn 的 `file_changes`，前序 turn 的文件改动保留；opencode/
  codex/dsh 无回滚，grok 只有会话级 `--restore-code`）；
- 能力领先新增**损坏配置可恢复副本**（R196：坏配置 rc3 fail-closed，同时留
  `config.toml.corrupt.bak` 0600 原样副本并在错误里点名；opencode 静默 rc0、
  codex/grok 只报错不留副本、dsh 崩溃/无副本）；
- **8 项**全四家能力领先 + 启动/同输入/本机模型速度领先；
- **zero-config 本地发现升 lead（R191）**：离线 + 全新 HOME + 无 agent config，
  code888 自动发现 magpie 并回复；opencode 依赖托管免费档（离线失败）、
  dsh 屏蔽机器级 profile 后 `MISSING_CREDENTIAL`、codex/grok 无本地发现。
  有网时 opencode 的 big-pickle 仍可用，因此这是 **local-only** 领先，不是
  「在线免费档」领先；
- **写失败保护** 已从 parity 升为 lead（R186）；**压缩保持 / 大仓检索** 仍是
  权重 3 并列；**跨工作区 resume** 是
  2/5 部分（code888+dsh 拒绝，codex/opencode/grok 混写）；
- 因此 **NOT DONE**：孤立领先不等于整体领先。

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
32 维严格判定（仍 0.684 / NOT DONE），也不塞进权重，避免重复计分。

## 最大未解决（按权重×差距）

1. **零配置（local-only parity，权重 3）**：按用户裁决以本地 magpie 为准；
   R179/R180 已证明空 HOME 能发现 3425 并用 `raccoon/sn-deepseek-v4-1-flash-1017`
   回复。R185 补上「已有别家配置」的路径：发现 opencode 端点、提示并一键导入。
   空机器既无本地模型也无别家配置时仍只有 opencode 有免费档；这是保留的局限，
   不再作为未完成 lag。
2. **大仓检索（lead，权重 3）**：R112–R115 五家都能找到；R192 用 3000 文件/
   10ms 慢读 FUSE（完整扫描 ~30s）证明只有 code888 能在 25s 内返回
   **部分命中**（500ms 截止），四家全部超时。
3. **写失败保护（lead，权重 3）**：R167 五家都点名；R186 证明只有 code888
   在真实 ENOSPC 下保住原文件（写前空间门 + temp/rename），其余四家直接写。
   R158 的 128B 仍是 w1 窄领先。
4. **长会话压缩保持（parity，权重 3）**：R166 五方均压缩并召回 key。
5. **配置损坏 fail-closed/回滚（lead，权重 2）**：坏语法/不可读 3/5 并列；
   R197 补 last-good 恢复（code888 唯一），该 partial 已清。
6. **凭据文件权限（partial，权重 2）**：code888 强制 0600；codex/grok/opencode
   接受 0644；dsh N/A（R171）。

R166 把压缩保持从 unmeasured 落成 5/5 并列；R167 证明真实 ENOSPC 也是
5/5；R168 修掉跨工作区静默混写（2/5）；R169 把配置数值越界提升为 1/5
领先（第 7 项）；R171 把凭据权限记为 3/4+N/A 的窄条件；R172 更正 dsh 的
投影缓存为自愈，损坏缓存改为 4/4 并列；R173 把 daemon SIGKILL 重启记为
4/4+N/A 并列，并修复显式 TCP 被忽略的回归；R174 修掉诊断中回显完整密钥的
真实泄漏，脱敏为 4/4+N/A 并列；R177 修好 provider 自动 fallback（1/4，
第 8 项）；R184 按用户裁决把 zero-config 从 lag 改为 local-only parity，
分数变为 **0.500**。这是口径裁决，不是新领先；空机器免费档仍只有 opencode。

下一步应打 **零配置 lag**（需产品/服务决策）或继续 w2 缺口（配置语法损坏 /
daemon 传输）；压缩/ENOSPC/大仓检索/损坏缓存不再是待测项。
