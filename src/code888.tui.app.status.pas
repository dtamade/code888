unit code888.tui.app.status;

{**
 * M13 S7 — TUI 状态条域（status line）：类型 + 解析 + 拼装纯函数。
 *
 * 从 code888.tui.app 拆分：状态条拼装、模式/段解析、clipboard 设置、
 * 计时闩、turn 活性判定均为无 IO 纯函数，适合独立门测与复用。
 * 零拷贝设计：输入 array of string 视作只读视图，返回数组按需分配；
 * 字符串拼装按段按需追加，空段跳过不分配。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.text.conv,
  nextpas.core.text.utils,
  nextpas.core.text.strings,
  code888.version;

type
  { 状态条内容：state / budget / session / 逻辑根 + 待办投影 + 工作树状态 }
  TTuiStatusInfo = record
    State: string;
    SessionId: string;
    Root: string;
    TokensUsed: Int64;
    TokensLimit: Int64;
    BudgetPct: Integer;
    Workspace: string;
    WorkspaceActive: string;
    WorkspaceNote: string;
    TurnStartedAt: Double;
    CommandSeg: string;
    { T-23：有效模型/推理强度（来自快照；空 = 未显式选择，段隐藏）。 }
    ModelName: string;
    Effort: string;
  end;

  TStatusLineItem = (slState, slSession, slCwd, slWs, slBudget, slTimer,
    slCommand, slModel);
  TStatusLineItemArray = array of TStatusLineItem;
  TStatusLineMode = (slmBuiltin, slmOff);
  TClipboardSetting = (csAuto, csOsc52, csExternal, csOff);

function ParseStatusLineMode(const AValue: string): TStatusLineMode;
function StatusLineModeToStr(AMode: TStatusLineMode): string;
function StatusLineItemName(AItem: TStatusLineItem): string;
function ParseClipboardSetting(const AValue: string): TClipboardSetting;
function ClipboardSettingToStr(ASetting: TClipboardSetting): string;
function ClampStatusPadding(AValue: Integer): Integer;
function ParseStatusLineItems(const AValues: array of string): TStatusLineItemArray;
function TryParseStatusLineItem(const AValue: string; out AItem: TStatusLineItem): Boolean;
function HasStatusItem(const AItems: TStatusLineItemArray; AItem: TStatusLineItem): Boolean;
function StatusLineItemsDefault: TStatusLineItemArray;
function TuiFormatDuration(ASeconds: Int64): string;
function TuiStatusLine(const AInfo: TTuiStatusInfo): string;
function TuiStatusLineItems(const AInfo: TTuiStatusInfo;
  const AItems: TStatusLineItemArray; ANowSec: Double = -1): string;
{ 预算占位条纯构造（▓ 已用按 BudgetPct/宽折算 + ░ 补齐；const 零拷贝；
  Length 字节语义与渲染旧内联循环逐字节一致）。 }
function TuiBudgetBar(ABudgetPct, AWidth: Integer): string;
function TuiLatchTurnStart(ARunningNow: Boolean; var ARunningPrev: Boolean;
  ANowSec: Double; var ATurnStartedAt: Double): Boolean;
function TuiTurnActive(const AState: string): Boolean;
function TuiEffectiveStateText(const ASnapState: string; AThinkingPhase: Boolean): string;

implementation

function ParseStatusLineMode(const AValue: string): TStatusLineMode;
begin
  if AValue = 'off' then
    Result := slmOff
  else
    Result := slmBuiltin;
end;

function ParseClipboardSetting(const AValue: string): TClipboardSetting;
begin
  if AValue = 'osc52' then
    Result := csOsc52
  else if AValue = 'external' then
    Result := csExternal
  else if AValue = 'off' then
    Result := csOff
  else
    Result := csAuto;
end;

function ClipboardSettingToStr(ASetting: TClipboardSetting): string;
begin
  case ASetting of
    csOsc52: Result := 'osc52';
    csExternal: Result := 'external';
    csOff: Result := 'off';
    else Result := 'auto';
  end;
end;

function ClampStatusPadding(AValue: Integer): Integer;
begin
  if AValue < CODE888_STATUS_PADDING_MIN then
    Result := CODE888_STATUS_PADDING_MIN
  else if AValue > CODE888_STATUS_PADDING_MAX then
    Result := CODE888_STATUS_PADDING_MAX
  else
    Result := AValue;
end;

function StatusLineModeToStr(AMode: TStatusLineMode): string;
begin
  if AMode = slmOff then
    Result := 'off'
  else
    Result := 'builtin';
end;

function StatusLineItemName(AItem: TStatusLineItem): string;
begin
  case AItem of
    slState: Result := 'state';
    slSession: Result := 'session';
    slCwd: Result := 'cwd';
    slWs: Result := 'ws';
    slBudget: Result := 'budget';
    slTimer: Result := 'timer';
    slCommand: Result := 'command';
    slModel: Result := 'model';
    else Result := 'unknown';
  end;
end;

function TryParseStatusLineItem(const AValue: string; out AItem: TStatusLineItem): Boolean;
begin
  if AValue = 'state' then
    AItem := slState
  else if AValue = 'session' then
    AItem := slSession
  else if AValue = 'cwd' then
    AItem := slCwd
  else if AValue = 'ws' then
    AItem := slWs
  else if AValue = 'budget' then
    AItem := slBudget
  else if AValue = 'timer' then
    AItem := slTimer
  else if AValue = 'command' then
    AItem := slCommand
  else if AValue = 'model' then
    AItem := slModel
  else
    Exit(False);
  Result := True;
end;

function ParseStatusLineItems(const AValues: array of string): TStatusLineItemArray;
var
  I: Integer;
  L: string;
  LParsed: TStatusLineItem;
  procedure Add(AItem: TStatusLineItem);
  begin
    SetLength(Result, System.Length(Result) + 1);
    Result[High(Result)] := AItem;
  end;
begin
  Result := nil;
  for I := 0 to High(AValues) do
  begin
    L := AValues[I];
    if TryParseStatusLineItem(L, LParsed) then
      Add(LParsed);
  end;
  if System.Length(Result) = 0 then
    Result := StatusLineItemsDefault;
end;

function HasStatusItem(const AItems: TStatusLineItemArray; AItem: TStatusLineItem): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(AItems) do
    if AItems[I] = AItem then
      Exit(True);
  Result := False;
end;

function StatusLineItemsDefault: TStatusLineItemArray;
begin
  Result := nil;
  SetLength(Result, 6);
  Result[0] := slState;
  Result[1] := slSession;
  Result[2] := slCwd;
  Result[3] := slWs;
  Result[4] := slBudget;
  { T-23：model 在默认段集末位（空模型无段，旧行文零扰动）。 }
  Result[5] := slModel;
end;

function TuiFormatDuration(ASeconds: Int64): string;
begin
  if ASeconds >= 60 then
    Result := IntToStr(ASeconds div 60) + 'm ' + IntToStr(ASeconds mod 60) + 's'
  else
    Result := IntToStr(ASeconds) + 's';
end;

function TuiBudgetBar(ABudgetPct, AWidth: Integer): string;
begin
  Result := '';
  while System.Length(Result) < (ABudgetPct * AWidth) div 100 do
    Result := Result + '▓';
  while System.Length(Result) < AWidth do
    Result := Result + '░';
end;

function TuiStatusLineItems(const AInfo: TTuiStatusInfo;
  const AItems: TStatusLineItemArray; ANowSec: Double): string;
var  I: Integer;
  LItem: TStatusLineItem;
  LSeg: string;
  LItems: TStatusLineItemArray;
begin
  Result := '';
  if System.Length(AItems) = 0 then
    LItems := StatusLineItemsDefault
  else
    LItems := AItems;
  for I := 0 to High(LItems) do
  begin
    LSeg := '';
    LItem := LItems[I];
    case LItem of
      slState:
        LSeg := '[' + AInfo.State + ']';
      slSession:
        if AInfo.SessionId <> '' then
          LSeg := 'session=' + AInfo.SessionId;
      slCwd:
        if AInfo.Root <> '' then
          LSeg := 'root=' + AInfo.Root;
      slWs:
        begin
          if AInfo.Workspace = 'bound_worktree' then
          begin
            LSeg := 'ws=bound_worktree';
            if AInfo.WorkspaceActive <> '' then
              LSeg := LSeg + ' active=' + AInfo.WorkspaceActive;
          end
          else if AInfo.Workspace = 'bound_main' then
            LSeg := 'ws=bound_main'
          else if AInfo.Workspace = 'loading' then
            LSeg := 'ws=loading'
          else if AInfo.Workspace = 'unavailable' then
            LSeg := 'ws=unavailable';
          if AInfo.WorkspaceNote <> '' then
            LSeg := LSeg + ' | ' + AInfo.WorkspaceNote;
        end;
      slBudget:
        if AInfo.TokensLimit > 0 then
          LSeg := 'budget=' + IntToStr(AInfo.TokensUsed) + '/' + IntToStr(AInfo.TokensLimit);
      slTimer:
        if (ANowSec >= 0) and (AInfo.TurnStartedAt > 0) then
          LSeg := 'timer=' + TuiFormatDuration(Trunc(ANowSec - AInfo.TurnStartedAt));
      slCommand:
        if AInfo.CommandSeg <> '' then
          LSeg := AInfo.CommandSeg;
      slModel:
        begin
          if AInfo.ModelName <> '' then
            LSeg := 'model=' + AInfo.ModelName;
          if AInfo.Effort <> '' then
          begin
            if LSeg <> '' then
              LSeg := LSeg + ' ';
            LSeg := LSeg + 'effort=' + AInfo.Effort;
          end;
        end;
    end;
    if LSeg <> '' then
    begin
      if Result <> '' then
        Result := Result + ' ';
      Result := Result + LSeg;
    end;
  end;
end;

function TuiStatusLine(const AInfo: TTuiStatusInfo): string;
begin
  Result := TuiStatusLineItems(AInfo, StatusLineItemsDefault, -1);
end;

function TuiLatchTurnStart(ARunningNow: Boolean; var ARunningPrev: Boolean;
  ANowSec: Double; var ATurnStartedAt: Double): Boolean;
begin
  Result := False;
  if ARunningNow then
  begin
    if not ARunningPrev then
    begin
      ATurnStartedAt := ANowSec;
      Result := True;
    end;
    ARunningPrev := True;
  end
  else
  begin
    if ARunningPrev then
    begin
      ATurnStartedAt := 0;
      Result := True;
    end;
    ARunningPrev := False;
  end;
end;

function TuiTurnActive(const AState: string): Boolean;
var
  LS: string;
begin
  LS := LowerCase(AState);
  Result := (LS <> '') and (LS <> 'idle') and (LS <> 'cancelled') and
    (LS <> 'failed') and (LS <> 'pausedworkspace');
end;

function TuiEffectiveStateText(const ASnapState: string; AThinkingPhase: Boolean): string;
begin
  if AThinkingPhase then
    Result := 'Thinking'
  else
    Result := ASnapState;
end;

end.
