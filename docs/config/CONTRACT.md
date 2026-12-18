# config CONTRACT.md

> code888/config — 配置契约（Phase 0）

## 1. 模块职责

管理 TOML 配置加载、热重载、模块级配置隔离。

> **边界声明（2026-08-14 对照登记，C22 拒绝书）**：企业托管 / 签名策略（MDM、requirements.toml、Ed25519 签名全套、campaigns 远端源/dismiss/kill-switch——对照 codex 企业策略面与 grok-build campaigns）当前 **N/A**（非缺口，属明确后移，现阶段不做）。理由：单二进制无 PKI 分发/轮换/principal/expiry/sidecar 三件套，路线图无阶段；`{file:}` 秘密文件待 keyring/脱敏前置（见 §18）。本 CONTRACT 不因缺文档被误读为缺能力。
> **core 反哺候选**：keyring / secure-string facade（密钥持有与脱敏展示）、日志脱敏 sanitizer——登记 `nextpas-core-bridge.md` §6.6（C4：原指针已修到 §6.6 redact 提案）；0600 已落地实处为 `code888.server.auth`（严格 0600，权限过宽拒绝启动）。落地前不建 code888 平行实现。

## 2. 公开类型（M9 S1 落地）

```pascal
type TConfig = class
  constructor Create(const Path: string);   // TOML；失败抛 EConfigError
  function GetStr(const Key: string; const Default: string = ''): string;
  function GetInt(const Key: string; Default: Int64 = 0): Int64;
  function GetBool(const Key: string; Default: Boolean = False): Boolean;
  function GetFloat(const Key: string; ADefault: Double = 0.0): Double;  // C1：生产消费 provider 限流键（assemble 经适配器读 rate_per_second/burst）
  function GetStrArray(const Key: string): TStringArray;
  function ToJson: string;
  procedure Watch(const OnChange: TConfigChangeEvent);  // 热重载回调
  procedure Unwatch;                                    // C10：停监听（Watch(nil) 同义）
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
- **R95 端点优先级（两个入口，两个层级，缺一不可）**：`CODE888_PROVIDER__BASE_URL`
  走 config 层链的 env overlay（§M9 S5：最顶层，覆盖一切文件值）；`CODE888_OPENAI_BASE_URL`
  走 provider 装配注入（在 config 解析之后应用，因此 config 的 `provider.base_url` 优先于它）。
  **两者语义不同，都保留**：前者是配置系统统一入口，后者是 openai 系适配器专用出口。
  对照依据：codex 与 opencode 的 provider 配置节均优先于同义环境变量，与
  `CODE888_OPENAI_BASE_URL` 的行为一致；dsh 只有环境变量入口，无 config 键。
  门：`make check-provider-precedence`（5 项）。
- **C3 分层栈诚实化**：实际两形态——形态 A 显式独占（`--config` 替换语义冻结，`src/code888.cli.pas:388-433` 现状） / 形态 B 自动发现 `[用户,项目]` + env 顶；profile/defaults 为后移候选，不占栈图。目录路径作明确错误（`EConfigError`，不做目录合并）。

## 3. K5 close 纯谓词（2026-09-29 落地）

> 对照：grok-build `xai-grok-config/{signed_policy,version_overrides,fs_atomic,loader,config_layers}.rs`。
> code888 取纯判定形状；签名验算经 `core.crypto.ed25519` 单源（K0b：缺面则恒 False，
> 不自研 crypto）；原子写执行经 `core.fs.WriteAtomic`（tmp+fsync+rename），输入谓词已删（C18）。

- **签名 requirements**：`TConfigSigRequirements{RequireSigned, PubKey(32B), AllowUnsigned}`；
  缺省迁移期 `{False,nil,True}`（无签放行，有签必验）；期满 `{True,…}` 收紧另立版号。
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
- **原子写谓词已删（C18）**：`ConfigAtomicWriteAllowed` 零调用收敛已删除；
  执行经 `WriteAtomic`（tmp+fsync+rename，崩溃不留截断）。
- **回滚下限**：`ConfigRollbackAllowed(Current, Target, Floor)`——三者须合法 semver 且
  `Floor ≤ Target ≤ Current`，否则 False。
- **deep_merge 语义**：扁平键模型下表按 key 合并、数组整值替换（数组为单扁平值，
  top 整串覆盖即替换；与 core `MergeFrom` 逐 key 覆盖同义）。
  `ConfigDeepMergeKeys`——base 全抄 + top 逐 key 覆盖；键值长度错整批 False。
  `ConfigSemVerCompare`——`v` 前缀/`-`/`+` 后缀容忍，1-3 段数字，余者 False。

## 4. 不变量

1. 配置必须从 TOML 解析（`nextpas.core.config`；实现 unit `code888.config`）
2. 热重载成功才触发回调（全层合并成功；坏 TOML 快照恢复旧配置，不回调）
3. 缺失 key 返回缺省值，不抛错
4. 文件缺失/坏 TOML/目录路径加载 → `EConfigError`
5. 任何层改动必须先读此 CONTRACT
6. 配置加载不可阻塞 Agent（C5 轮询形状：`Watch` 非阻塞注册 + `CheckReload` 短临界轮询；watcher 只盯顶层；合并成功才发射回调；真多线程门测 defer，见 §9）
7. **M9 S4**：`Validate(ASchema, AStrict)` 值校验——已存在的坏类型/越界/非法枚举 → 返回错误；缺失非必填不报错（不变量 3 保持）；`AStrict` 时 schema 外未知键报错；显式违规不静默。**R923**：`cvStrArray`（旧空分支）补齐类型门——键上挂标量值即报 `expected array`；合法数组被 core 扁平为 `key.0` 下标键（`Has(key)=False`）按 C19「缺失」语义放过，显式空数组/缺席不受影响。9 个安全键（`tools.exec_allowlist` / `tools.write_allowlist` / `tools.net_allowed_domains` / `hooks.trusted_sources` / `tools.sandbox_writable` / `session.project_roots` / `provider.fallback` / `status_line_items` / `permission.rules`〔R-B38〕）不再 fail-open。
8. **环境变量优先于文件**（2026-08-14 登记）：env overlay 层（M9 S5）覆盖一切文件层；不确定时不得「现场拍板」
9. **每层稳定指纹**（2026-08-14 登记）：各层来源打稳定指纹（路径/env，不触发 IO 追溯——纯已加载数据，供 `GetOrigin` 审计；内容哈希为候选，见 §11）

## 5. 开发契约

- 任何改动前必须先读此 CONTRACT
- 补丁只能在现有模块里加字段/方法，绝不跨模块塞逻辑
- 核心能力若在 nextpas.core 更合适，必须反哺

## 6. 错误形状（C8：已落地）

- `Validate` 返回 `"<key>: <reason>"`（`missing required` / `expected int|number|bool|array` / `out of range [Min,Max]` / `invalid value (expected one of: …)` / `does not match pattern` / `invalid pattern` / `unknown key`），**附加实际值**（截断 120 字，密钥键经脱敏面 `ConfigRedactValue` 掩码后四位以外）；前缀 `<key>: <reason>` 保持，附加 `; got "…"` 后缀（调用方打印容忍后缀）。
- 首坏层定位已有：`Rebuild` 任一层失败即 `EConfigError('config load failed: ' + LayerPath + ': ' + CoreErr)`；行列透出已确认（D8）：core 只报行列 + 解析原因，不回显源码行/密钥明文（`TestBadTomlErrorRedacted` 钉住）。
- 重载错误查询 `GetLastErr` 已落地（纯内存，不触发 IO；成功不清除）；`CheckReload` except 内快照恢复 + `Result:=False`，不回调，失败原因记 `FLastErr`。

## 7. 并发冻结（C9：线程亲和）

- 冻结为**线程亲和**（二选一已决，不加锁）：`TConfig` 非线程安全；跨线程各建实例（各 `Create` 一份，不共享），无 `Clone` 方法（跨线程模式为分别构造，不是实例拷贝）。
- 回调异常不回滚已合并配置：发射在 `CheckReload` 合并成功后，独立 try 记因（`FLastErr`）不丢配置；门测 `TC-ERR-004` 按此断言（`callback throw keeps new` 绿）。

## 8. 监听生命周期（C10）

- 重复 `Watch` 为**幂等换回调**：`FOnChange` 直接替换，`FWatcher` 只建一次，不泄漏双监听。
- `Watch(nil)` 即 `Unwatch` 语义（停监听，不抛错）。
- `Unwatch` 已落地（释 watcher + 清回调 + 清 flag；只增不改，旧单 `Watch` 行为不变）。

## 9. 轮询与非阻塞（C5 形状 + C14 生产裁决）

- 轮询形状：`Watch` 非阻塞注册（只盯顶层）+ `CheckReload` 短临界轮询——先问 watcher（廉价），命中才快照 + `Rebuild` 全层合并 + 失败回滚；合并成功才发射回调。查询（Getter/`GetOrigin`/`Origins`/`Validate`）无 IO 追溯（纯已加载数据）。
- 小文件时限断言已落地（`check reload fast stable`：无变化轮询 <500ms）；真多线程门测 defer（Pascal 池成本，书面理由，C5）。
- 生产接线裁决（C14）：daemon/TUI 长驻**零生产调用** `Watch/CheckReload`（现状仅测试兑现），缺省 **defer**（不改长驻循环；间隔若接线走 version 单源，缺省建议 1000ms；默认关 + 显式开）。
- 闲置出口去留（C14）：`ToJson` 保留（调试/bench 出口）；`Origins` 保留（审计/冲突排查，按 §10）；`GetOrigin` 单生产调用（`launch` 排错面）保持。

## 10. 热路径与 Origins（C11：已落地）

- `Origins` 空 env 不含（只返文件层；调用方改判 `GetOrigin`，全仓零生产调用 `Origins`，`launch.pas:199` 只用 `GetOrigin`，故无碍）。
- `LayerVersion` 内容指纹已落地（层路径 + 已加载内容长度，不触发 IO；越界返空）。
- 热路径现状：`CheckReload` 命中路径全量 `Clone` + 全层重读 + env 全扫（保守快照，原位 watcher 语义下）；未命中零拷贝未做（watcher 独立实例 + 分层 mtime 短路 defer，书面理由见 remediation C11）；小文件成本 bench 留痕（`config.HotReload.check/rebuild` 双项 + 实测阈值，C15）。
- 单次 `GetKeys`（D7）：`Validate`（存在性 + strict）与 `ApplyVersion`（条目还原 + 基表）各只扫一次快照复用；`CheckReload` 前置 `Clone` 不动（watcher 原位语义所致，动即重构，defer 保持）。
- `LayerVersion` 高频警示：每次全量 `ToJson`，勿高频轮询；缓存须随 `Rebuild` 原子交换更新（未做，文档警示先行）。

## 11. 哨兵约定（C12：已落地）

- 现状（`src/code888.runtime.config.pas` + `src/code888.config.pas:35-43`）：可选整型以 `-1` 为未配哨兵；重试三元组各判各设（缺失跳过，不补 0，保持协作件缺省，走两阶段版号注明）；fetch 超时/容量以 `0` 为未配（走内置缺省）；`GetBool/GetStr` 缺省各键自带；`TConfigRule` 浮点 bounds 字段已落地（`MinF/MaxF: Double` + `HasFloatBounds`，只增；`True` 走浮点上下限，`False` 沿用 Min/Max 整型复用）。

## 12. env allowlist（C16：已落地）

- `EnvOverlayAllowed` 纯谓词 + `Rebuild` 注入后过滤：非 allow 键从合并视图删除，丢弃数记 `FEnvDropped`（`GetEnvDropped` 可查）。allow 集：精确键（`permission.profile/model.small_provider/clipboard/render_mermaid/session.project_roots`）+ 前缀（`agent./hub./session./provider.retry_/tools./hooks./status_line*/keybinds.`）+ T-25 扩展键 30 个（`ExtendedConfigKeySpecs` 单源精确放行，见 §20）；`session.*` 全前缀允许（M9 S5 env 契约例 `CODE888_SESSION__MAX_BUDGET`，门测锁定）。既有 allow 键行为不变。
- 取舍书面（D3）：`provider.rate_/hedge_/fallback` 关闭——限流/熔断/ fallback 键只走文件层（经 `Validate` + 退出码 3 门），env 仅覆重试三元组；理由 fail-closed（env 注入无 `Validate` 门，限流误配直接改变出站行为）。`session.*` 全前缀保留——M9 S5 契约例 + 门测锁定，收窄即 breaking。`tools.*` 全前缀保留——数组键 env 注入仍经 `Validate` 类型门（坏值退出码 3）。schema 新增键必须同步评审本节 allowlist（双表一致由 `TestEnvAllowlistPolicy` + `T-25 key table single source` 钉住）。
- 丢弃审计：`GetEnvDropped` 计数保持；`GetLastErr` 不记丢弃（丢弃非错误，属 fail-closed 过滤）。

## 13. version 装配与剥离（C17）

- `TConfig.ApplyVersion` 已接入（方法，非 `Rebuild/Validate` 内自动装配）：经 `GetKeys` 前缀扫 `version_overrides.` 段还原条目（目标键读 `key` 子键，分组键为补丁名），`ApplyVersionOverrides` 按 Min 升序合并命中补丁后回写；strip 键同步剥离合并视图与各文件层（`GetOrigin` 一致）；坏条剥离保可用并记 `FLastErr`，返 True。
- 坏条语义（D5）：`True` = 装配成功或坏条剥离保可用，调用方须查 `GetLastErr` 区分（非空即有剥离）。
- 剥离语义已在纯函数层冻结：`version_overrides/campaigns/auth_provider/model_providers/version` 及其子键一律剥离（不可重注）；装配后生效，版号注明迁移。
- campaigns 拒绝书：远端源/dismiss/kill-switch 三件套缺，路线图无阶段，现阶段不做。
- 扁平简化声明：扁平键模型下表按 key 合并、数组整值替换（与 core `MergeFrom` 逐 key 覆盖同义），非递归合并，不称超越。

## 14. 余壳去向（C18：设计 defer + 注销）

- 签名：`ConfigSigGate/Verify` 保留谓词；钥管理（分发/轮换/principal/expiry/sidecar 0600 落盘比对/Verdict/kill-switch）设计先行、集成 defer；缺省迁移期放行不变（无签放行，有签必验；坏签恒 False）。`KeyId` 已删（死字段，全仓零引用，门测 `K5 sig gate` 绿）。
- 原子写：`ConfigAtomicWriteAllowed` 已删（零调用谓词收敛，全仓 grep 零调用确认；原子写执行经 core.fs.WriteAtomic）。
- loader：`ConfigLayerWarnSkip` 纯函数语义保持（发现层可跳过，显式 fail）；`Discover` 产出接线为后续（显式仍 fail，`cli.pas` 分支；跳过记因可查）。
- 合并：`ConfigDeepMergeKeys/MergeOneKey` 保留（扁平简化；大小写归一见 C7）。`ConfigFlatMergeKeys` 为诚实首选名（旧名 alias 兼容，D5）。
- 回滚：保留谓词 + marker 落盘 defer 书。`on E: TObject` 已收窄为 `on E: Exception`（`nextpas.core.errors` 重导出，无新 RTL）。
- semver：`ConfigSemVerCompare`（+ `ParseSemVer`）留仓；core 对应面待确认（确认有则反哺收敛，见 bridge §5；确认前不建第二套判定）。
- 六谓词去向冻结（D6）：接线/删除/书面 defer 已逐面定（本节各行）；新增顶层函数触发 `check-duplication.sh` 规则 11（须同步本 CONTRACT + gate + 白名单）。

## 15. 层标签与互斥（C19：互斥已落地，标签候选）

- 互斥组已落地：`TConfigRule.MutualEx`（缺省空；同组两键同时存在即 `Validate` 报错，声明即错）。存在性含数组（core `Has` 不见 `arr.0` 下标条目，`GetKeys` 点边界前缀扫补齐；显式空数组无条目读作缺席）。
- 无名层现状保持（`ALayers` 顺序即语义，无单调断言）。轻量层标签（`system|managed|user|project|cli` 可选，不改现有重载签名）+ 单调断言（错序 `EConfigError`）为候选，不抄九层枚举；既有无标签链行为不变。

## 15.1 项目层 denylist 与安全门双视图（D4：已落地）

- **H15（2026-11-26 全仓审查，常见路径不可用）**：**用户层与项目层候选重合时不得按项目层拒绝**。场景：cwd 就在用户配置目录内（如 `cd ~/.code888`，或 `CODE888_HOME` 指向 cwd 下的 `.code888`），此时 `$CODE888_HOME/config.toml` 与 `$CWD/.code888/config.toml` 是同一文件。旧行为：`DiscoverConfigLayers` 只按 `Exists` 追加**不去重** ⇒ 同一文件登记两次，`LayerIndexOf` 返回首个（用户层）索引，cli 据此把它当项目层校验 ⇒ 用户配置含 `permission.profile` 等禁键时**所有命令 exit 3**；不含禁键时用户 `permission.rules` 的 allow 也被当「未接受的项目放宽」静默剔除。修法：① `DiscoverConfigLayers` 同路径去重（首次出现的层位胜出）；② cli 发现侧 `ProjCfg = UserCfg` 时清空项目层候选（双保险）。门：`test_config` 去重断言 + `test_phase1` 端到端（cwd=用户配置父目录 + 用户层写 `permission.profile` ⇒ 断言 `exit 0`；**负控实测 `denied in project layer` exit 3**）。

- 项目层禁键（R-B50 后精确**九**键，大小写不敏感）：`permission.profile`（信任档位）/ **`permission.mode`（F01 模式，bypass 可放宽裁决）** / `tools.sandbox + tools.sandbox_writable`（隔离逃逸）/ `model.small_provider`（路由身份）/ `hooks.tool_gate + hooks.trusted_sources`（信任根）/ `provider.key_file`（凭据路径）/ **`provider.base_url`（出站端点）**。借 codex denylist 原则，不抄其层链。
  - **H14（2026-11-26 全仓审查，凭据外泄）**：此前只禁 `key_file` 而放行 `base_url`，等于「防住密钥被指走、却允许把密钥发到任意端点」。实测：项目层 `base_url=http://127.0.0.1:18080/v1` + 用户层 0600 `key_file` → `analyze` 真的向该地址 `POST` 并带 `Authorization: Bearer <key>`。现两者同等禁止；项目确需自定义端点时走显式 `--config` 或用户层配置。
  **R-B50**：`permission.rules` 移出本表。此前整键禁入命中即 exit 3，导致带团队约定的仓库在他人机器上完全不可用（工具起不来），而 `deny`/`confirm` 本身是安全的收紧。放宽语义改由裁决层分级：`workspace.permission.ClassifyProjectRules` 把项目层规则分成「收紧（无条件生效）」与「放宽 `allow`（须出现在用户已接受清单里）」，装配点 `BuildDefaultPermissionContext(..., AAcceptedProjectAllows)` 据此重建有效表。env overlay 仍关闭（env 注入会绕过「用户显式接受」这一步）。项目层路径由 `workspace.permission.SetProjectConfigPath` 登记（不放 config：D6 冻结单元不扩顶层函数，且「哪层是项目层」属权限语义）。
