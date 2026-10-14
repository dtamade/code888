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
 * T8 裁决（F6 leader 序列 + 全量重绑 + 帮助视图；默认键位零变）：
 * v1 注记「拒 leader 序列」到此为止——leader 以「默认关的两键前缀」
 * 形态引入（`TKeybindMap.Leader` 默认 Unbound，`keybinds.leader` 可设；
 * 空串 = 解绑回默认关，与四动作 t13t 同形）。两键序列纯函数
 * （`KeybindLeaderIsPrefix/KeybindLeaderMatch` 无时钟）：超时/他键丢弃
 * Pending 由调用方 `session.keyroute` 既有时钟执行，本单元不持钟。
 * 全量表 `KeybindActionAll` + 反查 `KeybindSpecText/KeybindMapText` +
 * 帮助行 `KeybindHelpRows`（调用方既有 modal 壳消费，不新造框架）。
 *
 * 对照 opencode keybinds（借动作→键表义；leader 形借其前缀思想，
 * 拒绝默认开——本仓 leader 默认 Unbound，显式设才生效）。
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
  TKeybindAction = (kbaCancel, kbaSubviewNext, kbaScrollTop, kbaScrollBottom);

  { 解析后键型（与 TKeyEvent 同形子集） }
  TKeySpec = record
    Code: TKeyCodeKind;
    Ch: LongWord;            { kcChar 有效 }
    Ctrl: Boolean;
    Alt: Boolean;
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
    { T8 leader 前缀键（默认解绑 Unbound=True 即默认关；`keybinds.leader`
      可设；两键序列的首键。不是动作，故不在 KeybindAction 枚举内）。 }
    Leader: TKeySpec;
  end;

  { T8 leader 待决瞬态（调用方 keyroute 自持；Pending 由首键命中置位，
    超时/他键由调用方既有时钟丢弃——本单元纯函数无时钟，见 LeaderMatch 注）。 }
  TLeaderState = record
    Pending: Boolean;
    SinceMs: QWord;
  end;

  { T8 帮助行（标题 + 四动作 + leader；默认表下 6 行；调用方既有 modal
    渲染面消费，装配点见 KeybindHelpRows 注）。 }
  TKeybindHelpRows = array of string;

{ T8 全量表：四动作枚举序（与 KeybindActionName/TryParseKeybindAction 同序；
  供帮助视图与往返门测遍历；leader 是前缀键不是动作，不在表中）。 }
const
  KeybindActionAll: array[0..3] of TKeybindAction =
    (kbaCancel, kbaSubviewNext, kbaScrollTop, kbaScrollBottom);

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
  否则用户永远去不掉 Ctrl+C；CONTRACT 原来写的「空值=未设」正是这个缺口。
  T8：动作名另接受 'leader'（前缀键，不在四动作枚举内；空串 = 解绑回默认关）。 }
function TrySetKeybind(var AMap: TKeybindMap; const AActionName,
  AValue: string): Boolean;

{ 键事件 → 自定义命中（命中置 True + 对应 TTuiAction；未命中 False） }
function MatchKeybind(const AMap: TKeybindMap; const AKey: TKeyEvent;
  out AAction: TTuiAction): Boolean;

{ T8 leader 前缀命中（键 == Leader 且 Leader 非 Unbound → True；纯函数） }
function KeybindLeaderIsPrefix(const AMap: TKeybindMap;
  const AKey: TKeyEvent): Boolean;

{ T8 两键序列命中（首键 == Leader 且次键命中四动作任一绑定 → True + 动作；
  长度非 2 / 首键非前缀 / 次键无绑定 → False。纯函数无时钟：超时由调用方
  keyroute 既有时钟丢弃 Pending，见 TLeaderState 注）。 }
function KeybindLeaderMatch(const AMap: TKeybindMap;
  const ASeq: array of TKeyEvent; out AAction: TTuiAction): Boolean;

{ T8 单键值反查（ParseKeybindValue 的逆：Unbound → ''；
  其余按 ctrl+/alt+/具名/单字符回写；供 MapText 与帮助行） }
function KeybindSpecText(const ASpec: TKeySpec): string;

{ T8 全量表文本（四行 `动作名=键名字串`，LF 分隔；Unbound 动作键名为空；
  供帮助视图与往返门测：Set → Text → TryParseKeybindAction /
  ParseKeybindValue 回查） }
function KeybindMapText(const AMap: TKeybindMap): string;

{ T8 帮助行（标题行 + 四动作行 `动作名 = 键名/已解绑` + leader 行；
  leader 未设时行文 `leader = 已解绑 (默认关)`；默认表下 6 行。
  装配点：调用方既有 modal 壳渲染（`code888.tui.modal` 几何 +
  session.view 装配），本函数只产行文本，不碰渲染面。 }
function KeybindHelpRows(const AMap: TKeybindMap): TKeybindHelpRows;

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
{ G22 工作台帮助行（既有 6 行 + 三卡行；默认表下 9 行；调用方既有 modal 壳消费）。 }
function KeybindHelpRowsWorkbench(const AMap: TKeybindMap): TKeybindHelpRows;

implementation

function KeybindActionName(AAction: TKeybindAction): string;
begin
  case AAction of
    kbaCancel: Result := 'cancel';
    kbaSubviewNext: Result := 'subview_next';
    kbaScrollTop: Result := 'scroll_top';
    kbaScrollBottom: Result := 'scroll_bottom';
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
  LCtrl, LAlt: Boolean;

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
  while True do
  begin
    if TakePrefix(L, 'ctrl+') then
      LCtrl := True
    else if TakePrefix(L, 'alt+') then
      LAlt := True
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
  Result := True;
