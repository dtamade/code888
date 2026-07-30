# focused-gate.md

> code888/config — 单元门测试（Phase 0）

## 目标

验证 [CONTRACT.md](../CONTRACT.md) 中 `LoadConfig` / `Get` / `Watch` / `ConfigCallback` 契约，以及 [ARCHITECTURE.md](../ARCHITECTURE.md) 中「TOML 主源、热重载必回调、不阻塞 Agent、命名空间隔离、依赖朝内」边界。

本门确保：

- TOML 可加载为 `Config`，dot-notation `Get` 行为明确
- 热重载成功路径触发回调；失败路径保留旧配置
- 配置路径不阻塞 Agent；不跨模块执行业务
- 依赖仅 protocol + `nextpas.core.toml`（及必要 core）

## 前置条件

- 编译工具链可用（FPC / 项目约定编译器）
- `code888.config.*` 可独立或按项目图编译
- 测试使用临时 TOML 夹具目录，不依赖真实用户 `~/.code888`
- 文件监听可用测试替身（fake watcher）或可控临时文件
- 已阅读 CONTRACT §2–§4 与 ARCHITECTURE §7

---

## 1. 编译测试

### 1.1 模块编译

**TC-COMPILE-001**：config 模块编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.config.*`（或等价 unit） | 成功；无错误 |

**TC-COMPILE-002**：核心符号存在

| 输入 | 预期 |
|------|------|
| 引用 `Config`、`ConfigCallback`、`LoadConfig`、`Get`、`Watch` | 均可解析；与 CONTRACT 一致 |

**TC-COMPILE-003**：无非法上层业务 uses

| 输入 | 预期 |
|------|------|
| 静态检查 `uses` | 不出现 tools 执行器、provider HTTP 实现、workspace git 实现等业务 unit 作为硬依赖 |

**TC-COMPILE-004**：TomlValue 来自 core 语义

| 输入 | 预期 |
|------|------|
| `Config.toml` 类型 | 可追溯至 `nextpas.core.toml`（或项目约定等价类型），非自造第二套 TOML AST |

---

## 2. 核心功能测试

### 2.1 LoadConfig

**TC-FUNC-001**：加载合法单文件 TOML

| 输入 | 预期 |
|------|------|
| 临时文件含 `[provider.openai]` `model = "gpt-4o"` | `LoadConfig` 返回可用 `Config`；后续 `Get` 可读 |

**TC-FUNC-002**：`Get` 命中嵌套键

| 输入 | 预期 |
|------|------|
| `Get("provider.openai.model")` | 返回对应值（如 `"gpt-4o"`），非 nil |

**TC-FUNC-003**：`Get` 缺失键

| 输入 | 预期 |
|------|------|
| `Get("provider.openai.missing_key")` | 返回 `nil`；不抛未捕获异常 |

**TC-FUNC-004**：设置 `onChange` 并 `Watch`

| 输入 | 预期 |
|------|------|
| `watch=true`，注册回调，调用 `Watch`，修改夹具文件为合法新 TOML | 回调被调用至少一次，且参数为新 `Config` |

**TC-DOMAIN-001**：仅 TOML 作为主源

| 输入 | 预期 |
|------|------|
| 契约/实现入口 | 无「主配置 = YAML/JSON」并行正式 API；主路径是 TOML |

**TC-DOMAIN-002**：模块命名空间可读

| 输入 | 预期 |
|------|------|
| 夹具含 `workspace.apply_mode = "L1"` | `Get("workspace.apply_mode")` 命中 |

**TC-DOMAIN-003**：热重载后 `Get` 见新值

| 输入 | 预期 |
|------|------|
| 初值 model=A，改文件为 model=B 并完成重载 | 回调后 `Get("provider.openai.model")` 为 B |

**TC-FUNC-005**：`ConfigCallback` 签名可调用

| 输入 | 预期 |
|------|------|
| 回调 `(newConfig: Config) -> void` | 可注册；触发时收到非半成品 Config |

---

## 3. 边界测试

**TC-EDGE-001**：空 TOML 文件

| 输入 | 预期 |
|------|------|
| 空文件或仅空白 | 可表示为空配置树或明确错误；不得崩溃；`Get` 任意键为 nil 或加载失败语义明确 |

**TC-EDGE-002**：仅有表头无键

| 输入 | 预期 |
|------|------|
| `[provider.openai]` 无字段 | 加载成功或等价；`Get("provider.openai.model")` 为 nil |

**TC-EDGE-003**：超长 key 路径

| 输入 | 预期 |
|------|------|
| `Get` 极深或不存在的长路径 | 返回 nil 或可控错误；不栈溢出、不崩溃 |

**TC-EDGE-004**：Unicode 与特殊字符值

| 输入 | 预期 |
|------|------|
| TOML 字符串含中文/emoji | 往返后 `Get` 值一致（按 TOML 语义） |

**TC-EDGE-005**：快速连续保存（抖动）

| 输入 | 预期 |
|------|------|
| Watch 期间连续多次写合法文件 | 最终配置收敛到最后一次成功内容；回调次数 ≥1；不崩溃 |

**TC-EDGE-006**：path 为目录（若实现支持）

| 输入 | 预期 |
|------|------|
| 目录内多个 `.toml` 夹具 | 合并为单一 `Config` 视图或文档约定的明确错误；行为可测且稳定 |

**TC-EDGE-007**：重复 `Watch`

| 输入 | 预期 |
|------|------|
| 对同一 Config 调用两次 `Watch` | 行为明确（幂等或拒绝），不泄漏双监听导致重复半状态 |

---

## 4. 错误 / 不变量 / 依赖

### 4.1 错误路径

**TC-ERR-001**：路径不存在

| 输入 | 预期 |
|------|------|
| `LoadConfig("/no/such/config.toml")` | 失败可见（错误/异常/Result）；不返回「成功空壳」伪装 |

**TC-ERR-002**：TOML 语法错误（初始加载）

| 输入 | 预期 |
|------|------|
| 夹具为 `{not toml` | 加载失败；不产生未定义 Config |

**TC-ERR-003**：热重载语法错误

| 输入 | 预期 |
|------|------|
| 已 Loaded+Watch，写入非法 TOML | 保留旧 Config；不得用半成品替换；可选不触发成功回调 |

**TC-ERR-004**：回调内抛错不影响主配置

| 输入 | 预期 |
|------|------|
| `onChange` 故意抛错 | 配置仍为新值或实现定义的安全态；Agent 主路径不因回调崩溃而永久卡死 |

### 4.2 不变量

**TC-INV-001**：热重载必须触发回调

| 输入 | 预期 |
|------|------|
| 合法变更完成重载 | `ConfigCallback` 被调用（CONTRACT #2） |

**TC-INV-002**：配置来自 TOML

| 输入 | 预期 |
|------|------|
| 成功 `LoadConfig` | 内部树由 TOML 解析得到（CONTRACT #1） |

**TC-INV-003**：加载/重载不阻塞 Agent（门测级）

| 输入 | 预期 |
|------|------|
| 在测试替身中模拟慢 IO 或断言 API 契约 | `LoadConfig`/`Watch` 设计为可非阻塞或旁路完成；文档与实现一致（CONTRACT #4） |

**TC-INV-004**：`Get` 不修改配置树

| 输入 | 预期 |
|------|------|
| 连续两次 `Get` 同键 | 值相同；无写副作用 |

### 4.3 依赖与边界

**TC-DEP-001**：不直接执行工具

| 验证方式 | 预期 |
|----------|------|
| 代码审查 / 符号搜索 | config 无 Tool 执行入口、无 chdir、无 git 调用 |

**TC-DEP-002**：不发起 LLM/业务 HTTP

| 验证方式 | 预期 |
|----------|------|
| 代码审查 | **无** `uses nextpas.core.http`；无对 LLM/任意业务端点的 HTTP 调用（传输属 provider；config 只 TOML） |

**TC-DEP-003**：依赖方向朝内

| 验证方式 | 预期 |
|----------|------|
| `uses` / 模块图 | 符合 registry：config → protocol / nextpas.core；不反向依赖 runtime 实现细节 |

**TC-DEP-004**：密钥不由 config 写入工作区业务文件

| 验证方式 | 预期 |
|----------|------|
| 审查写路径 | 无「把 api_key 写入项目 src」之类逻辑；配置读写限于配置路径 |

---

## 测试矩阵

| 测试类别 | 用例 ID 范围 | 数量 | 优先级 |
|----------|--------------|------|--------|
| 编译 | TC-COMPILE-001…004 | 4 | P0 |
| 核心功能 / 领域 | TC-FUNC-* / TC-DOMAIN-* | 8 | P0 |
| 边界 | TC-EDGE-001…007 | 7 | P1 |
| 错误 / 不变量 / 依赖 | TC-ERR-* / TC-INV-* / TC-DEP-* | 12 | P0/P1 |
| **合计** | — | **31** | — |

## 覆盖对照

| 来源 | 覆盖点 | 对应 TC |
|------|--------|---------|
| CONTRACT §2 | `Config` / `ConfigCallback` | TC-COMPILE-002, TC-FUNC-005 |
| CONTRACT §3 | `LoadConfig` / `Get` / `Watch` | TC-FUNC-001…004, TC-DOMAIN-003 |
| CONTRACT 不变量 #1 | 必须从 TOML 解析 | TC-DOMAIN-001, TC-INV-002 |
| CONTRACT 不变量 #2 | 热重载触发回调 | TC-FUNC-004, TC-INV-001 |
| CONTRACT 不变量 #4 | 不可阻塞 Agent | TC-INV-003 |
| ARCHITECTURE §2 禁止 | 无业务执行 / 无非 TOML 主源 | TC-DEP-001…002, TC-DOMAIN-001 |
| ARCHITECTURE §5.1 | 依赖朝内 | TC-COMPILE-003, TC-DEP-003 |
| ARCHITECTURE §6 | 重载失败保留旧值 | TC-ERR-003 |
| ARCHITECTURE §7 命名空间 | 模块前缀 | TC-DOMAIN-002 |
| design-conventions D9 | 配置 = TOML | TC-DOMAIN-001, TC-INV-002 |

---

本文件作为 config 模块 focused gate 规范。上述用例通过后方可认为本模块 Phase 0 门测达标。
