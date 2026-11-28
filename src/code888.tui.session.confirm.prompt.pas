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
{ R-B39：带会话逻辑根（scope 归一与 runtime always 键同源）。 }
function BuildConfirmPromptRoot(const ATool, AReason, AInputJson,
  ALogicalRoot: string): TConfirmPrompt;

{ 按显示列换行；每行不撕 UTF-8/宽字；最多 kConfirmBodyMaxLines 行。 }
function WrapPromptBody(const ALines: TStringArray;
  AWidth: Integer): TStringArray;

function ConfirmRiskText(ARisk: TConfirmRisk): string;

{ 工具风险分级（纯函数；未知工具 fail-closed 判 crSensitive）。
  导出供门测直驱——权限面判定必须可测。 }
function ToolRisk(const ATool, AInput, AReason: string): TConfirmRisk;

const
  kConfirmBodyMaxLines = 200;

implementation

uses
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

{ R-B36：always 范围与 runtime 沉淀键同源（tools.base.ToolAlwaysScope）。 }
function ScopeOfRoot(const ATool, AInput, ALogicalRoot: string): string;
begin
  Result := code888.tools.base.ToolAlwaysScopeRoot(ATool, AInput, ALogicalRoot);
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
  { 审查批次1 medium（2026-11-28）：**未知工具必须默认敏感**（fail-closed）。
    注释本就写「默认敏感」，但旧实现最后一行是 `Result := crSafe` ⇒ MCP/子代理
    等未登记工具在**无桥理由**时被判安全：确认卡不显示「敏感」徽标、
    ConfirmStageActions 不走危险档（仍给「始终允许」按钮），默认选中「允许一次」。
    属权限面 fail-open。现改为：白名单读类工具才 crSafe，其余一律 crSensitive。 }
  if (ATool = TOOL_READFILE) or (ATool = TOOL_LISTDIR) or
    (ATool = TOOL_GLOB) or (ATool = TOOL_GREP) then
    Exit(crSafe);
  Result := crSensitive;
end;

function BuildConfirmPromptRoot(const ATool, AReason, AInputJson,
  ALogicalRoot: string): TConfirmPrompt;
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

  Result.Scope := ScopeOfRoot(ATool, AInputJson, ALogicalRoot);
  { 只有能落成稳定 always 键的调用才显示按钮；无 input/无稳定 scope/
    plan/question/断点/危险 Exec 都不提供 always。 }
  Result.AllowAlways := (not Result.IsBreakpoint) and (Result.Scope <> '');
end;

function BuildConfirmPrompt(const ATool, AReason, AInputJson: string):
  TConfirmPrompt;
begin
  Result := BuildConfirmPromptRoot(ATool, AReason, AInputJson, '');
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
  { 审查批次1 high-2（2026-11-28）：**LCount 必须初始化**。
    FPC 不初始化局部整型（未开 -Ct/-Sa）⇒ LCount 为栈垃圾。一旦该槽位残留
    ≥ kConfirmBodyMaxLines（200），权限确认卡正文在**第一个换行段**后就截断
    并显示 '…'：用户只看到一条长命令/补丁的头一小段，却按「允许一次」批准
    整条命令（默认选中项就是允许一次）。既非确定，又直接落在安全审阅面上。 }
  LCount := 0;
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
      { 审查批次1 medium（2026-11-28）：**标记必须留得下**。
        旧实现在 LCount 已达 kConfirmBodyMaxLines 时才 AddLine('…')，而
        此时 Result 已有 200 行、AddLine 自身 `if N >= kConfirmBodyMaxLines
        then Exit` 直接丢弃 ⇒ write_file/patch 正文超 200 行时**只给前 200 行
        且无任何截断提示**，用户以为看到的是全文。
        修法：正文预算留最后一行给标记（阈值 -1 时提前落 '…'）。 }
      if LCount >= kConfirmBodyMaxLines - 1 then
      begin
        AddLine(Result, '…');
        Exit;
      end;
    end;
  end;
end;

end.
