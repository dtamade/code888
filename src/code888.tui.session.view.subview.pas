{ 刀 8（S45j）—— S20 子视图正文：todo / plan / subagents 三块。

  持有什么：**什么都不持**。清单 / 计划 / 子代理数据来自 reducer 只读投影，
    todo 选中下标由形参传入。
  不持什么：侧栏面板（`panel`）、状态行（`status`）、工作台容器（`panel`）。

  纯度：每块的空态文案与行渲染是本单元唯一实现。
}
unit code888.tui.session.view.subview;

interface

uses
  code888.tui.app,
  code888.tui.app.status,
  code888.tui.layout,
  code888.tui.session.view.geom,
  code888.tui.theme,
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.style;

{ todo 行语义窄口（状态样式/标记/优先级；门面类型直见，纯映射零拷贝）。 }
function SessionViewTodoStyle(const AStatus: string;
  const ATheme: TTuiTheme): TStyle;

function SessionViewTodoMark(const AStatus: string): string;

function SessionViewTodoPriorityMark(const APriority: string): string;

{ B4 待办未完计数纯函数（pending/in_progress 计数；const 零拷贝）。 }
function SessionViewTodoOpenCount(const ATodo: TTodoItemArray): Integer;

function SessionViewSubagentElapsedSec(AIsRunning: Boolean; ANowSec,
  AStartedAt, ADoneAt: Double): Int64;

{ 子代理名称列宽纯函数（宽 − 耗时长 − 2，下限 1；与旧内联逐字节一致）。 }
function SessionViewSubagentNameWidth(AWidth, ADurLen: Integer): Integer;

{ todo 空态/全成/溢出文本纯函数（与旧内联逐字节一致；截断仍由调用方单点执行）。 }
function SessionViewTodoEmptyText: string;

function SessionViewTodoDoneText(ATotal: Integer): string;

function SessionViewTodoMoreText(AMore: Integer): string;

function SessionViewTodoRowText(const AStatus, APriority, AContent: string): string;

function SessionViewTodoMoreAt(ARow, ABottom, ARemain: Integer): Boolean;

{ plan 空态纯函数（与旧内联逐字节一致）。 }
function SessionViewPlanEmptyText: string;

{ 子代理视图空态/行文本纯函数（行按显示列宽-2 截断，D2 起 CJK 安全；
  ASCII 下与旧字节截断逐字节一致）。 }
function SessionViewSubagentEmptyText: string;

function SessionViewSubagentRowText(const AName: string; AWidth: Integer): string;

function SessionViewSubagentMark(AStatus: TSubagentStatus): string;

procedure SessionViewSubagentRowRender(ABuf: TBuffer; AX, ARow, AWidth: Integer;
  const ASub: TSubagentInfo; const ATheme: TTuiTheme; ANowSec: Double);

procedure SessionViewTodoRowsRender(ABuf: TBuffer; AX, ATop, ABottom, AWidth,
  ASel: Integer; const ATodo: TTodoItemArray; const ATheme: TTuiTheme);

procedure SessionViewPlanRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  const APlan: string; const ATheme: TTuiTheme);

procedure SessionViewSubagentsViewRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; const ASubs: array of TSubagentInfo;
  const ATheme: TTuiTheme);

implementation

function SessionViewTodoStyle(const AStatus: string;
  const ATheme: TTuiTheme): TStyle;
begin
  case AStatus of
    'in_progress': Result := ThemeStyleFocus(ATheme);
    'completed', 'cancelled': Result := ThemeStyleDim(ATheme);
    else Result := ThemeStyleSoft(ATheme);
  end;
end;

function SessionViewTodoMark(const AStatus: string): string;
begin
  case AStatus of
    'in_progress': Result := '▶';
    'completed': Result := '✓';
    'cancelled': Result := '✗';
    else Result := '□';
  end;
end;

function SessionViewTodoPriorityMark(const APriority: string): string;
begin
  case APriority of
    'high': Result := '[高]';
    'low': Result := '[低]';
    else Result := '[中]';
  end;
end;

function SessionViewTodoOpenCount(const ATodo: TTodoItemArray): Integer;
var
  LI: Integer;
begin
  Result := 0;
  for LI := 0 to System.Length(ATodo) - 1 do
    if (ATodo[LI].Status = 'pending') or
       (ATodo[LI].Status = 'in_progress') then
      Inc(Result);
end;

function SessionViewSubagentElapsedSec(AIsRunning: Boolean; ANowSec,
  AStartedAt, ADoneAt: Double): Int64;
