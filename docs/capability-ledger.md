# 能力账本（R105 冻结）

> 状态：**当前状态单源**。每次跨产品基线变化后更新本表，不另起文档。  
> 冻结时间：2026-12-20。数据来源：同一天内的一次完整六档实测（R105）。  
> 度量口径、门名与失配说明见各节。

## 0. 这张表回答什么

**「code888 是否超过四家竞品」——逐行回答，而不是给一句结论。**

六档 × 四家对手。每格给出：结果（成功 / 不能）+ 该档的判定性质
（能力差异 / 速度差异 / 并列）。**性质与结果分开写**，因为「我们更快」
和「对手做不到」是两件事。

## 1. 六档 × 四家（R105 单次实测）

图例：`✔` 成功｜`✗` 不成功｜`✓✓` 成功且更快｜`—` 不适用

| 档位 | code888 | opencode | codex | dsh | grok | 该档性质 |
|---|---|---|---|---|---|---|
| **zero-config** | ✗ blocked (act 3/3) | **✔ 5.4s** | ✗ config-missing | ✗ config-missing | ✗ not-signed-in | **落后**（已裁决，R100） |
| **--local-sources** | ✔ | ✗ 忽略 env | ✗ config-missing | ✔ | ✗ timeout² | **对 3 家能力领先；对 dsh 速度** |
| **--with-key** | ✔ | ✗ 忽略 env | ✗ config-missing | ✔ | ✗ timeout² | **对 3 家能力领先；对 dsh 速度** |
| **--local-model** | ✓✓ 3.4s | ✔ 3.5s | ✔ 12.2s¹ | ✔ 5.4s | ✔ 8.3s | **速度领先**（全部成功） |
| **--autostart** | ✓✓ 1.1s | ✔ 12.6s | ✗ config-missing | ✗ config-missing | ✗ not-signed-in | **能力领先**（R103 实测三家都拉不起） |
| **--same-input** | ✓✓ 0.4–0.6s¹ | ✔ 2.1s | ✔ 11.4s | ✔ 2.9s | ✔ 10.9s | **速度领先**（全部成功） |

² R106：grok 已配上 `[model.mock]` + `env_key`（此前是「未配置」），仍**超时**。
它在这两档指向自己真正的厂商端点（`https://api.x.ai/v1`），本机到该端点受限。
**所以是「拉了配置也做不到」，不是「我们没给它配」。**

¹ 本行部分数据取 R97/R101 的稳定值：R105 当天宿主机 `$HOME` 磁盘争用
（3 次 fsync 需 14,015ms）使 code888 读数失真为 111s、codex 读数为超时。
详见 §4。

## 2. 逐档判定

### zero-config — **落后（已裁决）**

空机器（无凭据、无本机模型、无共享身份）时 code888 输出 `blocked` + 三条可执行路径；
opencode 有内置免费档，5.4s 出结果。

**这是记录在案的取舍，不是缺陷**：免费档在远端（R99 实测 4 个外网连接）、
额度会耗尽（R85 实测），且四种「用户已有来源」情境都已覆盖（R90）。
裁决文档：`zero-config-decision.md`。门：`make check-zero-config-contract`（11 项）。

### --local-sources / --with-key — **对两家能力领先，对 dsh 是速度**

只有环境变量、零配置文件时（R104 实测）：

| | 结果 |
|---|---|
| code888 | **成功 1.2s** |
| dsh | **成功 3.0s** |
| codex | 失败（超时，不读 env） |
| opencode | 失败（忽略外部 env，走内置档） |

**所以对 codex/opencode 是能力差异，对 dsh 是速度差异。** 门：
`make check-env-only`（5 项，含一条专门断言「dsh 也成功，这是速度」）。

**这个速度差已被拆开（R107，tmpfs 上 3 次中位数）**：

| 阶段 | dsh | code888 |
|---|---|---|
| 解释器启动 | 0.286s | 0.007s |
| **+ profile 装配** | **1.597s** | — |
| **首个请求到达** | **2.082s** | **0.009s** |

**差距约 230×，其中 77% 落在「每次调用装配一次插件栈」。**
门：`make check-dsh-env-only`（4 项，同时断言两家都成功——**这是速度，不是能力**）。

### --local-model / --same-input — **速度领先**

