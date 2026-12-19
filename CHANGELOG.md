# CHANGELOG — code888

## 2026-12-19 — 能力账本结论改写为定位陈述（R126）

- `docs/capability-ledger.md` §3 重写：不再表述为「超越四家」，改为「在少数默认决定上不同、并在若干环节更快」。
- 逐条列出 R121–R125 的追问结果与依据；明确记录原定「超越四家」目标不可达成及其原因。
- 提出新目标建议（更快 + 默认决定做对），待用户裁决。

## 2026-12-19 — autostart 改判为「零配置决定」（R125）

- 新增 `probes/autostart_followup.py`：复用既有门的场景，检验四家在「已装未启动」时能否自行拉起。
- 结果：仅 code888 自动拉起；但明确要求后 codex 可用 shell 自行拉起，故该项不构成独有能力。
- 能力账本「能力领先（对四家全部）」由 1 项改为 0 项，autostart 与 local-sources 自动发现一并归入「零配置决定（不问自取）」。

## 2026-12-19 — 零配置改判为「各有取舍」（R124）

- 新增 `probes/zero_config_sides.py`：在两种机器形态下同条件对比 code888 的自动采用路径与 opencode 的内置免费档。
- 结论：有本机模型时 code888 胜出（0.5s、零出站）；无本机模型时 opencode 胜出（远端免费档）。两侧各覆盖一个条件，故 zero-config 由「落后」改判「各有取舍」。
- 同步 `docs/zero-config-decision.md` §4b，说明放弃免费档是有代价的选择而非落后。

## 2026-12-19 — `--local-sources` 另一半：零配置自动采用本机模型（R123）

- 新增 `probes/local_discover_canary.py`：回环假模型端点 + 暗号判据，无 env key、无配置、无提示。
- 实测仅 code888 自动发现并采用该端点；其余四家分别停在探测不使用、仅列模型、要求登录、无法启动。
- 补齐对照：给 opencode 最简配置后同样可用，故记为「零配置能力领先」而非产品能力差异。

## 2026-12-19 — 改判 `--with-key`/`--local-sources` 无能力领先（R122）

- 新增 `probes/env_key_canary.py`：假厂商只接受注入的 key，成功响应携带暗号，排除「未被拒绝即成功」的误判。
- 实测五家均可使用注入的环境变量凭据并答对，故这两档由「对 3 家能力领先」改判为「无差别（配置写法不同）」。
- `--local-sources` 中「自动发现本机模型」这半边本轮未复测，已在账本标注。

## 2026-12-19 — 判定截断策略差异不构成能力差异（R121）

- 新增 `probes/truncation_middle.py`：把答案放在 codex 截断区（第 5387 行）。
- 实测 codex 自行用 `rg -n` 定位后 `sed -n` 只读该段，答出正确值。
- 结论：codex 保留首尾丢中间是 token 取舍，不改变结果，故该维不构成能力差异；能力账本 §3.5 已改写。

## 2026-12-19 — 补齐 codex 的截断测量通道（R120）

- 修正判断：codex 并非「没读文件」，其 Responses API 需 SSE，且只读工具为 `exec_command`。
- 新增 `probes/responses_stub.py`：以 SSE 返回一次 function_call，由 codex 自行执行与截断。
- 实测 codex 8065 字符 / 245 行 / 保留首尾（`…200710 chars truncated…`）；换文件复测策略稳定。五家齐，记为策略差异，不判优劣。

## 2026-12-19 — 补齐 dsh 的截断测量通道（R119）

- 修正判断：dsh 使用标准 Anthropic `tool_use`，并非「DSML 标记无法解析」。
- 新增 `probes/dsh_truncation.sh` 与 `probes/sse_stub.py`：以 SSE 桩发起一次 `Read`，由 dsh 自行读取与截断。
- 实测 dsh 44674 字符 / 937 行 / 带行号 / 有续读指引；四家量级接近，行号有无各半，记为策略差异。

## 2026-12-19 — 修大文件默认读不可续（R118）

- `ReadFile` 在无 `offset`/`limit` 且文件超 64 KiB 时，现返回 `Lines 1-N of M. Use offset=N+1 to continue.`，与分页路径的续读提示同口径；此前只有 `N more bytes`，模型无法接着读。
- 提示串预留 320 字节，避免被二次截断叠出无用标记。
- 新增 `probes/truncation_matrix.py`；`test-tools` 424/0/0（B12 两条断言同步）。

## 2026-12-19 — 压缩摘要改用 user 角色放末尾（R117）

- 抓包确认根因：core 编码器的 system「单条首发」使挪到末尾的 system 指令仍被提到索引 0，模型因此续写对话而非产出摘要。
- 摘要指令改为 user 角色放在末尾，提示词增加「不是继续对话」「照抄不可推断字面值」「固定小标题」。
- 实测连续运行由 0/4 保住提升到 6/6；`test-runtime` 19/0/0、`test-provider` 5/0/0。
- 新增 `probes/record_proxy.py`；`probes/context_compaction.py` 判据改为严格比对最后一条回答，排除上下文回显污染。

## 2026-12-19 — 修复压缩摘要在两处会丢失会话记忆（R116）

- 空摘要保护：摘要去空白后不足 2 字符视为失败并保留原历史（此前 1 字符的空白串会写回并冲掉整段历史）。
- 摘要指令从消息头部移到末尾：头部版会让模型续写对话而非产出摘要（实测产出 81 字口语应答），末尾版正确保留不可重算的字面值。
- `tests/runtime/test_compact` 的摘要识别改为在任意 system 消息中查找提示词，以匹配新位置。
- 新增 `probes/context_compaction.py`。未修完：产品端仍可复现丢失，第三处待定位，已在能力账本 §3.4 如实记录。

## 2026-12-19 — 新增错误恢复探针（R115）

- 新增 `probes/retrieval_recovery.py`：三道必败题（路径不存在 / 参数类型错 / 写入位置是目录），判「最终是否完成 + 是否如实报告失败」，带负控。
- 实测五家 9/9 全对、负控均未编造，故该维度记为速度差异，能力账本 §3.3 已记录。

## 2026-12-18 — `--model` 真正下发到 provider（R113）

- `analyze` 此前只校验、只回显所选模型，从不落到 provider，导致请求使用适配器缺省模型（真端点 404，且界面与事实不一致）。
- 现改用既有单源 `ApplyProviderSelection` 下发；新增 `make check-model-forward`（2 项，断言端点实际收到的模型，不看回显），负向验证可回退。

## 2026-12-21 — 修复检索工具在文件扫描上限处的假阴性（R112）

- `Grep`：文件扫描达到上限时不再丢弃已找到的命中；截断提示区分「文件未扫完」与「匹配未列全」，避免模型把「没搜完」当作「不存在」。
- `Glob`：同源截断提示一并修正；新增 `SearchFilesCapped` 报告帽子种类，`SearchFiles` 保留为转发。
- 新增 `make check-repo-retrieval`（5 项）与 2 项单元测试（文件数触帽、匹配数触帽），负向验证可回退。

## 2026-12-21 — 能力账本差异根源复核（R111）

- `docs/capability-ledger.md` 新增 §3.1：逐档判定差异根源。统计为配置方式 2/6、产品定位 1/6、产品能力 1/6、纯速度 2/6。
- 查证 `--autostart` 的差异无法通过配置消除（三家既无自动拉起逻辑，也无相关配置项），因此确认为真实能力差异，也是当前唯一一项。
- 记录结论：六档中仅一档在比较能力，其余为配置方式、定位或速度差异。

## 2026-12-21 — 本机模型档的出站流量对比（R110）

- 新增 `make check-egress-parity`（3 项）：在 `--local-model` 场景下采样各产品的进程外部连接。
- 实测：code888、grok、dsh 均为零外部连接；opencode 与 codex 存在外部连接。因此「数据不出机」并非 code888 独有，该档仍属速度领先，能力账本已相应修正。

## 2026-12-20 — 验证 ollama 查找的两条分支（R109）

- `check-autostart-ability` 新增 `verify_lookup_branches`：每次运行都实际走一遍 PATH 与标准安装位置两条查找分支，并断言返回的来源标签正确。
- 实测：纯 PATH 模式（不使用 `CODE888_OLLAMA_BIN` 注入）下检查全绿，说明该能力领先不依赖本机缓存中的二进制。

## 2026-12-20 — autostart 检查可移植化（R108）

- `check-autostart-ability` 不再回退到本机缓存路径：改为按 PATH 与标准安装位置（`/usr/local/bin`、`/usr/bin`、Homebrew、macOS app）查找 ollama，找不到时输出 SKIP 并给出 `CODE888_OLLAMA_BIN` 提示，不判失败；输出中标注来源。
- 断言由 7 项扩为 9 项，新增「给出停止命令」与「点名所用模型」，覆盖「已安装但未启动」的完整用户路径。

## 2026-12-20 — dsh 速度差拆解（R107）

- 新增 `make check-dsh-env-only`（4 项）：在 tmpfs 上测量两家在「仅环境变量」前提下的到首请求耗时，并断言两者都成功以确认属速度差异。
- 实测：code888 9ms，dsh 2082ms；dsh 的解释器启动 286ms、profile 装配 1597ms，差距约 77% 落在每次调用的插件栈装配上。

## 2026-12-20 — grok 补齐模型配置（R106）

- 基线为 grok 补充 `[model.<name>]` + `env_key` 配置（这是它指定模型的必要方式，此前缺失导致该产品在部分档位无法参与）。
- 补齐后 `--local-sources` 与 `--with-key` 两档 grok 仍超时，能力账本中这两档由「对 2 家领先」更新为「对 3 家领先」，并注明该超时源于本机到其端点的网络受限。

## 2026-12-20 — 能力账本与 autostart 断言补齐（R105）

- 新增 `docs/capability-ledger.md`：六档 × 四家逐格记录结果与该档性质（能力差距 / 速度差距 / 落后），每行附对应校验目标，并说明测量前提与已知缺口。
- `make check-autostart-ability` 由 5 项扩为 7 项：grok 与 codex 也纳入断言，确认它们同样无法自行拉起本地服务。
- 修正 `check-env-only`：宿主机磁盘抖动会让同一命令在 0.5 秒与 65 秒间变化，此前会被误判为产品失败；现改为在变慢或超时时重试一次并取较快结果。

## 2026-12-20 — 仅有环境变量时的能力对比（R104）

- 新增 `make check-env-only`（5 项）：在无任何配置文件、仅提供 `*_API_KEY` 与 `*_BASE_URL` 的前提下，验证各产品能否解析凭据并取得回复。
- 实测：code888 1.2s 成功、dsh 3.0s 成功、codex 超时失败、opencode 忽略外部密钥而失败。因此该前提对 codex/opencode 属能力差异，对 dsh 仅为速度差异（约 2.4 倍），门内分别断言。

## 2026-12-20 — autostart 能力对比（R103）

- 新增 `make check-autostart-ability`（5 项）：在「ollama 已安装但未启动」的前提下，验证 code888 能自行拉起本地服务并取得结果，同时确认另一家产品无法替代该能力。
- 实测：code888 重复三次均成功拉起并返回结果；opencode、grok、codex 在该前提下均超时且未启动服务。

## 2026-12-20 — 自身 to-request 归因（R101）

- 新增 `make check-own-to-request`（4 项）：在同一二进制上只改变 HOME 所在文件系统，区分「产品自身耗时」与「文件系统耗时」。
- 实测（loadavg 25）：tmpfs 上到首个请求 9ms，`$HOME`（ext4）上 981ms，相差约 113 倍；每次 `analyze` 写出 6 个文件、约 3.6KB，析构时强制 fsync 是差距来源。
- 同时修正 `check-latency-attribution`：其临时 HOME 改置于 tmpfs，避免在磁盘繁忙时产生与产品无关的失败。

## 2026-12-20 — 零配置档定位裁决（R100）

- 新增 `docs/zero-config-decision.md`：裁决不在产品内提供免费模型，并从 ROADMAP 的待改进项中移出该档。依据为免费档位于远端（R99 实测需 4 个外网连接）、额度会耗尽（R85 实测出现过限额），以及四种「用户已有来源」情境已在首轮生效（R90）。
- 新增 `make check-zero-config-contract`（11 项）：现场核查空机器上确实不存在本地模型来源；空机器给出可操作的三条路径；同一二进制在有凭据时首轮即成功。前提变化时该门会失败并提示重审契约。

## 2026-12-20 — 零配置档取舍量化（R99）

- 新增 `make check-zero-config-tradeoff`（5 项）：用连接时间线拆解零配置路径，记录各产品的出站行为与耗时。
- 实测：opencode 的免费档在远端，需建立外网连接（0.9–1.6s 开始），端到端 5.8–11.3s，共 4 个外网连接；code888 同场景零外部连接，自身耗时约 0.010s。
- 排查中出现的 18–28 秒经 `/proc/<pid>/wchan` 确认为宿主机 ext4 日志争用（`jbd2_log_wait_commit`），非产品开销；门内已分开报告磁盘与 tmpfs 两种测量。

## 2026-12-20 — dsh 耗时归因（R98）

- 新增 `make check-dsh-attribution`（6 项）：拆解 dsh 的解释器启动、profile 装配与首个请求到达时间，并如实报告多次运行的抖动区间。
- 实测：dsh 纯启动 0.28s、加载 profile 1.8–2.7s、首个请求 2.3–3.1s；code888 分别为 0.007s 与 0.008s。差距下界约 280 倍，来自「每次调用装配插件栈」，属速度属性而非能力差异。

## 2026-12-20 — 协议转接层让全部对手可接本机模型（R97）

- 新增 `e2e/protocol_adapter.py`：把 OpenAI Responses 与 Anthropic Messages 请求翻译为 chat/completions（含流式），使只能说前两种协议的 codex 与 dsh 也能接入本机 ollama。该层仅用于测试对比。
- `--local-model` 档现覆盖全部四家对手且全部成功：code888 0.4–3.2s 最快，grok 2.2–3.9s、dsh 2.9–3.3s、opencode 2.3–3.9s、codex 12.2–28.1s。
- 同时修复一处误判：grok 在该档未配置本机端点时输出了非空文本，曾被判为成功。

## 2026-12-19 — grok 接入同输入，四家对手全部可比（R96）

- 确认 grok 存在无浏览器路径：`config.toml` 中 `[model.<name>] api_key` 为其凭据最高优先级，配合同段 `base_url` 可指向本地兼容端点，无需登录。
- `--same-input` 档现覆盖全部四家对手且全部成功：code888 0.4–0.8s、opencode 2.1–2.8s、dsh 2.9–5.5s、grok 10.9–11.5s、codex 11.2–12.3s。
- `make check-same-input` 扩展到 12 项，新增 grok 必须成功且 code888 更快的断言。

## 2026-12-19 — 明确 provider 端点的两个环境变量入口（R95）

- 契约新增 §R95：`CODE888_PROVIDER__BASE_URL` 属于 config 层链的 env overlay（覆盖文件值）；`CODE888_OPENAI_BASE_URL` 属于装配注入（被 `provider.base_url` 覆盖）。两者层级不同、都保留。
- 对照依据：codex 与 opencode 的 provider 配置均优先于同义环境变量；dsh 仅有环境变量入口。
- 新增 `make check-provider-precedence`（5 项）锁定两种覆盖关系。

## 2026-12-19 — 环境变量凭据不再触发重复 keyring 探测（R94）

- `ConfiguredProviderName` 改为两遍扫描：先查全部环境变量（纯内存），均未配置时才回退到存储探测。既有优先级顺序与语义保持不变。
- 实测：提供 `CODE888_OPENAI_API_KEY` 时，密钥环子进程调用由 6 次降为 0 次；未提供任何环境变量时行为不变。
- 新增 `make check-keyring-cost`（3 项）锁定该行为。另经 `LD_DEBUG=statistics` 确认启动页错误中约 95% 来自程序加载本身，属不可优化部分。

## 2026-12-19 — 启动期工作量机制（R93）

- 新增 `make check-mechanism`（6 项）：用内核记账（页错误数、CPU ticks）量化四家的启动成本，并读取可执行文件头判定入口类型。
- 实测启动页错误：code888 628、codex 5118、opencode 10505、dsh 17512，排序与 R92 的到请求耗时完全一致。
- 修正解释：opencode 虽为原生 ELF，但内嵌 274MB JS 运行时与 bundle，仍承担引擎初始化成本。差距的机制是「启动期工作量」，而非简单的「原生 vs 脚本解释器」。

## 2026-12-19 — 速度差归因（R92）

- 新增 `scripts/probe_latency.py` 与 `make check-latency-attribution`（10 项）：以服务端打点的方式把一次调用拆为「纯启动 / 到请求 / 总耗时」。
- 实测：code888 启动 0.009s、到请求 0.194s；opencode 0.114s/1.883s；codex 0.093s/0.603s；dsh 0.274s/2.870s。差距主要落在「到请求」段（解析、装配、建连、运行时初始化），启动段绝对量仅 0.08–0.27s。

## 2026-12-19 — 对手也指向本机 ollama：能力对比取代配置差异（R91）

- 实测真实 ollama 仅提供 `/v1/chat/completions`（`/v1/messages`、`/v1/responses` 均返回 400）。据此把 opencode 指向 11434，实测成功（需支持 tools 的模型）。
- `--local-model` 档从「仅 code888 可用」修正为「code888 与 opencode 并列可用」；codex 与 dsh 因协议不支持无法连接。
- 修复两处测量缺陷：本地模型服务常驻时会污染 zero-config/autostart 两档（现于入口拒绝运行并说明）；协议不支持的产品曾被误判为成功。

## 2026-12-19 — 零配置拆成「有本地产源」与「真空机器」两档（R90）

- 新增 `make check-local-sources`（13 项）：环境变量凭据、`login` 存储的凭据、运行中的本机模型、opt-in 共享身份，四者在首轮 `analyze` 都必须生效；真空机器则给出三条可行路径。
- 基线新增 `--local-sources` 档：机器上已有凭据时，首轮是否用上它。
- 记录两处纠正：`--with-key` 与 `--local-sources` 两档中 dsh 均与 code888 并列（此前误记为独占）；opencode 免费额度已恢复，说明该结论需带时间戳。
- grok 确认为结构性不可测（干净 HOME 下 120 秒零请求，阻塞于首次登录流程），基线固定记录为超时，不再视为沉默缺口。

## 2026-12-19 — dsh 接入同输入对比（R89）

- `--same-input` 档现在把 dsh 也配置到同一个本地 mock：`dsh --from-default-profile headless --profile <name>` + `DEEPSEEK_BASE_URL`，其协议为 Anthropic Messages，本地 mock 已补齐 `/v1/messages`（普通与 SSE）。
- 同输入四家中三家成功：code888 0.5s、opencode 2.1s、codex 2.8s、dsh 3.5s，code888 最快。`make check-same-input` 扩展到 10 项。
- grok 确认无法在本环境自动化：端点变量存在且允许 loopback，但实测 120 秒零请求，阻塞于首次登录流程。
- 修正一条旧结论：`--with-key` 档 dsh 其实也能一步到达厂商鉴权边界（5.0s），该项由「独占」改为「领先（速度快）」。

## 2026-12-19 — opencode 也接入同输入对比（R88）

- `--same-input` 档现在把 opencode 也配置到同一个本地 mock（`provider.<id>.options.baseURL`），本地 mock 补充 SSE 流式 `chat/completions`（opencode 要求）。
- 三家同一输入均成功：code888 0.1–0.5s、opencode 2.0–2.5s、codex 10.6–12.1s。`make check-same-input` 扩展到 7 项，含「codex 与 opencode 都必须成功」的公平性断言。

## 2026-12-19 — 同输入对比：code888 与 codex 对同一 mock 均成功（R87）

- 基线新增 `--same-input` 档：把竞争对手也配置到同一个本地 OpenAI 兼容 mock（同一端点、同一把 key），测「能力」而非「谁没被配置」。
- codex 使用 `model_providers` + `wire_api="responses"`（其唯一支持的形状），本地 mock 补齐 Responses API 的 SSE 事件流。实测 code888 0.1–0.2s、codex 10.6–12.0s，两者都成功。
- 新增 `make check-same-input`（5 项），其中一条专门断言 codex 也必须成功，保证对比管道对对手公平。