- 联动：`ProjectLayerDeniedKey` 纯谓词 + `ValidateProjectLayerKeys(项目层键表)`（命中逐条 `denied in project layer`）；cli 自动发现链中项目层命中即 `error: config:` + 退出码 3；显式 `--config` 与用户层放行。迁移：禁键改放用户层或显式层。
- 双视图：`GetStrWithoutEnv(key)` 只读文件层（自顶向下，不触发 IO）；安全判定走此视图——`ApplyRuntimeConfig` 隔离档位 + `PermissionProfileFromConfig` 信任档位 + `PermissionModeFromConfig`（F01，`permission.mode` 六值，坏值 fail-closed manual）；展示（`GetOrigin`）仍 env 置顶不变。迁移：安全键须落文件层，env 仅进合并视图供展示。

## 16. 运行时 fail-closed（C20）

- `ApplyRuntimeConfig`（`src/code888.runtime.config.pas`）未知 `tools.sandbox` → `sbpOff`（fail-closed）；`bwrap` 兼容 `sbpWorkspace`（旧档位）；未配（`none`/缺省）+ bwrap 可用 → `sbpWorkspace`（机会性收紧，E-series T-E6；可用性经注入缝，启动路径 1 次探测，turn 热路径零探测）；其余走 `TryParseSandboxProfile` 五档解析。
- `DescribeExecRequest`（`src/code888.runtime.cluster.pas`）同源展示：`bwrap`→`workspace`；缺省 `none` 显式回 `none`（五档 off 的旧名，与运行时语义一致）；未知→`off`。
- `System.Copy/Length/Trim` 为 FPC 固有免 uses 调用（guard 不拦，C20 白名单）。
- config 对 protocol 为**约定无代码依赖**（类型/约定引用，不 `uses`）；正式 core 依赖为 `config + config.watcher + regex/text.conv + ed25519 + fs/path`（bridge §4 已同步）。

