{ S-perm UX：从「工具名 + 桥理由 + 工具 input JSON」构建确认操作台
  的展示载荷。纯函数、零 IO：风险分级、范围预览、正文行。
  R-B33：正文由渲染侧按显示列换行；本单元只给原始行。 }
unit code888.tui.session.confirm.prompt;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.protocol,
  code888.tools.base,
  code888.tools.fetch,
  code888.tui.session.confirm.types;

{ 构建确认载荷。ATool 为桥侧工具名（含 __breakpoint__:id / __cancel__）；
  AInputJson 为待决工具调用 input（找不到时 ''）。 }
function BuildConfirmPrompt(const ATool, AReason, AInputJson: string):
  TConfirmPrompt;

{ 按显示列换行；每行不撕 UTF-8/宽字；最多 kConfirmBodyMaxLines 行。 }
function WrapPromptBody(const ALines: TStringArray;
  AWidth: Integer): TStringArray;

function ConfirmRiskText(ARisk: TConfirmRisk): string;

const
  kConfirmBodyMaxLines = 200;

implementation

uses
  code888.tools.exec,
  code888.workspace.permission,
  code888.tui.scrollback.layout;

function JsonField(const AJson, AKey: string): string;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Result := '';
  try
    if not TryJsonParse(AJson, Doc) then
      Exit;
    if not Assigned(Doc) then
      Exit;
    V := Doc.Root.ObjectGet(AKey);
    if V.IsValid and (V.Kind = jnkString) then
      Result := V.AsStr.ToString;
  except
    on E: TObject do
      Result := '';
  end;
end;

procedure AddLine(var ALines: TStringArray; const ALine: string);
var
  N: Integer;
begin
  N := System.Length(ALines);
  if N >= kConfirmBodyMaxLines then
    Exit;
  System.SetLength(ALines, N + 1);
  ALines[N] := ALine;
end;

procedure AppendTextLines(var ALines: TStringArray; const AText: string);
var
  I, LStart: Integer;
  L: string;
