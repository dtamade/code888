{ FM-A/FM-I — 右栏文件窗控制器（组合面，CONTRACT §31 文件面）。

  归属：右栏文件窗整块——页签/展开/过滤/光标/指纹/世代六件自持态 +
  键鼠视口渲染。选中与过滤串仍在 reducer 外的会话私有交互态
  （不入 TTuiState），本单元只执行。

  持有什么：上列（FTab/FCollapsed/FFilter/FShowHidden/FSel/FTop/FGen/
  FEntries/FSource/FRect/FHit/FBase）。数据由 SetEntries 注入（会话根相对
  路径串 + IsDir 平行数组，bridge ListDir 回调），列举基由 SetBase 同源注入
  （E2-T1 激活行时组窄口路径用），改过滤串只从源重算。
  不持有什么：reducer 状态（页签在会话私有态，不进 TTuiState）；
  补全/抽屉/模态/确认四类浮层开合（调用方按 TFilePaneOverlayState 传入）；
  编辑器/主题之外的渲染器（主题借用）。

  纯度：零 I/O——数据由会话注入，决策单源在 `code888.tui.filepane`
  （FilePaneKeyOp/SideTab*/排序/分组/隐藏/栅栏/预览/拍平/指纹/区间/
  占位纯函数）与 core `widget.file_tree`（行渲染），本单元只执行。
}
unit code888.tui.session.filepane;

interface

uses
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.file_tree,
  code888.tui.app,
  code888.tui.theme,
  code888.tui.layout,
  code888.tui.port,
  code888.tui.filepane,
  code888.tui.session.picker;