## 17. 超越清单（C21：真伪分账）

- 真项（产品化）：坏下层保旧全量（含 watcher 回滚 + 循环内断言 + 阳性恢复，门测 `ReloadBadBaseKeepsOld` 硬钉）+ `Origins` 不触发 IO（层标签即稳定指纹）。
- 半真（注范围）：`GetOrigin` 最简接口（缺哈希/禁用层）+ env 置顶（allowlist 已落地 §12；现无 requirements，诚实注范围）。
- 伪项改称简化：扁平合并为模型简化（§13），回滚谓词为判定形状（§14），不称超越。

## 18. 秘密与运营（C22 defer + §1 拒绝书）

- `{file:}` 秘密文件候选排队（keyring/脱敏前置落地后进队；借 opencode 原则，不实现）。
- campaigns/MDM 书面拒绝见 §1（远端源/dismiss/kill-switch 三件套缺，单二进制无 PKI，路线图无阶段）。

## 19. hub 与执行上限键（L6 codeServer888）

键表（schema 见 `code888.cli.support.BuildCliConfigSchema`，L6 cli 刀同步加键；双表一致由 `TestEnvAllowlistPolicy` + `T-25 key table single source` 钉住）：

| 键 | 类型 | 缺省 | 钳制/枚举 | env |
|---|---|---|---|---|
| `hub.enabled` | bool | false | — | `CODE888_HUB__ENABLED` |
| `hub.url` | str | `""`（空即不拨） | — | `CODE888_HUB__URL` |
| `hub.transport` | str enum | `auto` | `auto\|wss\|quic\|tcp`；`quic` 无门面时启动拒（退出 3） | `CODE888_HUB__TRANSPORT` |
| `hub.heartbeat_s` | int | 15 | 1..120 | `CODE888_HUB__HEARTBEAT_S` |
| `hub.backoff_s` | str | `"1,60"` | `min,max` 形，上限 ≤300s | `CODE888_HUB__BACKOFF_S` |
| `tools.exec_mem_limit_mb` | int | 512 | 0=未配走缺省；显式值 64..8192，余者启动拒 | `CODE888_TOOLS__EXEC_MEM_LIMIT_MB` |
| `tools.exec_cpu_limit_s` | int | 60 | 0=未配走缺省；显式值 5..3600，余者启动拒 | `CODE888_TOOLS__EXEC_CPU_LIMIT_S` |
| `tools.exec_cpu_quota_pct` | int | 0（关） | 0=关不布防；显式百分 1..400，余者启动拒（resolve + doctor 展示 + daemon 门 + ToolExec pre-spawn + ExecRun→core CpuQuotaPct，见 T-E9；M14-L6 F-A 后 Linux 走 cgroup v2 配额池真节流） | `CODE888_TOOLS__EXEC_CPU_QUOTA_PCT` |
| `tools.exec_oom_score_adj` | int | 0（继承） | 0=继承不写子进程分数；显式 -1000..1000，余者启动拒（resolve + doctor 展示 + daemon 门 + ToolExec pre-spawn + ExecRun→core OomScoreAdj，见 F-B） | `CODE888_TOOLS__EXEC_OOM_SCORE_ADJ` |