begin
  if AText = '' then
    Exit;
  I := 1;
  LStart := 1;
  while I <= System.Length(AText) do
  begin
    if (AText[I] = #10) or (AText[I] = #13) then
    begin
      L := System.Copy(AText, LStart, I - LStart);
      AddLine(ALines, L);
      if (AText[I] = #13) and (I < System.Length(AText)) and
        (AText[I + 1] = #10) then
        Inc(I);
      LStart := I + 1;
    end;
    Inc(I);
  end;
  if LStart <= System.Length(AText) then
    AddLine(ALines, System.Copy(AText, LStart, MaxInt));
end;

function CommandOf(const AInput: string): string;
begin
  Result := code888.workspace.permission.ExtractExecCommandLine(AInput);
end;

function PathOf(const AInput: string): string;
begin
  Result := JsonField(AInput, 'path');
  if Result = '' then
    Result := JsonField(AInput, 'file_path');
  if Result = '' then
    Result := JsonField(AInput, 'filePath');
end;

function UrlOf(const AInput: string): string;
begin
  Result := JsonField(AInput, 'url');
end;

function ScopeOf(const ATool, AInput, APath: string): string;
begin
  Result := '';
  if ATool = TOOL_EXEC then
  begin
    { ExecAlwaysKey 吃的是命令文本（runtime.turn 同源提取），不是 JSON。 }
    Result := code888.workspace.permission.ExecAlwaysKey(
      CommandOf(AInput));
    if System.Copy(Result, 1, 5) = 'exec:' then
      Result := System.Copy(Result, 6, MaxInt);
  end
  else if APath <> '' then
    Result := APath
  else if ATool = TOOL_FETCHURL then
    Result := UrlOf(AInput)
  else
    Result := ATool;
end;

function ToolRisk(const ATool, AInput, AReason: string): TConfirmRisk;
var
  LCmd: string;
begin
  if ATool = TOOL_EXEC then
  begin
    LCmd := CommandOf(AInput);
    if (LCmd <> '') and IsHighRiskCommand(LCmd) then
      Exit(crDanger);
    { 任何 Exec 确认都不是“安全”级：可能来自 git 风险门/doom-loop。 }
    Exit(crSensitive);
  end;
  if ATool = '__breakpoint__' then
    Exit(crSensitive);
  if (ATool = TOOL_WRITEFILE) or (ATool = TOOL_APPLYPATCH) or
    (ATool = TOOL_FETCHURL) then
    Exit(crSensitive);
  { tool 名可能是子代理/内部工具；默认敏感，读/列目录安全。 }
  if (ATool = TOOL_READFILE) or (ATool = TOOL_LISTDIR) or
    (ATool = TOOL_GLOB) or (ATool = TOOL_GREP) then
    Exit(crSafe);
  if AReason <> '' then
    Exit(crSensitive);
  Result := crSafe;
end;

function BuildConfirmPrompt(const ATool, AReason, AInputJson: string):
  TConfirmPrompt;
var
  LPath, LCmd, LText: string;
begin
  Result := Default(TConfirmPrompt);
  Result.Reason := AReason;
  Result.IsBreakpoint := (System.Copy(ATool, 1, 14) = '__breakpoint__');
  Result.Risk := ToolRisk(ATool, AInputJson, AReason);
  LPath := PathOf(AInputJson);
  LCmd := CommandOf(AInputJson);

  if ATool = TOOL_EXEC then
  begin
    Result.Detail := '$ ' + LCmd;
    if LCmd <> '' then
      AddLine(Result.Body, '$ ' + LCmd)
    else
      AddLine(Result.Body, AReason);
  end
  else if ATool = TOOL_WRITEFILE then
  begin
    Result.Detail := LPath;
    if LPath <> '' then
      AddLine(Result.Body, LPath);
    LText := JsonField(AInputJson, 'content');
    AppendTextLines(Result.Body, LText);
    if System.Length(Result.Body) = 0 then
      AddLine(Result.Body, AReason);
  end
  else if (ATool = TOOL_APPLYPATCH) then
  begin
    Result.Detail := LPath;
    if LPath <> '' then
      AddLine(Result.Body, LPath);
    LText := JsonField(AInputJson, 'patch');
    if LText = '' then
      LText := JsonField(AInputJson, 'diff');
    if LText = '' then
      LText := JsonField(AInputJson, 'content');
    AppendTextLines(Result.Body, LText);
    if System.Length(Result.Body) = 0 then
      AddLine(Result.Body, AReason);
  end
  else if ATool = TOOL_FETCHURL then
  begin
    Result.Detail := UrlOf(AInputJson);
    if Result.Detail <> '' then
      AddLine(Result.Body, Result.Detail)
    else
      AddLine(Result.Body, AReason);
  end
  else if (ATool = TOOL_READFILE) or (ATool = TOOL_LISTDIR) then
  begin
    Result.Detail := LPath;
    if LPath <> '' then
      AddLine(Result.Body, LPath)
    else
      AddLine(Result.Body, AReason);
  end
  else
  begin
    Result.Detail := AReason;
    AddLine(Result.Body, AReason);
  end;

  Result.Scope := ScopeOf(ATool, AInputJson, LPath);
  { 运行时尚无 input（快照未到）时也要给出 always 入口：范围退化为
    工具名，runtime 仍按精确调用键沉淀；有 input 时用真实前缀/路径。 }
  if Result.Scope = '' then
    Result.Scope := ATool;
  Result.AllowAlways := (not Result.IsBreakpoint) and
    (Result.Risk <> crDanger);
end;

function ConfirmRiskText(ARisk: TConfirmRisk): string;
begin
  case ARisk of
    crSafe: Result := '';
    crSensitive: Result := '敏感';
    crDanger: Result := '危险';
  end;
end;

function WrapPromptBody(const ALines: TStringArray;
  AWidth: Integer): TStringArray;
var
  I, LPos, LLen, LSeg, LColBase, LCount: Integer;
  L: string;
begin
  Result := nil;
  if AWidth < 1 then
    AWidth := 1;
  for I := 0 to System.Length(ALines) - 1 do
  begin
    L := ALines[I];
    if L = '' then
    begin
      AddLine(Result, '');
      Continue;
    end;
    LPos := 0;
    LLen := System.Length(L);
    LColBase := 0;
    while LPos < LLen do
    begin
      LSeg := SliceByWidth(PAnsiChar(L), LLen, LPos, AWidth, LColBase);
      if LSeg <= 0 then
        LSeg := 1;
      AddLine(Result, System.Copy(L, LPos + 1, LSeg));
      Inc(LPos, LSeg);
      Inc(LCount);
      if LCount >= kConfirmBodyMaxLines then
      begin
        AddLine(Result, '…');
        Exit;
      end;
    end;
  end;
end;

end.
