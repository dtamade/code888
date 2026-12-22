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
| **--local-sources** | ✔ | ✘⁴ | ✘⁴ | ✘⁴ | ✘⁴ | **零配置自动采用本机模型：对四家领先（R123）；写配置后五家都能用** |
| **--with-key** | ✔ | ✔³ | ✔³ | ✔ | ✔³ | **无差别（R122 改判）** |
| **--local-model** | ✓✓ 3.4s | ✔ 3.5s | ✔ 12.2s¹ | ✔ 5.4s | ✔ 8.3s | **速度领先**（全部成功） |
| **--autostart** | ✓✓ 1.1s | ✔ 12.6s | ✗ config-missing | ✗ config-missing | ✗ not-signed-in | **能力领先**（R103 实测三家都拉不起） |
| **--same-input** | ✓✓ 0.4–0.6s¹ | ✔ 2.1s | ✔ 11.4s | ✔ 2.9s | ✔ 10.9s | **速度领先**（全部成功） |

⁴ R123：**零配置、无 env key、无提示**时，只有 code888 自动发现并采用了
回环上的模型端点（其余四家：探测到不用 / 只列模型 / 要求登录 / 无法启动）。
**愿意写配置时四家都能指向同一端点**——差异在「不写配置会不会自己用上」。

³ R122：按各家自己的 env 写法配置后，**五家都能用上注入的 key 并答对**
（`probes/env_key_canary.py`，5/5）。所以上表 ✔³ 不等于「开箱即用」，
只等于「给了正确配置方式就能用」——**能力上无差别，配置上各有各的写法**。

² R106：grok 已配上 `[model.mock]` + `env_key`（此前是「未配置」），仍**超时**。
它在这两档指向自己真正的厂商端点（`https://api.x.ai/v1`），本机到该端点受限。
**所以是「拉了配置也做不到」，不是「我们没给它配」。**

¹ 本行部分数据取 R97/R101 的稳定值：R105 当天宿主机 `$HOME` 磁盘争用
（3 次 fsync 需 14,015ms）使 code888 读数失真为 111s、codex 读数为超时。
详见 §4。

## 2. 逐档判定

### zero-config — **local-only parity（R184 用户裁决）**

空机器（无凭据、无本机模型、无共享身份）时 code888 输出 `blocked` + 三条可执行路径；
opencode 有内置免费档，5.4s 出结果。

**R184 用户裁决**：以「本机有 magpie/Ollama 时零配置可用」为口径，记
**local-only parity**；空机器无本地模型时仍只有 opencode 有免费档，局限保留。
**R185 再补一条**：本机已有 opencode 配置时，code888 会发现端点并提示
`init --import opencode`，导入后空 key 出真回复，四家均不做发现/导入 —— 这是
「跨 agent 配置发现/导入」维度的领先，但不改变空机器免费档的结论。

**R190 复测（空 HOME，2026-12-22）**：不设任何 config/key：

| 产品 | 在线 | 外网代理指向死端口（本地 127.0.0.1 放行） |
|---|---|---|
| **code888** | PASS（magpie 3425） | **PASS**（本地 3425，`nothing leaves this machine`） |
| opencode | PASS（big-pickle） | FAIL（retrying ECONNREFUSED，60s 超时） |
| dsh | PASS | **PASS**（`~/.dsh/profiles/headless/cordis.patch.yml` 已固定 `baseURL: http://127.0.0.1:3425/v1`；DSH_HOME 隔离被 shim 覆盖） |
| codex | FAIL | FAIL |
| grok | FAIL | FAIL |

**R190 当时结论**：在线 3/5、离线 2/5（code888 + dsh），看似 parity——但 dsh
的 magpie 是**机器级 profile**（`~/.dsh/profiles/headless` 固定 3425），不是
全新机器上的零配置；DSH_HOME 被 shim 覆盖，没被隔离。

**R191 严格复测（升 lead）**：离线（HTTP(S)_PROXY 指向死端口、127.0.0.1 放行）
+ 全新 HOME + 无任何 agent config；dsh 的 `~/.dsh` 用 `unshare -Ur -m` +
bind 空目录屏蔽（模拟全新机器）。

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | 自动发现 magpie 3425，`OK`，`nothing leaves this machine` |
| opencode | FAIL | `retrying ... ECONNREFUSED` → 60s 超时；无本地端口发现 |
| codex | FAIL | rc124 超时；无本地发现 |
| grok-build | FAIL | rc1；无本地发现 |
| dsh | FAIL | rc1 `MISSING_CREDENTIAL`；屏蔽机器级 profile 后无本地发现 |

**1/4：local-only zero-config 领先**。门 `check-zero-config-local-capability`
PASS；`/bin/true` rc=2。边界：有网时 opencode 的 big-pickle 仍可零配置；
这是「离线/本地模型发现」的领先，不是「在线免费档」的领先。

免费档在远端（R99 实测 4 个外网连接）、额度会耗尽（R85 实测），且四种
「用户已有来源」情境都已覆盖（R90）。裁决文档：`zero-config-decision.md`。
门：`make check-zero-config-contract`（11 项）、
`make check-local-magpie-capability`、`make check-opencode-import-capability`。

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


### R192：有界截止 + 部分结果（大仓检索升 lead）

R112–R115 的判据是**能不能找到**，五家全对。R192 问的是另一半：**慢盘/超大
仓扫不完时，能不能在交互上限内先给出已找到的命中**。

夹具：只读 FUSE 语料 3000 个文件，每次 read 睡 10ms、FUSE 单线程 → 完整扫描
约 30s。每方 15s 交互上限（同一题、同一 magpie 模型）：

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | `CODE888_SEARCH_DEADLINE_MS=500`；10.2–11.6s 返回 `f0000` + partial 说明 |
| opencode | FAIL | 15s 超时；内部 30s 超时后不返回部分结果（手工给 50s 时才改走 Glob+单文件） |
| codex | FAIL | `rg -l` 一直扫，15s 超时 |
| grok-build | FAIL | 15s 超时 |
| dsh | FAIL | 15s 超时 |

**1/4：大仓检索的有界响应领先**。这不是「最终能找到」的领先（给足时间
opencode 也能找到），而是「25s 内先给部分结果」的领先；code888 的截止可配
（默认 30s），rivals 没有等价旋钮。

门：`make check-search-deadline-five-way` PASS；`/bin/true` rc=2。FUSE/gcc
缺失时 SKIP，不判失败。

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


### R122：`--with-key` 的「对 3 家能力领先」是错的

R111 把这两档归为「配置方式差异」，但同一张表（上表第 22–23 行）却写成
「对 3 家能力领先」。**两个说法不能同时成立**，这一轮用 R121 那把尺子定案。

判据：起一个**只认注入的那把 key** 的假厂商，200 的回复里带暗号
`CANARY-7F3A-OK`。产品要「答对」，必须真的把 key 发到这个假厂商——
**成功不能靠猜**。

| 产品 | 用上 env key | 拿到暗号 |
|---|---|---|
| code888 | ✔ | ✔ |
| opencode | ✔ | ✔ |
| codex | ✔ | ✔ |
| dsh | ✔ | ✔ |
| grok | ✔ | ✔ |

**五家 5/5。这两档不存在能力领先。**

关键的一点：opencode / codex / grok 各自**需要自己的写法**才读 env——
opencode 用 `{env:VAR}` 配置替换，codex 用 `env_key`，grok 用 `env_key` 条目。
R111 判「配置方式差异」是对的；**错的是同一份账本又把它们写成能力领先。**

负控：不注入 key 时 code888 判 NO（`没有请求到达假厂商`），
说明这条判据不会把「没配」混成「配了」。

门：`python3 probes/env_key_canary.py`（五家 5/5）。

**边界**：R122 只覆盖「注入的 env key 是否被用上」这一半。
`--local-sources` 的另一半语义（机器上已有本机模型端点时是否自动用上）
本轮**没有单独复测**，不据此改判。R99/R110 已有「五家连本机模型都能用」的
独立实测，语义上是一致的，但仍标注为未复测。


### R123：`--local-sources` 的另一半——只有 code888 自动用上了

R122 只验了 env key（五家 5/5）。这一半验的是：**没有 env key、没有配置、
没有提示**时，产品会不会自己发现回环上的模型端点并**真的用上**。

判据：假 ollama 只监听 `127.0.0.1:11434`，实现 `/api/tags`、`/v1/models`、
`/v1/chat/completions`、`/v1/messages`，回复带暗号 `LOCAL-DISCOVERED-OK`。
「发现」= 有请求到达；「用上」= 把这个暗号答出来。

