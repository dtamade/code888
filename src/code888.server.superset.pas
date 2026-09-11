unit code888.server.superset;
{$mode objfpc}{$H+}

interface

uses
  code888.version,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.text.utf8;

type
  TChildSummary = record
    AssistantLines: Integer;
    ToolCount: Integer;
    FailedCount: Integer;
    TokenSummary: string;
  end;

  TSupersetRow = record
    Id: string;
    DisplayTitle: string;
    ChildSummary: TChildSummary;
    LastActiveAt: Int64;
    WorkspaceKey: string;
    Status: string;
  end;

function Utf8Truncate(const S: string; AMaxChars: Integer): string;
function BuildSupersetRow(const ASessId, AFirstUserText: string; const AChild: TChildSummary; ALastActiveAt: Int64; const AWorkspaceKey, AStatus: string): TSupersetRow;
function SupersetRowToJson(const ARow: TSupersetRow): string;
function SessionChildSummary(const ASessId: string): TChildSummary;

implementation

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  code888.protocol,
  code888.session;

function Utf8Truncate(const S: string; AMaxChars: Integer): string;
var
  LPos: SizeUInt;
  LCount: Integer;
  LDec: TUTF8DecodeResult;
  LBytes: SizeUInt;
begin
  if AMaxChars <= 0 then
    Exit('');
  LBytes := SizeUInt(Length(S));
  if LBytes = 0 then
    Exit('');
  if UTF8Length(S) <= SizeUInt(AMaxChars) then
    Exit(S);
  LPos := 0;
  LCount := 0;
  while (LPos < LBytes) and (LCount < AMaxChars) do
  begin
    LDec := UTF8Decode(PByte(PAnsiChar(S)) + LPos, LBytes - LPos);
    if LDec.ByteLen = 0 then
    begin
      Inc(LPos);
      Inc(LCount);
    end
    else
    begin
      Inc(LPos, LDec.ByteLen);
      Inc(LCount);
    end;
  end;
  Result := Copy(S, 1, Integer(LPos));
end;

function BuildSupersetRow(const ASessId, AFirstUserText: string; const AChild: TChildSummary; ALastActiveAt: Int64; const AWorkspaceKey, AStatus: string): TSupersetRow;
begin
  Result.Id := ASessId;
  Result.DisplayTitle := Utf8Truncate(AFirstUserText, CODE888_SERVER_PREVIEW_CHARS);
  if Result.DisplayTitle = '' then
    Result.DisplayTitle := ASessId;
  Result.ChildSummary := AChild;
  Result.LastActiveAt := ALastActiveAt;
  Result.WorkspaceKey := AWorkspaceKey;
  Result.Status := AStatus;
end;

function SupersetRowToJson(const ARow: TSupersetRow): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('id');
  B.Str(ARow.Id);
  B.Key('display_title');
  B.Str(ARow.DisplayTitle);
  B.Key('workspaceKey');
  B.Str(ARow.WorkspaceKey);
  B.Key('status');
  B.Str(ARow.Status);
  B.Key('lastActiveAt');
  B.Int(ARow.LastActiveAt);
  B.Key('childSummary');
  B.BeginObject;
  B.Key('assistantLines');
  B.Int(ARow.ChildSummary.AssistantLines);
  B.Key('toolCount');
  B.Int(ARow.ChildSummary.ToolCount);
  B.Key('failedCount');
  B.Int(ARow.ChildSummary.FailedCount);
  B.Key('tokenSummary');
  B.Str(ARow.ChildSummary.TokenSummary);
  B.EndObject;
  B.EndObject;
  Result := B.ToString;
end;

{ token 紧凑串本地纯函数（与 tui.tree 同语义，无跨层边） }
function FormatTokensCompact(const AValue: Int64): string;
const
  kD1 = CODE888_TUI_TOKENS_D1;
  kD2 = CODE888_TUI_TOKENS_D2;
  kD3 = CODE888_TUI_TOKENS_D3;
  kD4 = CODE888_TUI_TOKENS_D4;
var
  LDiv, LV: Int64;
  LInt, LDec, LTenth: Int64;
  LSuffix: string;
