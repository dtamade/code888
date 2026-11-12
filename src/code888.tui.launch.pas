unit code888.tui.launch;

{**
 * M13 S23 — TUI 装配点（主程序 --tui 入口）。
 *
 * 只做装配，无业务逻辑：主题 → 会话 → 运行时桥 → 事件循环。
 * 呈现配置六键（clipboard + status_line*）的解析在 ResolvePresentation——
 * 纯函数、装配点唯一调用；装配点本身只做分发，不含值判断。
 * 事件循环/快照协议见 docs/tui/EVENTLOOP.md。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.theme,
  code888.tui.launch.policy,
  code888.tui.app.status,
  code888.tui.keybinds,
  code888.tui.editor.options;

type
  { 存量兼容别名（同类型；新代码直用 policy 单元，下一 Phase 移除） }
  TReadLineCallback = code888.tui.launch.policy.TReadLineCallback;
  TLaunchTrustedProfile = code888.tui.launch.policy.TLaunchTrustedProfile;

  { TUI 呈现配置装配值（t13r）：config `clipboard` + `status_line{,_items,
    _padding,_command,_refresh}` 六键的解析终值。值语义、无堆持有——纯函数
    一次算完，装配点只做分发。缺键与坏值都落各自 fail-safe 缺省，于是
    「无配置启动」与「配置只写别的键启动」在本 record 上逐字段等价。
    Problem = 用户必须看见的降级说明（'' = 无；只有 schema 闸不住的那种
    降级才落这里，cli 能拦的坏值根本到不了装配点）。 }
  TTuiPresentationCfg = record
    Clipboard: TClipboardSetting;
    LineMode: TStatusLineMode;
    LineItems: TStatusLineItemArray;
    LinePadding: Integer;
    LineCommand: string;
    LineRefreshSec: Integer;
    Problem: string;
    { t13t：`keybinds.<动作>` 六键的解析终值（默认表 + 逐项覆盖）。
      缺键 = 沿默认（TrySet 不调）；显式空 = 解绑（Unbound，见 keybinds 注）；
      坏值 = 拒收沿默认（Warn 落 Problem，如 status_line_items 同例）。 }
    Keybinds: TKeybindMap;
    { T-34：四个**有消费者**的设置键解析终值（launch 用同一份装配终端/
      会话，settings 面板显示同一份值——面板与实际生效零漂移）。 }
    ThemeId: TTuiThemeId;
    ThemeName: string;
    Animations: Boolean;
    { P2-170：`tui.reduced_motion` 解析终值（缺键/坏值 = False = 现状）。 }
    ReducedMotion: Boolean;
    Mouse: Boolean;
    ScrollWheelLines: Integer;
    { E4：`tui.editor.*` 十六键的解析终值（缺省 = E3 现状；颜色覆写带 Has
      位，坏值沿主题并落 Problem）。 }
    Editor: TTuiEditorOptions;
  end;

{ M13 S23: TUI 装配入口；ACfgObj 为不透明配置借用（cli 移交；nil=无配置）。
  经 runtime 不透明装配（TRuntimeBridge 内 ConfigureAssembly），末尾释放；TUI 不直连 config。 }
function LaunchTui(const AThemeId: TTuiThemeId; const ACfgObj: TObject = nil): Integer;
{ P2-15 tui 跟随链路覆盖入口（与 LaunchTui 同装配；AUdsSock 为 `--uds`
  显式路径原文（''=缺省决议），由 `TuiUdsResolveSock` 单源收敛；
  LaunchTui = 本函数 AUdsSock='' 薄转发，零行为差；
  P2-30 TCP 臂（AAddr/APort 双给即 TCP 跟随，缺省空/0 即 UDS 旧路；
  旧三参调用零改零行为差）。 }
function LaunchTuiSock(const AThemeId: TTuiThemeId; const ACfgObj: TObject;
  const AUdsSock: string; const AAddr: string = ''; APort: UInt16 = 0;
  const AModel: string = ''; const AEffort: string = '';
  const ASessionId: string = ''): Integer;
{ P2-30 tui 跟随 TCP 臂入口（与 LaunchTuiSock 同装配；AAddr/APort 为
  `--addr/--port` 显式远端（须双给，调用方已裁决）；loop 经 SetUdsLink
  空串（UDS 本地）+ SetFollowTcp（TCP 跟随）双注入）。
  T-23：AModel/AEffort 为 CLI 显式选择（空=沿会话 meta/provider 缺省）。 }
function LaunchTuiTcp(const AThemeId: TTuiThemeId; const ACfgObj: TObject;
  const AAddr: string; APort: UInt16; const AModel: string = '';
  const AEffort: string = ''; const ASessionId: string = ''): Integer;

{ 呈现配置解析（t13r）：ACfgObj 为不透明配置借用（同 LaunchTui 约定，借用
  不 owns）；nil = 无配置 → 全缺省。装配点唯一调用，六键一次灌齐。
  为什么必须集中而不是各处逐键 setter：会话侧三条缝（ApplyClipboard /
  ApplyStatusLine / ConfigureStatusCommand）刀 40/48 就建好并门测了，装配
  层却从不调它们——`status_line = "off"`、`clipboard = "off"` 在 schema 里
  合法、在渲染侧读得到，却**没有任何生产代码把配置灌进去**，用户设了没
  反应。这里用 runtime 侧同款的一次灌齐（对称面：ApplyRuntimeConfig）；
  三仓一致：grok `load_initial_ui_config` OnceLock 单次快照 + 启动点一次
  assign、codex `ChatWidgetInit.config` 启动点克隆一次、opencode
  `TuiConfig.get()` 经 promise 复用只 load 一次。 }
function ResolvePresentation(const ACfgObj: TObject;
  ADefaultTheme: TTuiThemeId = ttGrokNight): TTuiPresentationCfg;

{ t13t：单个 `keybinds.<动作>` 键的装配（ACfgObj 借用不 owns；AActionName 为
  短名如 'cancel'，全键为 'keybinds.cancel'）。缺键直接返回（沿默认）；
  有键则经 TrySetKeybind：True（含解绑）无声收下，False（未知动作不会到这里，
  只剩非法键值）记 Problem。Problem 是累加形参，多次调用逐条追加。
  AMap 用 TKeybindMap（interface 段已有 keybinds 单元）。 }
procedure ResolveKeybind(const ACfgObj: TObject; const AActionName: string;
  var AMap: TKeybindMap; var AProblem: string);

{ COMPAT 一版转发（存量门测过渡；新代码直用 policy 单元，下一 Phase 移除） }
function ConfirmTrustedProfile(const AProfile: TLaunchTrustedProfile;
  const AReadLine: TReadLineCallback = nil): TLaunchTrustedProfile;
  deprecated 'use code888.tui.launch.policy.ConfirmTrustedProfile';

implementation

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.git,
  nextpas.core.os.env,
  nextpas.core.io,
  nextpas.core.platform.console,
  nextpas.core.text.conv,
  nextpas.core.tui.color,
  nextpas.core.tui.app,
  nextpas.core.tui.error,
  nextpas.core.tui.terminal,
  nextpas.core.tls.logging,
  code888.config,
  code888.version,
  code888.tui.port,
  code888.tui.session,
  code888.tui.settings,
  code888.session,
  code888.tui.runtimeport,
  code888.tui.loop,
  code888.tui.session.lsp,       { T6.2 L4：编辑器 LSP 装配控制器 }
  code888.tui.motion,
  code888.tui.terminal,
  code888.tui.terminal.runtime,
  code888.tui.terminal.fix,
  { D-UDS-L1：启动决议经 udssnap 薄 helper（装配顶聚合允许全向；
    server 接触不出 udssnap，D2-TUI-SERVER-USES 守卫）。 }
  code888.tui.udssnap;


{ COMPAT 一版转发（存量门测过渡，下一 Phase 移除） }
function ConfirmTrustedProfile(const AProfile: TLaunchTrustedProfile;
  const AReadLine: TReadLineCallback): TLaunchTrustedProfile;
begin
  Result := code888.tui.launch.policy.ConfirmTrustedProfile(AProfile, AReadLine);
end;

{ T-34：面板布尔值显示词（与 `/animations` 回执同一词表：on/off）。 }
function OnOffWord(AValue: Boolean): string;
begin
  if AValue then
    Result := 'on'
  else
    Result := 'off';
end;

{ E4：面板颜色显示词——无覆写显示 `theme`（沿主题），否则回 #rrggbb。 }
function EditorColorWord(const AColor: TColor; AHas: Boolean): string;
begin
  if AHas then
    Result := string(ColorToHex(AColor))
  else
    Result := 'theme';
end;

function ResolvePresentation(const ACfgObj: TObject;
  ADefaultTheme: TTuiThemeId): TTuiPresentationCfg;
var
  C: TConfig;
  LPad: Int64;
  LRaw: TStringArray;
  LDropped, LI: Integer;
  LItem: TStatusLineItem;
  LNames, LTheme, LKeyConflict: string;

  { E4 编辑器颜色键单点：空串 = 沿主题（无声）；坏值 = 沿主题并落 Problem
    （与 keybinds 同策：cli 能拦的坏值根本到不了装配点，这里兜非 CLI 调用）。 }
  procedure ApplyEditorColor(const AKey: string; out AColor: TColor;
    out AHas: Boolean);
  var
    LText: string;
  begin
    LText := C.GetStr(AKey, '');
    if EditorOptionColorParse(LText, AColor, AHas) then
      Exit;
    AColor := UnsetColor;
    AHas := False;
    if Result.Problem <> '' then
      Result.Problem := Result.Problem + '; ';
    Result.Problem := Result.Problem + 'config `' + AKey + '` 值 "' + LText +
      '" 不是颜色（#rrggbb/#rgb），已沿主题';
  end;

begin
  { 缺省先铺满（= 无配置启动的现状逐字段复刻），再逐键覆盖；这样「键存在
    但值为空串」与「键不存在」不必各写一条分支。段集也在这里铺成显式缺省
    五段而不是 nil：本 record 是**解析终值**、字段恒非空，于是 ApplyStatusLine
    拿到的是全函数（不依赖「空 = 全套兜底」那条渲染侧分支）——而两者渲染
    逐字节相同，slCommand 活性门同样为假，所以铺显式缺省不改变任何现状行为。
    键位表同理：先铺 DefaultKeybinds，再逐项 TrySet。 }
  Result.Clipboard := csAuto;
  Result.LineMode := slmBuiltin;
  Result.LineItems := StatusLineItemsDefault;
  Result.LinePadding := CODE888_STATUS_PADDING_DEFAULT;
  Result.LineCommand := '';
  Result.LineRefreshSec := CODE888_INTERVAL_DEFAULT_SEC;
  Result.Problem := '';
  Result.Keybinds := DefaultKeybinds;
  { T-34：设置面板四键的缺省 = 现状（主题沿调用方给的主题、动画/鼠标开、
    滚轮 3 行）；有配置时下方逐键覆盖，坏值回落缺省并记 Problem。 }
  Result.ThemeId := ADefaultTheme;
  Result.ThemeName := TuiThemeName(ADefaultTheme);
  Result.Animations := True;
  Result.ReducedMotion := False;
  Result.Mouse := True;
  Result.ScrollWheelLines := CODE888_TUI_SCROLL_WHEEL_LINES;
  Result.Editor := EditorOptionsDefault;
  if ACfgObj = nil then
    Exit;
  C := TConfig(ACfgObj);
  { T-34：`tui.theme` 词表解析单源在 theme 单元；schema enum 已拦坏值，非
    CLI 调用方给的未知词回落 ADefaultTheme 并记 Problem（不静默吞）。 }
  LTheme := C.GetStr(kConfigKeyTuiTheme, TuiThemeName(ADefaultTheme));
  if not TuiThemeIdOfAlias(LTheme, Result.ThemeId) then
  begin
    Result.ThemeId := ADefaultTheme;
    if Result.Problem <> '' then
      Result.Problem := Result.Problem + '; ';
    Result.Problem := Result.Problem + 'config `tui.theme` 值 "' + LTheme +
      '" 无法识别已沿缺省';
  end;
  Result.ThemeName := TuiThemeName(Result.ThemeId);
  Result.Animations := C.GetBool(kConfigKeyTuiAnimations, True);
  Result.ReducedMotion := C.GetBool(kConfigKeyTuiReducedMotion, False);
  Result.Mouse := C.GetBool(kConfigKeyTuiMouse, True);
  { 步长在 Int64 空间钳（同 status_line_padding 纪律）：schema 已限 1..100，
    这里兜非 CLI 路径，渲染侧不再二次判。 }
  LPad := C.GetInt(kConfigKeyTuiScrollStep, CODE888_TUI_SCROLL_WHEEL_LINES);
  if LPad < CODE888_TUI_SCROLL_WHEEL_MIN then
    LPad := CODE888_TUI_SCROLL_WHEEL_MIN
  else if LPad > CODE888_TUI_SCROLL_WHEEL_MAX then
    LPad := CODE888_TUI_SCROLL_WHEEL_MAX;
  Result.ScrollWheelLines := Integer(LPad);
  { 五个值键各走自己在纯面里的解析单源，装配层不做任何值判断——缺键与坏值
    在解析单源里已经同流到 fail-safe 缺省（bad value 与 unknown 同归 auto/
    builtin，见 ParseClipboardSetting / ParseStatusLineMode）。cli schema 已经
    把这五个键的坏值拦在启动前（退出码 3），到这里的坏值只可能来自非 CLI
    调用方，所以不必再报错——但也不能静默，见下面段集那条。 }
  Result.Clipboard := ParseClipboardSetting(C.GetStr('clipboard'));
  Result.LineMode := ParseStatusLineMode(C.GetStr('status_line'));
  { 数组键缺省/元素全坏都经 ParseStatusLineItems 落回 StatusLineItemsDefault，
    不落空数组——空数组会让状态行整条空掉。丢弃的元素**必须让用户看见**：
    三仓没有一家让坏配置值静默消失（grok 把它画成状态行的一行 problem、
    opencode 降级同时 logWarning、codex 已知键坏值干脆拒启动），而本键是
    cvStrArray、schema 不校验元素，cli 那道闸在这里是空的——真出现「配了
    段名却什么都没变」时，只有解析侧能说清。Problem 交给装配点写 stderr。 }
  LRaw := C.GetStrArray('status_line_items');
  Result.LineItems := ParseStatusLineItems(LRaw);
  { 丢弃数用解析单源自己数（TryParseStatusLineItem 是「这个名字合不合法」
    的唯一真相），**不能**拿 Length(raw) - Length(parsed) 减——元素全坏时
    ParseStatusLineItems 会用缺省五段顶替，差值反而是负的（门测
    'all-bogus still noted' 当场抓到），那种情况下真正的事实是「一个都没认出来」。 }
  LDropped := 0;
  for LI := 0 to High(LRaw) do
    if not TryParseStatusLineItem(LRaw[LI], LItem) then
      Inc(LDropped);
  if LDropped > 0 then
  begin
    { 合法名单由枚举单源拼出（新增段名只改枚举 + 解析 + 渲染，文案自动跟随）。 }
    LNames := '';
    for LItem := Low(TStatusLineItem) to High(TStatusLineItem) do
    begin
      if LNames <> '' then
        LNames := LNames + '/';
      LNames := LNames + StatusLineItemName(LItem);
    end;
    Result.Problem := 'config `status_line_items` 有 ' + IntToStr(LDropped) +
      ' 个段名无法识别已丢弃（合法段名：' + LNames + '）';
  end;
  { padding 在 Int64 空间先钳后转：GetInt 回 Int64，直接窄转 Integer 会在
    越界值上静默截断。cli schema 已限 0..16，但本函数也被门测与将来的调用
    方直接调，钳制得在这一侧自足（钳制单源仍归 ClampStatusPadding，渲染
    侧 ApplyStatusLine 再钳一次不冲突——幂等）。 }
  LPad := C.GetInt('status_line_padding', CODE888_STATUS_PADDING_DEFAULT);
  if LPad < CODE888_STATUS_PADDING_MIN then
    LPad := CODE888_STATUS_PADDING_MIN
  else if LPad > CODE888_STATUS_PADDING_MAX then
    LPad := CODE888_STATUS_PADDING_MAX;
  Result.LinePadding := Integer(LPad);
  Result.LineCommand := C.GetStr('status_line_command');
  { 刷新秒同样先钳：0 会让外部命令进程被反复拉起（活性门每 tick 都过），
    schema 限 CODE888_INTERVAL_MIN_SEC..MAX，这侧再钳一次兜住非 CLI 路径。 }
  LPad := C.GetInt('status_line_refresh', CODE888_INTERVAL_DEFAULT_SEC);
  if LPad < CODE888_INTERVAL_MIN_SEC then
    LPad := CODE888_INTERVAL_MIN_SEC
  else if LPad > CODE888_INTERVAL_MAX_SEC then
    LPad := CODE888_INTERVAL_MAX_SEC;
  Result.LineRefreshSec := Integer(LPad);
  { t13t：`keybinds.<动作>` 六键。schema 只登记存在性（cvStr，值不校验——
    合法键串的词表在 keybinds 单元，schema 侧复刻一份必然漂移；未知动作名
    由 TrySetKeybind 结构层拒，同样不经 schema）。缺键 = 不调 TrySet = 沿默认；
    显式空 = 解绑；坏值 = 拒收沿默认 + Problem 逐条记（装配点写 stderr）。 }
  ResolveKeybind(C, 'cancel', Result.Keybinds, Result.Problem);
  ResolveKeybind(C, 'subview_next', Result.Keybinds, Result.Problem);
  ResolveKeybind(C, 'scroll_top', Result.Keybinds, Result.Problem);
  ResolveKeybind(C, 'scroll_bottom', Result.Keybinds, Result.Problem);
  ResolveKeybind(C, 'command_palette', Result.Keybinds, Result.Problem);
  ResolveKeybind(C, 'help', Result.Keybinds, Result.Problem);
  { T4.5：键位冲突只报不拒（codex keymap.rs 运行时唯一性模型）——配置原值
    保留，启动 Problem 载一行可操作行文，装配点写 stderr。 }
  LKeyConflict := KeybindConflictText(Result.Keybinds);
  if LKeyConflict <> '' then
  begin
    if Result.Problem <> '' then
      Result.Problem := Result.Problem + '; ';
    Result.Problem := Result.Problem + LKeyConflict;
  end;
  { E4 `tui.editor.*` 十六键：行为键缺省/坏值都落 EditorOptionsDefault 的
    同名字段（GetBool/GetInt 的缺省参数），颜色键走单点解析；最后统一钳制
    （唯一钳制实现 = EditorOptionsNormalize）。Problem 只由颜色坏值产生。 }
  Result.Editor.LineNumbers :=
    C.GetBool(kConfigKeyTuiEditorLineNumbers, Result.Editor.LineNumbers);
  Result.Editor.SignColumn :=
    C.GetBool(kConfigKeyTuiEditorSignColumn, Result.Editor.SignColumn);
  Result.Editor.GutterPad :=
    Integer(C.GetInt(kConfigKeyTuiEditorGutterPad, Result.Editor.GutterPad));
  Result.Editor.TabWidth :=
    Integer(C.GetInt(kConfigKeyTuiEditorTabWidth, Result.Editor.TabWidth));
  Result.Editor.CursorLine :=
    C.GetBool(kConfigKeyTuiEditorCursorLine, Result.Editor.CursorLine);
  Result.Editor.ColorColumn :=
    Integer(C.GetInt(kConfigKeyTuiEditorColorColumn, Result.Editor.ColorColumn));
  Result.Editor.EolMarks :=
    C.GetBool(kConfigKeyTuiEditorEolMarks, Result.Editor.EolMarks);
  Result.Editor.Wrap :=
    C.GetBool(kConfigKeyTuiEditorWrap, Result.Editor.Wrap);
  Result.Editor.ScrollOff :=
    Integer(C.GetInt(kConfigKeyTuiEditorScrollOff, Result.Editor.ScrollOff));
  Result.Editor.HighlightMaxLines :=
    Integer(C.GetInt(kConfigKeyTuiEditorHighlightMaxLines,
      Result.Editor.HighlightMaxLines));
  ApplyEditorColor(kConfigKeyTuiEditorColorGutter, Result.Editor.GutterFg,
    Result.Editor.HasGutterFg);
  ApplyEditorColor(kConfigKeyTuiEditorColorGutterCurrent,
    Result.Editor.GutterCurrentFg, Result.Editor.HasGutterCurrentFg);
  ApplyEditorColor(kConfigKeyTuiEditorColorCursorLine,
    Result.Editor.CursorLineBg, Result.Editor.HasCursorLineBg);
  ApplyEditorColor(kConfigKeyTuiEditorColorColorColumn,
    Result.Editor.ColorColumnBg, Result.Editor.HasColorColumnBg);
  ApplyEditorColor(kConfigKeyTuiEditorColorEol, Result.Editor.EolFg,
    Result.Editor.HasEolFg);
  ApplyEditorColor(kConfigKeyTuiEditorColorSign, Result.Editor.SignFg,
    Result.Editor.HasSignFg);
  EditorOptionsNormalize(Result.Editor);
end;

procedure ResolveKeybind(const ACfgObj: TObject; const AActionName: string;
  var AMap: TKeybindMap; var AProblem: string);
var
  C: TConfig;
  LKey, LVal: string;
begin
  { 不透明借用：nil = 无配置，沿默认，连 Problem 都不记（无配置启动零噪音）。 }
  if ACfgObj = nil then
    Exit;
  C := TConfig(ACfgObj);
  LKey := 'keybinds.' + AActionName;
  { 缺键用来源层区分：GetStr 的缺省只有 ''，而 '' 恰是合法的解绑值——必须先问
    有没有这个键，否则「没配」会被误读成「解绑」。GetOrigin 无键回 'default'
   （见 config.pas:208），有键回 env/文件层名。 }
  if C.GetOrigin(LKey) = 'default' then
    Exit;
  LVal := C.GetStr(LKey);
  if TrySetKeybind(AMap, AActionName, LVal) then
    Exit;
  { 到这里只剩非法键值（未知动作名调方不会传，传了也是同一条拒收）。Problem
    累加：四键各自一条，用户一次配错多个时全看得见。 }
  if AProblem <> '' then
    AProblem := AProblem + '; ';
  AProblem := AProblem + 'config `' + LKey + '` 值 "' + LVal +
    '" 无法识别已沿默认（合法如 ctrl+c / tab / ctrl+home / 单字符，空串=解绑）';
end;

function LaunchTui(const AThemeId: TTuiThemeId; const ACfgObj: TObject): Integer;
begin
  Result := LaunchTuiSock(AThemeId, ACfgObj, '');
end;

{ P2-15 tui 跟随链路覆盖实现（见上注）：唯一行为差 = UDS 决议显式臂
  由调用方 `--uds` 供给（经 `TuiUdsResolveSock` 单源收敛；缺省/空与旧
  调用同值，旧 LaunchTui 语义逐字保留）。 }
function LaunchTuiSock(const AThemeId: TTuiThemeId; const ACfgObj: TObject;
  const AUdsSock: string; const AAddr: string; APort: UInt16;
  const AModel: string; const AEffort: string;
  const ASessionId: string): Integer;
var
  Th: TTuiTheme;
  Sess: TuiSession;
  Br: TRuntimeBridge;
  BrPort: IRuntimePort;
  Lp: TuiAppLoop;
  { T6.2 L4：编辑器 LSP 装配控制器（唯一持有 client；随 loop 同生命周期）。 }
  LspCtl: TLspEditorCtl;
  LO: TTerminalOptions;
  LProfileOverride: string;
  LProfileHint: string;
  LAllowlistExplicitEmpty: Boolean;
  GM: IGitManager;
  LRoots: TStringArray;
  LRootsCfg: TStringArray;
  LN, LI: Integer;
  LPres: TTuiPresentationCfg;
  Guard: TTuiTerminalGuard;
  { B170: 后端进入失败记录（clean-tui 无可用终端等；窄捕 ETuiBackend，
    非常见 bug 仍抛 backtrace；正常收尾后统一判，不扰释放顺序） }
  LEnterFailed: Boolean;
  LEnterErr: string;
  { P2-164：终端诊断启动行（有 issue 才写；零 issue 零输出）。 }
  LDocCaps: TTermCaps;
  LDocIssues: TuiTermDoctorIssueSet;
  LDocTmux, LDocSsh: Boolean;

  { K93：候选根追加（去重交给 TProjectRegistry 构建期） }
  procedure AddRoot(const R: string);
  begin
    if R = '' then
      Exit;
    System.SetLength(LRoots, LN + 1);
    LRoots[LN] := R;
    Inc(LN);
  end;

begin
  { B170 fail-closed: stdout 非终端直接干净退出 2，不进装配（装配含会话
    落盘与 stdin 交互确认，无终端下全是副作用噪音）；ACfgObj 所有权随早退
    释放（Free nil-safe）。stdin 坏等残余进入失败由 Lp.Run 侧窄捕兜底。 }
  if not platform_console_is_terminal(STDOUT_FD) then
  begin
    WriteLn(StdErr, 'error: tui requires a terminal (stdout is not a TTY)');
    ACfgObj.Free;
    Exit(2);
  end;
  LEnterFailed := False;
  LEnterErr := '';
  { 长期机制第 3 轮（真 tmux 观察）：core 默认 TConsoleLogger 在 selInfo
    打 `[INFO] [OpenSSL] SSL Context created` 到 stdout，TUI 接管终端后会
    混进 composer 行、把「输入消息」提示顶没（realuse-r3 屏证据 +
    scripts/realuse/check_tui_no_ssl_log.py 失败优先门）。
    复用 core 既有 `TSecurityLog.SetMinLevel`：抬到 selWarning 只静音
    Info/Debug/Trace，Warning/Error/Audit/Critical（握手失败等）仍可见，
    零 core 改动、零新日志框架。仅在 TUI 进程内生效，analyze/daemon 不受影响。 }
  TSecurityLog.SetMinLevel(selWarning);
  Guard.Init;
  Guard.Enter;
  try
    try
      { T-34：呈现配置（含 tui.theme）先解析，主题 Id 取配置解析终值；
        `AThemeId` 退化为「无配置/坏值」缺省，既有调用签名不变。 }
      LPres := ResolvePresentation(ACfgObj, AThemeId);
      { P2-170：`tui.reduced_motion` → motion 全局开关（唯一生产写点）。
        渲染侧 anim 口已接 SpinnerFrameRM/AnimGate；必须在会话创建与首帧前
        生效。无条件写（含 False），故「关」与既有启动零差异、同进程重复
        启动也不残留上一轮值。 }
      SetReducedMotion(LPres.ReducedMotion);
      Th := TuiThemeBuild(LPres.ThemeId);
      Sess := TuiSession.Create(Th);
      try
        { P2-165：把配置解析终值的规范别名回写会话态（picker 行首标记 /
          持久化回执都读 State.Theme.Current；控件已按 Th 构造，等价换装）。 }
        Sess.SetTheme(Th, LPres.ThemeName);
  { 呈现设置取缺省（nil 等价）；运行时装配经不透明桥，不直读 config }
  { 呈现配置装配面（t13r）：config `clipboard` + `status_line*` 六键一次
    灌齐。此前此处逐条写死（csAuto / '' / 缺省间隔 / 状态行压根不碰），而
    会话侧三条缝早已建好并门测——schema 合法、渲染侧读得到，就是没人把
    配置灌进去。三条缝的调用顺序照旧（命令配置在视口更新前，剪贴板/状态行
    在 keybinds 前），确保首帧就是配置后的样子。
    T-34：LPres 已在会话创建前解析（主题需要），这里只消费剩余字段。 }
  { 降级说明落 stderr、不阻断启动（三仓一致：grok 画状态行 problem 行、
    opencode logWarning 后降级、codex 已知键坏值才拒启动）。位置就在信任
    档位确认那段 WriteLn 旁边——首帧之前，终端还没进 alt screen，写出去
    不会被帧覆盖掉。 }
  if LPres.Problem <> '' then
    WriteLn(StdErr, 'warning: ', LPres.Problem);
  { P2-164：终端诊断启动行（低风险路径）——有可修 issue 才写一行；全能力
    零输出。与上一条警告同位：进 alt screen 前写 stderr，退出后仍在
    scrollback；不占 TUI 帧、不改状态、不写文件（修复走 /doctor）。 }
  LDocIssues := TuiDoctorScanEnv(LDocCaps, LDocTmux, LDocSsh);
  { 已按 /doctor 落盘的用户不再重复提示（文件里已有全部命令 = 无待办）。 }
  if LDocIssues <> [] then
    LDocIssues := TuiDoctorPendingIssues(LDocIssues,
      TuiDoctorResolveConfigPath(GetEnv('HOME'), GetEnv('XDG_CONFIG_HOME')));
  if LDocIssues <> [] then
  begin
    WriteLn(StdErr, 'warning: ',
      TuiTermDoctorStartupTextFor(LDocIssues));
    { stderr 重定向到文件时是块缓冲；启动行必须在进 alt screen 前可见。 }
    Flush(StdErr);
  end;
  { 设置注册表生产消费：默认播种后查文档联动门（全文档故正常零输出零噪音）。
    T-34：随后把四个接线键的**真实生效值**写入注册表，Ctrl+, 面板显示
    的就是这份值（同一份 LPres，杜绝面板与实际漂移）。 }
  EnsureDefaultSettings;
  if SettingsUndocumentedCount(DefaultSettings) > 0 then
    WriteLn(StdErr, 'warning: settings registry has undocumented entries');
  SettingsSetGlobalEffective('tui.theme', LPres.ThemeName);
  SettingsSetGlobalEffective('tui.animations', OnOffWord(LPres.Animations));
  SettingsSetGlobalEffective('tui.reduced_motion',
    OnOffWord(LPres.ReducedMotion));
  SettingsSetGlobalEffective('tui.mouse', OnOffWord(LPres.Mouse));
  SettingsSetGlobalEffective('tui.scroll.step',
    IntToStr(LPres.ScrollWheelLines));
  { E4：`tui.editor.*` 十六键生效值同源登记（面板显示 = 实际装配值）。 }
  SettingsSetGlobalEffective(kConfigKeyTuiEditorLineNumbers,
    OnOffWord(LPres.Editor.LineNumbers));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorSignColumn,
    OnOffWord(LPres.Editor.SignColumn));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorGutterPad,
    IntToStr(LPres.Editor.GutterPad));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorTabWidth,
    IntToStr(LPres.Editor.TabWidth));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorCursorLine,
    OnOffWord(LPres.Editor.CursorLine));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorColorColumn,
    IntToStr(LPres.Editor.ColorColumn));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorEolMarks,
    OnOffWord(LPres.Editor.EolMarks));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorWrap,
    OnOffWord(LPres.Editor.Wrap));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorScrollOff,
    IntToStr(LPres.Editor.ScrollOff));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorHighlightMaxLines,
    IntToStr(LPres.Editor.HighlightMaxLines));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorColorGutter,
    EditorColorWord(LPres.Editor.GutterFg, LPres.Editor.HasGutterFg));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorColorGutterCurrent,
    EditorColorWord(LPres.Editor.GutterCurrentFg,
    LPres.Editor.HasGutterCurrentFg));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorColorCursorLine,
    EditorColorWord(LPres.Editor.CursorLineBg, LPres.Editor.HasCursorLineBg));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorColorColorColumn,
    EditorColorWord(LPres.Editor.ColorColumnBg,
    LPres.Editor.HasColorColumnBg));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorColorEol,
    EditorColorWord(LPres.Editor.EolFg, LPres.Editor.HasEolFg));
  SettingsSetGlobalEffective(kConfigKeyTuiEditorColorSign,
    EditorColorWord(LPres.Editor.SignFg, LPres.Editor.HasSignFg));
  Sess.ConfigureStatusCommand(LPres.LineCommand, GetCwd, LPres.LineRefreshSec);
  Sess.UpdateViewport(Sess.State.View.Width, Sess.State.View.Height);
  Sess.ApplyClipboard(LPres.Clipboard);
  Sess.ApplyEditorOptions(LPres.Editor);
  Sess.ApplyStatusLine(LPres.LineMode, LPres.LineItems, LPres.LinePadding);
  Sess.SetKeybinds(LPres.Keybinds);
  { T-34：三个新消费点（动画初始态 / 鼠标接管 / 滚轮步长）。 }
  Sess.AnimationsEnabled := LPres.Animations;
  Sess.SetMouseEnabled(LPres.Mouse);
  Sess.SetScrollWheelLines(LPres.ScrollWheelLines);
  { 信任档位确认下沉 policy（只读装配：生效串经 policy 解析确认后注入桥） }
  LProfileOverride := ResolveTrustedProfileOverride(TConfig(ACfgObj));
  { R-B16/R-B18：profile 未配置/read-only 时告知「逐次确认」与可照做路径
    （不改任何裁决；进 alt screen 前写 stderr，退出后仍在 scrollback）。
    真 LLM 真 tmux 实测：未配 profile 时只读 ListDir 也弹确认、BOOT 零提示。 }
  LProfileHint := TuiProfileHintText(LProfileOverride);
  if LProfileHint <> '' then
  begin
    WriteLn(StdErr, 'note: ', LProfileHint);
    Flush(StdErr);
  end;
  { R-B22：信任档 + Exec 白名单空 → 启动告知（否则「配了 full-access 仍
    跑不了命令」无解释；不改默认值，只告知配置键）。 }
  { R-B27b：ACfgObj 可为 nil（全新机器没有任何 config 层）——旧代码直接
    TConfig(nil).GetOrigin 解引用 nil 崩溃；nil 等价于「未显式配置」。 }
  LAllowlistExplicitEmpty := False;
  if ACfgObj <> nil then
    LAllowlistExplicitEmpty := TuiAllowlistExplicitEmpty(
      TConfig(ACfgObj).GetOrigin('tools.exec_allowlist'),
      Length(TConfig(ACfgObj).GetStrArray('tools.exec_allowlist')));
  LProfileHint := TuiExecAllowlistHintText(LProfileOverride,
    LAllowlistExplicitEmpty);
  if LProfileHint <> '' then
  begin
    WriteLn(StdErr, 'note: ', LProfileHint);
    Flush(StdErr);
  end;
  try
    Br := TRuntimeBridge.Create(Code888Home, GetCwd, ACfgObj, LProfileOverride,
      AModel, AEffort, True, ASessionId);
  except
    { T-23：非法 --model/--effort 或配置值 → 干净退出 1（带可用清单），
      不回退到半装配终端；Sess/ACfg 由外层 finally 释放。
      T-14：首装已移入后台（非法值经装载失败相位回显，不再阻断首帧）；
      此处保留同步装配点的 fail-fast 语义。 }
    on E: EInvalidArgument do
    begin
      WriteLn(StdErr, 'error: ', E.Message);
      Exit(1);
    end;
  end;
  BrPort := Br;
  { K93：多根注册表装配——cwd + 其 git 项目身份根（K95 起 linked worktree
    经 common dir 归一：worktree 启动自动并入主仓根，双向互见；主仓场景
    行为不变）+ config `session.project_roots` 显式登记（policy 纯函数，
    R7 恢复：ea82c9b 去 config 重构误删此腿致 e2e-move-changes 恒红）。
    管理器初始化失败 → 不装配（move fail-closed，TUI 照常） }
  GM := NewGitManager;
  if GM.Initialize then
  begin
    LN := 0;
    SetLength(LRoots, 0);
    AddRoot(GetCwd);
    AddRoot(ResolveProjectKeys(GM, GetCwd).IdentityRoot);
    LRootsCfg := ResolveProjectRoots(TConfig(ACfgObj));
    for LI := 0 to System.Length(LRootsCfg) - 1 do
      AddRoot(LRootsCfg[LI]);
    Br.SetProjectRoots(GM, LRoots);
  end;
  Sess.OnPickerDelete := @Br.DeleteSessionById;   { 刀 62 两段式删除出口 }
  Sess.OnPickerRename := @Br.RenameSessionById;   { K84 重命名子模态出口 }
  Sess.OnPickerMove := @Br.MoveSessionById;       { K93 跨根迁移子模态出口 }
  try
    Lp := TuiAppLoop.Create(Sess, BrPort, Th);
    { T6.2 L4：按 env 决议是否起 LSP（默认关）。构造不起进程；端口恒非 nil
      （未启用/失败回落空端口）。 }
    LspCtl := TLspEditorCtl.Create(GetCwd,
      GetEnv('CODE888_TUI_LSP_ENABLED') = '1',
      GetEnv('CODE888_TUI_LSP_SERVERS'));
    Lp.SetEditorLspPort(LspCtl.Port);
    { T6.2 L4：开面时按扩展名 lazy 起 server 并把新 bridge 端口换进 loop
      （构造期注入的是静态空端口快照；不接此钩子则 env 开启也永不启动）。 }
    Lp.SetEditorGitDiff(@code888.tui.runtimeport.TuiEditorGitDiffHunks);   { T7.4 L1：git gutter }
    Lp.SetEditorLspEnsure(@LspCtl.EnsureAndPort);
    { T6.4 L2：initialize 原文经同一装配点的第二个窄回调注入 loop。 }
    Lp.SetEditorLspInitJson(@LspCtl.InitResultJson);
    { T6 UI 可开：命令面板开关（第三个窄回调；默认仍由 env 决定，零进程）。 }
    Lp.SetEditorLspToggle(@LspCtl.ToggleEnabled);
    try
      { D-UDS-L1 UDS 跟随链路一次决议（首帧前注入；显式路径优先，
        否则缺省 Code888Home 下 codeServer888.sock，空即 --local；
        token 只读不生成；失败 fail-closed 走本地，loop 内静默）。
        P2-15：显式臂由 `--uds` 供给（AUdsSock 经 `TuiUdsResolveSock`
        单源收敛；缺省/空与旧调用同值）。
        P2-30 TCP 臂（AAddr/APort 双给即 TCP 跟随：UDS 链路注空
        （本地），TCP 端点经 SetFollowTcp 注入；单给/空串非法态调用方
        已裁决，此处双给即信）。 }
      if (Trim(AAddr) <> '') and (APort <> 0) then
      begin
        Lp.SetUdsLink('', TuiUdsLocalToken(Code888Home));
        Lp.SetFollowTcp(AAddr, APort);
      end
      else
        Lp.SetUdsLink(
          TuiUdsResolveSock(AUdsSock, Code888Home),
          TuiUdsLocalToken(Code888Home));
      { S38+：请求 DECSET 2004 bracketed paste——终端粘贴整包落地
        （core 默认 off；开启后粘贴不再逐字符触发快捷键） }
      LO := Lp.TerminalOptions;
      LO.BracketedPaste := True;
      { T-34：`tui.mouse=false` 时终端不请求鼠标跟踪（tmMouseNone）；
        会话侧另有第二道闸，外部已开的鼠标报告也不会改状态。 }
      if not LPres.Mouse then
        LO.MouseMode := tmMouseNone;
      Lp.TerminalOptions := LO;
      try
        Lp.Run;
      except
        { B170 兜底：stdout 是终端但进入仍失败（如 stdin 不可 raw 化）——
          干净退出 2，词面沿用 core 原文不臆造；释放顺序照常走完再判 }
        on E: ETuiBackend do
        begin
          LEnterFailed := True;
          LEnterErr := E.Message;
        end;
      end;
    finally
      Lp.Free;
      LspCtl.Free;
    end;
  finally
    Br.Free;
    BrPort := nil;
  end;
      finally
        Sess.Free;
      end;
    finally
      { 不透明配置消费完毕（桥各 NewBound 已读）；cli 移交后不再持有 }
      ACfgObj.Free;
    end;
    if LEnterFailed then
    begin
      WriteLn(StdErr, 'error: tui: ', LEnterErr);
      Exit(2);
    end;
    Result := 0;
  finally
    Guard.Leave;
  end;
end;

{ P2-30 tui 跟随 TCP 臂实现（见上注；经 LaunchTuiSock 同装配复用，
  AUdsSock 空即 UDS 本地，TCP 端点双给即信——调用方 ParseTuiOptions
  已裁决，此处不二次裁决）。 }
function LaunchTuiTcp(const AThemeId: TTuiThemeId; const ACfgObj: TObject;
  const AAddr: string; APort: UInt16; const AModel: string;
  const AEffort: string; const ASessionId: string): Integer;
begin
  Result := LaunchTuiSock(AThemeId, ACfgObj, '', AAddr, APort, AModel, AEffort,
    ASessionId);
end;

end.