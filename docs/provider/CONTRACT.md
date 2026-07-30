# code888/provider — 大模型供应商契约（Phase 0）

> 本契约定义 provider 模块的公开 API 和不变量，所有实现必须严格遵守。  
> 出站分层总则见 [`../nextpas-core-bridge.md`](../nextpas-core-bridge.md) **§4.1** 与决策 **D18**。

## 1. 模块职责

抽象各个大模型供应商（OpenAI / Claude / Gemini / DeepSeek / Moonshot 等），提供统一的聊天补全和流式接口。

**定位**：`TLLMProvider` 是 code888 对大模型的**唯一语义通讯门面**（agent 出站通道之一）。  
它**不是**通用 HTTP 客户端；通用 HTTP 仅存在于 `nextpas.core.http`（如 `IHttpClient`）。

## 2. 核心接口（Contract）

```pascal
type
  TLLMProvider = interface
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: TArray<TLLMMessage>; Tools: TArray<TLLMToolSpec>): TStream;
    function GetModels: TArray<TLLMModel>;
  end;
```

| 方法 | 契约要点 |
|------|----------|
| `SetAPIKey` | 仅注入内存；**不**持久化、不写配置文件 |
| `SetBaseURL` | 覆盖默认端点（私有部署 / 网关） |
| `ChatCompletion` | 返回可流式消费的流；消息/工具规格对齐 protocol 约定 |
| `GetModels` | 返回当前供应商可见模型列表 |

**上层（runtime）**只依赖本接口，**禁止**依赖 HTTP 类型。

**实现形态（钉死）**：

```text
TLLMProvider
  └── 自写协议适配器（OpenAI 兼容 / Anthropic Messages / …）
        └── nextpas.core.http + nextpas.core.json
```

- **没有**可用的 Pascal「厂商 SDK」可 uses；协议 **全部自写**。  
- 协议登记与优先级见 [`../plans/vendor-protocols.md`](../plans/vendor-protocols.md)。

## 3. 通信层约定

### 3.1 唯一 HTTP 管道 = nextpas.core.http

- 适配器 **内部** `uses nextpas.core.http`（+ json）  
- 读响应 body / 流，**自写** SSE 或厂商帧解析 → Part/delta  
- 错误：core 传输错误 + provider **LLM 语义错误**  

### 3.2 禁止

- code888 公开第二套 HttpClient  
- runtime 注入 HttpClient 代替 `TLLMProvider`  
- **任何**平台 HTTP 库或「官方 SDK」作为正式路径  
- 缺口 → **反哺 core.http**（如 SSE 客户端读），不旁路  

### 3.3 通信层与供应商的边界

- **通信层（core.http）**：只认请求/响应/流/超时/取消；**不感知** OpenAI vs Claude 业务字段
- **供应商实现（本模块）**：负责 URL、头、JSON 体、SSE/流式帧解析、映射到 `TLLMMessage` / 流 chunk
- **可选后期**共享装配（代理、默认超时、脱敏日志、Cancel↔Turn）：可抽 **策略/工厂**（见 bridge §4.1 `transport`），产出的仍是 **core 的 `IHttpClient`**，**不**新增 code888 HTTP 协议接口  
  Phase 0–2：**YAGNI**——实现内直接 `NewHttpClient` 即可

### 3.4 谁可以碰 HTTP

| 模块 | 对 `nextpas.core.http` |
|------|-------------------------|
| `provider` 实现 | **允许**（私有） |
| `runtime` / `session` / `cli` / `tui` | **禁止**直连；只调 `TLLMProvider` |
| `tools` | 仅当 Tool 语义需要上网时**实现内**允许；不经 provider 伪装成 LLM |

## 4. 不变量

1. 所有供应商必须实现同一个 `TLLMProvider`；上层只认此接口。  
2. 通信**传输**不感知具体供应商业务细节（只认 HTTP/流协议）。  
3. 密钥不由 provider 持久化。  
4. 正式 LLM 出站唯一管道：`nextpas.core.http`。  
5. 不存在 code888 公开通用 HttpClient API（D18）。  
6. 任何通用 HTTP 能力若在 `nextpas.core` 更合适，必须反哺。

## 5. 测试桩与空转（D22）

正式认可下列 **`TLLMProvider` 实现**（名称可微调，职责冻结），用于 focused-gate 与 Phase 1 空转：

