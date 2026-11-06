{**
 * tui.keybinds — 全局动作键位配置（Wave 4 刀 16 + T8 F6）。
 *
 * v1 可重绑动作（全局单键四件）：cancel / subview_next / scroll_top /
 * scroll_bottom。键值词表：esc/enter/tab/backspace/delete/up/down/left/
 * right/home/end/pageup/pagedown + ctrl+<单字符> + 单字符（大小写不敏感）。
 * 未知动作/非法键值一律拒绝（fail-closed，沿用默认）。
 * 生效：TuiMapKeyBinds 先查自定义（命中即覆盖默认映射），否则回落
 * TuiMapKey（默认表零漂移）；装配见 tui.launch `keybinds.<动作>`。
 *
 * T8 裁决（F6 全量重绑；leader 序列/帮助视图待 T4.5 重新设计）：
 * 曾有 `TKeybindMap.Leader` + `KeybindLeaderIsPrefix/Match` + `TLeaderState`
 * + `KeybindHelpRows*`，但生产零消费者（仅门测直调），R882 T0.6 已撤下；
 * `keybinds.leader` 不再是已落地能力，T4.5 以正式命令面板/帮助面设计重新引入。
 * 全量表 `KeybindActionAll` + 反查 `KeybindSpecText/KeybindMapText` 保留。
 *
 * 对照 opencode keybinds（借动作→键表义；leader 形借其前缀思想，
 * 拒绝默认开——T4.5 重新设计时再定默认）。
 *}

{$mode objfpc}{$H+}

unit code888.tui.keybinds;

interface

uses
  nextpas.core.tui.event,
  nextpas.core.text.conv,
  code888.tui.port,
  code888.tui.input;

type
  TKeybindAction = (kbaCancel, kbaSubviewNext, kbaScrollTop, kbaScrollBottom,
    kbaCommandPalette, kbaHelp);

  { 解析后键型（与 TKeyEvent 同形子集） }
  TKeySpec = record
    Code: TKeyCodeKind;
    Ch: LongWord;            { kcChar 有效 }
    Ctrl: Boolean;
    Alt: Boolean;
    { T4.5：Shift 修饰（additive；旧解析恒 False）。SpecMatches 兼容规则：
      声明 Shift=True 时要求事件带 kmShift；声明 False 时**忽略**事件
      Shift（既有 ctrl+shift+c 仍命中 cancel，行为零变）。 }
    Shift: Boolean;
    { t13t：显式解绑标记——`keybinds.cancel = ""` 表示「关掉这个动作」，
      而不是「没配」。record 铺 Default 时恒 False，只有 TrySetKeybind 的
      空串分支能置 True；MatchKeybind 遇 True 直接判不中（见该函数注）。 }
    Unbound: Boolean;
  end;

  TKeybindMap = record
    Cancel: TKeySpec;
    SubviewNext: TKeySpec;
    ScrollTop: TKeySpec;
    ScrollBottom: TKeySpec;
    { T4.5：命令面板 / 帮助 overlay（默认 ctrl+shift+p / ctrl+k）。 }
    CommandPalette: TKeySpec;
    Help: TKeySpec;
  end;

{ T8 全量表：动作枚举序（与 KeybindActionName/TryParseKeybindAction 同序；
  供帮助视图与往返门测遍历）。T4.5 追加 command_palette/help 两动作。 }
const
  KeybindActionAll: array[0..5] of TKeybindAction =
    (kbaCancel, kbaSubviewNext, kbaScrollTop, kbaScrollBottom,
     kbaCommandPalette, kbaHelp);

function KeybindActionName(AAction: TKeybindAction): string;
function TryParseKeybindAction(const AName: string;
  out AAction: TKeybindAction): Boolean;

{ 键值解析（纯函数；'ctrl+c' / 'tab' / 'ctrl+home' / 'x'；其余 False） }
function ParseKeybindValue(const AValue: string; out ASpec: TKeySpec): Boolean;

{ 默认表（与 TuiMapKey 现映射逐项一致：cancel=ctrl+c / subview_next=tab /
  scroll_top=ctrl+home / scroll_bottom=ctrl+end） }
function DefaultKeybinds: TKeybindMap;

