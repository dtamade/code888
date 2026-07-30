# provider ARCHITECTURE.md

> code888/provider — 大模型供应商架构总览（Phase 0）

## 1. 模块位置

五平面总图（本模块标注）：

```
┌─────────────────────────────────────────────────────────┐
│ 1. Surfaces (cli / tui / headless / server)              │
│    ↓  不直连 LLM                                         │
├─────────────────────────────────────────────────────────┤
│ 2. Runtime (Agent 状态机)                                │
│    ↓  Inferring：调用 ChatCompletion                     │
├─────────────────────────────────────────────────────────┤
│ 3. Session · Hooks · Tools · Workspace · [Provider] · Config │
│    config 注入 Key/URL；Provider 唯一出站 LLM 桥梁       │
│    ↓                                                     │
├─────────────────────────────────────────────────────────┤
│ 4. Protocol (TLLMMessage / ToolSpec / Part / Event …)    │
│    ↓                                                     │
├─────────────────────────────────────────────────────────┤
│ 5. nextpas.core.* (http HTTP/2, json, stream, …)         │
└─────────────────────────────────────────────────────────┘
```

文字链：

```
Surfaces → Runtime → Provider（本模块）→ Protocol 类型
                         ↓
                   nextpas.core.http → 外部 LLM API
                         ↑
                      config（名称 + 密钥 + BaseURL）
```

**核心原则**：单一接口（`TLLMProvider` = LLM 语义通讯门面，D18）；密钥不存储；传输唯一走 `nextpas.core.http`；**禁止** code888 第二套 HttpClient；通信传输层不感知供应商业务细节。

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 统一接口 | 全部供应商实现 `TLLMProvider` |
| 注册分发 | 名称 → 工厂 → 实例 |
| 流式补全 | `ChatCompletion` → `TStream` |
| 模型发现 | `GetModels` |
| 配置注入 | `SetAPIKey` / `SetBaseURL`（内存） |
| 协议映射 | 请求/响应与 protocol 类型对齐 |
| 错误归一 | core 错误 + `TLLMError` 类 |

**禁止列表**：

| 禁止 | 原因 |
|------|------|
| 持久化 API Key | CONTRACT / 设计：密钥由 config 管理 |
| 直连平台 HTTP 库 | 必须 nextpas.core.http |
| 公开 code888 通用 HttpClient / Get·Post | D18 / bridge §4.1；与 core `IHttpClient` 双源 |
| runtime 注入 HttpClient 代替 `TLLMProvider` | 泄漏传输、破坏语义通道 |
| 直接 fs / git / chdir | 跨平面 |
| 在 provider 执行工具 | 属 tools；Phase 0 不在此做工具调用实现 |
| 上层绕过接口认具体 vendor | 破坏单一接口不变量 |
| 通信层写死某 vendor 字段当唯一路径 | 「通信层不感知具体供应商细节」 |

## 3. 核心类型

### 3.1 CONTRACT 接口

```pascal
type
  TLLMProvider = interface
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(
      const Messages: TArray<TLLMMessage>;
      Tools: TArray<TLLMToolSpec>
    ): TStream;
    function GetModels: TArray<TLLMModel>;
  end;
```

### 3.2 注册表（架构）

```pascal
TProviderRegistry = class
  procedure Register(Name: string; Factory: TProviderFactory);
  function Resolve(Name: string): TLLMProvider;
end;
```

### 3.3 角色一览

| 符号 | 架构角色 | 消费者 |
|------|----------|--------|
| `TLLMProvider` | 供应商门面 | runtime |
| `TProviderRegistry` | 名称解析 | 启动/配置刷新路径 |
| `TLLMMessage` | 入站消息 | runtime 组装 |
| `TLLMToolSpec` | 工具声明传给模型 | runtime / tools 声明 |
| `TStream` | 出站流 | runtime 转 Part |
| `TLLMModel` | 模型元数据 | UI / 选择器 |
| `TLLMError` | 归一错误 | 调用方恢复 |

## 4. 数据流

```mermaid
flowchart TD
    A[config: 名称/Key/URL] --> B[Registry.Resolve]
    B --> C[TLLMProvider]
    C --> D[SetAPIKey / SetBaseURL]
    E[runtime Inferring] --> F[ChatCompletion messages tools]
    F --> G[nextpas.core.http HTTP/2]
    G --> H[外部 LLM]
    H --> G
    G --> I[TStream chunks]
    I --> J[映射 protocol Part]
    J --> E
```

### 4.1 调用时序

```mermaid
sequenceDiagram
    participant Cfg as config
    participant RT as runtime
    participant Reg as Registry
    participant P as TLLMProvider
    participant HTTP as nextpas.core.http
    participant LLM as 外部 LLM

    Cfg->>Reg: 名称
    Reg->>P: Resolve → 实例
    Cfg->>P: SetAPIKey / SetBaseURL
    RT->>P: ChatCompletion(messages, tools)
    P->>HTTP: POST 流式（HTTP/2）
    HTTP->>LLM: 请求
    loop chunk
        LLM-->>HTTP: SSE/流式体
        HTTP-->>P: 数据
        P-->>RT: 经 TStream 可读
    end
    RT->>RT: chunk → Part → 状态推进
```

### 4.2 解析流程

```mermaid
flowchart LR
    A[default_provider 名] --> B{已 Register?}
    B -->|是| C[Factory → TLLMProvider]
    B -->|否| D[明确错误 未注册]
    C --> E[注入 Key/URL]
    E --> F[可 ChatCompletion]
```