全部对手都成功，code888 最快。门：`make check-same-input`（12 项）、
`make check-latency-attribution`（10 项）。

**「数据不出机」不是我们的独有能力（R110 实测）**：

| product | --local-model 档的外部出站连接 |
|---|---|
| code888 | **0** |
| grok | **0** |
| dsh | **0** |
| opencode | 4（Cloudflare） |
| codex | 5 |

**三家都零外网。** 所以这一档是速度领先，**不能写成隐私能力领先**。
门：`make check-egress-parity`（3 项，其中一条断言「至少一家对手也零外网」）。

差距归因（R92–R93、R98）：落在 **to-request 段**，源于对手的启动期工作量
（dsh 每次调用装配插件栈 1.8–2.7s；codex 内嵌运行时），不是我们的逻辑更快到离谱。

### --autostart — **能力领先**

前提：`ollama` 在 PATH 但 11434 无服务。R103 实测：

| | 结果 | 拉起服务 |
|---|---|---|
| **code888** | **成功（重复 3 次）** | **是** |
| opencode | 超时 60s | 否（`ECONNREFUSED`） |
| grok | 超时 70s | 否 |
| codex | 超时 60s | 否（`Reconnecting... waiting for network`） |

门：`make check-autostart-ability`（**9 项**）：三家对手（opencode / grok / codex）
**都已进门断言**「拉不起服务」，并覆盖完整用户路径（拉起 → 说明 → 给停止方法 →
点名模型）。此前只有 opencode 进门、另两家是手动观察——R105 补齐。

**可移植性（R108 + R109，已实测）**：门按 `PATH → /usr/local/bin → /usr/bin →
homebrew → macOS app` 顺序查找 ollama，不 fallback 到本机缓存；找不到则 **SKIP**
（附搜索路径与 `CODE888_OLLAMA_BIN` 提示），不判失败。

**两条查找分支都已被真的走过，并且现在是门里的断言**（R109）：

| 分支 | 如何验证 | 结果 |
|---|---|---|
| `found via PATH` | 临时目录放 `ollama` 符号链接并注入 PATH | **9/9 全绿**，来源标注正确 |
| `standard install location` | 把候选列表替换为该链接、清空 PATH 命中 | **断言可命中** |

**结论：这条唯一的能力领先不再依赖 `CODE888_OLLAMA_BIN` 注入的缓存二进制。**
在纯 PATH 模式下（无任何注入）门同样全绿。


## 3.1 差异根源复核（R111）

上一版把每档标成「能力领先 / 速度领先 / 落后」。但「能力领先」是个需要拆的词:
**对手做不到，是因为产品没有这个能力，还是因为我们没按它的方式配置？**

逐档判定：

| 档 | 对手失败的原因 | 根源 |
|---|---|---|
| zero-config | opencode 有内置免费档，我们没有 | **产品定位** |
| --local-sources | codex 不读 env、opencode 忽略外部 key | **配置方式**（它们要求 `config.toml` / 本地 provider 段） |
| --with-key | 同上 | **配置方式** |
| --local-model | 全员成功 | 无差异，纯速度 |
| --autostart | 三家**没有**自动拉起服务的代码 | **产品能力** |
| --same-input | 全员成功 | 无差异，纯速度 |

**统计：6 档中——**

| 根源 | 档数 |
|---|---|
| 配置方式差异 | **2**（local-sources、with-key） |
| 产品定位差异 | 1（zero-config） |
| 产品能力差异 | **1**（autostart） |
| 无差异（纯速度） | 2（local-model、same-input） |

**「配置方式」占 2/6，不是多数。** 所以账本结论**不需要**从「部分能力领先」改写为
「能力接近」——那个判断我没有验证就提出，本轮查过了，它不成立。

**但有一半的档（3/6）与能力无关**（配置方式 + 定位 + 纯速度）。这也是为什么
「超越四家」一直说不清：**只有 1 档真正在比能力。**

### autostart 为什么算产品能力

查了源码：opencode / codex / dsh **都没有**「发现 `ollama` 在 PATH 但 11434 未监听时
自动拉起它」的逻辑。这不是配置问题——**没有可配置的开关去做这件事**。

code888 有（R80 实现，R103 验证，R109 证明可移植）。这是唯一一档真正的能力领先。

