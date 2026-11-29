{ 刀 8（S45j）—— 视口坐标与跟随态：首行定位、命中反查、滚轮锚点。

  归属：从 `session.view` 切出的**坐标原语**单元。切分时先算跨单元调用
    边，发现 `frame ↔ hover` 两处**环**；解法就是把双方都依赖的「视口首行 /
    命中反查 / 跟随态」下沉到这里——它是两者的共同底。

  持有什么：两个导航刻度记录（`TNavTickCellRec` 刻度格、`TNavTickCellJump`
    跳转位）。它们是坐标的产物，跟着坐标走。
  不持有什么：渲染、折叠投影、hover 高亮、任何会话状态。

  纯度：跟随态判定（`smFollow` / `smFixed`）与行号钳制是本单元的自有决策。
}

unit code888.tui.session.view.coord;

interface

uses
  code888.tui.app.view,
  code888.tui.port,
  code888.tui.render,
  code888.tui.scrollback.model,
  code888.tui.scrollback.types,
  code888.tui.session.state;

type

  TNavTickCellRec = record
    State: TReqSpanState;
    Hot: Boolean;
    DX: Integer;
    DY: Integer;
  end;

  TNavTickCellJump = record
    FirstPos: Integer;
  end;

{ t17b：view-mode 窄口（session 不直命名 smFollow/smFixed 枚举值）。 }
function SessionViewIsFollow(const AView: TTuiViewState): Boolean;

procedure SessionViewSetFollow(var AView: TTuiViewState);

procedure SessionViewSetFixed(var AView: TTuiViewState);

procedure SessionViewWheelAnchor(var AView: TTuiViewState;
  ATotal: Int64; AH: Integer;
  { 审查批次1 medium（2026-11-28）：**跟随锚点必须与 Row0 同口径**。
    旧实现用裸 `ATotal - AH`，而 `SessionViewRow0` 的真实跟随位置是
    `SessionFollowRowMax(ATotalRows, AChromeRows, ASlack, AHeight)` ⇒
    20 个展开根时 ChromeRows=40，第一次滚轮可**跳约 40 行**，用户丢失位置；
    Slack 非 0 时方向还可能反。默认值保持既有调用方零改动。 }
  AChromeRows: Int64 = 0; ASlack: Int64 = 0);

{ 视口首行（跟随/钉底按视图行锚定；与 ViewRow0 旧内联一致）。 }
function SessionViewRow0(ATotalRows, AChromeRows, ASlack: Int64;
  AHeight: Integer; const AView: TTuiViewState): Int64;

function SessionViewLocatePos(ARow0: Int64; AViewH: Integer;
  const AModel: TScrollbackModel; ARenderer: TScrollbackRenderer;
  AX, AY: Integer; out ABlock, ALocal, ACol: Integer;
  ALeftX: Integer = 0): Boolean;

implementation

function SessionViewIsFollow(const AView: TTuiViewState): Boolean;
begin
  Result := AView.Mode = smFollow;
end;

procedure SessionViewSetFollow(var AView: TTuiViewState);
begin
  AView.Mode := smFollow;
end;

procedure SessionViewSetFixed(var AView: TTuiViewState);
begin
  AView.Mode := smFixed;
end;

procedure SessionViewWheelAnchor(var AView: TTuiViewState;
  ATotal: Int64; AH: Integer; AChromeRows: Int64; ASlack: Int64);
begin
  { 与 SessionViewRow0 同一口径：跟随态锚到 SessionFollowRowMax，
    而不是裸 ATotal - AH（后者漏掉折叠 chrome 行与 follow slack）。 }
  if SessionViewIsFollow(AView) then
    AView.Offset := SessionFollowRowMax(ATotal, AChromeRows, ASlack, AH);
end;

function SessionViewRow0(ATotalRows, AChromeRows, ASlack: Int64;
  AHeight: Integer; const AView: TTuiViewState): Int64;
var
  LMax: Int64;
begin
  LMax := SessionFollowRowMax(ATotalRows, AChromeRows, ASlack, AHeight);
  if SessionViewIsFollow(AView) then
    Result := LMax
  else
  begin
    Result := AView.Offset;
    if Result > LMax then
      Result := LMax;
  end;
end;

function SessionViewLocatePos(ARow0: Int64; AViewH: Integer;
  const AModel: TScrollbackModel; ARenderer: TScrollbackRenderer;
  AX, AY: Integer; out ABlock, ALocal, ACol: Integer;
  ALeftX: Integer = 0): Boolean;
var
  LRow: Integer;
  LI: Integer;
  LAdj, LChrome: Integer;
begin
  Result := False;
  if (AY < 0) or (AY >= AViewH) then
    Exit;
  { SESSION-TREE：AX 是 buffer 列，主列左缘之外（左树带）不命中消息 }
  AX := AX - ALeftX;
  if AX < 0 then
    Exit;
  if ARenderer.MapViewRow(AY, AModel.Generation, ARow0, LAdj, LChrome) then
    if LChrome >= 0 then
    begin
      ABlock := LChrome;
      ALocal := -1;
      ACol := AX;
      Exit(True);
    end
    else
      AY := LAdj;
  if not AModel.ViewRowToLogicalPos(ARow0, AY, AX, LRow, ACol) then
    Exit;
  if LRow < 0 then
    Exit;
  ABlock := AModel.BlockIndexForLogicalRow(LRow);
  if ABlock < 0 then
    Exit;
  ALocal := LRow;
  for LI := 0 to ABlock - 1 do
    Dec(ALocal, System.Length(AModel.BlockAt(LI).Lines));
  Result := True;
end;

end.