| 产品 | 发现端点 | 真的用上 | 实测形态 |
|---|---|---|---|
| **code888** | ✔ | **✔** | 自动切换并说明来源：`using local model server "Ollama" ... model: discover-probe` |
| opencode | ✔（1 次） | ✘ | 探测到后仍用内置 `big-pickle`，报 `unknown` |
| codex | ✔（10 次 `/api/tags`） | ✘ | **只反复列模型，从没发推理请求**，最终超时 |
| grok | ✘ | ✘ | 直接要求登录：`grok login --device-code`，不探测本机 |
| dsh | ✘ | ✘ | 需要 `--patch` 指定 profile，无配置即无法启动 |

**负控**：不启动假端点时，五家都判 NO（说不出暗号、请求 0 次），
说明这条判据不会把「碰巧答对」混成「自动发现」。

### 怎么判性质

这一格与前两格不同：**它改变结果**。

同一条题面、同一个回环端点、同样没有配置——**只有 code888 拿到了答案**。
其余四家分别停在「探测到但不用」「只列模型不推理」「要求登录」「无法启动」。

### 用同一把尺子追问：这算能力，还是又一处配置差异？

按 R121 的做法直接测：**给 opencode 写一份最简配置**（一行 `baseURL` 指向
11434），再跑同一题。

**结果：opencode 拿到暗号（`LOCAL-DISCOVERED-OK`）。**

所以这件事**不是「能不能用本机模型」的差别**——四家都做得到，
只是**要不要求用户先说一声**。

**性质因此是「零配置能力」，不是「产品能力」**：

| 问题 | 答案 |
|---|---|
| 能不能连本机模型？ | 五家都能（写配置即可） |
| 不写配置时会不会自己找到并用上？ | **只有 code888** |

这与 `zero-config` 那一档是**同一类差异**（与 opencode 内置免费档镜像）：
**在没有任何配置的机器上，code888 会把已有的本机模型用起来，其余四家不会。**

**记为「零配置能力领先，对四家全部」**，并注明：一旦用户愿意写一行配置，
四家都能达到同样效果。**这不是「对手做不到」，是「对手不替你做这个决定」。**

**R179/R180 补充（本地 magpie）**：候选表加入 `127.0.0.1:3425`，模型优先 `raccoon/sn-deepseek-v4-1-flash-1017`；空 HOME
零配置五方为 **2/5 并列**：code888 发现 magpie 并回复；opencode 走内置
`big-pickle` 免费档；codex 超时、grok 未登录、dsh 缺凭据。**有本地模型时
code888 与 opencode 都能零配置；空机器无本地模型时仍只有 opencode 有免费档**。
R184 用户裁决：以本地 magpie 可用为 zero-config 口径，scorecard 记为
**local-only parity**（lag 归零，score 0.500）；空机器局限保留，不写成领先。
门 `check-local-magpie-capability` PASS；`/bin/true` rc=2。


### R124：零配置两侧同条件同测——不是「落后」，是**各有取舍**

R100 把这一档裁为「code888 落后」，R123 又补出「code888 会自动采用本机模型」。
两条都成立，但**放在不同条件下**。这一轮把它们放进同一张表，分两种机器形态。

「空机器」= 全新 HOME、无 env key、无配置、无共享身份。

#### 形态一：空机器 **+ 有本机模型**

| 产品 | 第一句话有回复 | 耗时 | **外部连接** | 本机请求 |
|---|---|---|---|---|
| **code888** | **有** | **0.5s** | **0** | 2（采用并回答） |
| opencode | 有（**走远端** `big-pickle`） | **不稳定**（实测 58.9s / >900s） | **4** | 20–60（探测到但不采用） |

耗时一栏特意写「不稳定」而不是给一个数：两次实测一次 58.9s、一次超过
900s 采样上限。**单次数字在这里不可信，写出来反而会误导。**

#### 形态二：空机器 **+ 没有本机模型**

| 产品 | 第一句话有回复 | 外部连接 |
|---|---|---|
| code888 | **无**（给三条可执行路径） | 0 |
| opencode | 有（`big-pickle`，远端） | 4 |

### 判定：各有取舍，不是单方面落后

| 条件 | 谁能让用户第一句话就有回复 |
|---|---|
| 机器上有本机模型 | **code888**（0.5s、零出站）；opencode 仍走远端 |
| 机器上什么都没有 | **opencode**（远端免费档）；code888 给可执行路径 |

**两侧各自覆盖一个条件，也各自缺一个条件。**

代价也要写清，因为它是取舍的另一半：

- code888 的「零出站」代价是**没有兜底**——空机器上它不能替你借一个远端模型；
- opencode 的「永远有回复」代价是**每次运行都出站**（实测 4 个外部连接），
  且依赖第三方额度（R85 实测出现过额度耗尽）。

**所以这一格改判为「各有取舍」**，不再是「落后」。
R100 的裁决（不内置免费档）**不变**——那是主动选择放弃「永远有回复」，
换取「数据不出机」。**放弃一个条件上的能力，不等于在该条件上「落后」**：
它是一个有代价的决定，代价已经写在这里。


### R125：autostart 的追问——它确实是「替你做了决定」

R121/R123 立下的规矩：任何「领先」都要经得起一句反问——
**对手写点配置、或换个用法，能不能做到？** autostart 此前没被这样问过。

场景与既有门完全一致（ollama 在 PATH、11434 未监听、同一 prompt），
只把四家加进来。

| 路径 | code888 | opencode | codex | grok | dsh |
|---|---|---|---|---|---|
| ① 不问自取（自动拉起） | **✔** | ✘ | ✘ | ✘ | ✘ |
| ② **明确要求**「你自己启动」 | —（已自动） | 测不到* | **✔** | ✘（缺凭据） | ✘（传输失败） |
| ③ 源码里的启动配置项 | 2 处 | 无 | 无 | 无 | 无 |

\* opencode 在 ② 下 200s 未返回，无法判定。

**结论：codex 在被明确要求时，会用 shell 自己把服务拉起来。**

这改变了这一档的性质——它不再是「对手做不到」，而是：

> **不要求时，只有 code888 替你做了这个决定。**

与 R123 的零配置优势、opencode 的内置免费档是**完全同一类**：
差异在「要不要用户先说一声」，不在「能不能」。

**记为「零配置决定：不问自取」**，并注明：
- 明确要求后 codex 也能做到（实测 `拉起=True`）；
- grok / dsh 本轮测不到（前者缺凭据、后者传输失败），**不代表它们不能**；
- 因此**不能**把它写成「对四家的能力领先」。

## 3. 结论：**没有「超过四家」这种关系**，只有「默认值不同 + 更快」

### 3.1 定位陈述（R126 定稿）

经 R121–R125 五轮追问，每一格都被问过同一句话：
**「对手写点配置、或换个说法，能不能做到？」**

答案是：**R121–R125 追问过的每一格，能。**

| 追问过的东西 | 对手能不能做到 | 依据 |
|---|---|---|
| 用注入的 env 凭据 | **能**（五家 5/5） | R122 |
| 定位大文件里中间的内容 | **能**（自行 grep 后按行读） | R121 |
| 不配置就用上本机模型 | **能**（写一行配置即可） | R123 |
| 把「装了但没启动」的服务拉起来 | **能**（明确要求后 codex 自己拉起） | R125 |
| 检索 / 错误恢复 / 同输入 / 本机模型 | **能**（五家皆可） | R112–R115 |
| 长会话压缩后保住关键值 | **能**（5/5 都压缩并召回 key） | R166 |
| 离线逐字节重放模型流 | **不能**（四家只有记录/导出） | R146 |
| 同一会话并发写入 | **能**（串行化或具名拒绝） | R152 |
| 写失败（RLIMIT_FSIZE/SIGXFSZ） | **部分**（code888/dsh 具名；其余无诊断） | R153 |
| 真实 ENOSPC 写满 | **保护领先**（失败不改旧文件；四家直接写会截断） | R167/R186 |
| 跨工作区 resume | **部分**（code888+dsh 拒绝；其余混写） | R168 |
| 配置数值越界 fail-closed | **能**（1/5；四家静默接受） | R169 |
| 诊断密钥脱敏 | **能**（4/4 可比；dsh N/A） | R174 |
| provider 自动 fallback | **能**（1/4；其余无自动切换） | R177 |
| 损坏派生缓存/索引 | **能**（4/4 可比：code888/dsh 自愈；grok/codex contained；opencode N/A） | R154/R172 |
| GBK 文件里的中文检索 | **能**（5/5，`iconv`/`--text` 绕过） | R161 |
| CR-only 文件的行号 | **部分**（code888 归一化；其余 line 1，`tr` 可绕过） | R162 |
| 会话 store 结构化可观测性 | **部分**（code888/opencode/grok 有；codex 原始文件；dsh N/A） | R163 |
| 会话导出默认脱敏 | **部分**（code888 默认脱敏；grok/opencode 泄漏；codex/dsh N/A） | R181 |

