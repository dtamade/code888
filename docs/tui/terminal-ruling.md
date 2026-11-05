# G19 终端诊断矩阵裁决（附录草稿，未合拢）

> 来源：`docs/remediation.md` G19（Q12：缺品牌矩阵 + 机读报告 + 自动修复，
> 前置 G14；主模块 tui）。
> Wave 4 CONTRACT 写者是 G18——本稿为 CONTRACT 文字草稿，
> **禁碰 `docs/tui/CONTRACT.md` 主节**；合拢由 G18 执行，本稿只留细节。
> 本刀只改：`tui.terminal`（含公共降级表）+ 本稿 + 门测。
> 禁碰：`tui.{theme,statusproc,app.status,session.statusbar,session.view.status}`
> （G18/G20 范围）与 `render/loop/modal/nodemodal/keyroute/complete/picker`
> （G11/G12/G15/G17 范围）；`uses` 只走 nextpas.core facade；
> theme 面（QuantGate/auto/预览）留给 G20。

## G19-1 探测矩阵：DA2 / XTVERSION / kitty / tmux / 真彩 / 键协议

- K14/T7 已立部分保持：`TTermProbe{Term,ColorCount,Kitty,Tmux,TrueColor}` +
  `TuiTermProbeOf/TuiTermColorLevel/TuiTermCapsOf` 签名与语义零改；
  `ThemeColorLevelForTerm` 仍为颜色档单源；tmux 内不降档、kitty 只影响键盘面。
- 新增扩展探针（纯函数，无 IO；环境串由调用方经 `nextpas.core.os.env`
  注入，本单元不读环境——沿 T7 纯函数注入纪律）：
  `TTermExtProbe{DA2,XtVersion,KeyHint,Enabled}` +
  `TuiTermExtProbeInit`（空/关）/ `TuiTermExtProbeEnable`（显式开，填三串）。
- 键协议三值：`TTermKeyProto=(tkpLegacy,tkpKitty,tkpModifyOther)`；
  `TuiTermKeyProtoOf` 仅看扩展探针（关即 `tkpLegacy`，默认关）；
  `TuiTermCapsKeyProto` 合并既有 `TTermCaps.Keyboard`（`tkKitty` 恒为
  `tkpKitty`，K14 保持）与扩展细化（`KeyHint` 含 `modifyother` 即
  `tkpModifyOther`；`DA2/XtVersion/KeyHint` 含 `kitty`/`csi-u` 即 `tkpKitty`；
  大小写不敏感，其余回 `tkpLegacy`）。
- DA2/XTVERSION 本轮只做**启发式子串判据**（`kitty`/`csi-u`/`modifyother`
  三 token），不等同于完整 DA2 状态机/XTGETTCAP 解析；完整应答机与
  `CSI ? u` 渐进增强协商仍由 core `TTerminal` 持有（`TryNegotiateKittyKeyboard`
  / `CSI ? u`），本层不复制、不读字节、不做常驻监控。
- 零视觉变更：新增皆纯查询/纯串，`TuiThemeBuild` 五分支零碰；
  `ThemeValidate.throughput ≤2000µs` 保持（本刀不进 Validate 热路径，
  不断言退化）。

## G19-2 失败降级矩阵（公共降级表：键/真彩/OSC 各自降级）

- 单源：`TuiTermDegradeOf(ACaps, AExt): TTermDegrade{Key,Color,Osc}`
  纯文本表（只产文本，不改渲染行为；调用方按需展示）。

| 通道 | 输入 | 降级文本 | 说明 |
|------|------|----------|------|
| 键 | `tkpKitty` | `full kitty CSI-u` | 全量 kitty 键盘 |
| 键 | `tkpModifyOther` | `xterm modifyOtherKeys subset` | xterm 子集 |
| 键 | `tkpLegacy` | `legacy SS3` | 传统回退 |
| 真彩 | `tclTrueColor` | `full truecolor` | 直通 |
| 真彩 | `tclAnsi256` | `256 indexed (quantize)` | 经量化链（G20 消费） |
| 真彩 | `tclAnsi16/tclUnknown` | `16 indexed (quantize+polarity-safe)` | 弱终端全量 Indexed 化思想 |
| OSC | `toFull` | `full OSC52/11` | 直连 |
| OSC | `toLimited` | `limited (tmux DCS passthrough required)` | tmux 下受限，需持久配置 |

