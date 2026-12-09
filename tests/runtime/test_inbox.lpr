program test_inbox;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.protocol,
  code888.protocol.types,
  code888.session,
  code888.runtime.queue,
  code888.runtime.inbox,
  code888.runtime.steer;

var
  T: TTestSuite;

procedure TestFifo20;
var
  Q: TInputQueue;
  S: TSession;
  I, N: Integer;
  Msg: TMessage;
  Qid: string;
begin
  Q := TInputQueue.Create;
  S := TSession.Create('inbox-fifo');
  try
    for I := 1 to 20 do
      InboxAdmitText(Q, S, 'item-' + IntToStr(I), '2026-12-10T00:00:00Z');
    CheckEqual(20, Q.Count, '20 queued');
    for I := 1 to 20 do
    begin
      CheckTrue(InboxTryTakeHead(Q, S, '2026-12-10T00:00:01Z', Msg, Qid),
        'take ' + IntToStr(I));
      CheckEqual('item-' + IntToStr(I), Msg.Parts[0].Text,
        'fifo order ' + IntToStr(I));
    end;
    CheckEqual(0, Q.Count, 'drained');
    { promote 事件是 durable ACK：20 个 promoted 即 20 条。 }
    N := 0;
    for I := 0 to S.EventCount - 1 do
      if S.GetEvent(I).Kind = EK_USER_MESSAGE_PROMOTED then
        Inc(N);
    CheckEqual(20, N, 'promote ack events');
  finally
    S.Free;
    Q.Free;
  end;
end;

procedure TestRestoreAcrossCompactionAndMove;
var
  Q, Q2: TInputQueue;
  S: TSession;
  I: Integer;
  Ok: Boolean;
  Item: TQueuedInput;
begin
  Q := TInputQueue.Create;
  S := TSession.Create('inbox-restore');
  try
    InboxAdmitText(Q, S, 'a', '2026-12-10T00:00:00Z');
    { 压缩/移动事件夹在中间不得吞输入。 }
    S.AppendEvent(MakeEvent(S.NextId('e'), '2026-12-10T00:00:00Z', 'runtime',
      EK_META_COMPACTED, TOwnedJson('{"reason":"test"}')));
    InboxAdmitText(Q, S, 'b', '2026-12-10T00:00:00Z');
    S.AppendEvent(MakeEvent(S.NextId('e'), '2026-12-10T00:00:00Z', 'runtime',
      EK_SESSION_MOVED, TOwnedJson('{"to":"/ws/other"}')));
    InboxAdmitText(Q, S, 'c', '2026-12-10T00:00:00Z');
    Q2 := TInputQueue.Create;
    try
      InboxRestore(Q2, S);
      CheckEqual(3, Q2.Count, 'restore across compaction/move');
      for I := 1 to 3 do
      begin
        Ok := Q2.DequeueHead(Item);
        CheckTrue(Ok, 'dequeue restored');
      end;
    finally
      Q2.Free;
    end;
  finally
    S.Free;
    Q.Free;
  end;
end;

procedure TestRestoreDedupesPromoted;
var
  Q, Q2: TInputQueue;
  S: TSession;
  I: Integer;
  Msg: TMessage;
  Qid: string;
begin
  Q := TInputQueue.Create;
  S := TSession.Create('inbox-dedupe');
  try
    for I := 1 to 10 do
      InboxAdmitText(Q, S, 'x-' + IntToStr(I), '2026-12-10T00:00:00Z');
    for I := 1 to 5 do
      InboxTryTakeHead(Q, S, '2026-12-10T00:00:01Z', Msg, Qid);
    CheckEqual(5, Q.Count, 'half drained');
    Q2 := TInputQueue.Create;
    try
      InboxRestore(Q2, S);
      CheckEqual(5, Q2.Count, 'restore keeps only unconsumed');
      CheckTrue(Q2.Count > 0, 'restore non-empty');
    finally
      Q2.Free;
    end;
  finally
    S.Free;
    Q.Free;
  end;
end;

procedure TestBoundaryPredicates;
var
  St: TInboxDeliveryState;
begin
  St := DefaultInboxDeliveryState;
  St.BetweenTools := True;
  CheckTrue(InboxDeliveryAllowed(St), 'boundary allowed');
  St.ToolInFlight := True;
  CheckFalse(InboxDeliveryAllowed(St), 'mid-tool denied');
  St.ToolInFlight := False;
  St.Compacting := True;
  CheckFalse(InboxDeliveryAllowed(St), 'compacting denied');
  St.Compacting := False;
  St.Cancelling := True;
  CheckFalse(InboxDeliveryAllowed(St), 'cancelling denied');
  St.Cancelling := False;
  St.Moving := True;
  CheckFalse(InboxDeliveryAllowed(St), 'moving denied');
  CheckTrue(InboxKindOfSteer(stCurrent) = iikSteerCurrent, 'steer current');
  CheckTrue(InboxKindOfSteer(stNext) = iikSteerNext, 'steer next');
  CheckEqual('input', InboxKindToStr(iikInput), 'kind input');
  CheckEqual('steer-current', InboxKindToStr(iikSteerCurrent), 'kind steer');
end;

procedure TestSteerBounded;
var
  Box: TSteerBox;
  Item, Taken: TSteerItem;
  I: Integer;
begin
  Box := TSteerBox.Create;
  try
    for I := 1 to kSteerMaxPending + 2 do
    begin
      Item := MakeSteerItem('s' + IntToStr(I), 'text' + IntToStr(I), stCurrent);
      Box.Submit(Item);
    end;
    CheckEqual(kSteerMaxPending, Box.PendingCount, 'bounded steer cap');
    CheckEqual(2, Box.DroppedCount, 'oldest dropped');
    CheckTrue(Box.TakePending(Taken), 'take pending');
    CheckEqual('s3', Taken.Id, 'oldest surviving is s3');
  finally
    Box.Free;
  end;
end;

begin
  T := TTestSuite.Create('code888.runtime.inbox');
  T.Test('fifo 20 + durable ack', @TestFifo20);
  T.Test('restore across compaction/move', @TestRestoreAcrossCompactionAndMove);
  T.Test('restore dedupes promoted', @TestRestoreDedupesPromoted);
  T.Test('delivery boundary predicates', @TestBoundaryPredicates);
  T.Test('steer bounded drops oldest', @TestSteerBounded);
  if not T.Run then
    Halt(1);
end.