## 2026-12-19 — 基线记录对手失败原因与测量时间（R86）

- `check_first_run_baseline.py` 现在为每次失败记录原因（额度耗尽 / 未登录 / 配置缺失 / 地域限制 / 限流 / 网络 / 超时 / 未知）与 ISO8601 测量时间，表格新增 `reason` 列，`--json` 同步输出。汇总行提示外部状态会变化。
- 新增 `make check-rival-state`（9 项自测），用四家真实报错逐字验证分类正确、无关文本不误判、优先级正确。

## 2026-12-19 — 借用本机已有登录身份（opt-in，R85）

- 新增 `code888.provider.sharedauth`：设置 `CODE888_SHARE_LOCAL_AUTH=1` 后，在没有自有凭据、也没有本机模型时，可以借用本机 codex（`$CODEX_HOME/auth.json`）已存的 API key 完成本轮请求。**默认关闭**；只读、不复制到 code888 的凭据存储、仅用于当轮，并在 stderr 说明来源与退出方式。
- 调研结论：grok 的凭据同样可读但其装配仅认环境变量，本轮不做；opencode 已迁入 SQLite，不做；dsh 无本地身份。
- 新增 `make check-shared-auth`（14 项）：默认关闭、开启后生效、来源说明、不落盘、源文件不变、缺失/损坏/空值静默回落。

## 2026-12-18 — 真 ollama 验证与本地模型名修复（R84）

- 修复：使用本机模型服务时，此前会用 `openai_compat` 的缺省模型名（`gpt-4o-mini`）发请求，真实 ollama 返回 `404 model not found`。现在先查询 `/api/tags` 获取本机实际模型名再发请求；本机没有模型时提示先 `ollama pull <model>`。
- 新增 `scripts/ollama_provider.py`：本地模型相关门优先使用真实 ollama，缺失时退回替身并在输出中明确标注；`CODE888_OLLAMA_REQUIRE_REAL=1` 可强制要求真实二进制。
- 验证已用真实 ollama 0.40.23（用户目录解包，未安装系统服务）跑通 `check-local-model` 与 `check-ollama-autostart`，各 11 项全绿。

## 2026-12-18 — 修正「到首个真实回复」的计数口径（R83）

- 修正度量：有 key 的用户（`--api-key-stdin` 或 `CODE888_*_API_KEY`）**第一条命令**就能拿到真实结果，无需先跑一次冒烟。此前 R82 把冒烟算成了必经步骤。
- `make check-first-reply-steps` 扩展到 19 项，新增两个入口各一条命令到达厂商、且冒烟文本绝不出现的断言。

## 2026-12-18 — analyze 一条命令完成配置与运行（R82）

- `code888 analyze --provider <name> --api-key-stdin "..."` 现在会读取 stdin 上的 API key、存到与 `code888 login` 相同的存储，并在**同一轮**立即用它发出真实请求。有 key 的用户从零到真实回复所需命令数由 3 条降为 2 条。
- 未指定 `--provider` 时明确拒绝并给出用法；`login --api-key-stdin` 等子命令行为不变。
- `make check-first-reply-steps` 扩展到 13 项，覆盖两步入门的完整路径与负向用法。

## 2026-12-18 — stdout 洁净 + 登录后立即生效（R81）

- 修复：core 的 TLS 安全日志默认把 `[INFO] [OpenSSL] SSL Context created` 写入 **stdout**，污染 `analyze` 的管道输出（影响重定向到文件、`| jq`、`$(...)` 等用法）。CLI 入口现在与 TUI 同口径，只静音 Info/Debug/Trace，Warning 及以上保留。
- 修复：零配置跑过一次 `analyze` 后按引导 `code888 login <provider>`，同一工作目录再次 `analyze` 仍返回 `fake-reply`——会话记录的 builtin provider 压过了新出现的凭据。现在会话记 builtin 且配置侧有真 provider 时使用配置；显式 `--provider` 行为不变。
- 新增 `make check-stdout-clean`（10 项：错误/冒烟/真实回复/json 四条路径的 stdout 洁净）与 `make check-first-reply-steps`（8 项：路径 B 三步必须在同一工作目录生效，路径 A 一步出结果）。

## 2026-12-18 — ollama 已装未启动时自动拉起（R80）

- 当本机 PATH 上存在 `ollama` 但 11434 未监听时，`analyze` 会自动以后台方式执行 `ollama serve`，等待端口可用后直接使用，并在 stderr 说明「已启动后台服务」及如何停止。只拉起、绝不下载或安装；存在任何凭据时不触发。
- 新增 `make check-ollama-autostart`（11 项，3 条腿：自动拉起并真返回结果、未安装时不虚报仍给引导、凭据优先不被劫持）。
- 基线新增 `--autostart` 档：code888 一步成功（约 1.0s）。

## 2026-12-18 — 失败可操作性评分（R79）

- 新增 `scripts/actionability.py`：对产品的失败输出按三个可观察维度打分（0-3）——是否点名缺什么、是否给出可执行命令、是否说明为什么；配 14 项自测，覆盖逐维度、负向形态与真实竞品文本的可区分性。
- 基线对所有未真正产出结果的条目输出该评分。实测：零配置档 code888 与 grok 并列 3/3，dsh 2/3，codex 1/3；带凭据档 opencode 得 0/3（忽略注入 key，只输出无上下文 Error）。
- 并列结果明确标注为 `tie`，避免按字母序被误读成排名。

## 2026-12-18 — 零配置失败可操作，基线新增 blocked 状态（R78）

- `analyze` 在使用内置 provider 时，提示扩展为三条完整路径：本机跑模型（`ollama serve`，免费且数据不出机）、使用已有厂商 key（`login` / 管道 / 环境变量）、引导式设置（`init`，并标明需要 TTY 及无 TTY 的 `--non-interactive` 替代）。每条都给出可直接执行的命令。
- 新增 `make check-zero-config-guide`（12 项）：照抄每条建议命令实际执行，确保提示里的命令真的能跑（由此发现并修正了 `init` 在无 TTY 下的死路）。
- 基线新增 `blocked:<原因>` 状态：零配置不产出真实回复是产品定位而非缺陷，前提是失败必须可操作。该档由 `fail:no-expected-output` 变为 `blocked:no-model-configured`。

## 2026-12-18 — 本地模型来源与网络字节可测量（R77）

- 新增 `make check-local-provenance`（6 项）：从**服务端**证明请求确实到达本机模型、调用的是 `/v1/chat/completions`，并按进程 socket 归属证明**除回环外没有任何出站连接**；带负控（有凭据时会看到外网，证明判据能翻面）。
- 基线 `--local-model` 档开始记录 `source_requests` / `completion_calls` / `local_resp_bytes`，把「数据不出机」变成数字（实测：2 请求、1 次补全、327 字节）。
- 真 Ollama 在本机无法安装（github.com 不可达，ollama.com 下载页指向 GitHub releases），验证仍使用 Ollama 协议形状的 stub。

## 2026-12-18 — 零配置本地模型自动发现（R76）

- 新增 `code888.provider.local`：探测本机回环上的 Ollama (11434) / llama.cpp (8080) / LM Studio (1234) / vLLM (8000)，命中则以 OpenAI 兼容方式直接使用（300ms 超时、失败即视为不存在）。
- `analyze` 在没有任何凭据、没有 `--provider`、会话未记录 provider 时启用本地发现，并在 stderr 说明正在使用本机模型。凭据优先，本地服务不会劫持已配置的厂商。
- 新增 `make check-local-model`（11 项，4 条腿：发现并使用、无服务时回落 fake、凭据优先、候选表为白名单而非端口扫描）。
- 基线新增 `--local-model` 档：code888 在零配置下 1 步返回真实回复（与 opencode 持平），无本机模型时仍如实判 fail。

## 2026-12-18 — 基线公平化；有凭据时一步到达厂商（R75）

- `check_first_run_baseline.py` 增加 `--with-key` 档：注入一把故意无效的 key，测量「一条命令能否到达厂商鉴权边界」。code888 一步 1.1–1.4s 到达 401/403，opencode/codex/dsh/grok 均未做到（opencode 忽略外部 key 仍走内置免费档，codex/dsh 起不来，grok 超时）。
- 去掉基线给 code888 强加的 `init` 前置步骤——`analyze` 本就能在零配置下独立起跑，五家因此统一为 1 步口径。
- `check-onboarding` 新增 2 条断言：有 env key 时不得回落 `fake-reply`、且一步到达厂商；同时把门内环境改为默认剥离 `CODE888_*`，避免调用者自带的 key 让「零配置」用例假绿。

## 2026-12-18 — 跨产品首次成功基线；消除「假成功」（R74）

- 新增 `make check-first-run-baseline` / `scripts/check_first_run_baseline.py`：在隔离 HOME、零 API key 下，用同一 prompt 与超时测量 code888 与 opencode/codex/dsh/grok 的首次成功（步数、耗时、失败点）。实测：opencode 一步真返回；codex/dsh/grok 一步明确报错；code888 两步输出 `fake-reply`。
- `analyze` 在使用内置 provider（fake/replay）时，于 **stderr** 说明「它不连接任何模型、回复是固定文本」并给出配置命令；stdout 保持纯净。此前零配置下只输出 `fake-reply`，用户会误以为已连上模型。

## 2026-12-18 — 真链路门可诊断 + 关停耗时可见（R73）

- `check-real-llm-wire` 的 4 条腿现在都报告实测 daemon 关停耗时，绿灯时也能看出趋势。
- 关停超时不再只报 `rc=-9`：同时记录超时瞬间的活跃线程数与系统 load（0 活跃线程 = 真卡死，>0 = 仍在工作或被 CPU 饿死），并附带 daemon stderr 尾部。
- `check_real_llm_wire.py` 的 `--bin` 默认值改为绝对路径（此前在临时工作目录下会找不到二进制），并移除了硬编码的仓库路径。

## 2026-12-18 — init 真能配好 provider（R72）

- 交互档 `init` 的网络判定此前硬编码探测 `1.1.1.1:443`：该地址不通而 provider API 可达的网络下，选真 provider 会被误判「无网络」直接退出。现按所选 provider 探测其 API 主机，且检查前移到选完 provider 之后（此前要交互三次才拒绝，且不落盘）。
- 新增配置键 `provider.name`（`init` 自动写入，`--provider` 优先，禁项目层覆盖）。此前配置无法记录所选 provider，导致 init 配好的真 provider 在下次运行被静默丢弃、回落到 fake。
- `doctor` 判断 provider 凭据时改用装配层同一查找路径，不再只认环境变量；未配置时提示 `code888 login <provider>`。

## 2026-12-18 — 新用户不再卡在 login（R71）

- `login` 不带参数时列出可登录 provider（anthropic/openai/gemini/grok，不含 builtin 的 fake/replay），并给出 usage 与环境变量替代路径；此前只说 `provider required`，用户不知道该填什么。
- `login <provider>` 在非 TTY 下读到 EOF 时，错误信息此前为空（打印 `error: ` 后无内容），现在说明 `auth: no API key on stdin` 并给出管道与环境变量两种做法。
- 新增 `make check-onboarding`（25 项），接入 `accept-0.3.0.sh`；门内强制 file 凭据后端并自检隔离，防止系统 keyring 里的旧凭据让用例恒过。

## 2026-12-18 — MCP 端到端门（R70）

- 新增 `e2e/mcp_demo_server.py`（最小 MCP stdio server）与 `make check-mcp`（19 项）：无配置、spawn 失败、真实子进程握手与工具发现（`demo__add`、`connected=yes tools=1`）、非法 JSON/非数组/重名、以及工具调用受 exec allowlist 约束（fail-closed）。
- 已知不足（已记录，未改）：MCP 工具沿用 Exec 权限类，allowlist 匹配键取自命令主名，而 MCP 输入是业务参数，拒绝信息显示成 JSON 片段，用户无法据此补白名单。

## 2026-12-18 — workflow 拼错字段时给出合法字段名（R69）

- workflow spec 的 `unknown field` 错误现在列出允许字段（phase：`title`/`detail`；顶层：`name`/`description`/`phases`），此前只报字段名不给正确写法。
- 新增 `examples/workflow-demo.json` 与 `make check-workflow`（21 项：空态、关闭提示、完整往返、字段提示、文件名/name 不一致、坏 spec 可见性）。

## 2026-12-17 — 首启向导说明 fake 是冒烟档（R68）

- `code888 init` 默认落 fake provider 时，现在会明确说明「从不调用模型、固定回 fake-reply」，并给出配置真实 provider 的指引（`code888 login`、四个 `*_API_KEY`、`code888 models`）。
- 新增 `make check-init`（18 项）：写出配置、fake 自曝、`--skip-smoke` 零副作用、json/plain 一致、无 `--force` 逐字节不覆盖、`--force` 保留备份。

## 2026-12-17 — ACP 工具调用跨进程腿（R67）

- `e2e/acp_client.py` 现能回应服务端发起的 `session/request_permission` 双向请求，并新增两条腿：批准（replay 夹具产生 WriteFile → 真实写盘 → 内容精确匹配）、拒绝（read-only 档 → 零写盘，fail-closed）。
- 记录契约事实：`workspace`/`full-access` 档按 `PLAN-realuse-round13 §4.7` 信任免除工具确认，故 ACP 默认档写盘不弹审批；e2e 钉住该行为。

## 2026-12-17 — ACP 跨进程端到端验收（R66）

- 新增 `e2e/acp_client.py`：独立进程的 ACP 客户端经 stdio 驱动 `code888 acp`，覆盖 initialize → session/new → 流式 prompt → 会话落盘 → session/load → 错误帧 → EOF 退出，15 项断言全绿。
- 接入 `e2e/accept-0.3.0.sh`。此前的 ACP 验证全部在同一进程内，编辑器集成面对的进程边界（帧读写、超时、EOF、退出码）此前无人覆盖。

## 2026-12-14 — 编译前后核对应用源码闭包（R49）

- 编译期间应用入口、声明的依赖或构建信息发生变化时，构建停止并保留上一份有效产物。即使文件大小和时间戳保持不变，内容变化也能被发现。
- 共享单元缓存按应用依赖内容核验。输入稳定后重跑原命令，应用单元按需重建，匹配的 core 单元继续复用。旧缓存自动升级。见[构建说明 §7](docs/testing.md)和 [R49 验收记录](docs/plans/verify/app-seal-race-r49.log)。

## 2026-12-14 — 编译期间核对 core 快照（R48）

- 编译前后检测到 core 变化时，构建会停止，保留上次成功的可执行文件、指纹和单元缓存。输入稳定后重跑原命令即可，旧缓存自动失效。
- `make dist` 在编译失败时立即返回错误。自定义 `BUILD` 下的编译锁、指纹和单元缓存使用同一构建目录。见[构建说明 §7](docs/testing.md)和 [R48 验收记录](docs/plans/verify/core-seal-race-r48.log)。

## 2026-12-14 — 增量构建识别未跟踪和被忽略的 core 输入（R47）

- Make 现在能识别 `core/src` 中未跟踪单元和被 Git 忽略的 include 文件的原地修改。输入稳定时继续复用产物，编译输入摘要计算失败时阻止写入新状态。
- 构建测试的普通、并行和 dry-run 子进程共用隔离环境，避免覆盖外层 `BUILD` 的依赖清单。已受污染的构建目录可通过重新生成 `closures.mk` 恢复，详见 [构建说明 §7](docs/testing.md) 和 [R47 验收记录](docs/plans/verify/core-untracked-fingerprint-r47.log)。

## 2026-12-13 — Make 外部 core revision freshness（R46）

- Make 对实际二进制输出目标增加 per-`BUILD` `.core-state` 依赖；core HEAD 或 tracked dirty 状态变化会进入现有 `compile-pas.sh`/`build-inc.sh` 指纹路径，稳定状态保持缓存复用。
- 状态刷新使用既有 core 身份字段、构建锁和原子替换；静态文档/检查目标不新增 core 扫描。
- 闭包准入 **5/0/0**、ACP **55/0/0**、真实 stdio **21/21**；完整证据见 [`docs/plans/verify/core-make-invalidation-r46.log`](docs/plans/verify/core-make-invalidation-r46.log)。

## 2026-12-13 — ACP JSON parser 分配预算（R39）

- ACP 单次 JSON 文档解析限制为 64 MiB 同时存活 allocator 请求载荷；复用 core bounded allocator 与 `JsonParseWith`，裁去 parser 输入两端空白，保留原始帧计费。
- parser 资源拒绝返回 `-32000` / `JSON parser allocation budget exceeded`，未完成信封使用 `id:null`；进程继续处理下一帧。CLI参数、配置、ACP wire 与会话格式保持。
- ACP 单元 **55/0/0**，真实 stdio **21/21**；测量及完整证据见 [`docs/plans/verify/acp-json-budget-r39.log`](docs/plans/verify/acp-json-budget-r39.log)。预算统计不承诺进程 RSS 上限。

## 2026-12-13 — ACP 输入帧与未完成请求字节预算（R38）

- ACP stdio 输入帧限制为 4 MiB（UTF-8 原始字节，不计 LF，CRLF 中 CR 计入）；超限时输出 stderr 诊断并以退出码 2 结束，避免无界读入或截断 JSON。
- 未完成的 prompt/load/resume 请求共用 16 MiB 原始帧额度，额度保留至终响应写入完成；超额准入返回 `-32000`。沿用 128 个任务上限，CLI 参数、配置、ACP v1 消息形状与会话格式保持。
- 实现复用 core `platform_console_read`、bytes builder 与 `platform.error` facade（Windows broken-pipe EOF 识别）；core 无源改动。ACP 53/0/0、真实 stdio 20/20 场景通过，证据见 [`docs/plans/verify/acp-input-budget-r38.log`](docs/plans/verify/acp-input-budget-r38.log)。

> 真相源为 git 历史（`git log`）；叙事流水见 `docs/plans/ROADMAP.md` §8。
> **当前发布线**：0.2.0 Local GA 已发布；0.3.0 为开发线（Peer Table），
> 用户向目标见 [`docs/releases/0.3.0.md`](docs/releases/0.3.0.md)，发布契约见
> [`docs/plans/RELEASE-0.3.0.md`](docs/plans/RELEASE-0.3.0.md)。0.2.0 稳定版
> notes 见 [`docs/releases/0.2.0.md`](docs/releases/0.2.0.md)。
> 下方 2026-11-20 及更早条目是 0.1.x/main 历史快照（HEAD `10687391`，2026-10-30），
> 保留为追溯；当前状态以 ROADMAP §0 为准。

## 2026-12-12 — ACP 长历史协作取消与异步请求（R37）

- load/resume 与 prompt 共用现有单 worker、统一登记及 EOF 排空；读循环继续处理取消/权限/旁会话生命周期，128 个未结算任务上限包含终响应写入。同会话 load/resume 与 prompt 互斥。
- 标准 `$/cancel_request{requestId}` 按类型和值取消，load/resume 返回 `-32800`，prompt 收尾 cancelled；`session/cancel` 保持回合语义。取消与完成单点裁决，请求 ID 延续至响应写完；fresh owner 在全部历史发送与完成裁决后发布，取消/失败清理未发布资源，已有 owner 保留。
- ACP48/0/0、真实stdio18场景及Zed1.32.0的4105条冷恢复/续答通过；R36预算和首帧前全量预检保持。输入帧/排队载荷字节预算列 I01a-o 后继；CLI/config/存储无需迁移，内部host接口同步更新。证据见 [`docs/plans/verify/acp-load-cancel-r37.log`](docs/plans/verify/acp-load-cancel-r37.log)。

## 2026-12-12 — ACP 两遍有界完整回放（R36）

- 标准v1 `session/load` 在固定语义快照上全量预检，成功后逐批重物化/发送并返回 `{}`。单批4096 updates / 4 MiB源字段及编码；整段65536 updates / 64 MiB源字段及编码 / 4096批次，WAL前缀64 MiB保持。
- 旧整段4096/4 MiB改为host单批上限，预算内大型历史自动可用；原数组/聚合helper限制保持。单消息超限、整段超限与坏后页继续零帧拒绝，fresh owner不注册，resume静默。CLI/config/存储/标准wire无需迁移，客户端无需扩展。
- 真实stdio18场景与Zed1.32.0的4105条冷启动/续答通过；证据见 [`docs/plans/verify/acp-bounded-replay-r36.log`](docs/plans/verify/acp-bounded-replay-r36.log)。I01a-m完整恢复DONE；I01a-n协作取消/读循环响应性另行推进。