{ 单项覆盖（未知动作/非法键值=False，原表不动）。
  t13t：空串/纯空白值 = **显式解绑**（返回 True，原动作标 Unbound），不是拒绝。
  三仓一致：codex `[]`、opencode `false`/`"none"`——「关掉默认键」必须有写法，
  否则用户永远去不掉 Ctrl+C；CONTRACT 原来写的「空值=未设」正是这个缺口。 }
function TrySetKeybind(var AMap: TKeybindMap; const AActionName,
  AValue: string): Boolean;

{ 键事件 → 自定义命中（命中置 True + 对应 TTuiAction；未命中 False） }
function MatchKeybind(const AMap: TKeybindMap; const AKey: TKeyEvent;
  out AAction: TTuiAction): Boolean;

{ T8 单键值反查（ParseKeybindValue 的逆：Unbound → ''；
  其余按 ctrl+/alt+/具名/单字符回写；供 MapText 与帮助行） }
function KeybindSpecText(const ASpec: TKeySpec): string;

{ T8 全量表文本（四行 `动作名=键名字串`，LF 分隔；Unbound 动作键名为空；
  供帮助视图与往返门测：Set → Text → TryParseKeybindAction /
  ParseKeybindValue 回查） }
function KeybindMapText(const AMap: TKeybindMap): string;

{ T4.5：冲突检测（纯函数，借 codex keymap.rs「运行时唯一性」模型）。
  两个非 Unbound 动作解析到同一键（Code/Ch/Ctrl/Alt/Shift 全同）→ 返回
  一行可操作行文（列出两动作名与键名，多组以 '；' 连接）；无冲突 = ''。
  只报不拒：配置保留用户原值，状态行提示冲突。 }
function KeybindConflictText(const AMap: TKeybindMap): string;

{ 带键位表的映射（自定义优先，回落 TuiMapKey；签名与 TuiMapKey 同构多一参） }
function TuiMapKeyBinds(const AKey: TKeyEvent; AViewHeight: Integer;
  const ABinds: TKeybindMap): TTuiInputMap;

{ G22 阻塞卡统一键盘契约（question/permission/取消：Tab 走行、Esc 逐级 park；
  纯函数只产判据，复用 modal 壳不新造框架；装配点为调用方既有 confirm/复核/
  模态段，默认键位零变）。 }
type
  { 三卡（grok BlockingCard 四型中 McpElicitation 经 Question 桥（见 tools.mcp 问询桥，复用 view.approval）；
    plan 批准循环属行为层待需求驱动，见 WORKBENCH §9）。 }
  TBlockCardKind = (bcQuestion, bcPermission, bcCancel);
  { Esc 逐级 park（有文本→回行；有选中→消选；其余→park 回 scrollback；
    cancel 恒 park 即 KeepRunning：关面板不停 turn）。 }
  TBlockCardEscStep = (besLeaveText, besClearSel, besPark);
{ Tab/Shift+Tab 走行（行内循环回绕；count≤0 回 0 fail-closed）。 }
function BlockCardRowNext(ACard: TBlockCardKind; ACount, ASel,
  ADelta: Integer): Integer;
{ Esc 逐级 park 判据（文本优先于选中，其余 park；cancel 恒 park）。 }
function BlockCardEscStep(ACard: TBlockCardKind; AHasText,
  AHasSel: Boolean): TBlockCardEscStep;

implementation

function KeybindActionName(AAction: TKeybindAction): string;
begin
  case AAction of
    kbaCancel: Result := 'cancel';
    kbaSubviewNext: Result := 'subview_next';
    kbaScrollTop: Result := 'scroll_top';
    kbaScrollBottom: Result := 'scroll_bottom';
    kbaCommandPalette: Result := 'command_palette';
    kbaHelp: Result := 'help';
  end;
end;

function TryParseKeybindAction(const AName: string;
  out AAction: TKeybindAction): Boolean;
var
  L: string;
begin
  Result := True;
  L := LowerCase(Trim(AName));
  if L = 'cancel' then AAction := kbaCancel
  else if L = 'subview_next' then AAction := kbaSubviewNext
  else if L = 'scroll_top' then AAction := kbaScrollTop
  else if L = 'scroll_bottom' then AAction := kbaScrollBottom
  else if L = 'command_palette' then AAction := kbaCommandPalette
  else if L = 'help' then AAction := kbaHelp
  else Result := False;
