unit code888.session.import;
{**
 * R206：跨 agent 会话导入（纯解析面，零 IO）。
 *
 * 目标：把别的 agent 的原生 transcript 变成 code888 的会话轨，导入后可用
 * `-r <id>` 直接接续，不必从零复述上下文。
 *
 * 支持两种输入：
 *   1. `codex` —— Codex CLI 的 rollout JSONL。只取
 *      `type=response_item` + `payload.type=message` 的 user/assistant 文本；
 *      developer/system、工具调用与工具输出不重放（工具输出可能含密钥，
 *      且跨 agent 的工具轨迹不可执行）。
 *   2. `jsonl` —— 通用一行一消息：`{"role":"user|assistant","content":"…"}`；
 *      content 也接受 `[{"type":"text","text":"…"}]` 数组。
 *
 * fail-closed：任一行不是合法 JSON、角色未知、或结果为空 → False + AErr。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.protocol.types;

type
  TImportTurn = record
    Role: TMessageRole;
    Text: string;
  end;
  TImportTurns = array of TImportTurn;

{ 支持的格式名（大小写不敏感）：codex / jsonl。 }
function ImportFormatSupported(const AName: string): Boolean;

{ 解析整份文本；成功时 ATurns 至少含一条 user 与一条非空文本。 }
function ParseImportText(const AFormat, AText: string;
  out ATurns: TImportTurns; out AErr: string): Boolean;

implementation

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.text.conv;

const
  kImportMaxTurns = 20000;

function LowerAscii(const S: string): string;
var
  I: Integer;
begin
  Result := S;
  for I := 1 to Length(Result) do
    if (Result[I] >= 'A') and (Result[I] <= 'Z') then
      Inc(Result[I], 32);
end;

function ImportFormatSupported(const AName: string): Boolean;
var
  N: string;
begin
  N := LowerAscii(AName);
  Result := (N = 'codex') or (N = 'jsonl');
end;

function JsonFieldStr(const AObj: TJsonValue; const AKey: string): string;
var
  V: TJsonValue;
begin
  Result := '';
  if not (AObj.IsValid and AObj.IsObject) then
    Exit;
  V := AObj.ObjectGet(AKey);
  if V.IsValid and (V.Kind = jnkString) then
    Result := V.AsStr.ToString;
end;

{ content 可以是字符串，也可以是 [{type:text,text:...}] / [{type:input_text,...}]。 }
function ContentText(const AValue: TJsonValue): string;
var
  I: Integer;
  Item: TJsonValue;
  T: string;
begin
  Result := '';
  if not AValue.IsValid then
    Exit;
  if AValue.Kind = jnkString then
    Exit(AValue.AsStr.ToString);
  if not AValue.IsArray then
    Exit;
  for I := 0 to Integer(AValue.ArrayLen) - 1 do
  begin
    Item := AValue.ArrayGet(UInt32(I));
    if not (Item.IsValid and Item.IsObject) then
      Continue;
    T := JsonFieldStr(Item, 'text');
    if T = '' then
      Continue;
    if Result <> '' then
      Result := Result + #10;
    Result := Result + T;
  end;
end;

function PushTurn(var ATurns: TImportTurns; ARole: TMessageRole;
  const AText: string): Boolean;
begin
  Result := False;
  if AText = '' then
    Exit;
  if Length(ATurns) >= kImportMaxTurns then
    Exit;
  SetLength(ATurns, Length(ATurns) + 1);
  ATurns[High(ATurns)].Role := ARole;
  ATurns[High(ATurns)].Text := AText;
  Result := True;
end;

function SplitLines(const AText: string; out ALines: TStringArray): Boolean;
var
  I, Start, N: Integer;
  L: string;
begin
  ALines := nil;
  N := 0;
  Start := 1;
  I := 1;
  while I <= Length(AText) + 1 do
  begin
    if (I > Length(AText)) or (AText[I] = #10) then
    begin
      L := Copy(AText, Start, I - Start);
      if (L <> '') and (L[Length(L)] = #13) then
        SetLength(L, Length(L) - 1);
      if L <> '' then
      begin
        SetLength(ALines, N + 1);
        ALines[N] := L;
        Inc(N);
      end;
      Start := I + 1;
    end;
    Inc(I);
  end;
  Result := N > 0;
end;

function RoleOfName(const S: string; out ARole: TMessageRole): Boolean;
var
  N: string;
begin
  N := LowerAscii(S);
  if N = 'user' then
  begin
    ARole := mrUser;
    Exit(True);
  end;
  if N = 'assistant' then
  begin
    ARole := mrAssistant;
    Exit(True);
  end;
  Result := False;
end;

function ParseCodex(const AText: string; out ATurns: TImportTurns;
  out AErr: string): Boolean;
var
  Lines: TStringArray;
  I: Integer;
  Doc: IJsonDocument;
  Root, Payload, Content: TJsonValue;
  LType, Role: string;
  R: TMessageRole;
  T: string;
  Users: Integer;
begin
  ATurns := nil;
  AErr := '';
  if not SplitLines(AText, Lines) then
  begin
    AErr := 'empty transcript';
    Exit(False);
  end;
  Users := 0;
  for I := 0 to High(Lines) do
  begin
    Doc := JsonParse(Lines[I]);
    if Doc.HasError then
    begin
      AErr := 'invalid JSON at line ' + IntToStr(I + 1);
      Exit(False);
    end;
    Root := Doc.Root;
    if not (Root.IsValid and Root.IsObject) then
    begin
      AErr := 'not a JSON object at line ' + IntToStr(I + 1);
      Exit(False);
    end;
    LType := JsonFieldStr(Root, 'type');
    if LType <> 'response_item' then
      Continue;
    Payload := Root.ObjectGet('payload');
    if not (Payload.IsValid and Payload.IsObject) then
      Continue;
    if JsonFieldStr(Payload, 'type') <> 'message' then
      Continue;
    Role := JsonFieldStr(Payload, 'role');
    if not RoleOfName(Role, R) then
      Continue;
    Content := Payload.ObjectGet('content');
    T := ContentText(Content);
    if PushTurn(ATurns, R, T) and (R = mrUser) then
      Inc(Users);
  end;
  if Length(ATurns) = 0 then
  begin
    AErr := 'no user/assistant messages found (codex rollout)';
    Exit(False);
  end;
  if Users = 0 then
  begin
    AErr := 'no user message found (codex rollout)';
    Exit(False);
  end;
  Result := True;
end;

function ParseJsonl(const AText: string; out ATurns: TImportTurns;
  out AErr: string): Boolean;
var
  Lines: TStringArray;
  I: Integer;
  Doc: IJsonDocument;
  Root, Content: TJsonValue;
  R: TMessageRole;
  T, Role: string;
  Users: Integer;
begin
  ATurns := nil;
  AErr := '';
  if not SplitLines(AText, Lines) then
  begin
    AErr := 'empty transcript';
    Exit(False);
  end;
  Users := 0;
  for I := 0 to High(Lines) do
  begin
    Doc := JsonParse(Lines[I]);
    if Doc.HasError then
    begin
      AErr := 'invalid JSON at line ' + IntToStr(I + 1);
      Exit(False);
    end;
    Root := Doc.Root;
    if not (Root.IsValid and Root.IsObject) then
    begin
      AErr := 'not a JSON object at line ' + IntToStr(I + 1);
      Exit(False);
    end;
    Role := JsonFieldStr(Root, 'role');
    if not RoleOfName(Role, R) then
    begin
      AErr := 'unknown role at line ' + IntToStr(I + 1) + ': ' + Role;
      Exit(False);
    end;
    Content := Root.ObjectGet('content');
    T := ContentText(Content);
    if PushTurn(ATurns, R, T) and (R = mrUser) then
      Inc(Users);
  end;
  if Length(ATurns) = 0 then
  begin
    AErr := 'no messages found (jsonl)';
    Exit(False);
  end;
  if Users = 0 then
  begin
    AErr := 'no user message found (jsonl)';
    Exit(False);
  end;
  Result := True;
end;

function ParseImportText(const AFormat, AText: string;
  out ATurns: TImportTurns; out AErr: string): Boolean;
var
  N: string;
begin
  N := LowerAscii(AFormat);
  if N = 'codex' then
    Exit(ParseCodex(AText, ATurns, AErr));
  if N = 'jsonl' then
    Exit(ParseJsonl(AText, ATurns, AErr));
  ATurns := nil;
  AErr := 'unsupported format: ' + AFormat;
  Result := False;
end;

end.