### 4.3 流中断与错误

```
Streaming 中网络断开 / 畸形 JSON / HTTP 4xx/5xx
  → 映射 TLLMError（或 core 错误包装）
  → 实例可回到 Configured（可恢复）
  → 不要求销毁 Registry
```

## 5. 邻模块交界

| 邻模块 | 方向 | 交互 | 说明 |
|--------|------|------|------|
| `runtime` | ← 被调用 | `ChatCompletion` / 读流 | 主消费者 |
| `config` | ← 配置 | 名 / Key / URL | 只读配置，provider 不写 TOML |
| `protocol` | → 类型 | Message/Part/Tool 语义 | 输入输出对齐 |
| `session` | 间接 | 历史轨 | 不直接依赖 session 模块实现 |
| `tools` | 规格传入 | `TLLMToolSpec[]` | 不执行工具 |
| `hooks` | 无直接 | — | 观测在 runtime 侧 |
| `nextpas.core.http` | → 网络 | HTTP/2 | 唯一正式出站 |
| Surfaces | 禁止直连 | — | 必须经 runtime/provider |

### 5.1 依赖方向

```
config ──→ provider ──→ runtime（被调）
              ↑
           protocol
              ↑
        nextpas.core.http
```

- provider **允许依赖**：`protocol`（registry）；HTTP 在 core
- provider **被** runtime 调用；被 config 数据注入
- provider **禁止**反向依赖 runtime/session/tools/cli 实现
- 依赖只朝内

## 6. 状态机（供应商实例生命周期）

provider 模块整体不是 Agent 状态机；**单个 `TLLMProvider` 实例**有配置/流式生命周期：

```mermaid
stateDiagram-v2
    [*] --> Uninitialized : Register/Factory 创建
    Uninitialized --> Configured : SetAPIKey + 有效 SetBaseURL（若需要）
    Configured --> Streaming : ChatCompletion 开始
    Streaming --> Configured : 流正常结束
    Streaming --> Error : 流错误 / HTTP 错误 / 解析错误
    Configured --> Error : 调用时发现无效配置
    Error --> Configured : 重新注入或重试成功路径
    Error --> Streaming : 恢复后再次 ChatCompletion
```

| 状态 | 含义 |
|------|------|
| Uninitialized | 未注入必要密钥/端点 |
| Configured | 可接受 `ChatCompletion` / `GetModels` |
| Streaming | 正在出站流式读 |
| Error | 可诊断失败；应可恢复而不必丢 Registry |

**GetModels**：通常在 Configured 下调用；失败进入 Error 或返回错误结果（实现选一种并门测固定）。

## 7. 不变量

### 7.1 接口与注册

1. **单一接口**：所有供应商经 `TLLMProvider`（CONTRACT）；此即 LLM 出站语义通道（D18），非 HttpClient
2. **注册可解析**：Resolve 已知名得实例；未知名明确失败
3. **同名注册行为确定**：覆盖或拒绝，禁止歧义双实例

### 7.2 密钥与配置

4. **不管理密钥持久化**：只 `SetAPIKey` 注入
5. **可重复 Set\***：后写覆盖前写，不崩溃
6. **未初始化调用失败**：缺 Key 等不得返回垃圾流装成功

### 7.3 通信与类型

7. **HTTP 只走 core**：禁止正式路径直连平台 HTTP 库
8. **无 code888 公开 HttpClient**（D18）：对上仅 `TLLMProvider`；实现内才碰 `IHttpClient`
9. **通信层不感知 vendor 业务**：只认协议请求/响应
10. **类型来自 protocol 约定**：消息/工具/Part 映射清晰
11. **流式可读**：成功路径 `TStream` 非 nil 且可至 Eof 或明确错误

### 7.4 职责边界

12. **ChatCompletion 无外部业务副作用**：不改 workspace、不执行工具  
13. **工具执行不在本模块**（D28 Phase2 仍无工具闭环）  
14. **反哺**：通用 HTTP 进 `nextpas.core`；无 code888 平行客户端  
15. **改前读 CONTRACT** + bridge §4.1  
16. **D28**：OpenAI 兼容 + Claude 双实现；vendor 内解析流；runtime 不见 raw SSE  

### 7.5 可测性

17. 默认 gate 用 **mock HTTP**；公网可选关闭  
18. 错误码可区分：未初始化 / 配置 / 认证 / 服务端 / 流 / 解析 / 未注册  
19. Error → Configured 恢复可测  
20. TC-D22 桩 + TC-D28 mock 双 vendor 见 focused-gate  

### 7.6 可测对照

| 不变量 | TC 前缀 |
|--------|---------|
| 单一接口 / 符号 | TC-COMPILE |
| Register/Resolve | TC-FUNC |
| 流式 / GetModels | TC-FUNC |
| Fake/Replay | TC-D22 |
| OpenAI+Claude mock 流式 | TC-D28 |
| 空消息 / 重复 Set | TC-EDGE |
| 未初始化 / HTTP 错误 | TC-ERR |
| 不存密钥 / core HTTP / 无第二套 HttpClient | TC-INV / TC-DEP |
| 依赖朝内 | TC-DEP |

---

本文件作为 provider 层架构文档。公开 API 与不变量以 [CONTRACT.md](CONTRACT.md) 为准（含 **D28**）。