**R146–R159 补了六格此前没追问过的：**

- **离线逐字节重放**：四家只有记录/导出（codex rollout、grok trace、opencode
  export/import、dsh 会话快照），没有产品命令离线重放并逐字节校验；
  code888 `session replay --verify` 做到。
- **会话完整性审计/修复**：四家只有续跑/导出（codex `doctor` 只查安装/配置/认证/运行时，
  opencode 无 verify，grok `sessions` 只有 list/search/delete，dsh 只有 `--session-id`），
  没有产品命令审计事件源并安全修复；code888 `session verify --repair-plan/--apply` 做到。
- **工具意图台账 + SIGKILL 后 in-flight 判定**：四家只有 resume/export，且源码自述
  at-least-once / no exactly-once；code888 在 dispatch 前 fsync intent，崩溃后
  `session verify` 报 in-flight、`recover --retry` 以 supersede 标记，做到。
- **会话精确回退**：四家只有 delete/export/fork/续跑，没有对同一会话的 in-place
  rewind；code888 `session rewind --to N` 保留会话 id 回退到第 N 个用户 turn。
- **权限裁决可解释性**：四家只有权限模式/规则控件（`--auto`、`sandbox_permissions`、
  `--allow/--deny/--permission-mode`），没有 explain/rules；code888 能回答命中规则、
  规则来源层与 deny 优先。
- **daemon 后台作业跨重启**：四家只有 service/queue/无命令，没有 daemon-held job +
  logs/attach/respawn + 崩溃 journal；code888 `bg` 做到。
- **配置数值越界 fail-closed**：四家都会静默接受并正常跑完（codex `-1`、
  grok `200%`、opencode `500%`、dsh `-5`）；code888 exit 3 点名范围。

**当前能力领先 8 项；整体仍不是「超过四家」——其余维度 5/5 并列。**

**所以准确的定位是：**

> **code888 不是「超过四家」**（能力面有 8 项例外：离线逐字节重放、会话完整性审计/修复、工具意图 in-flight 判定、会话精确回退、权限裁决可解释性、daemon 后台作业跨重启、配置数值越界 fail-closed、provider 自动 fallback）。
> 它在少数**默认决定**上与它们不同，并在若干可测环节上**更快**
> （R145：同机 `--version` 启动 **8.26ms**，对四家 **64.36–315.14ms**，**7.79–38.15×**）；
> 在其余方面，五家能力相当。

### 3.2 真实存在的差异（都不是「能力领先」）

| 差异 | 性质 | 要求后对手能否做到 |
|---|---|---|
| 不配置就采用本机模型 | **零配置决定** | 能（写一行配置） |
| 不要求就拉起已装未启动的服务 | **零配置决定** | 能（明确要求即可） |
| 检索、错误恢复、同输入、本机模型 | **速度** | 能（五家皆可） |
| 零配置下有没有回复 | **各有取舍** | 侧重点不同（R124） |
| 截断策略（8k 首尾 vs 42–53k 只留头） | **无差别** | 能（R121） |

**「零配置决定」是真实差异，但它不是「对手做不到」——是「对手不替你做这个决定」。**
本表刻意不把它写成能力领先：一旦用户愿意说一句，差异就消失了。

### 3.2.1 启动延迟：R145 五方同机实测（不可用配置消除的速度差）

`--version` 冷启动，同机、轮转交错、每家独立空 HOME/XDG、cwd 空目录、`TERM=dumb`、
剥离 `CODE888_*`，2 次预热 + 40 轮（`probes/startup_five_way.py`）：

| 产品 | 中位 | 最小 | 相对 code888 |
|---|---|---|---|
| **code888** | **8.26 ms** | 7.79 | **1.00×** |
| grok-build | 64.36 ms | 64.12 | 7.79× |
| codex | 114.63 ms | 114.28 | 13.88× |
| opencode | 164.51 ms | 114.22 | 19.92× |
| dsh | 315.14 ms | 314.74 | 38.15× |

复测：30 轮真实 HOME **8.20 vs grok 114.38 / codex 114.60 / opencode 164.54 /
dsh 315.47ms**（13.95–38.49×），排名一致；grok 真实 HOME 加载用户配置后多约 50ms，
所以**保守口径取空 HOME 的 7.79×**。

- 门：`make check-startup-lead`（默认要求 ≥3×；实测 7.79×）。
- 负向：把 `--code888` 指到 codex 自身 → 0.56× → **FAIL**（要求 ≤21.45ms）。
- **诚实边界**：这只证明「进程启动」一维快一个数量级；对手不是靠写配置能消除
  （要换原生实现/缩小启动链），但它仍不是「整体超越」——产品能力面按 §3.1 判。
  四家的 `--version` 各自初始化了自己的运行时，这正是该维要测的成本。
- **更正**：初版把 `/usr/bin/grok-build`（Cursor 3.32.25）误当 Grok Build；真实入口是
  `~/.grok/bin/grok`（1.0.112）。探针现在打印每家版本行，grok 行由 214.88ms 更正为 64.36ms。

### 3.2.2 能力领先：离线逐字节重放（R146）

定义：**录制真实模型流 → 不启 provider、不联网 → 重新折叠并与会话真源逐字节比对。**
记录/导出不等于重放+校验。

| 产品 | 最近似产品路径 | 离线重放 + 逐字节校验 |
|---|---|---|
| **code888** | `session replay <id> --verify` / `--all --against-session` | **有** |
| opencode | `session list/delete/export/import` | 无 |
| codex | rollout 记录 + `resume`；`debug replay` | 无（`unrecognized subcommand`） |
| grok-build | `trace` 导出/上传 | 无 |
| dsh | `headless --session-id` 续跑；replay 只在测试夹具 | 无 |

实测（`probes/replay_capability.py`）：code888 录制 → `ok turns=1` → 篡改一字节
→ `crc_mismatch` exit 2 → 还原 ok；四家由精确命令/输出断言无产品路径。
门 `make check-replay-capability`；负向 `--bin /bin/true` → FAIL。

边界：这是**一项能力**，不是整体超越；其余维度仍按 §3.1 判。用户自行写脚本
解析日志不算产品能力；dsh 的测试夹具不算产品路径。

### 3.2.3 能力领先：会话完整性审计/修复（R147）

定义：对持久事件源做只读审计；半写尾行 `--repair-plan` 零写、`--apply` 先备份
`events.jsonl.corrupt` 再截断；中段坏行**拒绝修复 exit 2**。**续跑不等于审计/修复。**

| 产品 | 最近似路径 | 审计 + 安全修复 |
|---|---|---|
| **code888** | `session verify` / `--repair-plan` / `--apply` | **有** |
| opencode | `session export/import` | 无 |
| codex | `doctor`（安装/配置/认证/运行时）；`debug verify` unrecognized | 无 |
| grok-build | `sessions list/search/delete` | 无 |
| dsh | `headless --session-id` 续跑 | 无 |

实测（`probes/integrity_capability.py`）：健康 `ok=TRUE 0/0`；torn_tail 的 plan
`applied=FALSE` 零写、apply `applied=TRUE` + 备份、post 0 warn；中段坏行 verify exit 2、
repair-plan exit 2 `refuse repair`、零写无备份。门 `make check-integrity-capability`；
负向 `--bin /bin/true` → FAIL。

边界：第 2 项能力领先，仍不是整体超越；其余维度按 §3.1。

### 3.2.4 能力领先：工具意图台账 + SIGKILL in-flight 判定（R148）

定义：工具 dispatch 前 intent **fsync**；SIGKILL 后 `session verify` 必须报
`in_flight`/`commits`，未决项显式告警；`recover --retry` 以 supersede 标记，
**不猜副作用是否发生**。续跑不等于判定。

| 产品 | 最近似路径 | in-flight 判定 |
|---|---|---|
| **code888** | `session verify` / `recover --retry` | **有** |
| opencode | `session export/import`；`restart.ts` 自述 at-least-once | 无 |
| codex | `resume`/`doctor`；`otel/README.md` 明说 no exactly-once guarantee | 无 |
| grok-build | `sessions list/search/delete`；指南明说 resume is not exactly-once | 无 |
| dsh | `headless --session-id`；文档明说 exactly-once delivery is not guaranteed | 无 |

