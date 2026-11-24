{ code888.runtime.activity — 生成中活动视图（MC3）。

  职责：把正在流出的 turn 内容维护成**有界、可快照、带身份与 live 版本**的
  状态，供 server 投影/订阅与客户端重连恢复。不是持久事实：只有取消时
  runtime 才把半截内容转成带标记消息（R-B82）；本单元不写盘、不回调 IO。

  身份与版本（§9.44）：
    - TurnId：每 turn 开始由 runtime 生成（稳定，不随 attempt 变）；
    - Attempt：外层请求重试序号；新 attempt 清空活动块（事件 aekAttempt
      让客户端重置该 turn 的 live 视图）；
    - BlockId：`a<attempt>b<n>`（text/thinking）或 `a<attempt>t<n>`（tool），
      同 attempt 内稳定，不与持久 message/block 身份混用；
    - Seq：本 turn 活动版本的单调序号（事件逐个 +1；快照带当前 Seq）。
      只用于 live 缺口/重复检测，不与持久 event seq 比较。

  有界：单块 64KiB、整轮 256KiB、最多 128 块；超限以 UTF-8 安全截断并置
  Truncated=True（显式，不静默假装全文）。终态后迟到 delta 一律拒绝
  （AClosed），不会覆盖终态。

  线程纪律：本单元零锁；调用方（runtime.ops）持锁串行化 Begin/Attempt/
  Apply/End 与 Snapshot 拷贝。事件数组在锁内生成、锁外派发。 }

unit code888.runtime.activity;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.utf8,
  code888.protocol.types;

const
  kActivityBlockMaxBytes = 64 * 1024;
  kActivityTotalMaxBytes = 256 * 1024;
  kActivityMaxBlocks = 128;

type
  TActivityBlockKind = (abkText, abkThinking, abkTool);

  TActivityBlock = record
    Id: string;
    Kind: TActivityBlockKind;
    Text: string;
    ToolName: string;
    ToolInput: string;
    Closed: Boolean;
    Truncated: Boolean;
  end;
  TActivityBlocks = array of TActivityBlock;

  TActivitySnapshot = record
    TurnId: string;
    Attempt: Integer;
    Seq: Int64;
    State: string;
    Blocks: TActivityBlocks;
    Closed: Boolean;
    Cancelled: Boolean;
    Truncated: Boolean;
    TotalBytes: Integer;
  end;

  TActivityEventKind = (aekBegin, aekAttempt, aekBlockBegin, aekBlockAppend,
    aekBlockEnd, aekEnd);

  TActivityEvent = record
    Kind: TActivityEventKind;
    TurnId: string;
    Attempt: Integer;
    Seq: Int64;
    BlockId: string;
    BlockKind: TActivityBlockKind;
    { aekBlockAppend：本次接受的追加文本 / 工具参数片段；
      aekBlockEnd（tool）：权威 ToolInput。 }
    Text: string;
    ToolName: string;
    ToolInput: string;
    State: string;
    Cancelled: Boolean;
    Truncated: Boolean;
  end;
  TActivityEvents = array of TActivityEvent;
  TActivityObserver = procedure(const AEvents: TActivityEvents);

  { MC3 多订阅者面：每个连接/消费者独立接收（生命周期由实现方引用计数
    持有；hub 不回调阻塞生产者）。 }
  IActivitySink = interface
    ['{A7C88806-0E01-4F18-9B04-C0DE888F0704}']
    procedure OnActivity(const AEvents: TActivityEvents);
  end;

  { MC3 可选宿主能力面：turn/request 机器 QI 探测（缺席零影响，测试替身
    零改动；与 IRequestMachineFactory 同哲学）。 }
  IActivityHost = interface
    ['{A7C88805-0E01-4F18-9B03-C0DE888F0703}']
    procedure ActivityBegin(const ATurnId: string);
    procedure ActivityEnd(ACancelled: Boolean);
    procedure ActivityAttempt(AAttempt: Integer);
  end;

  TActivityState = record
    Snap: TActivitySnapshot;
    { 当前打开块下标（-1=无） }
    Cur: Integer;
    BlockSeq: Integer;
    Active: Boolean;
  end;