type
  TSessionLayout = code888.tui.layout.TTuiLayout;
  TSessionTheme = code888.tui.theme.TTuiTheme;

  { 四类浮层开合（文件窗命中判据——任一在场时窗不夺键，事件照常走主列）。 }
  TFilePaneOverlayState = record
    CompletionOpen: Boolean;
    RecentOpen: Boolean;
    ModalOpen: Boolean;
    ConfirmOpen: Boolean;
  end;

  { 变更聚合别名（类型跟着消费者走；真类型在 filepane，透明无 second source）。 }
  TFilePaneChangeSummary = TChangeGroupSummary;
  { 页签枚举别名（类型跟着消费者走；真类型在 filepane）。 }
  TFilePaneTab = TSideTab;

  TFilePaneCtl = class
  public
    constructor Create(const ATheme: TSessionTheme);
    { P2-165 热切换：页签/树/预览渲染配色换装。 }
    procedure SetTheme(const ATheme: TSessionTheme);
    destructor Destroy; override;

    { ── 数据面（loop/桥注入；首帧默认 tabFiles）── }
    procedure SetEntries(const ANames: array of string;
      const AIsDir: array of Boolean; AGeneration: Int64);
    { E2-T1：列举基（与 SetEntries 同源注入——同一 efNeedDirList 回包的
      ABase）。激活文件行时经 `PathJoin2(FBase, 条目名)` 组出交窄口的
      相对路径，桥侧按同一基解析，故两侧永不出现「基不同」的错位。 }
    procedure SetBase(const ABase: string);
    procedure SetTab(ATab: TSideTab);
    function Tab: TSideTab;
    function TabOrd: Integer;
    function IsContextTab: Boolean;
    procedure NextTab;
    procedure PrevTab;
    function EntryCount: Integer;
    function Sel: Integer;
    function Generation: Int64;
    procedure SetShowHidden(AValue: Boolean);
    function ShowHidden: Boolean;

    { ── 判据面（键路与渲染同判据）── }
    function Visible(const ALayout: TSessionLayout): Boolean;
    function VisRows(const ALayout: TSessionLayout): Integer;
    { 首帧渲染后落账的右栏 rect（事件路复用：键路可见门 + 鼠标带；
      未渲染过=空矩形，事件一律穿透，零回归）。 }
    function SideRect: TRect;
    function SideVisible: Boolean;
    { 鼠标带命中（最近一帧落账 rect；任一浮层在场回 False，
      与 TTreeCtl.MouseAt 同形）。 }
    function MouseAt(const AOverlays: TFilePaneOverlayState;
      AX, AY: Integer): Boolean;
    procedure Refilter;
    function MoveSel(ADelta: Integer): Boolean;
    function GoHome: Boolean;
    function GoEnd: Boolean;
    function ToggleSel: Boolean;
    procedure SetFilter(const AFilter: string);
    function FilterText: string;
    function IsFiltering: Boolean;
    { FM-F：装配构建计数（测试用；指纹命中复用不计数）。 }
    function StateBuildCount: Integer;
    { 焦点（FM-I 焦点模型：单击栏内/Alt+PgUpDn 聚焦；Esc/栏外单击失焦；
      失焦时导航键一律穿透，左树零回归）。 }
    procedure Focus;
    procedure Blur;
    function IsFocused: Boolean;
    { 整页失败旗（FM-J；桥 ListDir 失败经 loop→session 置位：
      置位清条目（基非法，旧行不留），成功注入（SetEntries）清旗；
      Files 页零条目 + 置位 → 整页失败占位）。 }
    procedure SetListError(AFailed: Boolean);
    function HasListError: Boolean;

    { ── 键路：切页键（失焦亦可，附带聚焦）/Esc（过滤模式→退模式→失焦）/
      导航/折叠/预览/过滤域；返回值 = effect 条数（0 也要认）；
      AHandled=False = 域外，调用方照常落后续键路（Ctrl+F 穿透左树）。 }
    function KeyOp(const AOverlays: TFilePaneOverlayState;
      const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;

    { ── 鼠标：栏内整体消费（单击行选中/点头切页/滚轮±3 行/移动吞键；
      栏外 False 交调用方；只读零 effect，返回重渲需要）。 }
    function ApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
      AX, AY: Integer): Boolean;

    { ── 渲染面：页签头 + 四页分发（含退场清理）── }
    procedure Render(ABuf: TBuffer; const ALayout: TSessionLayout;
      const ATodos: TTodoItemArray; const ASummary: TChangeGroupSummary;
      AChangesFailed: Boolean;
      ABudgetPct: Integer; const AModel, ASessionId: string;
      const ATools: array of string; const ASubs: array of TSubagentInfo;
      const ABpRows: array of TBreakpointPanelRow; ABpCapped: Boolean;
      ANowSec: Double);
  private
    FTheme: TSessionTheme;
    FTab: TSideTab;
    FCollapsed: array of string;
    FFilter: string;
    FFiltering: Boolean;
    FFocused: Boolean;
    FHasError: Boolean;
    FShowHidden: Boolean;
    { FM-F：装配缓存（指纹命中即复用，零重排；重建计数供门测）。 }
    FBuiltValid: Boolean;
    FBuiltPrint: QWord;
    FBuilt: TFileTreeState;
    FBuildCount: Integer;
    FSel: Integer;
    FTop: Integer;
    FGen: Int64;
    FEntries: array of string;
    FEntryDir: array of Boolean;
    FSource: array of string;
    FSourceDir: array of Boolean;
    { E2-T1：列举基（会话注入；激活行组相对路径用，见 SetBase）。 }
    FBase: string;
    FRect: TRect;
    function ClampSel(AMax: Integer): Integer;
    { FM-F：装配指纹（FGen + 条目数 + 选中 + 窗首 + 视口高 +
      折叠集 + 过滤串字节；命中即复用缓存零重排）。 }
    function StatePrint(AVisRows: Integer): QWord;
  end;

implementation

uses
  nextpas.core.checksum.fnv64,
  nextpas.core.text.utf8,
  { E2-T1：激活行组路径用 `PathJoin2`（纯串拼接，非 I/O；桥侧同一基解析） }
  nextpas.core.fs,
  code888.tui.session.view.panel;

constructor TFilePaneCtl.Create(const ATheme: TSessionTheme);
begin
  inherited Create;
  FTheme := ATheme;
  FTab := SideTabDefault;
  FCollapsed := nil;
  FFilter := '';
  FFiltering := False;
  FFocused := False;
  FHasError := False;
  FBuiltValid := False;
  FBuiltPrint := 0;
  FBuilt := TFileTreeState.Empty;
  FBuildCount := 0;
  FSel := 0;
  FTop := 0;
  FGen := 0;
  FEntries := nil;
  FEntryDir := nil;
  FSource := nil;
  FSourceDir := nil;
  FBase := '';
  FRect := Default(TRect);
end;

procedure TFilePaneCtl.SetTheme(const ATheme: TSessionTheme);
begin
  FTheme := ATheme;
end;

destructor TFilePaneCtl.Destroy;
begin
  inherited Destroy;