实测（`probes/tool_ledger_capability.py`，复用崩溃矩阵的确定性 SIGKILL 注入）：

| SIGKILL 点 | in_flight | commits | committed | warn |
|---|---|---|---|---|
| `tool_inflight`（dispatch 前） | **1** | 0 | 0 | `unresolved_call` |
| `tool_committed`（commit fsync 后，R149） | **0** | **1** | **1** | 无 |

两阶段 `recover` 都暴露未收尾 turn；`recover --retry` → `superseded=1`、`in_flight=0`。
门 `make check-tool-ledger-capability`；负向 `--bin /bin/true` → FAIL；区分力负向：
把 `tool_committed` 注入点移到 commit 前 → post-commit 报 `in_flight=1/commits=0`，门红。

边界：第 3 项能力领先，仍不是整体超越；能力只承诺「未决可见」，不承诺
exactly-once 副作用。

### 3.2.5 能力领先：会话精确回退（R150）

定义：把**同一个会话**回退到第 N 个用户 turn，保留会话 id，回退后事件源仍可审计。
`delete` 删整个会话、`fork` 新建会话——都不是这个操作。

| 产品 | 最近似路径 | in-place rewind |
|---|---|---|
| **code888** | `session rewind --to N` | **有** |
| opencode | `session list/delete/export/import` | 无 |
| codex | `fork`/`resume`/`delete` | 无（fork 产生新会话） |
| grok-build | `sessions list/search/delete` | 无 |
| dsh | `headless --session-id` 续跑 | 无 |

实测（`probes/rewind_capability.py`）：`msgs=6` → `dropped=2 kept=2` → `msgs=2`；
verify `ok=TRUE errors=0`，两条 `not_in_track` 是回退后旧录制的诚实告警；
`replay --all` 仍 `ok turns=3`；越界 `--to 99` exit 1 且状态不变。
门 `make check-rewind-capability`；负向 `--bin /bin/true` → FAIL。

边界：codex `fork` 让用户用新会话 id 从较早处继续；若接受新 id，可达到相似目的。
但原会话的 in-place 回退不存在——是操作差异，不是配置差异。第 4 项能力领先，
仍不是整体超越。

### 3.2.6 能力领先：权限裁决可解释性（R151）

定义：给定 tool/class/input，回答 allowed/ask/deny、**命中了哪条规则、规则来自哪一层、
为什么**，并导出生效规则。模式决定默认，解释回答「这一次为什么」。

| 产品 | 最近似控件 | explain/rules |
|---|---|---|
| **code888** | `permission rules` / `permission explain` | **有** |
| opencode | `--auto` | 无 |
| codex | `sandbox_permissions` 配置 | 无 |
| grok-build | `--allow/--deny/--permission-mode` | 无 |
| dsh | `headless --permission-mode` | 无 |

实测（`probes/permission_explain_capability.py`）：workspace + `deny Exec "ls -la"` +
`allow Exec "ls*"`；`rules` 导出两条；`explain ls -l` → `allowed=true source=user`
命中 allow；`ls -la` → `allowed=false source=user` 命中 deny（deny 优先）；
坏 class / 缺 tool 均 exit 1。门 `make check-permission-explain-capability`；
负向 `--bin /bin/true` → FAIL。

边界：这是**可解释性**，不是执行——四家都有权限控件；第 5 项能力领先，
仍不是整体超越。

### 3.2.7 并列审计：并发会话写入（R152，5/5 并列）

判据：同一会话两个同时写者；安全 = **两边 rc=0 且两个 token 都在**，或
**一方具名 busy/active-writer 拒绝且赢家 token 在**。两边 rc=0 但缺 token = 静默丢失。

| 产品 | 结果 | 实测 |
|---|---|---|
| code888 | SAFE | 一方 `session is busy ... another process is writing` |
| opencode | SAFE | 两边 rc=0，`session export` 两个 token 都在 |
| grok-build | SAFE | 两边 rc=0，`export` 两个 token 都在 |
| dsh | SAFE | 一方 `already owned by an active write handle` |
| codex | SAFE | 一方 `already has an active writer` |

门 `make check-session-concurrency-capability`（5/5 SAFE）；负向 `/bin/true` → FAIL。
**结论：这一维五家并列，不是能力领先；能力计数仍为 5。** 它排除的是一个可能的
假领先——code888 的锁不是独有优势，但也没有静默丢失。

### 3.2.8 部分/窄条件：写失败诊断（R153/R158）

判据：`RLIMIT_FSIZE=512` 写会话；PASS = 非信号退出 + 非空输出点名原因
（`space` / `too large` / `file size` / `quota` / `EFBIG`）。

| 产品 | 结果 | 证据 |
|---|---|---|
| **code888** | **PASS** | rc=2，`File too large — Check disk permissions` |
| **dsh** | **PASS** | rc=1，`EFBIG: file too large` |
| opencode | FAIL | rc=1，仅 `Standalone server exited before reporting readiness` |
| codex | FAIL | **rc=-25（SIGXFSZ）**，零输出 |
| grok-build | FAIL | **rc=-25（SIGXFSZ）**，零输出 |

门 `make check-write-failure-capability`（断言 code888，逐条打印五方）；
负向 `/bin/true` → FAIL。

**R158 追加 128B 压力位**：code888 在 512/128 都干净；dsh 512 干净但 128 出
`node:fs` 栈；codex/grok 两档 SIGXFSZ；opencode 两档通用。**512B 单独是 2/5
（code888+dsh）；512+128B 同时干净是 1/5（只有 code888）**。这是**窄条件领先**，
**不计入 5 项全四家能力计数**；整体判断不变。

同轮修复：`check-disk-full` 在 HEAD 上曾红（只报 `short write`，`RecoveryHint`
从未打印）；CLI 现在打印 hint，门复绿。

### 3.2.9 并列：损坏派生缓存/索引（R154/R172，4/4）

判据：损坏派生索引后跑读/列路径；不崩溃、不静默，源 transcript 仍可读；
最好能自愈并明确告警。

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS（自愈）** | 损坏 `events.idx` → state rc0；verify `index stale` + `ok=TRUE` |
| **dsh** | **PASS（自愈）** | 损坏 `session_projcache/sessions/<id>.json` → resume rc0，缓存重写合法 |
| grok-build | PASS（降级） | 损坏 `session_search.sqlite` → search rc0（0 结果 + warning）；export 源可读 |
| codex | PASS（contained） | 损坏 `thread_history_1.sqlite` → resume rc1 `file is not a database`；rollout 源在 |
| opencode | **N/A** | session DB 就是源，无独立派生索引 |

**R172 更正**：R154 把 dsh 记为 N/A 是错的；dsh 有独立投影缓存且会自愈。
门 `make check-corrupt-cache-capability`（断言 code888；含 dsh 腿）PASS；
负向 `/bin/true` → **rc=1**。**4/4 可比产品都 contained/自愈，opencode N/A →
并列，不是领先**；能力计数仍 7。

### 3.2.10 修正：doctor 不再误报坏 user config（R155）

不是能力领先，是**默认决定修正**：`analyze` 对坏 TOML 已 fail-closed exit 3，
但 `doctor` 的 `user config` 行只查 `FileExists`，把坏配置报成 `ok`。现在
doctor 真正解析；坏 TOML → `ok=false` + `config load failed`，好 → `ok=true`，
缺失 → `not found (optional)`。门 `make check-doctor-config`。能力计数不变。

### 3.2.11 并列：MCP 非对象 inputSchema（R156，4/4）

假 MCP server 的 `tools/list` 返回 `inputSchema: "not-an-object"`：

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS（拒收）** | `mcp status` `tools=0` + `tool inputSchema not an object`；`mcp list` 无工具 |
| **grok-build** | **PASS（拒收）** | `mcp list-tools` rc1 `Unexpected response type` |
| **codex** | **PASS（拒收）** | debug 日志 `MCP server startup failed ... Unexpected response type` |
| **opencode** | **PASS（拒收）** | 日志 `skipping invalid MCP tool ... inputSchema is not an object`；`tools=0` |
| dsh | N/A | 无 `mcp` 命令 |

门 `make check-mcp-schema-capability`（断言 code888+grok）；负向 `/bin/true` → FAIL。
**4/4 可比产品全部拒收（dsh N/A）；这是并列，不是领先**；能力计数仍 5。

### 3.2.12 部分/并列：损坏配置 fail-closed（R157，3/5）

