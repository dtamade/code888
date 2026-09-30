# 密钥与环境变量契约（M9 config 边缘 · 契约级）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> **契约级约定（2026-08-14 升级）**：本文件从「非实现草案」升级为 **config 模块契约的组成部分**；
> 正式 schema 权威仍为 `config/CONTRACT`（TOML D9），本文件钉死 **env 层**语义。
> **已落地（2026-08-15）**：M9 S5 env overlay（`TConfig.Rebuild` → `FCfg.LoadFromEnv('CODE888_')`）+
> S6 `GetOrigin`/`Origins` 来源溯源；core `LoadFromEnv` 返回映射 key 集（nextPas `8da14a304`）；
> config CONTRACT S5/S6 由「方向」升「已落地」。offline 挂靠：Phase 1+（`CODE888_HOME`）·
> Phase 2（供应商 key）· Phase 3+（D29 sandbox 等），见 [`ROADMAP.md`](./ROADMAP.md)。
> provider **只** `SetAPIKey` 内存注入（不落盘）。
>
> 裁决（2026-09-08）：**已落地转正**——S5 env overlay + S6 来源溯源 +
> 前缀漂移关闭（`CODE888_<VENDOR>_*`）均已实现，本文件转档案保留契约过程。

## 1. 变量名约定（强制）

- 环境变量统一 **`CODE888_` 前缀**；供应商类统一 `CODE888_<VENDOR>_API_KEY` / `CODE888_<VENDOR>_BASE_URL` / `CODE888_<VENDOR>_MODEL`。
- **漂移已关闭（2026-08-16）**：`src/code888.provider.assemble.pas` 原读裸 `ANTHROPIC_API_KEY` / `OPENAI_API_KEY` / `OPENAI_BASE_URL`（无前缀，与 doctor 的 `CODE888_*` 检查不一致）；
  已改名 = `ANTHROPIC_*` → `CODE888_CLAUDE_*`、`OPENAI_*` → `CODE888_OPENAI_*`（含 MODEL，测试 test-provider `TestConfiguredProvider` 同步 + openai 分支补覆盖）。

| 变量 | 用途 | 生效 |
|------|------|------|
| `CODE888_HOME` | 覆盖 `~/.code888`（D19 已定） | 1+ |
| `NEXTPAS_CORE` | 覆盖 core `src` 路径（构建） | 1 |
| `CODE888_OPENAI_API_KEY` | OpenAI 兼容供应商 | 2 |
| `CODE888_OPENAI_BASE_URL` | 可选网关 | 2 |
| `CODE888_OPENAI_MODEL` | openai_compat 模型（缺省 gpt-4o-mini） | 2 |
| `CODE888_CLAUDE_API_KEY` | Anthropic | 2 |
| `CODE888_CLAUDE_BASE_URL` | 可选 | 2 |
| `CODE888_CLAUDE_MODEL` | anthropic 模型（缺省 claude-sonnet-4） | 2 |
| `CODE888_PROVIDER` | 默认名：`fake` / `openai` / `claude` | 1–2 |

## 2. 优先级（强制钉死）

**env > `--config` 显式文件 > 项目级 config > 用户级 config**（TOML 层链，D9）。

- env 层由 core `LoadFromEnv` 注入，位于整条层链最顶层（覆盖一切文件值）。
- env 未设时回落到下一层；**不许**「写码时现场拍板」——本优先级为缺省，config/CONTRACT 可覆写但必须显式。

## 3. Core LoadFromEnv 双下划线映射规则

config 层键与 env 变量的映射由 core `LoadFromEnv` 承担（code888 不自行解析）：

- `CODE888_` 前缀剥去后，**双下划线 `__` 分隔段**映射 TOML 分段路径：`CODE888_SESSION__MAX_BUDGET` → `session.max_budget`；
  单下划线留在键名内：`CODE888_OPENAI_API_KEY` → provider 段专用键（不经通用层链）。
- 映射结果入 config 层链数据的 **env 层**（见优先级），`GetOrigin(key)` 可查来源层。
- 未知 `CODE888_*` 变量 → 忽略并告警（不崩溃）；命名冲突（同 key 多来源）以优先级裁决并在 `GetOrigin` 暴露。
- **实现（2026-08-15）**：core `LoadFromEnv(APrefix): TStringArray` 枚举 environ/环境块，映射成功
  （`TryConfigEnvNameToKey`）即 `SetValue` 并返回 key 集（nextPas `8da14a304`；builder `cskEnv` 兼容）；
  code888 在文件层 merge 完成后调用（`CODE888_` 前缀），返回值登记 env 层来源（`FEnvKeys`）。

## 4. 密钥安全条款（强制）

- auth/凭据文件（若引入）权限 **0600**；密钥 **不落盘**（TOML 不存 key，只存键名引用 env 或 auth 文件）。
- 日志/输出**脱敏**：任何 url/key 字段先过 sanitizer（core 反哺候选，登记 `nextpas-core-bridge.md` §6）再打印。
- 禁止把 key 写进 git；禁止 provider 模块持久化 key；禁止与 `~/.grok` / `~/.codex` / opencode 家目录混用生产密钥文件。

## 5. 修订

- 2026-08-14：草案 → 契约级（前缀强制 + 优先级钉死 + `__` 映射规则 + 0600/脱敏条款 + assemble.pas 漂移登记）。
- 2026-08-15：**S5/S6 落地登记** —— env overlay 层 + `GetOrigin`/`Origins`（config CONTRACT 同升）；
  core 反哺 `8da14a304`（LoadFromEnv 返回 key 集）；门测 +7（env 覆盖/回落/嵌套映射/类型/来源/热重载，
  mutation 双点红：去 LoadFromEnv → 值覆盖与 origin 用例全红）。
- 2026-08-16：**assemble.pas 前缀漂移关闭** —— 裸 `ANTHROPIC_*`/`OPENAI_*` → `CODE888_CLAUDE_*`/`CODE888_OPENAI_*`
  （含 MODEL；cli doctor 检查早已对齐，assembly 侧补上）；test-provider `TestConfiguredProvider` 改名 + openai 分支
  （key 注入）补覆盖，test-provider 61 绿；变量表补 `CODE888_CLAUDE_MODEL`/`CODE888_OPENAI_MODEL` 两行。