end;

procedure TFilePaneCtl.SetEntries(const ANames: array of string;
  const AIsDir: array of Boolean; AGeneration: Int64);
var
  LI, N: Integer;
begin
  { FM-D 世代栅栏：旧包丢弃（判据单源见 filepane） }
  if FileGlobGenerationFence(AGeneration, FGen) then
    Exit;
  FGen := AGeneration;
  N := System.Length(ANames);
  if System.Length(AIsDir) < N then
    N := System.Length(AIsDir);
  System.SetLength(FSource, N);
  System.SetLength(FSourceDir, N);
  for LI := 0 to N - 1 do
  begin
    FSource[LI] := ANames[LI];
    FSourceDir[LI] := AIsDir[LI];
  end;
  FHasError := False;
  Refilter;
end;

procedure TFilePaneCtl.SetBase(const ABase: string);
begin
  FBase := ABase;
end;

procedure TFilePaneCtl.SetTab(ATab: TSideTab);
begin
  FTab := ATab;
end;

function TFilePaneCtl.Tab: TSideTab;
begin
  Result := FTab;
end;

function TFilePaneCtl.TabOrd: Integer;
begin
  Result := Ord(FTab);
end;

function TFilePaneCtl.IsContextTab: Boolean;
begin
  Result := FTab = tabContext;
end;

procedure TFilePaneCtl.NextTab;
begin
  case FTab of
    tabFiles: FTab := tabChanges;
    tabChanges: FTab := tabTodos;
    tabTodos: FTab := tabContext;
  else
    FTab := tabFiles;
  end;
end;

procedure TFilePaneCtl.PrevTab;
begin
  case FTab of
    tabFiles: FTab := tabContext;
    tabContext: FTab := tabTodos;
    tabTodos: FTab := tabChanges;
  else
    FTab := tabFiles;
  end;
end;

function TFilePaneCtl.EntryCount: Integer;
begin
  Result := System.Length(FEntries);
end;

function TFilePaneCtl.Sel: Integer;
begin
  Result := FSel;
end;

function TFilePaneCtl.Generation: Int64;
begin
  Result := FGen;
end;

procedure TFilePaneCtl.SetShowHidden(AValue: Boolean);
begin
  if FShowHidden = AValue then
    Exit;
  FShowHidden := AValue;
  Refilter;
end;

function TFilePaneCtl.ShowHidden: Boolean;
begin
  Result := FShowHidden;
end;

function TFilePaneCtl.Visible(const ALayout: TSessionLayout): Boolean;
begin
  Result := ALayout.Side.Width > 0;
end;

function TFilePaneCtl.VisRows(const ALayout: TSessionLayout): Integer;
begin
  Result := ALayout.Side.Height - 2;
  if Result < 0 then
    Result := 0;
end;

function TFilePaneCtl.ClampSel(AMax: Integer): Integer;
begin
  if FSel < 0 then
    FSel := 0;
  if (AMax > 0) and (FSel > AMax - 1) then
    FSel := AMax - 1;
  if (AMax <= 0) then
    FSel := 0;
  Result := FSel;
end;

function TFilePaneCtl.SideRect: TRect;
begin
  Result := FRect;
end;

function TFilePaneCtl.SideVisible: Boolean;
begin
  Result := FRect.Width > 0;
end;

function TFilePaneCtl.MouseAt(const AOverlays: TFilePaneOverlayState;
  AX, AY: Integer): Boolean;
begin
  Result := False;
  if AOverlays.CompletionOpen or AOverlays.RecentOpen or
    AOverlays.ModalOpen or AOverlays.ConfirmOpen then
    Exit;
  if not SideVisible then
    Exit;
  Result := (AX >= FRect.X) and (AX < FRect.X + FRect.Width) and
    (AY >= FRect.Y) and (AY < FRect.Y + FRect.Height);
end;

procedure TFilePaneCtl.Refilter;
var
  Order: TFileIndexArray;
  Vis: TFileIndexArray;
  Sorted: TFileIndexArray;
  LLower: array of string;
  LFilterLower: string;
  Idx: TSessionPickerIndexArray;
  LI, LJ: Integer;
  LFound: Boolean;
  LEmpty: TFileIndexArray;