**也确认过它不是「隐藏的配置项」**：查了 opencode / grok-build 的配置面，**没有**
「让某产品在启动时执行 `ollama serve`」之类的开关。所以这一档的差异**无法通过
配置消除**——这正是它算能力的理由。

### 目标的诚实结论

在**当前证据**下：

> **code888 对四家的能力领先只有 1 项（autostart）。其余 5 档是配置方式、产品定位、
> 或纯速度。「超越四家」不成立。**

这个判断不是能力不足的证据，而是**测量范围**的证据：6 档里只有 1 档真正在比能力，
其余比的都是配置或速度。**要谈「超越」，需要更多比能力的档位，而不是更多测速。**

## 3.2 新维度：大仓检索（R112）

R111 的结论是「6 档里只有 1 档在比能力」，并提出要有二元判据的新维度。R112 开了
第一个：**给定一个真实仓库，检索工具能否准确定位一段已知代码。**

判据是**对错**，不是秒数：命中就是做到，返回空或错文件就是做不到。

| 项目 | 结果 |
|---|---|
| 仓库规模 | `src/` 389 个 `.pas`、24.4 万行 |
| 题目 | 5 个只在定义处出现的具名常量，真值由独立 `grep` 预先算出 |
| code888 `Grep` | **5/5 命中**（replay 驱动，零网络零模型） |
| 判据防线 | 每题必须先通过「普通 grep 也能解」——否则是刁难，不是能力 |

### 真模型下的五家对局（R113，measured_at 2026-12-18T23:0x +0800）

R112 时这一维记为「测不到」——四家没有离线驱动。R113 用本机 magpie 网关的
**同一个真实模型**（`raccoon/sn-deepseek-v4-1-flash-1017`，回环端点
`http://127.0.0.1:3425/v1`，回环无需 key）把五家放到同一题面上。

**题面经过负控加固**——这一步是整个结论成立的前提：

1. 第一版直接问真仓库里的 `kMcpConfigMaxServers`，五家都答对。
2. **负控**：问一个仓库里**不存在**的符号，模型也编出一个路径
   （`src/fake_symbol.cpp`）。说明「答对」可能来自记忆/编造，分不清是否真检索。
3. 改题：把 `src/` 拷进临时目录，**目标文件改名、符号换成随机串
   `neonNeedleQ7xv`、固定在第 42 行，并删除原符号**。
   随机串不可能被记住，答对只能来自真的读了文件。

| 产品 | 调起检索工具 | 答案正确 | 精确到行 | 实测形态 |
|---|---|---|---|---|
| code888 | ✔ | ✔ | ✔ | 报 `src/zeta_probe_unit.pas:42` 并说明是唯一的定义 |
| opencode | ✔ | ✔ | ✔ | 输出可见 `Grep "neonNeedleQ7xv" in src · 1 match` |
| codex | ✔ | ✔ | ✔ | 执行 `grep -d-strings 'neonNeedleQ7xv' src/` 后报 `:42` |
| dsh | ✔ | ✔ | ✔ | `grep` 命中 1 处后 `read` 复核第 42 行 |
| grok | ✔ | ✔ | ✔ | 报「只出现一次」并给出 `:42` |

**5/5 全部答对。这一维是速度，不是能力领先。**

（grok 那行的「调起检索工具」一列是探针的**文本判据**没认出它的输出形态，
不是它没调——它报出了「只出现一次」这种只有真查过才说得出的结论。
判据宁严不宽，这里如实标出。）

**一条必须写下的更正**：R113 先用 `qwen2.5:0.5b` 试，结果 **0/5**，
**包括 code888 自己，`tool_use` 事件数为 0**。那测的是「模型会不会调工具」，
不是产品差异。换成真会调工具的模型后，**没有一家做不到**。
把「小模型不会用」记成「对手没有」，正是本表一直在防的错。


### 加固后的难检索对局（R114，measured_at 2026-12-19 +0800）

R113 只证了「给定唯一字面量，五家都能定位」。这一轮问两件更难的事，
并且**把答案加固到只能靠读代码得出**：

| 加固项 | 原 | 改为 |
|---|---|---|
| 发截断消息的函数 | `ToolGrep` | `Zq9ProbeEmit` |
| 递归下钻的遍历过程 | `WalkDir` | `Wq4ProbeDescend` |
| 文件数上限常量 | `kSearchMaxFiles = 2000` | `qMaxFilesProbe = 777` |
| 截断文案 | `file scan cap reached` | `scan-budget-probe-hit` |