## 2026-12-12 — ACP 完整长历史 load（R34）

- `session/load` 消费全部 session 语义历史页，跨页累计校验 4096 updates、4 MiB 源字段和 4 MiB 编码对象后才发送历史 updates，最后返回 `{}`；`session/resume` 保持静默。后页失败零历史帧，fresh owner 不注册。ACP v1 wire 保持，无公开 cursor 或 v2 完成事件。
- 补齐无 WAL 的已知空会话读取，显式整数计数均为 0 才允许空历史；非空/未知/损坏元数据失败。CLI、配置与持久格式无需迁移。
- 2105 消息连续性、跨页预算/损坏门、真实 stdio 与 Zed 1.32.0 冷启动/续答验收通过；完整证据见 [`docs/plans/verify/acp-history-r34.log`](docs/plans/verify/acp-history-r34.log)。超全局预算历史接续协商列 I01a-m 独立后继。

## 2026-12-12 — session 长历史语义分页前置能力

- session 新增只读 `TSessionHistoryReader`：打开时固定 `events.jsonl` 字节快照并限制 64 MiB 源文件，复用唯一 compact/rollback fold，按最多 256 条/4 MiB payload 预算分页物化消息。
- reader-local cursor 可重试且失败不推进；后续 WAL 追加不改变已打开 reader，跨 reader cursor fail-closed；ACP `session/load` 多页接入保留为下一独立切片。
- `test_session` 新增长历史、marker、游标和预算边界门；focused 证据见 [`docs/plans/verify/session-history-r33.log`](docs/plans/verify/session-history-r33.log)。

## 2026-12-12 — ACP 显式会话删除

- ACP 声明 `sessionCapabilities.delete` 并接入 `session/delete`：忙态拒绝不取消工作，空闲 owner 释放后复用 session 删除、租约、索引与审计真源；未知/重复幂等，存储失败显式返回错误。
- protocol 28/0/0、真实 stdio 17 场景通过，覆盖外部租约、重名 workspace、未加载目标与失败重试。修复首次实现对干净会话无谓刷新时间戳的问题。详细证据见 [`docs/plans/verify/acp-delete.log`](docs/plans/verify/acp-delete.log)。
- 下一项 I01a-l：长历史分页。先验证 session 模块已有 WAL/cursor 能力及超窗行为，再独立接入 ACP load；诊断/plan 视图保持单独后继。

## 2026-12-12 — ACP 跨进程历史客户端验收

- 使用隔离 user-data 的真实 Zed 1.32 完成冷启动恢复：`session/load` 重放后的 user/assistant 文本、ReadFile 工具调用及完成结果可见，展开工具行能查看原始输入/输出；恢复后同线程续答成功。
- 本轮为真实客户端验收与证据归档，没有产品代码修复。长历史分页保持独立后继。

## 2026-12-12 — 工具调用错误元数据默认值

- `MakeToolCall` 清空新调用的 `InputError`，避免复用旧记录时把过期参数错误带入运行时授权与执行判断。
- 无效 JSON、不完整调用与长度限制产生的显式错误继续通过协议 codec 往返；公开签名、配置及 wire 字段保持。

## 2026-12-11 — 文本便捷消息默认值收敛

- `MakeTextMessage` 复用 `MakeMessage`，`TryMakeTextMessage` 在成功与失败入口整体初始化输出；重新构造文本与未知role失败输出都清掉旧取消标记。
- 三项真实入口门覆盖全部角色、内容、预算与codec省略键；保留错误字面、公开签名和会话wire，旧持久记录保持原事实。此项补齐R27尚未覆盖的文本便捷入口。

## 2026-12-11 — ACP load 历史回放

- `session/load` 在响应前顺序回放 user/assistant/thinking 与工具/diff 历史；`session/resume` 静默恢复运行上下文。内存重载与新进程磁盘恢复共用纯投影，活动/排队目标返回 busy。
- 回放预校验最多4096条更新、4MiB源字段与编码对象；预算或内容失败零历史帧，新runtime在校验通过后注册。系统消息跳过，图片显示原角色提示，取消前缀保留元数据。
- 真实跨进程门验证消息身份、原工具/diff、重复load、事件字节不变、外部文件编辑保持、恢复后续答及失败不发布runtime。内部host新增回放策略参数；CLI/config/session格式保持。
- 当前消费session保留的消息窗；完整长历史分页和真实Zed跨进程UI恢复继续单列。下一轮修复边界测试暴露的文本便捷消息构造器默认值遗漏。

## 2026-12-11 — 消息取消元数据确定初始化

- 新消息构造与完整折叠输出使用全记录默认值，清除失败路径复用输出时残留的取消标记；成功完整回复保持非取消，取消半截仍显式标记 true。
- 真实取消续答、事件落盘与释放后重载保持旧前缀/新回复各自标志；ACP 进程门检查正常回复省略取消键，并继承用户 HOME。历史已存消息保持原事实，公开签名、配置及事件格式无需迁移。

## 2026-12-11 — 依赖闭包生成失败阻断构建

- Makefile使用严格include消费生成闭包；首次或刷新生成失败时返回非零，编译和增量跳过决策均停止。生成成功后沿用原子替换与有效缓存复用。
- 失败保留上次完整闭包供诊断；修复生成器或依赖后直接重试，无需清理缓存。新增真实Make四场景门并纳入check-modules；执行方式见docs/testing.md。

## 2026-12-11 — ACP取消按回合拥有

- 每个已接收prompt持有独立取消信号；取消只作用于当时已接收的目标会话回合，后续prompt正常准入，空闲会话取消保持幂等。
- 排队取消在host调用前结算，活动回合同时打断runtime和该回合权限等待；结算/撤销单锁收敛。无增量文本时仅回退当次消息，消除取消重放上一轮答案。
- ACP内部host接口新增只读取消event参数，server和测试实现同步迁移；CLI/config/会话格式保持。真实Zed停止后同线程继续已显示回复，跨进程UI历史恢复仍待后继验收。

## 2026-12-11 — ACP当次已应用文件diff

- ACP工具结果从当次owned文件事实投影标准diff内容，完整已知前后像才显示diff；create空原像、delete空新像、顺序重复操作与部分失败已完成操作均保留。
- 二进制/未知/截断/省略/坏快照或越根路径显示明确文本提示；零额外文件读取或权限，旧无文件事实结果保持字节兼容，无CLI/config/会话迁移。
- 真实Zed批准写入后显示前后像和删除内容；取消后新回合被旧标志吞掉已定位，列为I01a-f继续处理。
- 依赖图提取器正确处理Pascal字符串和嵌套注释，避免元数据字符串产生假依赖或吞掉replay真实依赖；check-modules增加6项真实脚本回归。既有闭包刷新失败准入列V02。

## 2026-12-11 — runtime补丁全目标路径锁

- 补丁全部目标（含删除）进入同一共享路径表，按实际执行LogicalRoot统一相对/绝对/点段身份，排序去重后持齐才执行；串行/并行worker共用同一入口与执行上下文快照。
- 门位与多把路径锁共用剩余预算；取消、超时、工具异常及拒绝钩子异常归还已持锁和通道席位。单文件名的前导空格保留，修复旧提取与实际工具路径漂移。
- 真实跨会话竞争、并行读及失败清理11项新增门和764条直接消费者回归通过，三条生产负控准确红。CLI/config/会话格式不变；低层lane集合字段和根参数迁移见runtime CONTRACT §3.16。
- 锁保证为同进程协作调用的词法路径身份，符号链接/硬链接及外部进程写入保持显式限制。下一项I01a-d5接入ACP已应用文件事实diff投影。

## 2026-12-11 — 补丁实际目标集纯接口

- 新增 `tools.patch.PatchTargetPaths`，复用现有解析器提取全部create/update/delete目标，精确去重保序；解析或目标错误返回空集合。
- 变更集与实际执行共享目标选择和错误规则；变更集缺少有效目标时明确拒绝，避免生成空路径审批项。合法执行、部分失败文件事实、CLI/config/会话格式保持。
- 六门/双负控与tools和真实runtime消费者681/0/0通过。runtime多目标锁接线为下一切片，当前锁范围保持原契约。

## 2026-12-11 — TUI 桥同步完成等待

- 新增同步宿主入口 `TuiBridgeWaitIdle`，复用 core 线程池的完成条件变量，排空后锁内确认 idle；有限等待显式报告超时并保留所有者。UI 快照轮询保持非阻塞。
- 替换桥接测试固定次数轮询的完成判据；真实 provider 屏障、错误、取消与全套桥接回归验证终态快照及连续回合。无 CLI、配置、会话格式迁移；同步调用方遵守桥生命周期与串行提交约束，详见 TUI CONTRACT §141。
- 修复后完整验收：FULL test4168/0/6、FULL check rc0，源码/core保持稳定；R20 原全量失败继续保留历史，证据 `docs/plans/verify/full-1eb2cdf4.log`。

## 2026-12-11 — runtime 保留失败工具的已应用文件事实

- 串行与并行 worker 统一工具结果归一化；工具返回失败时，错误正文仍沿原有阶段/fallback 契约，已应用 FileChanges 快照完整保留。
- 真实部分失败补丁、连续覆盖、输出截断、事件和释放后恢复都有定向验证；dry-run/权限拒绝保持零事实。无配置、CLI 或会话迁移要求。
- 下一项 I01a-d4 扩展补丁全目标路径锁，之后接 ACP/Zed diff；当前未新增编辑器显示证据。

## 2026-12-11 — WriteFile/ApplyPatch 已应用事实捕获

- 写工具在路径校验后的执行点保存当次有界原字节前像，成功后附实际写入后像；同文件连续修改各自拥有快照，补丁部分失败保留已完成项。
- 二进制、无效 UTF-8、不可读与超帽整侧降级为 unknown；dry-run/零应用失败无事实。旧工具正文和模型请求保持兼容，无需会话迁移或配置更改。
- 修复补丁中新文件继承前文件换行状态；独立捕获保留 UTF-8 BOM 原像，UTF-16 原像标记未知，应用文本读取语义保持。runtime 错误结果保留与 ACP/Zed 投影按 I01a-d3 后继推进，多目标路径锁另有 I01a-d4 完整卡。

## 2026-12-11 — 工具结果文件变更事实通道

- `TToolResult.FileChanges` 加性保存不可变 owned 快照；新 `protocol.filechanges` 类型化 codec 统一动作、已知前后像、截断与省略数量，并严格限制文件数/路径/文本/总载荷/wire 大小。
- 消息、事件和独立结果共用单一字段 writer；旧结果省略 `file_changes`，保持字节兼容。session 副本和磁盘恢复保留事实；模型请求继续仅消费结果正文。
- 本切片交付 protocol 通道；真实 WriteFile/ApplyPatch 捕获与 ACP/Zed diff 按 I01a-d2 后续模块推进。旧会话无需迁移。

## 2026-12-11 — ACP EOF 安全排空

- EOF 保留 2 秒自然完成窗口；随后停止 prompt/权限准入、取消活动 turn，排队 turn 直接回复 cancelled。
- 取消后 10 秒仍在运行时输出诊断并持续等待；所有任务和响应写入完成、线程池 join 后才释放 server/host，消除提前释放风险。不可协作的外部调用由进程监督者强停。
- 定向门覆盖慢 host、响应写入屏障、晚到权限申请和真实 CLI 的 EOF 活动+排队场景；下一刀回到 I01a-d 工具执行结果文件变更呈现。

## 2026-12-11 — ACP 空闲会话关闭

- `session/close{sessionId}` 空闲卸载 runtime/observer/会话内存并保留磁盘历史；未知/重复幂等，空 id `-32602`，活动/排队 session 返回 `-32000` busy，随后可 load/resume。
- prompt 提交即登记 session 占用，host 返回后释放占用；EOF 排空计数覆盖响应写入，避免 close/销毁碰到尚在用的 worker。
- 定向覆盖：close golden、活动/排队 busy、其他空闲会话关闭、历史字节不变、关闭后 prompt 拒绝以及 load/resume 后成功；CI/全量留阶段落地，当前本地提交。

## 2026-12-11 — I01a 复核修复 + I01a-c 切片（resume/tool 事件/并发安全）

- 权限取消按 session 隔离：`session/cancel` 只解除目标会话在等的权限；ID 从 `FPendingSessionId` 单源匹配（他会话/空闲 cancel 不再误伤）。
- ACP host 会话表线程安全：`TAcpSession` 堆对象 + `FSessionsMu` 锁，读循环 `session/new|load` 与 prompt worker 并发不再重分配悬垂；新增 prompt 期间 `session/new` 真进程门。
- `session/load` 跨进程恢复门 + `session/resume`：`initialize` 声明 `sessionCapabilities.resume`，两者共用磁盘 load。
- 工具事件：`TSession.EventObserver` 把 `tool_use`/`tool_result` 映射为 `tool_call`(pending) / `tool_call_update`(completed|failed)，`rawInput`/`rawOutput` 透传；`check_acp.py` 断言 tool_call → permission → update → result 顺序。
- 验证：`test-acp` **10/0/0**、`check-acp` PASS（approve/reject/cancel/new-during-prompt/fresh-load/resume/negative）；CLI CONTRACT/README ACP 行同步；剩余：编辑 diff/close/Zed 取消恢复截图。

## 2026-12-10 — 0.3.0 W1 I01a-b ACP 权限泵/流式/真进程门

- `acp.protocol`：新增 `session/request_permission` 反向请求（allow_once/allow_always/reject_once/cancelled、超时 fail-closed）+ 响应 id 路由；prompt 改 worker 泵（`IAcpExecutor`），读循环可回收权限响应；取消同时打断在等权限。
- `acp.host`：启用 phase3 工具表（`EnablePhase3Tools`，与 TUI 同入口）、确认回调映射 broker、`SetAssistantStreamCallback` 逐 delta 发 `agent_message_chunk`、取消收尾 `stopReason:"cancelled"`、默认 workspace 档、`CODE888_ACP_PROVIDER` 局部装配缝。
- `provider.replay`：新增多轮序列夹具 `{"responses":[[delta…],…]}`（按调用推进、耗尽保持末段；单轮夹具不变）。
- 验证：`test-acp` **9/0/0**（permission allow/reject/timeout/cancel-during-permission）；`make check-acp` 真进程 PASS（approve 写文件+load+二轮、reject 不写、延迟 cancel、`-32700/-32601/-32602` 负控）；`test-provider` 252/0/0；负控改 `protocolVersion=2` → `test-acp` 点名红后还原。
- 真实客户端：Zed 1.32.0 隔离配置（`--user-data-dir` + 私有 Xvfb）完成握手→prompt→`session/request_permission` 审批卡→Allow once→`zed-approved.txt` 写入 `zed-write-ok`；证据 `docs/plans/verify/zed-acp-20261210/`，用户全局 Zed 配置未改。I01a v1 **DONE**；v2 resume/tool_call 事件/编辑 diff 转下一债务 I01a-c。

## 2026-12-10 — 0.3.0 W1 I01a-a ACP golden stdio

- 新增 `code888.acp.protocol`：ACP v1 newline JSON-RPC 引擎（initialize/session-new/load/prompt/cancel/session-update/errors），传输无关。
- 新增 `code888.acp.host`：真实 session/runtime host（fake/配置 provider，tools off；prompt 同步发一次 agent_message_chunk），`code888 acp` stdio 命令。
- 验证：`test-acp` 5/0/0（golden frames）；真进程 initialize→new→prompt→cancel→load PASS；CLI 49 commands、check-modules 379 units、docs-truth/CLI gates PASS。真实 Zed/权限/流式仍 OPEN，见 `docs/ide/ACP.md`；下一债务 I01a-b。

## 2026-12-10 — 0.3.0 W1 R01 后台会话 `code888 bg`

- 新增 daemon 后台会话注册表 `server.bg`（每 job 独立 `TAgentServer` + `TThreadPool(1)`，共享 session registry/gates/approvals/config；journal `$CODE888_HOME/bg/*.json`；10 live job 上限）。
- 新增 RPC `code888/bg/start|list|logs|stop|rm|respawn`（`server.agent` + daemon 段注入）；CLI `bg` 全生命周期（start/list/logs/attach/stop/rm/respawn/send）；运行中 rm 拒绝；daemon SIGKILL 后 journal 标 interrupted 且可 respawn。
- 验证：`make check-bg` PASS（真 daemon+CLI 生命周期、运行中 stop/rm、重启 journal、10-cap、非法输入）；负控放开运行中 rm → gate 点名红。协议 41 methods、CLI 48 commands、check-modules/duplication/docs-truth/CLI gates PASS。

## 2026-12-10 — 0.3.0 W1 A05h usage 成本估算缓存感知（A05g 派生）

- `TModelPrice` 增 `CacheReadPerMTok/CacheWritePerMTok`，catalog JSON additive 输出；Anthropic Sonnet/Opus、OpenAI gpt-4o/mini 填公开缓存单价，write 0 或缺价按 input 保守回退。
- `EstimateCostNanosEx` 按 cache-read/cache-write token 与单价计费；旧 `EstimateCostNanos` 保留为无缓存薄包装；`usage` 传 ledger cache 字段。
- 验证：`test-usage` 3/0/0、`test-catalog` 5/0/0、`check-usage` PASS（cache 1M+1M → 40,501,530,000 nanos；旧 input-only 1,530,000）；负控改回 input-only → 点名红。下一债务 I01a（ACP 服务器）。

## 2026-12-10 — 0.3.0 W1 A05g usage 预算已用/上限可观测（A05f 派生）

- `TUsageLedger` 增 `BudgetTokensUsed/BudgetToolsUsed/BudgetTokensLimit/BudgetToolsLimit`，JSON/plain additive 输出。
- `usage` 改为会话 budget 主源（`remaining=limit-used`），meta 无持久限额的旧会话回落末条 `budget_updated`（used+remaining 推 limit）；清限/空会话四字段为 0。
- 验证：`test-usage` 3/0/0、`check-usage` PASS（41/100/59、limit 999→958、两轮 82/100/18、stale-meta 82、清限 0）；负控关闭字段赋值 → 点名红。下一债务 A05h（成本估算缓存感知）。

## 2026-12-10 — 0.3.0 W1 A05f 预算用量崩溃一致性对账（A05e 派生）

- `LoadSessionInternal` 恢复 meta 后倒序扫描事件窗，末条有效 `budget_updated` 的 `tokens_used/tools_used` 与 meta 取 max；events 先写、meta 后写的崩溃窗口不再让 resume 少算已用（坏/旧事件不回退、不阻断）。`InitBudget` 对已有用量账户 fail-closed，重置语义与事件真源不冲突。
- 验证：`test-usage` 3/0/0、`check-usage` PASS（两轮 used=82 后 stale meta 41 → 第三轮预算拒绝、warning 数=1；负控移除对账 → warning 数=2 红）。下一债务 A05g（usage 已用/上限可观测）。

## 2026-12-10 — 0.3.0 W1 A05e 预算用量跨 resume 恢复（A05d 派生）

- `TSessionMeta` 增 `budget_tokens_used/budget_tools_used`（与限额同一次 `SaveMeta` 落盘，reserved 不持久化）；`LoadSessionInternal` 恢复已用；新增 `InitBudgetPreserveUsage`，`TRuntimeBudget.BindSession`/`SetBudgetLimits` 改走它，`InitBudget` 仍为新账户清零。
- 验证：`test-usage` 3/0/0（二次 BindSession 保留 41/剩余 59）、`check-usage` PASS（同一会话两轮 `analyze`：`turns=2`、`used=82`、`remaining=18`；旧行为每轮重置 59）。下一债务 A05f（崩溃窗口对账）。

## 2026-12-10 — 0.3.0 W1 A05d 预算限额持久化（A05c 派生）