begin
  { FM-C 隐藏开关：默认藏点文件，显式开才重走（与 CONTRACT §31 同源声明一致）。 }
  Vis := TuiFileHiddenVisible(FSource, FShowHidden);
  { 空名损坏行不过滤面：豁免补回，走装配失败行展示（FM-J）。 }
  for LI := 0 to System.Length(FSource) - 1 do
    if FSource[LI] = '' then
    begin
      LFound := False;
      for LJ := 0 to System.Length(Vis) - 1 do
        if Vis[LJ] = LI then
        begin
          LFound := True;
          Break;
        end;
      if not LFound then
      begin
        System.SetLength(Vis, System.Length(Vis) + 1);
        Vis[System.Length(Vis) - 1] := LI;
      end;
    end;
  { FM-F sort-once：过滤前目录优先排一次（装配 FilePaneFileTreeState 恒
    复排小窗时耗 O(k^2)/帧（k≤视口行）；此处插入排序 O(n^2) 一次
    （n≤桥 500 帽），渲染只读复用。
    空名损坏行沉底，不抢首屏。 }
  Order := TuiFileSortDirsFirst(FSource, FSourceDir);
  Sorted := nil;
  LEmpty := nil;
  for LI := 0 to System.Length(Order) - 1 do
  begin
    LFound := False;
    for LJ := 0 to System.Length(Vis) - 1 do
      if Vis[LJ] = Order[LI] then
      begin
        LFound := True;
        Break;
      end;
    if not LFound then
      Continue;
    if FSource[Order[LI]] = '' then
    begin
      System.SetLength(LEmpty, System.Length(LEmpty) + 1);
      LEmpty[System.Length(LEmpty) - 1] := Order[LI];
    end
    else
    begin
      System.SetLength(Sorted, System.Length(Sorted) + 1);
      Sorted[System.Length(Sorted) - 1] := Order[LI];
    end;
  end;
  for LI := 0 to System.Length(LEmpty) - 1 do
  begin
    System.SetLength(Sorted, System.Length(Sorted) + 1);
    Sorted[System.Length(Sorted) - 1] := LEmpty[LI];
  end;
  Vis := Sorted;
  System.SetLength(FEntries, System.Length(Vis));
  System.SetLength(FEntryDir, System.Length(Vis));
  for LI := 0 to System.Length(Vis) - 1 do
  begin
    FEntries[LI] := FSource[Vis[LI]];
    FEntryDir[LI] := FSourceDir[Vis[LI]];
  end;
  if FFilter <> '' then
  begin
    { 过滤经会话 picker 纯面复用（判据单源 TuiPickerRowMatches；
      小写列缓存与元数组等长，FM-C 同源）。 }
    System.SetLength(LLower, System.Length(FEntries));
    for LI := 0 to System.Length(FEntries) - 1 do
      LLower[LI] := LowerCase(FEntries[LI]);
    LFilterLower := LowerCase(FFilter);
    Idx := TuiFilePickerFilteredIndices(LLower, LFilterLower);
    for LI := 0 to System.Length(Idx) - 1 do
    begin
      FEntries[LI] := FSource[Vis[Idx[LI]]];
      FEntryDir[LI] := FSourceDir[Vis[Idx[LI]]];
    end;
    System.SetLength(FEntries, System.Length(Idx));
    System.SetLength(FEntryDir, System.Length(Idx));
  end;
  ClampSel(System.Length(FEntries));
  FTop := 0;
  FBuiltValid := False;
end;

function TFilePaneCtl.MoveSel(ADelta: Integer): Boolean;
var
  N, LNew: Integer;
begin
  N := System.Length(FEntries);
  if N <= 0 then
    Exit(False);
  LNew := FSel + ADelta;
  if LNew < 0 then
    LNew := 0;
  if LNew > N - 1 then
    LNew := N - 1;
  Result := LNew <> FSel;
  FSel := LNew;
  { 选中不动（首/尾钳界空按）仍失效指纹：空按键有可见反馈（重建计数），
    判据与 FilePaneKeyOp 同源（边界 fpoIgnore 消费键）。 }
  if not Result then
    FBuiltValid := False;
end;

function TFilePaneCtl.GoHome: Boolean;
begin
  Result := FSel <> 0;
  FSel := 0;
  FTop := 0;
  { 首行空按仍失效指纹（与 MoveSel 同形，见该函数注）。 }
  if not Result then
    FBuiltValid := False;
end;

function TFilePaneCtl.GoEnd: Boolean;
var
  N: Integer;