| 桩 | 行为 |
|----|------|
| **FakeProvider** | 不访问网络；按脚本/固定序列产出流式 chunk（文本 Part 或约定字节帧） |
| **ReplayProvider** | 不访问网络；从测试夹具（jsonl/固定文件）重放 chunk 或已录制补全 |

不变量：

1. 二者必须实现完整 `TLLMProvider` 四方法（`GetModels` 可返回固定列表）。  
2. **禁止**门测或 CI 默认路径依赖真实 LLM API / 外网。  
3. 可注册进同一 `Register`/`Resolve` 表（如名 `fake` / `replay`）。  
4. 流式最小约定：`ChatCompletion` 返回的流最终可 EOF；中断可映射为可测错误（与正式供应商错误分层一致）。  
5. 真供应商仍走 `nextpas.core.http`（D18）；桩 **不**替代生产 HTTP 管道要求。

## 6. 真供应商与流式（D28，Phase 2）

### 6.1 Phase 2 必达实现

| 注册名（示意） | 协议面 | 说明 |
|----------------|--------|------|
| **openai**（或 `openai_compat`） | OpenAI **Chat Completions** + **SSE** 流式 | 可对接官方与多数兼容网关（`SetBaseURL`） |
| **claude** | Anthropic **Messages** API + 官方流式事件 | 独立实现；**不得**假装成 OpenAI 路径糊弄 |

二者均：

- 实现完整 `TLLMProvider`  
- **仅**经 `nextpas.core.http` 出站（HTTP/2 按 core 能力）  
- Key 仅 `SetAPIKey` 内存注入；来源 config/环境，**不**落盘在 provider  

Gemini / DeepSeek / Moonshot 等：**目录可预留**，非 Phase 2 必达。

### 6.2 流式边界（对上形状）

```text
Vendor SSE/帧 ──(provider 内解析)──► 增量 text/thinking/… delta 或 Part 片段
                                              │
                                              ▼
                                    可流式消费的抽象（TStream 或等价）
                                              │
                                              ▼
                         runtime 组装 assistant Message + session.AppendEvent
```

**冻结：**

1. **供应商内**解析 SSE/厂商帧；映射到 protocol 语义（`text` 必达；`thinking` 若厂商提供则映射；`tool_use` 可出现在流中但 **执行** 仍属 tools / Phase 3+）。  
2. **runtime 不**解析 raw SSE；**不** uses 任何厂商库（本就不存在可依赖的 SDK）。  
3. **禁止**把 raw bytes 流直接交给 runtime 当协议（避免 D18 泄漏）。  
4. 取消：协作取消经 core.http 取消令牌 / 中断读；映射为可恢复或 Failed（与 runtime Cancel 对齐）。  
5. Phase 2 目标：**无工具 chat** 真流式；工具调用闭环不阻塞 Phase 2 完成定义。  

### 6.3 错误分层

| 层 | 例 |
|----|-----|
| core.http | 超时、连接复位、TLS |
| provider LLM | 401、429、上下文超长、厂商 JSON 畸形 |
| runtime | 未 Bind、状态机拒绝 |

## 7. 开发约定

- 改动前必须先读本契约与 [`../nextpas-core-bridge.md`](../nextpas-core-bridge.md) §4.1。  
- 补丁只能在现有模块里加字段/方法，绝不跨模块塞逻辑。  
- Phase 0/1：桩 + 接口；**Phase 2**：OpenAI 兼容 + Claude 真流式（D28）。  
- **工具执行**在 `tools` 模块；本层可传 tool spec 供模型声明。  
- 新增供应商：实现 `TLLMProvider` + 注册表项；不得引入平行传输栈。  
- Phase 1 空转：runtime 可只绑 `FakeProvider` / `ReplayProvider`。

## 8. 相关文档

| 文档 | 说明 |
|------|------|
| [README.md](README.md) | 导航与用法 |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 数据流与邻接 |
| [tests/focused-gate.md](tests/focused-gate.md) | 单元门（真网用例默认 off） |
| [../nextpas-core-bridge.md](../nextpas-core-bridge.md) | core 路径、出站通道、反哺 |
| [../protocol/CONTRACT.md](../protocol/CONTRACT.md) | Part / Message |
| [../design-conventions.md](../design-conventions.md) | D18 / D22 / **D28** |

---

本契约作为 Phase 0 稳定锚点；D28 约束 Phase 2 实现范围。
