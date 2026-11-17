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
  nextpas.core.text.builder,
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
    { R-B61：失败原因（`[tbeHttp] HTTP 500 …` 形；空 = 无）。仅 State=Failed
      时上状态栏——陈旧错误比没有更糟，非失败态一律不显示。 }
    ErrorText: string;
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
{ 段集追加单源（W2 零分配硬门）：稳态复用 builder 容量——渲染热路径
  不再为每段拼接产生临时串；TuiStatusLineItems 是其一次性包装。 }
procedure TuiStatusLineItemsInto(const AInfo: TTuiStatusInfo;
  const AItems: TStatusLineItemArray; ANowSec: Double;
  var ABuilder: TBufStringBuilder);
{ 预算占位条纯构造（▓ 已用按 BudgetPct/宽折算 + ░ 补齐；const 零拷贝；
  Length 字节语义与渲染旧内联循环逐字节一致）。 }
function TuiBudgetBar(ABudgetPct, AWidth: Integer): string;
function TuiLatchTurnStart(ARunningNow: Boolean; var ARunningPrev: Boolean;
  ANowSec: Double; var ATurnStartedAt: Double): Boolean;
function TuiTurnActive(const AState: string): Boolean;
function TuiEffectiveStateText(const ASnapState: string; AThinkingPhase: Boolean): string;

implementation

const
  { 长期机制第 4 轮（真 tmux 观察）：状态栏只放短、完整标签。
    WorkspaceNote 常为「not a git repository: <path>」（实测 67 字符），
    在 120 列状态栏里必被截成「| n」「| not」等半句，真人看不懂。
    超过此长度即不进状态栏（长解释归既有详情面：review / 诊断面板
    已有 'not a git repository' 全文）。短说明（如既有门测 24 字符
    'session has no logical root'）仍逐字保留，零行为回退。 }
  kStatusWsNoteMaxLen = 40;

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

procedure TuiStatusLineItemsInto(const AInfo: TTuiStatusInfo;
  const AItems: TStatusLineItemArray; ANowSec: Double;
  var ABuilder: TBufStringBuilder);
const
  { 默认段集静态表：稳态路径不再为默认项分配动态数组
    （T-23：model 在默认段集末位；空模型无段，旧行文零扰动）。 }
  kDefaultItems: array[0..5] of TStatusLineItem =
    (slState, slSession, slCwd, slWs, slBudget, slModel);
var
  I, LCount: Integer;
  LItem: TStatusLineItem;
  LHasSeg, LWsBase: Boolean;

  procedure BeginSeg;
  begin
    if LHasSeg then
      ABuilder.AppendChar(' ');
    LHasSeg := True;
  end;

  procedure AddSeg(const S: string);
  begin
    if S = '' then
      Exit;
    BeginSeg;
    ABuilder.AppendStr(S);
  end;

  procedure AddDuration(ASeconds: Int64);
  begin
    if ASeconds >= 60 then
    begin
      ABuilder.AppendInt(ASeconds div 60);
      ABuilder.AppendStr('m ');
      ABuilder.AppendInt(ASeconds mod 60);
      ABuilder.AppendChar('s');
    end
    else
    begin
      ABuilder.AppendInt(ASeconds);
      ABuilder.AppendChar('s');
    end;
  end;

