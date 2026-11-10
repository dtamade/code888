# 0.2 完整开发规划（R-B3 起，2026-11-10）

> 单源：本文件是 0.2 阶段「做什么、按什么顺序、每刀验收」的唯一计划权威。
> ROADMAP §0 是活表（第一屏答案），本文件是计划详文；不散落第二份计划。
> 用户已全权授权 + 提供了真 LLM 端点配置，不再就方向提问。

## 0. 输入与现状（已核，不猜）

- 用户给的 opencode 端点配置（`@ai-sdk/openai-compatible`）：
  `baseURL https://api.888933.xyz/v1`、用户自有服务器 key、
  4 模型（deepseek-v4.1-flash / glm-5.3-flash / hy4free / minimax-m3.1-flash）、
  low/high/max → reasoningEffort。
- **L2 已实证**（R-B2）：`hy4free` / `glm-5.3-flash` 经真 HTTPS 发 `tool_use`
  → `WriteFile` 真写盘 → 五面 `session verify ok=TRUE`。链路通。
- **凭据已存**（R-B3 前置）：`~/.code888/provider.env`（端点/模型/stream）+ 
  `~/.code888/provider.key`（0600，凭据与配置分离），不进仓库、零 key 痕迹。
- **真实缺口**：`TryAssemble*` 装配**只认 env**（`GetEnv('CODE888_OPENAI_*')`），
  无参全局、拿不到 `TConfig`；`config.toml` 有 `provider.model/effort` 但
  **没有 base_url/api_key 键**，也无法把 config 值喂给装配。所以「下次自动用」
  目前只能每次 `export` 或手动 source，不是产品能力。
- **四家对照**（AGENTS.md §0.3 强制）：opencode `opencode.jsonc` 的 `provider`
  段持久化端点+模型、密钥走 `auth.json`（凭据分离）；codex `config.toml`
  `[model_providers.*]`（`base_url` + `env_key`，配置只存键名不存密钥）；
  grok-build / dsh config/profile + 独立凭据。**共识 = 配置持久化端点/模型、
  凭据与配置分离、env_key 指向凭据**；本仓缺「配置→装配」这条通路。

## 1. 北极星与范围边界

- **方向**：从「L2 一次性手工验证」走向「L3 持续真实使用」——让 code888 打开就能用真 LLM，配置一次、永久生效、密钥不出本机。
- **本期做**：① 凭据/端点持久化（已落本机）+ ② 产品化「config → 装配」通路 + ③ 模型/effort 可切换 + ④ 一条「开机自检真 LLM」离线门（不进 CI、用本地 mock）+ ⑤ 文档/门测/契约全同步。
- **本期不做**（明确边界，防摊半成品）：不抄四家的 48 provider / 插件生态；不做 sans-IO TUI 拆分 / contributor 抽象（§4 高地②③，等真实使用暴露问题才做）；不把公网 LLM 挂进 CI 门（AGENTS.md 禁令）；不新建第二个配置框架；不改 `v0.1.0` tag。

## 2. 按模块分刀（一次主攻一个模块，依赖排序）

> 每刀 DoD = 失败优先门测转绿 + 负控 + 四家对照结论入 CONTRACT + 文档同步 + `feat(<module>)` 提交 + ROADMAP §0 更新。串行，不并行摊半成品。

### 刀 1 — `provider`（装配层）：config 值注入装配（核心）
- **问题**：`ResolveNamedProvider` 无参、只读 env。
- **设计**（借 R-A5 的 `SetDaemonProviderName` 同形）：`provider.assemble` 增
  `SetProviderConfig(const ABaseURL, AAPIKey, AModel: string)` 一次启动期写入
  模块级单值；`TryAssemble*` 读值优先级 = **显式注入 > env > 缺省**，
  空值逐字回落（旧 env 行为零变，fail-closed 保持）。密钥经注入传入、
  **装配层不读文件**（IO 归 cli/config 层，守分层）。