begin
  N := System.Length(FEntries);
  if N > 0 then
  begin
    Result := FSel <> N - 1;
    FSel := N - 1;
  end
  else
  begin
    Result := False;
    FSel := 0;
  end;
  if not Result then
    FBuiltValid := False;
end;

function TFilePaneCtl.ToggleSel: Boolean;
var
  LI: Integer;
begin
  Result := False;
  if (FSel < 0) or (FSel >= System.Length(FEntries)) then
    Exit;
  if not FEntryDir[FSel] then
    Exit;
  for LI := 0 to System.Length(FCollapsed) - 1 do
    if FCollapsed[LI] = FEntries[FSel] then
    begin
      System.Delete(FCollapsed, LI, 1);
      FBuiltValid := False;
      Exit(True);
    end;
  System.SetLength(FCollapsed, System.Length(FCollapsed) + 1);
  FCollapsed[System.Length(FCollapsed) - 1] := FEntries[FSel];
  FBuiltValid := False;
  Result := True;
end;

procedure TFilePaneCtl.SetFilter(const AFilter: string);
begin
  FFilter := AFilter;
  Refilter;
end;

function TFilePaneCtl.FilterText: string;
begin
  Result := FFilter;
end;

function TFilePaneCtl.IsFiltering: Boolean;
begin
  Result := FFiltering;
end;

function TFilePaneCtl.StateBuildCount: Integer;
begin
  Result := FBuildCount;
end;

function TFilePaneCtl.StatePrint(AVisRows: Integer): QWord;
var
  LI: Integer;
  LH: Integer;
begin
  Result := Fnv1a64Update(FNV1A64_OFFSET, @FGen, SizeOf(FGen));
  Result := Fnv1a64Update(Result, @FSel, SizeOf(FSel));
  Result := Fnv1a64Update(Result, @FTop, SizeOf(FTop));
  Result := Fnv1a64Update(Result, @AVisRows, SizeOf(AVisRows));
  LH := System.Length(FEntries);
  Result := Fnv1a64Update(Result, @LH, SizeOf(LH));
  for LI := 0 to System.Length(FCollapsed) - 1 do
    if System.Length(FCollapsed[LI]) > 0 then
      Result := Fnv1a64Update(Result, @FCollapsed[LI][1],
        System.Length(FCollapsed[LI]));
  if System.Length(FFilter) > 0 then
    Result := Fnv1a64Update(Result, @FFilter[1], System.Length(FFilter));
end;

procedure TFilePaneCtl.Focus;
begin
  FFocused := True;
end;

procedure TFilePaneCtl.Blur;
begin
  FFocused := False;
  FFiltering := False;
end;

function TFilePaneCtl.IsFocused: Boolean;
begin
  Result := FFocused;
end;

procedure TFilePaneCtl.SetListError(AFailed: Boolean);
begin
  FHasError := AFailed;
  FBuiltValid := False;
  if AFailed then
  begin
    { 基非法：旧行不留（成功注入清旗重建）。 }
    FSource := nil;
    FSourceDir := nil;
    FEntries := nil;
    FEntryDir := nil;
    FSel := 0;
    FTop := 0;
  end;
end;

function TFilePaneCtl.HasListError: Boolean;
begin
  Result := FHasError;
end;

