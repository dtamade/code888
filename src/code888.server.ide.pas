{**
 * server.ide — IDE 上下文协议面（Wave 4 刀 16，Freeze）。
 *
 * 扩展本体（TS 插件）在本仓外；仓内只冻结协议形：IDE 推送
 * selection/tab 引用（`code888/ide/context`），查询最近一次推送
 * （`code888/ide/context/get`）。消费（引用注入 turn 上下文）后移，
 * 本刀只收、验、存、回。
 *
 * 形（全可选键；selections 元素 path 必需 + 1 起行列整数）：
 * {"selections":[{"path","startLine","startChar","endLine","endChar"}],
 *  "openTabs":["..."], "activeTab":"..."}
 *
 * 对照 opencode ide（借 selection/tab 引用义；拒其双向控制面——本仓
 * 单向推送 + 查询，执行面不开放）。
 *}

{$I nextpas.core.settings.inc}

unit code888.server.ide;

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.json.builder,
  nextpas.core.text.conv;

const
  METHOD_IDE_CONTEXT = 'code888/ide/context';
  METHOD_IDE_CONTEXT_GET = 'code888/ide/context/get';

{ P2-155 IDE校验文本叶常量唯一文本环（11件；ParseIdeContext 十一腿同词消费，门测同词钉住） }
const
  kIdeParamsMustBeObject = 'ide context params must be an object';
  kIdeSelectionsMustBeArray = 'selections must be an array';
  kIdeSelectionMustBeObject = 'selection must be an object';
  kIdeSelectionPathRequired = 'selection.path required';
  kIdeStartLineMustBeInt = 'selection.startLine must be int >= 1';
  kIdeStartCharMustBeInt = 'selection.startChar must be int >= 1';
  kIdeEndLineMustBeInt = 'selection.endLine must be int >= 1';
  kIdeEndCharMustBeInt = 'selection.endChar must be int >= 1';
  kIdeOpenTabsMustBeArray = 'openTabs must be an array';
  kIdeOpenTabsMustBeStrings = 'openTabs must be strings';
  kIdeActiveTabMustBeString = 'activeTab must be a string';

type
  TIdeSelection = record
    Path: string;
    StartLine: Integer;
    StartChar: Integer;
    EndLine: Integer;
    EndChar: Integer;
  end;
  TIdeSelectionArray = array of TIdeSelection;

  TIdeContext = record
    Selections: TIdeSelectionArray;
    OpenTabs: TStringArray;
    ActiveTab: string;
  end;

function EmptyIdeContext: TIdeContext;

{ 推送解析（纯函数；nil/非对象 params=空上下文通过；元素坏形=False + AErr）。
  行列须为 >=1 整数；path 非空；openTabs 全字符串；activeTab 字符串。 }
function ParseIdeContext(const AParams: TJsonValue; out ACtx: TIdeContext;
  out AErr: string): Boolean;

{ 查询体：{"selections":[...],"openTabs":[...],"activeTab":"..."} }
function IdeContextToJson(const ACtx: TIdeContext): string;

implementation

function EmptyIdeContext: TIdeContext;
begin
  Result := Default(TIdeContext);
end;

function GetIntField(const AObj: TJsonValue; const AKey: string;
  out AValue: Integer): Boolean;
var
  V: TJsonValue;
begin
  Result := False;
  V := AObj.ObjectGet(AKey);
  if not V.IsValid or (V.Kind <> jnkInt) then
    Exit;
  if V.AsInt < 1 then
    Exit;
  AValue := Integer(V.AsInt);
  Result := True;
end;

function ParseIdeContext(const AParams: TJsonValue; out ACtx: TIdeContext;
  out AErr: string): Boolean;
var
  V, Item, W: TJsonValue;
  I: Integer;
  N: UInt32;
  K: Integer;
  Sel: TIdeSelection;
begin
  Result := False;
  ACtx := Default(TIdeContext);
  AErr := '';
  if not AParams.IsValid then
    Exit(True);
  if not AParams.IsObject then
  begin
    AErr := kIdeParamsMustBeObject;
    Exit;
  end;
  V := AParams.ObjectGet('selections');
  if V.IsValid then
  begin
    if V.Kind <> jnkArray then
    begin
      AErr := kIdeSelectionsMustBeArray;
      Exit;
    end;
    N := V.ArrayLen;
    for K := 1 to N do
    begin
      Item := V.ArrayGet(K - 1);
      if (not Item.IsValid) or (not Item.IsObject) then
      begin
        AErr := kIdeSelectionMustBeObject;
        Exit;
      end;
      W := Item.ObjectGet('path');
      if (not W.IsValid) or (W.Kind <> jnkString) or
        (Trim(W.AsStr.ToString) = '') then
      begin
        AErr := kIdeSelectionPathRequired;
        Exit;
      end;
      Sel.Path := W.AsStr.ToString;
      if not GetIntField(Item, 'startLine', Sel.StartLine) then
      begin
        AErr := kIdeStartLineMustBeInt;
        Exit;
      end;
      if not GetIntField(Item, 'startChar', Sel.StartChar) then
      begin
        AErr := kIdeStartCharMustBeInt;
        Exit;
      end;
      if not GetIntField(Item, 'endLine', Sel.EndLine) then
      begin
        AErr := kIdeEndLineMustBeInt;
        Exit;
      end;
      if not GetIntField(Item, 'endChar', Sel.EndChar) then
      begin
        AErr := kIdeEndCharMustBeInt;
        Exit;
      end;
      I := Length(ACtx.Selections);
      SetLength(ACtx.Selections, I + 1);
      ACtx.Selections[I] := Sel;
    end;
  end;
  V := AParams.ObjectGet('openTabs');
  if V.IsValid then
  begin
    if V.Kind <> jnkArray then
    begin
      AErr := kIdeOpenTabsMustBeArray;
      Exit;
    end;
    N := V.ArrayLen;
    SetLength(ACtx.OpenTabs, Integer(N));
    for K := 1 to N do
    begin
      Item := V.ArrayGet(K - 1);
      if (not Item.IsValid) or (Item.Kind <> jnkString) then
      begin
        AErr := kIdeOpenTabsMustBeStrings;
        Exit;
      end;
      ACtx.OpenTabs[K - 1] := Item.AsStr.ToString;
    end;
  end;
  V := AParams.ObjectGet('activeTab');
  if V.IsValid then
  begin
    if V.Kind <> jnkString then
    begin
      AErr := kIdeActiveTabMustBeString;
      Exit;
    end;
    ACtx.ActiveTab := V.AsStr.ToString;
  end;
  Result := True;
end;

function IdeContextToJson(const ACtx: TIdeContext): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('selections');
  B.BeginArray;
  for I := 0 to High(ACtx.Selections) do
  begin
    B.BeginObject;
    B.Key('path');
    B.Str(ACtx.Selections[I].Path);
    B.Key('startLine');
    B.Int(ACtx.Selections[I].StartLine);
    B.Key('startChar');
    B.Int(ACtx.Selections[I].StartChar);
    B.Key('endLine');
    B.Int(ACtx.Selections[I].EndLine);
    B.Key('endChar');
    B.Int(ACtx.Selections[I].EndChar);
    B.EndObject;
  end;
  B.EndArray;
  B.Key('openTabs');
  B.BeginArray;
  for I := 0 to High(ACtx.OpenTabs) do
    B.Str(ACtx.OpenTabs[I]);
  B.EndArray;
  B.Key('activeTab');
  B.Str(ACtx.ActiveTab);
  B.EndObject;
  Result := B.ToString;
end;

end.
