{ 刀 8（S45j）—— S22 对话模态（子树摘要 + 动作栏）纯绘制面。

  持有什么：**什么都不持**。数据全部来自传入的响应树（只读）。
  不持有什么：模态的**状态**（开合/游标/选中）在 reducer 与
    `session.nodemodal`；本单元只画。

  纯度：动作栏文案与布局的判据单源在本单元；动作**派发**经窄口回会话侧。
}
unit code888.tui.session.view.modal;

interface

uses
  code888.tui.app,
  code888.tui.layout,
  code888.tui.modal,
  code888.tui.port,
  code888.tui.scroll,
  code888.tui.scrollback.model,
  code888.tui.session.export,
  code888.tui.session.state,
  code888.tui.session.view.seam,
  code888.tui.theme,
  code888.tui.tree,
  code888.version,
  nextpas.core.base,
  nextpas.core.text,
  nextpas.core.text.width,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.style;

procedure SessionViewModalPopupRow(ABuf: TBuffer; AX, AY: Integer;
  const AText: string; AContentW: Integer; ASelected, ADim: Boolean;
  const ATheme: TTuiTheme);
{ FH-D2-①：fork/cross 独立渲染段（与 Search/Diff 段同形；空候选诚实空态行；
  行位与 LTop 选中反推走 ModalListTop，footer 开关走现有 SelectOn/JumpOn）。 }
procedure SessionViewModalRenderFork(ABuf: TBuffer; const ALayout: TTuiLayout;
  const AModal: TTuiModalState; const ACache: TSessionModalCache;
  const ATree: TResponseTree; const AModel: TScrollbackModel;
  const ATheme: TTuiTheme; out AGeom: TModalGeom);
procedure SessionViewModalRenderCross(ABuf: TBuffer; const ALayout: TTuiLayout;
  const AModal: TTuiModalState; const ACache: TSessionModalCache;
  const ATheme: TTuiTheme; out AGeom: TModalGeom);
{ P3-bptui：断点调用选择器渲染段（fork 同形；候选行文经 export BpRows，
  空候选诚实空态行；footer 开关走现有 SelectOn）。 }
procedure SessionViewModalRenderBp(ABuf: TBuffer; const ALayout: TTuiLayout;
  const AModal: TTuiModalState; const ACache: TSessionModalCache;
  const ATheme: TTuiTheme; out AGeom: TModalGeom);

procedure SessionViewModalRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  const AModal: TTuiModalState; const ACache: TSessionModalCache;
  const ATree: TResponseTree; const AModel: TScrollbackModel;
  const ATheme: TTuiTheme; out AGeom: TModalGeom);

{ P2-165 主题选择器（app-only）：枚举面 + 描述行 + 选中项配色预览。
  与既有 picker 同形（ModalGeom/Box/Track/Footer，宽 56、可见 9）；
  ACurrent = 当前**已生效**主题的规范名，用于行首 ● 标记；
  ATheme = 当前生效主题（每按一次 ↑↓ 已由 loop 热切换，故预览行与
  选中项恒一致）。行文纯构造，绘制侧只读。 }
procedure SessionViewThemePickerRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  ASel: Integer; const ACurrent: string; const ATheme: TTuiTheme);

{ P2-163 终端 doctor 面板（预览行由 loop 探测后灌入；本单元只画）。
  行 = issue 分级行 / `    + <命令>` / `target: <路径>`；footer 固定
  y/Enter 写入、Esc 取消。 }
procedure SessionViewDoctorRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  const ARows: TStringArray; const ATheme: TTuiTheme);

{ R-B53 项目层放宽规则的**授权前审阅**面板。与 doctor 同解剖（标题 + 两道
  分隔 + 可滚正文 + 居中按钮栏），但语义完全不同：这是「要不要把这条规则
  永久写进本机」的放行口，故按钮栏写清后果，正文逐行给完整规则原文
  （状态栏那行会被 `…` 截断，不能作为授权依据）。只读——要改规则去改项目
  的 .code888/config.toml，面板内不做编辑。 }
procedure SessionViewPermReviewRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  const ATitle: string; const ARows: TStringArray;
  const ATheme: TTuiTheme; ATop: Int64; AReadOnly: Boolean);