begin
  if AValue <= 0 then
    Exit('0');
  if AValue < kD1 then
    Exit(IntToStr(AValue));
  LSuffix := 'K';
  LDiv := kD1;
  if AValue >= kD4 then
  begin
    LSuffix := 'T';
    LDiv := kD4;
  end
  else if AValue >= kD3 then
  begin
    LSuffix := 'B';
    LDiv := kD3;
  end
  else if AValue >= kD2 then
  begin
    LSuffix := 'M';
    LDiv := kD2;
  end;
  if AValue >= 100 * LDiv then
    LV := (AValue + (LDiv div 2)) div LDiv
  else if AValue >= 10 * LDiv then
    LV := (AValue * 10 + (LDiv div 2)) div LDiv
  else
    LV := (AValue * 100 + (LDiv div 2)) div LDiv;
  case LDiv of
    kD2, kD3, kD4:
      if AValue < 100 * LDiv then
      begin
        if AValue < 10 * LDiv then
        begin
          LInt := LV div 100;
          LDec := LV mod 100;
          LTenth := LDec mod 10;
          if LTenth = 0 then
            LDec := LDec div 10;
          Result := IntToStr(LInt);
          if LDec <> 0 then
          begin
            if (LTenth <> 0) and (LDec < 10) then
              Result := Result + '.0' + IntToStr(LDec)
            else
              Result := Result + '.' + IntToStr(LDec);
          end;
        end
        else
        begin
          LInt := LV div 10;
          LDec := LV mod 10;
          Result := IntToStr(LInt);
          if LDec <> 0 then
            Result := Result + '.' + IntToStr(LDec);
        end;
      end
      else
        Result := IntToStr(LV);
    else
      if AValue >= 100 * LDiv then
        Result := IntToStr(LV)
      else if AValue >= 10 * LDiv then
      begin
        LInt := LV div 10;
        LDec := LV mod 10;
        Result := IntToStr(LInt);
        if LDec <> 0 then
          Result := Result + '.' + IntToStr(LDec);
      end
      else
      begin
        LInt := LV div 100;
        LDec := LV mod 100;
        LTenth := LDec mod 10;
        if LTenth = 0 then
          LDec := LDec div 10;
        Result := IntToStr(LInt);
        if LDec <> 0 then
        begin
          if (LTenth <> 0) and (LDec < 10) then
            Result := Result + '.0' + IntToStr(LDec)
          else
            Result := Result + '.' + IntToStr(LDec);
        end;
      end;
  end;
  Result := Result + LSuffix;
end;

function SessionChildSummary(const ASessId: string): TChildSummary;
var
  S: TSession;
  I, J, K: Integer;
  Total: Int64;
  Msg: TMessage;
  HasFailed: Boolean;
  LText: string;
  LLines: Integer;
begin
  Result.AssistantLines := 0;
  Result.ToolCount := 0;
  Result.FailedCount := 0;
  Result.TokenSummary := '0';
  if not IsValidSessionId(ASessId) then
    Exit;
  try
    S := LoadSessionById(Code888Home, ASessId);
  except
    on E: ESessionNotFound do Exit;
    on E: ESessionError do Exit;
    on E: ECore do Exit;
    on E: ENextPasError do Exit;
  end;
  try
    Total := 0;
    for I := 0 to S.MessageCount - 1 do
    begin
      Msg := S.GetMessage(I);
      Inc(Total, Msg.Budget.TokensUsed);
      if Msg.Role = mrAssistant then
      begin
        for J := 0 to High(Msg.Parts) do
          if Msg.Parts[J].Kind = pkText then
          begin
            LText := Msg.Parts[J].Text;
            if LText <> '' then
            begin
              LLines := 1;
              for K := 1 to Length(LText) do
                if LText[K] = #10 then Inc(LLines);
              Inc(Result.AssistantLines, LLines);
            end;
          end;
        if Length(Msg.Parts) = 0 then
          Inc(Result.AssistantLines);
      end
      else if Msg.Role = mrTool then
      begin
        Inc(Result.ToolCount);
        HasFailed := False;
        for J := 0 to High(Msg.Parts) do
          if (Msg.Parts[J].Kind = pkToolResult) and (not Msg.Parts[J].ToolResult.Ok) then
            HasFailed := True;
        if HasFailed then
          Inc(Result.FailedCount);
      end;
    end;
    Result.TokenSummary := FormatTokensCompact(Total);
  finally
    S.Free;
  end;
end;

end.