begin
  LHasSeg := False;
  if System.Length(AItems) = 0 then
    LCount := System.Length(kDefaultItems)
  else
    LCount := System.Length(AItems);
  for I := 0 to LCount - 1 do
  begin
    if System.Length(AItems) = 0 then
      LItem := kDefaultItems[I]
    else
      LItem := AItems[I];
    case LItem of
      slState:
        begin
          BeginSeg;
          ABuilder.AppendChar('[');
          ABuilder.AppendStr(AInfo.State);
          ABuilder.AppendChar(']');
          { R-B61：失败必须带原因。旧行为只给 `[Failed]` 三个词，
            真人不知道是网络、鉴权还是模型名错，也不知道该重试还是
            改配置（TRuntimeBridge.ErrorText 本就有完整文本，UI 零消费）。
            只在 Failed 态显示：陈旧错误不得污染后续状态。
            走 AddSeg 保「段间单空格」口径与其余段一致。 }
          if (AInfo.State = 'Failed') and (AInfo.ErrorText <> '') then
            AddSeg(AInfo.ErrorText);
        end;
      slSession:
        if AInfo.SessionId <> '' then
        begin
          BeginSeg;
          ABuilder.AppendStr('session=');
          ABuilder.AppendStr(AInfo.SessionId);
        end;
      slCwd:
        if AInfo.Root <> '' then
        begin
          BeginSeg;
          ABuilder.AppendStr('root=');
          ABuilder.AppendStr(AInfo.Root);
        end;
      slWs:
        begin
          { 未知 workspace 但带 note 时旧内联产出 ' | note'（前导竖线），
            此处逐字节保留。 }
          LWsBase := False;
          if AInfo.Workspace = 'bound_worktree' then
          begin
            BeginSeg;
            ABuilder.AppendStr('ws=bound_worktree');
            LWsBase := True;
            if AInfo.WorkspaceActive <> '' then
            begin
              ABuilder.AppendStr(' active=');
              ABuilder.AppendStr(AInfo.WorkspaceActive);
            end;
          end
          else if AInfo.Workspace = 'bound_main' then
          begin
            BeginSeg;
            ABuilder.AppendStr('ws=bound_main');
            LWsBase := True;
          end
          else if AInfo.Workspace = 'loading' then
          begin
            BeginSeg;
            ABuilder.AppendStr('ws=loading');
            LWsBase := True;
          end
          else if AInfo.Workspace = 'unavailable' then
          begin
            BeginSeg;
            ABuilder.AppendStr('ws=unavailable');
            LWsBase := True;
          end;
          if (AInfo.WorkspaceNote <> '') and
             (Length(AInfo.WorkspaceNote) <= kStatusWsNoteMaxLen) then
          begin
            if not LWsBase then
              BeginSeg;
            ABuilder.AppendStr(' | ');
            ABuilder.AppendStr(AInfo.WorkspaceNote);
          end;
        end;
      slBudget:
        if AInfo.TokensLimit > 0 then
        begin
          BeginSeg;
          ABuilder.AppendStr('budget=');
          ABuilder.AppendInt(AInfo.TokensUsed);
          ABuilder.AppendChar('/');
          ABuilder.AppendInt(AInfo.TokensLimit);
        end;
      slTimer:
        if (ANowSec >= 0) and (AInfo.TurnStartedAt > 0) then
        begin
          BeginSeg;
          ABuilder.AppendStr('timer=');
          AddDuration(Trunc(ANowSec - AInfo.TurnStartedAt));
        end;
      slCommand:
        AddSeg(AInfo.CommandSeg);
      slModel:
        begin
          { T-23：model/effort 同段；空模型时空 effort 也不出段（旧行文零扰动）。
            稳态零分配：分片追加，不拼临时串。 }
          if AInfo.ModelName <> '' then
          begin
            BeginSeg;
            ABuilder.AppendStr('model=');
            ABuilder.AppendStr(AInfo.ModelName);
          end;
          if AInfo.Effort <> '' then
          begin
            if AInfo.ModelName <> '' then
              ABuilder.AppendChar(' ')
            else
              BeginSeg;
            ABuilder.AppendStr('effort=');
            ABuilder.AppendStr(AInfo.Effort);
          end;
        end;
    end;
  end;
end;

function TuiStatusLineItems(const AInfo: TTuiStatusInfo;
  const AItems: TStatusLineItemArray; ANowSec: Double): string;
var
  LBuilder: TBufStringBuilder;
begin
  LBuilder.Init(256);
  try
    TuiStatusLineItemsInto(AInfo, AItems, ANowSec, LBuilder);
    Result := LBuilder.ToString;
  finally
    LBuilder.Done;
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
begin
  { 热路径零分配：SameText 为 ASCII 大小写折叠的字节跨度比较（无临时串）。 }
  Result := (AState <> '') and (not SameText(AState, 'idle')) and
    (not SameText(AState, 'cancelled')) and (not SameText(AState, 'failed')) and
    (not SameText(AState, 'pausedworkspace'));
end;

function TuiEffectiveStateText(const ASnapState: string; AThinkingPhase: Boolean): string;
begin
  if AThinkingPhase then
    Result := 'Thinking'
  else
    Result := ASnapState;
end;

end.
