# 零配置档的定位契约（R100 冻结）

> 状态：**已裁决，不再作为待改进项**。  
> 裁决时间：2026-12-20。  
> 依据：R74–R99 的跨产品实测（见 `findings.md`）。

## 1. 问题

「零配置」指：全新 HOME、无凭据、无本机模型、无共享身份。

在这一档上：

| 产品 | 结果 |
|---|---|
| opencode | **success**（内置免费档 `big-pickle`） |
| code888 | **blocked:no-model-configured**（`act 3/3`） |
| codex | fail（config-missing） |
| dsh | fail（config-missing） |
| grok | fail（not-signed-in） |

R99 已把它量化：opencode 走**外网**（4 个外部连接，端到端 5.8–11.3s），
code888 **零外部连接**、自身工作 **0.010s**，随后给出三条可执行路径。

## 2. 裁决：不做免费档

**code888 不提供内置免费模型。** 理由：

1. 免费档不是本机资源，是**远端服务**——R99 实测每次运行都要联网、都用第三方模型。
   与我们「数据不出机」的定位直接冲突。
2. 免费档的成本由服务方承担，额度会耗尽（R85 实测 opencode 出现过
   `Free usage limit reached`）。把它当作产品承诺，等于承诺一个我们控制不了的东西。
3. 「零配置就能出结果」的需求，**已经在四种情境下被满足**（R90 实测）：

   | 用户已有的东西 | 首轮表现 |
   |---|---|
   | `CODE888_*_API_KEY` 环境变量 | 直达厂商 |
   | `code888 login` 存下的凭据 | 直达厂商 |
   | 本机在跑的模型服务 | 真出结果 |
   | opt-in 共享身份 | 直达厂商 |

   只有**这四种都没有**时才是 `blocked`。这不是「零配置不好用」，
   而是「这台机器上确实什么都没有」。

## 3. 我们对「什么都没有」的回答

不是失败，是**可操作的停止**：

```
no model is configured yet. three ways to get real replies:
  A. run a model on this machine (free, stays local): ollama serve
  B. use a provider you already have a key for:      code888 login anthropic
  C. let the guided setup pick for you:              code888 init
```

每条命令都可直接执行（`make check-zero-config-guide`，12 项断言含「照抄每条命令」）。

## 4. 不再做的探索（附证据）

R100 在本机核查过「全新机器上是否有零配置可用的合法本地来源」：

| 来源 | 结果 |
|---|---|
| `~/.cache/huggingface` / `~/.cache/lm-studio` / `~/.lmstudio` | 不存在 |
| `~/.ollama/models` | 不存在（只有 `cache/model-recommendations.json`） |
| `~/.cache/llama.cpp` / `~/.cache/gpt4all` / `~/.cache/vllm` | 不存在 |
| 系统包管理器中的 ollama/llama 模型包 | 无 |
| 本机已装推理服务（llama-server / vllm / lms / koboldcpp / localai） | 无 |
| 全盘 >100MB 的 `.gguf` / `.safetensors` | **无**（最大 11MB，是词表文件） |

**结论：不存在。** 模型权重必须由用户主动获取（装 ollama 并 pull，或配置凭据）。
这不是我们没找，是没有。

## 4b. R124 补充：与 opencode 内置免费档是「各有取舍」

R124 在两种机器形态下同条件同测了两侧：

| 条件 | 第一句话有回复的是 |
|---|---|
| 空机器 **+ 有本机模型** | **code888**（0.5s、零出站）；opencode 仍走远端 |
| 空机器 **+ 没有任何模型** | **opencode**（远端 `big-pickle`）；code888 给三条可执行路径 |

**两侧各覆盖一个条件、各缺一个条件。** 所以本文档 §1 里那张表（opencode success /
code888 blocked）要读成「在**没有本机模型**的空机器上」这一行，而不是笼统的「落后」。

代价也必须写清楚：code888 的「零出站」代价是**没有兜底**；
opencode 的「永远有回复」代价是**每次出站**（实测 4 个外部连接），
并依赖第三方额度（R85 实测出现过额度耗尽）。

**这不改变 §2 的裁决**（不内置免费档）——那是主动放弃一个条件上的能力，
换取「数据不出机」。**放弃不等于落后：它是一个有代价的选择。**

## 5. 由此冻结的三条

1. **零配置档的 `blocked` 不是缺陷**，是定位。不得以「让这一档变 success」为目标改代码。
2. **`make check-first-run-baseline` 的 zero-config 档继续报告 `blocked`**，
   它记录的是「空机器的真实状态」，不是失败。
3. **若将来要改**（例如引入本地权重的自动发现），必须先改这份契约并给出跨产品对照，
   不能在一次性能或易用性改进里顺手改掉。

## 6. 与竞品的诚实对比

| 维度 | code888 | opencode |
|---|---|---|
| 空机器出结果 | 否（三条可执行路径） | 是（远端免费档，需联网） |
| 空机器出站流量 | **0** | **4 个外网连接** |
| 自身开销 | **0.010s** | 5.8–11.3s（网络决定） |
| 额度耗尽时 | 不适用 | 需自行配置（R85 实测） |

**这一档我们确实落后**，且不打算追。这不是「总体超越」的一部分，
而是一项**明确记录的产品取舍**。

## 7. 2026-12-21 用户裁决（R184/R185）

用户指定本机 magpie（`127.0.0.1:3425`，`raccoon/sn-deepseek-v4-1-flash-1017`）
为 zero-config 基准：**本机有本地模型时零配置可用，即记 parity**，空机器无本地
模型时仍只有 opencode 有免费档，局限保留、不再作为 lag 阻塞。

R185 再补「已有别家配置」的极端路径：无 code888 config/key 时发现 opencode
的端点并提示 `code888 init --import opencode`，导入后空 key 出真回复；四家实测
均不做发现/导入。这是「跨 agent 配置发现/导入」维度的领先，不是内置免费档。