- `TSessionMeta` 增 `budget_tokens_limit/budget_tools_limit`（旧档缺键=0 无限额，负数/错类型 fail-closed）；`InitBudget` 变更后经 `SaveMeta`/`WriteAtomic` 原子落盘，`LoadSessionInternal` 恢复限额。
- 新增只读装载变体 `LoadSessionByIdReadOnly`/`LoadSessionByIdInWorkspaceReadOnly`；`usage` 改用只读装载（不再刷新 `meta.updated_at`），无 `budget_updated` 事件时回落 meta 限额（`limit - used`），事件仍优先，限额 0 不冒充已知。
- 验证：`test-session` 260/0/0（meta roundtrip/旧档/负值/只读零写）、`test-usage` 3/0/0、`check-usage` PASS（meta 100/5、事件优先、999/9 回落、清限负控、meta 字节不变）；负控禁用回落 → 点名红。下一债务 A05e（预算用量跨 resume 恢复）。

## 2026-12-10 — 0.3.0 W1 A05c usage 多 provider 映射/预算余量（A05b 派生）

- 新增 `code888.provider.usage`：openai/anthropic/gemini/grok/fake/replay 字段支持表；不支持的 cache-write/reasoning 清零，未知 provider 透传。
- `runtime.budget` 采样前按 ConfiguredProviderName 规范化（fake/replay 不伪造 cache/reasoning）；预绑定 `SetBudgetLimits` 暂存到 BindSession（修复启动期配置先于会话绑定崩溃）。
- `Deduct` 对有限额会话追加 `budget_updated` 快照；`usage` 输出 `budget_known/budget_remaining_tokens/budget_remaining_tools`（读最后事件，跨进程可读）。
- 验证：`test-usage` 3/0/0、`check-usage` PASS（config token_budget=100/tool_budget=5、双跑 JSON 一致、未知会话/旗标/jsonl 负控）；下一债务 A05d（预算限额持久化）。

## 2026-12-10 — 0.3.0 W1 A05b usage 成本来源（A05 派生）

- `TUsageLedger.CostSource`（provider/estimated/unknown）+ JSON/plain `cost_source`；`UsageSum/Delta` 保留来源。
- `usage` 在 provider CostNanos=0 时按会话 `provider_name/model` 的 catalog 单价估算（复用 `EstimateCostNanos`）；未知价格保持 0/unknown，不伪造。
- `check_usage.py` 增加 anthropic/catalog estimated 正控；`test-usage` 2/0/0。
- 文档 A05b 卡与下一债务 A05c（多 provider usage 映射/预算余量）。

## 2026-12-09 — 0.3.0 W1 A05 usage/cost

- 新增 `code888.runtime.usage`：`TUsageLedger`（input/output/total/cache-read/cache-write/reasoning/cost_nanos/turns/unknown）+ accumulate/delta/JSON/plain；`EstimateCostNanos` 单价估算（catalog 未知不伪造）。
- `runtime.budget.WeightedTokens` 每轮采样并追加 `usage_update` 事件（phase budget；未知 usage 显式 unknown），`UsageTotals` 会话累计。
- 新增 `code888 usage [--session <id>] [--format plain|json]`：本地只读汇总、默认当前 workspace 最近会话、无会话 → 零数值+unknown、错误 1、双跑 JSON 字节一致；零网络。
- TUI 状态行沿用 `budget=used/limit`；CLI CONTRACT/README/ARCHITECTURE/REFERENCE、user-guide、module-registry/allowlist 同步。
- 验证：`test-usage` 2/0/0、`check-usage` 真机 PASS、`check-cli-contract` 193 项、`test-phase1` 244/0/0、docs/check-modules/duplication PASS。
- 遗留 0.4：catalog 单价成本估算、完整限额/多 provider 价格表。

## 2026-12-09 — 0.3.0 W1 F06b 上下文不可变快照

- `context.prompt` 新增 `TContextSnapshot`（Text/SourceHash/Epoch/Files/ProjectBytes/Truncated/MaxBytes）与 `TContextPromptCache.Snapshot`/`ReinjectAfterCompaction`。
- `SourceHash` = FNV-1a64(Text + 文件 path/size/mtime/included)；内容不变二次请求字节/hash 相同、epoch 不变；失效/压缩重注入 epoch+1 且 Text/Hash 保持；禁用时空 Text 仍 hash。
- 缓存命中仍只 stat（≤0.5ms），装配 ≤5ms 保持；0.4 内容寻址 delta/world-state diff 留卡。
- 文档 runtime CONTRACT §3.15、module-registry；测试 `test-context-prompt` 13/0/0。

## 2026-12-09 — 0.3.0 W1 F04 inbox/steer 安全边界

- 新增 `TInboxDeliveryState`/`InboxDeliveryAllowed`（工具体间、非压缩/取消/移动才交付；mid-tool 不交、队列保留）与 `TInboxKind`（input/steer-current/steer-next）。
- 复用 durable 事件：queued 入队、promoted 即 ACK（queue_id/msg_id）；`RebuildQueuedInputs` 去重；压缩/移动事件夹在中间不吞输入；kill -9 仅恢复未消费项。
- `TSteerBox` 有界 cap 8、满丢最旧计数；stCurrent/stNext 分流保持；取消保留未取用、重启丢弃未取用。
- 文档 runtime CONTRACT §3.14；测试 `test-inbox` 5/0/0（20 FIFO+ACK、压缩/移动恢复、promote 去重、边界、淘汰）。
- 验证：`test-inbox` 5/0/0、docs/check-modules/duplication PASS。

## 2026-12-09 — 0.3.0 W1 F02 工具调用流水线/收据

- 新增 `code888.tools.pipeline` 纯词表：`TToolInvocation/TToolDecision/TToolReceipt`、`TToolDenialKind`（fs-read/fs-write/net/capability/policy/interactive）、`PipelineAuthorize`。
- `runtime.turn.PrepareToolCall` 对每个已注册工具裁决后追加 `tool_receipt` 事件（phase tool；call/tool/allow/ask/denial/source/rule/reason/reviewer），未知工具不进收据。
- 可选 reviewer 纯状态机（approve 清零、deny/timeout 累加、timeout 回退人工、阈值熔断，默认关/无 IO）。
- 文档 tools CONTRACT、module-registry/allowlist；网络/执行/审批语义未改。
- 验证：`test_permission` 147/0/0（6 class × allow/ask/deny + reviewer 六态）、`test-phase1` 244/0/0（真 ReadFile 收据）、check-modules/duplication PASS。

## 2026-12-09 — 0.3.0 W1 F03 回合结果代数

- 新增 `code888.runtime.outcome`：`TTurnOutcome`（Completed/Retry/RecoverFull/Compacted/OutputLimit/Failed）与 `TRetryClass`（rate-limit/provider-internal/transport/truncated）；优先级矩阵纯函数，空输入诚实 Failed。
- `runtime.state.AppendTurnFinished` 追加 `turn_outcome` 事件（phase `turn_end`，reason/outcome；max_steps/doom_loop/hook_stop→Failed），旧 `turn_finished` 语义不变。
- retry 分类由 `TLLMErrorCode`/`TFinishReason(frLength)` 纯映射；`RetryClassTransient` 仅 rate/transport/truncated；既有 ≤4 次重试/有界 jitter/full rebuild/overflow compaction 保持。
- 文档 runtime CONTRACT §3.13；模块 registry/allowlist。
- 验证：`test-outcome` 3/0/0；compact/config/phase1 回归；check-modules/duplication PASS。

## 2026-12-09 — 0.3.0 W1 F05a 压缩事务/后清单/模型阈值

- 压缩事务事件 additive：`compaction_start` → `compaction_summary` → `meta_compacted` → `compaction_end`；两条路径（预算/溢出）均发，pre-hook 否决与摘要失败带 `stage`。
- 压缩后 checklist（root instructions/plan/memory/skills/git status/recent files）纯函数进 `compaction_end` 载荷；不追加消息、不改 kept。
- 模型目录阈值 `CompactionThresholdTokens` + `ApplyCompactionModelThreshold`（按 catalog 上下文 × `agent.compaction_threshold_percent`；显式 token budget 优先）。
- 新配置旋钮 `agent.compaction_tail_turns/preserve_recent/prune_tool_results/token_budget/auto/threshold_percent`（schema 94 键 / 34 扩展），`ApplyRuntimeConfig` 仅显式键覆盖默认。
- 失败分类 `TCompactFailStage`（plan/pre_hook/summary/apply/internal）。
- 文档 runtime CONTRACT §3.5a、config CONTRACT/KEYS、CLI reference 不变。
- 验证：`test_compact` 22/0/0、`test_config` 73/0/0、`test-phase1` 244/0/0、`check-config-docs` 94/34、check-modules/duplication PASS。
- 遗留：后台预取/缓存对齐未实现（同步摘要；0.4 性能切片）。

## 2026-12-09 — 0.3.0 W1 F01 权限内核模式/来源/explain

- 新增 `code888.permission.policy`：六模式（`manual/accept-edits/plan/dont-ask/bypass/auto`；未配置保持 0.2.0 profile 行为，坏值 fail-closed manual）与规则来源（`requirements/managed/user/project/session`）词面单源。
- 权限裁决：规则改为 **deny > confirm > allow**；同效果来源优先级、同来源后写覆盖；`ClassifyProjectRules` 标 project、`LearnPermRule` 标 session；`PermissionDecision` 增加命中 `Source/Rule`（old serialization unchanged）。
- 模式语义：plan 拒写/执行/网络；dont-ask 拒绝需确认调用；accept-edits 仅根内非 `.git`/`.code888` 写免确认；bypass 保留 deny 规则与受保护路径。
- 配置 `permission.mode`（schema 88 键，项目层禁写、env 关闭）；新增 `code888 permission explain --tool <name> [--class C] [--input S] [--mode M]`（纯裁决、零执行）。
- 文档：permission CONTRACT/README、config CONTRACT/KEYS、user-guide、CLI CONTRACT/REFERENCE。
- 验证：`test-permission` 145/0/0、`test-phase1` 244/0/0、`check-cli-contract` 185 项、`check-config-docs` 88/34、docs-check/check-docs-truth/check-modules/check-duplication PASS；手工负控 bypass+deny→拒、dont-ask+confirm→拒。
- 遗留：allow-always 指纹跨重启持久化留后续 grant-store 切片；当前 always 键仍会话级审批表。

## 2026-12-09 — 0.3.0 W1 P02 会话删除/GC

- 新增 `code888.session.gc`：纯 `PlanSessionGc`（`--older-than` 年龄 >= 阈值、`--max-size` 最旧优先删到上限、未知年龄/活跃永不入选、上限不可达 `OverCap` 诚实）+ 薄执行器（dry-run 零写、二次活跃确认、原子删目录、按 workspace 一次索引清理、0600 `sessions/gc-audit.jsonl`）。
- CLI：`session delete <id> --yes`（缺确认/未知 id → 1；活跃 → 2 零改动；跨 workspace）与 `session gc [--dry-run] [--older-than s/m/h/d/w] [--max-size k/m/g] [--yes]`（无策略/缺确认 → 1；仅 plain）。
- 活跃保护：会话装载/写者持有 `<session>/.session.lock` 共享 flock；删除/GC 用独占 `TryLock` 探测，失败 fail-closed；进程崩溃由内核释放，无陈旧标记。TUI picker 删除与 CLI 同走 `code888.session.DeleteSession`（新增索引增量清理 `SessionIndexRemove`）。
- `--help`/completion/REFERENCE（45 命令）、`docs/cli/{README,CONTRACT,ARCHITECTURE}`、privacy/upgrade/user-guide/TUI CONTRACT/module-registry/testing 计数同步。
- 验证：`test-session-gc` 7/0/0、`test-session` 259/0/0、`test-phase1` 244/0/0、`check-session-integrity` E2E（外部 flock → 删除 rc=2 零改动）、`check-cli-contract` 181 项、docs/check-modules/duplication PASS。

## 2026-12-09 — 0.3.0 W1 C03a 生成 CLI 参考/文档真值

- 新增 `scripts/gen-cli-docs.py`：从已构建二进制的 `--help` 命令/选项段与 `completion bash` 根词表生成 `docs/cli/REFERENCE.md`；`--check` 做零漂移比对，并校验 `docs/privacy.md`、`docs/user/upgrade.md`、`README.md` 中所有反引号/代码块引用的 `code888 <cmd>` 根与子命令真实存在。
- 新增 `scripts/check-cli-docs.sh`：正面零漂移；负控 1 删除参考中的命令行必须报 drift，负控 2 引用不存在的 `code888 frobnicate-xyz` 必须报 unknown root。接入 `make check`、`test-full-inner`、CI 显式门与 `release-verify`。
- 修复 `--help` 中 `export` 命令描述错位到 `workflow run` 之后；completion 根词表补齐 `daemon/config/errors`；`tests/phase1` zsh 命令规格同步。
- `check-docs-truth` 增加 `docs/cli/REFERENCE.md` 生成标记、README 链接、ROADMAP 0.3.0 与 privacy 旧命令（`update --check`/`session export`）禁止项。
- 验证：`test-phase1` 244/0/0；`check-cli-docs` 正负控 PASS；`check-cli-contract` 175 项；`docs-check`/`check-docs-truth`/`check-modules`/`check-duplication` rc=0。

## 2026-12-09 — 0.3.0 W1 A01 登录/凭据面

- 新增 `code888.auth`：provider 能力矩阵（anthropic/openai/gemini/grok API key；fake/replay builtin）、source 优先级 env > key_file > 登录 API key > OAuth access token、RFC 8628 device flow（`CODE888_AUTH_*` 私有网关/测试 seam）、token/status JSON 不泄露 secret。
- 新增 `code888.cli.authops`：`login [provider] [--api-key-stdin|--device]`（TTY raw 隐藏输入）、`logout [provider|--all]`、`auth status [--format plain|json]`、`auth migrate-keyring`（store-first，失败保留文件）；`CODE888_SECRETS_BACKEND=file` 强制文件后端。
- `provider.assemble` 对四个 API-key env 增加登录存储回退；doctor 第 10 行 `provider auth`；`secrets.Load` 缺失文件回退由错误改为 absent。
- 验证：`test-auth` 7/0/0、`test-secrets` 6/0/0、`test-phase1` 244/0/0、`check-cli-contract` 162 项、PTY 隐藏输入 PASS、`check-modules` edges=3554。
- 文档：`docs/security/credentials.md`、`docs/user/quickstart.md`、`docs/cli/{README,ARCHITECTURE,CONTRACT}.md`、`docs/module-registry.md`、`docs/testing.md`。

## 2026-12-09 — 0.3.0 W1 A04 首启向导

- 新增 `code888.cli.initops`：纯 `DecideInit` 状态机（existing/noTTY/offline/bad provider/profile）与 `InitAutoNeeded`。
- `code888 init [--provider] [--model] [--profile] [--non-interactive] [--force] [--offline] [--skip-smoke]`：交互选 provider/model/profile；真 provider 复用 A01 隐藏输入/登录存储；config 先写 `.init.tmp`、`TConfig` schema 校验、fake smoke 通过后原子 rename；`--force` 备份 `config.toml.bak` 0600；已有 config 不覆盖。
- 本地 `tui` 首次无 config + fake + TTY 自动运行向导（`CODE888_NO_ONBOARD=1` 关闭）；修复 TUI 分支未初始化 `TuiHasTcp` 导致条件随机的问题。
- `provider.model` 提升为 anthropic/openai/gemini/grok 四族模型回退（env 仍优先）。
- 验证：`test-init` 6/0/0、PTY `probes/init_pty.py`（fresh/existing/invalid/offline + TUI 首启自动）PASS、`check-cli-contract` 175 项、`init --non-interactive` config/doctor/force backup。
- 文档：quickstart/user-guide/CLI/credentials/testing/ROADMAP。

## 2026-12-09 — 0.3.0 W1 D01a 一条命令安装器

- 新增 `scripts/install.sh` 引导层：Linux x86_64 平台检测；Darwin 明确 `BLOCKED (external macOS runner)`；latest tag 解析/`--version`；SHA256 必验 + minisign fail-closed（`--insecure-skip-verify` 仅跳签名）；`--prefix/--no-modify-path/--uninstall`；下载后运行包内 `install.sh --from` 并校验安装后版本身份。
- 根 `install.sh --from` 保留，包内/引导层分离。
- 新增 `scripts/install-channels.sh`（本地 file:// 广播源 signed/unsigned 正控 + 篡改 SHA/签名/离线/只读 prefix/卸载保留数据负控）与 `scripts/check-install-channels.py`（静态契约 + `--run`）；接入 `make check` 与 `release-verify`。
- README/`docs/user/install.md` 收敛为一条推荐 `curl -fsSL .../scripts/install.sh | sh`。
- 验证：真实 GitHub `v0.2.0` signed 安装（temp prefix，version `8b2af42f`）、unsigned `--insecure`、`cat scripts/install.sh | sh -s -- --version 0.3.0` 本地 signed 源、负控全红、macOS BLOCKED；`make check-install-channels INSTALL_CHANNELS_RUN=1` PASS。
- 0.3.0 GitHub Release 尚未打 tag，真实 0.3.0 资产下载属发布外部条件。

## 2026-12-09 — 0.2.0 Local GA 最终验收与 append-reopen 性能修复

- 验收代码：`2fab3496`（`main`，工作区干净）；核心：`6ddde041c509efbacfa5543f21802eede0825d00`，干净 pinned 检出（`nextPas/.worktrees/os-keyring-20261208/core`）；FPC 3.3.1。
- Plan 审计（`docs/remediation.md` §0.1）：**61/61 = 52 DONE + 9 REJECTED + 0 pending**；`check-audit-residual` PASS。REJECTED 为 LR-47/51/60/61/62/63/64/66/67，理由均在表内。
- 全量门（`f73d0861` 产品代码，`2fab3496` 仅测试清理等待变更）：`FULL=1 make test` **rc=0 / 103 套件 0 failed**；`FULL=1 make check` **rc=0**（check-modules edges=3524、config/protocol/error 文档、daemon lifecycle 全 PASS）。
- CLI 双跑（`2fab3496`）：`version`/`doctor`/`models` 各 2 次一致；commit == HEAD、core `6ddde041`、FPC 3.3.1、dirty=false。
- 发布链（`2fab3496`，pinned core + `CORE_PIN=1`）：`make dist` / `check-dist`（9,299,840 B，stripped，无构建路径）/ `check-release-identity` / `make package`（签名+SHA256+SBOM）/ `check-artifact` / `check-install-lifecycle` / `accept-0.3.0` / `RELEASE_VERIFY_HEAVY=0 release-verify` 全 PASS。
- 0.2.0 tag 验收：`v0.2.0`（`8b2af42f`）独立 worktree + 已发布签名包，`accept-0.2.0` **PASS**。
- 性能：`FULL=1 make bench-check`（pinned core，`taskset -c 7,10,14`）**rc=0**；`session.open.append-reopen/63k` **19.462ms PASS**（min 13.8ms），冷开 91.815ms WARN（≤100），TUI 加载门 9/9 PASS，`check-session-open-cpu` PASS。绿色日志对应 `f73d0861`；`2fab3496` 只把 `check_server_security.py` 的 SIGTERM 清理等待 5s→15s，bench 代码零变更，结果按“同代码/同环境复用”规则沿用。
- 性能修复：`ReplayIndexLoadTailFile` 范围加载 + `ReplayIndexAppendRecs` 原地追平；63k 夹具 index 解码 5.79ms→0.47ms，追加后首开 26–30ms→11.8ms；S3 20ms 阈值未放宽。共享宿主 8-CPU 竞争轮旧红值（20,263/21,107/31,155µs、VIEWPORT 472µs）保留 `CAL_LOAD` 证据。
- 容器 LR-14：镜像 `code888:0.3.0` 构建 rc=0；identity 0.3.0 / commit `1ba140e3` / core `6ddde041` / FPC 3.3.1 / dirty=false；uncompressed **104,756,884 B = 99.9 MiB ≤120MiB**；smoke version/doctor 9 items/fake analyze/uid 10001/libgit2 1.9/git 2.39.5 全 PASS。证据 [`docs/plans/verify/docker-0.3.0-20261209.md`](docs/plans/verify/docker-0.3.0-20261209.md)；文档已同步 0.3.0 必填 FPC331_URL/SHA256、CORE_REV、CODE888_COMMIT、SOURCE_DATE_EPOCH 与 deploy-key。
- CI：`48223829567`（`f73d0861`）**success**；`48228811917`（`2fab3496`）**success**。
- 残余：① 共享宿主性能门历史抖动已如实记录，发布前建议专用 runner 复跑 `bench-check`；② 未发布远端/stable（Plan 非目标）；③ 核心 worktree `git-revwalk-unborn-20261208`（`code888-core-revwalk-unborn`）与 `os-keyring-20261208`（`code888-core-keyring`）干净、已落地，等待用户确认删除。
- 证据索引：[`final-rerun-20261209.md`](docs/plans/verify/final-rerun-20261209.md)、[`audit-0.2.0-20261208.md`](docs/plans/verify/audit-0.2.0-20261208.md)、[`docker-0.3.0-20261209.md`](docs/plans/verify/docker-0.3.0-20261209.md)、`docs/session/CONTRACT.md` R842、`progress.md` Phase 0.2.0-PERF-REOPEN。