- allowlist：`hub.` 前缀放行（本地生效、无出站副作用；token 键走标准 env 实践，见 §12 D3 取舍：`hub.url/token` 经 env 与文件 secret 同源 S15 语义）；`tools.` 前缀既有放行不变。
- 身份键注记（M14-L5）：`hub.ticket`/`hub.tenant` 不在上表五键 schema 内，经 `--hub-ticket`/`--tenant` 旗标 + `CODE888_HUB__TICKET`/`CODE888_HUB__TENANT` env 进 `server.relay.link` 回退链（旗标 > env > 缺席，空即不组头）；本节不增第六键，五键冻结。
- 纯判定（`src/code888.config.pas`，check-duplication 规则 11 白名单）：`HubTransportNormalize`（小写去空，非四值返空）、`HubTransportEffective`（U-T3 单源：Normalize 钳制 + auto→wss 落定，未知串即空；relay.link 与 doctor 薄转调）、`ClampHubHeartbeatS`（≤0→15，>120→120）、`HubBackoffParse`（`"min,max"` 解析，坏形 False，上限钳 300）、`ExecMemMbResolve`/`ExecCpuSResolve`（0→缺省返 True；界内返 True；余者返 False 由调用方启动拒）、`ExecCpuQuotaPctResolve`（0=关返 True；1..400 界内返 True；余者返 False 由调用方启动拒）、`ExecOomScoreAdjResolve`（0=继承返 True；-1000..1000 界内返 True；余者返 False 由调用方启动拒，见 F-B）、`EffectiveSandboxName`（未配 + 可用→`workspace`，未配 + 缺席→`none`，`bwrap`→`workspace`，余者小写原值）、`SandboxWritableCountOk`（0..64）。E-series 分工钉死：schema 只保形状（含 0 哨兵合法），数值门以 `*Resolve` 单源 + ToolExec pre-spawn + daemon 门双执行，`tools.validate` 不做数值门。传输折叠分工冻结（M14-L5-③ + U-T3 单源收敛）：config `HubTransportNormalize` = schema 钳制 + `HubTransportEffective` = 生效落定单源，link `RelayTransportEffective` = 同层薄转调，doctor = 展示调单源；三处语义单源（link 头注双向引用保持）。
- 执行上限内核强制（L6 codeServer888 §5b，2026-10-04 落地）：上表两键界内值经 `TRuntimeEnv.BuildExecCtx` 全链路到达窄片（旧链路曾静默缺省，B1 收口），`ToolExec` 内 pre-spawn 拒界外；界内内存帽落 `ICommand.MemoryLimitBytes` 由 core.process 内核强制（Linux RLIMIT_AS / Windows Job Objects，core 跟随最新 main，记录见 `NEXTPAS_CORE.rev`），CPU 帽冻结为 turn 级超时上限 `min()`；独立配额经 T-E9 全链消费（窄片尾部 + BuildExecCtx 盖入 + pre-spawn 拒 + ExecRun→core，Q1 内核 pin 见 bridge EQ3）。doctor 第 6 行显隐生效值 + 内核态后缀（`kernel=rlimit` vs `kernel=policy-only`）。
- `GetOrigin` 对七键同形可用（env/层路径/default），门测锁定 env 源。

