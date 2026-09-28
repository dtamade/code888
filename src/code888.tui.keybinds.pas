{**
 * tui.keybinds — 全局动作键位配置（Wave 4 刀 16）。
 *
 * v1 可重绑动作（全局单键四件）：cancel / subview_next / scroll_top /
 * scroll_bottom。键值词表：esc/enter/tab/backspace/delete/up/down/left/
 * right/home/end/pageup/pagedown + ctrl+<单字符> + 单字符（大小写不敏感）。
 * 未知动作/非法键值一律拒绝（fail-closed，沿用默认）。
 * 生效：TuiMapKeyBinds 先查自定义（命中即覆盖默认映射），否则回落
 * TuiMapKey（默认表零漂移）；装配见 tui.launch `keybinds.<动作>`。
 *
 * 对照 opencode keybinds（借动作→键表义；拒其 leader 序列——本仓 v1
 * 只做单键 + ctrl 组合，序列后移）。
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
  end;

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

{ 带键位表的映射（自定义优先，回落 TuiMapKey；签名与 TuiMapKey 同构多一参） }
function TuiMapKeyBinds(const AKey: TKeyEvent; AViewHeight: Integer;
  const ABinds: TKeybindMap): TTuiInputMap;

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

end.