function SessionViewModalActionDispatch(AModalSel, AModalAct: Integer;
  const ACopy, AMarkdown: string; ARootNode: Integer;
  AOnCopy: TSessionCopyFn; ACloseScroll: TSessionCloseScrollFn;
  ADispatch: TSessionDispatchFn; ADiffCands: TSessionDiffCandsFn;
  const AMsg: TTuiMsg; out AEffects: array of TTuiEffect): Integer;

implementation

procedure SessionViewModalPopupRow(ABuf: TBuffer; AX, AY: Integer;
  const AText: string; AContentW: Integer; ASelected, ADim: Boolean;
  const ATheme: TTuiTheme);
var
  LText: string;
  LStyle: TStyle;
begin
  LText := AText;
  if Integer(StringDisplayWidth(LText)) > AContentW then
    LText := TruncateToWidth(LText, AContentW);
  if ASelected then
    LStyle := ThemeStyleFocus(ATheme)
  else if ADim then
    LStyle := StyleFgBg(ATheme.Dim, ATheme.Popup.Background)
  else
    LStyle := StyleFgBg(ATheme.Popup.Text, ATheme.Popup.Background);
  { R-B66：内容行必须**整行覆盖**。滚动让同一屏幕行在不同帧承载不同文本，
    短行不补空格会把上一帧的尾巴留在屏上（实测 `▸ tx0` 压不住 `· thinking`
    的尾部，屏上出现 `▸ tx0nking`——滚动前每行文本恒定，所以从未暴露）。 }
  ABuf.FillRect(TRect.Make(AX, AY, AContentW, 1), ' ', LStyle);
  ABuf.SetString(AX, AY, LText, LStyle);
end;

procedure SessionViewModalRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  const AModal: TTuiModalState; const ACache: TSessionModalCache;
  const ATree: TResponseTree; const AModel: TScrollbackModel;
  const ATheme: TTuiTheme; out AGeom: TModalGeom);
var
  LRoot, LSub: Integer;
  LNodes: array of Integer;
  LRowTexts: TStringArray;
  LTitle, LAction, LLine, LFooter: string;
  LS: TSubtreeStats;
  LHitN, LContentN, LMaxVis, LAvail, LI, LRow, LShow, LTop: Integer;
  LRowsN: Integer;
  LActs: TSessionModalActArray;
  LG: TModalGeom;
  LNoDiff: Boolean;
