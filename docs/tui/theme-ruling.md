# G20 主题两阶段开裁决（附录草稿，未合拢）

> 来源：`docs/remediation.md` G20（Q13：`QuantGate` 默认关；缺 auto 跟随
> completion，前置 G14；主模块 tui）。
> Wave 4 CONTRACT 写者是 G18——本稿为 CONTRACT 文字草稿，
> **禁碰 `docs/tui/CONTRACT.md` 主节**；合拢由 G18 执行（Wave 6 后统一做），
> 本稿只留细节。
> 本刀只改：`tui.theme` + 本稿 + 门测。
> 禁碰：`tui.{terminal,statusproc,app.status,session.statusbar,session.view.status}`
> （G18/G19 范围）与 `render/loop/modal/nodemodal/keyroute/complete/picker`
> （G11/G12/G15/G17/G21 范围）；`uses` 只走 nextpas.core facade；
> terminal 探测与公共降级表归 G19（见 `docs/tui/terminal-ruling.md`），本刀不碰；
> 强制阶段等 G26 像素对比后补刀，本刀不强制。

## G20-0 范围与纪律

- 只动三处：`src/code888.tui.theme.pas`（纯函数只增）+ 本稿 +
  `tests/tui/test_tui_theme.lpr`（新增门测）。
- `TuiThemeBuild` 五分支零改动（既有 5 主题 token 不变）；`ThemeValidate`
  热路径零改动（`ThemeValidate.throughput ≤2000µs` 保持，bench
  `tui.ThemeValidate.throughput` 紧门内）。
- 量化只在弱终端生效（True 直通；门关原样返回）；自定义缺省关闭→显式开
  （覆写纯函数无全局可变槽，调用方显式传参才生效）。
- 5s 轮询装配点在 loop tick 域（本刀禁碰 `loop`，故轮询执行面留后刀；
  theme 侧只供纯映射 + 5000ms 口径书面，见 G20-1）。

## G20-1 auto 跟随系统（OSC11 暗亮映射）

- 唯一信号为 OSC11 hex（`TuiThemeAuto(AOsc11Hex): TTuiThemeId`，T7 已立，
  本刀保持）：空串回当前默认 `ttGrokNight`；极性经
  `ThemePolarityFromOsc11`（hex 亮度 `<0.5`=暗，坏值回暗保既有视觉）：
  暗→`ttGrokNight`，亮→`ttCatppuccinMocha`（五主题全暗底，Bg 相对亮度实测
  mocha 0.01402 最高，为名义最亮者）。
- Probe 的键/OSC/色数只影响量化与降级，不参与 hue 选择（且
  terminal↔theme 双向 interface uses 在 FPC 下成环，故 Probe→主题组合由
  调用方完成）。
- 5s 轮询口径（grok parity，书面）：grok `SystemAppearanceWatcher`
  `POLL_INTERVAL=5s`（`system_appearance.rs:124`）；本仓 theme 层无时钟、
  无常驻监控（沿 G19“不做常驻监控”纪律），调用方在既有 tick 上按 5000ms
  重查 OSC11 并经 `TuiThemeAuto` 重解即可；轮询执行面（loop 分支）留后刀，
  本刀禁碰 `loop`。
- SSH/tmux 下 OSC11 可能受限（G19 降级表 `toLimited` 已覆盖）：此时 hex
  取不到即空/坏值，回默认暗主题，不误切。

## G20-2 用户自定义（缺省关闭→显式开）

- `TuiThemeApplyOverrides(ABase, AOverrides)` 纯函数（T7 已立，本刀保持）：
  三字段 `TTuiThemeField=(toBg, toFg→Text, toPrimary)`；ordinal 越界忽略；
  无全局可变槽——不调即无覆写（缺省关闭），显式传参才生效。
- 全 JSON 主题（opencode 33 资产 / codex `.tmTheme` 目录）defer：
  本刀收敛为三字段覆写（picker/modal 禁碰，`/.../themes/` 扫描与热更管道
  不做）；覆写后 hard 门（`ThemeValidate`）由调用方复核，门测锁定保持。