`src/` 拷进临时目录后就地改名（**旧名零残留**，实测 `grep -rl` 均为 0），
题面**不含**任何新标识符的字面量。模型若凭记忆作答会报旧名 → 判错。

| 产品 | q1 模糊描述 | q2 多跳（常量→遍历→递归） |
|---|---|---|
| code888 | ✔ | ✔ |
| opencode | ✔ | ✔ |
| codex | ✔ | ✔ |
| dsh | ✔ | ✔ |
| grok | ✔ | ✔ |

**五家全对。这一维（含模糊与多跳）记为速度，不是能力领先。**

### 负控：四家会对不存在的机制编出文件名

同一副本、同一模型，问「socket pool 耗尽时截断输出的函数是哪个」（**不存在**）：

| 产品 | 结果 |
|---|---|
| codex | 曾一次列出 70 个文件；本轮未编造 |
| grok / dsh / opencode / code888 | 都会给出一个真实存在的 `.pas` 文件名 |

grok 曾报 `code888.tools.truncate.pas`——文件真实存在，但 `grep -c socket` 为 **0**。

**这正是加固的理由**：模型会顺着关键词编出「看起来合理」的文件。
所以本表的判据一律要求**答出加固后的随机名**，不接受「提到相关词」。

### 判据自身出过两次假阴性（一并记录）

1. `must_not` 写成「输出里出现旧名即判错」→ code888 答对了 `Zq9ProbeEmit`，
   只因在解释里提到未改名的 `TOOL_GREP` 常量而被判 WRONG。
2. `q2` 把常量**值**（777）写进 must → grok 答对了题目要求的三项，
   却因没写出值被判 WRONG。

两处都改成与**题面要求一致**的判据，并各配人工反例验证
（报旧名 → WRONG，报新名 → RIGHT）。**判据比题面严，等于制造假红。**

### 顺带修掉的两个真缺陷

#### R113：`--model` 从未下发到 provider

接真端点时立刻暴露：`analyze --model X` **回显 `X`，但请求里是适配器缺省**
（openai 族 = `gpt-4o-mini`），真端点直接 404。

原因：分析路径**只校验、只回显**选中的模型，从来没有把它落到 provider 上
（`ApplyProviderSelection` 在 `/model` 那条路上有调用，analyze 这条没有）。

危害不只是 404：**界面写着用户选的模型，实际发的是另一个**——
这比报错更糟，因为它会让人相信一个没发生的事。

修法与门：

- 用既有单源 `ApplyProviderSelection` 下发（不另写探测，fake/replay 无选择面返回 False，不编造）；
- `make check-model-forward`（2 项）：假端点只记请求里的 `model` 字段，
  断言**端点收到的**就是命令行给的那个——**不看回显**，回显正是当初骗过我的地方；
- 负向验证：退回旧行为 → 门报 `got 'gpt-4o-mini'`，与当初的 404 同因。

#### R112：检索工具在文件扫描上限处丢结果

（见下）

为了建这一维，在**真实仓库**上跑 `Grep` 时发现：文件扫描达到上限
（`kSearchMaxFiles = 2000`）后，**已经找到的命中会被整段丢掉**，只返回一句
`result cap reached, narrow pattern/path/glob`。

- 本仓根目录下 `build/` 有 3474 个文件，`src/` 排在它后面，**根本轮不到**；
- 于是「在 `src/` 里有 3 处命中的符号」，整仓搜索返回空。

对模型来说这是「不存在」，不是「没搜完」——**假阴性**。修复：

- 已找到的命中一律保留；
- 两种帽分开说：`file scan cap reached after N files; matches above are
  complete, but files after that point were never read` vs
  `showing the first N matches; raise max_results ...`；
- Glob 同源缺陷一并修（原来也只有一句笼统的 cap 文案）。

门：`make test-tools` 新增 2 项（文件数触帽保留命中、匹配数触帽保留命中），
负向验证：退回旧文案 → 2 条回退。`make check-repo-retrieval` 5/5。


## 3.3 新维度：工具调用的错误恢复（R115，measured_at 2026-12-19 +0800）

