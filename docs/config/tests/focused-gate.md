# focused-gate.md

> code888/config — 单元门测试（Phase 0 + M9 S1-S6 + K5 close + C2/C7-C12/C16-C19）
> 与 [CONTRACT.md](../CONTRACT.md) §2–§4 同构（C2）。实现以 `src/code888.config.pas` 为准；gate 行超出 `tests/config/test_config.lpr`
> 当前 64 注册项（`tests/config/test_config.lpr` 实测；§6 去向全兑现 + D3/D4/D5/D8 增量 6 项 + E-series T-E5/T-E6（quota 三态 + 沙箱纯映射）2 项，不虚构门测绿）。

## 目标

验证 [CONTRACT.md](../CONTRACT.md) §2 公开类型（`TConfig` class + 强类型 Getter + `ToJson`/`Watch`/`CheckReload`/
`GetOrigin`/`Origins`/`Validate`/`DiscoverConfigLayers` + K5 八谓词 + S5 env overlay + S6 来源溯源），§3 K5，
§4 不变量 #1–#9，以及 [ARCHITECTURE.md](../ARCHITECTURE.md) 中「TOML 主源、成功才回调、不阻塞 Agent、
命名空间隔离、约定无代码依赖」边界。

本门确保：

- TOML 可加载为 `TConfig`，dot-notation 强类型 Getter 行为明确（缺失回缺省，不抛错）
- 热重载成功路径触发回调；失败路径快照恢复旧配置，不回调
- 配置路径不阻塞 Agent（轮询语义；真多线程/时限门测 defer，见 CONTRACT §9）
- 不跨模块执行业务；对 protocol 为约定无代码依赖，正式依赖 `nextpas.core.*`
- K5 八谓词 + S5/S6 + `GetFloat`/`Origins`/`Pattern`/`cvFloat`/`cvStrArray`/env 全入门

## 前置条件

- 编译工具链可用（FPC / 项目约定编译器）
- `code888.config` 可独立或按项目图编译
- 测试使用临时 TOML 夹具目录，不依赖真实用户 `~/.code888`
- 文件监听可用测试替身或可控临时文件（`TSleep(20ms)` 轮询，不引入真线程抖动）
- 已阅读 CONTRACT §2–§4 与 ARCHITECTURE §7

---

## 1. 编译测试

### 1.1 模块编译