---

## 20. T-25 配置键单源（新增面）

扩展键表单源在 `src/code888.config.pas`：`TConfigKeySpec` + `ExtendedConfigKeySpecs` 给出键名、类型、
默认值、范围/枚举与说明；`TryExtendedConfigKeySpec` / `TryExtendedConfigRule` / `ExtendedConfigSchema`
供 schema 与消费点复用；`EnvOverlayAllowed` 按 `IsExtendedConfigKey` 精确放行。`BuildCliConfigSchema`
在既有 53 键（含 `schema_version`）之后追加这 34 键，共 94 键（F01 增 `permission.mode`、F05a 增 `agent.compaction_*` 6 键）；键表顺序即本文档顺序。全量机器可读
键表由 `code888 config schema --format json` 输出，生成文档见 [`KEYS.md`](KEYS.md)（`make check-config-docs`
保证同源）。配置格式版本 `schema_version` 0.2.0 只接受 `1`；缺省视为 1，未来版本拒绝。
`code888 config migrate [--path <file>] [--dry-run|--write]` 为缺失版本的配置补 `schema_version = 1`
（`--write` 先写 `<file>.bak` 0600 备份）；未知键在 `config migrate` 输出计数但不擅自删除。

| 键 | 类型 | 缺省 | 钳制/枚举 | env |
|---|---|---|---|---|
| `provider.model` | str | `""` | 任意模型名；空 = provider 缺省 | `CODE888_PROVIDER__MODEL` |
| `provider.name` | str | `""` | 所选 provider 名（R72，`init` 写入）；空 = `--provider` > env > `fake`；禁项目层 | `CODE888_PROVIDER__NAME` |
| `provider.effort` | str | `""` | `""\|low\|medium\|high` | `CODE888_PROVIDER__EFFORT` |
| `provider.base_url` | str | `""` | OpenAI 兼容端点 base URL（R-B3） | `CODE888_PROVIDER__BASE_URL` |
| `provider.key_file` | str | `""` | key 文件路径（只存路径、0600、禁项目层） | `CODE888_PROVIDER__KEY_FILE` |
| `provider.stream` | str | `""` | `""\|0\|1` 活流出站（R-B3） | `CODE888_PROVIDER__STREAM` |
| `context.project_instructions` | bool | `true` | — | `CODE888_CONTEXT__PROJECT_INSTRUCTIONS` |
| `context.max_bytes` | int | `65536` | 0..1048576 | `CODE888_CONTEXT__MAX_BYTES` |
| `mcp.servers` | str | `""` | JSON 数组文本；空 = 未配置；项 `name/transport/command/args/env/allowlist` | `CODE888_MCP__SERVERS` |
| `workflow.enabled` | bool | `false` | — | `CODE888_WORKFLOW__ENABLED` |
| `workflow.max_steps` | int | `0` | 0..100000；0 = 引擎缺省 | `CODE888_WORKFLOW__MAX_STEPS` |
| `session.checkpoint_per_prompt` | bool | `false` | — | `CODE888_SESSION__CHECKPOINT_PER_PROMPT` |
| `tui.theme` | str | `grok-night` | `grok-night\|obsidian\|atelier\|catppuccin-mocha\|tokyo-night` | `CODE888_TUI__THEME` |
| `tui.animations` | bool | `true` | — | `CODE888_TUI__ANIMATIONS` |
| `tui.reduced_motion` | bool | `false` | — | `CODE888_TUI__REDUCED_MOTION` |
| `tui.mouse` | bool | `true` | — | `CODE888_TUI__MOUSE` |
| `tui.scroll.step` | int | `3` | 1..100 | `CODE888_TUI__SCROLL__STEP` |
| `tui.frame_min_interval_ms` | int | `16` | 0..1000；0 = 不限 | `CODE888_TUI__FRAME_MIN_INTERVAL_MS` |
| `tui.frame_max_units` | int | `0` | 0..1000000；0 = 不限 | `CODE888_TUI__FRAME_MAX_UNITS` |
| `tui.editor.line_numbers` | bool | `true` | — | `CODE888_TUI__EDITOR__LINE_NUMBERS` |
| `tui.editor.sign_column` | bool | `true` | — | `CODE888_TUI__EDITOR__SIGN_COLUMN` |
| `tui.editor.gutter_pad` | int | `1` | 0..8 | `CODE888_TUI__EDITOR__GUTTER_PAD` |
| `tui.editor.tab_width` | int | `4` | 1..16（`CODE888_TUI_TAB_WIDTH_MIN/MAX`） | `CODE888_TUI__EDITOR__TAB_WIDTH` |
| `tui.editor.cursorline` | bool | `true` | — | `CODE888_TUI__EDITOR__CURSORLINE` |
| `tui.editor.colorcolumn` | int | `0` | 0..1000；1-based，0 = 关 | `CODE888_TUI__EDITOR__COLORCOLUMN` |
| `tui.editor.eol_marks` | bool | `false` | — | `CODE888_TUI__EDITOR__EOL_MARKS` |
| `tui.editor.wrap` | bool | `true` | — | `CODE888_TUI__EDITOR__WRAP` |
| `tui.editor.scrolloff` | int | `0` | 0..100；0 = 贴边 | `CODE888_TUI__EDITOR__SCROLLOFF` |
| `tui.editor.highlight_max_lines` | int | `0` | 0..10000；只能下调 core 硬顶 | `CODE888_TUI__EDITOR__HIGHLIGHT_MAX_LINES` |
| `tui.editor.color.gutter` | str | `""` | `^$\|^(#[0-9A-Fa-f]{3}\|#[0-9A-Fa-f]{6}\|[0-9A-Fa-f]{6})$` | `CODE888_TUI__EDITOR__COLOR__GUTTER` |
| `tui.editor.color.gutter_current` | str | `""` | 同上 | `CODE888_TUI__EDITOR__COLOR__GUTTER_CURRENT` |
| `tui.editor.color.cursorline` | str | `""` | 同上 | `CODE888_TUI__EDITOR__COLOR__CURSORLINE` |
| `tui.editor.color.colorcolumn` | str | `""` | 同上 | `CODE888_TUI__EDITOR__COLOR__COLORCOLUMN` |
| `tui.editor.color.eol` | str | `""` | 同上 | `CODE888_TUI__EDITOR__COLOR__EOL` |
| `tui.editor.color.sign` | str | `""` | 同上 | `CODE888_TUI__EDITOR__COLOR__SIGN` |

