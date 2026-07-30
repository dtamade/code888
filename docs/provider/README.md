# provider/README.md

> code888/provider — 大模型供应商抽象层导航（Phase 0）

## 1. 模块职责

provider 是 code888 与外部大模型之间的**唯一桥梁**。它将 OpenAI / Claude / Gemini / DeepSeek / Moonshot 等 API 差异封装在统一接口之后，使 runtime、session **不感知**供应商细节。

位于五平面第 3 层（Session · Hooks · Tools · Workspace · **Provider** · Config）。

具体职责：

- **统一接口**：所有供应商实现同一 `TLLMProvider`，上层只认接口
- **流式补全**：`ChatCompletion` 返回流，逐 chunk 供 runtime 消费
- **模型发现**：`GetModels` 暴露可用模型列表
- **端点配置**：`SetBaseURL` 支持私有部署与代理网关
- **密钥注入**：`SetAPIKey` 接收密钥；**不负责存储**（密钥生命周期由 config 管理）
- **HTTP 统一**：所有 LLM **传输**走 **nextpas.core.http**；本模块**不**定义公开 HttpClient（D18）
- **语义通讯门面**：runtime 只认 **`TLLMProvider`**
- **测试桩（D22）**：`FakeProvider` / `ReplayProvider` 正式可注册
- **Phase 2 真流式（D28）**：**OpenAI 兼容**与 **Claude** 同为必达；vendor **内**解析 SSE/帧 → Part/delta

**禁止项**：

- 禁止直接读写业务文件系统、直接 git、直接 chdir  
- 禁止在 provider 内持久化 API Key  
- 禁止绕过 `nextpas.core.http`；禁止 code888 公开第二套 HttpClient  
- 禁止 runtime 注入 HttpClient 代替 `TLLMProvider`；禁止 runtime 解析 raw SSE  
- 禁止本模块执行 tools（可传 tool spec；闭环在 tools / Phase 3+）
## 2. 核心概念

### 2.1 TLLMProvider（CONTRACT 核心接口）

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

| 方法 | 作用 |
|------|------|
| `SetAPIKey` | 注入密钥到内存；不落盘 |
| `SetBaseURL` | 覆盖默认端点 |
| `ChatCompletion` | 聊天/补全；返回可流式读取的 `TStream` |
| `GetModels` | 列出模型元数据 |

消息与工具规格类型对齐 protocol 侧 LLM 相关约定（实现阶段与 `TLLMMessage` / protocol `Message`/`Part` 映射）。

### 2.2 供应商注册表

```pascal
// 模块内注册表（架构约定；非 CONTRACT 另发明对外 API）
TProviderRegistry = class
  procedure Register(Name: string; Factory: TProviderFactory);
  function Resolve(Name: string): TLLMProvider;
end;
```

- config 提供供应商**名称**与密钥
- registry 按名解析为 `TLLMProvider` 实例
- 未注册名必须**明确失败**，禁止静默 nil

### 2.3 流式响应

```
ChatCompletion
  → nextpas.core.http 发起 HTTP/2 请求
  → TStream 逐 chunk
  → runtime 转为 protocol.TPart（text / thinking / tool_use …）
  → 推进状态机
```

目标：首 token 延迟可控；中断可映射为明确错误。

### 2.4 通信层（CONTRACT §3 / D18）

```text
runtime ──TLLMProvider──► provider 实现 ──IHttpClient──► nextpas.core.http
                              ▲
                         禁止公开 code888.HttpClient
```

- **唯一传输管道**：`nextpas.core.http`  
- **唯一对上契约**：`TLLMProvider`  
- 错误 = core 网络错误 + LLM 语义错误（401/429 等）  
- 总则：[`../nextpas-core-bridge.md`](../nextpas-core-bridge.md) §4.1  

### 2.5 密钥与配置边界

| 模块 | 职责 |
|------|------|
| config | 持有/加载 TOML 中的 key、model、base URL |
| provider | `SetAPIKey` / `SetBaseURL` 注入；**不存储** |
| runtime | 只调 `TLLMProvider`；**禁止** `uses nextpas.core.http`、不拼供应商私有 HTTP |

### 2.6 测试桩（D22）与真供应商（D28）

| 实现 | 阶段 | 说明 |
|------|------|------|
| FakeProvider / ReplayProvider | Phase 1 / CI | 无公网；见 CONTRACT §5 |
| **openai**（兼容 Chat Completions + SSE） | **Phase 2 必达** | `SetBaseURL` 可接网关 |
| **claude**（Messages + 流式） | **Phase 2 必达** | 独立实现，禁止仅别名 openai |
| 其它厂商 | 后移 | 目录可预留 |

**流式边界（D28）**：

```text
Vendor SSE/帧 ──(provider 内解析)──► Part/delta 流 ──► runtime 拼 Message + AppendEvent
```

runtime **不**解析 `data:` 行；Phase 2 完成定义 = **无工具 chat** 真流式（tool_use 可出现但不执行）。

## 3. 公开入口

与 [CONTRACT.md](CONTRACT.md) 对齐。

| 入口 | 名称 | 说明 |
|------|------|------|
| 接口 | `TLLMProvider` | 唯一供应商抽象 |
| 方法 | `SetAPIKey` | 密钥注入 |
| 方法 | `SetBaseURL` | 端点配置 |
| 方法 | `ChatCompletion` | 流式补全 |
| 方法 | `GetModels` | 模型列表 |
| 注册表 | `Register` / `Resolve` | 名称 → 实现（模块内） |