- **验收**：`test_provider` 加腿——注入 base_url/key/model → `TryAssembleOpenAI`
  产出 provider 的 `ChatURL`/`APIKey` 与注入一致；env 缺省/注入覆盖/注入空回落
  三态门；负控（注入坏值不静默吞）。`make code888` + `make test-provider` 绿。

### 刀 2 — `config`（配置层）：`provider.*` 键 + 凭据分离
- **问题**：config.toml 无 base_url/api_key/key_file 键；`EnvOverlayAllowed` 白名单要同步。
- **设计**：加 `provider.base_url` / `provider.model` / `provider.effort`（model/effort 已有，复用）/ `provider.key_file`（**只存路径，不存密钥**，借 codex `env_key` 语义）。用户级 `config.toml` 写端点+key_file；`ApplyConfig` 读 key_file 内容（0600 校验）后调刀 1 的 setter。**拒绝**把密钥明文写进 config（四家共识 + 用户 key 已泄露过）。
- **验收**：`test_config` 加腿——键 schema/校验/来源(GetOrigin)/key_file 读取/缺文件 fail-closed/权限非 0600 fail-closed；负控（config 写明文 key 被 schema 拒）。

### 刀 3 — `cli`（装配接线）：启动期注入 + 模型/effort 切换
- **问题**：`TConfig.Create` 后无人把 provider 值喂给装配；`--model` 只在 analyze/tui。
- **设计**：`cli.pas` 在 `Cfg` 加载后、任何子命令分发前，调一次 `ApplyProviderConfig(Cfg)`（纯编排，读 config + key_file → setter）。`--model/--effort` 已是 CLI 旗标，确认它们经 config/injection 生效（不新增旗标）。
- **验收**：`test_phase1` / `check-cli-contract` 加腿——「有 config.toml 时无需 export 即能装配真 provider」；负控（config 缺 key_file → 退回 env/fake，不崩）。

### 刀 4 — 端到端门（scripts/e2e）：「开机自检真 LLM」离线门
- **问题**：R-B1 门用本地 mock 验 wire，但没有门验「config → 装配」这条新通路。
- **设计**：`scripts/check_provider_config_wire.py`——临时 HOME 写
  `config.toml` + `key_file`（0600）→ **不设任何 env** → 起 daemon/analyze →
  本地 mock LLM server（复用 R-B1 基建）→ 断言真 HTTP 到达 + 工具写盘；
  负控：删 config → 零 HTTP（fail-closed）。**零公网、零真 key、不进 CI 默认门**（同 R-B1 挂 `test-full-inner` 可选，或独立 `FULL=1` 门）。
- **验收**：POS + 2 负控全绿；挂 Makefile；py_compile/diff --check 绿。

### 刀 5 — 文档 / 契约 / 发布门收口
- 更新：`docs/provider/CONTRACT.md`（装配优先级不变量）、`docs/user-guide.md`（用户级配置一次配好）、`docs/plans/ROADMAP.md` §0、`docs/ARCHITECTURE-BENCHMARK.md` §7（L2→L2.5「自动装配」）、`docs/reference-codebases.md`（本刀四家对照）、`progress.md` R-B3 轮次、`CHANGELOG.md`。
- 重门：`FULL=1 make check` + `FULL=1 make release-check`（对应最终 HEAD），核对 HEAD 与提交一致；`v0.1.0` tag 不动。

## 3. 依赖与并行度

```
刀1 provider ──▶ 刀2 config ──▶ 刀3 cli ──▶ 刀4 端到端门 ──▶ 刀5 收口
（严格串行：setter → 键 → 接线 → 验证 → 文档；同层无独立可并行单元）
```
每刀内层可并行的是「读文件侦察」与「门测编写」，写文件按模块串行。

## 4. 验收标准（全局，硬）