- `Terminal` 穿透主题（grok `terminal_default`：Reset + 命名 ANSI-16，
  极性安全免检测）defer：本仓五主题全暗底 + 亮极性黑↔灰覆写已覆盖弱终端
  可读，穿透主题等 G26 像素对比后视需要再议，本刀不做。

## G20-3 `/theme` 实时预览 + 别名（主题侧纯面）

- `TuiThemePreviewText` 纯串（T7 已立，本刀保持）：
  `'Bg=<hex> Fg=<hex> Primary=<hex>'`（hex 经 core `tui.color.ColorToHex`，
  禁 `SysUtils.IntToHex`；RGB/索引/复位全覆盖确定串，`/theme` 预览行直接可贴）。
- 别名解析（本刀新增，`/theme` 键入面；picker 装配留后刀，modal 禁碰）：
  `TuiThemeName(AId)` 稳定小写名（`grok-night/obsidian/atelier/
  catppuccin-mocha/tokyo-night`）；`TuiThemeIdOfAlias(AName, out AId)`
  大小写/连字符/下划线/空格容忍（归一化后比对），短名
  `grok/mocha/tokyo/catppuccin` 可达；空串/未知/`auto` 回 False
  （`auto` 非具体主题，由调用方经 `TuiThemeAuto` 解析，不存盘为 Id）。
- codex 式宽/窄双预览 renderable 与取消恢复快照不做（modal/render 禁碰，
  装配留后刀）；本刀主题侧只交付“名→Id + 一行预览串”纯面。

## G20-4 QuantGate 两阶段版号（本刀只做告警阶段）

- 单源 `CODE888_TUI_QUANT_ROLLOUT=0`（`code888.version`，改值先改 pin，
  见 version CONTRACT §5）；只读上报 `ThemeQuantStage=0`。
- 阶段语义（CONTRACT 版号，本稿草稿）：
  阶段 0=关（`ThemeQuantizeTheme` 原样返回，既有 5 主题视觉零变化）；
  阶段 1=告警（本刀落地函数面：`ThemeQuantAlertText(ALevel)`——真彩回空，
  256/16/Unknown 回弱终端告警文本，渲染不变；调用方按需展示，启用须先改
  pin 再显式 `SetThemeQuantGate(True)`，默认仍关）；
  阶段 2=强制（遗留：等 G26 像素对比后补刀，本刀不强制、不改默认；
  PTY 像素场景锁见 T12/G26 场景库覆盖弱终端前后对比）。
- 量化链保持（K14，零改）：`ThemeColorLevelForTerm`（TERM/色数→三档，
  `tclUnknown` 走 16）→ `ThemeQuantize256`（灰走 232..255 斜坡，否则
  6×6×6 立方最近邻）→ `ThemeQuantize16`（0..15 最近邻 + 亮极性黑↔灰覆写）
  → `ThemeQuantizeColor`（True 直通/256 经 256/16 经 256→16）→
  `ThemeQuantizeTheme`（逐字段，含语法调色板 + 弹窗八字段；门关原样返回）。
- OSC11/12 自适应保持（K14，零改）：坏值回暗/原样/Primary（保既有视觉；
  经当前主题，无硬编码）。

## G20-5 颜色永不硬编码（guard 抽查）

- 量化输入一律当前主题色（`TColor/TTuiTheme` 逐字段）；16 锚表
  （`kQuant16R/G/B`）为终端调色板（非主题硬编码）；`ThemeCursorFromOsc12`
  回退取当前主题 Primary；预览 hex 经 core `ColorToHex`。
- 本刀新增（别名归一化 + 告警文本）零颜色字面量：只产小写名/布尔/告警串，
  无 `Rgb01/RgbColor/HexColor/IndexedColor` 新增调用（`grep -n
  "Rgb01\|RgbColor\|HexColor\|IndexedColor" src/code888.tui.theme.pas`
  新增节零命中；既有命中全在 `TuiThemeBuild`/量化链旧节）。
- 既有 guard 已覆盖：`scripts/check-modules.sh` RTL-LEAK（禁 `SysUtils`
  `IntToHex`，别名手工归一化）+ T2 显式主题单源（`scroll.pas`
  `TuiThemeBuild(ttGrokNight)` 复活即红；渲染面主题必须显传）；
  本刀无新 guard 文件，抽查谓词见 G20-8。