### 3.1 公开类型速查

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

// 注册表（架构层）
// Register(Name, Factory); Resolve(Name): TLLMProvider
```

完整不变量见 **[CONTRACT.md](CONTRACT.md)**。时序与状态见 **[ARCHITECTURE.md](ARCHITECTURE.md)**。

## 4. 典型用法

### 4.1 解析供应商并流式补全

```pascal
var ProviderName := Get('default_provider');      // 来自 config，如 'openai'
var APIKey := Get('provider.openai.api_key');
var BaseURL := Get('provider.openai.base_url');   // 可选

var Provider := ProviderRegistry.Resolve(ProviderName);
Provider.SetAPIKey(APIKey);
if BaseURL <> '' then
  Provider.SetBaseURL(BaseURL);

var Messages: TArray<TLLMMessage>;
// … 由 runtime/session 组装
var Stream := Provider.ChatCompletion(Messages, []);

while not Stream.Eof do
begin
  var Chunk := Stream.ReadChunk;
  // 映射为 protocol Part，交给 runtime
end;
```

### 4.2 自定义端点（代理 / 私有化）

```pascal
Provider := ProviderRegistry.Resolve('openai');
Provider.SetBaseURL('https://my-proxy.example.com/v1');
Provider.SetAPIKey(APIKey);
```

### 4.3 模型发现

```pascal
var Models := Provider.GetModels;
// 供 TUI/cli 展示；不在此处写配置文件
```

### 4.4 携带 tool spec（传给模型，不在本模块执行）

```pascal
var Tools: TArray<TLLMToolSpec>;
// Tools 来自 tools 模块声明，经 runtime 传入
Stream := Provider.ChatCompletion(Messages, Tools);
// Phase 0：重点是流式补全；工具执行在 tools，不在 provider
```

### 4.5 新增供应商（开发路径）

1. 新增 `code888.provider.<name>.pas`
2. 实现 `TLLMProvider` 四方法
3. `ProviderRegistry.Register('name', @Factory)`
4. 使用 `nextpas.core.http` 发请求
5. 补 focused gate（mock HTTP，不打真实 API）

## 5. 依赖与边界

```
config ──(名称 + Key + URL)──→ provider ──(TStream)──→ runtime
                                   ↑
                            protocol 类型
                                   ↑
                          nextpas.core.http
```

| 邻模块 | 交互 | 说明 |
|--------|------|------|
| `runtime` | 被调用 | Inferring 等状态调用 `ChatCompletion` |
| `session` | 间接 | 消息轨由 runtime 组装后传入 |
| `protocol` | 类型依赖 | 消息/工具/Part 语义 |
| `config` | 配置源 | 名称与密钥；provider 不写回 |
| `tools` | 无执行依赖 | 仅接收 tool spec 传给模型 |
| `nextpas.core` | HTTP | 唯一正式网络路径 |
| `hooks` | 无直接 | 不在 provider 内注册业务钩子主路径 |

**module-registry**：provider 允许依赖 `protocol`；实现内 **core.http + core.json**；truth level = **source-contract**。 
HTTP 能力记在 `nextpas.core.http`（可反哺）。

**禁止**：

- provider → 直接 fs/git
- provider → 持久化密钥
- provider → 实现 tools 执行器
- Surface 绕过 provider 直打 LLM

### 5.1 开发补丁规则

1. 改前读 [CONTRACT.md](CONTRACT.md) 与 [../nextpas-core-bridge.md](../nextpas-core-bridge.md) §4.1
2. 所有供应商同一 `TLLMProvider`（LLM 语义通讯门面，D18）
3. 传输只走 `nextpas.core.http`；**禁止** code888 公开 HttpClient；通用能力反哺 core
4. Phase 0 焦点：基础流式补全，不在此实现工具执行
5. 测试用 mock HTTP，不依赖真实密钥与外网（CI 友好）

## 6. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | `TLLMProvider`、D18、**D22/D28** |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 数据流、生命周期、D28 不变量 |
| [tests/focused-gate.md](tests/focused-gate.md) | 含 **TC-D22 / TC-D28** |
| [../nextpas-core-bridge.md](../nextpas-core-bridge.md) | 出站通道 §4.1、反哺 |
| [../design-conventions.md](../design-conventions.md) | **D1–D28**（D18/D22/D28） |
| [../module-registry.md](../module-registry.md) | 依赖与 truth level |
| [../architecture/overview.md](../architecture/overview.md) | 系统总图 |
| [../config/README.md](../config/README.md) | 密钥与供应商名配置 |
| [../protocol/README.md](../protocol/README.md) | Part / Message 与流式映射 |
| [../runtime/](../runtime/) | Inferring 消费流 |

### 6.1 开发指南摘要

- **Unit**：`code888.provider`、`code888.provider.registry`、`code888.provider.<vendor>`
- **错误**：区分未初始化、配置无效、认证、服务端、流中断、解析失败、未注册
- **反哺**：连接池、HTTP/2 客户端细节 → `nextpas.core.http`（不在 code888 长第二客户端）
- **门测**：registry、Set*、流式、GetModels、D18、**TC-D22 桩 / TC-D28 mock 双 vendor**；默认 mock

---

本文件作为 provider 层导航。公开 API 以 [CONTRACT.md](CONTRACT.md) 为准。