begin
  { R-B68：本帧模态盒几何（鼠标命中用）。空 = 本帧没画基础模态
    （搜索/对比/fork/X/bp 子模态暂不填，已登记 ROADMAP）。 }
  AGeom := Default(TModalGeom);
  { t13f：可见首项初值。四个分支里只有「有列表且有选中项」的三支会重算它，
    剩下的分支（空列表 / 无选中项的动作清单）靠这个初值渲染滚动条偏移，
    免得读到栈垃圾。 }
  LTop := 0;
  if AModal.Root = '' then
    Exit;
  LRoot := SessionExportRootNode(ATree, AModal.Root);
  if LRoot < 0 then
    Exit;
  { 外壳一律走 code888.tui.modal：圆角 + 标题/[x] + 内右 1 列 │/█；
    内容行走 SessionViewModalPopupRow（Popup token），无滚动时槽位还给内容。 }
  if AModal.SearchOpen then
  begin
    LHitN := System.Length(ACache.SearchHits);
    LRowTexts := SessionExportSearchRowTexts(ATree, AModel, ACache.SearchHits);
    LTitle := SessionExportSearchTitle(AModal.Root, AModal.Search);
    LLine := SessionExportSearchQueryLine(AModal.Search, LHitN);
    if LHitN = 0 then
      LContentN := 2
    else
      LContentN := 1 + LHitN;
    LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
      ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 56,
      1 + CODE888_TUI_MODAL_SEARCH_MAX_HITS, LContentN);
    ModalRenderBox(ABuf, LG, LTitle, ATheme);
    AGeom := LG;
    LRow := LG.Y + 3;
    if LG.ViewH > 0 then
    begin
      SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LLine, LG.ContentW,
        False, True, ATheme);
      Inc(LRow);
      if LHitN = 0 then
      begin
        if LG.ViewH >= 2 then
          SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, 'no matches',
            LG.ContentW, False, True, ATheme);
      end
      else
      begin
        LShow := LHitN;
        if LShow > LG.ViewH - 1 then
          LShow := LG.ViewH - 1;
        { t13f：首项由选中项反推（原来硬编码 0）。Visible 传的就是这个
          LShow——渲染循环吃多少，ensure 就吃多少。 }
        LTop := ModalListTop(AModal.SearchSel, LShow, LHitN);
        for LI := LTop to LTop + LShow - 1 do
        begin
          SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LRowTexts[LI],
            LG.ContentW, AModal.SearchSel = LI, False, ATheme);
          Inc(LRow);
        end;
      end;
    end;
    ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
    ModalRenderFooter(ABuf, LG, ' [jump]  [close] ',
      SessionExportModalJumpOn(LHitN), ATheme);
    Exit;
  end;
  if AModal.DiffOpen then
  begin
    if AModal.DiffResult then
    begin
      LHitN := System.Length(ACache.DiffItems);
      LRowTexts := SessionExportDiffRowTexts(ATree, ACache.DiffItems);
      LNoDiff := SessionExportModalNoDiff(ACache.DiffStats.Dropped,
        ACache.DiffStats.Added);
      LTitle := SessionExportDiffResultTitle;
      LLine := SessionExportDiffStatsLine(ACache.DiffStats);
      if LNoDiff then
        LContentN := 2
      else
        LContentN := 1 + LHitN;
      LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
        ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 56, 9, LContentN);
      ModalRenderBox(ABuf, LG, LTitle, ATheme);
      AGeom := LG;
      LRow := LG.Y + 3;
      if LG.ViewH > 0 then
      begin
        SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LLine, LG.ContentW,
          False, True, ATheme);
        Inc(LRow);
        if LNoDiff then
        begin
          if LG.ViewH >= 2 then
            SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, 'no differences',
              LG.ContentW, False, True, ATheme);
        end
        else
        begin
          LShow := LHitN;
          if LShow > LG.ViewH - 1 then
            LShow := LG.ViewH - 1;
          LTop := ModalListTop(AModal.DiffResSel, LShow, LHitN);
          for LI := LTop to LTop + LShow - 1 do
          begin
            SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LRowTexts[LI],
              LG.ContentW, AModal.DiffResSel = LI, False, ATheme);
            Inc(LRow);
          end;
        end;
      end;
      ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
      ModalRenderFooter(ABuf, LG, ' [jump]  [close] ', not LNoDiff, ATheme);
    end
    else
    begin
      LHitN := System.Length(ACache.DiffCands);
      LRowTexts := SessionExportDiffCandRowTexts(ATree, AModel, ACache.DiffCands);
      LTitle := SessionExportDiffPickerTitle;
      LLine := SessionExportDiffCandCountText(LHitN);
      if LHitN = 0 then
        LContentN := 1
      else
        LContentN := 1 + LHitN;
      LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
        ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 56, 9, LContentN);
      ModalRenderBox(ABuf, LG, LTitle, ATheme);
      AGeom := LG;
      LRow := LG.Y + 3;
      if LG.ViewH > 0 then
      begin
        if LHitN = 0 then
          SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, 'no targets',
            LG.ContentW, False, True, ATheme)
        else
        begin
          SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LLine, LG.ContentW,
            False, True, ATheme);
          Inc(LRow);
          LShow := LHitN;
          if LShow > LG.ViewH - 1 then
            LShow := LG.ViewH - 1;
          LTop := ModalListTop(AModal.DiffSel, LShow, LHitN);
          for LI := LTop to LTop + LShow - 1 do
          begin
            SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LRowTexts[LI],
              LG.ContentW, AModal.DiffSel = LI, False, ATheme);
            Inc(LRow);
          end;
        end;
      end;
      ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
      ModalRenderFooter(ABuf, LG, ' [select]  [close] ',
        SessionExportModalSelectOn(LHitN), ATheme);
    end;
    Exit;
  end;
  LNodes := SessionExportDialogNodes(ATree, LRoot);
  LSub := System.Length(LNodes);
  LS := SubtreeStats(ATree, LRoot);
  LFooter := SessionExportSubtreeFooterText(LS);
  { R-B72：可见集走逐项掩码；Sel 是可见序。 }
  LActs := SessionExportVisibleActs(ATree, LRoot, kModalActCount);
  LAction := SessionExportModalActionText(AModal.Sel, LActs,
    SessionModalActionNames);
  LAvail := Integer(ALayout.Scrollback.Height) - 6;
  if LAvail < 1 then
    LAvail := 1;
  { R-B64：原因行数取决于折行宽度，而可见高度又取决于行数——两轮求解。
    第一轮用节点数租一个几何仅为了拿真实 ContentW（盒宽受主列宽度钳制，
    不能硬编码），第二轮按真实行数定型。ContentW 在两轮间不变：它只由
    BoxW 与 NeedScroll 决定，而 BoxW 只受 AScrollW/AMaxW 钳制。 }
  LContentN := LSub + 1;
  if LContentN < LAvail then
    LMaxVis := LContentN
  else
    LMaxVis := LAvail;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 84, LMaxVis, LContentN);
  { 行文按真实内容宽折行（失败根会在此多出原因行；成功根行数不变）。
    ★ 行数一律按 LRowTexts 长度算，不能再用 LSub——那正是本刀修的空洞。 }
  LRowTexts := SessionExportDialogRowTexts(ATree, AModel, LNodes, LSub,
    LG.ContentW);
  LRowsN := System.Length(LRowTexts);
  LContentN := LRowsN + 1;
  if LContentN < LAvail then
    LMaxVis := LContentN
  else
    LMaxVis := LAvail;
  { P3-bptui：10 动作栏约 76 列（ContentW 需 ≥76），盒宽 56→72（窄端仍 min(主列) 收敛；
    picker/result 段保持 56（内容短，无需加宽）。 }
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 84, LMaxVis, LContentN);
  AGeom := LG;
  LTitle := SessionExportDialogTitle(AModal.Root);
  ModalRenderBox(ABuf, LG, LTitle, ATheme);
  LRow := LG.Y + 3;
  { R-B66：先取状态里的内容偏移，再按**真实行数/视高**精确钳制（状态侧
    只做防跑飞上界）。内容行是 LRowsN，视高是 LG.ViewH；两者之差就是最大
    可滚行。这样 81 节点的子树也能滚到最后一节点，而不是静默截断。 }
  LTop := AModal.Top;
  if LTop < 0 then
    LTop := 0;
  if LTop > LRowsN - LG.ViewH then
    LTop := LRowsN - LG.ViewH;
  if LTop < 0 then
    LTop := 0;
  LShow := LRowsN - LTop;
  if LShow > LG.ViewH then
    LShow := LG.ViewH;
  for LI := 0 to LShow - 1 do
  begin
    SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LRowTexts[LTop + LI],
      LG.ContentW, False, False, ATheme);
    Inc(LRow);
  end;
  { 摘要行只在「未滚动且装得下」时贴内容末尾——滚动后它不该占内容行。 }
  if (LTop = 0) and (LRowsN + 1 <= LG.ViewH) then
    SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LFooter, LG.ContentW,
      False, True, ATheme);
  ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
  ModalRenderFooter(ABuf, LG, LAction, True, ATheme);