## G20-6 既有 5 主题 token 不变 + 57 项矩阵保持

- `TuiThemeBuild` 五分支（grok-night/obsidian/atelier/catppuccin-mocha/
  tokyo-night）零改动；`Lifted` 等距原语与共享语义色保持。
- 57 项矩阵不变（56 对比度 + 1 吞吐）：`test_tui_theme` 全绿即守卫；
  吞吐 `CODE888_TUI_QUANT_THROUGHPUT_MAX_US=2000`（bench
  `tui.ThemeValidate.throughput` 紧门 1480µs 内；告警/别名/覆写/预览/auto
  皆纯函数，不进 Validate 热路径，不断言退化）。
- 第 6 hue（grok `GrokDay` 亮底 / `RosePineMoon` / `OscuraMidnight`）不做：
  五主题全暗底既有矩阵收敛，亮底主题需重校 57 项，对照拒绝“为 parity 而
  加 hue”（见三仓对照旗舰理由）。

## G20-7 新面默认关→显式开

- 门默认关：`GThemeQuantGate` 初值 False（`ThemeQuantGateEnabled=False` 与
  `ThemeQuantStage=0` 一致，门测锁定）；`ThemeQuantizeTheme` 关时原样返回。
- 扩展别名默认关：别名只解析不切换默认 `Current`；`auto` 空/坏值回默认，
  须调用方显式以解析结果切换。
- 覆写默认关：无全局槽，不调即无（见 G20-2）；doctor/降级/JSON 皆纯函数，
  须调用方显式调用，不介入既有渲染。

## G20-8 门测与谓词（先红后绿，驱动真实函数）

- `test_tui_theme` 新增 3（G20，本刀）：
  `theme-alias-roundtrip (G20)`（稳定名往返 + 大小写/分隔符容忍 + 短名 +
  空/未知/`auto` 拒绝）/ `theme-quant-alert-phase (G20)`（真彩空 +
  256/16/Unknown 非空含档位词 + `ThemeQuantStage=0` 与门关一致 +
  关时渲染原样）/ `theme-auto-custom-preview (G20)`（主题侧直驱
  `TuiThemeAuto/ApplyOverrides/PreviewText` 真实函数；terminal 侧 T7 门测保持）。
- 既有保持：K14 四项（链/门/OSC/探测）+ cursor 谁画谁清（`test_terminal`
  K14，本刀只验绿不碰 `terminal.pas`）+ T7 三项（`test_terminal`
  probe-degrade/auto-custom/quant-stage）+ G19 三项；57 项矩阵
  `test_tui_theme` 全绿即守卫。
- 谓词：`grep -n "TuiThemeIdOfAlias\|ThemeQuantAlertText\|TuiThemeAuto"
  src/code888.tui.theme.pas` 非空；`grep -n "REMOVAL_IN"
  src/code888.tui.theme.pas` 空（本刀无 COMPAT）；`grep -c
  " contrast too\|not readable\|too close\|lift <" src/code888.tui.theme.pas`
  行数与基线一致（Build 零改动）；`make test-tui bench-check` +
  `sh scripts/check-modules.sh` 双绿（core 漂移用
  `NEXTPAS_CORE=/home/dtamade/projects/nextPas-pin-e9e1bb4f/core` 前缀）。

## 三仓对照（借鉴/拒绝/理由；实现不 `uses` 三仓）

