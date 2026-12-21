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
| MCP 非对象 schema | 2 | parity | R156 |
| GBK 文件检索 | 2 | parity | R161 |
| 注入 env key | 2 | parity | R122 |
| 大仓检索 | 3 | parity | R112–R115 |
| 长度截断策略 | 2 | parity | R121 |
| 写失败诊断（512B） | 3 | partial | R153/R158 |
| 损坏派生缓存 | 2 | partial | R154 |
| 配置损坏 fail-closed | 2 | partial | R157 |
| daemon 传输/鉴权 | 2 | partial | R160 |
| 会话 store 可观测性 | 1 | partial | R163 |
| 零配置可用 | 3 | lag | R105/R124 |
| --local-sources 零配置 | 2 | partial | R123 |
| --autostart 默认 | 2 | partial | R125 |
| 长会话压缩保持 | 3 | unmeasured | R116/R117；R165 CLI 强制 blocked |
| 写失败诊断（128B 窄） | 1 | lead | R158 |

## 当前判定

- 6 项全四家能力领先 + 启动/同输入/本机模型速度领先；
- 但 **零配置是 lag**（opencode 有内置免费档，code888 没有）；
- **写失败、压缩保持**等权重 3 维度是 partial/unmeasured；
- 因此 **NOT DONE**：孤立领先不等于整体领先。

## 最大未解决（按权重×差距）

1. **零配置可用（lag，权重 3）**：opencode 有内置免费档；code888 需要用户提供模型/端点。补齐需要外部免费模型服务，属产品/服务决策，不是本轮代码能单独解决。
2. **长会话压缩保持（unmeasured，权重 3）**：R116/R117 里对手 `compactions=0`；R165 进一步证明 **codex `exec` 不压缩、dsh 只在测试夹具、opencode/grok 低阈值需接近上下文窗口**——CLI 快测 blocked，需要每家 TUI/测试 harness。
3. **写失败诊断（partial，权重 3）**：512B 是 2/5（code888+dsh）；128B 才 1/5。真实磁盘场景下不是独有领先。

下一轮若要做压缩保持，必须为每家搭 **TUI/测试 harness**（CLI 快测已 blocked，见 R165）；在此之前它保持 unmeasured，不计领先/并列。