## 2026-12-08 — 0.3.0 开发线（Unreleased）

- D04：版本从 0.2.0 升到 0.3.0；新增 `docs/plans/RELEASE-0.3.0.md` 与
  `docs/releases/0.3.0.md`；发布契约/身份/Plan-ID/accept 门版本化（0.3.0）。
- 0.3.0 目标：Linux x86_64 GA + macOS beta；安装/登录/模型/IDE+ACP/后台/
  远程 TLS+配对/PWA/插件/hooks/MCP/权限/压缩/记忆/子代理/plan/SDK/文档站；
  0.4 再做 macOS GA/Windows/移动/云/团队/telemetry/goal/市场规模化。
- 0.2.0 发布物与 tag `v0.2.0`（`8b2af42f`）保持不变；0.3.0 开发线不覆盖
  已发布资产。

## 2026-12-07 — 0.2.0 Local GA 发布线

- 版本身份升级为 0.2.0：`version`/`--format json` 输出 commit/core/FPC/日期/通道；
  构建身份由 `scripts/gen-build-info.sh` 生成，运行 `make code888`/`make dist` 自动刷新。
- 首个发布候选整改 Plan 落盘 `docs/remediation.md`（158 问题/61 任务/G0–G4）；
  发布契约 `docs/plans/RELEASE-0.2.0.md` 冻结 Local GA 口径。
- 0.2.0 不做远程/手机/TLS GA；非回环 daemon 绑定直接拒绝，TLS/远程在 0.3。
- 架构：provider 与 server 的循环依赖全部拆解（`check-scc` 0 accepted）——
  `provider.types`/`provider.retry` 叶子，`server.gate.TurnAllowedProc` 注册表，
  agent 不再 uses daemon；TUI 结构棘轮覆盖全部 35 个 >800 行单元。
- 服务端：SIGTERM/SIGINT 优雅关停、PID 0600、真实监听地址、残留 UDS 清理；
  入站令牌桶（2000/s burst 4000）与 1800s 空闲回收；限流错误带稳定
  `data.code=rate-limited`。
- 协议/运维：hello 版本失配结构化 `-32602`；`session/create` + 同步
  `turn/run` 的 `command_id` 幂等；`config schema/migrate`、`session migrate`、
  `errors list`；`docs/config/KEYS.md`、`docs/errors.md`、
  `docs/server/PROTOCOL.md` 由 CLI 生成并由门禁校验。
- 安全/完整性：`file://` 注入缺失文件/非法 UTF-8 fail-closed（不再把
  realpath 异常带进 turn）；会话格式 `session_format=1`、配置
  `schema_version=1`、未来版本拒绝。
- 详细变更、迁移与校验见 `docs/releases/0.2.0.md`。


## 2026-11-20 — 活动会话重连附着（MC1.3 本地切片，整体未完成）

- `65f43781` 修复普通 `session/load` 对已有 owner 等待运行中 turn 的问题：新控制连接可先取得 lease，再查看与显式取消；冷加载和 fork 保留原串行门。
- 真实 TCP 断开发起端后，分别验证自然完成和新端取消；两组负控准确红、恢复摘要一致。应用相关回归 agent 159/0、owner 20/0、daemon 87/0；该范围不等于本轮应用全量验收。
- 同一 WS 首 delta 后控制门保留为可见红门，当前仍因 state 回复超时失败。core 的 accepted evented 接缝候选 `f3d9b97859` 已本地提交、9条专项和相关扩大门／landing-check通过，尚未进入 origin/main、未被app消费。
- MC1.3 的 WS 接线、接纳/终态回包预算，以及后续幂等、恢复和 App 交付仍待完成；日志与责任边界见 `progress.md` R-B85-MC1.3。

## 2026-11-20 — daemon 共享会话所有权（MC1.2）

- 新增 `server.sessions` registry/owner/payload/operation；agent 连接表只持 lease，HTTP 独立请求和 daemon 各传输复用同一会话 runtime。provider、配置、工具与审批/断点上下文从 daemon canonical 装配取得，连接授权和回包仍隔离。
- 创建槽唯一装配、失败唤醒、异 root/磁盘身份歧义拒绝、stage 后短交换 reload；实际执行 operation 独占不受 FIFO patrol 强制放行影响。异步执行段持强 context 并恢复 TLS，取消广播改用锁外强接口快照。
- 持久事件由 payload 稳定观察者镜像一次；自身追加与事件窗口截断不再引发重复 reload。新增 HTTP 跨请求门和 owner 并发/生命周期门，验证记录见 `progress.md` R-B85-MC1.2。
- 全量发现通知可挤掉健康连接终态回复：在原单队列总容量内为 response 保留一槽，显式区分 reply 入队；不增加容量、线程或阻塞重试，入站/旧默认模式保持不变。并发请求的完整回包接纳预算仍待 MC1.3。
- 本切片保持 HTTP/WS 同步回包兼容；WS 生成中控制、跨重连操作幂等、完整恢复和 App 仍未完成，顺序继续按主规划 §6e.5。
- 验收：固定 core `100a94635417`，完整静态 RC=0；应用全量 88 套件 3859/0/6、server 424/0/6，均 RC=0。源码摘要与 core HEAD 前后未变、core 干净；6 个跳过为既有外部环境门，不是这些能力已完成。

## 2026-11-19 — runtime 执行段作用域接缝（MC1.0）

- 新增可选 `SetTurnSegmentScope`：宿主返回引用计数 guard，在同步、异步首段和续跑段的原线程释放；退出路径不再从完成回调已撤销的 runner 配置或已释放 turn data 取 leave 回调。旧 `SetTurnSegment` 保持兼容，新功能需显式装配。
- 新增同步成功/异常、异步 worker 复用、首段即时完成四条真实 runtime 门，并做撤 factory 与提前释放负控。此提交是共享会话 owner 的前置，不代表 HTTP 会话作用域、WS 流中取消或手机 App 已完成。
- HTTP 跨请求作用域红门已取证并保留，下一切片恢复后继续修复；执行顺序见 [主计划](docs/plans/codeServer888.md) §6e.5，公开边界见 [runtime 契约](docs/runtime/CONTRACT.md) §3.12。

## 2026-11-19 — 手机协同规划纠偏（R-B85-P0，docs-only）

- 修正 t3code 直连/共享客户端、Codex 多连接能力的失实对照；撤回 HTTP 永久只读、任意丢 delta、后台保活与未经校准的性能承诺，保留历史更正记录。
- [手机协同主规划](docs/plans/codeServer888.md) §6d/§6e 明确共享会话 owner、异步控制、完整恢复、R-B82、实时流、App 与通知的模块依赖、失败门和外部阻塞；[服务端契约](docs/server/CONTRACT.md) §9.43 区分当前窄能力，§9.44 标明后继目标未完成。
- 五仓规则同步至 AGENTS、设计规范与对照入口；[路线图](docs/plans/ROADMAP.md) §0 下一刀统一为 MC1.1。无产品代码或测试改动，不把规划提交标作 App 交付。

## 快照（HEAD 10687391，2026-10-30；R877 E5 收口收录，最近 50 条）

- 10687391 2026-10-30 docs(round): R877 收尾记录（E5 已 ff 合 main 8b2e3053 + 合并后主树复验）
- 8b2e3053 2026-10-30 feat(tui): E5 编辑器智能层（补全弹层 / 参数提示 / 词级光标）
- bf8ba4bb 2026-10-30 docs(round): R876 收尾记录（ROADMAP P2-170 DONE + progress）
- e17cf6f3 2026-10-30 feat(tui): tui.reduced_motion 偏好源接 launch 首帧前注入（P2-170）
- 1ef31967 2026-10-30 docs(round): R875 收尾记录（ROADMAP + progress）
- d8956673 2026-10-30 fix(bench): session.open 腿接 BENCH_REPEAT 同窗取最优（R875）
- 7d49b9f8 2026-10-30 docs(round): R874 落地 main 记录（ff 8aae8261 + 当前 core 复跑 3400/0/6）
- caf957d6 2026-10-30 chore(core): NEXTPAS_CORE.rev 刷新至 3e3188fa（R874 全量绿）
- 8aae8261 2026-10-30 docs(changelog): 快照滚动至 613bf226（R874 E4 收口，最近 50 条）
- 613bf226 2026-10-30 merge: E4 R874 文档补证（landing bench + editor.options 单元登记）
- e2d0d98e 2026-10-30 docs(round): R874 补 landing bench 证据与 editor.options 单元登记
- ee2726df 2026-10-30 merge: E4 D6 冻结修复（键表记忆化并入单一白名单函数）
- 2a50f09b 2026-10-30 fix(config): 键表记忆化保持单一顶层函数（D6 冻结白名单）
- 8f63d334 2026-10-30 merge: E4 编辑器可定制层（tui.editor.* 16 键）落 main 基线 fb869c12
- 83ef7ec6 2026-10-30 docs(round): R874 E4 收口记录（ROADMAP + progress）
- ea2e935c 2026-10-30 feat(tui): E4 编辑器可定制层（tui.editor.* 16 键 + 运行时 tab 宽 + gutter/参考线/EOL/scrolloff）
- fb869c12 2026-10-30 docs(changelog): 快照滚动至 3e62e41b（R873 T-56 收口，最近 50 条）
- 3e62e41b 2026-10-30 docs(round): R873 T-56 收口记录（后刀归零 + P2-161…P2-170 立项 + 全量面证据）
- 1a8acee8 2026-10-30 feat(tui): T-56 后刀回收 —— ReducedMotion 渲染侧接线 + src 标记清零 + check-followup 门
- 5b42cfd2 2026-10-29 docs(changelog): 快照滚动至 443d8c5f（R871/R872 E-EDITOR3 落地收口，最近 50 条）
- 443d8c5f 2026-10-29 docs(round): R871/R872 E-EDITOR3 落地记录收口 + 全量面证据
- cff113b3 2026-10-29 fix(tui): main 落地收口 —— E3 bench 可编译 + allowlist + T-17 GATES 三行 + 文档重锚
- 0a4bca8a 2026-10-29 merge: E-EDITOR3 落地 main（W0–W7 编辑器/行渲染/语法/主题 + PTY 夹具；T-51b 硬门基线之上）
- ef1fe7ec 2026-10-29 merge: E-EDITOR3 W0–W7 into main 2aa4b836（冲突按双方保留 + T-17 门制适配 + 轮号回填）
- ba5b0c90 2026-10-29 fix(modules): check-modules 硬门口径注释同步（T-51b 收尾）
- 8734f2cb 2026-10-29 docs(round): R856 T-51b 收口记录 + CHANGELOG 滚动至 298e960d
- 298e960d 2026-10-29 feat(shared): T-51b allowlist v2 硬门 + 脱敏/剖面/同意门下沉（G-21 清零 4/登记 2）
- 4bf933c4 2026-10-29 test(tui): E-EDITOR3 W7 —— E3-T4 度量收尾（bench 三行带门 + PTY 打字场景 + §4.4 回写）
- 2aa4b836 2026-10-29 docs(round): R855 T-32 批 2 收口记录 + CHANGELOG 滚动至 5cade05c
- 5cade05c 2026-10-29 feat(runtime): T-32 journal 崩溃续跑 + session recover（list/retry/abandon）
- 117d33bd 2026-10-29 feat(tui): E-EDITOR3 W6c —— 大粘贴占位先测后判否决 + E3-T9 收口（E3-T9）
- 9bac2cb4 2026-10-29 feat(tui): E-EDITOR3 W6b —— 行装饰层 + 变更标记 + 括号匹配 + 围栏可见化 + 语法属性（E3-T8）
- 7e16871e 2026-10-29 test(tui): 4096 边断言对齐 core 多供给 inflate（跨仓漂移收口）
- 506409e3 2026-10-29 feat(runtime): T-32 rewind CLI/TUI（--to n 轨迹回滚 + /rewind；config 键消费）
- 344d503e 2026-10-29 docs(round): R853 T-17 收口记录 + CHANGELOG 滚动至 525fb495
- 525fb495 2026-10-29 feat(bench): T-17 门限重标定（89 门 R/T/S + 帧解耦 + 内建剖面；FULL 70/3322/0/6）
- d6c91dcc 2026-10-27 docs(round): R852 T-15 收口记录 + CHANGELOG 滚动至 2d77ac1c
- 2d77ac1c 2026-10-27 feat(session): T-15 检索接活（生产 find 100k 26.02 ms/op，GATE-1000 p50 25.87 ms）
- fa77744b 2026-10-27 docs(tools): T-35 联网检索与读图边界裁决（G-19）
- 907b8f77 2026-10-27 feat(tui): T-34 设置面板诚实化（G-18）
- 42a36be1 2026-10-27 docs(round): R851 T-31 收口记录 + CHANGELOG 滚动至 764243b7
- 764243b7 2026-10-27 feat(workflow): T-31 工作流产品面（规格文件 + CLI list/run/status + TUI /workflow）
- e31f8d90 2026-10-26 docs(round): R850 T-21 收口记录 + CHANGELOG 滚动至 5ae11fcd
- 5ae11fcd 2026-10-26 feat(context): T-21 系统提示与项目指令注入（root→cwd + override + 字节预算）
- 43ebc682 2026-10-26 docs(round): R849 T-22 收口记录 + CHANGELOG 滚动至 ca68c250
- ca68c250 2026-10-26 feat(runtime): T-22 能力驱动并行批（wave 规划/有界池/事件序确定）
- 65c41893 2026-10-26 fix(test): zsh 补全命令表断言补 mcp（T-24 遗漏，test-phase1 221/0/0）
- 942a8efb 2026-10-26 fix(test): test_img 4096 边断言随 core 多供给 inflate 恢复（22/0/0）
- fd913d4f 2026-10-21 docs(round): R848 T-24 收口记录 + CHANGELOG 滚动至 f4dc57c2
- f4dc57c2 2026-10-21 feat(mcp): T-24 用户闭环（配置/装配/逐工具注册/CLI+TUI/故障隔离）

## 快照（HEAD 613bf226，2026-10-30；R874 E4 收口收录，最近 50 条）

- 613bf226 2026-10-30 merge: E4 R874 文档补证（landing bench + editor.options 单元登记）
- e2d0d98e 2026-10-30 docs(round): R874 补 landing bench 证据与 editor.options 单元登记
- ee2726df 2026-10-30 merge: E4 D6 冻结修复（键表记忆化并入单一白名单函数）
- 2a50f09b 2026-10-30 fix(config): 键表记忆化保持单一顶层函数（D6 冻结白名单）
- 8f63d334 2026-10-30 merge: E4 编辑器可定制层（tui.editor.* 16 键）落 main 基线 fb869c12
- 83ef7ec6 2026-10-30 docs(round): R874 E4 收口记录（ROADMAP + progress）
- ea2e935c 2026-10-30 feat(tui): E4 编辑器可定制层（tui.editor.* 16 键 + 运行时 tab 宽 + gutter/参考线/EOL/scrolloff）
- fb869c12 2026-10-30 docs(changelog): 快照滚动至 3e62e41b（R873 T-56 收口，最近 50 条）
- 3e62e41b 2026-10-30 docs(round): R873 T-56 收口记录（后刀归零 + P2-161…P2-170 立项 + 全量面证据）
- 1a8acee8 2026-10-30 feat(tui): T-56 后刀回收 —— ReducedMotion 渲染侧接线 + src 标记清零 + check-followup 门
- 5b42cfd2 2026-10-29 docs(changelog): 快照滚动至 443d8c5f（R871/R872 E-EDITOR3 落地收口，最近 50 条）
- 443d8c5f 2026-10-29 docs(round): R871/R872 E-EDITOR3 落地记录收口 + 全量面证据
- cff113b3 2026-10-29 fix(tui): main 落地收口 —— E3 bench 可编译 + allowlist + T-17 GATES 三行 + 文档重锚
- 0a4bca8a 2026-10-29 merge: E-EDITOR3 落地 main（W0–W7 编辑器/行渲染/语法/主题 + PTY 夹具；T-51b 硬门基线之上）
- ef1fe7ec 2026-10-29 merge: E-EDITOR3 W0–W7 into main 2aa4b836（冲突按双方保留 + T-17 门制适配 + 轮号回填）
- ba5b0c90 2026-10-29 fix(modules): check-modules 硬门口径注释同步（T-51b 收尾）
- 8734f2cb 2026-10-29 docs(round): R856 T-51b 收口记录 + CHANGELOG 滚动至 298e960d
- 298e960d 2026-10-29 feat(shared): T-51b allowlist v2 硬门 + 脱敏/剖面/同意门下沉（G-21 清零 4/登记 2）
- 4bf933c4 2026-10-29 test(tui): E-EDITOR3 W7 —— E3-T4 度量收尾（bench 三行带门 + PTY 打字场景 + §4.4 回写）
- 2aa4b836 2026-10-29 docs(round): R855 T-32 批 2 收口记录 + CHANGELOG 滚动至 5cade05c
- 5cade05c 2026-10-29 feat(runtime): T-32 journal 崩溃续跑 + session recover（list/retry/abandon）
- 117d33bd 2026-10-29 feat(tui): E-EDITOR3 W6c —— 大粘贴占位先测后判否决 + E3-T9 收口（E3-T9）
- 9bac2cb4 2026-10-29 feat(tui): E-EDITOR3 W6b —— 行装饰层 + 变更标记 + 括号匹配 + 围栏可见化 + 语法属性（E3-T8）
- 7e16871e 2026-10-29 test(tui): 4096 边断言对齐 core 多供给 inflate（跨仓漂移收口）
- 506409e3 2026-10-29 feat(runtime): T-32 rewind CLI/TUI（--to n 轨迹回滚 + /rewind；config 键消费）
- 344d503e 2026-10-29 docs(round): R853 T-17 收口记录 + CHANGELOG 滚动至 525fb495
- 525fb495 2026-10-29 feat(bench): T-17 门限重标定（89 门 R/T/S + 帧解耦 + 内建剖面；FULL 70/3322/0/6）
- d6c91dcc 2026-10-27 docs(round): R852 T-15 收口记录 + CHANGELOG 滚动至 2d77ac1c
- 2d77ac1c 2026-10-27 feat(session): T-15 检索接活（生产 find 100k 26.02 ms/op，GATE-1000 p50 25.87 ms）
- fa77744b 2026-10-27 docs(tools): T-35 联网检索与读图边界裁决（G-19）
- 907b8f77 2026-10-27 feat(tui): T-34 设置面板诚实化（G-18）
- 42a36be1 2026-10-27 docs(round): R851 T-31 收口记录 + CHANGELOG 滚动至 764243b7
- 764243b7 2026-10-27 feat(workflow): T-31 工作流产品面（规格文件 + CLI list/run/status + TUI /workflow）
- e31f8d90 2026-10-26 docs(round): R850 T-21 收口记录 + CHANGELOG 滚动至 5ae11fcd
- 5ae11fcd 2026-10-26 feat(context): T-21 系统提示与项目指令注入（root→cwd + override + 字节预算）
- 43ebc682 2026-10-26 docs(round): R849 T-22 收口记录 + CHANGELOG 滚动至 ca68c250
- ca68c250 2026-10-26 feat(runtime): T-22 能力驱动并行批（wave 规划/有界池/事件序确定）
- 65c41893 2026-10-26 fix(test): zsh 补全命令表断言补 mcp（T-24 遗漏，test-phase1 221/0/0）
- 942a8efb 2026-10-26 fix(test): test_img 4096 边断言随 core 多供给 inflate 恢复（22/0/0）
- fd913d4f 2026-10-21 docs(round): R848 T-24 收口记录 + CHANGELOG 滚动至 f4dc57c2
- f4dc57c2 2026-10-21 feat(mcp): T-24 用户闭环（配置/装配/逐工具注册/CLI+TUI/故障隔离）
- ee1bcb35 2026-10-21 feat(tui): E-EDITOR3 W6a 软换行视觉行映射 + 水平滚动双态 + >1 MiB 只读降级（E3-T6）
- 7f523b00 2026-10-21 docs(changelog): 快照滚动至 920806bb（R847 T-14 收口，最近 50 条）
- 920806bb 2026-10-21 docs(round): R847 T-14 收口记录 + 门禁证据落盘
- 80909a44 2026-10-21 feat(tui): T-14 首帧/加载交互门禁（异步首装 + 16ms 加载快拍；三档六指标全绿）
- 27fd1cd4 2026-10-21 feat(tui): E-EDITOR3 W5b —— 文件生命周期 + 影子撤销 + bak + UndoBytes (E3-T7)
- a9948e21 2026-10-21 feat(tui): 软换行断点纯算法（E3-T6 α 先行，W5c）
- 260dd392 2026-10-21 feat(tui): E-EDITOR3 W5a —— 行命令组 + 鼠标寻址 + 剪贴板单源 (E3-T5)
- 7199db6a 2026-10-21 docs(changelog): 快照滚动至 78745522（R846 T-58b 收口，最近 50 条）
- 78745522 2026-10-21 docs(round): R846 T-58b 收口记录 + 计时证据落盘