> 对照仓版本锚点（本次实测）：grok-build Rust workspace（`edition=2024`），
> 表现原语 `xai-grok-pager-render/src/theme/`（`mod/system_appearance/osc11/
> color_support/terminal_default/cache` + `assets/` 3 `.tmTheme`）；
> codex `codex-rs/tui/src/{terminal_palette,theme_picker}.rs`；
> opencode `packages/tui/src/theme/{index.ts,assets/*.json}`（33 资产）。
> 冻结表用 `docs/reference-codebases.md` §2.4 模板。

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 借鉴 | 三档 `StdoutColorLevel{TrueColor,Ansi256,Ansi16,Unknown}` + 最近邻 `best_color`（256 感知距离，16/Unknown 回默认）；`/theme` picker 实时预览（选中即换语法主题 + 取消恢复快照 + 落盘 `[tui] theme`）+ 自定义 `.tmTheme` 目录 | token 经当前主题取色（`Theme` 全 token 抽象）；33 JSON 资产 + `customThemes` 四级优先级（默认<插件<自定义文件<系统生成） | 6 内置 + `auto`（`ThemeKind::Auto` 磁盘存 `"auto"`、内存持已解 concrete；`ALL/selectable/available` 三层）+ 5s 轮询 `SystemAppearanceWatcher` + 检测链（桌面→`GROK_APPEARANCE`/`LC_GROK_APPEARANCE`→OSC11 启动期→`COLORFGBG`）+ OSC11（`ESC]11;?` 查 `rgb:RRRR/GGGG/BBBB`，亮度阈 0.5，超时 500ms/透传 80ms，tmux 裸查优先）+ 三档量化（`None/Basic/Ansi256/TrueColor`，`NO_COLOR`→None，穿透锁封顶 Basic）+ `Terminal` 穿透（Reset + 命名 ANSI-16，免检测极性安全）+ 3 `.tmTheme` + 开头注释 `All colors come from the Theme struct. No hardcoded colors elsewhere.` | 借 grok：OSC11 极性跟随（阈 0.5 同源，坏值回暗）+ 三档量化思想 + 弱终端 Indexed 化 + 极性安全覆写 + auto 存名义解具体 + 5s 口径（调用方 tick 域）+ 颜色全经 Theme；借 codex：三档 + 最近邻（256 立方/灰斜坡，16 最近邻）+ `/theme` 实时预览形（纯串行 + 别名解析，picker 装配留后刀）+ 自定义目录形（收敛为三字段覆写纯函数）；借 opencode：token 经当前主题取色（16 锚表算终端调色板） |
| 拒绝 | `supports_color` 运行时探测（本层纯函数注入，环境由调用方经 `nextpas.core.os.env` 注入）；照抄 Rust 公开 API（只增本仓查询过程） | 33 全量 JSON + 热更管道（picker/modal 禁碰，defer；本刀三字段覆写）；未安装后端全委托（`ColorToHex` 本仓 core 确定串） | ratatui 类型（`Color/Theme` 照抄）；常驻监控（本层无 IO，沿 `server.diag` 转储义）；亮底 `GrokDay`（五暗底矩阵收敛，重校 57 项成本；亮跟随取名义最亮 mocha）；`Terminal` 穿透主题（弱终端覆写已覆盖可读，G26 后再议）；默认开量化（两阶段，先告警后强制） | 见左三格理由；第 6 hue 为 parity 加项拒绝（矩阵重校成本）；轮询执行面留后刀（本刀禁碰 `loop`） |
| 旗舰理由 | — | — | — | 纯函数 + 默认关 + 57 项矩阵守卫 + `throughput ≤2000µs`：auto/覆写/预览/别名/告警皆纯面，不进 Validate 热路径；弱终端先告警不强制（视觉零回归）；`uses` 只走 nextpas.core facade；core 缺能力走反哺队列，不在仓内第二套 |

- 5s 轮询实证：`system_appearance.rs:124
  const POLL_INTERVAL: Duration = Duration::from_secs(5)` +
  `SystemAppearanceWatcher::start_if_auto`（测试 50ms short，生产 5s）。
- OSC11 实证：`osc11.rs`（`OSC11_QUERY=b"\x1b]11;?\x07"`，`parse_osc11_rgb`
  兼容 2/4 位 hex，`classify_luminance` BT.709 + sRGB 伽马，阈 0.5）。
- 量化实证：codex `best_color_for_color_level`（True 直通 / 256 感知最近邻 /
  16 与 Unknown 回默认）；grok `color_support::quantize` + `render/color`
  `nearest_indexed`。
- 别名实证：grok `display_name`（`groknight/tokyonight/grokday/
  rosepine-moon/oscura-midnight/terminal/auto`）；codex 落盘 `[tui]
  theme = "..."` 名串；本仓稳定名对齐此形（`grok-night` 等，短名容忍）。