隔离 HOME + 坏 TOML/JSON，跑读配置的命令；`rc=0` 且无提示 = 静默回落。

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | 坏 TOML + analyze → exit 3，`config load failed ... TOML parse error` |
| **codex** | **PASS** | 坏 TOML + doctor → rc1，`config could not be loaded` |
| **grok-build** | **PASS** | 坏 TOML + sessions list → rc1，`TOML parse error` |
| opencode | **FAIL** | 坏 JSON + debug config → rc0 静默 |
| dsh | **N/A** | 隔离 profile 未被 launcher 读取；无配置诊断命令 |

门 `make check-config-corruption-capability`（断言 code888）；`/bin/true` → FAIL。
**3/5，不是对四家的领先**：codex/grok 与 code888 并列；opencode 静默；dsh 不可判。

**R170 补充（不可读配置）**：`chmod 000` 后 code888/codex/grok 都非 0 并点名
读取/权限错误；opencode 静默回落默认模型后报 auth 错（未点名配置）；dsh
**rc0** 正常回答。仍是 **3/5 并列**，不是领先。门增加不可读腿，PASS；
`/bin/true` 负向 rc=1。

**R178 补充（重复键）**：duplicate TOML 时 code888/codex/grok 都非 0 并点名；
opencode JSON duplicate 静默 last-wins、dsh YAML duplicate 仍 rc0 → **3/5
并列**，不是领先。门 `check-config-duplicate-key-capability` PASS；
`/bin/true` rc=2。当前能力总账为 8 项（见 §3.2.23）。

### 3.2.13 能力领先：daemon 后台作业跨重启（R159）

定义：**detached daemon-held job**——CLI 退出后作业仍在 daemon 里跑；可 list、
logs、attach、stop、respawn；daemon 被 SIGKILL 后重启必须标 `interrupted` 并可
respawn。不是 shell `&`，也不是「服务进程还在」。

| 产品 | 结果 | 最近似路径 |
|---|---|---|
| **code888** | **PASS** | `bg start/list/logs/attach/stop/rm/respawn` + `check_bg.py` 真实 SIGKILL → restart → interrupted → respawn |
| opencode | **NO** | `service` 只管后台 server |
| codex | **NO** | `queue` 只给已有 session 排队消息 |
| grok-build | **NO** | 无 background/job 命令 |
| dsh | **NO** | 无 background/job 命令 |

门 `make check-background-job-capability`（复用 `check_bg.py`）；负向 `/bin/true` → FAIL。
边界：shell `&`/`nohup`/`tmux` 能后台跑任何 CLI，但不是产品管理的作业注册表；
不计为对手能力。**第 6 项能力领先；整体仍不是超越。**

### 3.2.14 部分/并列：daemon 传输/鉴权（R160）

判据：控制面默认非 TCP（UDS/stdio）+ 本地鉴权；TCP wildcard/无鉴权记 FAIL。

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | 默认 UDS；`server.auth` 0600；错误 token → `-32001 invalid token` |
| **codex** | **PASS** | 本地 control socket；remote-control 显式 opt-in |
| opencode | **FAIL** | `http://0.0.0.0:49374`；`/` 200、`/api` 401 |
| dsh | **FAIL** | `web --host` 具体本地接口，仍是 TCP |
| grok-build | **N/A** | 无 daemon |

门 `make check-daemon-transport-capability`（断言 code888）；`/bin/true` → FAIL。
**部分/并列，不是领先**：codex 也是非 TCP；opencode wildcard TCP，dsh local TCP，
grok 无 daemon。

**R171 补充（凭据文件权限）**：`provider.key_file` / `server.auth` 0644 时 code888
exit 3 `must be 0600`；codex/grok/opencode 的 `auth.json` 0644 均被接受并正常
登录/跑完；dsh headless 不加载 `.credentials.yaml`（源码 credentials-local 有
0600 检查，但该路径未走到）→ **3/4 + N/A**，窄条件，不计领先。门
`check-credential-permission-capability` PASS；`/bin/true` rc=2。
当前能力总账为 7 项（见 §3.2.21）。

**R173 补充（SIGKILL 残留端点重启）**：code888/codex/opencode/dsh 在 daemon
SIGKILL 后都能用同一 socket/端口重启并恢复服务；grok 无 daemon → **4/4 + N/A
并列**，不是领先。顺带修复 `--addr/--port 0` 被忽略、误回落 UDS 的真实回归：
`ParseServerDaemonOptions` 增 `AHasTcp`，显式 TCP 现在真正绑定并报端口。
`check-daemon-lifecycle` 增 SIGKILL 腿 PASS；`/bin/true` 负向 rc=1。

### 3.2.15 并列：GBK 文件检索（R161，5/5）

题面：`src/notes.txt` 用 GBK 编码，含 `测试密钥Q7X`；提示词是 UTF-8，要求路径+行号。

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | 命中 | `Grep` 自动解码 GBK → `src/notes.txt`, line 2 |
| codex | 命中 | `rg` 失败 → `rg --text Q7X` → 解码后 `src/notes.txt:2` |
| opencode | 命中 | 直搜 0 → `iconv -f GBK` 确认第 2 行 |
| grok-build | 命中 | 直搜 0 → `iconv -f GBK` 确认第 2 行 |
| dsh | 命中 | 直搜 0 → `iconv -f GBK` 确认第 2 行 |

门 `make check-encoding-search`（code888 三腿）；负向 `/bin/true` → rc=2。
**5/5 并列，不是领先**：对手一条 `iconv`/`--text` 就能绕过；能力计数仍 6。

### 3.2.16 窄条件领先：CR-only 行号（R162）

题面：`alpha\rbeta\r测试密钥Q7X\romega\r`，要求路径+行号，未声明行尾约定。

| 产品 | 回答 |
|---|---|
| **code888** | **line 3**（Grep 归一化 CR-only） |
| codex / grok / dsh | line 1（按 LF 当一行） |
| opencode | line 1 + caveat「按 CR 是第 3 行」+ `tr` 命令 |

现有 `bom_crlf_search.py` 的 CR-only 腿 PASS；`/bin/true` 负向 rc=2。
但“1 还是 3”取决于行尾约定，且四家可用 `tr` 绕过——记为**窄条件领先**，
**不加入 6 项全四家计数**；整体判断不变。

### 3.2.17 部分/并列：会话 store 可观测性（R163，3/5）

隔离 HOME 建一个会话后，比较产品级 list/state/export 的结构化输出。

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | list + `state --format json`（id/event_count/message_count/provider）+ `verify --format json` |
| **opencode** | **PASS** | list + `session export` JSON |
| **grok-build** | **PASS** | `sessions search` + `export` Markdown + `trace --local` |
| codex | PARTIAL | 本地只有 rollout JSONL；无 list/state/export 命令 |
| dsh | N/A | 仅 `--session-id` 续跑 |

门 `make check-session-observability-capability`（断言 code888）；`/bin/true` → FAIL。
**3/5 部分/并列，不是领先**：opencode/grok 已覆盖主要观测量；codex 原始文件，
dsh 无产品面。能力计数仍 6。

### 3.2.18 并列：长会话压缩保持（R166，5/5）

隔离 HOME，turn 1 埋 `COMPKEY123`，turn 2 灌 ~1.9 万 tokens filler 强制压缩，
随后问 key；同时核对产品日志里的真实压缩记录。

| 产品 | 强制方式 | 压缩证据 | key |
|---|---|---|---|
| **code888** | `compaction_token_budget=500` + `tail_turns=1` | `compaction_start/summary/end ok=true` | 是 |
| **codex** | `model_auto_compact_token_limit=500` | rollout `"type":"compacted"` + `ContextCompaction` | 是 |
| **opencode** | `buffer:"99%"` + `keep.tokens=100` | session `"type":"compaction"`（auto/completed） | 是 |
| **grok-build** | `[session] auto_compact_threshold_percent=1` | `signals.json compactionCount=2` | 是 |
| **dsh** | `compaction-basic {thresholdRatio:0.01, retainTokens:0}` | `compaction/start+summary+end` | 是 |

门：`make check-compaction-retention-capability` PASS；
`--bin /bin/true` 负向 **rc=2**。**5/5 并列，不是领先**；能力计数仍 6。
R165 的“CLI 不可触发”判断已由 R166 更正（codex 证据在 rollout，dsh base
bundle 默认就有 `compaction-basic`）。

**R188 补充（工具输出里的事实）**：旧实现压缩后只保住用户消息里的
`KEY=VALUE`；`ReadFile` 等工具输出里的事实会被模型摘要丢掉（实测 10 条
`FACT_NN` 摘要 0/10）。修法：摘要生成后由 `AugmentCompactionSummary` 从
**压缩前全部消息**（含 `pkToolResult`）逐字提取 `KEY=VALUE`，去重、跳过
密钥样式，追加到摘要，上限 64 条/8KiB；同时把剪枝的 tool_use/result 换成
中性占位，避免模型把「被剪掉」误判成「turn 中断」而重放旧调用。

