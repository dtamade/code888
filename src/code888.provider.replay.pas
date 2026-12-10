unit code888.provider.replay;
{**
 * ReplayProvider（D22 扩展）：零网络，按预录 StreamDelta 重放。
 * 与 Fake 同形 ILLMCompletion；用于确定性回归。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.protocol,
  code888.provider;

type
  TReplayDeltaSequence = array of TStreamDeltaArray;

  TReplayProvider = class(TInterfacedObject, TLLMProvider)
  private
    FAPIKey: string;
    FBaseURL: string;
    FDeltas: TStreamDeltaArray;
    { 多轮脚本：按 ChatCompletion 调用序推进；耗尽后重复最后一段
      （单段夹具 = 旧行为逐字不变）。 }
    FSequence: array of TStreamDeltaArray;
    FSeqIndex: Integer;
  public
    constructor Create(const ADeltas: array of TStreamDelta);
    constructor CreateSequence(const ASequence: array of TStreamDeltaArray);
    class function FromAssistantText(const AText: string): TReplayProvider; static;
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

procedure EnsureReplayRegistered(const AText: string = 'replay-reply');
{ R914 演练入口：CODE888_REPLAY_FIXTURE 指向含 {"deltas":[...]} 的 JSON 文件时，
  按夹具注册（可发 tool_use_* 帧）；env 未设/解析失败 = 退回纯文本注册。
  生产默认不设，行为逐字不变。 }
procedure EnsureReplayRegisteredFromEnv;

{ D4 replay 夹具装载：tests/fixtures/provider_replay.json → delta 序列。
  全量 StreamDelta 形状（text/thinking/tool_use_start/delta/end/message_end/
  error），未知 kind 即 fail-closed False（不静默丢帧）。
  工具帧键：tool_id/tool_name/tool_index + start/end 帧 tool_input（缺省 '{}'，
  与 openai 桶空参同口径）/ delta 帧 tool_args_frag（缺省 ''）。 }
function TryParseReplayFixture(const AJson: string;
  out ADeltas: TStreamDeltaArray): Boolean;

{ 多轮回放夹具：{"responses":[[delta,...],[delta,...]]}——每次 ChatCompletion
  取下一段；单轮夹具仍走 TryParseReplayFixture（deltas 键）。 }
function TryParseReplaySequence(const AJson: string;
  out AResponses: TReplayDeltaSequence): Boolean;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.text.conv,
  nextpas.core.fs,
  nextpas.core.os.env;

constructor TReplayProvider.Create(const ADeltas: array of TStreamDelta);
var
  I: Integer;
begin
  inherited Create;
  SetLength(FDeltas, Length(ADeltas));
  for I := 0 to High(ADeltas) do
    FDeltas[I] := ADeltas[I];
  SetLength(FSequence, 1);
  FSequence[0] := FDeltas;
  FSeqIndex := 0;
  FAPIKey := '';
  FBaseURL := '';
end;

constructor TReplayProvider.CreateSequence(
  const ASequence: array of TStreamDeltaArray);
var
  I: Integer;
begin
  inherited Create;
  SetLength(FSequence, Length(ASequence));
  for I := 0 to High(ASequence) do
    FSequence[I] := ASequence[I];
  if Length(FSequence) > 0 then
    FDeltas := FSequence[High(FSequence)]; { empty-fallback not used }
  FSeqIndex := 0;
  FAPIKey := '';
  FBaseURL := '';
end;

class function TReplayProvider.FromAssistantText(const AText: string): TReplayProvider;
var
  Ds: array of TStreamDelta;
  D: TStreamDelta;
begin
  SetLength(Ds, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := AText;
  Ds[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  Ds[1] := D;
  Result := TReplayProvider.Create(Ds);
end;

procedure TReplayProvider.SetAPIKey(const Key: string);
begin
  FAPIKey := Key;
end;

{ B8：回放实现无 key 来源，恒不可刷新 }
procedure TReplayProvider.SetKeyEnvName(const AName: string);
begin
end;

function TReplayProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TReplayProvider.SetBaseURL(const URL: string);
begin
  FBaseURL := URL;
end;

function TReplayProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
begin
  if Length(FSequence) = 0 then
    D := FDeltas
  else
  begin
    D := FSequence[FSeqIndex];
    if FSeqIndex < High(FSequence) then
      Inc(FSeqIndex);
  end;
  Result := TBufferedCompletion.Create(D);
end;

function TReplayProvider.APIKey: string;
begin
  Result := FAPIKey;
end;

function TReplayProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0].Id := 'replay';
  Result[0].DisplayName := 'Replay Provider';
end;

procedure EnsureReplayRegistered(const AText: string);
var
  P: TLLMProvider;
begin
  if ProviderRegistered('replay') then
    Exit;
  P := TReplayProvider.FromAssistantText(AText);
  RegisterProvider('replay', P);
end;

procedure EnsureReplayRegisteredFromEnv;
var
  Path, Text: string;
  Deltas: TStreamDeltaArray;
  Seq: TReplayDeltaSequence;
  P: TLLMProvider;
begin
  if ProviderRegistered('replay') then
    Exit;
  Path := Trim(GetEnv('CODE888_REPLAY_FIXTURE'));
  if (Path <> '') and FileExists(Path) then
  begin
    try
      Text := ReadFileText(Path);
      if TryParseReplaySequence(Text, Seq) then
      begin
        P := TReplayProvider.CreateSequence(Seq);
        RegisterProvider('replay', P);
        Exit;
      end;
      if TryParseReplayFixture(Text, Deltas) then
      begin
        P := TReplayProvider.Create(Deltas);
        RegisterProvider('replay', P);
        Exit;
      end;
    except
      on E: TObject do
        ; { 坏夹具退回纯文本，不反噬启动 }
    end;
  end;
  EnsureReplayRegistered;
end;

function ParseReplayDeltas(const Arr: TJsonValue;
  out ADeltas: TStreamDeltaArray): Boolean;
var
  Item: TJsonValue;
  I, N: Integer;
  KindStr, TextStr, ReasonStr, CodeStr, MsgStr: string;
  K: TStreamDeltaKind;
  R: TFinishReason;
  D: TStreamDelta;
begin
  Result := False;
  ADeltas := nil;
  if not Arr.IsArray then
    Exit;
  N := Integer(Arr.ArrayLen);
  SetLength(ADeltas, N);
  for I := 0 to N - 1 do
  begin
    Item := Arr.ArrayGet(UInt32(I));
    if not Item.IsObject then
    begin
      ADeltas := nil;
      Exit;
    end;
    KindStr := LowerCase(string(Item.ObjectGet('kind').AsStr.ToString));
    if not TryStrToStreamDeltaKind(KindStr, K) then
    begin
      ADeltas := nil;
      Exit;
    end;
    D := EmptyStreamDelta;
    case K of
      sdkTextDelta, sdkThinkingDelta:
        begin
          D.Kind := K;
          if Item.ObjectHas('text') then
            TextStr := string(Item.ObjectGet('text').AsStr.ToString)
          else
            TextStr := '';
          D.Text := TextStr;
        end;
      sdkMessageEnd:
        begin
          D.Kind := sdkMessageEnd;
          if Item.ObjectHas('finish_reason') then
          begin
            ReasonStr := LowerCase(string(
              Item.ObjectGet('finish_reason').AsStr.ToString));
            if not TryStrToFinishReason(ReasonStr, R) then
              R := frUnknown;
          end
          else
            R := frUnknown;
          D.FinishReason := R;
          if Item.ObjectHas('done') and Item.ObjectGet('done').IsBool then
            D.Done := Item.ObjectGet('done').AsBool
          else
            D.Done := True;
        end;
      sdkError:
        begin
          D.Kind := sdkError;
          if Item.ObjectHas('code') then
            CodeStr := string(Item.ObjectGet('code').AsStr.ToString)
          else
            CodeStr := 'replay_error';
          if Item.ObjectHas('message') then
            MsgStr := string(Item.ObjectGet('message').AsStr.ToString)
          else
            MsgStr := CodeStr;
          { 夹具兼容双形态：message/code 与 ErrorCode/ErrorMessage 双键 }
          if Item.ObjectHas('ErrorCode') then
            CodeStr := string(Item.ObjectGet('ErrorCode').AsStr.ToString);
          if Item.ObjectHas('ErrorMessage') then
            MsgStr := string(Item.ObjectGet('ErrorMessage').AsStr.ToString);
          D.ErrorCode := CodeStr;
          D.ErrorMessage := MsgStr;
          D.Done := True;
        end;
      sdkToolUseStart, sdkToolUseDelta, sdkToolUseEnd:
        begin
          D.Kind := K;
          if Item.ObjectHas('tool_id') then
            D.ToolId := string(Item.ObjectGet('tool_id').AsStr.ToString);
          if Item.ObjectHas('tool_name') then
            D.ToolName := string(Item.ObjectGet('tool_name').AsStr.ToString);
          if Item.ObjectHas('tool_index') and
            Item.ObjectGet('tool_index').IsInt then
            D.ToolIndex := Integer(Item.ObjectGet('tool_index').AsInt);
          if K = sdkToolUseDelta then
          begin
            if Item.ObjectHas('tool_args_frag') then
              D.ToolArgsFrag := string(
                Item.ObjectGet('tool_args_frag').AsStr.ToString)
            else if Item.ObjectHas('arguments') then
              D.ToolArgsFrag := string(
                Item.ObjectGet('arguments').AsStr.ToString);
          end
          else if K = sdkToolUseEnd then
          begin
            if Item.ObjectHas('tool_input') then
              D.ToolInput := TOwnedJson(string(
                Item.ObjectGet('tool_input').AsStr.ToString))
            else if Item.ObjectHas('input') then
              D.ToolInput := TOwnedJson(string(
                Item.ObjectGet('input').AsStr.ToString))
            else
              D.ToolInput := TOwnedJson('{}');
          end;
        end;
    else
      begin
        { 未知 kind fail-closed，不静默丢帧 }
        ADeltas := nil;
        Exit;
      end;
    end;
    ADeltas[I] := D;
  end;
  Result := True;
end;

function TryParseReplayFixture(const AJson: string;
  out ADeltas: TStreamDeltaArray): Boolean;
var
  Doc: IJsonDocument;
  Root, Arr: TJsonValue;
begin
  Result := False;
  ADeltas := nil;
  Doc := JsonParse(AJson);
  if Doc.HasError then
    Exit;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  if not Root.ObjectHas('deltas') then
    Exit;
  Arr := Root.ObjectGet('deltas');
  Result := ParseReplayDeltas(Arr, ADeltas);
end;

function TryParseReplaySequence(const AJson: string;
  out AResponses: TReplayDeltaSequence): Boolean;
var
  Doc: IJsonDocument;
  Root, Arr: TJsonValue;
  I, N: Integer;
begin
  Result := False;
  AResponses := nil;
  Doc := JsonParse(AJson);
  if Doc.HasError then
    Exit;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  if not Root.ObjectHas('responses') then
    Exit;
  Arr := Root.ObjectGet('responses');
  if not Arr.IsArray then
    Exit;
  N := Integer(Arr.ArrayLen);
  if N <= 0 then
    Exit;
  SetLength(AResponses, N);
  for I := 0 to N - 1 do
    if not ParseReplayDeltas(Arr.ArrayGet(UInt32(I)), AResponses[I]) then
    begin
      AResponses := nil;
      Exit;
    end;
  Result := True;
end;

end.
