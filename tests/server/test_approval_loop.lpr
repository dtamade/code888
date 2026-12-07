program test_approval_loop;

{ LR-25: DefaultServerConfirm drives a real TApprovalRegistry (approve/deny).
  The event/wait loop is exercised in the daemon gate; this test pins the
  shipped decide-consumption path without a 120s timeout. }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.time,
  code888.protocol,
  code888.server.agent,
  code888.server.approval;

function TempHome(const ATag: string): string;
begin
  Result := PathJoin2(GetTempDir, 'code888-approval-' + ATag + '-' +
    IntToStr(GetTickCount64));
  MkdirAll(Result);
end;

procedure RunLeg(AApproved: Boolean; const ATag: string);
var
  Srv: TAgentServer;
  Reg: TApprovalRegistry;
  Winner, Ok, Got, Always: Boolean;
  Fb, Key, Home: string;
begin
  Home := TempHome(ATag);
  Srv := TAgentServer.Create(Home);
  try
    SetConfirmTestContext(Srv, 'sess');
    Reg := ApprovalRegistryForTest(Srv);
    CheckTrue(Reg <> nil, ATag + ': registry');
    Key := MakeApprovalKey('WriteFile', '');
    CheckTrue(Reg.Claim('sess', Key, 0, 'test', AApproved, Winner) = acoFirst,
      ATag + ': seed claim first');
    Ok := DefaultServerConfirm('WriteFile', 'test reason', Got, Fb, Always);
    CheckTrue(Ok, ATag + ': confirm returns');
    CheckEqual(AApproved, Got, ATag + ': decide consumed');
  finally
    SetConfirmTestContext(nil, '');
    Srv.Free;
  end;
end;

procedure TestApprove;
begin
  RunLeg(True, 'ok');
end;

procedure TestDeny;
begin
  RunLeg(False, 'no');
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('LR-25 approval loop');
  T.Test('approve', @TestApprove);
  T.Test('deny', @TestDeny);
  if not T.Run then
    Halt(1);
end.
