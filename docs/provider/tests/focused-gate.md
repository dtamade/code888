# focused-gate.md

> code888/provider — 单元门测试（Phase 0）

## 目标

验证 [CONTRACT.md](../CONTRACT.md) 中 `TLLMProvider` 与通信层约定，以及 [ARCHITECTURE.md](../ARCHITECTURE.md) 边界；覆盖 **D18 / D22 / D28**。

本门确保：

- `TLLMProvider` / `ILLMCompletion` / Registry 可编译、可 mock
- **入站** `protocol.TMessage` / `TToolSpec`；**出站** `TStreamDelta`（**禁止**公开 raw body 当协议）  
- **禁止** `uses Classes` / `SysUtils` / RTL `TStream`；字节流仅 **`nextpas.core.io.IStream`**
- Fake/Replay 与真适配器同一 completion 形状（D22）
- **Phase2**：OpenAI 兼容 + Claude 在 **mock HTTP** 下可流式（D28）
- vendor **内**解析 SSE；runtime **不**见 raw SSE
- `ELLMError` 分层；**默认不依赖**公网 LLM

## 前置条件

- 编译工具链可用
- `code888.provider*` 可编译；**protocol CONTRACT 流式面**可用
- **默认全部用例走 mock HTTP**
- 不读写真实用户密钥文件；CI 默认不访问公网 LLM
- 已阅读 provider CONTRACT（ILLMCompletion）+ protocol StreamDelta + ARCH §3 对照
- 建议入口：`make test-provider`（规划名）

> **实现债：** P1 代码若仍返回 `TStream` 字符串，须在 M1/M3 对齐本文档；门测以**文档契约**为准。

**TC-DOC-MAP-001**：映射附录

| 输入 | 预期 |
|------|------|
| `docs/provider/mappings/openai-compat.md` | 存在；含请求映射、SSE、tool index 拼装、finish/usage |
| `docs/provider/mappings/anthropic-messages.md` | 存在；含 system 抽离、tool_result 轮次、content_block 流 |
| CONTRACT 链接 | 指向上述附录 |

**TC-DOC-MAP-002**：StreamDelta 义务

| 输入 | 预期 |
|------|------|
| 文档 | 适配器必须发 tool_use_start/delta/end 生命周期；message_end 带 FinishReason；Usage 尽力 |

---

## 1. 编译测试