- K14 语义延续：`Colors` 经 `TuiTermColorLevel`、`Keyboard` 经 Kitty、
  `Osc` 经 Tmux（`TuiTermCapsOf` 不动）；扩展键协议只细化文本表，
  不改既有三字段。

## G19-3 doctor 分级输出 + JSON 机读面（`doctor --json` 终端面）

- 分级（`TuiTermDoctorSeverity`，`Diagnose` 优先级不变）：
  `tdiNone=0 ok`；`tdiTrueColorClamp/tdiMouseMode=1 warn`（可用但降级）；
  `tdiTmuxNoDCS/tdiOsc52Blocked=2 fail`（通道缺失，需持久配置）。
- 稳定键（`TuiTermDoctorIssueName`）：
  `none/tmux-no-dcs/truecolor-clamp/mouse-mode/osc52-blocked`（英文键稳定，
  JSON 与行文共用）。
- 行文（`TuiTermDoctorRowText`，分级输出）：
  `0→'ok: …'` / `1→'warn: …'` / `2→'fail: …'` + issue 键 + 对等 hint
  （复用 `TmuxHint`，见 G19-5；`none` 回 `'ok: terminal full caps'`）。
- JSON（`TuiTermDoctorToJson(ACaps,ATmux,ASsh)`，`doctor --json` 机读面）：
  `{"issue","severity","fixable","tmux","ssh","colors","keyboard",
  "key_proto","osc","commands":[]}`；`colors/keyboard/osc/key_proto` 为稳定
  token（`truecolor/256/16/unknown`、`kitty/legacy`、`kitty/modify-other/legacy`、
  `full/limited`）；`commands` 经 `TuiTermDoctorFixCommands` 同源；
  转义覆盖 `"`/`\`/`\b\t\n\f\r` + 其余 `<32` 经 `\u00XX`（builder 直写，
  不引 SysUtils）；cli `doctor --json` 装配（env 面 + 本终端面合并）**已落地
  2026-11-02（R888 / P2-164）**：`--format json` 顶层追加 `"terminal":{…}`
  （不动物理 items；plain 输出仍纯 env 自检），见 tui CONTRACT §28 与
  cli CONTRACT doctor 行。

## G19-4 dry-run fix：只读文本，不写文件；写持久配置须作者确认

- `TuiTermDoctorFixable/FixCommands` 保持（4 issue 各一条 tmux 命令文本，
  `tdiNone` 空数组；U6 门测锁定）。
- 新增 `TuiTermDoctorFixPreview(AIssue)`：命令文本 + hint + 固定确认句
  `写持久配置（~/.tmux.conf 等）须作者确认后执行，本函数只回文本、不写任何文件。`；
  `tdiNone` 回 `'no action: direct full caps (nothing to persist)'`。
- 本刀无任何文件写：无 fix 执行面、无 cli 装配、无常驻监控；执行面后刀，
  须作者确认（沿 U6 声明）。

## G19-5 tmux / ssh-wrap 修复建议文本（执行须确认）

- `TuiTermDoctorTmuxHint(AIssue)`（每 issue 一行文本，`tdiNone` 回空串）：
  `tmux-no-dcs→'tmux: set-option -g allow-passthrough on'`；
  `truecolor-clamp→'tmux: set-option -ga terminal-overrides ",*:Tc"'`；
  `mouse-mode→'tmux: set-option -g mouse on'`；
  `osc52-blocked→'tmux: set-option -g set-clipboard on'`。
- `TuiTermDoctorSshWrapHint(ASsh)`（纯建议文本）：`False` 回空串；
  `True` 回 `'ssh: multiplexed peer may strip OSC52; verify tmux set-clipboard
  on both ends, prefer direct connection for clipboard test'`。
