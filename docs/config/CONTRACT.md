# config CONTRACT.md

> code888/config — 配置契约（Phase 0）

## 1. 模块职责

管理 TOML 配置加载、热重载、模块级配置隔离。

> **边界声明（2026-08-14 对照登记）**：企业托管 / 签名策略（MDM、requirements.toml、Ed25519 签名等——对照 codex 企业策略面）当前 **N/A**（非缺口，属明确后移）；本 CONTRACT 不因缺文档被误读为缺能力。
> **core 反哺候选**：keyring / secure-string facade（密钥持有与脱敏展示）、日志脱敏 sanitizer（url/key 字段）——登记 `nextpas-core-bridge.md` §6.4，落地前不建 code888 平行实现。

## 2. 公开类型（M9 S1 落地）

```pascal
type TConfig = class
  constructor Create(const Path: string);   // TOML；失败抛 EConfigError
  function GetStr(const Key: string; const Default: string = ''): string;
  function GetInt(const Key: string; Default: Int64 = 0): Int64;
  function GetBool(const Key: string; Default: Boolean = False): Boolean;
  function GetStrArray(const Key: string): TStringArray;
  function ToJson: string;
  procedure Watch(const OnChange: TConfigChangeEvent);  // 热重载回调
  function CheckReload: Boolean;                        // 手动轮询一次
  function GetOrigin(const Key: string): string;         // M9 S6: 'env' / 层路径 / 'default'
  function Origins: TStringArray;                        // M9 S6: 来源层清单（生效优先级序）
  property Path: string;
end;

type TConfigChangeEvent = procedure(ASender: TObject);  // 全局过程类型
```

- CONTRACT 草案 `record + Get: JSONValue?` 精化为 `class + 强类型 Getter`（code888 全仓风格）；通用 JSON 出口为 `ToJson`。
- 嵌套 key 用点路径：`agent.max_rounds`。
- **M9 S2**：分层加载 `TConfig.Create(const ALayers: array of string)`（≥1 层；后层覆盖前层，core `MergeFrom`；任一层缺失/坏 → `EConfigError`）；热重载监听最高层，重载后重建全层 merge（底层值保留）。
- **M9 S3**：自动发现 `DiscoverConfigLayers(candidates)` 纯函数（按序返回存在的文件，缺失静默跳过）；cli 组合 用户级 `<Code888Home>/config.toml` → 项目级 `<cwd>/.code888/config.toml` → 显式 `--config`（最高优先）；无 `--config` 时自动加载发现的层，坏层 → 退出码 3。
- **M9 S5（已落地 · 2026-08-15）**：`Create(ALayers)` 层链正式加入 **env overlay 层**——core `LoadFromEnv` 注入（`CODE888_` 前缀 + `__` 分段映射，见 `plans/env-secrets-draft.md` §3），位于层链最顶层（覆盖一切文件值）。实现：`TConfig.Rebuild` merge 完全部文件层后调用 `FCfg.LoadFromEnv('CODE888_')`；core（反哺 `8da14a304`）返回成功映射的 key 集供层来源登记。
- **M9 S6（已落地 · 2026-08-15）**：`GetOrigin(key)` 来源层查询——返回 `'env'` / 层文件路径 / `'default'`；`Origins` 列出全部来源层（生效优先级序）。层标签即稳定指纹（路径/env，不触发 IO 追溯——契约 §4 #9）。

## 3. K5 close 纯谓词（2026-09-29 落地）

> 对照：grok-build `xai-grok-config/{signed_policy,version_overrides,fs_atomic,loader,config_layers}.rs`。
> code888 取纯判定形状；签名验算经 `core.crypto.ed25519` 单源（K0b：缺面则恒 False，
> 不自研 crypto）；原子写执行经 `core.fs.WriteAtomic`（tmp+fsync+rename），此处仅输入谓词。

- **签名 requirements**：`TConfigSigRequirements{RequireSigned, KeyId, PubKey(32B), AllowUnsigned}`；
  缺省迁移期 `{False,'',nil,True}`（无签放行，有签必验）；期满 `{True,…}` 收紧另立版号。
  `ConfigSigGate`——有签则 `SigValid`，无签则 `(not RequireSigned) or AllowUnsigned`；
  坏签恒 False（fail-closed）。`ConfigSigVerify`——长度错（key≠32/sig≠64/空消息）即 False，
  否则 `Ed25519Verify`，异常 False。
- **version_overrides**：`TVersionOverride{MinVersion, MaxVersion, Key, Value}`；
  `VersionOverrideApplies`——空 Key/空版本 False；`[Min,Max]` 闭区间（空端无界），
  坏 semver False。`ApplyVersionOverrides`——坏版本/坏条/空 Key 整批 False 无部分；
  按 `MinVersion` 升序稳定合并，命中补丁逐 key 覆盖；`version_overrides/campaigns/
  auth_provider/model_providers` 及其子键一律剥离（不可重注）。
- **坏层 warn 跳过**：`ConfigLayerWarnSkip(Err, IsExplicit)`——无错 False；显式层坏 False
  （fail，不跳过）；发现层坏 True（warn 跳过）。显式 `--config` 坏仍 `EConfigError` 不变。
- **原子写谓词**：`ConfigAtomicWriteAllowed(Path, DataLen)`——空路径/负长/尾分隔符 False；
  执行经 `WriteAtomic`（tmp+fsync+rename，崩溃不留截断）。
- **回滚下限**：`ConfigRollbackAllowed(Current, Target, Floor)`——三者须合法 semver 且
  `Floor ≤ Target ≤ Current`，否则 False。
- **deep_merge 语义**：扁平键模型下表按 key 合并、数组整值替换（数组为单扁平值，
  top 整串覆盖即替换；与 core `MergeFrom` 逐 key 覆盖同义）。
  `ConfigDeepMergeKeys`——base 全抄 + top 逐 key 覆盖；键值长度错整批 False。
  `ConfigSemVerCompare`——`v` 前缀/`-`/`+` 后缀容忍，1-3 段数字，余者 False。

## 4. 不变量

1. 配置必须从 TOML 解析（`nextpas.core.toml` / `nextpas.core.config`；实现 unit `code888.config`）
2. 热重载必须触发 ConfigCallback（成功重载才触发；坏 TOML 保持旧配置不回调）
3. 缺失 key 返回缺省值，不抛错
4. 文件缺失/坏 TOML 加载 → `EConfigError`
5. 任何层改动必须先读此 CONTRACT
6. 配置加载不可阻塞 Agent
7. **M9 S4**：`Validate(ASchema, AStrict)` 值校验——已存在的坏类型/越界/非法枚举 → 返回错误；缺失非必填不报错（不变量 3 保持）；`AStrict` 时 schema 外未知键报错；显式违规不静默
8. **环境变量优先于文件**（2026-08-14 登记）：env overlay 层（M9 S5）覆盖一切文件层；不确定时不得「现场拍板」
9. **每层稳定指纹**（2026-08-14 登记）：各层来源打稳定指纹（路径/内容哈希），用于冲突检测与 `GetOrigin` 审计；指纹计算不触发 IO 追溯（纯已加载数据）

## 5. 开发契约

- 任何改动前必须先读此 CONTRACT
- 补丁只能在现有模块里加字段/方法，绝不跨模块塞逻辑
- 核心能力若在 nextpas.core 更合适，必须反哺

---

本文件作为 config 层稳定契约。后续所有模块契约都必须与此对齐。