end;

function NamedCode(const AName: string; out ACode: TKeyCodeKind): Boolean;
begin
  Result := True;
  if AName = 'esc' then ACode := kcEsc
  else if AName = 'enter' then ACode := kcEnter
  else if AName = 'tab' then ACode := kcTab
  else if AName = 'backspace' then ACode := kcBackspace
  else if AName = 'delete' then ACode := kcDelete
  else if AName = 'up' then ACode := kcUp
  else if AName = 'down' then ACode := kcDown
  else if AName = 'left' then ACode := kcLeft
  else if AName = 'right' then ACode := kcRight
  else if AName = 'home' then ACode := kcHome
  else if AName = 'end' then ACode := kcEnd
  else if AName = 'pageup' then ACode := kcPageUp
  else if AName = 'pagedown' then ACode := kcPageDown
  else Result := False;
end;

function ParseKeybindValue(const AValue: string; out ASpec: TKeySpec): Boolean;
var
  L, LKey: string;
  LCtrl, LAlt, LShift: Boolean;

  function TakePrefix(var S: string; const APrefix: string): Boolean;
  begin
    Result := Copy(S, 1, Length(APrefix)) = APrefix;
    if Result then
      Delete(S, 1, Length(APrefix));
  end;

begin
  Result := False;
  ASpec := Default(TKeySpec);
  L := LowerCase(Trim(AValue));
  if L = '' then
    Exit;
  LCtrl := False;
  LAlt := False;
  LShift := False;
  while True do
  begin
    if TakePrefix(L, 'ctrl+') then
      LCtrl := True
    else if TakePrefix(L, 'alt+') then
      LAlt := True
    else if TakePrefix(L, 'shift+') then
      LShift := True
    else
      Break;
  end;
  LKey := L;
  if LKey = '' then
    Exit;
  if NamedCode(LKey, ASpec.Code) then
  begin
    { 具名键：ctrl/alt 修饰保留（如 ctrl+home），裸字符键无 Ch }
    ASpec.Ch := 0;
  end
  else if Length(LKey) = 1 then
  begin
    { 单字符：ctrl+字母走 kcChar+kmCtrl（对齐 core 单字节解析），
      alt+字母同理；裸字符走 kcChar 无修饰 }
    ASpec.Code := kcChar;
    ASpec.Ch := Ord(LKey[1]);
  end
  else
    Exit;
  ASpec.Ctrl := LCtrl;
  ASpec.Alt := LAlt;
  ASpec.Shift := LShift;
  Result := True;
end;

function SpecOf(ACode: TKeyCodeKind; ACh: LongWord; ACtrl: Boolean;
  AShift: Boolean = False): TKeySpec;
begin
  Result := Default(TKeySpec);
  Result.Code := ACode;
  Result.Ch := ACh;
  Result.Ctrl := ACtrl;
  Result.Alt := False;
  Result.Shift := AShift;
end;

function DefaultKeybinds: TKeybindMap;
begin
  Result.Cancel := SpecOf(kcChar, Ord('c'), True);
  Result.SubviewNext := SpecOf(kcTab, 0, False);
  Result.ScrollTop := SpecOf(kcHome, 0, True);
  Result.ScrollBottom := SpecOf(kcEnd, 0, True);
  { T4.5：新增两动作默认键（既有 4 动作默认键零变）。 }
  Result.CommandPalette := SpecOf(kcChar, Ord('p'), True, True);
  Result.Help := SpecOf(kcChar, Ord('k'), True, False);
end;

function TrySetKeybind(var AMap: TKeybindMap; const AActionName,
  AValue: string): Boolean;
var
  AAction: TKeybindAction;
  LSpec: TKeySpec;