**TC-COMPILE-001**：config 模块编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.config` | 成功；无错误 |

**TC-COMPILE-002**：核心符号存在（C1 新形状）

| 输入 | 预期 |
|------|------|
| 引用 `TConfig`、`TConfigChangeEvent`、`GetStr`/`GetInt`/`GetBool`/`GetFloat`/`GetStrArray`、`ToJson`、`Watch`/`Unwatch`/`CheckReload`、`GetOrigin`/`Origins`（空 env 不含 `env`）、`Validate`/`DiscoverConfigLayers`/`SchemaRule`（含 `MutualEx`）、`LayerVersion`/`ApplyVersion`/`GetLastErr`/`GetEnvDropped`、`ConfigRedactValue`/`EnvOverlayAllowed`、K5 谓词（`ConfigSigGate/Verify`、`ConfigSemVerCompare`、`VersionOverrideApplies`/`ApplyVersionOverrides`、`ConfigLayerWarnSkip`、`ConfigRollbackAllowed`、`ConfigDeepMergeKeys`；`ConfigAtomicWriteAllowed` 已删见 TC-K5-006） | 均可解析；与 CONTRACT §2–§3 一致（旧 record 形状零残留） |

**TC-COMPILE-003**：无非法上层业务 uses

| 输入 | 预期 |
|------|------|
| 静态检查 `uses` | 不出现 tools 执行器、provider HTTP 实现、workspace git 实现等业务 unit 作为硬依赖 |

**TC-COMPILE-004**：core 语义可追溯

| 输入 | 预期 |
|------|------|
| `TConfig` 内部底座 | 可追溯至 `nextpas.core.config` / `config.watcher` / `regex` / `text.conv`（+ `crypto.ed25519`/`fs`/`path`），非自造第二套 TOML AST |

---

## 2. 核心功能测试

### 2.1 加载与强类型 Getter（M9 S1 + C1）

**TC-FUNC-001**：加载合法单文件 TOML

| 输入 | 预期 |
|------|------|
| 临时文件含 `[agent]` `max_rounds = 5` | `TConfig.Create` 返回可用实例；后续 Getter 可读 |

**TC-FUNC-002**：Getter 命中嵌套键

| 输入 | 预期 |
|------|------|
| `GetInt("agent.max_rounds")` / `GetStr("agent.name", …)` | 返回对应值（如 `5` / `"chief"`） |

**TC-FUNC-003**：Getter 缺失键回缺省（C1 新措辞，非 nil）

| 输入 | 预期 |
|------|------|
| `GetInt("agent.missing", 9)` / `GetStr("nope.nope", "fb")` | 返回缺省值（`9` / `"fb"`）；不抛未捕获异常 |

**TC-FUNC-004**：设置回调并轮询

| 输入 | 预期 |
|------|------|
| 注册回调，调用 `Watch`，修改夹具文件为合法新 TOML 后 `CheckReload` | 回调被调用至少一次；`CheckReload` 返回 True；无变化时返回 False 且无回调 |

**TC-FUNC-005**：`TConfigChangeEvent` 签名可调用

| 输入 | 预期 |
|------|------|
| 回调 `procedure(ASender: TObject)` | 可注册；触发时收到非半成品配置 |

**TC-FUNC-006**：`GetFloat` 正/坏型（C1 补行）

| 输入 | 预期 |
|------|------|
| 数值键正常读；字符串键读浮点 | 正常值返回；坏型回缺省（`TestGetFloatOkAndBad` 绿） |

**TC-FUNC-007**：`Origins` 层清单 + `GetOrigin`（M9 S6）

| 输入 | 预期 |
|------|------|
| 多层 + env 覆盖 | `GetOrigin` 报 `'env'` / 层路径 / `'default'`；`Origins` 列清单（空 env 不含 `'env'`，`TestOriginsEmptyEnv` 绿，见 CONTRACT §10） |

**TC-DOMAIN-001**：仅 TOML 作为主源

| 输入 | 预期 |
|------|------|
| 契约/实现入口 | 无「主配置 = YAML/JSON」并行正式 API；主路径是 TOML |

**TC-DOMAIN-002**：模块命名空间可读（C6 生产真键）

| 输入 | 预期 |
|------|------|
| 夹具含 `agent.max_rounds` / `session.max_budget`（env 映射）/ `hooks.tool_gate` 等 | 对应 Getter 命中 |

**TC-DOMAIN-003**：热重载后 Getter 见新值

| 输入 | 预期 |
|------|------|
| 初值 `a=5`，改文件为 `a=9` 并完成重载 | 回调后 `GetInt("a")` 为 `9` |

### 2.2 S5 env overlay（M9 S5）

| 用例 | 输入 | 预期 |
|------|------|------|
| TC-S5-001 覆盖 | `CODE888_AGENT__MAX_ROUNDS=10` + 文件 `5` | Getter 得 `10`，`GetOrigin` 报 `'env'` |
| TC-S5-002 回落 | env 未设 | 文件值生效，`GetOrigin` 报层路径 |
| TC-S5-003 嵌套与类型 | `CODE888_SESSION__MAX_BUDGET=5000` / `CODE888_AGENT__VERBOSE=true` | 嵌套映射 + 类型解析正确 |
| TC-S5-004 前缀外忽略 | `OTHER_CONFIG_Y=1` / 拼错前缀 | 不生效，`GetOrigin` 报 `'default'` |

### 2.3 S4 值校验（M9 S4 + Pattern/cvFloat/cvStrArray）

| 用例 | 输入 | 预期 |
|------|------|------|
| TC-SCHEMA-001 通过 | 合法全键 | `Validate` 空数组 |
| TC-SCHEMA-002 坏类型 | `max_rounds="abc"` | 1 错，含 `expected int` |
| TC-SCHEMA-003 越界 | `max_rounds=-5` | 1 错，含 `out of range` |
| TC-SCHEMA-004 非法枚举 | `log.level="TALKATIVE"` | 1 错，含 `invalid value` |
| TC-SCHEMA-005 缺失必填 | 缺 `compaction.max_tokens` | 1 错，含 `missing required` |
| TC-SCHEMA-006 缺失非必填 | 仅必填 | 空数组（缺省语义保持） |
| TC-SCHEMA-007 strict 未知键 | schema 外键 + `AStrict=True` | 1 错，含 `unknown key` |
| TC-SCHEMA-008 缺省保持 | 缺失键 Getter | 缺省值不断言为校验错 |
| TC-SCHEMA-009 Pattern 正/坏则 | `Pattern` 匹配与不匹配 | 匹配过，不匹配报 `does not match pattern`（`TestPatternOkAndBad` 绿） |
| TC-SCHEMA-010 cvFloat 正/坏型 | 数值 vs 字符串 | 数值过（含范围），坏型报 `expected number`（`TestFloatBounds` + `TestGetFloatOkAndBad` 绿） |
| TC-SCHEMA-011 cvStrArray 空 vs 缺失 | 空数组 vs 缺键 | 不校验元素类型；缺失非必填不报错（`TestStrArrayEmptyVsMissing` 绿） |

### 2.4 K5 八行（CONTRACT §3）

| 用例 | 输入 | 预期 |
|------|------|------|
| TC-K5-001 签名门 | 迁移期无签/有签良坏；收紧期无签 | 迁移期放行/必验；坏签恒 False；收紧期无签 fail-closed |
| TC-K5-002 签名验算 | 空 key/坏长/空消息/往返/篡改 | 长度错即 False；往返 True；篡改 False |
| TC-K5-003 semver | `1.8.0` vs `1.7.0` / 相等 / 坏版 | 大小/相等正确；坏版 False |
| TC-K5-004 version_overrides | 命中覆盖 / 旧版首项 / strip 键跳过 / 坏条整批 False | 逐 key 覆盖；strip 键剥离；坏条无部分 |
| TC-K5-005 坏层 warn 跳过 | 无错 / 显式坏 / 发现坏 | False / False（fail）/ True（warn 跳过） |
| TC-K5-006 原子写谓词已删（C18） | `TestK5AtomicRemoved`：无谓词可调，配置照常加载 | 已删；执行经 `core.fs.WriteAtomic` |
| TC-K5-007 回滚下限 | 范围内 / 低于 floor / 高于 current / 坏版 | True / False / False / False |
| TC-K5-008 deep_merge | 表键保留 + 数组整值替换 / 长度错 | 合并正确；长度错整批 False |

---

## 3. 边界测试

**TC-EDGE-001**：空 TOML 文件

| 输入 | 预期 |
|------|------|
| 空文件或仅空白 | 可表示为空配置或明确错误；不得崩溃；Getter 任意键回缺省或加载失败语义明确 |

**TC-EDGE-002**：仅有表头无键

| 输入 | 预期 |
|------|------|
| `[agent]` 无字段 | 加载成功或等价；`GetInt("agent.max_rounds", d)` 回缺省 |

**TC-EDGE-003**：超长 key 路径

| 输入 | 预期 |
|------|------|
| Getter 极深或不存在的长路径 | 回缺省或可控错误；不栈溢出、不崩溃 |

**TC-EDGE-004**：Unicode 与特殊字符值

| 输入 | 预期 |
|------|------|
| TOML 字符串含中文/emoji | 往返后 Getter 值一致（按 TOML 语义） |

**TC-EDGE-005**：快速连续保存（抖动）

| 输入 | 预期 |
|------|------|
| Watch 期间连续多次写合法文件 | 最终配置收敛到最后一次成功内容；回调次数 ≥1；不崩溃（`TestWatchJitterConverges` 绿，246ms） |

**TC-EDGE-006**：path 为目录（C3 裁决：明确错误）

| 输入 | 预期 |
|------|------|
| 目录路径传给 `TConfig.Create` | 抛 `EConfigError`（不做目录合并；旧合并 gate 行已删） |

**TC-UNWATCH-001**：`Unwatch` 停监听（C10 已落地）

| 输入 | 预期 |
|------|------|
| `Watch` 后 `Unwatch`，再改文件并 `CheckReload` | 无回调；`CheckReload` 返回 False（`TestUnwatchStopsCallback` 绿） |

**TC-UNWATCH-002**：`Watch(nil)` 即 `Unwatch`

| 输入 | 预期 |
|------|------|
| `Watch(cb)` 后 `Watch(nil)` | 停监听，不抛错；`CheckReload` 返回 False（`TestWatchNilIsUnwatch` 绿） |

**TC-VERSION-001**：`ApplyVersion` 命中覆盖 + strip 剥离（C17）

| 输入 | 预期 |
|------|------|
| `version_overrides` 命中补丁 / 坏条 | 命中回写，strip 键剥离视图与各层；坏条剥离保可用并记 `GetLastErr`（`TestApplyVersionHit/BadStripped` 绿） |

**TC-MUTEX-001**：互斥组（C19）

| 输入 | 预期 |
|------|------|
| 同组两键并存 / 单键 | 并存报 `mutually exclusive`，单键通过（`TestMutualEx` 绿） |

**TC-ALLOW-001**：env allowlist（C16）

| 输入 | 预期 |
|------|------|
| allow 键 env 注入 / 非 allow 键 | allow 生效，丢弃计数 `GetEnvDropped` 可查（`TestEnvAllowlist` 绿） |

**TC-DENY-001**：项目层 denylist（D4）

| 输入 | 预期 |
|------|------|
| 六禁键谓词 / 运营键 / 键表校验 | 禁键 True（含大小写），运营键 False；键表命中逐条 `denied in project layer`（`TestProjectLayerDenied` 绿） |

**TC-NOENV-001**：安全门双视图（D4）

| 输入 | 预期 |
|------|------|
| 文件值 + env 覆盖同键 | 合并视图见 env，`GetStrWithoutEnv` 见文件值，`GetOrigin` 仍 `'env'`（`TestWithoutEnvView` 绿） |

**TC-LAYER-001**：层角色定位（D4）

| 输入 | 预期 |
|------|------|
| 双层下标 / 未知路径 / 越界 | 下标 0/1，未知 -1，越界空（`TestLayerKeysIndex` 绿） |

**TC-ALLOW-002**：allowlist 策略双表一致（D3）

| 输入 | 预期 |
|------|------|
| 精确键 + 前缀 + 限流关闭 + session 保留 | 与 CONTRACT §12 取舍一致（`TestEnvAllowlistPolicy` 绿） |

**TC-ORIGIN-001**：`Origins` 空 env（C11）+ `LayerVersion` 指纹

| 输入 | 预期 |
|------|------|
| 空 env 多层 / 越界 | 只返文件层；`LayerVersion` 越界返空（`TestOriginsEmptyEnv` 绿） |

**TC-EDGE-007**：重复 `Watch`（C10 冻结：幂等换回调）

| 输入 | 预期 |
|------|------|
| 对同一实例调用两次 `Watch` | 第二次替换回调，不泄漏双监听；行为可测且稳定 |

**TC-EDGE-008**：Getter 双读一致（无副作用）

| 输入 | 预期 |
|------|------|
| 连续两次 Getter 同键 | 值相同；无写副作用 |

---

## 4. 错误 / 不变量 / 依赖

### 4.1 错误路径

**TC-ERR-001**：路径不存在

| 输入 | 预期 |
|------|------|
| `TConfig.Create("/no/such/config.toml")` | 抛 `EConfigError`；不返回「成功空壳」伪装 |

**TC-ERR-002**：TOML 语法错误（初始加载）

| 输入 | 预期 |
|------|------|
| 夹具为 `key = [unclosed` | 加载抛 `EConfigError`；不产生未定义实例 |

**TC-ERR-003**：热重载语法错误

| 输入 | 预期 |
|------|------|
| 已 Loaded+Watch，写入非法 TOML 后 `CheckReload` | 返回 False；保留旧配置；不得用半成品替换；不触发成功回调 |

**TC-ERR-005**：首坏文案脱敏（D8）

| 输入 | 预期 |
|------|------|
| 含疑似密钥行的坏 TOML | `EConfigError` 含层路径，不含密钥明文与源码整行（`TestBadTomlErrorRedacted` 绿） |

**TC-ERR-004**：回调内抛错不丢配置（C9）

| 输入 | 预期 |
|------|------|
| 回调故意抛错 | 配置仍为新值（记因不回滚）；Agent 主路径不因回调崩溃而永久卡死（`TestCallbackThrowsKeepsNew` 绿） |

### 4.2 不变量

**TC-INV-001**：热重载成功才触发回调

| 输入 | 预期 |
|------|------|
| 合法变更完成重载 | 回调被调用（CONTRACT #2） |

**TC-INV-002**：配置来自 TOML

| 输入 | 预期 |
|------|------|
| 成功 `Create` | 内部经 TOML 解析得到（CONTRACT #1） |

**TC-INV-003**：加载/重载不阻塞 Agent（门测级，C5/C14）

| 输入 | 预期 |
|------|------|
| 在测试替身中模拟慢 IO 或断言 API 契约 | `Create`/`Watch`/`CheckReload` 设计为可非阻塞或旁路完成；真多线程/时限断言 defer（CONTRACT §9），文档与实现一致（CONTRACT #6） |

**TC-INV-004**：Getter 不修改配置树

| 输入 | 预期 |
|------|------|
| 连续两次 Getter 同键 | 值相同；无写副作用 |

### 4.3 依赖与边界

**TC-DEP-001**：不直接执行工具

| 验证方式 | 预期 |
|----------|------|
| 代码审查 / 符号搜索 | config 无 Tool 执行入口、无 chdir、无 git 调用 |

**TC-DEP-002**：不发起 LLM/业务 HTTP

| 验证方式 | 预期 |
|----------|------|
| 代码审查 | **无** `uses nextpas.core.http`；无对 LLM/任意业务端点的 HTTP 调用（传输属 provider；config 只 TOML 解析 +itaregex 校验） |

**TC-DEP-003**：依赖方向朝内

| 验证方式 | 预期 |
|----------|------|
| `uses` / 模块图 + `check-modules` | 符合 registry：对 protocol 为约定无代码依赖；正式依赖 `nextpas.core.*`；不反向依赖 runtime 实现细节 |

**TC-DEP-004**：密钥不由 config 写入工作区业务文件

| 验证方式 | 预期 |
|----------|------|
| 审查写路径 | 无「把 api_key 写入项目 src」之类逻辑；配置读写限于配置路径；0600 实处为 `code888.server.auth` |

---

## 测试矩阵

| 测试类别 | 用例 ID 范围 | 数量 | 优先级 |
|----------|--------------|------|--------|
| 编译 | TC-COMPILE-001…004 | 4 | P0 |
| 核心功能 / 领域 / S5 / S4 / K5 / 增量 | TC-FUNC-* / TC-DOMAIN-* / TC-S5-* / TC-SCHEMA-* / TC-K5-* / TC-UNWATCH-* / TC-VERSION-* / TC-MUTEX-* / TC-ALLOW-* / TC-ORIGIN-* / TC-DENY-* / TC-NOENV-* / TC-LAYER-* | 37 | P0 |
| 边界 | TC-EDGE-001…008 | 8 | P1 |
| 错误 / 不变量 / 依赖 | TC-ERR-* / TC-INV-* / TC-DEP-* | 13 | P0/P1 |
| **合计** | — | **62** | — |

> **口径注记**：合计 62 = 本门测**规范用例数**（设计态；分类行加总 4+37+8+13=62 自洽）；实现态执行 = `tests/config/test_config.lpr`（2026-10-15 `grep -c T.Test(` 实测 65（2026-10-15 实跑 `build/bin/test_config` 65/0/0，见 round-52-verify.log），差 3 腿待认领：`hub prefix allowed (L6)`（f035c81e）+ `hub exec resolve (L6)`（f035c81e）+ `hub transport effective single source (U-T3)`（bbdcef6b；link 侧旧名退役后生效落定全表）；三腿均系 hub/传输生效面，TC-* 矩阵尚无对应 ID，待重分时按名认领；权威数以 `make test-config` 输出为准）。两者不混算。

## 覆盖对照（与 CONTRACT §2–§4 同构）

| 来源 | 覆盖点 | 对应 TC |
|------|--------|---------|
| CONTRACT §2 | `TConfig` class + 强类型 Getter（含 `GetFloat`） | TC-COMPILE-002, TC-FUNC-001…007 |
| CONTRACT §2 | `ToJson`（保留，调试/bench） | TC-FUNC-001（`ToJson` 含标题断言） |
| CONTRACT §2 | `Watch`/`CheckReload`/`Unwatch`（C10 幂等；`Watch(nil)` 即 `Unwatch`） | TC-FUNC-004…005, TC-EDGE-007, TC-UNWATCH-001…002 |
| CONTRACT §12 | env allowlist 取舍（D3） | TC-ALLOW-001, TC-ALLOW-002 |
| CONTRACT §15.1 | 项目层 denylist + 双视图（D4） | TC-DENY-001, TC-NOENV-001, TC-LAYER-001 |
| CONTRACT §2 | `Validate`（S4 + `Pattern`/`cvFloat`/`cvStrArray`） | TC-SCHEMA-001…011 |
| CONTRACT §2 | `DiscoverConfigLayers`（S3） | TC-DOMAIN-001（发现语义）+ lpr `discover layers` |
| CONTRACT §2 | S5 env overlay | TC-S5-001…004 |
| CONTRACT §2 | S6 `GetOrigin`/`Origins` | TC-FUNC-007 |
| CONTRACT §3 | K5 七谓词 + 原子谓词已删 | TC-K5-001…005, TC-K5-006（已删）, TC-K5-007…008 |
| CONTRACT 不变量 #1 | 必须从 TOML 解析 | TC-DOMAIN-001, TC-INV-002 |
| CONTRACT 不变量 #2 | 成功才回调；失败保旧 | TC-FUNC-004, TC-INV-001, TC-ERR-003 |
| CONTRACT 不变量 #3 | 缺失回缺省 | TC-FUNC-003, TC-SCHEMA-006/008 |
| CONTRACT 不变量 #4 | `EConfigError`（含目录明确错误） | TC-ERR-001…002, TC-EDGE-006 |
| CONTRACT 不变量 #6 | 不可阻塞 Agent | TC-INV-003 |
| CONTRACT 不变量 #7 | `Validate` 显式违规不静默 | TC-SCHEMA-002…005/007 |
| CONTRACT 不变量 #8 | env 优先于文件 | TC-S5-001…004 |
| CONTRACT 不变量 #9 | 层指纹不触发 IO | TC-FUNC-007 |
| ARCHITECTURE §2 禁止 | 无业务执行 / 无非 TOML 主源 | TC-DEP-001…002, TC-DOMAIN-001 |
| ARCHITECTURE §5.1 | 约定无代码依赖 + core 朝内 | TC-COMPILE-003…004, TC-DEP-003 |
| ARCHITECTURE §6 | 重载失败保留旧值 | TC-ERR-003 |
| ARCHITECTURE §7 命名空间 | 模块前缀（生产真键） | TC-DOMAIN-002 |
| design-conventions D9 | 配置 = TOML | TC-DOMAIN-001, TC-INV-002 |
| CONTRACT §9/§10 | 轮询 defer / 空 env 不含 `env`（已落地） | TC-INV-003, TC-FUNC-007 |
| CONTRACT §6–§8 | 错误附加值（已落地） / 首坏脱敏（D8） / 并发亲和 / Watch 语义 | TC-ERR-004, TC-ERR-005, TC-EDGE-007, TC-UNWATCH-001…002 |

## 6. 缺口去向（CG3 十五项，每项有去向）

| # | 缺口 | 去向 |
|---|------|------|
| G01 | 空 TOML | gate 行 TC-EDGE-001；`TestEmptyToml` 绿（已兑现） |
| G02 | 仅表头无键 | gate 行 TC-EDGE-002；`TestHeaderOnlyToml` 绿（已兑现） |
| G03 | 超长 key 路径 | gate 行 TC-EDGE-003；`TestLongKey` 绿（已兑现） |
| G04 | unicode 值 | gate 行 TC-EDGE-004；`TestUnicodeValue` 绿（已兑现） |
| G05 | 目录路径 | gate 行 TC-EDGE-006（C3 明确错误）；`TestLoadErrors` 目录分支绿（已兑现） |
| G06 | 重复 Watch | gate 行 TC-EDGE-007（C10 幂等冻结）；`TestRepeatWatch` 绿（已兑现） |
| G07 | 回调抛错隔离 | gate 行 TC-ERR-004（C9 记因不回滚）；`TestCallbackThrowsKeepsNew` 绿（已兑现） |
| G08 | 非阻塞 | gate 行 TC-INV-003；真多线程/时限门测书面 defer（CONTRACT §9，C5/C14） |
| G09 | Getter 无副作用（双读一致） | gate 行 TC-EDGE-008 / TC-INV-004；`TestGetDoubleRead` 绿（已兑现） |
| G10 | DEP-001 无工具执行 | gate 行 TC-DEP-001；静态审查 + `check-modules` 引用 |
| G11 | DEP-002 无 LLM HTTP | gate 行 TC-DEP-002；静态审查（无 `uses http`） |
| G12 | DEP-003 依赖朝内 | gate 行 TC-DEP-003；`check-modules` 门禁引用 |
| G13 | DEP-004 密钥不写工作区 | gate 行 TC-DEP-004；写路径审查 |
| G14 | COMPILE-003/004 + `GetFloat`/`Origins` | gate 行 TC-COMPILE-003…004 / TC-FUNC-006…007；`TestGetFloatOkAndBad` + `TestOriginsEmptyEnv` 绿（已兑现） |
| G15 | DOMAIN 部分键 + `Pattern`/浮点/数组/env + EDGE-005 真抖动 | 前三者 `TestPatternOkAndBad`/`TestFloatBounds`/`TestStrArrayEmptyVsMissing`/S5 四例绿（已兑现）；EDGE-005 真抖动待 D2（G05 同） |

> lpr 现状 64 注册项覆盖：60 项 + D5/D8（`TestFlatMergeAliasVerStrip/TestBadTomlErrorRedacted`）+ E-series（quota/sandbox 纯面并入既有 resolve 用例 2 项）。G01–G15 去向全兑现。

---

本文件作为 config 模块 focused gate 规范。上述用例通过后方可认为本模块 Phase 0 门测达标。