end;

function SessionViewModalActionDispatch(AModalSel, AModalAct: Integer;
  const ACopy, AMarkdown: string; ARootNode: Integer;
  AOnCopy: TSessionCopyFn; ACloseScroll: TSessionCloseScrollFn;
  ADispatch: TSessionDispatchFn; ADiffCands: TSessionDiffCandsFn;
  const AMsg: TTuiMsg; out AEffects: array of TTuiEffect): Integer;
begin
  case AMsg.Arg of
    kModalActCopy:
      begin
        AOnCopy(ACopy);
        Result := 0;
      end;
    kModalActExport:
      begin
        AOnCopy(AMarkdown);
        Result := 0;
      end;
    kModalActSearch:
      Result := ADispatch(AMsg, AEffects);
    kModalActJumpFail:
      begin
        ACloseScroll(ARootNode);
        Result := 0;
      end;
    kModalActDiff:
      begin
        Result := ADispatch(AMsg, AEffects);
        ADiffCands(ARootNode);
      end;
  else
    Result := ADispatch(AMsg, AEffects);
  end;
end;

{ FH-D2-①：fork picker 段（标题 + 计数 + 候选/空态；选中反推同 Search/Diff 段）。 }
procedure SessionViewModalRenderFork(ABuf: TBuffer; const ALayout: TTuiLayout;
  const AModal: TTuiModalState; const ACache: TSessionModalCache;
  const ATree: TResponseTree; const AModel: TScrollbackModel;
  const ATheme: TTuiTheme; out AGeom: TModalGeom);
var
  LHitN, LContentN, LShow, LRow, LTop, LI: Integer;
  LG: TModalGeom;
  LRowTexts: TStringArray;
