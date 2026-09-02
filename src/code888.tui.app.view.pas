unit code888.tui.app.view;

{**
 * M13 S7 — TUI 视图/滚动流域：滚动模式 + 输入流状态机 + 视口状态。
 *
 * 从 code888.tui.app 拆分：滚动输入流为纯状态机（进流 + 分帧推进），
 * 与 dispatch 解耦可单独门测。零拷贝：TTuiScrollStream 为值类型记录，
 * 仅持有标量与偏移；推进过程不分配堆内存。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version;

type
  TTuiScrollMode = (smFollow, smFixed);

  TTuiScrollStream = record
    Active: Boolean;
    Direction: Integer;
    Target: Int64;
    StartSec: Double;
    LastInputSec: Double;
    LastFlushSec: Double;
    FlushCap: Int64;
  end;

  TTuiViewState = record
    Mode: TTuiScrollMode;
    Offset: Int64;
    Height: Integer;
    Width: Integer;
    ScrollStream: TTuiScrollStream;
  end;

const
  kScrollFrameSec = CODE888_TUI_SCROLL_FRAME_SEC;
  kScrollGapSec = CODE888_TUI_SCROLL_GAP_SEC;

procedure ViewScrollStreamPush(var AView: TTuiViewState; ADelta: Int64; ANowSec: Double);
function ViewAdvanceScroll(var AView: TTuiViewState; ANowSec: Double): Boolean;

implementation

procedure ViewScrollStreamPush(var AView: TTuiViewState; ADelta: Int64; ANowSec: Double);
var
  LDir, LCap: Int64;
begin
  with AView do
  begin
    Mode := smFixed;
    if ADelta = 0 then
      Exit;
    if ADelta < 0 then
      LDir := -1
    else
      LDir := 1;
    LCap := Height div 2;
    if LCap < 1 then
      LCap := 1;
    if (not ScrollStream.Active) or (ScrollStream.Direction <> LDir) or
       (ANowSec - ScrollStream.LastInputSec > kScrollGapSec) then
    begin
      ScrollStream.Active := True;
      ScrollStream.Direction := LDir;
      ScrollStream.Target := Offset + ADelta;
      if ScrollStream.Target < 0 then
        ScrollStream.Target := 0;
      ScrollStream.StartSec := ANowSec;
      ScrollStream.LastInputSec := ANowSec;
      ScrollStream.LastFlushSec := ANowSec;
      ScrollStream.FlushCap := LCap;
    end
    else
    begin
      ScrollStream.Target := ScrollStream.Target + ADelta;
      if ScrollStream.Target < 0 then
        ScrollStream.Target := 0;
      ScrollStream.LastInputSec := ANowSec;
    end;
  end;
end;

function ViewAdvanceScroll(var AView: TTuiViewState; ANowSec: Double): Boolean;
var
  LDist, LStep, LNeedFrames: Int64;
  LElapsed, LFrames: Double;
begin
  Result := False;
  with AView do
  begin
    if not ScrollStream.Active then
      Exit;
    LDist := ScrollStream.Target - Offset;
    if LDist = 0 then
    begin
      ScrollStream.Active := False;
      Exit;
    end;
    if ANowSec < ScrollStream.LastFlushSec then
      Exit;
    LElapsed := ANowSec - ScrollStream.LastFlushSec;
    LFrames := LElapsed / kScrollFrameSec;
    LNeedFrames := (Abs(LDist) + ScrollStream.FlushCap - 1) div ScrollStream.FlushCap;
    if LFrames >= LNeedFrames then
    begin
      Offset := ScrollStream.Target;
      ScrollStream.Active := False;
      Result := True;
      Exit;
    end;
    if LFrames >= 1 then
    begin
      LStep := Round(ScrollStream.FlushCap * LFrames);
      if LDist < 0 then
        LStep := -LStep;
      if Abs(LStep) >= Abs(LDist) then
      begin
        Offset := ScrollStream.Target;
        ScrollStream.Active := False;
      end
      else
      begin
        Offset := Offset + LStep;
        ScrollStream.LastFlushSec := ScrollStream.LastFlushSec + LFrames * kScrollFrameSec;
      end;
      Result := True;
    end;
  end;
end;

end.