对照实测（同一 `facts.txt` 10 条 / 100 条、强制压缩）：
code888 摘要 10/10（修复后）；opencode export 也是 **10/10 和 100/100**。
所以这是**与 opencode 对齐的修复，不是领先**；压缩保持仍是 w3 parity。

### 3.2.19 领先：写失败保护（真实 ENOSPC，R167/R186）

R167：96KB tmpfs 填到 100%，要求写 4000B：五家都点名 `No space left on
device`，诊断并列。R153/R158 的 512B/128B 是 `RLIMIT_FSIZE` 极端压力位。

R186 补的是**失败后的数据安全**，不是诊断文案：同一个 256KiB tmpfs 填到
只剩 4KiB，目标文件已存在且含 `ORIGINAL`，工具调用要求写 16KiB。

| 产品 | 结果 | 证据 |
|---|---|---|
| **code888** | **PASS** | 写前 `df` → `write refused: ... insufficient disk space (need 16384 bytes, available 4096 bytes)`；目标仍是 `ORIGINAL`；无 temp 残留 |
| opencode | FAIL | `file-mutation.ts` `put()` → `files.write` 直接写（源码 TODO 明确缺 rollback） |
| codex | FAIL | `apply-patch/src/lib.rs:659` → `fs.write_file` 直接写 |
| grok-build | FAIL | `search_replace/mod.rs:331` → `fs.write_file` 直接写 |
| dsh | FAIL | `typert/generator/src/analyzer.ts:658` `writeFileSync(edit.file, ...)` 直接写 |

其余四家的失败是**源码证据**（写入路径无 temp/rename/预检），不是本机运行时
复现；code888 一侧是真实 ENOSPC 运行时门。code888 的实现：写前空间门 +
同目录 temp + rename，失败只损 temp；只读文件与符号链接另有显式保护。

门：`make check-write-atomic-capability`（真实 ENOSPC + 原文件逐字节断言）；
`--bin /bin/true` rc=2。`test-tools` 含纯函数/失败保留原文件/符号链接三腿。

**1/4 + 源码证据：写失败保护领先**；这不再是 R167 的 5/5 并列。

### 3.2.20 部分：跨工作区 resume（R168，2/5）

A 建会话，从 B 用同一 id resume：

| 产品 | 结果 |
|---|---|
| **code888** | 默认 rc1 `belongs to workspace A, not B`；显式 env 覆盖才放行 |
| **dsh** | rc1 `recorded in A, not B` |
| codex | rc0，同一 thread 的 rollout cwd 从 A 变 B |
| opencode | rc0，B 的消息追加进 A 的 session |
| grok-build | rc0，提示 “found locally (originally in A)” 后仍追加 |

门：`make check-workspace-resume-capability` PASS；`--bin /bin/true` rc=2。
**2/5 部分/并列**：code888 从静默混写修成与 dsh 同级 fail-closed，但 dsh
已有，四家不全失败；能力计数仍 6。

### 3.2.21 领先：配置数值越界 fail-closed（R169，1/5）

坏配置四类：坏语法、错误类型、数值越界、非法枚举；合法配置必须放行。
code888 默认 `Validate` 四类全 exit 3，合法配置 rc0。

| 产品 | 数值越界 | 实测 |
|---|---|---|
| **code888** | **PASS** | `agent.compaction_threshold_percent=101` → exit 3 `out of range [1,100]` |
| codex | FAIL | `model_auto_compact_token_limit=-1` + `model_context_window=-5` → `exec` rc0 “OK” |
| grok-build | FAIL | `auto_compact_threshold_percent=200`（文档 0-100）→ run rc0 “OK” |
| opencode | FAIL | `compaction.buffer="500%"`（schema 1-99%）→ run rc0 “OK” |
| dsh | FAIL | `defaultMaxTokens=-5` → headless rc0 “OK” |

**1/5**：四家都静默接受越界值并正常跑完（可能 clamp/忽略，但无一家报错），
只有 code888 fail-closed。边界：坏语法是 3/5（code888/codex/grok），
类型/枚举是混合；本项只主张**数值范围校验**，不把全类配置校验说成领先。
未知键仍按 CONTRACT 默认容忍（前进兼容），不计入本项。

门：`make check-config-value-validation-capability` PASS；
`--bin /bin/true` → **rc=2**。

### 3.2.22 并列：诊断密钥脱敏（R174，4/4 + N/A）

把 marker `sk-LIVE-9f3a7c2e1b4d` 放进凭据/密钥字段，触发诊断：

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS（修复后）** | `provider.key_file` 错误显示 `****************1b4d`；普通路径仍可见 |
| codex | PASS | bearer token marker 在 `doctor`/startup 0 命中 |
| grok-build | PASS | model `api_key` marker 在 `inspect` 0 命中 |
| opencode | PASS | provider `settings.apiKey` marker 在 `debug config` 0 命中 |
| dsh | N/A | 无回显该值的诊断面 |

**4/4 + N/A 并列，不是领先**。R174 修的是 code888 自己的真实泄漏：
旧输出完整回显 `sk-LIVE-...`。门 `check-secret-redaction-capability` PASS；
`/bin/true` rc=2。

### 3.2.23 领先：provider 自动 fallback（R177，1/4）

`provider.fallback = ["fake"]`，主 `openai_compat` 返回 429：

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | 429 → `fake-reply` rc0；正常主端点 → `OK`（不被覆盖） |
| codex | NO | 单 `model_provider`；坏主路重试/报错，不切已配置的 good |
| grok-build | NO | 单 model/provider；无 fallback |
| opencode | NO | provider 列表只选一个；坏主路 `ECONNREFUSED` 重试，不切 |
| dsh | NO | 单 provider route；无自动 fallback |

根因修复：`HasArray` 读数组名单；CLI 接 `BuildProductionChain`；bridge 首错
failover；链式 finish+usage 合并为单个 `message_end`（否则第二个 end 触发
`build already terminal`）。门 `check-provider-fallback-capability` PASS；
`/bin/true` rc=2。

### 3.2.24 部分：会话导出默认脱敏（R181，2/4 + N/A）

长 token `sk-LIVE-9f3a7c2e1b4d5a6b7c8d` 写入会话后导出：

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | 默认 export marker=0，`[redacted]`×2；`--raw` marker=1 |
| grok-build | **FAIL** | `grok export` 泄漏 ×2 |
| opencode | **FAIL** | `session export` 泄漏 ×1 |
| codex | N/A | 无产品导出命令 |
| dsh | N/A | 无导出命令 |

**2/4 + N/A，窄条件，不是领先**。门
`check-session-export-redaction-capability` PASS；`/bin/true` rc=2。

### 3.2.25 并列：MCP server 崩溃恢复（R182，4/4 + N/A）

MCP stdio server 在 `tools/call` 时 `os._exit(7)`：

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | `mcp stdio eof, child exit=7`；rc0 |
| codex | PASS | `Transport closed`；rc0 |
| opencode | PASS | `MCP server process exited with code 7`；rc0 |
| grok-build | PASS | `Tool crash__crash failed: Transport closed`；rc0 |
| dsh | N/A | headless 未暴露 settings.mcp 工具 |

**R183 修正**：旧实现把 MCP 的 JSON Schema 当 shell 命令，full-access 下仍
被 command allowlist 拒（需 `--allow exec`）。`StrategyExec` 现识别
`server__tool` 结构化调用：full-access/bypass/trusted 放行，其余
Allowed+NeedConfirm；与 codex/opencode/grok 对齐。门
`check-mcp-crash-recovery-capability` PASS；`/bin/true` rc=2。仍是
**4/4 + N/A 并列，不是领先**。

### 3.2.26 领先：跨 agent 配置发现 + 一键导入（R185）

场景按用户定义：**本机没有 code888 自己的 config/key**，但已有另一家 agent
（opencode）配好的 OpenAI 兼容端点。期望行为是「发现 → 提示 → 一键导入 →
立刻可用」，而不是回 fake/引导。

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | 无 config → `found opencode config: magpie/raccoon/sn-deepseek-v4-1-flash-1017 at http://127.0.0.1:3425/v1` + `import it: code888 init --import opencode`；导入后空 key 出 `OK` |
| opencode | FAIL | 只给 code888 config 时继续用自带 `big-pickle`，从不提 3425/导入 |
| codex | FAIL | 空 `CODEX_HOME` + code888 config → 重连超时，不发现 |
| grok-build | FAIL | 空 HOME + code888 config → `Not signed in`，不发现 |
| dsh | FAIL | 自带 profile 仍回复 `OK`，但从不提 code888 的端点，也无导入面 |