begin
  LHitN := System.Length(ACache.ForkCands);
  LRowTexts := SessionExportForkCandRowTexts(ATree, AModel, ACache.ForkCands);
  if LHitN = 0 then
    LContentN := 1
  else
    LContentN := 1 + LHitN;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 56, 9, LContentN);
  ModalRenderBox(ABuf, LG, SessionExportForkPickerTitle, ATheme);
  AGeom := LG;
  LRow := LG.Y + 3;
  LTop := 0;
  if LG.ViewH > 0 then
  begin
    if LHitN = 0 then
      SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, 'no targets',
        LG.ContentW, False, True, ATheme)
    else
    begin
      SessionViewModalPopupRow(ABuf, LG.X + 1, LRow,
        SessionExportDiffCandCountText(LHitN), LG.ContentW, False, True, ATheme);
      Inc(LRow);
      LShow := LHitN;
      if LShow > LG.ViewH - 1 then
        LShow := LG.ViewH - 1;
      LTop := ModalListTop(AModal.ForkSel, LShow, LHitN);
      for LI := LTop to LTop + LShow - 1 do
      begin
        SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LRowTexts[LI],
          LG.ContentW, AModal.ForkSel = LI, False, ATheme);
        Inc(LRow);
      end;
    end;
  end;
  ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
  ModalRenderFooter(ABuf, LG, ' [select]  [close] ',
    SessionExportModalSelectOn(LHitN), ATheme);
end;

{ FH-D2-①：跨会话 picker→result 段（picker 候选 + result =/-/+ 行 + 统计行 +
  无差异空态；S44 result 同形，数据源为 ACache.Cross*）。 }
procedure SessionViewModalRenderCross(ABuf: TBuffer; const ALayout: TTuiLayout;
  const AModal: TTuiModalState; const ACache: TSessionModalCache;
  const ATheme: TTuiTheme; out AGeom: TModalGeom);
var
  LHitN, LContentN, LShow, LRow, LTop, LI: Integer;
  LG: TModalGeom;
  LRowTexts: TStringArray;
  LNoDiff: Boolean;
begin
  if AModal.XResult then
  begin
    LHitN := System.Length(ACache.CrossRows);
    LNoDiff := SessionExportModalNoDiff(ACache.CrossStats.Dropped,
      ACache.CrossStats.Added);
    if LNoDiff then
      LContentN := 2
    else
      LContentN := 1 + LHitN;
    LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
      ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 56, 9, LContentN);
    ModalRenderBox(ABuf, LG, SessionExportCrossResultTitle, ATheme);
    AGeom := LG;
    LRow := LG.Y + 3;
    LTop := 0;
    if LG.ViewH > 0 then
    begin
      SessionViewModalPopupRow(ABuf, LG.X + 1, LRow,
        SessionExportDiffStatsLine(ACache.CrossStats), LG.ContentW,
        False, True, ATheme);
      Inc(LRow);
      if LNoDiff then
      begin
        if LG.ViewH >= 2 then
          SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, 'no differences',
            LG.ContentW, False, True, ATheme);
      end
      else
      begin
        LRowTexts := ACache.CrossRows;
        LShow := LHitN;
        if LShow > LG.ViewH - 1 then
          LShow := LG.ViewH - 1;
        LTop := ModalListTop(AModal.XResSel, LShow, LHitN);
        for LI := LTop to LTop + LShow - 1 do
        begin
          SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LRowTexts[LI],
            LG.ContentW, AModal.XResSel = LI, False, ATheme);
          Inc(LRow);
        end;
      end;
    end;
    ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
    ModalRenderFooter(ABuf, LG, ' [jump]  [close] ', not LNoDiff, ATheme);
    Exit;
  end;
  LHitN := System.Length(ACache.CrossCands);
  LRowTexts := SessionExportCrossCandRowTexts(ACache.CrossCands);
  if LHitN = 0 then
    LContentN := 1
  else
    LContentN := 1 + LHitN;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 56, 9, LContentN);
  ModalRenderBox(ABuf, LG, SessionExportCrossPickerTitle, ATheme);
  AGeom := LG;
  LRow := LG.Y + 3;
  LTop := 0;
  if LG.ViewH > 0 then
  begin
    if LHitN = 0 then
      SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, 'no targets',
        LG.ContentW, False, True, ATheme)
    else
    begin
      SessionViewModalPopupRow(ABuf, LG.X + 1, LRow,
        SessionExportDiffCandCountText(LHitN), LG.ContentW, False, True, ATheme);
      Inc(LRow);
      LShow := LHitN;
      if LShow > LG.ViewH - 1 then
        LShow := LG.ViewH - 1;
      LTop := ModalListTop(AModal.XSel, LShow, LHitN);
      for LI := LTop to LTop + LShow - 1 do
      begin
        SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LRowTexts[LI],
          LG.ContentW, AModal.XSel = LI, False, ATheme);
        Inc(LRow);
      end;
    end;
  end;
  ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
  ModalRenderFooter(ABuf, LG, ' [select]  [close] ',
    SessionExportModalSelectOn(LHitN), ATheme);
