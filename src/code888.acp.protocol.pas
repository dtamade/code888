{ acp.protocol — minimal Agent Client Protocol v1 JSON-RPC engine (I01a golden layer).

  Transport-agnostic: the CLI feeds newline-delimited JSON and receives encoded
  JSON lines through a write callback. Hosts implement IAcpHost (session
  create/load/prompt/cancel); this unit owns wire shapes, ids, errors and
  session/update notifications. Golden tests drive it with a fake host. }
unit code888.acp.protocol;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.json.builder,
  nextpas.core.text.conv;

type
  TAcpWriteProc = procedure(const ALine: string);
  TAcpUpdateSink = procedure(const AText: string) of object;

  IAcpHost = interface
    ['{C0DE8880-AC01-4F01-9E11-000000000001}']
    function NewSession(const ACwd: string; out AId, AErr: string): Boolean;
    function LoadSession(const AId, ACwd: string; out AErr: string): Boolean;
    function Prompt(const AId, AText: string; const AEmit: TAcpUpdateSink;
      out AStopReason, AErr: string): Boolean;
    procedure Cancel(const AId: string);
  end;

  TAcpServer = class
  private
    FHost: IAcpHost;
    FWrite: TAcpWriteProc;
    FUpdateSessionId: string;
    procedure EmitUpdate(const AText: string);
    function HandleRequest(const ADoc: IJsonDocument; const AIdJson: string;
      const AMethod: string): Boolean;
    procedure WriteResult(const AIdJson, AResultJson: string);
    procedure WriteError(const AIdJson: string; ACode: Integer;
      const AMessage: string);
    procedure WriteUpdate(const ASessionId, AText: string);
  public
    constructor Create(const AHost: IAcpHost; const AWrite: TAcpWriteProc);
    { Feed one JSON line. Returns False only when the line is empty/EOF. }
    function HandleLine(const ALine: string): Boolean;
  end;

implementation

constructor TAcpServer.Create(const AHost: IAcpHost; const AWrite: TAcpWriteProc);
begin
  inherited Create;
  FHost := AHost;
  FWrite := AWrite;
end;

procedure TAcpServer.WriteResult(const AIdJson, AResultJson: string);
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('jsonrpc'); B.Str('2.0');
  B.Key('id'); B.RawJson(AIdJson);
  B.Key('result'); B.RawJson(AResultJson);
  B.EndObject;
  if Assigned(FWrite) then
    FWrite(B.ToString);
end;

procedure TAcpServer.WriteError(const AIdJson: string; ACode: Integer;
  const AMessage: string);
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('jsonrpc'); B.Str('2.0');
  B.Key('id'); B.RawJson(AIdJson);
  B.Key('error'); B.BeginObject;
  B.Key('code'); B.Int(ACode);
  B.Key('message'); B.Str(AMessage);
  B.EndObject;
  B.EndObject;
  if Assigned(FWrite) then
    FWrite(B.ToString);
end;

procedure TAcpServer.WriteUpdate(const ASessionId, AText: string);
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('jsonrpc'); B.Str('2.0');
  B.Key('method'); B.Str('session/update');
  B.Key('params'); B.BeginObject;
  B.Key('sessionId'); B.Str(ASessionId);
  B.Key('update'); B.BeginObject;
  B.Key('sessionUpdate'); B.Str('agent_message_chunk');
  B.Key('content'); B.BeginObject;
  B.Key('type'); B.Str('text');
  B.Key('text'); B.Str(AText);
  B.EndObject;
  B.EndObject;
  B.EndObject;
  B.EndObject;
  if Assigned(FWrite) then
    FWrite(B.ToString);
end;

procedure TAcpServer.EmitUpdate(const AText: string);
begin
  WriteUpdate(FUpdateSessionId, AText);
end;

function RequestIdJson(const ADoc: IJsonDocument): string;
var
  V: TJsonValue;
begin
  V := ADoc.Root.ObjectGet('id');
  if V.IsValid then
    Result := V.RawSlice.ToString
  else
    Result := 'null';
end;

function RequestIdIsInt(const ADoc: IJsonDocument): Boolean;
var
  V: TJsonValue;
begin
  V := ADoc.Root.ObjectGet('id');
  Result := V.IsValid and (V.Kind = jnkInt);
end;

function ParamsString(const ADoc: IJsonDocument; const AKey: string): string;
var
  P, V: TJsonValue;
begin
  Result := '';
  P := ADoc.Root.ObjectGet('params');
  if not (P.IsValid and P.IsObject) then
    Exit;
  V := P.ObjectGet(AKey);
  if V.IsValid and (V.Kind = jnkString) then
    Result := V.AsStr.ToString;
end;

function FirstPromptText(const ADoc: IJsonDocument): string;
var
  P, Prompt, Item, V: TJsonValue;
  I: Integer;