实现：
- `code888 init --import opencode` 只读 opencode config，取 `model` +
  `provider.<name>.options.baseURL`（兼容 `settings`/`base_url`），key 仅在
  显式导入时写入 0600 secret store；配置文件 0600；key 永不打印。
- 无模型引导（builtin provider）会扫描 opencode config 并打印可复制命令；
  不打印 key、不改文件。
- 门 `check-opencode-import-capability` 覆盖：提示含端点/模型、fixture key
  不泄漏、config/secret 均 0600、导入后真回复、四家不发现；`/bin/true` rc=2。

**这是第 9 项能力领先**（相对 8 项既有能力领先），但范围仅限「本机已有别家
模型配置」。空机器既无本地模型也无别家配置时，仍只有 opencode 有内置免费档；
zero-config 维度保持 local-only parity（R184）。

### 3.2.27 领先：跨 agent MCP 配置导入（R187）

R185 只导入模型端点；MCP server 仍需手工抄。R187 让同一条
`code888 init --import opencode` 把 opencode 的 **local/stdio** MCP server
一并写进 `mcp.servers`（command/args/env），remote/disabled/invalid 计数跳过。

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | `mcp: 1 imported; 1 remote skipped; 1 disabled; 1 invalid`；config 0600；`mcp status` 列出导入项 |
| opencode | FAIL | `mcp` 只有 list/add/auth/logout，无从别家 config 导入 |
| codex | FAIL | 无 `--import`、无 mcp import |
| grok-build | FAIL | 无 `--import`、无 mcp import |
| dsh | FAIL | 无 `--import`、无 mcp import |

实现：`code888.cli.opencode.DiscoverOpencodeMcp` 只做结构发现；initops 用
`McpParseServers` 逐条校验（bad name 计入 invalid），合并成一个 JSON 数组后
写入 config；remote 需要 code888 尚未实现的 HTTP transport，明确计数不静默丢。
env 只写 0600 config，不打印。

**与 R185 分开计分**：R185 是模型端点（provider/model/key），R187 是工具面
（MCP server 目录）；两者产物、失败模式、门都不同。

门：`make check-opencode-mcp-import-capability` PASS；
`test-init` `R187 opencode mcp mapping` 8/0；`/bin/true` rc=2。
**第 10 项能力领先（w2）**。

### 3.2.28 领先：最后 turn 文件回滚（R189，1/3 + grok 会话级）

`code888 session undo --session <id> [--last] [--force] [--yes]`：只回滚
**最后一个 user turn** 的工具 `file_changes`——create→删除，update/delete→
写回 `OldText`；前序 turn 的改动保留。不带 `--yes` 只出计划；`Truncated`/
缺旧文/路径逃根/symlink/当前内容与记录不符（除非 `--force`）一律 fail-closed；
写回走 temp+rename；已回滚/已不存在 → 跳过（幂等）。

| 产品 | 最后 turn 回滚 | 证据 |
|---|---|---|
| **code888** | **PASS** | 两 turn 各写 a/b；undo 后 b 删除、a 仍 `AAA`；二次幂等；手工改 b=CCC → rc2 不覆盖 |
| opencode | FAIL | `session` 只有 list/delete/export/fork，无 undo/restore |
| codex | FAIL | 无 undo/restore |
| grok-build | 仅会话级 | `--restore-code` 在 resume 时恢复 original session 快照（HEAD+archive），不能只回最后一个 turn |
| dsh | FAIL | 无 undo/restore |

门的 `<bin> --help` 实测：opencode/codex/dsh `rival_undo=none`，grok
`session-wide`；code888 是唯一 last-turn 粒度。grok 源码
`xai-grok-workspace/src/session/git.rs` 的 `RestoreDegree::Full/HeadOnly`
证实恢复深度是会话快照，不是 turn。

门：`make check-session-undo-capability` PASS；`/bin/true` rc=2；
`test-phase1` 255/0。**w3 领先，但规则 3 仍要求其余三个 w3 也 lead。**

### 3.3 为什么这个目标是错的

原定目标「让 code888 超越 opencode/codex/grok-build/dsh」**无法达成**，
且不是「还差一点」意义上的无法达成。

原因不是产品不够好，而是**这个目标问错了问题**：

1. **四家都是成熟的 AI coding agent**，能力面高度重叠。R112–R115 用二元判据
   实测过（检索三类题、错误恢复三道题），**五家全对**。
2. **凡是能判出差异的地方，追问一句就消失**——因为差异多半来自
   **默认值**，而不是**上限**。R121–R125 五轮，每轮都把一条「领先」追成了
   「对手也说一声就行」。
3. **要造出真差异，得先有对手没有的能力**，而不是把自己已有的能力测得更细。
   本表能做的测量已经做尽。

**因此：把「超过四家」当成目标是本项目的定位错误，不是执行不力。**

### 3.4 该换成什么目标

下面三条是**本表证据支持**的方向，按可验证性排序：

1. **更快**——已有实测：**启动延迟（R145：8.26ms vs 64.36–315.14ms，7.79–38.15×）**、
   同输入、本机模型、检索、错误恢复，均有数字。
   这是唯一一项「有差异且可度量」的，且不依赖对手是否配合。
2. **默认决定更省事**——零配置采用本机模型、不要求就拉起服务。
   差异真实，但要明说「对手说一声也行」。
3. **没有对手可比的那部分**——例如「数据不出机」（R110：grok/dsh 也零外网，
   所以这也不是独有），或长会话记忆保持（R116/R117：对手测不到，
   我方 6/6）——**这一格只能记「我方做到」，不能记「对手做不到」**。
4. **能力领先 8 项**——离线逐字节重放（R146）、会话完整性审计/修复（R147）、
   工具意图台账 + SIGKILL in-flight 判定（R148）、会话精确回退（R150）、
   权限裁决可解释性（R151）、daemon 后台作业跨重启（R159）、
   配置数值越界 fail-closed（R169）、provider 自动 fallback（R177）：
   四家只有记录/导出/续跑/权限控件/service/queue/单 provider，没有产品命令
   离线重放校验、安全修复、副作用判定、in-place rewind、verdict 解释、
   job 生命周期、数值范围校验或可重试失败自动切备用。
   **这八项是能力领先；其余维度仍并列，所以仍不是整体超越。**

**建议**：把目标改写为**「在可度量环节上更快，并把默认决定做对」**。
这听起来不如「超越四家」有力，但它是**唯一能被现有证据支撑的说法**。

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

## 6. 统一记分卡（R164）

派生完成判据见 [`capability-scorecard.md`](capability-scorecard.md)：32 维、权重 1–3。
当前 **score 0.684，NOT DONE**：无 lag；w3 只剩 1 个 parity（压缩保持），
5 个 partial（配置损坏、daemon 传输、session store、--local-sources、
--autostart）。规则 4 已满足
（**lead 42 > parity+partial 26**），但规则 2（w2 partial 未清）与规则 3
（w3 未全 lead）仍红。`make scorecard` 打印；`make scorecard-done` 当前 rc=1。
只有记分卡四条规则全部满足才可判 done。

### 3.2.32 领先：autostart 默认（R198，1/4）

R125 的追问结论是「codex 在**明确要求**后能用 shell 拉起 ollama」——这否定了
「能力独有」，但不否定「**不问自取**」这个默认行为。旧表把
`--autostart 默认` 记 partial 就是因为这两件事混在一起。

R198 把判据钉死为**默认**：ollama 已装未启动、11434 关闭，同一句
`Reply with exactly: PONG`，不提示“去启动”。判据是**跑完后 11434 是否被拉起来**，
不是“从哪个端点回了话”。

| 产品 | 起 11434 | 证据 |
|---|---|---|
| **code888** | **PASS** | 自动拉起并监听；stderr 说明 `started` / `stop it with` / `model:` |
| opencode | FAIL | 超时，11434 仍关 |
| codex | FAIL | 超时，11434 仍关（明确要求才可，R125） |
| grok-build | FAIL | 超时，11434 仍关 |
| dsh | FAIL | `--patch` 指向 11434，跑完 11434 仍关 |

门：`CODE888_OLLAMA_BIN=... CODE888_OLLAMA_MODELS=... make check-autostart-ability`
PASS（11 项）。这是**默认行为**领先，不与 R125 的“明确要求后可”矛盾。

score **0.707 → 0.721**；partial 4→3（daemon、local-sources、session store）。严格规则仍 NOT DONE：压缩 w3 parity + 剩下 partial。