end;

{ P3-bptui：断点调用选择器段（调用候选 + 空态；S44/fork 段同形，
  数据源为 ACache.BpCands；选中反推同 fork 段）。 }
procedure SessionViewModalRenderBp(ABuf: TBuffer; const ALayout: TTuiLayout;
  const AModal: TTuiModalState; const ACache: TSessionModalCache;
  const ATheme: TTuiTheme; out AGeom: TModalGeom);
var
  LHitN, LContentN, LShow, LRow, LTop, LI: Integer;
  LG: TModalGeom;
  LRowTexts: TStringArray;
begin
  LHitN := System.Length(ACache.BpCands);
  LRowTexts := SessionExportBpCandRowTexts(ACache.BpCands);
  if LHitN = 0 then
    LContentN := 1
  else
    LContentN := 1 + LHitN;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 56, 9, LContentN);
  ModalRenderBox(ABuf, LG, SessionExportBpPickerTitle, ATheme);
  AGeom := LG;
  LRow := LG.Y + 3;
  LTop := 0;
  if LG.ViewH > 0 then
  begin
    if LHitN = 0 then
      SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, 'no targets',
        LG.ContentW, False, True, ATheme)
    else
    begin
      SessionViewModalPopupRow(ABuf, LG.X + 1, LRow,
        SessionExportDiffCandCountText(LHitN), LG.ContentW, False, True, ATheme);
      Inc(LRow);
      LShow := LHitN;
      if LShow > LG.ViewH - 1 then
        LShow := LG.ViewH - 1;
      LTop := ModalListTop(AModal.BpSel, LShow, LHitN);
      for LI := LTop to LTop + LShow - 1 do
      begin
        SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LRowTexts[LI],
          LG.ContentW, AModal.BpSel = LI, False, ATheme);
        Inc(LRow);
      end;
    end;
  end;
  ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
  { P2-50：Space 设禁用点提示（Enter 启用/Space 禁用双入口，借 codex
    space-toggle 形；空态仍只读，提示恒显）。 }
  ModalRenderFooter(ABuf, LG, ' [select]  [space=off]  [close] ',
    SessionExportModalSelectOn(LHitN), ATheme);
end;

{ P2-165 主题选择器行文：● = 当前已生效，○ = 其余；名字列按 17 列对齐
  （最长 catppuccin-mocha = 16），描述兜尾。名字全 ASCII，按 Length 补齐
  与显示宽度恒等。 }
function ThemePickerRowText(const AId: TTuiThemeId;
  AIsCurrent: Boolean): string;
const
  kNameCol = 17;
var
  LName: string;
  LPad: Integer;
begin
  if AIsCurrent then
    Result := '● '
  else
    Result := '○ ';
  LName := TuiThemeName(AId);
  Result := Result + LName;
  LPad := kNameCol - System.Length(LName);
  while LPad > 0 do
  begin
    Result := Result + ' ';
    Dec(LPad);
  end;
  Result := Result + TuiThemeDescription(AId);
end;

{ P2-165 主题选择器：主题行 + 空行 + 预览行组成统一虚拟列表（矮终端下
  滚动也覆盖预览行）；选中行高亮，其余走 Popup.Text；当前生效行首 ●。 }
procedure SessionViewThemePickerRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  ASel: Integer; const ACurrent: string; const ATheme: TTuiTheme);
var
  LN, LContentN, LShow, LRow, LTop, LI: Integer;
  LG: TModalGeom;
  LText: string;