{ 新 turn：重置身份/版本/块；发 aekBegin（Seq=1，State=AState）。 }
procedure ActivityBegin(var A: TActivityState; const ATurnId, AState: string;
  out AEvents: TActivityEvents);
{ 新 attempt：清空本 turn 活动块并递增 Attempt；发 aekAttempt（含被关闭
  块的 aekBlockEnd）。终态后或空 TurnId 时 no-op。 }
procedure ActivityAttempt(var A: TActivityState; AAttempt: Integer;
  out AEvents: TActivityEvents);
{ 应用一条流 delta。接受则更新快照/发事件并置 AAccepted=True；终态后、
  未知 kind 或没有实际变化时 AAccepted=False（零事件）。 }
procedure ActivityApplyDelta(var A: TActivityState; const ADelta: TStreamDelta;
  out AEvents: TActivityEvents; out AAccepted: Boolean);
{ 终态收口：关闭当前块并发 aekEnd；幂等（已 Closed 则 no-op）。 }
procedure ActivityEnd(var A: TActivityState; const AState: string;
  ACancelled: Boolean; out AEvents: TActivityEvents);
{ 深拷贝快照（块数组独立；调用方持锁调用）。 }
function ActivitySnapshotOf(const A: TActivityState): TActivitySnapshot;

implementation

procedure AddEvent(var AEvents: TActivityEvents; const A: TActivityState;
  AKind: TActivityEventKind; const ABlockId: string;
  ABlockKind: TActivityBlockKind);
var
  N: Integer;
begin
  N := Length(AEvents);
  SetLength(AEvents, N + 1);
  AEvents[N] := Default(TActivityEvent);
  AEvents[N].Kind := AKind;
  AEvents[N].TurnId := A.Snap.TurnId;
  AEvents[N].Attempt := A.Snap.Attempt;
  AEvents[N].Seq := A.Snap.Seq;
  AEvents[N].BlockId := ABlockId;
  AEvents[N].BlockKind := ABlockKind;
end;

procedure BumpSeq(var A: TActivityState);
begin
  Inc(A.Snap.Seq);
end;

procedure CloseCurrent(var A: TActivityState; out AEvents: TActivityEvents);
var
  B: TActivityBlock;
  N: Integer;
begin
  if (A.Cur < 0) or (A.Cur > High(A.Snap.Blocks)) then
  begin
    A.Cur := -1;
    Exit;
  end;
  B := A.Snap.Blocks[A.Cur];
  if B.Closed then
  begin
    A.Cur := -1;
    Exit;
  end;
  B.Closed := True;
  A.Snap.Blocks[A.Cur] := B;
  BumpSeq(A);
  AddEvent(AEvents, A, aekBlockEnd, B.Id, B.Kind);
  N := High(AEvents);
  AEvents[N].Text := B.Text;
  AEvents[N].ToolName := B.ToolName;
  AEvents[N].ToolInput := B.ToolInput;
  A.Cur := -1;
end;

function NewBlockId(var A: TActivityState;
  AKind: TActivityBlockKind): string;
begin
  Inc(A.BlockSeq);
  if AKind = abkTool then
    Result := 'a' + IntToStr(A.Snap.Attempt) + 't' + IntToStr(A.BlockSeq)
  else
    Result := 'a' + IntToStr(A.Snap.Attempt) + 'b' + IntToStr(A.BlockSeq);
end;

function OpenBlock(var A: TActivityState; AKind: TActivityBlockKind;
  const AToolName: string; out AEvents: TActivityEvents): Integer;
var
  N: Integer;
begin
  if Length(A.Snap.Blocks) >= kActivityMaxBlocks then
  begin
    { 有界：丢最老块并显式置 Truncated；客户端以快照重同步。 }
    if Length(A.Snap.Blocks) > 0 then
    begin
      A.Snap.Blocks := Copy(A.Snap.Blocks, 1, Length(A.Snap.Blocks) - 1);
      A.Snap.Truncated := True;
      if A.Cur > 0 then
        Dec(A.Cur)
      else if A.Cur = 0 then
        A.Cur := -1;
    end;
  end;
  N := Length(A.Snap.Blocks);
  SetLength(A.Snap.Blocks, N + 1);
  A.Snap.Blocks[N] := Default(TActivityBlock);
  A.Snap.Blocks[N].Id := NewBlockId(A, AKind);
  A.Snap.Blocks[N].Kind := AKind;
  A.Snap.Blocks[N].ToolName := AToolName;
  A.Cur := N;
  BumpSeq(A);
  AddEvent(AEvents, A, aekBlockBegin, A.Snap.Blocks[N].Id, AKind);
  AEvents[High(AEvents)].ToolName := AToolName;
  Result := N;