end;

function SpecOf(ACode: TKeyCodeKind; ACh: LongWord; ACtrl: Boolean): TKeySpec;
begin
  Result := Default(TKeySpec);
  Result.Code := ACode;
  Result.Ch := ACh;
  Result.Ctrl := ACtrl;
  Result.Alt := False;
end;

function DefaultKeybinds: TKeybindMap;
begin
  Result.Cancel := SpecOf(kcChar, Ord('c'), True);
  Result.SubviewNext := SpecOf(kcTab, 0, False);
  Result.ScrollTop := SpecOf(kcHome, 0, True);
  Result.ScrollBottom := SpecOf(kcEnd, 0, True);
  { T8：leader 默认解绑即默认关（Default 铺 record 时 Unbound 恒 False，
    此处显式置 True；四动作默认键位零变）。 }
  Result.Leader := Default(TKeySpec);
  Result.Leader.Unbound := True;
end;

function TrySetKeybind(var AMap: TKeybindMap; const AActionName,
  AValue: string): Boolean;
var
  AAction: TKeybindAction;
  LSpec: TKeySpec;
  { T8：leader 是前缀键不是动作——名在 Action 枚举外，单设。 }
  LIsLeader: Boolean;
begin
  Result := False;
  LIsLeader := LowerCase(Trim(AActionName)) = 'leader';
  if (not LIsLeader) and (not TryParseKeybindAction(AActionName, AAction)) then
    Exit;
  { t13t：显式空 = 解绑（见接口注）。注意是 Trim 后的空——`'  '` 与 `''` 同义，
    别让用户去猜要几个空格。 }
  if Trim(AValue) = '' then
  begin
    if LIsLeader then
      AMap.Leader.Unbound := True
    else
      case AAction of
        kbaCancel: AMap.Cancel.Unbound := True;
        kbaSubviewNext: AMap.SubviewNext.Unbound := True;
        kbaScrollTop: AMap.ScrollTop.Unbound := True;
        kbaScrollBottom: AMap.ScrollBottom.Unbound := True;
      end;
    Result := True;
    Exit;
  end;
  if not ParseKeybindValue(AValue, LSpec) then
    Exit;
  if LIsLeader then
    { 解析值 Unbound 恒 False——设值即开，解绑只走上面的空串分支。 }
    AMap.Leader := LSpec
  else
    case AAction of
      kbaCancel: AMap.Cancel := LSpec;
      kbaSubviewNext: AMap.SubviewNext := LSpec;
      kbaScrollTop: AMap.ScrollTop := LSpec;
      kbaScrollBottom: AMap.ScrollBottom := LSpec;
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
  else
    Result := False;
end;

function KeybindLeaderIsPrefix(const AMap: TKeybindMap;
  const AKey: TKeyEvent): Boolean;
begin
  { Unbound 的 Leader 对任何键都不中——SpecMatches 首行已判 Unbound，
    旧值残留不会命中（与 t13t 解绑同形）。 }
  Result := SpecMatches(AMap.Leader, AKey);
end;

function KeybindLeaderMatch(const AMap: TKeybindMap;
  const ASeq: array of TKeyEvent; out AAction: TTuiAction): Boolean;
begin
  Result := False;
  if Length(ASeq) <> 2 then
    Exit;
  if not KeybindLeaderIsPrefix(AMap, ASeq[0]) then
    Exit;
  Result := MatchKeybind(AMap, ASeq[1], AAction);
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
  else
    Result := AMap.ScrollBottom;
  end;
end;

function KeybindMapText(const AMap: TKeybindMap): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to 3 do
  begin
    if I > 0 then
      Result := Result + #10;
    Result := Result + KeybindActionName(KeybindActionAll[I]) + '=' +
      KeybindSpecText(SpecOfAction(AMap, KeybindActionAll[I]));
  end;
end;

function KeybindHelpRows(const AMap: TKeybindMap): TKeybindHelpRows;
var
  I: Integer;
  LKey: string;
begin
  Result := nil;
  SetLength(Result, 6);
  Result[0] := 'Keybinds (快捷键)';
  for I := 0 to 3 do
  begin
    LKey := KeybindSpecText(SpecOfAction(AMap, KeybindActionAll[I]));
    if LKey = '' then
      LKey := '已解绑';
    Result[1 + I] := KeybindActionName(KeybindActionAll[I]) + ' = ' + LKey;
  end;
  LKey := KeybindSpecText(AMap.Leader);
  if LKey = '' then
    LKey := '已解绑 (默认关)';
  Result[5] := 'leader = ' + LKey;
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

function KeybindHelpRowsWorkbench(const AMap: TKeybindMap): TKeybindHelpRows;
var
  LBase: TKeybindHelpRows;
  LI: Integer;
begin
  LBase := KeybindHelpRows(AMap);
  System.SetLength(Result, System.Length(LBase) + 3);
  for LI := 0 to System.Length(LBase) - 1 do
    Result[LI] := LBase[LI];
  Result[System.Length(LBase)] := 'question = Tab 走行 / Esc 逐级 park';
  Result[System.Length(LBase) + 1] := 'permission = Tab 走行 / Esc 逐级 park';
  Result[System.Length(LBase) + 2] := 'cancel = Esc park（关面板不停 turn）';
end;

end.