begin
  LN := TuiThemeCount;
  LContentN := LN + 2;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 56, 9, LContentN);
  ModalRenderBox(ABuf, LG, ' theme · 选择并保存', ATheme);
  LRow := LG.Y + 3;
  LTop := 0;
  if LG.ViewH > 0 then
  begin
    LShow := LContentN;
    if LShow > LG.ViewH then
      LShow := LG.ViewH;
    LTop := ModalListTop(ASel, LShow, LContentN);
    for LI := LTop to LTop + LShow - 1 do
    begin
      LText := '';
      if LI < LN then
      begin
        LText := ThemePickerRowText(TuiThemeAt(LI),
          TuiThemeName(TuiThemeAt(LI)) = ACurrent);
      end
      else if LI = LContentN - 1 then
        LText := '  预览  ' + TuiThemePreviewText(ATheme);
      SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LText,
        LG.ContentW, ASel = LI, LI >= LN, ATheme);
      Inc(LRow);
    end;
  end;
  ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
  ModalRenderFooter(ABuf, LG, ' Enter=应用并保存   Esc=还原 ',
    SessionExportModalSelectOn(LN), ATheme);
end;

procedure SessionViewDoctorRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  const ARows: TStringArray; const ATheme: TTuiTheme);
var
  LN, LContentN, LShow, LRow, LTop, LI: Integer;
  LG: TModalGeom;
begin
  LN := System.Length(ARows);
  LContentN := LN;
  if LContentN < 1 then
    LContentN := 1;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 76, 14, LContentN);
  ModalRenderBox(ABuf, LG, ' doctor · 终端修复预览（未写）', ATheme);
  LRow := LG.Y + 3;
  LTop := 0;
  if LG.ViewH > 0 then
  begin
    LShow := LContentN;
    if LShow > LG.ViewH then
      LShow := LG.ViewH;
    for LI := LTop to LTop + LShow - 1 do
    begin
      if LI < LN then
        SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, ARows[LI],
          LG.ContentW, False, False, ATheme);
      Inc(LRow);
    end;
  end;
  ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
  ModalRenderFooter(ABuf, LG, ' y/Enter=写入持久配置   Esc=取消（不写） ',
    False, ATheme);
end;

{ R-B53：授权前审阅。正文逐行完整给规则原文；footer 明说「写进本机、
重启仍生效」，因为这是持久放行而不是本轮许可。 }
procedure SessionViewPermReviewRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  const ATitle: string; const ARows: TStringArray;
  const ATheme: TTuiTheme; ATop: Int64; AReadOnly: Boolean);
var
  LN, LContentN, LShow, LRow, LTop, LI: Integer;
  LG: TModalGeom;
  LTitle: string;
  LFoot: string;
begin
  LN := System.Length(ARows);
  LContentN := LN;
  if LContentN < 1 then
    LContentN := 1;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 78, 16, LContentN);
  LTitle := ATitle;
  if LTitle = '' then
    LTitle := ' 项目请求放宽权限';
  ModalRenderBox(ABuf, LG, LTitle, ATheme);
  LRow := LG.Y + 3;
  { R-B58：正文可滚。列表可能远超可见高度（实测 12 条只露出 7 条），
    原先 LTop 恒 0，右侧有滚动条却滚不动——列了一半等于没列。 }
  if LG.NeedScroll then
    LTop := Integer(ModalClampOffset(LContentN, LG.ViewH, ATop))
  else
    LTop := 0;
  if LG.ViewH > 0 then
  begin
    LShow := LContentN;
    if LShow > LG.ViewH then
      LShow := LG.ViewH;
    for LI := LTop to LTop + LShow - 1 do
    begin
      if LI < LN then
        SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, ARows[LI],
          LG.ContentW, False, False, ATheme);
      Inc(LRow);
    end;
  end;
  ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
  { R-B58：按钮栏必须与**用途**一致。这块面板两用：接受前审阅（Enter 会
    真的写盘）与只读查看已接受清单（Enter 不写盘）。原先一律写
    「Enter/y=接受并写入本机」——在查看模式下是错的，会让人以为按下去
    会新增授权。 }
  if AReadOnly then
    LFoot := ' ↑↓/PgUp/PgDn=滚动   Esc=关闭（只查看，不改任何东西） '
  else
    LFoot := ' ↑↓/PgUp/PgDn=滚动   Enter/y=接受并写入本机（重启仍生效）   Esc=不接受 ';
  ModalRenderFooter(ABuf, LG, LFoot, False, ATheme);
end;

end.
