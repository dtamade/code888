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
 *   2. `opencode` —— OpenCode `session export` 的 JSON：
 *      `messages[]` 里 user.text / assistant.content[].text（跳过 reasoning、
 *      tool、idle 等非对话项）。
 *   3. `grok` —— Grok CLI 会话目录里的 `chat_history.jsonl`：
 *      `type=user|assistant`；content 可为字符串或 `[{type:text,text:…}]`；
 *      跳过 system 与 grok 注入的 `<system-reminder>` / `<user_info>` 包装。
 *   4. `jsonl` —— 通用一行一消息：`{"role":"user|assistant","content":"…"}`；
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

{ 支持的格式名（大小写不敏感）：codex / opencode / grok / jsonl。 }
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
  Result := (N = 'codex') or (N = 'opencode') or (N = 'grok') or
    (N = 'jsonl');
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

{ OpenCode `session export`：对象 { info, messages[] }。
  user -> messages[i].text；assistant -> messages[i].content[] 里 type=text 的
  项按行拼接（reasoning/tool/idle 一律跳过）。 }
function ParseOpencode(const AText: string; out ATurns: TImportTurns;
  out AErr: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Msgs, M, Content, Item: TJsonValue;
  I, J: Integer;
  MType, T: string;
  R: TMessageRole;
  Users: Integer;
begin
  ATurns := nil;
  AErr := '';
  Doc := JsonParse(AText);
  if Doc.HasError then
  begin
    AErr := 'opencode export is not valid JSON';
    Exit(False);
  end;
  Root := Doc.Root;
  if not (Root.IsValid and Root.IsObject) then
  begin
    AErr := 'opencode export is not a JSON object';
    Exit(False);
  end;
  Msgs := Root.ObjectGet('messages');
  if not (Msgs.IsValid and Msgs.IsArray) then
  begin
    AErr := 'opencode export has no messages array';
    Exit(False);
  end;
  Users := 0;
  for I := 0 to Integer(Msgs.ArrayLen) - 1 do
  begin
    M := Msgs.ArrayGet(UInt32(I));
    if not (M.IsValid and M.IsObject) then
      Continue;
    MType := LowerAscii(JsonFieldStr(M, 'type'));
    if MType = 'user' then
    begin
      T := JsonFieldStr(M, 'text');
      if PushTurn(ATurns, mrUser, T) then
        Inc(Users);
    end
    else if MType = 'assistant' then
    begin
      R := mrAssistant;
      T := '';
      Content := M.ObjectGet('content');
      if Content.IsValid and Content.IsArray then
        for J := 0 to Integer(Content.ArrayLen) - 1 do
        begin
          Item := Content.ArrayGet(UInt32(J));
          if not (Item.IsValid and Item.IsObject) then
            Continue;
          if LowerAscii(JsonFieldStr(Item, 'type')) <> 'text' then
            Continue;
          if T <> '' then
            T := T + #10;
          T := T + JsonFieldStr(Item, 'text');
        end;
      PushTurn(ATurns, R, T);
    end;
  end;
  if Length(ATurns) = 0 then
  begin
    AErr := 'no user/assistant messages found (opencode export)';
    Exit(False);
  end;
  if Users = 0 then
  begin
    AErr := 'no user message found (opencode export)';
    Exit(False);
  end;
  Result := True;
end;

{ Grok CLI 的会话转录 `chat_history.jsonl`：type=user|assistant，content 为
  字符串或 [{type:text,text}]。跳过 system 与 grok 自己注入的上下文包装。 }
function GrokInjected(const AText: string): Boolean;
var
  T: string;
begin
  T := Trim(AText);
  Result := (Pos('<system-reminder>', T) = 1) or (Pos('<user_info>', T) = 1);
end;

function ParseGrok(const AText: string; out ATurns: TImportTurns;
  out AErr: string): Boolean;
var
  Lines: TStringArray;
  I: Integer;
  Doc: IJsonDocument;
  Root, Content: TJsonValue;
  MType, T: string;
  R: TMessageRole;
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
    MType := LowerAscii(JsonFieldStr(Root, 'type'));
    if MType = 'user' then
      R := mrUser
    else if MType = 'assistant' then
      R := mrAssistant
    else
      Continue;
    Content := Root.ObjectGet('content');
    T := ContentText(Content);
    if (R = mrUser) and GrokInjected(T) then
      Continue;
    if PushTurn(ATurns, R, T) and (R = mrUser) then
      Inc(Users);
  end;
  if Length(ATurns) = 0 then
  begin
    AErr := 'no user/assistant messages found (grok chat_history)';
    Exit(False);
  end;
  if Users = 0 then
  begin
    AErr := 'no user message found (grok chat_history)';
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
  if N = 'opencode' then
    Exit(ParseOpencode(AText, ATurns, AErr));
  if N = 'grok' then
    Exit(ParseGrok(AText, ATurns, AErr));
  if N = 'jsonl' then
    Exit(ParseJsonl(AText, ATurns, AErr));
  ATurns := nil;
  AErr := 'unsupported format: ' + AFormat;
  Result := False;
end;

end.