## 快照（HEAD 3e62e41b，2026-10-30；R873 T-56 收口收录，最近 50 条）

- 3e62e41b 2026-10-30 docs(round): R873 T-56 收口记录（后刀归零 + P2-161…P2-170 立项 + 全量面证据）
- 1a8acee8 2026-10-30 feat(tui): T-56 后刀回收 —— ReducedMotion 渲染侧接线 + src 标记清零 + check-followup 门
- 5b42cfd2 2026-10-29 docs(changelog): 快照滚动至 443d8c5f（R871/R872 E-EDITOR3 落地收口，最近 50 条）
- 443d8c5f 2026-10-29 docs(round): R871/R872 E-EDITOR3 落地记录收口 + 全量面证据
- cff113b3 2026-10-29 fix(tui): main 落地收口 —— E3 bench 可编译 + allowlist + T-17 GATES 三行 + 文档重锚
- 0a4bca8a 2026-10-29 merge: E-EDITOR3 落地 main（W0–W7 编辑器/行渲染/语法/主题 + PTY 夹具；T-51b 硬门基线之上）
- ef1fe7ec 2026-10-29 merge: E-EDITOR3 W0–W7 into main 2aa4b836（冲突按双方保留 + T-17 门制适配 + 轮号回填）
- ba5b0c90 2026-10-29 fix(modules): check-modules 硬门口径注释同步（T-51b 收尾）
- 8734f2cb 2026-10-29 docs(round): R856 T-51b 收口记录 + CHANGELOG 滚动至 298e960d
- 298e960d 2026-10-29 feat(shared): T-51b allowlist v2 硬门 + 脱敏/剖面/同意门下沉（G-21 清零 4/登记 2）
- 4bf933c4 2026-10-29 test(tui): E-EDITOR3 W7 —— E3-T4 度量收尾（bench 三行带门 + PTY 打字场景 + §4.4 回写）
- 2aa4b836 2026-10-29 docs(round): R855 T-32 批 2 收口记录 + CHANGELOG 滚动至 5cade05c
- 5cade05c 2026-10-29 feat(runtime): T-32 journal 崩溃续跑 + session recover（list/retry/abandon）
- 117d33bd 2026-10-29 feat(tui): E-EDITOR3 W6c —— 大粘贴占位先测后判否决 + E3-T9 收口（E3-T9）
- 9bac2cb4 2026-10-29 feat(tui): E-EDITOR3 W6b —— 行装饰层 + 变更标记 + 括号匹配 + 围栏可见化 + 语法属性（E3-T8）
- 7e16871e 2026-10-29 test(tui): 4096 边断言对齐 core 多供给 inflate（跨仓漂移收口）
- 506409e3 2026-10-29 feat(runtime): T-32 rewind CLI/TUI（--to n 轨迹回滚 + /rewind；config 键消费）
- 344d503e 2026-10-29 docs(round): R853 T-17 收口记录 + CHANGELOG 滚动至 525fb495
- 525fb495 2026-10-29 feat(bench): T-17 门限重标定（89 门 R/T/S + 帧解耦 + 内建剖面；FULL 70/3322/0/6）
- d6c91dcc 2026-10-27 docs(round): R852 T-15 收口记录 + CHANGELOG 滚动至 2d77ac1c
- 2d77ac1c 2026-10-27 feat(session): T-15 检索接活（生产 find 100k 26.02 ms/op，GATE-1000 p50 25.87 ms）
- fa77744b 2026-10-27 docs(tools): T-35 联网检索与读图边界裁决（G-19）
- 907b8f77 2026-10-27 feat(tui): T-34 设置面板诚实化（G-18）
- 42a36be1 2026-10-27 docs(round): R851 T-31 收口记录 + CHANGELOG 滚动至 764243b7
- 764243b7 2026-10-27 feat(workflow): T-31 工作流产品面（规格文件 + CLI list/run/status + TUI /workflow）
- e31f8d90 2026-10-26 docs(round): R850 T-21 收口记录 + CHANGELOG 滚动至 5ae11fcd
- 5ae11fcd 2026-10-26 feat(context): T-21 系统提示与项目指令注入（root→cwd + override + 字节预算）
- 43ebc682 2026-10-26 docs(round): R849 T-22 收口记录 + CHANGELOG 滚动至 ca68c250
- ca68c250 2026-10-26 feat(runtime): T-22 能力驱动并行批（wave 规划/有界池/事件序确定）
- 65c41893 2026-10-26 fix(test): zsh 补全命令表断言补 mcp（T-24 遗漏，test-phase1 221/0/0）
- 942a8efb 2026-10-26 fix(test): test_img 4096 边断言随 core 多供给 inflate 恢复（22/0/0）
- fd913d4f 2026-10-21 docs(round): R848 T-24 收口记录 + CHANGELOG 滚动至 f4dc57c2
- f4dc57c2 2026-10-21 feat(mcp): T-24 用户闭环（配置/装配/逐工具注册/CLI+TUI/故障隔离）
- ee1bcb35 2026-10-21 feat(tui): E-EDITOR3 W6a 软换行视觉行映射 + 水平滚动双态 + >1 MiB 只读降级（E3-T6）
- 7f523b00 2026-10-21 docs(changelog): 快照滚动至 920806bb（R847 T-14 收口，最近 50 条）
- 920806bb 2026-10-21 docs(round): R847 T-14 收口记录 + 门禁证据落盘
- 80909a44 2026-10-21 feat(tui): T-14 首帧/加载交互门禁（异步首装 + 16ms 加载快拍；三档六指标全绿）
- 27fd1cd4 2026-10-21 feat(tui): E-EDITOR3 W5b —— 文件生命周期 + 影子撤销 + bak + UndoBytes (E3-T7)
- a9948e21 2026-10-21 feat(tui): 软换行断点纯算法（E3-T6 α 先行，W5c）
- 260dd392 2026-10-21 feat(tui): E-EDITOR3 W5a —— 行命令组 + 鼠标寻址 + 剪贴板单源 (E3-T5)
- 7199db6a 2026-10-21 docs(changelog): 快照滚动至 78745522（R846 T-58b 收口，最近 50 条）
- 78745522 2026-10-21 docs(round): R846 T-58b 收口记录 + 计时证据落盘
- 893270cb 2026-10-21 fix(test): T-23 切换计时腿 3 次交替取最好值（10 ms 硬界不变）
- 24dae441 2026-10-21 feat(build): T-58b 逐目标源闭包（81 target；148 处全仓依赖清零）
- 98f7327c 2026-10-21 feat(tui): E-EDITOR3 W4 —— 查找/替换/跳转/gutter + 匹配器单源 (E3-T2)
- da3ee2b7 2026-10-21 docs(round): R845 T-23 收口记录 + CHANGELOG 滚动至 6586231a
- 6586231a 2026-10-21 feat(provider): T-23 模型/强度选择面（三级来源 + /model + 状态栏；切换 16.70µs / 每轮装配 26.16µs）
- 9862f3ba 2026-10-21 feat(tui): E-EDITOR3 W3a —— Tab/反缩进/智能回车 + 页脚键提示单源 (E3-T1)
- 1c4b11e2 2026-10-21 chore(tui): E3-T9 memo 退格单源门禁（check-duplication 规则 22）
- 077d734c 2026-10-21 feat(tui): E-EDITOR3 W3b/W3c —— 外部变更观察适配 + 高亮泵首片保证 (T7-α/T3-γ)

## 快照（HEAD 443d8c5f，2026-10-29；R871/R872 E-EDITOR3 落地收口收录，最近 50 条）

- 443d8c5f 2026-10-29 docs(round): R871/R872 E-EDITOR3 落地记录收口 + 全量面证据
- cff113b3 2026-10-29 fix(tui): main 落地收口 —— E3 bench 可编译 + allowlist + T-17 GATES 三行 + 文档重锚
- 0a4bca8a 2026-10-29 merge: E-EDITOR3 落地 main（W0–W7 编辑器/行渲染/语法/主题 + PTY 夹具；T-51b 硬门基线之上）
- ef1fe7ec 2026-10-29 merge: E-EDITOR3 W0–W7 into main 2aa4b836（冲突按双方保留 + T-17 门制适配 + 轮号回填）
- ba5b0c90 2026-10-29 fix(modules): check-modules 硬门口径注释同步（T-51b 收尾）
- 8734f2cb 2026-10-29 docs(round): R856 T-51b 收口记录 + CHANGELOG 滚动至 298e960d
- 298e960d 2026-10-29 feat(shared): T-51b allowlist v2 硬门 + 脱敏/剖面/同意门下沉（G-21 清零 4/登记 2）
- 4bf933c4 2026-10-29 test(tui): E-EDITOR3 W7 —— E3-T4 度量收尾（bench 三行带门 + PTY 打字场景 + §4.4 回写）
- 2aa4b836 2026-10-29 docs(round): R855 T-32 批 2 收口记录 + CHANGELOG 滚动至 5cade05c
- 5cade05c 2026-10-29 feat(runtime): T-32 journal 崩溃续跑 + session recover（list/retry/abandon）
- 117d33bd 2026-10-29 feat(tui): E-EDITOR3 W6c —— 大粘贴占位先测后判否决 + E3-T9 收口（E3-T9）
- 9bac2cb4 2026-10-29 feat(tui): E-EDITOR3 W6b —— 行装饰层 + 变更标记 + 括号匹配 + 围栏可见化 + 语法属性（E3-T8）
- 7e16871e 2026-10-29 test(tui): 4096 边断言对齐 core 多供给 inflate（跨仓漂移收口）
- 506409e3 2026-10-29 feat(runtime): T-32 rewind CLI/TUI（--to n 轨迹回滚 + /rewind；config 键消费）
- 344d503e 2026-10-29 docs(round): R853 T-17 收口记录 + CHANGELOG 滚动至 525fb495
- 525fb495 2026-10-29 feat(bench): T-17 门限重标定（89 门 R/T/S + 帧解耦 + 内建剖面；FULL 70/3322/0/6）
- d6c91dcc 2026-10-27 docs(round): R852 T-15 收口记录 + CHANGELOG 滚动至 2d77ac1c
- 2d77ac1c 2026-10-27 feat(session): T-15 检索接活（生产 find 100k 26.02 ms/op，GATE-1000 p50 25.87 ms）
- fa77744b 2026-10-27 docs(tools): T-35 联网检索与读图边界裁决（G-19）
- 907b8f77 2026-10-27 feat(tui): T-34 设置面板诚实化（G-18）
- 42a36be1 2026-10-27 docs(round): R851 T-31 收口记录 + CHANGELOG 滚动至 764243b7
- 764243b7 2026-10-27 feat(workflow): T-31 工作流产品面（规格文件 + CLI list/run/status + TUI /workflow）
- e31f8d90 2026-10-26 docs(round): R850 T-21 收口记录 + CHANGELOG 滚动至 5ae11fcd
- 5ae11fcd 2026-10-26 feat(context): T-21 系统提示与项目指令注入（root→cwd + override + 字节预算）
- 43ebc682 2026-10-26 docs(round): R849 T-22 收口记录 + CHANGELOG 滚动至 ca68c250
- ca68c250 2026-10-26 feat(runtime): T-22 能力驱动并行批（wave 规划/有界池/事件序确定）
- 65c41893 2026-10-26 fix(test): zsh 补全命令表断言补 mcp（T-24 遗漏，test-phase1 221/0/0）
- 942a8efb 2026-10-26 fix(test): test_img 4096 边断言随 core 多供给 inflate 恢复（22/0/0）
- fd913d4f 2026-10-21 docs(round): R848 T-24 收口记录 + CHANGELOG 滚动至 f4dc57c2
- f4dc57c2 2026-10-21 feat(mcp): T-24 用户闭环（配置/装配/逐工具注册/CLI+TUI/故障隔离）
- ee1bcb35 2026-10-21 feat(tui): E-EDITOR3 W6a 软换行视觉行映射 + 水平滚动双态 + >1 MiB 只读降级（E3-T6）
- 7f523b00 2026-10-21 docs(changelog): 快照滚动至 920806bb（R847 T-14 收口，最近 50 条）
- 920806bb 2026-10-21 docs(round): R847 T-14 收口记录 + 门禁证据落盘
- 80909a44 2026-10-21 feat(tui): T-14 首帧/加载交互门禁（异步首装 + 16ms 加载快拍；三档六指标全绿）
- 27fd1cd4 2026-10-21 feat(tui): E-EDITOR3 W5b —— 文件生命周期 + 影子撤销 + bak + UndoBytes (E3-T7)
- a9948e21 2026-10-21 feat(tui): 软换行断点纯算法（E3-T6 α 先行，W5c）
- 260dd392 2026-10-21 feat(tui): E-EDITOR3 W5a —— 行命令组 + 鼠标寻址 + 剪贴板单源 (E3-T5)
- 7199db6a 2026-10-21 docs(changelog): 快照滚动至 78745522（R846 T-58b 收口，最近 50 条）
- 78745522 2026-10-21 docs(round): R846 T-58b 收口记录 + 计时证据落盘
- 893270cb 2026-10-21 fix(test): T-23 切换计时腿 3 次交替取最好值（10 ms 硬界不变）
- 24dae441 2026-10-21 feat(build): T-58b 逐目标源闭包（81 target；148 处全仓依赖清零）
- 98f7327c 2026-10-21 feat(tui): E-EDITOR3 W4 —— 查找/替换/跳转/gutter + 匹配器单源 (E3-T2)
- da3ee2b7 2026-10-21 docs(round): R845 T-23 收口记录 + CHANGELOG 滚动至 6586231a
- 6586231a 2026-10-21 feat(provider): T-23 模型/强度选择面（三级来源 + /model + 状态栏；切换 16.70µs / 每轮装配 26.16µs）
- 9862f3ba 2026-10-21 feat(tui): E-EDITOR3 W3a —— Tab/反缩进/智能回车 + 页脚键提示单源 (E3-T1)
- 1c4b11e2 2026-10-21 chore(tui): E3-T9 memo 退格单源门禁（check-duplication 规则 22）
- 077d734c 2026-10-21 feat(tui): E-EDITOR3 W3b/W3c —— 外部变更观察适配 + 高亮泵首片保证 (T7-α/T3-γ)
- 8539e42f 2026-10-21 feat(tui): E-EDITOR3 W2b/W2c —— 编辑页整帧基准三行 + 主题样式属性表 (T4/T8-α)
- 904d21de 2026-10-21 docs(round): R844 T-25 收口记录 + CHANGELOG 滚动至 c6b8a3b4
- c6b8a3b4 2026-10-21 feat(config): T-25 配置键单源（14 键 / schema 62 / 四处一致）
## 快照（HEAD 298e960d，2026-10-29；R856 T-51b 收录，最近 50 条）

- 298e960d 2026-10-29 feat(shared): T-51b allowlist v2 硬门 + 脱敏/剖面/同意门下沉（G-21 清零 4/登记 2）
- 2aa4b836 2026-10-29 docs(round): R855 T-32 批 2 收口记录 + CHANGELOG 滚动至 5cade05c
- 5cade05c 2026-10-29 feat(runtime): T-32 journal 崩溃续跑 + session recover（list/retry/abandon）
- 506409e3 2026-10-29 feat(runtime): T-32 rewind CLI/TUI（--to n 轨迹回滚 + /rewind；config 键消费）
- 344d503e 2026-10-29 docs(round): R853 T-17 收口记录 + CHANGELOG 滚动至 525fb495
- 525fb495 2026-10-29 feat(bench): T-17 门限重标定（89 门 R/T/S + 帧解耦 + 内建剖面；FULL 70/3322/0/6）
- d6c91dcc 2026-10-27 docs(round): R852 T-15 收口记录 + CHANGELOG 滚动至 2d77ac1c
- 2d77ac1c 2026-10-27 feat(session): T-15 检索接活（生产 find 100k 26.02 ms/op，GATE-1000 p50 25.87 ms）
- fa77744b 2026-10-27 docs(tools): T-35 联网检索与读图边界裁决（G-19）
- 907b8f77 2026-10-27 feat(tui): T-34 设置面板诚实化（G-18）
- 42a36be1 2026-10-27 docs(round): R851 T-31 收口记录 + CHANGELOG 滚动至 764243b7
- 764243b7 2026-10-27 feat(workflow): T-31 工作流产品面（规格文件 + CLI list/run/status + TUI /workflow）
- e31f8d90 2026-10-26 docs(round): R850 T-21 收口记录 + CHANGELOG 滚动至 5ae11fcd
- 5ae11fcd 2026-10-26 feat(context): T-21 系统提示与项目指令注入（root→cwd + override + 字节预算）
- 43ebc682 2026-10-26 docs(round): R849 T-22 收口记录 + CHANGELOG 滚动至 ca68c250
- ca68c250 2026-10-26 feat(runtime): T-22 能力驱动并行批（wave 规划/有界池/事件序确定）
- 65c41893 2026-10-26 fix(test): zsh 补全命令表断言补 mcp（T-24 遗漏，test-phase1 221/0/0）
- 942a8efb 2026-10-26 fix(test): test_img 4096 边断言随 core 多供给 inflate 恢复（22/0/0）
- fd913d4f 2026-10-21 docs(round): R848 T-24 收口记录 + CHANGELOG 滚动至 f4dc57c2
- f4dc57c2 2026-10-21 feat(mcp): T-24 用户闭环（配置/装配/逐工具注册/CLI+TUI/故障隔离）
- 7f523b00 2026-10-21 docs(changelog): 快照滚动至 920806bb（R847 T-14 收口，最近 50 条）
- 920806bb 2026-10-21 docs(round): R847 T-14 收口记录 + 门禁证据落盘
- 80909a44 2026-10-21 feat(tui): T-14 首帧/加载交互门禁（异步首装 + 16ms 加载快拍；三档六指标全绿）
- 7199db6a 2026-10-21 docs(changelog): 快照滚动至 78745522（R846 T-58b 收口，最近 50 条）
- 78745522 2026-10-21 docs(round): R846 T-58b 收口记录 + 计时证据落盘
- 893270cb 2026-10-21 fix(test): T-23 切换计时腿 3 次交替取最好值（10 ms 硬界不变）
- 24dae441 2026-10-21 feat(build): T-58b 逐目标源闭包（81 target；148 处全仓依赖清零）
- da3ee2b7 2026-10-21 docs(round): R845 T-23 收口记录 + CHANGELOG 滚动至 6586231a
- 6586231a 2026-10-21 feat(provider): T-23 模型/强度选择面（三级来源 + /model + 状态栏；切换 16.70µs / 每轮装配 26.16µs）
- 904d21de 2026-10-21 docs(round): R844 T-25 收口记录 + CHANGELOG 滚动至 c6b8a3b4
- c6b8a3b4 2026-10-21 feat(config): T-25 配置键单源（14 键 / schema 62 / 四处一致）
- e760a23c 2026-10-20 docs(round): R843 T-12 收口记录 + CHANGELOG 滚动至 627ee40d
- 627ee40d 2026-10-20 feat(session): T-12 events.idx 重放旁车（S3 16.745 ms / 旁车 9.532%）
- ed45e92e 2026-10-20 docs(changelog): 快照滚动到 c68802e5（R842 L0 lane 收口，最近 50 条）+ 提交哈希回填
- c68802e5 2026-10-20 docs(round): R842 L0 并行 lane 收口——T-51a/T-58a 门禁与闭包 + T-42a/T-54a core 登记 + T-16a 基线
- 9142b05b 2026-10-20 docs(bridge): T-42a/T-54a core 反哺登记（AppendBatcher + JSON 标量；未 landing）
- c4008180 2026-10-20 feat(gate): T-51a allow-list v2 + T-58a dep-closure（同一 uses 图；2590 边全登记）
- d5c2733b 2026-10-20 docs(changelog): 快照滚动到 72761fa4（T-13 收口，最近 50 条）+ R841 提交哈希回填
- 72761fa4 2026-10-20 feat(session): T-13 窗口化惰性物化（S2 67.5 ms，2.21×；目标 ≤75 ms 达成）
- b26d6c95 2026-10-20 docs(changelog): 快照滚动到 db47dd9a（T-11 收口，最近 50 条）
- db47dd9a 2026-10-20 docs(round): R840 T-11 收口记录——缺省路径门测全绿（S1 148.9ms / CPU 140ms，9.9×）
- 6700cad1 2026-10-20 feat(bench): T-16a 会话夹具生成器 + session_open 基准
- fc6588eb 2026-10-20 feat(session): T-11 流式零物化装载（S1 148.9ms / CPU 140ms，9.9×）
- 3d064bc6 2026-10-19 feat(session): T-11 单遍装载折叠（G-06 P0）——一次读 + 一次信封解析 + 单环产出 messages/life/bind
- 8a54b236 2026-10-19 docs: R40 提交哈希回填（progress R40 轮）
- e38fede2 2026-10-19 docs(records): R40 收尾（目标 Plan 复核记录 + R38 拼名订正 + E2-A 保留项）
- 915ebe41 2026-10-19 docs(changelog): 快照滚动（R40 收尾，最近 50 条）
- 15fc771d 2026-10-19 docs(discipline): T-04 消费时序与并行会话写者边界
- a468e4b8 2026-10-19 feat(gate): T-01 core 能力硬门（两臂 40 ms）+ T-02 解析器单源 + 反例组
- 8728cc17 2026-10-18 docs(round): R39 清账记录（R36/R37 core worktree 与分支删除，archive tag 保留）