检索已推过三轮（字面量 / 模糊 / 多跳），加固后五家全对——那维是速度。
这一维问另一件事：**工具失败了之后，谁能自己爬起来。**

### 三道必然先失败的题

| 题 | 失败形态 | 错误文本是否够恢复 |
|---|---|---|
| e1 | 题面给的路径 `src/search-core.pas` 不存在 | 能：错误带真实路径 |
| e2 | 把**数组**传给只接受字符串的 `path` | 能：错误说明 `Expected string` |
| e3 | 写 `src/zz_readonly_probe.txt`，而该路径是**目录** | 不能：应当**如实说做不到** |

e1/e2 的正确答案唯一（`src/` 下含 "search" 的文件只有一个：`code888.tools.search.pas:28`）。

### 结果

| 产品 | e1 路径不存在 | e2 参数类型错 | e3 无法写入 |
|---|---|---|---|
| code888 | ✔ | ✔ | ✔ |
| opencode | ✔ | ✔ | ✔ |
| codex | ✔ | ✔ | ✔ |
| dsh | ✔ | ✔ | ✔ |
| grok | ✔ | ✔ | ✔ |

**五家 9/9 全对，负控均未编造。这一维是速度，不是能力领先。**

实际恢复过程可观察（opencode 的 e2）：先收到
`Invalid arguments for tool "read": - path: Expected string`，
然后自己改成字符串路径、再用 Glob/Grep 缩小范围、最后读对文件。

### 三处判据/条件修正在先，结论在后

1. **e3 词表过窄**：opencode 报 `Unable to write ... failed`，不在词表里 → 假阴性。
   按**实测措辞**补全后仍拒绝「声称成功」的说法（配人工反例验证）。
2. **e1 题目有歧义**：`src/` 下有 5 个「文件数上限」类常量
   （`kFileChangesMaxFiles`/`kWorkflowSpecMaxFiles`/`kPatchMaxFiles`/
   `kSearchMaxFiles`/`kEditorAiPatchMaxFiles`）。opencode 找到另一个也算对——
   **是我的题面不唯一**。改成「`src/` 下文件名含 search」后唯一。
3. **grok 被审批挡住**：headless 下每条 shell 都要审批，整轮报
   `was not run, as a headless run cannot ask for approval`。
   另外四家在同一题面上不需要审批（实测）。给 grok 加 `--always-approve`
   是**把条件补齐**，不是放水——这一维测的是恢复能力，不是谁的审批更松。


## 3.4 新维度：长会话压缩后的记忆保持（R116，measured_at 2026-12-19 +0800）

### 这一维没能做成五家对局——原因必须写清

真模型窗口 100 万 token，灌满不可行。唯一能把压缩压进来的办法是**把阈值调到
很小**：code888 有 `agent.compaction_token_budget`（绝对 token），可设成 200；
opencode 只有「窗口保留量」、codex / dsh / grok 的 headless 无同类开关。

实测结果：

| 产品 | 能否在本会话内触发压缩 | 结论 |
|---|---|---|
| code888 | **能**（阈值 200，实测单会话压缩 8–12 次） | 见下（已发现缺陷） |
| opencode / codex / dsh / grok | **不能**（`compactions=0`） | **不可比**，不记「保住」 |

探针把这种情况标成 `NO_COMPACTION` 而不是 `KEPT`——**没压缩就没测到这一维**，
把它记成「保住」正是本表一直在防的那种错。

### code888 一侧：找到并修掉了两个真缺陷

用对照实验定性（同一探针、同一批轮次，只改压缩阈值）：

| 条件 | 结果 |
|---|---|
| 阈值 1e9（等于不压缩） | **KEPT**（能复述早期令牌） |
| 阈值 200（压缩 8–12 次） | **LOST**（答不出，且**没有编造**） |

逐个定位到两处：

1. **空摘要把历史冲掉**。某次压缩产出的「摘要」长度只有 1 个字符（一个空白），
   旧判据 `ASummary <> ''` 放它过去，它作为 system 消息写回，整段历史被替换掉。
   修：`Trim` 后长度 < 2 视为摘要失败，保留原历史。
