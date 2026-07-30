unit code888.protocol;
{**
 * protocol 最小类型（Phase 1 / D20 子集）。
 * 纯数据，无业务 IO。
 *}

{$mode objfpc}{$H+}

interface

type
  { Part 五件套（D20）；P1 主路径用 text }
  TPartKind = (
    pkText,
    pkThinking,
    pkToolUse,
    pkToolResult,
    pkImage
  );

  TPart = record
    Kind: TPartKind;
    Text: string;       { pkText / pkThinking }
    ImageRef: string;   { pkImage }
    { tool_use / tool_result 字段 Phase 3+ 再填满；P1 保留槽位 }
    ToolName: string;
    ToolId: string;
    ToolOk: Boolean;
    ToolError: string;
  end;

  TBudget = record
    TokensUsed: Integer;
    TokensLimit: Integer;
    ToolsUsed: Integer;
    ToolsLimit: Integer;
  end;

  TMessage = record
    Id: string;
    Role: string;           { user | assistant | system | tool }
    Parts: array of TPart;
  end;

  { Event 五字段必选（D20） }
  TEvent = record
    Id: string;
    Ts: string;             { RFC3339 推荐；P1 可用简易时间串 }
    Source: string;         { runtime | session | … }
    Kind: string;           { message_appended | session_state | … }
    Payload: string;        { P1：JSON 字符串占位，非完整 JSON 引擎 }
  end;

function MakeTextPart(const AText: string): TPart;
function MakeTextMessage(const AId, ARole, AText: string): TMessage;
function MakeEvent(const AId, ATs, ASource, AKind, APayload: string): TEvent;
function PartKindName(const K: TPartKind): string;

implementation

function MakeTextPart(const AText: string): TPart;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Kind := pkText;
  Result.Text := AText;
end;

function MakeTextMessage(const AId, ARole, AText: string): TMessage;
begin
  Result.Id := AId;
  Result.Role := ARole;
  SetLength(Result.Parts, 1);
  Result.Parts[0] := MakeTextPart(AText);
end;

function MakeEvent(const AId, ATs, ASource, AKind, APayload: string): TEvent;
begin
  Result.Id := AId;
  Result.Ts := ATs;
  Result.Source := ASource;
  Result.Kind := AKind;
  Result.Payload := APayload;
end;

function PartKindName(const K: TPartKind): string;
begin
  case K of
    pkText: Result := 'text';
    pkThinking: Result := 'thinking';
    pkToolUse: Result := 'tool_use';
    pkToolResult: Result := 'tool_result';
    pkImage: Result := 'image';
  else
    Result := 'unknown';
  end;
end;

end.