begin
  if AIsRunning then
    Result := Trunc(ANowSec - AStartedAt)
  else
    Result := Trunc(ADoneAt - AStartedAt);
  if Result < 0 then
    Result := 0;
end;

function SessionViewSubagentNameWidth(AWidth, ADurLen: Integer): Integer;
begin
  Result := AWidth - ADurLen - 2;
  if Result < 1 then
    Result := 1;
end;

function SessionViewTodoEmptyText: string;
begin
  Result := '暂无待办';
end;

function SessionViewTodoDoneText(ATotal: Integer): string;
begin
  Result := '✓ 全部完成（共' + IntToStr(ATotal) + '项）';
end;

function SessionViewTodoMoreText(AMore: Integer): string;
begin
  Result := '… +' + IntToStr(AMore) + ' more';
end;

function SessionViewTodoRowText(const AStatus, APriority, AContent: string): string;
begin
  Result := SessionViewTodoMark(AStatus) +
    SessionViewTodoPriorityMark(APriority) + ' ' + AContent;
end;

function SessionViewTodoMoreAt(ARow, ABottom, ARemain: Integer): Boolean;
begin
  Result := (ARemain > 1) and (ARow = ABottom - 1);
end;

function SessionViewPlanEmptyText: string;
begin
  Result := '暂无计划（agent 调 plan 工具提交）';
end;

function SessionViewSubagentEmptyText: string;
begin
  Result := '无运行子代理';
end;

function SessionViewSubagentRowText(const AName: string; AWidth: Integer): string;
begin
  { D2：显示列截断（旧 System.Copy 字节截断，CJK 下列数错位；
    ASCII 下与旧逐字节一致，见 test_session 子代理 CJK 用例）。 }
  Result := ClipToWidth(AName, AWidth - 2);
end;

function SessionViewSubagentMark(AStatus: TSubagentStatus): string;
begin
  case AStatus of
    ssRunning: Result := '●';
    ssFailed: Result := '✗';
  else
    Result := '○';
  end;
end;

procedure SessionViewSubagentRowRender(ABuf: TBuffer; AX, ARow, AWidth: Integer;
  const ASub: TSubagentInfo; const ATheme: TTuiTheme; ANowSec: Double);
var
  LText, LDur: string;
  LStyle: TStyle;
  LElapsed: Int64;
  LMaxName: Integer;
begin
  LText := SessionViewSubagentMark(ASub.Status);
  case ASub.Status of
    ssRunning:
      LStyle := ThemeStyleFocus(ATheme);
    ssFailed:
      LStyle := StyleFg(ATheme.Err);
    else
      LStyle := ThemeStyleDim(ATheme);
  end;
  ABuf.SetString(AX, ARow, LText, LStyle);
  LElapsed := SessionViewSubagentElapsedSec(ASub.Status = ssRunning,
    ANowSec, ASub.StartedAt, ASub.DoneAt);
  LDur := TuiFormatDuration(LElapsed);
  LMaxName := SessionViewSubagentNameWidth(AWidth, System.Length(LDur));
  LText := ClipToWidth(ASub.Name, LMaxName);
  ABuf.SetString(AX + 2, ARow, LText, ThemeStyleText(ATheme));
  ABuf.SetString(AX + AWidth - System.Length(LDur), ARow, LDur,
    ThemeStyleDim(ATheme));
end;

procedure SessionViewTodoRowsRender(ABuf: TBuffer; AX, ATop, ABottom, AWidth,
  ASel: Integer; const ATodo: TTodoItemArray; const ATheme: TTuiTheme);
var
  LI, LRow, LOpen, LMore, LVisible, LFirst: Integer;
  LText: string;
  LStyle: TStyle;