begin
  Result := False;
  if not TryParseKeybindAction(AActionName, AAction) then
    Exit;
  { t13t：显式空 = 解绑（见接口注）。注意是 Trim 后的空——`'  '` 与 `''` 同义，
    别让用户去猜要几个空格。 }
  if Trim(AValue) = '' then
  begin
    case AAction of
      kbaCancel: AMap.Cancel.Unbound := True;
      kbaSubviewNext: AMap.SubviewNext.Unbound := True;
      kbaScrollTop: AMap.ScrollTop.Unbound := True;
      kbaScrollBottom: AMap.ScrollBottom.Unbound := True;
      kbaCommandPalette: AMap.CommandPalette.Unbound := True;
      kbaHelp: AMap.Help.Unbound := True;
    end;
    Result := True;
    Exit;
  end;
  if not ParseKeybindValue(AValue, LSpec) then
    Exit;
  case AAction of
    kbaCancel: AMap.Cancel := LSpec;
    kbaSubviewNext: AMap.SubviewNext := LSpec;
    kbaScrollTop: AMap.ScrollTop := LSpec;
    kbaScrollBottom: AMap.ScrollBottom := LSpec;
    kbaCommandPalette: AMap.CommandPalette := LSpec;
    kbaHelp: AMap.Help := LSpec;
  end;
  Result := True;
end;

function SpecMatches(const ASpec: TKeySpec; const AKey: TKeyEvent): Boolean;
begin
  Result := False;
  { t13t：被显式解绑的动作对任何键都不中——包括它原来的默认键。这一行必须在
    最前：Unbound 的 Code/Ch 是旧值，不先判就会继续命中旧键，解绑成空文。 }
  if ASpec.Unbound then
    Exit;
  if ASpec.Code <> AKey.Code then
    Exit;
  if (kmCtrl in AKey.Modifiers) <> ASpec.Ctrl then
    Exit;
  if (kmAlt in AKey.Modifiers) <> ASpec.Alt then
    Exit;
  { T4.5：仅当动作显式声明 Shift 时要求 kmShift；未声明时忽略事件 Shift
    （兼容既有行为：ctrl+shift+c 仍命中 cancel）。 }
  if ASpec.Shift and (not (kmShift in AKey.Modifiers)) then
    Exit;
  if ASpec.Code = kcChar then
  begin
    { core 双来源兼容（input.pas S32+）：控制字节 3/13 与字母等价 }
    if ASpec.Ctrl and (ASpec.Ch = Ord('c')) then
      Result := (AKey.Ch = 3) or (AKey.Ch = Ord('c')) or (AKey.Ch = Ord('C'))
    else if ASpec.Ctrl and (ASpec.Ch = Ord('m')) then
      Result := (AKey.Ch = 13) or (AKey.Ch = Ord('m')) or (AKey.Ch = Ord('M'))
    else if ASpec.Ch >= Ord('a') then
      Result := (AKey.Ch = ASpec.Ch) or (AKey.Ch = ASpec.Ch - 32)
    else
      Result := AKey.Ch = ASpec.Ch;
    Exit;
  end;
  Result := True;
end;

function MatchKeybind(const AMap: TKeybindMap; const AKey: TKeyEvent;
  out AAction: TTuiAction): Boolean;
begin
  Result := True;
  if SpecMatches(AMap.Cancel, AKey) then
    AAction := taCancel
  else if SpecMatches(AMap.SubviewNext, AKey) then
    AAction := taSubviewNext
  else if SpecMatches(AMap.ScrollTop, AKey) then
    AAction := taScrollTop
  else if SpecMatches(AMap.ScrollBottom, AKey) then
    AAction := taScrollBottom
  else if SpecMatches(AMap.CommandPalette, AKey) then
    AAction := taCommandPalette
  else if SpecMatches(AMap.Help, AKey) then
    AAction := taHelpOverlay
  else
    Result := False;
end;

{ T8：具名键反查（ParseKeybindValue 的 NamedCode 之逆；词表外 → False）。 }
function SpecNamedText(ACode: TKeyCodeKind; out AName: string): Boolean;
begin
  Result := True;
  case ACode of
    kcEsc: AName := 'esc';
    kcEnter: AName := 'enter';
    kcTab: AName := 'tab';
    kcBackspace: AName := 'backspace';
    kcDelete: AName := 'delete';
    kcUp: AName := 'up';
    kcDown: AName := 'down';
    kcLeft: AName := 'left';
    kcRight: AName := 'right';
    kcHome: AName := 'home';
    kcEnd: AName := 'end';
    kcPageUp: AName := 'pageup';
    kcPageDown: AName := 'pagedown';
  else
    Result := False;
    AName := '';
  end;
end;

function KeybindSpecText(const ASpec: TKeySpec): string;
var
  LName: string;