function TFilePaneCtl.KeyOp(const AOverlays: TFilePaneOverlayState;
  const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  AHandled := False;
  Result := 0;
  if AOverlays.CompletionOpen or AOverlays.RecentOpen or
    AOverlays.ModalOpen or AOverlays.ConfirmOpen then
    Exit;
  { 首帧渲染前（rect 未落账）事件一律穿透，零回归。 }
  if not SideVisible then
    Exit;
  { 切页键失焦亦可：键盘进窗入口，附带聚焦（FM-I）。 }
  case FilePaneTabCycleOp(AEv) of
    1:
      begin
        NextTab;
        FFocused := True;
        AHandled := True;
        Exit(0);
      end;
    -1:
      begin
        PrevTab;
        FFocused := True;
        AHandled := True;
        Exit(0);
      end;
  end;
  { Esc 逐层后退：过滤模式→退模式（留串）→失焦；未聚焦穿透。 }
  if (AEv.Code = kcEsc) and (AEv.Modifiers = []) then
  begin
    if FFiltering then
    begin
      FFiltering := False;
      AHandled := True;
      Exit(0);
    end;
    if FFocused then
    begin
      FFocused := False;
      AHandled := True;
      Exit(0);
    end;
    Exit(0);
  end;
  if not FFocused then
    Exit;
  { 导航/过滤只在 Files 页；变更/待办/信息页无光标模型，方向键穿透。 }
  if FTab <> tabFiles then
    Exit;
  { 过滤模式：字符追加/退格/提交/清除；导航键穿透下层继续判。 }
  if FFiltering then
    case FilePaneFilterOp(True, AEv) of
      ffoAppend:
        begin
          AHandled := True;
          SetFilter(FFilter + UTF8EncodeToStr(AEv.Ch));
          Exit(0);
        end;
      ffoBackspace:
        begin
          AHandled := True;
          SetFilter(System.Copy(FFilter, 1, System.Length(FFilter) - 1));
          Exit(0);
        end;
      ffoCommit:
        begin
          AHandled := True;
          FFiltering := False;
          Exit(0);
        end;
      ffoClear:
        begin
          AHandled := True;
          SetFilter('');
          FFiltering := False;
          Exit(0);
        end;
    end;
  case FilePaneKeyOp(True, AEv, FSel, System.Length(FEntries)) of
    fpoUp:
      begin
        AHandled := True;
        MoveSel(-1);
        Exit(0);
      end;
    fpoDown:
      begin
        AHandled := True;
        MoveSel(1);
        Exit(0);
      end;
    fpoHome:
      begin
        AHandled := True;
        if not GoHome then
          FBuiltValid := False;
        Exit(0);
      end;
    fpoEnd:
      begin
        AHandled := True;
        if not GoEnd then
          FBuiltValid := False;
        Exit(0);
      end;
    fpoCollapse, fpoExpand:
      begin
        AHandled := True;
        ToggleSel;
        Exit(0);
      end;
    fpoActivate:
      begin
        AHandled := True;
        { E2-T1：目录行折叠/展开（只读语义不变）；文件行出 efFileOpen。
          TUI 不自读不自写——路径交 loop 经 runtime 窄口读回
          （CONTRACT §31 写经窄口 + §E1.5 装配表）。越界/空表只吞键。 }
        if (FSel < 0) or (FSel >= System.Length(FEntries)) then
          Exit;
        if FEntryDir[FSel] then
          ToggleSel
        else
        begin
          AEffects[0].Kind := efFileOpen;
          AEffects[0].Payload := PathJoin2(FBase, FEntries[FSel]);
          Result := 1;
        end;
        Exit;
      end;
    fpoFilter:
      begin
        { `/` 显式激活过滤：进过滤模式（留串增量改，后续字符由本窗接管；
          Ctrl+F 仍归左树，本窗不抢）。 }
        AHandled := True;
        FFiltering := True;
        Exit(0);
      end;
    fpoIgnore:
      begin
        AHandled := True;
        Exit(0);
      end;
  end;
end;

function TFilePaneCtl.ApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
  AX, AY: Integer): Boolean;
var
  LFirst, LCount, LVisRows: Integer;
  LHit: TFilePaneHit;
begin
  Result := False;
  if not SideVisible then
    Exit;
  LVisRows := FRect.Height - 2;
  if LVisRows < 0 then
    LVisRows := 0;
  TuiFileFlattenVisible(System.Length(FEntries), FTop, LVisRows,
    LFirst, LCount);
  LHit := FilePaneHitTest(FRect, AX, AY, Ord(High(TSideTab)) + 1,
    LCount, LFirst, LVisRows);
  if LHit.Kind = fphNone then
    Exit;
  { 栏内整体消费（树带同形）；单击附带聚焦。 }
  Result := True;
  case FilePaneMouseOp(LHit, AKind, AButton) of
    fpmSelect:
      begin
        FSel := LHit.Row;
        ClampSel(System.Length(FEntries));
        FFocused := True;
      end;
    fpmTab:
      begin
        case LHit.Tab of
          1: FTab := tabChanges;
          2: FTab := tabTodos;
          3: FTab := tabContext;
        else
          FTab := tabFiles;
        end;
        FFocused := True;
      end;
    fpmWheelUp:
      MoveSel(-3);
    fpmWheelDown:
      MoveSel(3);
    fpmNone:
      if AKind = mkDown then
        FFocused := True;
  end;
end;