begin
  LRow := ATop;
  if System.Length(ATodo) = 0 then
  begin
    ABuf.SetString(AX, LRow,
      ClipToWidth(SessionViewTodoEmptyText, AWidth),
      ThemeStyleDim(ATheme));
    Exit;
  end;
  LOpen := SessionViewTodoOpenCount(ATodo);
  if LOpen = 0 then
  begin
    ABuf.SetString(AX, LRow,
      ClipToWidth(SessionViewTodoDoneText(System.Length(ATodo)), AWidth),
      ThemeStyleDim(ATheme));
    Exit;
  end;
  { 审查批次1 medium（2026-11-28）：**必须跟随选中项滚动**。
    旧实现固定从 LI := 0 开始按 ABottom 截断，ASel 只决定「是否画 ❯」⇒
    子视图最多约 4 行（CODE888_LAYOUT_SUBVIEW_MAX_H），而键路
    SessionTodoSelMove 可在全表（上限 12）上移动 ⇒ 选到第 5 项以后 ❯
    **永远画不出来**（被 '… +N more' 或 ABottom 截掉），用户看不到当前
    选中项，todo 键盘导航在长清单上失效。
    修法：按 ASel 计算可见首行（与 modal 列表同形），从该行开始渲染。 }
  LVisible := ABottom - ATop;
  if LVisible < 1 then
    LVisible := 1;
  LFirst := 0;
  if ASel >= LVisible then
    LFirst := ASel - LVisible + 1;
  if LFirst > System.Length(ATodo) - 1 then
    LFirst := System.Length(ATodo) - 1;
  if LFirst < 0 then
    LFirst := 0;
  for LI := LFirst to System.Length(ATodo) - 1 do
  begin
    if LRow >= ABottom then
      Break;
    LMore := System.Length(ATodo) - LI;
    if SessionViewTodoMoreAt(LRow, ABottom, LMore) then
    begin
      ABuf.SetString(AX + 1, LRow,
        ClipToWidth(SessionViewTodoMoreText(LMore), AWidth),
        ThemeStyleDim(ATheme));
      Break;
    end;
    LStyle := SessionViewTodoStyle(ATodo[LI].Status, ATheme);
    LText := ClipToWidth(SessionViewTodoRowText(ATodo[LI].Status,
      ATodo[LI].Priority, ATodo[LI].Content), AWidth);
    ABuf.SetString(AX + 1, LRow, LText, LStyle);
    if LI = ASel then
      ABuf.SetString(AX, LRow, '❯', ThemeStyleFocus(ATheme));
    Inc(LRow);
  end;
end;

procedure SessionViewPlanRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  const APlan: string; const ATheme: TTuiTheme);
var
  LRow, LI, LStart, LEnd, LInnerX, LInnerW: Integer;
  LText: string;
begin
  { R-B27：内容内缩 1 列，左右边框列保留。 }
  LInnerX := ALayout.Subview.X + 1;
  LInnerW := ALayout.Subview.Width - 2;
  LRow := ALayout.Subview.Top;
  if APlan = '' then
  begin
    LText := ClipToWidth(SessionViewPlanEmptyText, LInnerW);
    ABuf.SetString(LInnerX, LRow, LText, ThemeStyleDim(ATheme));
    Exit;
  end;
  LStart := 1;
  LI := 0;
  while (LStart <= System.Length(APlan)) and
        (LRow < ALayout.Subview.Bottom) do
  begin
    LEnd := LStart;
    while (LEnd <= System.Length(APlan)) and
          (APlan[LEnd] <> #10) and (APlan[LEnd] <> #13) do
      Inc(LEnd);
    LText := System.Copy(APlan, LStart, LEnd - LStart);
    LText := ClipToWidth(LText, LInnerW);
    ABuf.SetString(LInnerX, LRow, LText, ThemeStyleText(ATheme));
    Inc(LRow);
    Inc(LI);
    while (LEnd <= System.Length(APlan)) and
          ((APlan[LEnd] = #10) or (APlan[LEnd] = #13)) do
      Inc(LEnd);
    LStart := LEnd;
  end;
end;

procedure SessionViewSubagentsViewRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; const ASubs: array of TSubagentInfo;
  const ATheme: TTuiTheme);
var
  LI: Integer;
  LRow: Integer;
  LText: string;
begin
  LRow := ALayout.Subview.Top;
  { R-B27：内容内缩 1 列，左右边框列保留。 }
  if System.Length(ASubs) = 0 then
  begin
    LText := ClipToWidth(SessionViewSubagentEmptyText,
      ALayout.Subview.Width - 2);
    ABuf.SetString(ALayout.Subview.X + 1, LRow, LText,
      ThemeStyleDim(ATheme));
    Exit;
  end;
  for LI := 0 to System.Length(ASubs) - 1 do
  begin
    if LRow >= ALayout.Subview.Bottom then
      Break;
    LText := SessionViewSubagentRowText(ASubs[LI].Name,
      ALayout.Subview.Width - 2);
    ABuf.SetString(ALayout.Subview.X + 1, LRow, LText,
      ThemeStyleText(ATheme));
    Inc(LRow);
  end;
end;

end.