begin
  Result := '';
  if ASpec.Unbound then
    Exit;
  if ASpec.Ctrl then
    Result := Result + 'ctrl+';
  if ASpec.Alt then
    Result := Result + 'alt+';
  if ASpec.Shift then
    Result := Result + 'shift+';
  if ASpec.Code = kcChar then
  begin
    { 解析时已小写归一（LowerCase(Trim)），此处直写；不可见码点兜底 '?'。 }
    if (ASpec.Ch >= 32) and (ASpec.Ch <= 126) then
      Result := Result + Chr(ASpec.Ch)
    else
      Result := Result + '?';
    Exit;
  end;
  if SpecNamedText(ASpec.Code, LName) then
    Result := Result + LName;
end;

{ T8：按全量表取动作键型（与 MatchKeybind 的四分支同序，单源防漂移）。 }
function SpecOfAction(const AMap: TKeybindMap;
  AAction: TKeybindAction): TKeySpec;
begin
  case AAction of
    kbaCancel: Result := AMap.Cancel;
    kbaSubviewNext: Result := AMap.SubviewNext;
    kbaScrollTop: Result := AMap.ScrollTop;
    kbaCommandPalette: Result := AMap.CommandPalette;
    kbaHelp: Result := AMap.Help;
  else
    Result := AMap.ScrollBottom;
  end;
end;

function KeybindMapText(const AMap: TKeybindMap): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(KeybindActionAll) do
  begin
    if I > 0 then
      Result := Result + #10;
    Result := Result + KeybindActionName(KeybindActionAll[I]) + '=' +
      KeybindSpecText(SpecOfAction(AMap, KeybindActionAll[I]));
  end;
end;

function SpecSameKey(const A, B: TKeySpec): Boolean;
begin
  Result := (not A.Unbound) and (not B.Unbound) and
    (A.Code = B.Code) and (A.Ch = B.Ch) and
    (A.Ctrl = B.Ctrl) and (A.Alt = B.Alt) and (A.Shift = B.Shift);
end;

function KeybindConflictText(const AMap: TKeybindMap): string;
var
  LI, LJ: Integer;
  LA, LB: TKeybindAction;
begin
  Result := '';
  for LI := 0 to High(KeybindActionAll) - 1 do
    for LJ := LI + 1 to High(KeybindActionAll) do
    begin
      LA := KeybindActionAll[LI];
      LB := KeybindActionAll[LJ];
      if SpecSameKey(SpecOfAction(AMap, LA), SpecOfAction(AMap, LB)) then
      begin
        if Result <> '' then
          Result := Result + '；';
        Result := Result + '键位冲突：' + KeybindActionName(LA) + ' 与 ' +
          KeybindActionName(LB) + ' 同为 ' +
          KeybindSpecText(SpecOfAction(AMap, LA));
      end;
    end;
end;

function TuiMapKeyBinds(const AKey: TKeyEvent; AViewHeight: Integer;
  const ABinds: TKeybindMap): TTuiInputMap;
var
  LAct: TTuiAction;
begin
  if MatchKeybind(ABinds, AKey, LAct) then
  begin
    Result := Default(TTuiInputMap);
    Result.Handled := True;
    Result.Action := LAct;
    { scroll 家族需视口高（与 TuiMapKey PageUp/Down 同口径）；单键重绑
      模仿 ctrl+home/end 绝对语义，Arg=0（dispatch 侧绝对跳转） }
    if (LAct = taScrollTop) or (LAct = taScrollBottom) then
      Result.Arg := 0;
    Exit;
  end;
  Result := TuiMapKey(AKey, AViewHeight);
end;

function BlockCardRowNext(ACard: TBlockCardKind; ACount, ASel,
  ADelta: Integer): Integer;
begin
  if ACount <= 0 then
    Exit(0);
  Result := (ASel + ADelta) mod ACount;
  if Result < 0 then
    Result := Result + ACount;
end;

function BlockCardEscStep(ACard: TBlockCardKind; AHasText,
  AHasSel: Boolean): TBlockCardEscStep;
begin
  if ACard = bcCancel then
    Exit(besPark);
  if AHasText then
    Exit(besLeaveText);
  if AHasSel then
    Exit(besClearSel);
  Result := besPark;
end;

end.