end;

procedure AppendText(var A: TActivityState; AKind: TActivityBlockKind;
  const AText: string; out AEvents: TActivityEvents);
var
  Room, L, TakeLen, N: Integer;
  S: string;
  B: TActivityBlock;
begin
  if AText = '' then
    Exit;
  Room := kActivityTotalMaxBytes - A.Snap.TotalBytes;
  if Room > kActivityBlockMaxBytes - Length(
    A.Snap.Blocks[A.Cur].Text) then
    Room := kActivityBlockMaxBytes - Length(A.Snap.Blocks[A.Cur].Text);
  if Room <= 0 then
  begin
    A.Snap.Truncated := True;
    B := A.Snap.Blocks[A.Cur];
    B.Truncated := True;
    A.Snap.Blocks[A.Cur] := B;
    Exit;
  end;
  L := Length(AText);
  if L > Room then
  begin
    S := UTF8SafeTruncate(AText, Room);
    A.Snap.Truncated := True;
    B := A.Snap.Blocks[A.Cur];
    B.Truncated := True;
    A.Snap.Blocks[A.Cur] := B;
  end
  else
    S := AText;
  TakeLen := Length(S);
  if TakeLen = 0 then
    Exit;
  B := A.Snap.Blocks[A.Cur];
  B.Text := B.Text + S;
  A.Snap.Blocks[A.Cur] := B;
  Inc(A.Snap.TotalBytes, TakeLen);
  BumpSeq(A);
  AddEvent(AEvents, A, aekBlockAppend, B.Id, AKind);
  N := High(AEvents);
  AEvents[N].Text := S;
  AEvents[N].Truncated := A.Snap.Truncated;
end;

procedure ActivityBegin(var A: TActivityState; const ATurnId, AState: string;
  out AEvents: TActivityEvents);
begin
  AEvents := nil;
  A := Default(TActivityState);
  A.Snap.TurnId := ATurnId;
  A.Snap.Attempt := 1;
  A.Snap.State := AState;
  A.Snap.Seq := 0;
  A.Cur := -1;
  A.BlockSeq := 0;
  A.Active := ATurnId <> '';
  if not A.Active then
    Exit;
  BumpSeq(A);
  AddEvent(AEvents, A, aekBegin, '', abkText);
  AEvents[High(AEvents)].State := AState;
end;

procedure ActivityAttempt(var A: TActivityState; AAttempt: Integer;
  out AEvents: TActivityEvents);
var
  B: TActivityBlock;
  N: Integer;
begin
  AEvents := nil;
  if (not A.Active) or A.Snap.Closed or (AAttempt <= 0) then
    Exit;
  CloseCurrent(A, AEvents);
  { 新 attempt：清空块（客户端见 aekAttempt 重置该 turn 的 live 视图），
    同时把被关闭块的终态事件先发出。 }
  for N := 0 to High(A.Snap.Blocks) do
    if not A.Snap.Blocks[N].Closed then
    begin
      B := A.Snap.Blocks[N];
      B.Closed := True;
      A.Snap.Blocks[N] := B;
      BumpSeq(A);
      AddEvent(AEvents, A, aekBlockEnd, B.Id, B.Kind);
      AEvents[High(AEvents)].Text := B.Text;
      AEvents[High(AEvents)].ToolName := B.ToolName;
      AEvents[High(AEvents)].ToolInput := B.ToolInput;
    end;
  A.Snap.Blocks := nil;
  A.Snap.TotalBytes := 0;
  A.Cur := -1;
  A.BlockSeq := 0;
  A.Snap.Attempt := AAttempt;
  A.Snap.Truncated := False;
  BumpSeq(A);
  AddEvent(AEvents, A, aekAttempt, '', abkText);
end;

procedure ActivityApplyDelta(var A: TActivityState; const ADelta: TStreamDelta;
  out AEvents: TActivityEvents; out AAccepted: Boolean);
var
  N: Integer;
  WantKind: TActivityBlockKind;
  B: TActivityBlock;
