# M9 config S4 config 值校验（schema 约束表）— 设计

> 依据 reference-codebases（config 校验对照）。M9 S1-S3 已提供 TOML 加载 / 分层 merge / 自动发现 / 热重载 / ApplyConfig 驱动 runtime，但**值合法与否不校验**（坏值静默用缺省）。本刀补「已知键的类型 + 约束校验」。

## 1. 问题界定

- **现状（S1-S3）**：`TConfig.GetInt(key, default)` 等强类型 Getter 委托 core；消费方（ApplyConfig / 各模块）用 `Get*` 读值，**坏类型/越界/非法枚举静默返回缺省或原始值**，无主动校验。配置「拼错键」「值越界」不报错，行为偏差难查。
- **痛点**：用户 `config.toml` 写 `max_rounds = -5` 或 `log_level = "TALKATIVE"`（非法枚举），当前静默——负值可能触发奇怪行为，枚举垃圾值被忽略。
- **契约要求**：CONTRACT §4 不变量「配置必须从 TOML 解析」「缺失 key 返回缺省值不抛错」。本刀**不破坏**这两条（校验是附加层，缺失仍返缺省），新增「已知键值约束」能力。
- **目标**：
  1. 已知键声明类型 + 约束（数值范围 / 枚举集 / 必填 / 可选正则）
  2. 加载/校验时捕获坏类型、越界、非法枚举、必填缺失（带 key + 原因）
  3. 严格模式可选捕获未知键（对齐 opencode `unrecognized_keys`）
  4. **不破坏**通用 Getter（校验是可选附加层；缺失仍返缺省）
  5. 显式配置违规 → 报错（EConfigError）；不吞

## 2. 三仓对照（config 校验）

| | codex | opencode | grok-build |
|--|-------|---------|------------|
| 校验模型 | serde 强类型 + schemars JSON Schema + 运行时 `Constrained<T>` | **Effect Schema** 声明式 + 严格 decode | 无类型 TOML 深合并 → serde 强类型 |
| 坏类型/枚举 | 反序列化期**带位置报错**（不静默） | **错即抛** `InvalidError`（含 path+issues） | 软失败：回退 default + warning |
| 未知键 | 严格模式报错 / 宽松忽略 | **报错**（`unrecognized_keys`） | serde_ignored 收集为 warning |
| 越界/约束 | `Constrained<T>`：显式违规报错 vs 隐式默认回退+warning | schema 约束（NonNegativeInt 等） | 坏 glob 硬失败，其余降级 |
| 默认值 | `Option<T>` 运行时推断 | schema 无 withDefault，运行时合并补齐 | `Config::default()` 内嵌 |

**code888 选择**：

- **声明式约束表（`TConfigSchema`）+ `Validate`**：code888 `TConfig` 是动态点路径 Getter（非 serde/Effect），无声明式 schema 基础。引入轻量「键 → {类型, 约束}」表，复用 core `GetKeys`/`Has`/`TryGet*` 做校验。**借** opencode 的声明式约束与严格 decode 精神；**借** codex 的「显式违规报错 vs 隐式默认」分层。
- **坏类型/越界/非法枚举 → 报错**：值**存在**但类型不符或越界 → 收集错误（EConfigError 可选）。**借** codex/opencode 不静默。**拒** grok 全软失败（值合法但越界应能报错，全吞则配置偏差难查）。
- **缺失 key 仍返缺省**：校验只针对「已存在的值」；缺失 + 非必填 → 不报错（保 §4 不变量 3）。必填缺失 → 报错（对齐 `Require` 语义）。
- **严格模式未知键可选**：`AStrict` → schema 外键报错（对齐 opencode `unrecognized_keys`）；默认宽松（对齐 codex 宽松模式 + code888 通用 Getter 的扩展性）。
- **双层语义**（借 codex）：schema 校验管「值合法」（类型/范围/枚举）；消费点（ApplyConfig setter）管「运行时合理」——本刀只做前者。

**旗舰理由**：动态 Getter + 可选约束表，保留 `TConfig` 通用性（任意 key 可读），同时给「已知配置」主动校验；不引入 serde/Effect 重依赖，复用 core 原语；显式违规报错、缺失返缺省——两全。

## 3. 设计

### 3.1 `TConfigSchema`（`code888.config` 新类型）

