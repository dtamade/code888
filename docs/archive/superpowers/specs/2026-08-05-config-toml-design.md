# M9 config S1 单文件 TOML 配置设计

> 2026-08-05 · 契约：`docs/config/CONTRACT.md`（TOML 必填、热重载回调、加载不可阻塞 Agent）

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | `config.ts` 分层 merge（default/global/local/project）+ fs watch 热重载 | 文件加载 + 热重载回调；Get 默认值语义 | 本刀不做分层 merge（S2+） |
| opencode | JSON config + schema 校验 | 强类型 Getter 读取 | JSON 格式（契约锁 TOML）；schema 校验（后续刀） |
| grok | 配置模块 | — | — |

**底座**：nextpas.core 已有完整 TOML 栈（`nextpas.core.config`：LoadFromFile(cfToml) / GetString/Int/Bool/… / ToJson + `nextpas.core.config.watcher`：mtime 轮询 + OnReload）。code888.config 做 **facade**：对齐 code888 错误模型（`EConfigError = class(ECore)`）与命名，不重复解析逻辑。

## 2. API（`code888.config.pas`）

```pascal
type
  EConfigError = class(ECore);

  { 热重载回调：watcher 检测到文件变化并成功重载后调用 }
  TConfigChangeEvent = procedure(ASender: TObject) of object;

  TConfig = class
  private
    FCfg: core TConfig;        { nextpas.core.config.TConfig }
    FWatcher: TConfigWatcher;  { core watcher；Watch 后才创建 }
    FPath: string;
    FOnChange: TConfigChangeEvent;
    procedure HandleReload(ASender: TObject);
  public
    constructor Create(const APath: string);
      { 加载 TOML；文件缺失/坏 TOML → EConfigError（消息含路径） }
    function GetStr(const AKey: string; const ADefault: string = ''): string;
    function GetInt(const AKey: string; ADefault: Int64 = 0): Int64;
    function GetBool(const AKey: string; ADefault: Boolean = False): Boolean;
    function GetStrArray(const AKey: string): TStringArray;
    function ToJson: string;
    procedure Watch(const AOnChange: TConfigChangeEvent);
      { 启动 watcher；文件变化重载成功后回调 }
    function CheckReload: Boolean;
      { 手动轮询一次（门测/外部循环驱动）；变化且重载成功 → True + 回调 }
    property Path: string read FPath;
  end;
```

- CONTRACT 精化：`Config record + Get: JSONValue?` → `TConfig class + 强类型 Getter`（code888 全仓风格）；通用 JSON 出口保留 `ToJson`。
- 热重载不可阻塞 Agent（CONTRACT #4）：回调同步但快速（用户责任，同 hooks S1 模型）；加载仅首次。

## 3. 验证（门测 `tests/config/test_config.lpr`，新 Makefile `test-config`）

1. 有效 TOML（string/int/bool/array/嵌套 table）加载 + Getter 取值
2. 缺省值语义（缺失 key → default）
3. 文件不存在 / 坏 TOML → `EConfigError` 抛出
4. `ToJson` 导出非空且含 key
5. Watch：改文件 → CheckReload → 回调触发 + 新值生效；无变化 → 不触发
6. 坏 TOML 重载 → 保持旧配置（core TryLoad 语义）+ 不回调

## 4. 文件

- 新增 `src/code888.config.pas`、`tests/config/test_config.lpr`
- Makefile：`test-config` + 并入 `test`；`docs/config/CONTRACT.md`（API 精化）、`ARCHITECTURE.md`、`tests/focused-gate.md`、ROADMAP

## 5. 不做（后续刀）

- 分层 merge（default/global/local/project）、schema 校验、env 密钥注入（`docs/plans/env-secrets-draft.md`）