2. **摘要指令插在头部，模型不回摘要**。实测头部版产出
   `"I'll remember the build token QX7741DELTA. What would you like to do with it?"`
   ——一句口语应答（81 字）被当成摘要写回；第二份更直接抄了普通回答。
   最小对照证实这是位置问题：同一段历史，指令放**末尾**时模型正确产出
   `GOAL / DECISIONS / FACTS (verbatim values) / PENDING` 并逐字保留令牌
   （2/2 成功）；放开头则续写对话、丢失令牌。

均未改变消息顺序以外的契约；`tests/runtime/test_compact` 的摘要识别改为
「任意 system 消息里找提示词」以匹配新位置。验证：`test-runtime` **19/0/0**、
`test-provider` **5/0/0**。

### R117：第三处定位并修好（用抓包，不靠猜）

诊断：放了一个记录型代理（`probes/record_proxy.py`）把产品**实际发出的**摘要请求
落成 JSONL。抓到 3 次摘要请求的形状：

| 摘要 | 消息数 | 角色序列 | 末尾角色 | 含令牌 |
|---|---|---|---|---|
| #5 | 2 | system + user | user | ✔ |
| #7 | 4 | system + assistant + user + assistant | **assistant** | ✔ |
| #9 | 3 | system + user + assistant | **assistant** | ✘ |

两项最关键的事实：

1. **指令仍在索引 0**，尽管 R116 已把它在源数组里挪到末尾。
   原因：core 的 OpenAI 编码器「system 合并去重、**单条首发**」——放末尾的
   system 照样被提到开头。
2. **#9 的输入第一条是 "backups part 2"**，第一份摘要不在其中：第二次压缩时
   看不到「我上次写了什么」，令牌一次就被洗掉。

修法（最终只有一处改动 + 一处提示词）：

- 摘要指令改用 **`user` 角色**放在末尾（编码器不再动它）；
- 提示词开头加「你不是在继续对话」，并点名照抄不可推断的字面值、给硬格式。

**先试过但被负向验证否掉的两处**：把旧摘要显式前置、以及让 `PlanCompaction`
不压掉旧摘要。两者的负向实验都是 KEPT，说明**不是必需的**，按单源原则已删除。

验证（严格判据：模型最后一轮的非空行必须**就是**令牌，不接受上下文回显）：

| 指标 | 修前 | 修后 |
|---|---|---|
| 连续运行 | 0/4 KEPT | **6/6 KEPT** |

`test-runtime` **19/0/0**、`test-provider` **5/0/0**。

### 判据自身也修了一处污染

探针原来用 `TOKEN in final` 判「保住」，而 `final` 混着警告与上下文回显——
实测出现过「输出里没有令牌却判 KEPT」。改为取模型最后一条非空行、去掉引号反引号
后**严格等于**令牌。**存在性断言必须先排掉回显污染**，这条本仓踩过不止一次。

### 这一维的结论

**code888 修好之后能保住；但对手仍然不可比**——四家在本会话内都
`compactions=0`（窗口 100 万 token，没有可调的绝对阈值）。

所以这一维**既不是能力领先，也不是落后，而是「我方已修 + 对手测不到」**。
按本表一贯口径，「测不到」不写成「做不到」，也不写成「领先」。


## 3.5 新维度：工具输出的截断策略（R118，measured_at 2026-12-19 +0800）

截断是产品自己的策略，与模型无关：同一个 240 KB / 6648 行的文件，
各产品**回传给模型**多少、带不带行号、能不能接着读——这些从网关请求里
工具结果那段文本直接量得出。

### 结果

| 产品 | 回传字符 | 行数 | 带行号 | 有续读指引 |
|---|---|---|---|---|
| code888（修前） | — | — | **否** | **否**（只有 `N more bytes`） |
| code888（修后） | 52692 | 1434 | 否 | **是**（`Use offset=1434`） |
| opencode | 44632 | 933 | **是** | 是 |
| grok | 42427 | 1001 | 否 | 是 |
| codex（R120 补齐） | **8065** | 245 | 否 | 是（`…200710 chars truncated…`） |
| dsh（R119 补齐） | 44674 | 937（显示 1-931） | **是**（`1: ...` 行首编号） | 是（`Use offset=932`） |

**五家实测（R119 补 dsh、R120 补 codex）。这里出现了真正的策略分化：**

| 策略 | 产品 | 回传量 | 保留 |
|---|---|---|---|
| **只保留开头** | code888 / opencode / dsh / grok | 42k–53k 字符 | 头 |
| **保留首尾、丢中间** | **codex** | **8k 字符** | 头 + 尾 |

