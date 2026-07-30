# 密钥与环境变量草案（config 仍可薄）

> **非实现** · 仅约定名，避免写码时扯皮。  
> 挂靠：Phase 1+（`CODE888_HOME`）· Phase 2（供应商 key）见 [`ROADMAP.md`](./ROADMAP.md)。  
> 正式 schema 仍以未来 `config/CONTRACT` 为准；provider **只** `SetAPIKey` 内存注入（不落盘）。

## 建议环境变量

| 变量 | 用途 | Phase |
|------|------|-------|
| `CODE888_HOME` | 覆盖 `~/.code888`（D19 已定） | 1+ |
| `NEXTPAS_CORE` | 覆盖 core `src` 路径（构建） | 1 |
| `CODE888_OPENAI_API_KEY` | OpenAI 兼容供应商 | 2 |
| `CODE888_OPENAI_BASE_URL` | 可选网关 | 2 |
| `CODE888_CLAUDE_API_KEY` | Anthropic | 2 |
| `CODE888_CLAUDE_BASE_URL` | 可选 | 2 |
| `CODE888_PROVIDER` | 默认名：`fake` / `openai` / `claude` | 1–2 |

TOML（D9）可后写同名键；**环境变量优先于文件**（建议，实现时钉死）。

## 禁止

- 把 key 写进 git  
- provider 模块持久化 key  
- 与 `~/.grok` / `~/.codex` 混用生产密钥文件  