**TC-COMPILE-001**：provider 模块编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.provider` 及相关 unit | 成功，无错误 |

**TC-COMPILE-002**：`TLLMProvider` 四方法 + ILLMCompletion 符号

| 输入 | 预期 |
|------|------|
| 公开接口 | `ChatCompletion` 返回 **ILLMCompletion**，**非**公开 raw body 流 |
| uses 审查 | 无 `Classes`/`SysUtils`；无 RTL `TStream`；缓冲用 `nextpas.core.io` |
| 方法 | `NextDelta` / `Cancel` 存在 |
| 消息类型 | 参数为 protocol `TMessage` / `TToolSpec`（无平行 TLLMMessage 权威） |

**TC-COMPILE-002b**（历史占位）：四方法符号

| 输入 | 预期 |
|------|------|
| `SetAPIKey`、`SetBaseURL`、`ChatCompletion`、`GetModels` | 均可解析，与 CONTRACT 一致 |

**TC-COMPILE-003**：注册表符号

| 输入 | 预期 |
|------|------|
| `Register` / `Resolve`（或等价） | 可解析 |

**TC-COMPILE-004**：无平台 HTTP 库作为正式 uses

| 输入 | 预期 |
|------|------|
| 审查 provider 实现 uses | 正式路径不直接依赖 fphttpclient/Indy 等替代 core |

**TC-COMPILE-005**：无上层业务硬依赖

| 输入 | 预期 |
|------|------|
| uses 图 | 不硬依赖 runtime/session/tools 实现 unit 作为 provider 核心环 |

---

## 2. 核心功能测试

**TC-FUNC-001**：Register 后 Resolve

| 输入 | 预期 |
|------|------|
| `Register('mock', Factory)` → `Resolve('mock')` | 非 nil 的 `TLLMProvider` |

**TC-FUNC-002**：SetAPIKey / SetBaseURL

| 输入 | 预期 |
|------|------|
| mock 上设置 Key 与 URL | 无异常；后续调用使用新值 |

**TC-FUNC-003**：ChatCompletion 返回可读流

| 输入 | 预期 |
|------|------|
| 合法 messages，mock 返回至少 1 chunk | `TStream` 非 nil；可读至结束；chunk 计数 ≥ 1 |

**TC-FUNC-004**：GetModels 非空

| 输入 | 预期 |
|------|------|
| 已配置 mock | 返回长度 ≥ 1；模型名非空 |

**TC-FUNC-005**：带 Tools 参数的 ChatCompletion

| 输入 | 预期 |
|------|------|
| messages + 非空 `TLLMToolSpec[]` | 返回非 nil 流；请求路径可观察到 tool spec 被传递（mock 断言） |

**TC-DOMAIN-001**：单一接口多态

| 输入 | 预期 |
|------|------|
| 两个 mock vendor 均实现 `TLLMProvider` | 上层仅通过接口调用，行为均可测 |

**TC-DOMAIN-002**：流式 chunk 顺序

| 输入 | 预期 |
|------|------|
| mock 依次推 'A','B','C' | 读取顺序 A→B→C |

**TC-DOMAIN-003**：HTTP 经 core 替身

| 输入 | 预期 |
|------|------|
| 统计 core HTTP 替身调用次数 | ChatCompletion 至少 1 次出站经替身 |

---

## 3. 边界测试

**TC-EDGE-001**：空 messages

| 输入 | 预期 |
|------|------|
| `Messages = []` | 明确错误或错误流；**不崩溃**；不返回「成功空内容装完成」若契约要求拒绝 |

**TC-EDGE-002**：重复 SetAPIKey

| 输入 | 预期 |
|------|------|
| 先 sk-first 后 sk-second | 不抛；后值生效（mock 可见） |

**TC-EDGE-003**：重复 SetBaseURL

| 输入 | 预期 |
|------|------|
| 两次不同 URL | 不抛；后值生效 |

**TC-EDGE-004**：Resolve 未注册名

| 输入 | 预期 |
|------|------|
| `Resolve('nonexistent')` | 明确错误（异常/Result）；禁止静默 nil 当成功 |

**TC-EDGE-005**：同名重复 Register

| 输入 | 预期 |
|------|------|
| 同名注册两次不同 Factory | 行为确定：覆盖 **或** 拒绝；禁止歧义 |

**TC-EDGE-006**：超长 message 内容（模拟）

| 输入 | 预期 |
|------|------|
| 单条极大 content | 不崩溃；成功送出或明确限制错误 |

**TC-EDGE-007**：Tools 空数组 vs 省略

| 输入 | 预期 |
|------|------|
| `Tools = []` | 与无工具调用等价可接受；流式仍可用 |

---

## 4. 错误 / 不变量 / 依赖

### 4.1 错误路径

**TC-ERR-001**：未 SetAPIKey 即 ChatCompletion

| 输入 | 预期 |
|------|------|
| Uninitialized 实例 + 合法 messages | 失败（如 ecUninitialized / 等价）；无垃圾成功流 |

**TC-ERR-002**：无效 BaseURL

| 输入 | 预期 |
|------|------|
| `SetBaseURL('not-a-valid-url')` 后调用 | 配置类错误；非未定义崩溃 |

**TC-ERR-003**：HTTP 500

| 输入 | 预期 |
|------|------|
| mock 返回 500 | 映射服务端错误（如 ecServerError） |

**TC-ERR-004**：HTTP 401

| 输入 | 预期 |
|------|------|
| mock 返回 401 | 映射认证错误（如 ecAuthError） |

**TC-ERR-005**：流中途断开

| 输入 | 预期 |
|------|------|
| mock 在 2 chunk 后截断 | 流错误（如 ecStreamError）；不静默当成功结束 |

**TC-ERR-006**：畸形响应体

| 输入 | 预期 |
|------|------|
| mock body 非合法 JSON/SSE | 解析错误（如 ecParseError） |

**TC-ERR-007**：Error 后恢复

| 输入 | 预期 |
|------|------|
| 先 500 失败，再 mock 200 流式 | 同实例可再次成功 `ChatCompletion` |

**TC-ERR-008**：fallback 拷贝失败（2026-09-11）

| 输入 | 预期 |
|------|------|
| RoundTrip 200 成功 + 无 SSE 块 + 体读半途抛错 | 终端错误（`fallback copy` 带因），绝不 200 空文本成功 |

**TC-ERR-009**：SSE idle 超时（2026-09-11）

| 输入 | 预期 |
|------|------|
| 首块后源头停滞超 `IdleTimeoutMs` | 看门狗先 Finish 定 idle 因再 Cancel 放行 feeder；终端错误带 idle 因，不等 10min 总超时 |

### 4.2 不变量

**TC-INV-001**：密钥不落盘

| 输入 | 预期 |
|------|------|
| SetAPIKey 后扫描写文件 API / 临时目录 | provider 不将 key 写入业务路径或固定密钥文件 |

**TC-INV-002**：ChatCompletion 无 workspace 副作用

| 输入 | 预期 |
|------|------|
| 调用前后 workspace 替身状态 | 无 chdir、无 git、无写项目文件 |

**TC-INV-003**：所有 vendor 经同一接口

| 输入 | 预期 |
|------|------|
| 类型检查 / 注册表 | 解析结果均满足 `TLLMProvider` |

**TC-INV-004**：通信经 core

| 输入 | 预期 |
|------|------|
| 与 TC-DOMAIN-003 / TC-COMPILE-004 一致 | 无旁路真实 socket 直连作为正式实现 |

**TC-INV-005**：无 code888 公开 HttpClient（D18）

| 输入 | 预期 |
|------|------|
| 公开 unit / interface 清单 | 不存在 `ICode888HttpClient`、`THttpClient`（code888 域）等通用 Get/Post 门面；对上仅 `TLLMProvider` |
| runtime 依赖图 | runtime **不** `uses nextpas.core.http`；只依赖 `TLLMProvider` |

**TC-INV-006**：实现内允许 core.http，不导出

| 输入 | 预期 |
|------|------|
| provider 实现 uses | 可出现 `nextpas.core.http`；**不**再 export 为 code888 公开 HTTP API |

### 4.3 依赖

**TC-DEP-001**：允许依赖 protocol

| 验证方式 | 预期 |
|----------|------|
| 模块图 | provider → protocol 符合 registry |

**TC-DEP-002**：禁止依赖 cli/tui 实现

| 验证方式 | 预期 |
|----------|------|
| uses | 无 Surface 反向依赖 |

**TC-DEP-003**：不实现 tools 执行器

| 验证方式 | 预期 |
|----------|------|
| 审查 | 无 ExecuteTool/跑命令主路径；仅传递 tool spec |

**TC-DEP-004**：通用 HTTP 反哺原则门

| 验证方式 | 预期 |
|----------|------|
| 文档/代码审查 | 新增通用 HTTP 能力不复制第二套客户端核心于 provider 长期分叉；缺口反哺 `nextpas.core.http` |

**TC-DEP-005**：禁止平台 HTTP 库正式路径

| 验证方式 | 预期 |
|----------|------|
| uses / 链接审查 | 正式 LLM 出站无 fphttpclient / Indy 等替代 core.http |

**TC-DEP-006**：runtime 不 uses 厂商 SDK / raw SSE 解析

| 验证方式 | 预期 |
|----------|------|
| runtime 模块图 | 无 openai/anthropic SDK；无 SSE 帧解析；只依赖 `TLLMProvider` |

---

## 5. D22 测试桩

**TC-D22-001**：FakeProvider 实现四方法

| 输入 | 预期 |
|------|------|
| Resolve(`fake`) 或直接构造 | `SetAPIKey`/`SetBaseURL`/`ChatCompletion`/`GetModels` 可调用；**无**网络 |

**TC-D22-002**：FakeProvider 流式 EOF

| 输入 | 预期 |
|------|------|
| ChatCompletion | 流可读至 EOF；产出约定文本/Part delta |

**TC-D22-003**：ReplayProvider 夹具重放

| 输入 | 预期 |
|------|------|
| 固定 jsonl/夹具 | 重放顺序稳定；无公网 |

**TC-D22-004**：桩可注册进同一 Registry

| 输入 | 预期 |
|------|------|
| Register(`fake`/`replay`) | Resolve 非 nil 且为 `TLLMProvider` |

---

## 6. D28 真供应商与流式（mock HTTP）

> 下列用例用 **mock** 模拟 OpenAI SSE / Claude 流式事件；**禁止** CI 默认打真网。可选 `INTEGRATION=1` 真网套件不在本 focused-gate 默认矩阵。

**TC-D28-001**：OpenAI 兼容实现注册

| 输入 | 预期 |
|------|------|
| Resolve(`openai` 或 `openai_compat`) | 非 nil；实现 `TLLMProvider` |

**TC-D28-002**：Claude 实现注册

| 输入 | 预期 |
|------|------|
| Resolve(`claude`) | 非 nil；**独立**实现路径（不可仅别名 openai） |

**TC-D28-003**：OpenAI mock SSE → 流式可读

| 输入 | 预期 |
|------|------|
| mock 返回 `data: {...}` SSE 文本 delta | ChatCompletion 流产出增量；最终 EOF；映射为 text 语义 |

**TC-D28-004**：Claude mock 流式事件 → 流式可读

| 输入 | 预期 |
|------|------|
| mock Anthropic 风格 event stream | 流产出增量；EOF；不经 OpenAI URL 糊弄 |

**TC-D28-005**：vendor 内解析，runtime 不见 raw SSE

| 验证方式 | 预期 |
|----------|------|
| 边界审查 / 类型 | provider 输出为抽象流或 Part delta；**无**要求 runtime 解析 `data:` 行 |

**TC-D28-006**：thinking 映射（若 mock 提供）

| 输入 | 预期 |
|------|------|
| 厂商 thinking/reasoning 字段 | 映射 protocol `thinking` Part 或明确忽略策略稳定可测 |

**TC-D28-007**：tool_use 可出现在流中但不执行

| 输入 | 预期 |
|------|------|
| 流含 tool_use | 可暴露为 Part/声明；**无** ExecuteTool；符合 Phase2「无工具 chat」 |

**TC-D28-008**：取消中断 mock 流

| 输入 | 预期 |
|------|------|
| 读流中取消 | 可映射错误或干净结束；不挂死；经 core 取消语义 |

**TC-D28-009**：401/429 分层为 LLM 错误

| 输入 | 预期 |
|------|------|
| mock HTTP 401 / 429 | provider 层可区分鉴权/限流；非笼统 core 传输错误唯一类型 |

**TC-D28-010**：双 vendor 均走 core.http

| 验证方式 | 预期 |
|----------|------|
| 两实现 uses / 注入 | 出站仅 mock 的 `IHttpClient`（或等价）；无平台 HTTP 库 |

**TC-D28-011**：SetBaseURL 对 OpenAI 兼容网关

| 输入 | 预期 |
|------|------|
| 自定义 base | 请求打到 mock 的该 base；密钥头仍注入 |

**TC-D28-012**：密钥仍不落盘（真实现）

| 输入 | 预期 |
|------|------|
| SetAPIKey 后 | 同 TC-INV-001；无写业务密钥文件 |

---

## 错误码参考（实现约定，门测可对齐）

| 错误码 | 含义 | 典型触发 | 相关 TC |
|--------|------|----------|---------|
| `ecUninitialized` | 未配置 | 缺 API Key | TC-ERR-001 |
| `ecInvalidConfig` | 配置无效 | 畸形 URL | TC-ERR-002 |
| `ecAuthError` | 认证失败 | HTTP 401 | TC-ERR-004 |
| `ecServerError` | 服务端错误 | HTTP 5xx | TC-ERR-003 |
| `ecStreamError` | 流中断 | 连接断开 | TC-ERR-005 |
| `ecParseError` | 解析失败 | 畸形 body | TC-ERR-006 |
| `ecNotRegistered` | 未注册 | Resolve 未知名 | TC-EDGE-004 |

---

> **R823 路由未知 provider 拒收文面单源（2026-10-16）**：`test_provider` 225→226（+1 `R823 routing unknown provider single-source`：前缀叶常量全串钉住 + `BindVariant`/`AddLocalModel` 六参两真路同词等值；failing-first 红转绿；wire 零变）。

**现行口径（2026-10-17 合流树实跑）**：`make test-provider` → `test_provider` 237 通过 + `test_mapper_extend` 5 通过（0 失败 0 跳过；2026-10-17 合流树实跑 237/0/0 + 5/0/0，见 round-835-merged-suites.log；`grep -c T.Test(` 237/5 对齐；226/3 为 R823 时点值（round-823-provider.log/round-823-mapper.log）；225 为 R-T1 时点值（round-55-verify.log/round-55-mapper.log）；236/5 为 GW-series 后、R823 前时点值；225 为 R-T1 时点值，214 为 2026-10-09 时点值，212 为 2026-10-06 时点值）。下表 55 为 Phase 0 focused-gate 规范矩阵（TC-* 命名），非 `T.Test(` 注册数；现行 237 含 T2/P0/D4/K69/K70/K74/B8/R3/R4/route/sampling/GW-series/R823 增量，`test_provider.lpr` 注册段可查。

## 测试矩阵

| 测试类别 | 用例 ID | 数量 | 优先级 |
|----------|---------|------|--------|
| 编译 | TC-COMPILE-001…005 | 5 | P0 |
| 核心功能 / 领域 | TC-FUNC-* / TC-DOMAIN-* | 8 | P0 |
| 边界 | TC-EDGE-001…007 | 7 | P1 |
| 错误 / 不变量 / 依赖 | TC-ERR-* / TC-INV-* / TC-DEP-* | 19 | P0/P1 |
| D22 桩 | TC-D22-001…004 | 4 | P0 |
| D28 真流式（mock） | TC-D28-001…012 | 12 | P0（随 Phase2 实现达标） |
| **合计** | — | **55** | — |

## 覆盖对照

| 来源 | 覆盖点 | 对应 TC |
|------|--------|---------|
| CONTRACT §2 | `TLLMProvider` 四方法 | TC-COMPILE-002, TC-FUNC-002…005 |
| CONTRACT §3 | nextpas.core HTTP / 流式 / 无第二套 HttpClient | TC-DOMAIN-003, TC-INV-004…006, TC-COMPILE-004, TC-DEP-005 |
| CONTRACT §5 D22 桩 | Fake/Replay | TC-D22-001…004 |
| CONTRACT §6 D28 | OpenAI+Claude；vendor 内解析；无工具执行 | TC-D28-001…012, TC-DEP-003/006 |
| CONTRACT 不变量 | 同一接口；D18；反哺 | TC-INV-003/005, TC-DOMAIN-001, TC-DEP-004 |
| D18 / bridge §4.1 | 语义通道 vs 传输；runtime 不直连 http | TC-INV-005, TC-DEP-005/006 |
| ARCHITECTURE §2 禁止 | 不存密钥；无 fs/git；无公开 HttpClient | TC-INV-001/002/005, TC-D28-012 |
| ARCHITECTURE §4 | 流式与错误映射 | TC-FUNC-003, TC-ERR-003…006, TC-D28-003/004/009 |
| ARCHITECTURE §6 | Error 可恢复 | TC-ERR-007 |
| ARCHITECTURE §5.1 | 依赖朝内 | TC-COMPILE-005, TC-DEP-001/002 |
| module-registry | provider → protocol | TC-DEP-001 |
| GW-T1..T6 | verdict/hint/预算/遥测/熔断 | GW-T1 +3 + T4 +2 + T5 +3 + T6 +3（`test_provider.lpr`） |

**GW 新增腿指针（Wave3 末合入）：** GW-T1 +3（Gemini 解码/Grok 否决/判定序）+ T4 +2（Q-DIAL 形状）+ T5 +3（hint 编解码/缺席容忍/调度表）+ T6 +3（计数累加/reset/熔断谓词），落 `tests/provider/test_provider.lpr`，2 跳可达（指针→CONTRACT→用例名）。

---

本文件作为 provider 模块 focused gate 规范。桩与 mock 用例为 P0 默认；**OpenAI/Claude 真实现**在 mock 下通过 TC-D28 后方可合入 Phase 2。公网集成测试可选、默认关闭。