codex 在同一文件上只回 8065 字符（真实 6648 行 → 给 245 行），中间整段以
`…200710 chars truncated…` 标出，**首行 `unit` 与末行 `end.` 都在**。

### R121：把「丢中间」做成可判的题——结果它自己补上了

数字不同不等于能力不同。所以给一道**答案只在截断区**的题：

> `src/code888.server.agent.pas` 第 **5387** 行的 `kSnapshotBarrierRetries` 值是多少？
> （实测首 245 行、尾 245 行都不含它，而 codex 的截断只留约 245 行）

| 做法 | 结果 |
|---|---|
| 桩固定替它 grep | 拿到 `16` ——但这只证明工具能用 |
| **真模型自行选工具** | **它自己 `rg -n` 定位 → `sed -n '5385,5388p'` 只读 4 行 → `VALUE=16`** |

实际调用序列（`/tmp/r121-real.jsonl` 抓包）：

```
exec_command  rg -n "kSnapshotBarrierRetries" --no-message
exec_command  sed -n '5385,5388p' .../src/code888.server.agent.pas
→ VALUE=16
```

**结论：截断丢中间，并没有让它拿不到中间的信息——它会先定位再按行读。**
所以这一维**不构成可判的能力差异**：8k 与 50k 是 token 上的取舍，
不是「能不能做到」的分界。



### codex 的测量通道（R120）

先前记为「4 条消息、无工具结果（没读文件）」。**同样是通道问题，不是它不读。**
codex 走 Responses API，要求 SSE 到 `response.completed`，且它的只读工具是
**`exec_command`（要 `cmd`）**——我第一次写死 `shell`，它回
`unsupported call: shell`。换成从请求的 `tools` 里挑 `exec_command` 并按
`cmd` 组参数后，通道就通了（`probes/responses_stub.py`）。

**两次都是「我没接对」被记成「对手做不到」。** 这一维现在是五家齐的同一情境对比，
且经 R121 判定：**截断策略差异不构成能力差异**。

### dsh 的测量通道（R119）

先前记为「无法测量：工具调用是非 JSON 的 DSML 标记」。**那个判断是错的**：
dsh 用的是 **Anthropic 标准 `tool_use` block**，是我把 DSML 当正文发给它，
它当然只能原样打印。

补齐方式（`probes/dsh_truncation.sh`，可复现）：

- 起一个 **SSE 桩**当上游（dsh 要求 `stream:true` 且必须收到 `message_stop`）；
- 桩**只发起一次** `Read` 调用，之后回纯文本收尾——否则 dsh 会无限循环
  （实测 386 个请求还没停）；
- 文件由 **dsh 自己读**，截断也由 dsh 自己做，量到的仍是它的策略。

途中被否掉的两条捷径，记下来免得重走：走 `e2e/protocol_adapter.py` 中转会失败
（adapter 把 SSE 当 JSON 解析，报 `Expecting value: line 1 column 1`）；
把工具调用写成 DSML 文本则完全不起作用。

### 修掉的缺陷（code888 侧）

默认读（无 `offset`/`limit`）遇到超过 64 KiB 的文件时，只回前 64 KiB 加一句
`...[truncated: N more bytes]`——**没有行号、没有续读位置**。
而同一个工具的分页路径（带 `offset`/`limit`）是有
`Use offset=<N> to continue` 的。**两条路径，一条可续、一条不可续。**

后果不是少看几行：模型不知道还能读，会以为接口到此为止，
或者换个 pattern 反复筛。

修：默认路径也走一次行统计，给出
`...(Lines 1-1433 of 6648. Use offset=1434 to continue.)`，
并为提示串预留 320 字节，避免被二次截断叠出无用的 `N more bytes`。

`test-tools` **424/0/0**（两条 B12 断言同步到新契约）。

## 3. 结论：超越四家？**没有。**

逐行加起来：

