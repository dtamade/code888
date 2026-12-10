unit code888.protocol.validate;
{**
 * protocol.validate — 域形状校验（Validate* + OwnedJson 门控 + Usage 软检）。
 * 依赖 types；fold/codec 经本单元门控，不内嵌规则。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.text.conv,
  code888.protocol.types;

function IsValidOwnedJson(const S: TOwnedJson): Boolean;
function ValidateOwnedJson(const S: TOwnedJson; out Err: string): Boolean;

function ValidatePart(const P: TPart; out Err: string): Boolean;
function ValidateMessage(const M: TMessage; out Err: string): Boolean;
function ValidateEvent(const E: TEvent; out Err: string): Boolean;
function ValidateToolCall(const C: TToolCall; out Err: string): Boolean;
function ValidateToolResult(const R: TToolResult; out Err: string): Boolean;
function ValidateToolSpec(const S: TToolSpec; out Err: string): Boolean;
function ValidateStreamDelta(const D: TStreamDelta; out Err: string): Boolean;
{ 软检：False 仅告警，不拒载消息路径。 }
function ValidateUsageSoft(const U: TTokenUsage; out Warn: string): Boolean;

implementation

uses
  code888.protocol.filechanges;

function IsValidOwnedJson(const S: TOwnedJson): Boolean;
var
  Doc: IJsonDocument;
begin
  if string(S) = '' then
    Exit(True); { empty = unset }
  Doc := JsonParse(string(S));
  Result := not Doc.HasError;
end;

function ValidateOwnedJson(const S: TOwnedJson; out Err: string): Boolean;
begin
  if IsValidOwnedJson(S) then
  begin
    Err := '';
    Exit(True);
  end;
  Err := 'invalid owned JSON text';
  Result := False;
end;

{ ── 校验 ─────────────────────────────────────────────────────────────── }

function ValidateToolCall(const C: TToolCall; out Err: string): Boolean;
begin
  if C.Id = '' then
  begin
    Err := 'ToolCall.Id empty';
    Exit(False);
  end;
  if C.Name = '' then
  begin
    Err := 'ToolCall.Name empty';
    Exit(False);
  end;
  if (C.Input <> '') and (not IsValidOwnedJson(C.Input)) then
  begin
    Err := 'ToolCall.Input invalid JSON';
    Exit(False);
  end;
  Err := '';
  Result := True;
end;

function ValidateToolResult(const R: TToolResult; out Err: string): Boolean;
begin
  if R.Id = '' then
  begin
    Err := 'ToolResult.Id empty';
    Exit(False);
  end;
  if not R.Ok then
  begin
    if R.Error = '' then
    begin
      Err := 'ToolResult.Error empty when Ok=false';
      Exit(False);
    end;
    if not ErrorHasStagePrefix(R.Error) then
    begin
      Err := 'ToolResult.Error missing stage prefix';
      Exit(False);
    end;
  end;
  if not ValidateFileChangesJSON(R.FileChanges, Err) then
    Exit(False);
  Err := '';
  Result := True;
end;

function ValidateToolSpec(const S: TToolSpec; out Err: string): Boolean;
begin
  if S.Name = '' then
  begin
    Err := 'ToolSpec.Name empty';
    Exit(False);
  end;
  if (S.Input <> '') and (not IsValidOwnedJson(S.Input)) then
  begin
    Err := 'ToolSpec.Input invalid JSON schema text';
    Exit(False);
  end;
  Err := '';
  Result := True;
end;

function ValidatePart(const P: TPart; out Err: string): Boolean;
begin
  { T-P9 Metadata 不透明透传，各 kind 均放行，不校验内容 }
  case P.Kind of
    pkText:
      begin
        if P.ImageRef <> '' then
        begin
          Err := 'text Part must not carry ImageRef';
          Exit(False);
        end;
        if (P.ToolUse.Id <> '') or (P.ToolUse.Name <> '') or
          (P.ToolUse.Input <> '') or (P.ToolUse.InputError <> '') or
          (P.ToolUse.Status <> tsPending) then
        begin
          Err := 'text Part must not carry ToolUse';
          Exit(False);
        end;
        if (P.ToolResult.Id <> '') or (P.ToolResult.Output <> '') or
          (P.ToolResult.Text <> '') or (P.ToolResult.Error <> '') or
          P.ToolResult.Ok or (P.ToolResult.BodyKind <> trbJson) or
          (P.ToolResult.FileChanges <> '') then
        begin
          Err := 'text Part must not carry ToolResult';
          Exit(False);
        end;
        if P.DurationMs <> 0 then
        begin
          Err := 'text Part must not carry DurationMs';
          Exit(False);
        end;
      end;
    pkThinking:
      begin
        if P.ImageRef <> '' then
        begin
          Err := 'thinking Part must not carry ImageRef';
          Exit(False);
        end;
        if (P.ToolUse.Id <> '') or (P.ToolUse.Name <> '') or
          (P.ToolUse.Input <> '') or (P.ToolUse.InputError <> '') or
          (P.ToolUse.Status <> tsPending) then
        begin
          Err := 'thinking Part must not carry ToolUse';
          Exit(False);
        end;
        if (P.ToolResult.Id <> '') or (P.ToolResult.Output <> '') or
          (P.ToolResult.Text <> '') or (P.ToolResult.Error <> '') or
          P.ToolResult.Ok or (P.ToolResult.BodyKind <> trbJson) or
          (P.ToolResult.FileChanges <> '') then
        begin
          Err := 'thinking Part must not carry ToolResult';
          Exit(False);
        end;
        if P.DurationMs < 0 then
        begin
          Err := 'thinking Part must not carry negative DurationMs';
          Exit(False);
        end;
      end;
    pkImage:
      begin
        if P.ImageRef = '' then
        begin
          Err := 'image Part requires ImageRef';
          Exit(False);
        end;
        if P.Text <> '' then
        begin
          Err := 'image Part must not carry Text';
          Exit(False);
        end;
        if (P.ToolUse.Id <> '') or (P.ToolUse.Name <> '') or
          (P.ToolUse.Input <> '') or (P.ToolUse.InputError <> '') or
          (P.ToolUse.Status <> tsPending) then
        begin
          Err := 'image Part must not carry ToolUse';
          Exit(False);
        end;
        if (P.ToolResult.Id <> '') or (P.ToolResult.Output <> '') or
          (P.ToolResult.Text <> '') or (P.ToolResult.Error <> '') or
          P.ToolResult.Ok or (P.ToolResult.BodyKind <> trbJson) or
          (P.ToolResult.FileChanges <> '') then
        begin
          Err := 'image Part must not carry ToolResult';
          Exit(False);
        end;
        if P.DurationMs <> 0 then
        begin
          Err := 'image Part must not carry DurationMs';
          Exit(False);
        end;
      end;
    pkToolUse:
      begin
        if P.Text <> '' then
        begin
          Err := 'tool_use Part must not carry Text';
          Exit(False);
        end;
        if P.ImageRef <> '' then
        begin
          Err := 'tool_use Part must not carry ImageRef';
          Exit(False);
        end;
        if (P.ToolResult.Id <> '') or (P.ToolResult.Output <> '') or
          (P.ToolResult.Text <> '') or (P.ToolResult.Error <> '') or
          P.ToolResult.Ok or (P.ToolResult.BodyKind <> trbJson) or
          (P.ToolResult.FileChanges <> '') then
        begin
          Err := 'tool_use Part must not carry ToolResult';
          Exit(False);
        end;
        if P.DurationMs <> 0 then
        begin
          Err := 'tool_use Part must not carry DurationMs';
          Exit(False);
        end;
        if not ValidateToolCall(P.ToolUse, Err) then
          Exit(False);
      end;
    pkToolResult:
      begin
        if P.Text <> '' then
        begin
          Err := 'tool_result Part must not carry Text';
          Exit(False);
        end;
        if P.ImageRef <> '' then
        begin
          Err := 'tool_result Part must not carry ImageRef';
          Exit(False);
        end;
        if (P.ToolUse.Id <> '') or (P.ToolUse.Name <> '') or
          (P.ToolUse.Input <> '') or (P.ToolUse.InputError <> '') or
          (P.ToolUse.Status <> tsPending) then
        begin
          Err := 'tool_result Part must not carry ToolUse';
          Exit(False);
        end;
        if P.DurationMs <> 0 then
        begin
          Err := 'tool_result Part must not carry DurationMs';
          Exit(False);
        end;
        if not ValidateToolResult(P.ToolResult, Err) then
          Exit(False);
      end;
  end;
  Err := '';
  Result := True;
end;

function ValidateMessage(const M: TMessage; out Err: string): Boolean;
var
  I: Integer;
begin
  if M.Id = '' then
  begin
    Err := 'Message.Id empty';
    Exit(False);
  end;
  for I := 0 to High(M.Parts) do
    if not ValidatePart(M.Parts[I], Err) then
    begin
      Err := 'Part[' + IntToStr(I) + ']: ' + Err;
      Exit(False);
    end;
  Err := '';
  Result := True;
end;

function ValidateEvent(const E: TEvent; out Err: string): Boolean;
begin
  if E.Id = '' then
  begin
    Err := 'Event.Id empty';
    Exit(False);
  end;
  if E.Ts = '' then
  begin
    Err := 'Event.Ts empty';
    Exit(False);
  end;
  if E.Source = '' then
  begin
    Err := 'Event.Source empty';
    Exit(False);
  end;
  if E.Kind = '' then
  begin
    Err := 'Event.Kind empty';
    Exit(False);
  end;
  Err := '';
  Result := True;
end;

function ValidateStreamDelta(const D: TStreamDelta; out Err: string): Boolean;
begin
  Err := '';
  Result := True;
  case D.Kind of
    sdkToolUseStart:
      if (D.ToolId = '') and (D.ToolName = '') then
      begin
        Err := 'tool_use_start needs ToolId or ToolName';
        Exit(False);
      end;
    sdkToolUseEnd:
      if D.ToolId = '' then
      begin
        Err := 'tool_use_end needs ToolId';
        Exit(False);
      end;
    sdkError:
      if (D.ErrorMessage = '') and (D.ErrorCode = '') then
      begin
        Err := 'error delta needs ErrorCode or ErrorMessage';
        Exit(False);
      end;
    sdkTextDelta, sdkThinkingDelta, sdkToolUseDelta, sdkMessageEnd:
      ; { no extra required fields }
  end;
end;

function ValidateUsageSoft(const U: TTokenUsage; out Warn: string): Boolean;
var
  Sum: Int64;
begin
  Warn := '';
  Result := True;
  if U.ReasoningTokens > U.OutputTokens then
  begin
    Warn := 'ReasoningTokens > OutputTokens';
    Result := False;
  end;
  if (U.NonCachedInputTokens <> 0) or (U.CacheReadInputTokens <> 0) or
     (U.CacheWriteInputTokens <> 0) then
  begin
    Sum := U.NonCachedInputTokens + U.CacheReadInputTokens +
      U.CacheWriteInputTokens;
    if (U.InputTokens <> 0) and (Sum <> U.InputTokens) then
    begin
      if Warn <> '' then
        Warn := Warn + '; ';
      Warn := Warn + 'input breakdown sum != InputTokens';
      Result := False;
    end;
  end;
  if (U.InputTokens < 0) or (U.OutputTokens < 0) or (U.TotalTokens < 0) or
     (U.ReasoningTokens < 0) or (U.CostNanos < 0) then
  begin
    if Warn <> '' then
      Warn := Warn + '; ';
    Warn := Warn + 'negative token count';
    Result := False;
  end;
  if (U.TotalTokens <> 0) and
     (U.TotalTokens <> U.InputTokens + U.OutputTokens) then
  begin
    if Warn <> '' then
      Warn := Warn + '; ';
    Warn := Warn + 'total != input+output';
    Result := False;
  end;
end;

end.