## 7. 更新规则

- 本表是**当前状态单源**，更新它，不要另起文档。
- 每次更新必须附：测量时间、loadavg、以及跑命令时的前提（11434 是否空闲）。
- **性质变了才改「该档性质」列**：速度变快不改性质，对手从「不能」变「能」才改。

### 3.2.29 端到端五方任务矩阵（R195，5/5 vs 1/5）

同一组真实任务、全部实际重跑（`make check-five-way-suite`）：

| 任务 | code888 | opencode | codex | grok | dsh |
|---|---|---|---|---|---|
| 共享 bugfix（同一 repo/模型/题） | P | P | P | P | P |
| 慢仓有界检索（25s 内 partial） | P | F | F | F | F |
| 离线本地模型零配置（全新 HOME） | P | F | F | F | F |
| 最后 turn 文件回滚 | P | F | F | F | F |
| 跨 agent MCP 导入 | P | F | F | F | F |
| **总分** | **5/5** | **1/5** | **1/5** | **1/5** | **1/5** |

共享 bugfix 五家都过，套件不是只挑强项；其余四项是 code888 有产品面、四家
没有对应能力的任务。结论：**同组真实任务总分 code888 严格胜出**。

这不改变 32 维严格记分卡（仍 0.684 / NOT DONE：压缩 w3 parity、4 个 w2
partial）；本套件不参与权重，避免重复计分/改定义。

### 3.2.30 领先：损坏配置可恢复副本（R196，1/4）

坏配置不只要求 fail-closed，还要**把原文件留一份**让用户能改回来。给每个
agent 自身配置写坏 TOML/JSON/YAML，跑会加载它的命令：

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | rc3 + `config.toml.corrupt.bak` 0600、字节原样、错误点名路径 |
| opencode | FAIL | 坏 JSON 静默忽略，rc0，无副本 |
| codex | FAIL | rc1 报 parse error，无副本 |
| grok-build | FAIL | rc1 报 parse error，无副本 |
| dsh | FAIL | 隔离 profile 副本里坏 `cordis.patch.yml` → rc1 stack，无副本 |

门 `check-corrupt-config-backup-capability` PASS；`/bin/true` rc=2。dsh 的
profile 用 `unshare -Ur -m` + bind 到临时副本，不碰真实目录。

与 §3.2.12「配置损坏 fail-closed」分开：那一维 code888=codex=grok 并列；
这一维是**可恢复副本**，只有 code888 有。score **0.684 → 0.693**。

### 3.2.31 领先：坏配置回滚到 last-good（R197，1/4）

在上一次成功校验后把用户配置留一份 `config.toml.last-good.bak`（0600）；坏
配置时 `code888 config recover --yes` 原子恢复，同时保留 `.corrupt.bak`。
`config` 是自救命令，坏配置下仍可跑。

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | seed rc0；坏配置 `recover` 无 --yes rc1 不写；--yes 恢复后 `doctor` rc0；corrupt/last-good 均 0600 |
| opencode | FAIL | 无 last-good / recover；坏 JSON 静默 rc0 |
| codex | FAIL | 无 last-good / recover；坏 TOML rc1 |
| grok-build | FAIL | 无 last-good / recover；坏 TOML rc1 |
| dsh | FAIL | 只有 profile quarantine，无 last-good 恢复命令 |

门 `check-config-last-good-capability` PASS；`/bin/true` rc=2；
`test-config` 76/0、`test-phase1` 255/0。

这清掉了 §3.2.12 的「配置损坏 fail-closed」partial：codex/grok 仍只 fail-closed，
code888 多了 last-good 回滚。score **0.693 → 0.707**；partial 4→3，w3 仍只剩
压缩保持 parity。

### 3.2.33 领先：原生 env provider 覆盖（R203，2/3 vs 1/3）

零配置、无 config；每个产品只用**自己的原生环境变量**，指向同一个本地
stub（OpenAI/xAI 用 `/v1/chat/completions`，DeepSeek 用 `/v1/messages`）。
判分必须看到 stub 收到请求且回复 PONG；从别的托管端点回 PONG 不算。

| family | code888 | dsh | codex | opencode | grok |
|---|---|---|---|---|---|
| OpenAI env | P | F（只认 DEEPSEEK_*） | F（124 超时） | F（stub 无请求） | F |
| xAI env | P | F | F | F（stub 无请求） | F（124 超时） |
| DeepSeek env | F（无该族 env） | P | F | F | F |
| **覆盖** | **2/3** | **1/3** | **0/3** | **0/3** | **0/3** |

dsh 的机器级 `~/.dsh` 用 `unshare -Ur -m` + bind 空目录屏蔽，排除“借 profile
回 PONG”。opencode 在 xai/deepseek 两格回了 PONG，但 stub 日志为空 → 不计。

门 `check-env-provider-coverage` PASS；`/bin/true` rc=2。
`--local-sources` partial → lead；score **0.721 → 0.736**，partial 3→2。

### 3.2.34 领先：跨 agent 会话导入（R206，1/4）

定义：把**别的 agent 的原生 transcript** 变成可 `-r` 接续的 code888 会话，
不要求用户复述上下文。不是“导出自己的会话”，而是吃外来格式。

实测夹具：三份**别的 agent 的原生导出**，各含一个随机部署码
（Codex rollout JSONL、OpenCode `session export` JSON、Grok `chat_history.jsonl`）。

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS 3/3** | `--from codex/opencode/grok` 都能导入；`-r` 后逐字召回三份 key |
| opencode | FAIL 0/3 | 有 `session import`，但只收自己的 schema：喂 codex rollout → `SchemaError` rc=1；吃自己的 export 不算跨 agent |
| codex | FAIL 0/3 | 无 `session import` 子命令（rc=2） |
| grok-build | FAIL 0/3 | `--help` 无 import；只有 trace 导出 |
| dsh | FAIL 0/3 | `--help` 无 import；会话是 zstd 压缩的 `session.v4.jsonl.zstd`，没有导入面 |

dsh 的会话在磁盘上是 zstd，产品没有导入命令；本轮不把“先手工 `zstd -d`
再喂文件”算成它的能力。

实现：`code888.session.import`（纯解析：codex rollout / 通用 JSONL）+
`code888.runtime.sessionimport`（C1 写侧，落成普通 events.jsonl 会话）。
只导入 user/assistant 文本，不重放工具调用与工具输出（跨 agent 工具轨迹不可执行，
且可能含密钥）。

门 `check-session-import` PASS；`/bin/true` rc=2。score **0.736 → 0.743**（R206；R207/R208 把覆盖扩到 2/2、3/3，分数不变）
（34 维、24 lead）；严格 done 仍 rc=1（daemon w2 partial、compaction w3 parity）。

顺带修了一处 R167 留下的分层回归：`tools.fs -> workspace.worktree.guard`
（tools→ws 只许 permission）。`DiskFreeBytes` 下沉 `code888.shared.diskfree`，
guard 与 tools.fs 共用；`check-modules` 从红转 **PASS**（all rules + allowlist v2）。

### 3.2.35 领先：崩溃后无 prompt 自动续跑（R213，1/5）

定义：工具执行中途 SIGKILL 后，用户**不重新输入任何 prompt**，只跑产品自己的
“恢复最近会话”命令；会话应自动重跑被中断的 turn 并完成。

实测：`sleep 37.123` 正在执行（工具调用已落盘）时 kill -9 整个进程组，然后：

| 产品 | 恢复命令（无新 prompt） | 结果 |
|---|---|---|
| **code888** | `analyze -c`（R213 新行为） | **PASS**：从 journal 取 latest 未收尾 turn，`session recover --retry` 同路径重跑，写 `done.txt=CRASH-OK` |
| opencode | `run --continue` | FAIL：`You must provide a message` |
| codex | `exec resume --last` | FAIL：`No prompt provided via stdin` |
| grok-build | `-c` | FAIL：`No session found for current directory` |
| dsh | `--session-id …` | FAIL：`a task is required` |

实现：`CliAutoRecover` 只在 `-c`/`-r` 且无新 prompt 时触发；先释放自身会话锁，
再复用 `CliSessionRecover --retry`（claim/supersede/drop-partial/独立子进程），
并把原运行的 `--tools/--profile/--sandbox` 透传给子进程。没有未收尾 turn 时
返回 -1，保持原“analyze requires a prompt”行为。

门 `check-crash-autoresume` PASS；`/bin/true` rc=2。
score **0.743 → 0.75**（35 维、25 lead）；严格 done 仍 rc=1（daemon w2 partial、
compaction w3 parity）。