- 「下次自动用」的可执行定义：**全新 HOME、零 env、只放 `~/.code888/config.toml` + `key_file`，`code888 analyze --local --provider openai_compat "…"` 直接回真 LLM 文本**，且 key 不进仓库、不进日志、不进任何门脚本。
- 旧行为零变：不配 config 时 fake 兜底 / env 覆盖语义逐字不变；`v0.1.0` 发布门仍 PASS。
- 四家对照写清借鉴/拒绝理由（本文件 §0 + 各 CONTRACT）。
- 不放宽任何性能门限；失败优先门测 + 负控齐全；公网 LLM 不进 CI。

## 5. 风险与裁决

- **密钥存储**：key 为用户自有服务器凭据。裁决 = 只存 `~/.code888/provider.key`(0600)，config 只存路径；门全用 dummy key + 本地 mock、零 key 落仓库。
- **core 反哺**：本规划不碰 `nextpas.core`，无需开 worktree。
- **并发写入者**：editor arc 持续合入，重门前核对 HEAD / `git status --porcelain`，不碰其文件。
- **受阻时**：任一刀遇阻塞，记录原因与替代方案，不硬凑半成品（AGENTS.md 任务持久化）。

## 5.1 执行进度（R-B3，2026-11-10）

- **刀 1 `provider` DONE**：`SetOpenAIProviderConfig` + `ConfigEnv` 单源（22 处
  GetEnv 统一收口）+ 按字段回落；`test_provider` 249/0/0 + 负控精确红→还原绿；
  provider CONTRACT §9.4。
- **刀 2 `config` DONE**：`provider.base_url/key_file/stream` 三键进 schema
  （T-25 31→34、docs 表 +3 行、`EnvOverlayAllowed` 经 `IsExtendedConfigKey`
  自动纳入）、`key_file` 进项目层禁键（六→七键）；`test_config` 72/0/0。
- **刀 3 `cli` DONE**：`ApplyProviderConfig`（读 key_file 0600 → 注入，
  fail-closed 具名错退出 3）+ `CliProviderKeyFilePermOk` 纯函数；
  cli 在 `Cfg.Validate` 后一次调用；`test_phase1` 236/0/0（含 0600/缺席/全空
  四态）。schema 计数门 81→84 同步（门禁驱动，非改阈）。
- **刀 4 端到端门 DONE**：`scripts/check_provider_config_wire.py` 三腿
  （POS 零 env 自动装配 / NEG1 0644 拒 / NEG2 无配置 fail-closed），挂
  `test-full-inner`；RC=0。
- **「下次自动用」验收达成**：全新 HOME、零 env、只放 config.toml +
  key_file(0600) → 真 HTTPS 端点回 `READY`（本机用户级配置已写好）。
- **R-B4 补充（L3 第一入口）**：`analyze` 之外的 bare/TUI 入口也吃注入（门
  `check_tui_provider_config_wire.py` 三腿全绿）；至此两条真实入口都通。
- **R-B5（阶段外延，2026-11-11）**：真 tmux/TUI 第一次真人式使用跑通
  （门 `check_tui_real_use.py` 两腿 RC=0，L3 从「未启动」→「第一次跑通」）。
- **刀 5 DONE**：文档同步（含 §7 完成度盘点）+ `FULL=1 make check` RC=0 +
  `FULL=1 make release-check` RC=0/PASS（基线 `87952bc6` = END_HEAD，无漂移；
  包 sha256 `babb6511…`；发布门内新门三腿真跑到全绿）+ 显式列文件提交
  `87952bc6`（R-B3 主体）/ 收尾文档提交。**五刀全部完成，0.2 本阶段收口。**

## 6. 终止条件

刀 5 完成、`FULL=1 make release-check` RC=0/PASS 对应最终 HEAD、工作台干净、
`v0.1.0` tag 不动、ROADMAP §0 一屏可答——0.2 本阶段收口，转 L3（真实使用反馈驱动）。