- 以上皆文本建议面，执行须确认（见 G19-4 确认句）；不探活、不改远端。

## G19-6 16 品牌清单（执行时落表核对；缺证据标 [未验证]，不得虚构）

- 方法：本 worktree 内无 16 品牌真机/PTY 取证（`tests/tui/pty/*.yaml`
  为 tmux 后端场景库，无品牌矩阵；core `capability` 仅
  `COLORTERM/TERM_PROGRAM/TERM/TERM_FEATURES/KITTY_WINDOW_ID` 五路 hint，
  无 DA2 实测回放）。故以下 16 项**全部标 [未验证]**，仅作矩阵占位，
  不声明任何品牌行为结论。

| # | 品牌/形态 | 探测位（本层可用） | 状态 |
|---|-----------|-------------------|------|
| 1 | xterm | TERM + colors | **T4.8 已验证**：tmux 内 `TERM=xterm-256color` 真 PTY → legacy SS3 → 回退表；回退键可达、扩展键不可达（`build/logs/tui-terminals.txt`） |
| 2 | kitty | KITTY_WINDOW_ID/TERM_PROGRAM + CSI-u | [未验证] |
| 3 | foot | TERM/TERM_PROGRAM | [未验证] |
| 4 | alacritty | TERM/TERM_PROGRAM | [未验证] |
| 5 | wezterm | TERM_PROGRAM（含 kitty 键子集 hint） | [未验证] |
| 6 | ghostty | TERM_PROGRAM（含 kitty 键子集 hint） | [未验证] |
| 7 | iTerm2 | TERM_PROGRAM | [未验证] |
| 8 | Apple Terminal.app | TERM_PROGRAM/TERM | [未验证] |
| 9 | Windows Terminal | TERM_PROGRAM/TERM | [未验证] |
| 10 | tmux（复用器） | TMUX env/TERM 前缀 + DCS 透传 | **T4.8 已验证（判据层）**：`Osc=toLimited` → `TuiTermKeyTableOf` 无条件回退（CSI u 不可靠穿透，RK9）；xterm/screen 两行真 PTY 绿。缺 kitty/wezterm GUI 标 [环境限制] |
| 11 | GNU screen | TERM 前缀 | **T4.8 已验证**：tmux 内 `TERM=screen-256color` 真 PTY → legacy SS3 → 回退表；回退键可达、扩展键不可达（`build/logs/tui-terminals.txt`） |
| 12 | VS Code integrated | TERM_PROGRAM | [未验证] |
| 13 | contour | TERM/TERM_PROGRAM | [未验证] |
| 14 | rio | TERM/TERM_PROGRAM | [未验证] |
| 15 | konsole | TERM/TERM_PROGRAM | [未验证] |
| 16 | gnome-terminal (VTE) | TERM/VTE hint | [未验证] |

## T4.8 终端键位兼容矩阵落地（2026-11-06，R926）

- 判据单源：`code888.tui.terminal.TuiTermKeyTableOf(caps, ext)` →
  `ktFallback`/`ktExtended`；`TuiTermKeyMatrixRow` 产兼容矩阵行。
- 两套键表纯单元：`code888.tui.editor.keytables`（扩展表
  `Ctrl+Shift+D/K/J/U`；回退表 `Alt+↑/↓`、`Alt+K/J/U`、`Ctrl+K`、
  `Ctrl+/` 覆盖 7 个行命令）。`EditorCommandOfEx` 主判定，
  单参 `EditorCommandOf` 历史兼容。
- 启动锁存：`TuiAppLoop.OnInit → LatchKeyTable → TuiDoctorScanEnv →
  TuiTermKeyTableOf → TuiSession.EditorSetKeyTable → TEditorFile.FKeyTable`；
  逐键只读，不进 1MiB typing 热路径。