procedure TFilePaneCtl.Render(ABuf: TBuffer; const ALayout: TSessionLayout;
  const ATodos: TTodoItemArray; const ASummary: TChangeGroupSummary;
  AChangesFailed: Boolean;
  ABudgetPct: Integer; const AModel, ASessionId: string;
  const ATools: array of string; const ASubs: array of TSubagentInfo;
  const ABpRows: array of TBreakpointPanelRow; ABpCapped: Boolean;
  ANowSec: Double);
var
  LHead: string;
  LRow, LFirst, LCount, LI, LN: Integer;
  LPrint: QWord;
  LSummary: TChangeGroupSummary;
  LVis: array of string;
  LDir: array of Boolean;
  LState: TFileTreeState;
  LDone, LTotal: Integer;
begin
  if not Visible(ALayout) then
    Exit;
  FRect := ALayout.Side;
  { 页签头（计数进头；待办 d/t 由调用方 Todo 面现算）。 }
  LDone := 0;
  LTotal := System.Length(ATodos);
  for LI := 0 to LTotal - 1 do
    if ATodos[LI].Status = 'completed' then
      Inc(LDone);
  LHead := SessionViewSideTabHeader(FTab, System.Length(FEntries),
    System.Length(ASummary.Lines), LDone, LTotal, ALayout.Side.Width);
  ABuf.SetString(ALayout.Side.X, ALayout.Side.Y, LHead,
    ThemeStyleFocus(FTheme));
  { 可视窗拍平：全量行数 → 可视窗（判据单源见 filepane，
    与 ScrollbackClipRange 同语义）。FM-F fingerprint skip：窗首/视口/
    选中/折叠/过滤未变即复用缓存零重排（判据见 StatePrint）。 }
  case FTab of
    tabFiles:
      begin
        LN := System.Length(FEntries);
        TuiFileFlattenVisible(LN, FTop, VisRows(ALayout), LFirst, LCount);
        LPrint := StatePrint(VisRows(ALayout));
        if FHasError then
        begin
          LState := TFileTreeState.Empty;
          FBuiltValid := False;
        end
        else if FBuiltValid and (LPrint = FBuiltPrint) then
          LState := FBuilt
        else
        begin
          System.SetLength(LVis, LCount);
          System.SetLength(LDir, LCount);
          for LI := 0 to LCount - 1 do
          begin
            LVis[LI] := FEntries[LFirst + LI];
            LDir[LI] := FEntryDir[LFirst + LI];
          end;
          FilePaneFileTreeState('', LVis, LDir, FCollapsed, FSel - LFirst,
            LState);
          FBuilt := LState;
          FBuiltPrint := LPrint;
          FBuiltValid := True;
          Inc(FBuildCount);
        end;
        LRow := SessionViewSideFilesPage(ABuf, ALayout.Side.X,
          ALayout.Side.Y + 1, ALayout.Side.Bottom, ALayout.Side.Width,
          LState, FTheme, FHasError);
        { 选中跟随：出窗即平移 Top（左树 FollowVisible 同形）。 }
        if (FSel < FTop) or (FSel >= FTop + VisRows(ALayout)) then
        begin
          FTop := FSel;
          FBuiltValid := False;
        end;
      end;
    tabChanges:
      begin
        if AChangesFailed then
          LSummary := Default(TChangeGroupSummary)
        else
          LSummary := ASummary;
        LRow := SessionViewSideChangesPage(ABuf, ALayout.Side.X,
          ALayout.Side.Y + 1, ALayout.Side.Bottom, ALayout.Side.Width,
          LSummary, FTheme, AChangesFailed);
      end;
    tabTodos:
      LRow := SessionViewSideTodosPage(ABuf, ALayout.Side.X,
        ALayout.Side.Y + 1, ALayout.Side.Bottom, ALayout.Side.Width,
        ATodos, FTheme);
  else
    LRow := SessionViewSideContextPage(ABuf, ALayout.Side.X,
      ALayout.Side.Y + 1, ALayout.Side.Bottom, ALayout.Side.Width,
      ABudgetPct, AModel, ASessionId, ATools, ASubs,
      ABpRows, ABpCapped, FTheme, ANowSec);
  end;
  if LRow < ALayout.Side.Bottom then
    ABuf.SetString(ALayout.Side.X, ALayout.Side.Bottom - 1,
      SessionViewSideLineText('', '', ALayout.Side.Width),
      ThemeStyleDim(FTheme));
end;

end.