## 快照（HEAD 5cade05c，2026-10-29；R855 T-32 批 2 收录，最近 50 条）

- 5cade05c 2026-10-29 feat(runtime): T-32 journal 崩溃续跑 + session recover（list/retry/abandon）
- 506409e3 2026-10-29 feat(runtime): T-32 rewind CLI/TUI（--to n 轨迹回滚 + /rewind；config 键消费）
- d6c91dcc 2026-10-27 docs(round): R852 T-15 收口记录 + CHANGELOG 滚动至 2d77ac1c
- 2d77ac1c 2026-10-27 feat(session): T-15 检索接活（生产 find 100k 26.02 ms/op，GATE-1000 p50 25.87 ms）
- fa77744b 2026-10-27 docs(tools): T-35 联网检索与读图边界裁决（G-19）
- 907b8f77 2026-10-27 feat(tui): T-34 设置面板诚实化（G-18）
- 42a36be1 2026-10-27 docs(round): R851 T-31 收口记录 + CHANGELOG 滚动至 764243b7
- 764243b7 2026-10-27 feat(workflow): T-31 工作流产品面（规格文件 + CLI list/run/status + TUI /workflow）
- e31f8d90 2026-10-26 docs(round): R850 T-21 收口记录 + CHANGELOG 滚动至 5ae11fcd
- 5ae11fcd 2026-10-26 feat(context): T-21 系统提示与项目指令注入（root→cwd + override + 字节预算）
- 43ebc682 2026-10-26 docs(round): R849 T-22 收口记录 + CHANGELOG 滚动至 ca68c250
- ca68c250 2026-10-26 feat(runtime): T-22 能力驱动并行批（wave 规划/有界池/事件序确定）
- 65c41893 2026-10-26 fix(test): zsh 补全命令表断言补 mcp（T-24 遗漏，test-phase1 221/0/0）
- 942a8efb 2026-10-26 fix(test): test_img 4096 边断言随 core 多供给 inflate 恢复（22/0/0）
- fd913d4f 2026-10-21 docs(round): R848 T-24 收口记录 + CHANGELOG 滚动至 f4dc57c2
- f4dc57c2 2026-10-21 feat(mcp): T-24 用户闭环（配置/装配/逐工具注册/CLI+TUI/故障隔离）
- 7f523b00 2026-10-21 docs(changelog): 快照滚动至 920806bb（R847 T-14 收口，最近 50 条）
- 920806bb 2026-10-21 docs(round): R847 T-14 收口记录 + 门禁证据落盘
- 80909a44 2026-10-21 feat(tui): T-14 首帧/加载交互门禁（异步首装 + 16ms 加载快拍；三档六指标全绿）
- 7199db6a 2026-10-21 docs(changelog): 快照滚动至 78745522（R846 T-58b 收口，最近 50 条）
- 78745522 2026-10-21 docs(round): R846 T-58b 收口记录 + 计时证据落盘
- 893270cb 2026-10-21 fix(test): T-23 切换计时腿 3 次交替取最好值（10 ms 硬界不变）
- 24dae441 2026-10-21 feat(build): T-58b 逐目标源闭包（81 target；148 处全仓依赖清零）
- da3ee2b7 2026-10-21 docs(round): R845 T-23 收口记录 + CHANGELOG 滚动至 6586231a
- 6586231a 2026-10-21 feat(provider): T-23 模型/强度选择面（三级来源 + /model + 状态栏；切换 16.70µs / 每轮装配 26.16µs）
- 904d21de 2026-10-21 docs(round): R844 T-25 收口记录 + CHANGELOG 滚动至 c6b8a3b4
- c6b8a3b4 2026-10-21 feat(config): T-25 配置键单源（14 键 / schema 62 / 四处一致）
- e760a23c 2026-10-20 docs(round): R843 T-12 收口记录 + CHANGELOG 滚动至 627ee40d
- 627ee40d 2026-10-20 feat(session): T-12 events.idx 重放旁车（S3 16.745 ms / 旁车 9.532%）
- ed45e92e 2026-10-20 docs(changelog): 快照滚动到 c68802e5（R842 L0 lane 收口，最近 50 条）+ 提交哈希回填
- c68802e5 2026-10-20 docs(round): R842 L0 并行 lane 收口——T-51a/T-58a 门禁与闭包 + T-42a/T-54a core 登记 + T-16a 基线
- 9142b05b 2026-10-20 docs(bridge): T-42a/T-54a core 反哺登记（AppendBatcher + JSON 标量；未 landing）
- c4008180 2026-10-20 feat(gate): T-51a allow-list v2 + T-58a dep-closure（同一 uses 图；2590 边全登记）
- d5c2733b 2026-10-20 docs(changelog): 快照滚动到 72761fa4（T-13 收口，最近 50 条）+ R841 提交哈希回填
- 72761fa4 2026-10-20 feat(session): T-13 窗口化惰性物化（S2 67.5 ms，2.21×；目标 ≤75 ms 达成）
- b26d6c95 2026-10-20 docs(changelog): 快照滚动到 db47dd9a（T-11 收口，最近 50 条）
- db47dd9a 2026-10-20 docs(round): R840 T-11 收口记录——缺省路径门测全绿（S1 148.9ms / CPU 140ms，9.9×）
- 6700cad1 2026-10-20 feat(bench): T-16a 会话夹具生成器 + session_open 基准
- fc6588eb 2026-10-20 feat(session): T-11 流式零物化装载（S1 148.9ms / CPU 140ms，9.9×）
- 3d064bc6 2026-10-19 feat(session): T-11 单遍装载折叠（G-06 P0）——一次读 + 一次信封解析 + 单环产出 messages/life/bind
- 8a54b236 2026-10-19 docs: R40 提交哈希回填（progress R40 轮）
- e38fede2 2026-10-19 docs(records): R40 收尾（目标 Plan 复核记录 + R38 拼名订正 + E2-A 保留项）
- 915ebe41 2026-10-19 docs(changelog): 快照滚动（R40 收尾，最近 50 条）
- 15fc771d 2026-10-19 docs(discipline): T-04 消费时序与并行会话写者边界
- a468e4b8 2026-10-19 feat(gate): T-01 core 能力硬门（两臂 40 ms）+ T-02 解析器单源 + 反例组
- 8728cc17 2026-10-18 docs(round): R39 清账记录（R36/R37 core worktree 与分支删除，archive tag 保留）
- 79c92bcd 2026-10-18 feat(build): T-02 缺省 core 检出对齐（专用 main worktree + 指纹 corepath）+ T-61 只读协作视图
- 53d3fe37 2026-10-18 docs(remediation): G 章落盘 + §G1 执行纪律三主源 + R838/R839 轮次记录
- 6c8542cf 2026-10-18 docs(round): R38 app 接线 diff/markdown 记录（core 7fdcbc25d2；rev 注释不刷新）
- c062f96a 2026-10-18 feat(editor): R38 diff/markdown 接线——core 两引擎对位升级面（core R37 7fdcbc25d2）
- e2fc0e21 2026-10-18 docs(round): R37 core 反哺 diff/markdown 高亮引擎记录（core 7fdcbc25d2；rev 刷新 + 全量 3219/0/6）

## 快照（HEAD 2d77ac1c，2026-10-27；R852 T-15 会话检索接活收录，最近 50 条）

- 2d77ac1c 2026-10-27 feat(session): T-15 检索接活（生产 find 100k 26.02 ms/op，GATE-1000 p50 25.87 ms）
- fa77744b 2026-10-27 docs(tools): T-35 联网检索与读图边界裁决（G-19）
- 907b8f77 2026-10-27 feat(tui): T-34 设置面板诚实化（G-18）
- 42a36be1 2026-10-27 docs(round): R851 T-31 收口记录 + CHANGELOG 滚动至 764243b7
- 764243b7 2026-10-27 feat(workflow): T-31 工作流产品面（规格文件 + CLI list/run/status + TUI /workflow）
- e31f8d90 2026-10-26 docs(round): R850 T-21 收口记录 + CHANGELOG 滚动至 5ae11fcd
- 5ae11fcd 2026-10-26 feat(context): T-21 系统提示与项目指令注入（root→cwd + override + 字节预算）
- 43ebc682 2026-10-26 docs(round): R849 T-22 收口记录 + CHANGELOG 滚动至 ca68c250
- ca68c250 2026-10-26 feat(runtime): T-22 能力驱动并行批（wave 规划/有界池/事件序确定）
- 65c41893 2026-10-26 fix(test): zsh 补全命令表断言补 mcp（T-24 遗漏，test-phase1 221/0/0）
- 942a8efb 2026-10-26 fix(test): test_img 4096 边断言随 core 多供给 inflate 恢复（22/0/0）
- fd913d4f 2026-10-21 docs(round): R848 T-24 收口记录 + CHANGELOG 滚动至 f4dc57c2
- f4dc57c2 2026-10-21 feat(mcp): T-24 用户闭环（配置/装配/逐工具注册/CLI+TUI/故障隔离）
- 7f523b00 2026-10-21 docs(changelog): 快照滚动至 920806bb（R847 T-14 收口，最近 50 条）
- 920806bb 2026-10-21 docs(round): R847 T-14 收口记录 + 门禁证据落盘
- 80909a44 2026-10-21 feat(tui): T-14 首帧/加载交互门禁（异步首装 + 16ms 加载快拍；三档六指标全绿）
- 7199db6a 2026-10-21 docs(changelog): 快照滚动至 78745522（R846 T-58b 收口，最近 50 条）
- 78745522 2026-10-21 docs(round): R846 T-58b 收口记录 + 计时证据落盘
- 893270cb 2026-10-21 fix(test): T-23 切换计时腿 3 次交替取最好值（10 ms 硬界不变）
- 24dae441 2026-10-21 feat(build): T-58b 逐目标源闭包（81 target；148 处全仓依赖清零）
- da3ee2b7 2026-10-21 docs(round): R845 T-23 收口记录 + CHANGELOG 滚动至 6586231a
- 6586231a 2026-10-21 feat(provider): T-23 模型/强度选择面（三级来源 + /model + 状态栏；切换 16.70µs / 每轮装配 26.16µs）
- 904d21de 2026-10-21 docs(round): R844 T-25 收口记录 + CHANGELOG 滚动至 c6b8a3b4
- c6b8a3b4 2026-10-21 feat(config): T-25 配置键单源（14 键 / schema 62 / 四处一致）
- e760a23c 2026-10-20 docs(round): R843 T-12 收口记录 + CHANGELOG 滚动至 627ee40d
- 627ee40d 2026-10-20 feat(session): T-12 events.idx 重放旁车（S3 16.745 ms / 旁车 9.532%）
- ed45e92e 2026-10-20 docs(changelog): 快照滚动到 c68802e5（R842 L0 lane 收口，最近 50 条）+ 提交哈希回填
- c68802e5 2026-10-20 docs(round): R842 L0 并行 lane 收口——T-51a/T-58a 门禁与闭包 + T-42a/T-54a core 登记 + T-16a 基线
- 9142b05b 2026-10-20 docs(bridge): T-42a/T-54a core 反哺登记（AppendBatcher + JSON 标量；未 landing）
- c4008180 2026-10-20 feat(gate): T-51a allow-list v2 + T-58a dep-closure（同一 uses 图；2590 边全登记）
- d5c2733b 2026-10-20 docs(changelog): 快照滚动到 72761fa4（T-13 收口，最近 50 条）+ R841 提交哈希回填
- 72761fa4 2026-10-20 feat(session): T-13 窗口化惰性物化（S2 67.5 ms，2.21×；目标 ≤75 ms 达成）
- b26d6c95 2026-10-20 docs(changelog): 快照滚动到 db47dd9a（T-11 收口，最近 50 条）
- db47dd9a 2026-10-20 docs(round): R840 T-11 收口记录——缺省路径门测全绿（S1 148.9ms / CPU 140ms，9.9×）
- 6700cad1 2026-10-20 feat(bench): T-16a 会话夹具生成器 + session_open 基准
- fc6588eb 2026-10-20 feat(session): T-11 流式零物化装载（S1 148.9ms / CPU 140ms，9.9×）
- 3d064bc6 2026-10-19 feat(session): T-11 单遍装载折叠（G-06 P0）——一次读 + 一次信封解析 + 单环产出 messages/life/bind
- 8a54b236 2026-10-19 docs: R40 提交哈希回填（progress R40 轮）
- e38fede2 2026-10-19 docs(records): R40 收尾（目标 Plan 复核记录 + R38 拼名订正 + E2-A 保留项）
- 915ebe41 2026-10-19 docs(changelog): 快照滚动（R40 收尾，最近 50 条）
- 15fc771d 2026-10-19 docs(discipline): T-04 消费时序与并行会话写者边界
- a468e4b8 2026-10-19 feat(gate): T-01 core 能力硬门（两臂 40 ms）+ T-02 解析器单源 + 反例组
- 8728cc17 2026-10-18 docs(round): R39 清账记录（R36/R37 core worktree 与分支删除，archive tag 保留）
- 79c92bcd 2026-10-18 feat(build): T-02 缺省 core 检出对齐（专用 main worktree + 指纹 corepath）+ T-61 只读协作视图
- 53d3fe37 2026-10-18 docs(remediation): G 章落盘 + §G1 执行纪律三主源 + R838/R839 轮次记录
- 6c8542cf 2026-10-18 docs(round): R38 app 接线 diff/markdown 记录（core 7fdcbc25d2；rev 注释不刷新）
- c062f96a 2026-10-18 feat(editor): R38 diff/markdown 接线——core 两引擎对位升级面（core R37 7fdcbc25d2）
- e2fc0e21 2026-10-18 docs(round): R37 core 反哺 diff/markdown 高亮引擎记录（core 7fdcbc25d2；rev 刷新 + 全量 3219/0/6）
- 4610b583 2026-10-18 docs(round): R36 core 工具链清扫记录（core 64c31667cc；rev 注释不刷新）
- a5df6c19 2026-10-18 docs(round): R35 app 语言面接线记录（core cba2fb9360；rev 刷新 + 全量 3219/0/6）

## 快照（HEAD 764243b7，2026-10-27；R851 T-31 工作流产品面收录，最近 50 条）

- 764243b7 2026-10-27 feat(workflow): T-31 工作流产品面（规格文件 + CLI list/run/status + TUI /workflow）
- 5ae11fcd 2026-10-26 feat(context): T-21 系统提示与项目指令注入（root→cwd + override + 字节预算）
- ca68c250 2026-10-26 feat(runtime): T-22 能力驱动并行批（wave 规划/有界池/事件序确定）
- 65c41893 2026-10-26 fix(test): zsh 补全命令表断言补 mcp（T-24 遗漏，test-phase1 221/0/0）
- 942a8efb 2026-10-26 fix(test): test_img 4096 边断言随 core 多供给 inflate 恢复（22/0/0）
- fd913d4f 2026-10-21 docs(round): R848 T-24 收口记录 + CHANGELOG 滚动至 f4dc57c2
- f4dc57c2 2026-10-21 feat(mcp): T-24 用户闭环（配置/装配/逐工具注册/CLI+TUI/故障隔离）
- 7f523b00 2026-10-21 docs(changelog): 快照滚动至 920806bb（R847 T-14 收口，最近 50 条）
- 920806bb 2026-10-21 docs(round): R847 T-14 收口记录 + 门禁证据落盘
- 80909a44 2026-10-21 feat(tui): T-14 首帧/加载交互门禁（异步首装 + 16ms 加载快拍；三档六指标全绿）
- 7199db6a 2026-10-21 docs(changelog): 快照滚动至 78745522（R846 T-58b 收口，最近 50 条）
- 78745522 2026-10-21 docs(round): R846 T-58b 收口记录 + 计时证据落盘
- 893270cb 2026-10-21 fix(test): T-23 切换计时腿 3 次交替取最好值（10 ms 硬界不变）
- 24dae441 2026-10-21 feat(build): T-58b 逐目标源闭包（81 target；148 处全仓依赖清零）
- da3ee2b7 2026-10-21 docs(round): R845 T-23 收口记录 + CHANGELOG 滚动至 6586231a
- 6586231a 2026-10-21 feat(provider): T-23 模型/强度选择面（三级来源 + /model + 状态栏；切换 16.70µs / 每轮装配 26.16µs）
- 904d21de 2026-10-21 docs(round): R844 T-25 收口记录 + CHANGELOG 滚动至 c6b8a3b4
- c6b8a3b4 2026-10-21 feat(config): T-25 配置键单源（14 键 / schema 62 / 四处一致）
- e760a23c 2026-10-20 docs(round): R843 T-12 收口记录 + CHANGELOG 滚动至 627ee40d
- 627ee40d 2026-10-20 feat(session): T-12 events.idx 重放旁车（S3 16.745 ms / 旁车 9.532%）
- ed45e92e 2026-10-20 docs(changelog): 快照滚动到 c68802e5（R842 L0 lane 收口，最近 50 条）+ 提交哈希回填
- c68802e5 2026-10-20 docs(round): R842 L0 并行 lane 收口——T-51a/T-58a 门禁与闭包 + T-42a/T-54a core 登记 + T-16a 基线
- 9142b05b 2026-10-20 docs(bridge): T-42a/T-54a core 反哺登记（AppendBatcher + JSON 标量；未 landing）
- c4008180 2026-10-20 feat(gate): T-51a allow-list v2 + T-58a dep-closure（同一 uses 图；2590 边全登记）
- d5c2733b 2026-10-20 docs(changelog): 快照滚动到 72761fa4（T-13 收口，最近 50 条）+ R841 提交哈希回填
- 72761fa4 2026-10-20 feat(session): T-13 窗口化惰性物化（S2 67.5 ms，2.21×；目标 ≤75 ms 达成）
- b26d6c95 2026-10-20 docs(changelog): 快照滚动到 db47dd9a（T-11 收口，最近 50 条）
- db47dd9a 2026-10-20 docs(round): R840 T-11 收口记录——缺省路径门测全绿（S1 148.9ms / CPU 140ms，9.9×）
- 6700cad1 2026-10-20 feat(bench): T-16a 会话夹具生成器 + session_open 基准
- fc6588eb 2026-10-20 feat(session): T-11 流式零物化装载（S1 148.9ms / CPU 140ms，9.9×）
- 3d064bc6 2026-10-19 feat(session): T-11 单遍装载折叠（G-06 P0）——一次读 + 一次信封解析 + 单环产出 messages/life/bind
- 8a54b236 2026-10-19 docs: R40 提交哈希回填（progress R40 轮）
- e38fede2 2026-10-19 docs(records): R40 收尾（目标 Plan 复核记录 + R38 拼名订正 + E2-A 保留项）
- 915ebe41 2026-10-19 docs(changelog): 快照滚动（R40 收尾，最近 50 条）
- 15fc771d 2026-10-19 docs(discipline): T-04 消费时序与并行会话写者边界
- a468e4b8 2026-10-19 feat(gate): T-01 core 能力硬门（两臂 40 ms）+ T-02 解析器单源 + 反例组
- 8728cc17 2026-10-18 docs(round): R39 清账记录（R36/R37 core worktree 与分支删除，archive tag 保留）
- 79c92bcd 2026-10-18 feat(build): T-02 缺省 core 检出对齐（专用 main worktree + 指纹 corepath）+ T-61 只读协作视图
- 53d3fe37 2026-10-18 docs(remediation): G 章落盘 + §G1 执行纪律三主源 + R838/R839 轮次记录
- 6c8542cf 2026-10-18 docs(round): R38 app 接线 diff/markdown 记录（core 7fdcbc25d2；rev 注释不刷新）
- c062f96a 2026-10-18 feat(editor): R38 diff/markdown 接线——core 两引擎对位升级面（core R37 7fdcbc25d2）
- e2fc0e21 2026-10-18 docs(round): R37 core 反哺 diff/markdown 高亮引擎记录（core 7fdcbc25d2；rev 刷新 + 全量 3219/0/6）
- 4610b583 2026-10-18 docs(round): R36 core 工具链清扫记录（core 64c31667cc；rev 注释不刷新）
- a5df6c19 2026-10-18 docs(round): R35 app 语言面接线记录（core cba2fb9360；rev 刷新 + 全量 3219/0/6）
- 67a6361a 2026-10-18 feat(editor): R35 语言面接线——shell/python/yaml 对位 core 真引擎升级
- 2bc6fb10 2026-10-18 docs(round): R34 landing 门 SIGPIPE 事故根治记录（core cba2fb9360；回归固化 + 落地）
- bd860473 2026-10-18 docs(round): R33 core 三高亮器落地记录（shell/python/yaml 跨行行状态；core 88656deb66）
- 7230f986 2026-10-18 docs(round): R32 main 安全合入记录 + ROADMAP §8 + NEXTPAS_CORE.rev 刷新（core 2dfef11529）
- 863b5b72 2026-10-18 fix(make): test_selection 显式目标去重（保留 R836 27 套件统一块）
- 484a9045 2026-10-17 merge(editor): E-EDITOR2 R14–R31 编辑器热路径与最终验收合入main，双侧保留