- 缺省即当前行为：键未配置时消费点按本表缺省取值；`Validate` 只校验已出现的键（缺省不物化条目）。
- **R923 行为变更 / 迁移**：`cvStrArray` 键（9 个安全键）配成标量/数字/布尔时，由「静默放行 + `GetStrArray` 回落默认/空集」改为 **`Validate` 报 `expected array` → CLI 退出 3**。合法数组（含显式空数组 `[]`）与缺席行为逐字不变；数组元素类型仍不校验（未知段名由 TUI/消费点跳过）。升级后若既有配置误把数组键写成标量，启动时会出现 `error: config: <key>: expected array; got "…"`——把值改为 TOML 数组（如 `tools.exec_allowlist = ["ls", "cat"]`）即可，无需改代码。此变更兑现 D3 既有书面承诺「数组键 env 注入仍经 `Validate` 类型门（坏值退出码 3）」，受影响门测 `TestCliStatusLineSchema` 已同步。
- 未知键：默认校验容忍（保持既有前进兼容），strict 校验（`Validate(schema, True)`）报错、CLI 退出码 3。
- env 映射：`CODE888_` 前缀 + 键内每个 `.` 写 `__`（core `LoadFromEnv` 规则）；值仍经 `Validate` 类型/范围门。
- 消费分工：T-21（`context.*`）、T-23（`provider.model/effort`）、T-24（`mcp.servers`）、
  **R-B3（`provider.base_url/key_file/stream` + 既有 model/effort：cli 启动期
  `ApplyProviderConfig` 读 key_file(0600) → `SetOpenAIProviderConfig` 注入装配；
  配置只存路径不存密钥，禁项目层覆盖 `provider.key_file`）**、
  T-31（`workflow.*`）、T-32（`session.checkpoint_per_prompt`）、T-34（`tui.theme/animations/mouse/scroll.step`）、
  T-43（`tui.frame_*`）、E4（`tui.editor.*` 十六键：launch 解析终值 → 会话编辑页装配，
  颜色串空 = 沿主题、坏值 = 沿主题 + 启动 Problem；边界在 `EditorOptionsNormalize` 单源钳制）、
  P2-170（`tui.reduced_motion`：launch 解析终值 → `SetReducedMotion` 首帧前注入
  motion 全局开关；关 = 与既有启动零差异）。