begin
  AEvents := nil;
  AAccepted := False;
  if (not A.Active) or A.Snap.Closed then
    Exit;
  case ADelta.Kind of
    sdkTextDelta, sdkThinkingDelta:
      begin
        if ADelta.Text = '' then
          Exit;
        if ADelta.Kind = sdkThinkingDelta then
          WantKind := abkThinking
        else
          WantKind := abkText;
        if (A.Cur < 0) or (A.Cur > High(A.Snap.Blocks)) or
          (A.Snap.Blocks[A.Cur].Kind <> WantKind) or
          A.Snap.Blocks[A.Cur].Closed then
        begin
          CloseCurrent(A, AEvents);
          OpenBlock(A, WantKind, '', AEvents);
        end;
        AppendText(A, WantKind, ADelta.Text, AEvents);
        AAccepted := Length(AEvents) > 0;
      end;
    sdkToolUseStart:
      begin
        CloseCurrent(A, AEvents);
        OpenBlock(A, abkTool, ADelta.ToolName, AEvents);
        A.Snap.State := 'Tools';
        AAccepted := True;
      end;
    sdkToolUseDelta:
      begin
        if (A.Cur < 0) or (A.Cur > High(A.Snap.Blocks)) or
          (A.Snap.Blocks[A.Cur].Kind <> abkTool) or
          (ADelta.ToolArgsFrag = '') then
          Exit;
        B := A.Snap.Blocks[A.Cur];
        if Length(B.ToolInput) + Length(ADelta.ToolArgsFrag) >
          kActivityBlockMaxBytes then
        begin
          A.Snap.Truncated := True;
          B.Truncated := True;
          A.Snap.Blocks[A.Cur] := B;
          Exit;
        end;
        B.ToolInput := B.ToolInput + ADelta.ToolArgsFrag;
        A.Snap.Blocks[A.Cur] := B;
        Inc(A.Snap.TotalBytes, Length(ADelta.ToolArgsFrag));
        BumpSeq(A);
        AddEvent(AEvents, A, aekBlockAppend, B.Id, abkTool);
        N := High(AEvents);
        AEvents[N].ToolName := B.ToolName;
        AEvents[N].ToolInput := ADelta.ToolArgsFrag;
        AAccepted := True;
      end;
    sdkToolUseEnd:
      begin
        if (A.Cur < 0) or (A.Cur > High(A.Snap.Blocks)) or
          (A.Snap.Blocks[A.Cur].Kind <> abkTool) then
          Exit;
        B := A.Snap.Blocks[A.Cur];
        if string(ADelta.ToolInput) <> '' then
          B.ToolInput := UTF8SafeTruncate(string(ADelta.ToolInput),
            kActivityBlockMaxBytes);
        B.Closed := True;
        A.Snap.Blocks[A.Cur] := B;
        A.Cur := -1;
        BumpSeq(A);
        AddEvent(AEvents, A, aekBlockEnd, B.Id, abkTool);
        N := High(AEvents);
        AEvents[N].ToolName := B.ToolName;
        AEvents[N].ToolInput := B.ToolInput;
        AAccepted := True;
      end;
    sdkMessageEnd:
      begin
        CloseCurrent(A, AEvents);
        AAccepted := Length(AEvents) > 0;
      end;
  else
    { sdkError：活动视图不折叠错误（重试/终态由 turn 决定），零事件。 }
  end;
end;

procedure ActivityEnd(var A: TActivityState; const AState: string;
  ACancelled: Boolean; out AEvents: TActivityEvents);
begin
  AEvents := nil;
  if (not A.Active) or A.Snap.Closed then
    Exit;
  CloseCurrent(A, AEvents);
  A.Snap.Closed := True;
  A.Snap.Cancelled := ACancelled;
  A.Snap.State := AState;
  BumpSeq(A);
  AddEvent(AEvents, A, aekEnd, '', abkText);
  AEvents[High(AEvents)].State := AState;
  AEvents[High(AEvents)].Cancelled := ACancelled;
  AEvents[High(AEvents)].Truncated := A.Snap.Truncated;
end;

function ActivitySnapshotOf(const A: TActivityState): TActivitySnapshot;
begin
  Result := A.Snap;
  if Length(A.Snap.Blocks) > 0 then
    Result.Blocks := Copy(A.Snap.Blocks, 0, Length(A.Snap.Blocks))
  else
    Result.Blocks := nil;
end;

end.