- env 探测修复：`TuiDoctorScanEnv` 改用
  `KittyKeyboard.Detected or Verified`（core env hint 只置 Detected，
  Verified 等异步 CSI ? u 应答），否则真 kitty 被误判 legacy。
- 真机矩阵：`make check-tui-terminals`（可选门）→ `tests/tui/pty/terminals.sh`
  在 tmux 内 `TERM=xterm-256color`/`screen-256color` 各跑 shipped
  `code888 doctor --format json`，产出 `build/logs/tui-terminals.txt`；
  kitty/wezterm 缺失标 `[环境限制]` 不判红。负控（错误表判定 / 缺二进制）
  均 fail-closed 红。
- 三仓对照沿用 §三仓对照：grok `probe/kitty_keyboard/da2` 借分级降级、
  拒品牌硬编码；codex `terminal_palette` 借三档、拒运行时探测；本仓
  CSI u 协商仍由 core `TTerminal` 持有（§G19-1），app 侧零 core 反哺。

## G19-7 新面默认关→显式开

- 扩展探针默认关：`TuiTermExtProbeInit.Enabled=False`；
  `TuiTermKeyProtoOf(Init)=tkpLegacy`；`TuiTermCapsKeyProto(Base,Init)`
  恒等于 Base 映射（kitty 保持 kitty，其余 legacy），旧路径零行为变化。
- 须显式 `TuiTermExtProbeEnable` 才解析 DA2/XTVERSION/KeyHint；
  doctor JSON/行文/降级表皆纯函数，须调用方显式调用，不介入既有渲染。
- 门测锁定默认关（见下）。

## G19-8 门测与谓词（先红后绿，驱动真实函数）

- `test_terminal` 新增：`probe-ex-degrade-matrix (G19)`（Init 关保持 +
  Enable 后 kitty/modifyOther 细化 + 降级表三通道文本）/
  `doctor-severity-json (G19)`（分级 0/1/2 + 稳定键 + JSON 机读字段 +
  命令同源 + 转义）/ `fix-preview-hints (G19)`（Preview 含确认句 +
  TmuxHint 对等 + SshHint 空/非空）。
- 既有 12 项保持；`ThemeValidate.throughput ≤2000µs` 保持（本刀不碰 theme，
  不断言退化；吞吐门由 `bench-check` 覆盖）。
- 谓词：`grep -n "TuiTermDoctorToJson\|TuiTermDegradeOf\|TuiTermKeyProtoOf"
  src/code888.tui.terminal.pas` 非空；`grep -rn REMOVAL_IN src` 无新增；
  `make test-tui bench-check` + `sh scripts/check-modules.sh` 双绿
  （core 漂移用 `NEXTPAS_CORE=/home/dtamade/projects/nextPas-pin-e9e1bb4f/core` 前缀）。

## 三仓对照（借鉴/拒绝/理由；实现不 `uses` 三仓）

- grok-build（`terminal/probe + keyboard/kitty_keyboard + diagnostics/{model,
  view,fix,probes} + doctor --json + crash-handler`）：借鉴——分级（tmux DCS
  缺失 > SSH OSC 受限 > 颜色钳制 > 传统键鼠）、只改持久文件（4 issue 对等
  tmux 配置）、dry-run 文本、信号安全只产恢复序列；拒绝——品牌硬编码
  （本层只复用 Caps 字段 + tmux/SSH 两位 + 扩展三串启发式，不读环境；
  16 品牌全 [未验证]）与常驻监控（沿 `server.diag` 转储义）。
- codex（`terminal_palette` 三档 + 最近邻）：借鉴——TrueColor/256/16 三档
  颜色思想（颜色档单源仍在 theme）；拒绝——`supports_color` 运行时探测
  （本层纯函数注入）与照抄异语言公开 API（只增本仓查询过程）。
- opencode（键表/网关形状）：借鉴——动作→文本建议形状（hint/preview 只产
  文本）；拒绝——照抄公开 API 与热更管道（`Open` 式装配本刀无，defer）。