- `mcp.servers` 消费（T-24 已落地）：JSON 数组上限 64；项字段
  `name`（必填，`[A-Za-z0-9_-]` 且非空）、`transport`（`stdio`/空）、
  `command`（stdio 必填）、`args`（字符串数组）、`env`（字符串对象，键
  `[A-Za-z_][A-Za-z0-9_]*`，转排序 `K=V`）、`allowlist`（`server__tool`
  或工具名，空 = 全部）；未知字段/重名/坏值 fail-fast（CLI 退出 3）。
  启动装配经 `tools.mcp.runtime`：单 server 失败只报该 server 并退避，
  不拖垮其它 server。
- `provider.model`/`provider.effort` 的实际生效值按三级来源解析：CLI `--model`/`--effort`
  > 会话 meta/`/model` > 本表配置/env > provider 族缺省；CLI 显式值覆盖后续跑并回写 meta。
  `provider.effort` 接受 `low|medium|high`（大小写不敏感，消费侧归一为小写；空 = 缺省）。
- 门测：`make test-config` 的 `T-25 key table single source` / `T-25 key defaults` / `T-25 key validation` /
  `T-25 docs key table` 四组；文档表与 `docs/user-guide.md` §9 同源校验。

---

本文件作为 config 层稳定契约。后续所有模块契约都必须与此对齐。