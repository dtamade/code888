{ S45g —— 状态条与 `/status` 控制器（组合面）：快照态落账 + 配置注入 +
  外进程 command 段 runner 的接线与泵。
  归属：从 `code888.tui.session` 搬出的状态条**状态与命令**面——状态快照
  落账（K103，保留异步 CommandSeg）、状态行设置注入（K102/K108）、
  状态行只读出口、command runner 接线/视口更新/输出落账/泵/请求刷新。

  持有什么：一件**runner 实例**（FStatusRunner = 外进程 command 段轮询器；
    惰性创建——未配置 command 时不占资源）。
  不持有什么：状态条与状态本体（都在 reducer：`FState.Status` /
    `FState.StatusLine`，只读借用裸指针）。状态条**渲染与预览文本**不在
    本单元——它们属帧段绘制面，随视图装配刀走。

  纯度：padding 钳制 / 活性判定 / 预览文本拼装的决策单源在
    `code888.tui.app.status`（ClampStatusPadding / HasStatusItem）与
    `code888.tui.session.state`（SessionStatusPreviewText）——本单元只执行。
}
unit code888.tui.session.statusbar;

interface

uses
  nextpas.core.base,
  code888.tui.app,
  code888.tui.app.status,
  code888.tui.port,
  code888.tui.session.state,
  code888.tui.session.view;

type
  PTuiState = ^TTuiState;
  TSessionStatusRunner = code888.tui.session.view.TSessionStatusRunner;
  { runner 实例的**字段地址**（不是实例）——实例仍由会话侧持有，因为 public
    面 `StatusRunner` 属性直读那个字段；本单元只惰性创建/配置/泵它。 }
  PTSessionStatusRunner = ^TSessionStatusRunner;

  TStatusBarCtl = class
  public
    constructor Create(AState: PTuiState; ARunner: PTSessionStatusRunner);
    destructor Destroy; override;

    { 状态快照落账（loop 快照分支；K103 保留既有异步 CommandSeg） }
    procedure UpdateStatus(const AInfo: TTuiStatusInfo);
    { 状态行设置注入（launch 于 config 读键后调用；渲染消费） }
    procedure ApplyStatusLine(const AMode: TStatusLineMode;
      const AItems: TStatusLineItemArray; APadding: Integer);
    function StatusLineMode: TStatusLineMode;
    function StatusLineItems: TStatusLineItemArray;

    { 外进程 command 段 runner 接线（launch 注入 Configure，loop 泵，
      ConsumeDisplay 变更才 Apply；空跳过渲染单点已在 TuiStatusLineItems
      case 分支；slmOff / 无 slCommand 隐藏≠继续烧进程由活性门保证） }
    procedure ConfigureStatusCommand(const ACmd, ARoot: string;
      AIntervalSec: Integer);
    procedure UpdateViewport(ACols, ARows: Integer);
    procedure ApplyStatusCommandOutput(const AText: string);
    function PumpStatusCommand(ANowSec: Double): Boolean;
    procedure RequestStatusRefresh;
  private
    FState: PTuiState;
    PRunner: PTSessionStatusRunner;
  end;

implementation

constructor TStatusBarCtl.Create(AState: PTuiState;
  ARunner: PTSessionStatusRunner);
begin
  inherited Create;
  FState := AState;
  PRunner := ARunner;
end;

destructor TStatusBarCtl.Destroy;
begin
  inherited Destroy;
end;

procedure TStatusBarCtl.UpdateStatus(const AInfo: TTuiStatusInfo);
var
  LKeep: string;
begin
  { K103：CommandSeg 为 runner 异步面（非快照驱动），UpdateStatus 来自
    loop 快照分支的 St 重建（不含 CommandSeg）→ 保留既有异步段，避免
    每快照 tick 清空已得外进程文本。 }
  LKeep := FState^.Status.CommandSeg;
  FState^.Status := AInfo;
  FState^.Status.CommandSeg := LKeep;
end;

{ 刀 40：状态行设置注入（launch 于 config 读键后调用；渲染消费）。
  K102：落 AState（reducer /status 直改同源）
  K108：+ padding 0..16 钳制（锚 grok MAX_PADDING_PER_SIDE） }
procedure TStatusBarCtl.ApplyStatusLine(const AMode: TStatusLineMode;
  const AItems: TStatusLineItemArray; APadding: Integer);
begin
  FState^.StatusLine.Mode := AMode;
  FState^.StatusLine.Items := AItems;
  FState^.StatusLine.Padding := ClampStatusPadding(APadding);
end;

function TStatusBarCtl.StatusLineMode: TStatusLineMode;
begin
  Result := FState^.StatusLine.Mode;
end;

function TStatusBarCtl.StatusLineItems: TStatusLineItemArray;
begin
  Result := FState^.StatusLine.Items;
end;

procedure TStatusBarCtl.ConfigureStatusCommand(const ACmd, ARoot: string;
  AIntervalSec: Integer);
begin
  if PRunner^ = nil then
    PRunner^ := TSessionStatusRunner.Create;
  PRunner^.Configure(ACmd, ARoot, AIntervalSec);
end;

procedure TStatusBarCtl.UpdateViewport(ACols, ARows: Integer);
begin
  if PRunner^ <> nil then
    PRunner^.UpdateViewport(ACols, ARows);
end;

procedure TStatusBarCtl.ApplyStatusCommandOutput(const AText: string);
begin
  FState^.Status.CommandSeg := AText;
end;

function TStatusBarCtl.PumpStatusCommand(ANowSec: Double): Boolean;
var
  LActive: Boolean;
  LDisp: string;
begin
  Result := False;
  if PRunner^ = nil then
    Exit;
  LActive := (FState^.StatusLine.Mode = slmBuiltin) and
    HasStatusItem(FState^.StatusLine.Items, slCommand);
  PRunner^.Pump(ANowSec, LActive);
  if PRunner^.ConsumeDisplay(LDisp) then
  begin
    ApplyStatusCommandOutput(LDisp);
    Result := True;
  end;
end;

procedure TStatusBarCtl.RequestStatusRefresh;
begin
  if PRunner^ <> nil then
    PRunner^.RequestRefresh;
end;

end.