```pascal
type
  TConfigValueKind = (cvStr, cvInt, cvBool, cvFloat, cvStrArray);
  TConfigRule = record
    Key: string;        // 点路径
    Kind: TConfigValueKind;
    Required: Boolean;  // 必填（缺失报错）；默认 False
    Min: Int64; Max: Int64;   // cvInt/cvFloat：数值范围（含端）
    Enum: array of string;    // cvStr：合法枚举集
    Pattern: string;          // cvStr：正则（可选）
  end;
  TConfigSchema = array of TConfigRule;

function SchemaRule(const AKey: string; AKind: TConfigValueKind): TConfigRule;  // 构造器
```

- 约束可选：`Min/Max` 为 0 且 Kind 非数值 → 跳过；`Enum` 空 → 不限；`Pattern` 空 → 不限。
- 简洁：record + 构造器，无 builder 链（对齐 code888 全仓风格）。

### 3.2 `TConfig.Validate(ASchema; AStrict: Boolean = False): TStringArray`

```pascal
function TConfig.Validate(const ASchema: TConfigSchema; AStrict: Boolean = False): TStringArray;
```

逐条校验，收集错误字符串 `<key>: <reason>`：

1. **缺失 + Required** → `'missing required'`
2. **存在但类型不符**（`Has` 且对应 `TryGet*` 失败）→ `'expected <kind>'`
3. **类型对但越界**（cvInt/cvFloat：值 < Min 或 > Max）→ `'out of range [min,max]'`
4. **cvStr 枚举**：值不在 `Enum` → `'invalid value (expected one of: a,b,c)'`
5. **cvStr Pattern**：值不匹配正则 → `'does not match pattern'`
6. **AStrict**：`GetKeys` 里不在 schema 的键 → `'unknown key'`

返回错误数组（空 = 通过）。调用方决定：`EConfigError.Create(Join(errors))` 或作为 warning 打印。

**语义**：只校验「已存在的值」；缺失非必填不报错（§4 不变量 3 保持）。显式违规（值存在且错）→ 报错（不静默）。

### 3.3 集成

- **cli `--config` 加载**：加载成功后跑 `Validate`，错误 → 退出码 3 + `error: config: <key>: <reason>`（对齐现有坏 TOML 处理）。schema 由 cli 侧注入（已知键表）。
- **`ApplyConfig`（runtime）**：可选在应用前跑 schema，捕获越界。
- **不破坏** Getter：`Validate` 是独立方法，不改变 `Get*` 行为。

### 3.4 测试策略（RED）

- **config 门测 `test_config.lpr`**：
  - `TestSchemaValidateOk`：合法值 → 空错误
  - `TestSchemaValidateTypeMismatch`：`max_rounds = "abc"`（int 键字符串值）→ 报 type 错误
  - `TestSchemaValidateOutOfRange`：`max_rounds = -5` → 报 range 错误
  - `TestSchemaValidateEnum`：`log_level = "TALKATIVE"` → 报 invalid value
  - `TestSchemaValidateRequired`：必填缺失 → 报 missing
  - `TestSchemaValidateStrictUnknown`：AStrict + schema 外键 → 报 unknown
  - `TestSchemaMissingOptionalOk`：缺失非必填 → 不报错
  - `TestSchemaMissingDefaultOk`：缺失键 Getter 仍返缺省（§4 不变量 3 保持）
- **mutation**：去类型校验 / 去越界校验 / 去枚举校验 → 对应门测红。
- **phase1**：cli `--config` 带非法枚举 → 退出码 3。

## 4. 拒绝清单

- **拒** grok 全软失败（越界/坏枚举降级 warning）：值合法但越界应能报错，全吞则配置偏差难查
- **拒** 引入 serde/Effect 依赖（code888 动态 Getter，无强类型反序列化基础；复用 core `TryGet*` 足够）
- **拒** 破坏通用 Getter（`Validate` 是附加可选层，`Get*` 不变；缺失仍返缺省）
- **拒** 默认严格未知键（保持宽松对齐 codex 宽松模式 + code888 通用性；`AStrict` 可选）
- **拒** 自动改用户配置（对齐 codex 迁移「不自动改写」）

## 5. 与 core 边界

- `nextpas.core.config.TConfig`：`GetKeys`/`Has`/`TryGet*`（类型判断）+ 强类型 Getter（不新增 core 能力）
- 无新增 core 依赖；校验逻辑自写（约束表 + 遍历，属 config 语义非通用底层）