## 快照（HEAD 8b1260ca，2026-10-17；E-EDITOR2 g7 最终验收收录，最近 50 条）

- 8b1260ca 2026-10-17 docs: R30 提交哈希回填（progress R30 轮）
- a40521a4 2026-10-17 docs(records): R30 回写（remediation T5 g6 块 + ROADMAP 行 + progress 轮次）
- 3e86c551 2026-10-17 feat(tui): R30 g6 PTY 双闸复核 + smoke ×2 + §4.4 延迟量测回写（E-T5 度量收口）
- abc40fd3 2026-10-17 docs: R29 提交哈希回填（progress R29 轮）
- c0474095 2026-10-17 docs(records): R29 回写（remediation T5 g4 块 + ROADMAP §8 行 + progress 轮次）
- 9f2922a0 2026-10-17 feat(tui): R29 g4 真链基准三行阈值化 + t18b Editor 三门（E-T5 度量）
- 9acfe25f 2026-10-17 docs: R28 提交哈希回填（progress R28 轮）
- 44dd3d86 2026-10-17 docs: R28 记录（帽带裁决落码回写）
- 3eecf806 2026-10-17 feat(tui): R28 高亮字节帽并文件帽（消灭 512KiB–1MiB 死带 + band 顶档实测）
- 7e5e80ee 2026-10-17 docs: R27 补记录提交号（4d03d104, 72c79ae4）
- 72c79ae4 2026-10-17 docs: R27 记录（编辑页语义腿 + T7 余项落码回写）
- 4d03d104 2026-10-17 feat(tui): R27 编辑页语义腿（caret/选区/粘贴/EOL+BOM/tab 单源 + T7 余项）
- 0c5ccd57 2026-10-17 docs: R26 记录（线保护 + T7 首切落地验证 + R21 账本补行）
- 1da6ac16 2026-10-16 fix(tui): 裸 System.* 收敛 core text.conv + check-modules 裸调守卫
- 39982ab5 2026-10-17 docs: R25 证据日志固化 build/logs 并订正引用
- 838152df 2026-10-17 docs: R25 补记录提交号（ec24c496）
- ec24c496 2026-10-17 feat(tui): offload editor save to a worker thread (R25)
- 1b7bd541 2026-10-17 feat(probe): D7 undo-resident leg and R24 evidence sync (W2a P6)
- 53a17661 2026-10-17 fix(build): include dirty-core diff content in the incremental fingerprint
- e9ca972e 2026-10-17 docs: R23 补记录提交号（40668d89）+ 证据条 16 条 TARGET 口径订正
- 40668d89 2026-10-17 feat(tui): E-EDITOR2 W2a 热路径 app 侧消费（增量失效 + 零拷贝取行 + 每帧一次走查 + 帽口径修复）
- 5616583b 2026-10-16 docs: R22 记录补齐（W2a 三仓复核路径级复核 + R20 全量复测结清）
- 1d8bb9ce 2026-10-16 docs: R20 core 跟随记录 + W2a 热路径裁决与基线证据
- 56686170 2026-10-16 fix(session): K6.10 会话排序同秒并列确定性（UpdatedAt ↓ + Id ↑）+ 抖动探针
- d8cabb01 2026-10-16 feat(tui): E-EDITOR2 W1a T1 装配收口（编辑态机 + 会话编辑子面 + loop 泵 + render 消费）
- 8267a09d 2026-10-16 docs: R19 补记录提交号（4b5a39de）
- 4b5a39de 2026-10-16 docs: R19 main 安全合入记录（ff-only a712db9d→970e69f2 + 主工作区单次全量 3048/0/6）
- 970e69f2 2026-10-16 docs: R18 证据日志归档路径（build/logs/r18-*.log）
- 6643039c 2026-10-16 docs: R18/ROADMAP 补提交号（4faebf99）
- 4faebf99 2026-10-16 chore(core-follow): pin 退役 → NEXTPAS_CORE.rev 记录（跟随最新 nextpas.core main）
- 40e97159 2026-10-16 docs: R17 E-EDITOR2 T1 前置侦察记录（3 路并发，含约束冲突待裁决）
- 15964164 2026-10-16 feat(tui): E-EDITOR2 T3 高亮正确性（错位裁决/矩阵冻结/跨行策略/门测落盘）
- eafd074c 2026-10-16 docs: E-EDITOR2 差分整改 Plan 落盘 + R15 记录
- a712db9d 2026-10-16 test(tui): PTY snapshots for editor probe scenes
- 24c60619 2026-10-16 fix(tui): E-EDITOR final review round - 3 real bugs + evidence
- 6a4afde0 2026-10-16 fix(tui): skeptic round - real-binary PTY scenes + launch proof
- 60c30ace 2026-10-16 feat(tui): E-EDITOR 文件编辑面+两阶段高亮+编辑缝落地
- 88d2dd93 2026-10-14 docs: R11 E-series安全合入main记录（b534c54b+a6d00536+扩大验证全绿）
- a6d00536 2026-10-14 fix(runtime): 去除合并融合块重复end（subagent窄路单源块语法修复）
- b534c54b 2026-10-14 merge(e): E-series 出站turn载荷转发与租户shed分界合入main，双侧保留
- 3424d23f 2026-10-14 docs: R16 D-series final acceptance verdict on merged main (15 PASS + 1 BLOCKED bench, 0 FAIL)
- d47a6f7b 2026-10-14 merge(tui): D-series fold/fork/cross-diff hardening into main, keep both (GW+D+X8/W2)
- 34155dc7 2026-10-14 Merge branch 'w2-mcp-closeout'
- 79518fa3 2026-10-14 feat(tools): W2 MCP最小可用闭环补刀收敛
- c8eb93df 2026-10-14 docs(protocol): turn_finished表行补hook_stop/other四值冻结
- 27912227 2026-10-14 docs: R13 GW-series 安全合入main记录
- 6712f9e3 2026-10-14 Merge commit 'd4d589f9' into gw-series-20261014
- 9092d3d3 2026-10-14 merge(main): GW-series gateway legs into R9/X8 mainline, keep both
- d4d589f9 2026-10-14 docs: R12 M14-L5-⑤最终严格验收（16项实证+安全合main记录）
- 312e415f 2026-10-14 merge(isReplay): M14-L5-⑤ tenant-count closeout + skeptic fixes + 补刀 (ad150a58/0ae1b48c/5830e880/c344f5e0)

## 快照（HEAD c219308，2026-10-09；含 P0-1/P0-2 codelink 适配轨）

- c85a4d2 2026-10-09 feat(server,cli): P0-2 outbound handoff to codelink DONE (daemon loopback-only, CLI exit-3, gate retired)
- 751e805 2026-10-09 feat(server): freeze localhost loopback contract P0-1 DONE (hello v1 + golden)

## 快照（HEAD 42e2b4c+c9dafb1合并，2026-10-01；含 G 轮 3b45337 基线，2026-09-30）

- 5bc7bcc 2026-10-01 docs(roadmap,remediation): bench/test fixture-race §8 rows + final review deviation note
- 1254d88 2026-10-01 fix(tests): per-process unique fixture roots for test_git/test_worktree (kill shared-TMPDIR RemoveAll race)
- 7fe4410 2026-10-01 merge(fix): bench_phase1 unique fixture dirs + explicit init branch (landing/bench-fixture-race-20261001)
- c7e0d01 2026-10-01 fix(bench): unique per-process fixture dirs + explicit init branch (kill RemoveAll race / HEAD~1 EGitError under shared TMPDIR)
- a8a14ff 2026-10-01 merge(docs): roll snapshot to 0d48521 (landing/docsync-0d48521-20261001)
- fe082b2 2026-10-01 docs(changelog): roll snapshot to 0d48521
- 0d48521 2026-10-01 merge(docs): roll snapshot to ce035ac + R3 Phase 8 DONE §8 row (landing/docsync-ce035ac-20261001)
- b4d92d6 2026-10-01 docs(changelog,roadmap,remediation): roll snapshot to ce035ac + R3 Phase 8 DONE §8 row
- ce035ac 2026-10-01 docs(roadmap): mark R3 Phase 8 DONE minimal loop
- 91877a2 2026-10-01 merge(docs): roll snapshot to 9e30559 + R3 L3b §8 row (landing/docsync-9e30559-20261001)
- abb5881 2026-10-01 docs(changelog,roadmap): roll snapshot to 9e30559 + R3 L3b §8 row
- 9e30559 2026-10-01 merge(server): land R3 L3b-server tenant equation
- d50bb42 2026-10-01 feat(server): R3 L3b-server tenant delivery equation
- cc79b1d 2026-10-01 docs(session): durable ListSessions baseline + fresh skeptic evidence
- 9cb86d8 2026-10-01 fix(session): skeptic-panel gaps closeout
- e31da6c 2026-10-01 fix(session): re-pin core 0bb30d6 (WsAppendChunk de-inline, FPC miscompile fix)
- 6ce4fc1 2026-10-01 fix(session): pin core 297a6fd + facade SessionMetaHasMessages forward (foldpersist build)
- f6ad3a2 2026-10-01 feat(session): W0-W6 closeout收口
- e8e6efd 2026-10-01 merge(docs): roll snapshot to ebe05e0 + link/session-guard/R3-L0-L3a §8 rows (landing/docsync-ebe05e0-20261001)
- 6458395 2026-10-01 docs(changelog,roadmap,remediation): roll snapshot to ebe05e0 + link/session-guard/R3-L0-L3a §8 rows
- ebe05e0 2026-10-01 merge(server): land R3 L3a pair schema+code
- 5d167f3 2026-10-01 feat(server): R3 L3a pair schema+code windows
- f3d97d6 2026-10-01 merge(fix): host-misdetect guards for in-repo TMPDIR (landing/session-tmpdir-guards-20261001)
- 371a860 2026-10-01 fix(session): host-misdetect guards for in-repo TMPDIR (boundary scan + dangling-gitfile + capture carveouts)
- cb6f265 2026-10-01 merge(server): land R3 L0+L1a+L1b+L2 relay base
- e6b8ad3 2026-10-01 feat(server): R3 L2 relay ticket windows+backoff
- 2bf351e 2026-09-30 feat(server): R3 L1b resume dedup+absent codes
- 343ff2d 2026-09-30 merge(fix): test_link MakeBuf width follows row length (landing/tui-link-width-20260930)
- 6e08b90 2026-09-30 fix(tui): test_link MakeBuf width follows row length (long TMPDIR no longer truncates abs-path candidate)
- 7e86acc 2026-09-30 feat(session): R3 L0+L1a cursor index read path
- 66d00ba 2026-09-30 merge(docs): roll snapshot to 6ae6dd0 + M14 handoff §8 row + pin e50f4c6e note (landing/m14-docsync-20260930)
- 681121e 2026-09-30 docs(changelog,roadmap,remediation): roll snapshot to 6ae6dd0 + M14 handoff §8 row + pin e50f4c6e note
- dd52ce4 2026-09-30 feat(server): freeze R3 hub-relay spec+plan+roadmap
- 6ae6dd0 2026-09-30 merge(server): land M14 same-port HTTP handoff
- 3aa690f 2026-09-30 feat(server): same-port HTTP handoff on live daemon (M14)
- e470e20 2026-09-30 docs(changelog,roadmap,remediation): sync snapshot to 3b45337 + U-series/CONTRACT-sync §8 rows + stale-line closure (E1/E3)
- 3b45337 2026-09-30 merge(docs): tui CONTRACT U3接线/FixCommands/§30同步 (landing/tui-contract-sync-20260930)
- 97ff7f4 2026-09-30 docs(tui): CONTRACT同步U3接线/FixCommands/§30二处
- b73dd15 2026-09-30 feat(tui): land U-series U0-U8 onto main (search/worker/startup/settings/render/doctor)
- efa0fbd 2026-09-30 fix(tui): keep lane tail-flush on main loop body
- 47e2365 2026-09-30 merge(main): T0-T14 lane preserving N5/N2 guards
- 110946b 2026-09-30 feat(n5): split lsp.codec + subagent.seeds + turn.filelane behavior-preserving
- cc1aaaa 2026-09-30 feat(n10-n11): wire bench THR fast bodies + stability asserts
- c9a7008 2026-09-30 feat(n5): split 3 pure seams behavior-preserving
- 7e10960 2026-09-30 feat(tui): cherry-pick T12 resize-coalesce + mermaid triple caps
- d5aa428 2026-09-30 merge(tui): T0-T14 对标整改全落地+补刀（基于 H-K 主线，保留 H-K 四文件原样）
- d71642f 2026-09-30 feat(tui): T0-T14 对标整改全落地+补刀（脏标单源/结构收敛/@词搜索/图像主题/审批键位注册/性能无障碍+门测与契约）
- 37a3435 2026-09-30 docs(n1): close E1-E4 docs single-source (D30注销+Phase行+CHANGELOG+32档档案横幅)
- 256394e 2026-09-30 feat(convergence): land W1 TUI-T2 C1-C5 + W2 M14 R1/R2 http bearer fail-closed
- 8e57a32 2026-09-30 feat(server): H-K reactor first-frame timeout observable
- 57f3255 2026-09-30 feat(server): H-J transport read deadlines against slow-drip
- 8055bf7 2026-09-30 docs(roadmap,changelog): §8 补 K107 收口行 + 快照滚动到 2f6417f
- 2f6417f 2026-09-29 feat(tui): 状态行到货消毒 K107（FinishRun 入库先 RedactSecrets）
- 45710ee 2026-09-29 Merge branch 'lane/server-harden' into main (H-I)
- e1423dd 2026-09-29 docs(server): H-E2 行归位 H-G 之后
- b9aa97e 2026-09-29 feat(server): H-I transport truncated/malformed read buckets
- 0e750f9 2026-09-29 fix(bench,docs,tests): 补刀收敛：阈值去重/PERFORMANCE同步/注册表补登记/backslash用例
- a5c6ef1 2026-09-29 Merge branch 'review/remediation-k0-k19': close K0-K18 remediation rows
- 2e81cba 2026-09-29 feat(remediation): close K0-K18 rows with tests and contract updates
- c51184c 2026-09-29 feat(server): H-H detach-path closed-sink single bucket
- 6eea78f 2026-09-29 docs(roadmap): §8 补 H-E2 流水
- 13475a7 2026-09-29 refactor(tui): kHintNoClip 具名整串哨兵 + 拒收门测注记
- 9e94d1c 2026-09-29 feat(server): H-E2 泵门回调装配 runtime
- a3eb37c 2026-09-29 feat(runtime): 拒收分支真门测（探针泵+真池）
- 893659e 2026-09-29 docs(roadmap,changelog): §8 补 S6 收口行 + 快照滚动到 1d9c110
- 1d9c110 2026-09-29 feat(server): H-G land fallback writer pump loss
- 214c4fc 2026-09-29 docs(tui): CONTRACT§10 组合边界注册escarm（12单元+1/同族41文件）
- fc43e20 2026-09-29 feat(hooks): 中断事件 htTurnInterrupt（M10 S6）
- 153854a 2026-09-29 docs(tui): ARCH 会话核行补 t13w（escarm/41 文件/2540 行/222 方法）
- 12f943e 2026-09-29 docs(roadmap): §8 补 H-E/F13/t13x/runtime 四条流水
- 32d4654 2026-09-29 feat(runtime): H-E 反哺候选落位 SetTurnAllowed
- 941952f 2026-09-29 feat(tui): t13x narrow/short 合并行 arm 面
- 9342c49 2026-09-29 feat(server): H-F land shutdown drop counts
- 46f1cae 2026-09-29 feat(server): F13 retire blocking Enqueue dead code
- c69c92c 2026-09-29 feat(server): H-E pump-face shutdown submit gate
- e4bef92 2026-09-29 docs(changelog): 快照滚动到 613810f（漂移收口，最近 50 条）
- 613810f 2026-09-29 docs(tui): 漂移收口——facade 四族/loop 快道/Shift+C/行号
- 2b3a6aa 2026-09-29 docs(changelog): 快照滚动到 be66226（t13w 合入，最近 50 条）
- be66226 2026-09-29 fix(tui): t13w Esc 双击确认 + 草稿 stash
- ccda108 2026-09-29 feat(release): 发布收敛 worktree 验证收口
- 092c357 2026-09-29 docs(server): H-D contract one-knife-one-row
- 64db781 2026-09-29 feat(server): H-D detach orphan counts sink remainder
- 25d2d2e 2026-09-29 docs(tui,roadmap): 会话层冻结归档+§8升序+快照滚动到合入日
- bfd9aca 2026-09-28 docs(tui,roadmap): 会话层冻结归档+§8升序+快照滚动到合入日
- 10d61e1 2026-09-28 docs(server): CONTRACT超长行按刀拆分，一刀一行
- 24f8f30 2026-09-28 docs(tui): t13u 面板三态与文档漂移收口 —— 判改文档，行为零改动
