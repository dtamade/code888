unit code888.tui.port;

{**
 * M13 S8 — TUI ↔ runtime 边界端口（依赖反转）。
 *
 * TUI 核心（session/loop）只依赖本接口，不 uses 任何 runtime/session/
 * workspace 单元：门测注入 Fake 实现；真接线只在装配点（cli main）。
 * 符合 CONTRACT §6 不变量 2/3（TUI 不得直接访问 workspace/git/provider；
 * Agent 写路径只经 runtime）。
 *}

{$mode objfpc}{$H+}

interface

type
  IRuntimePort = interface
    { 提交用户输入（Enter）→ 发起一轮 agent 运行 }
    procedure RunRequest(const AText: string);
    { 取消当前运行（UI 取消，不删会话目录，CONTRACT §7） }
    procedure CancelRun;
    { /resume <id>：恢复既有会话 }
    procedure ResumeSession(const AId: string);
    { S33b：/optimize——提示词优化（provider completion 一回合，异步）
      结果经 TRuntimeBridge.PollOptimizeResult 回注 }
    procedure OptimizePrompt(const AText: string);
    { 刷新状态条（budget/session/state） }
    procedure RequestStatus;
    { /quit：退出 TUI }
    procedure Quit;
  end;

  { 测试桩：记录全部调用，供断言 }
  TFakeRuntimePort = class(TInterfacedObject, IRuntimePort)
  public
    RunCalls: array of string;
    CancelCalls: Integer;
    ResumeCalls: array of string;
    OptimizeCalls: array of string;
    StatusCalls: Integer;
    QuitCalls: Integer;
    procedure RunRequest(const AText: string);
    procedure CancelRun;
    procedure ResumeSession(const AId: string);
    procedure OptimizePrompt(const AText: string);
    procedure RequestStatus;
    procedure Quit;
  end;

implementation

procedure TFakeRuntimePort.RunRequest(const AText: string);
begin
  System.SetLength(RunCalls, System.Length(RunCalls) + 1);
  RunCalls[System.Length(RunCalls) - 1] := AText;
end;

procedure TFakeRuntimePort.CancelRun;
begin
  Inc(CancelCalls);
end;

procedure TFakeRuntimePort.ResumeSession(const AId: string);
begin
  System.SetLength(ResumeCalls, System.Length(ResumeCalls) + 1);
  ResumeCalls[System.Length(ResumeCalls) - 1] := AId;
end;

procedure TFakeRuntimePort.RequestStatus;
begin
  Inc(StatusCalls);
end;

procedure TFakeRuntimePort.OptimizePrompt(const AText: string);
begin
  System.SetLength(OptimizeCalls, System.Length(OptimizeCalls) + 1);
  OptimizeCalls[System.Length(OptimizeCalls) - 1] := AText;
end;

procedure TFakeRuntimePort.Quit;
begin
  Inc(QuitCalls);
end;

end.