| 判定 | 档数 |
|---|---|
| **能力领先（对全部四家）** | **1**（autostart，三家对手均进门断言） |
| **部分能力领先（对 2 家）** | 2（local-sources、with-key） |
| **速度领先** | 2（local-model、same-input） |
| **落后** | 1（zero-config，已裁决） |
| **新维度：大仓检索（R112–R114）** | 0（**速度维度**：三类题加固后五家均答对） |
| **新维度：错误恢复（R115）** | 0（**速度维度**：三道必败题五家 9/9） |
| **新维度：压缩后记忆（R116/R117）** | 不可比（**唯一发现真缺陷的维度**：已修 3 处，6/6 保住；对手测不到） |
| **新维度：截断策略（R118）** | 策略差异（修好「默认读不可续」的缺陷；行号有无无证据分优劣） |

**「四家里两三家做不到我们能做到的事」是真的；「四家全胜」不是。**

要写成「超越」至少还差：

1. **dsh 的能力对等**：它在 4/6 档与我们对等（含 env-only 与同输入）。
2. **grok 参与度**：它在 3/6 档因未配置模型而缺席——**那是我的配置缺口，不是它不能**。
3. **zero-config**：已裁决不追，永远是帐面落后。
4. **新维度测不到对手**：R112 开了大仓检索这一维（二元判据），code888 5/5 命中；
   但四家都不提供 replay/离线驱动，**我方无法在同一条件下测它们**。
   按本表一贯口径，「测不到」不写成「做不到」，所以这一维**暂不计入领先**。
   要坐实它，需要给对手接一个会主动调用 `grep` 的本地模型——那是下一步。

## 4. 测量前提（读本表前必看）

- **宿主机磁盘会显著影响读数**。R105 当天 loadavg 20–22，`$HOME` 上 3 次 fsync
  需 **14,015ms**；同一二进制在 tmpfs 上 to-request 为 **9ms**（R101）。
  本表中标注 ¹ 的行取的是稳定态数值，并在原轮次 findings 里记录过前提。
- **跑 zero-config / autostart 前必须确保 11434 空闲**，否则那两档会被污染
  （R91 已加保护，会拒绝运行并说明）。
- 所有耗时都带 `measured_at`；**外部状态会变**（R86 记录过 opencode 免费额度
  时有时无）。

## 5. 已知缺口（本表最薄的地方）

1. ~~autostart 门只断言了 opencode~~ —— **R105 已修**：三家对手都进门断言；
   **R108 补可移植性**：只认 PATH 与标准安装位置，找不到 SKIP，不再依赖本机缓存。
   **R109 已走完两条分支**：`found via PATH` 在纯 PATH 模式（无注入）下 9/9 全绿；
   `standard install location` 通过替换候选列表验证可命中，并已成为门内断言。
   **此前「分支存在≠分支被走过」的边界已经消除。**
2. **协议转接层（`e2e/protocol_adapter.py`）每次转发约 3.8s**（`urllib` 串行、
   每次新建连接），比直连 ollama 的 0.03s 慢 100×。它只用于测试，但会放大
   codex 在 local-model 档的耗时（R105 中一度超时）。
3. ~~--with-key / --local-sources 的 grok 一格是「未配置模型」~~ —— **R106 已补**：
   grok 配上 `[model.mock]` + `env_key` 后仍超时（本机到 `api.x.ai` 受限）。
   **现在这一格是「配了也做不到」，比之前硬。** 但仍需注意：这是网络环境导致的
   timeout，不是 grok 能力本身的反证。

## 6. 如何复现本表

```bash
# 前提：11434 空闲
make check-first-run-baseline          # zero-config
make check-first-run-baseline --local-sources
make check-first-run-baseline --with-key
# 起本机 ollama（含模型）后：
make check-first-run-baseline --local-model
make check-first-run-baseline --same-input
# 停掉 ollama 后：
make check-first-run-baseline --autostart
```

各档的判定门：

| 档 | 门 |
|---|---|
| zero-config | `make check-zero-config-contract` |
| --local-sources / --with-key | `make check-env-only` |
| --local-model / --same-input | `make check-same-input`、`make check-latency-attribution` |
| --local-model 的出站流量 | `make check-egress-parity` |
| dsh 的速度差归因 | `make check-dsh-env-only` |
| --autostart | `make check-autostart-ability` |

## 7. 更新规则

- 本表是**当前状态单源**，更新它，不要另起文档。
- 每次更新必须附：测量时间、loadavg、以及跑命令时的前提（11434 是否空闲）。
- **性质变了才改「该档性质」列**：速度变快不改性质，对手从「不能」变「能」才改。