begin
  Result := '';
  P := ADoc.Root.ObjectGet('params');
  if not (P.IsValid and P.IsObject) then
    Exit;
  Prompt := P.ObjectGet('prompt');
  if not (Prompt.IsValid and Prompt.IsArray) then
    Exit;
  for I := 0 to Integer(Prompt.ArrayLen) - 1 do
  begin
    Item := Prompt.ArrayGet(I);
    if not (Item.IsValid and Item.IsObject) then
      Continue;
    V := Item.ObjectGet('type');
    if (not V.IsValid) or (V.Kind <> jnkString) or (V.AsStr.ToString <> 'text') then
      Continue;
    V := Item.ObjectGet('text');
    if V.IsValid and (V.Kind = jnkString) then
    begin
      if Result <> '' then
        Result := Result + #10;
      Result := Result + V.AsStr.ToString;
    end;
  end;
end;

function TAcpServer.HandleRequest(const ADoc: IJsonDocument;
  const AIdJson: string; const AMethod: string): Boolean;
var
  Id, Cwd, Text, Err, Stop: string;
  CwdJson, ResultJson: string;
  B: IJsonBuilder;
begin
  Result := True;
  if AMethod = 'initialize' then
  begin
    B := JsonBuilder(256);
    B.BeginObject;
    B.Key('protocolVersion'); B.Int(1);
    B.Key('agentCapabilities'); B.BeginObject;
    B.Key('loadSession'); B.Bool(True);
    B.Key('promptCapabilities'); B.BeginObject;
    B.Key('image'); B.Bool(False);
    B.Key('audio'); B.Bool(False);
    B.Key('embeddedContext'); B.Bool(False);
    B.EndObject;
    B.EndObject;
    B.Key('authMethods'); B.BeginArray; B.EndArray;
    B.Key('agentInfo'); B.BeginObject;
    B.Key('name'); B.Str('code888');
    B.Key('version'); B.Str('0.3.0');
    B.EndObject;
    B.EndObject;
    WriteResult(AIdJson, B.ToString);
    Exit;
  end;

  if AMethod = 'session/new' then
  begin
    Cwd := ParamsString(ADoc, 'cwd');
    if Cwd = '' then
      Cwd := '.';
    if not FHost.NewSession(Cwd, Id, Err) then
    begin
      WriteError(AIdJson, -32602, Err);
      Exit;
    end;
    B := JsonBuilder(128);
    B.BeginObject;
    B.Key('sessionId'); B.Str(Id);
    B.EndObject;
    WriteResult(AIdJson, B.ToString);
    Exit;
  end;

  if AMethod = 'session/load' then
  begin
    Id := ParamsString(ADoc, 'sessionId');
    Cwd := ParamsString(ADoc, 'cwd');
    if Id = '' then
    begin
      WriteError(AIdJson, -32602, 'sessionId is required');
      Exit;
    end;
    if Cwd = '' then
      Cwd := '.';
    if not FHost.LoadSession(Id, Cwd, Err) then
    begin
      WriteError(AIdJson, -32602, Err);
      Exit;
    end;
    WriteResult(AIdJson, '{}');
    Exit;
  end;

  if AMethod = 'session/prompt' then
  begin
    Id := ParamsString(ADoc, 'sessionId');
    Text := FirstPromptText(ADoc);
    if Id = '' then
    begin
      WriteError(AIdJson, -32602, 'sessionId is required');
      Exit;
    end;
    if Text = '' then
    begin
      WriteError(AIdJson, -32602, 'prompt text is required');
      Exit;
    end;
    FUpdateSessionId := Id;
    Stop := '';
    if not FHost.Prompt(Id, Text, @EmitUpdate, Stop, Err) then
    begin
      FUpdateSessionId := '';
      WriteError(AIdJson, -32603, Err);
      Exit;
    end;
    FUpdateSessionId := '';
    if Stop = '' then
      Stop := 'end_turn';
    B := JsonBuilder(128);
    B.BeginObject;
    B.Key('stopReason'); B.Str(Stop);
    B.EndObject;
    WriteResult(AIdJson, B.ToString);
    Exit;
  end;

  if AMethod = 'session/cancel' then
  begin
    Id := ParamsString(ADoc, 'sessionId');
    if Id <> '' then
      FHost.Cancel(Id);
    { ACP cancel is a notification: no response. }
    Exit;
  end;

  WriteError(AIdJson, -32601, 'method not found: ' + AMethod);
end;

function TAcpServer.HandleLine(const ALine: string): Boolean;
var
  Doc: IJsonDocument;
  Root, IdV, MethodV: TJsonValue;
  IdJson, Method: string;
begin
  Result := False;
  if Trim(ALine) = '' then
    Exit;
  Result := True;
  Doc := JsonParse(ALine);
  if Doc.HasError or (not Doc.Root.IsObject) then
  begin
    WriteError('null', -32700, 'parse error');
    Exit;
  end;
  Root := Doc.Root;
  MethodV := Root.ObjectGet('method');
  if not (MethodV.IsValid and (MethodV.Kind = jnkString)) then
  begin
    WriteError(RequestIdJson(Doc), -32600, 'invalid request');
    Exit;
  end;
  Method := MethodV.AsStr.ToString;
  IdV := Root.ObjectGet('id');
  if not IdV.IsValid then
  begin
    { Notification. Only cancel is meaningful in this slice. }
    if Method = 'session/cancel' then
      FHost.Cancel(ParamsString(Doc, 'sessionId'));
    Exit;
  end;
  IdJson := RequestIdJson(Doc);
  HandleRequest(Doc, IdJson, Method);
end;

end.
