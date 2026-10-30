{ M-memo —— 备忘录 overlay 控制器（组合面）：开合/列表/新建/置顶/
  归档/删除确认/搜索/会话筛的**编排面**。

  归属：S45g 同形（review 控制器形状）。TuiSession 持有本控制器实例，
  loop 经会话 public 方法装配（MemoOpen/Close/IsOpen/RowCount/KeyEvent/
  RenderOverlay），装配点 home/key 经 SetMemoHome 注入。

  持有什么：一件 **memo 瞬态态**（FOpen / 列表缓存 FEntries / 可见序
  FOrder / 选中 FSel / 过滤 FFilter / 新建缓冲 FEdit / 删除确认
  FConfirm / 提示 FNote / 当前会话 FSessionId / 本会话筛 FSessionOnly；
  条目正文只读缓存，写经 memostore 落盘后
  重载——内存永远是盘的投影，不做第二真源）。
  不持有什么：reducer 状态（开合 memo 自持 FOpen，不借用会话状态指针；
    键路经 keyroute 方法指针回调，不反向依赖）；
    主题（构造期传值）；home/key（装配注入值语义）。

  归属：备忘录归属项目工作区桶（跨会话恒定）；FSessionId 仅是新建条目
  的来源备注 + 本会话筛的判据，不改变存储分桶。

  纯度：行文本/空态/过滤/排序/键分类的决策单源在
  `code888.tui.memo` 纯面；落盘语义单源在 `code888.tui.memostore`
  （WriteAtomic + index 台账）；本单元只执行、只编排。
}
unit code888.tui.session.memoctl;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.event,
  code888.tui.app,
  code888.tui.memo,
  code888.tui.theme,
  code888.tui.modal,
  code888.tui.layout,
  code888.tui.session.view.geom,
  code888.tui.session.view.modal;

type
  TSessionTheme = code888.tui.theme.TTuiTheme;
  TSessionLayout = code888.tui.layout.TTuiLayout;

  TMemoCtl = class
  public
    constructor Create(const ATheme: TSessionTheme);
    { P2-165 热切换：备忘录 overlay 渲染配色换装。 }
    procedure SetTheme(const ATheme: TSessionTheme);
    destructor Destroy; override;

    { 装配注入（值语义；home '' = 无盘可用→只读空态） }
    procedure SetMemoHome(const AHome, AKey: string);
    { 当前会话注入（值语义；仅作新建备注 + 本会话筛判据，不换桶） }
    procedure SetMemoSession(const ASessionId: string);
    function MemoSessionId: string;
    function MemoSessionOnly: Boolean;

    { overlay 开合与只读出口 }
    procedure OpenMemo;
    procedure Close;
    function IsOpen: Boolean;
    function RowCount: Integer;

    { 键路（overlay 开时独占；返回 effect 条数恒 0，memo 自给自足零 effect） }
    function KeyEvent(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    procedure RenderOverlay(ABuf: TBuffer; const ALayout: TSessionLayout);

  private
    FTheme: TSessionTheme;
    FHome: string;
    FKey: string;
    FOpen: Boolean;
    FEntries: TMemoEntryArray;
    FOrder: TMemoIndexArray;
    FSel: Integer;
    FFilter: string;
    FInEdit: Boolean;
    FEdit: string;
    FInFilter: Boolean;
    FConfirm: string;   { 待删 id（''=非确认态） }
    FNote: string;
    FSessionId: string; { 当前会话（新建备注来源；空=无备注） }
    FSessionOnly: Boolean; { 本会话筛（开=只看 FSessionId 条目；弱关联视图） }

    procedure Reload;
    procedure RebuildOrder;
    procedure ClampSel;
    function VisibleRows: TMemoIndexArray;
    function EmptyText: string;
  end;

implementation

uses
  nextpas.core.tui.style,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.time,
  code888.tui.memostore;

constructor TMemoCtl.Create(const ATheme: TSessionTheme);
begin
  inherited Create;
  FTheme := ATheme;
  FHome := '';
  FKey := '';
  FOpen := False;
  FEntries := nil;
  FOrder := nil;
  FSel := 0;
  FFilter := '';
  FInEdit := False;
  FEdit := '';
  FInFilter := False;
  FConfirm := '';
  FNote := '';
  FSessionId := '';
  FSessionOnly := False;
end;

procedure TMemoCtl.SetTheme(const ATheme: TSessionTheme);
begin
  FTheme := ATheme;
end;

destructor TMemoCtl.Destroy;
begin
  inherited Destroy;
end;

procedure TMemoCtl.SetMemoHome(const AHome, AKey: string);
begin
  FHome := AHome;
  FKey := AKey;
  { 切 home 即换桶：开着时当场重载，不展示旧桶残留（关着时 OpenMemo 会载） }
  if FOpen then
    Reload;
end;

procedure TMemoCtl.SetMemoSession(const ASessionId: string);
begin
  { 只落归一后备注，不清筛意：空会话时 MemoSessionOnly getter 掩码自动停筛，
    后续回到非空会话筛意仍在（瞬态空快照不丢用户意图） }
  FSessionId := MemoNormalizeSessionRef(ASessionId);
  if FOpen then
    ClampSel;
end;

function TMemoCtl.MemoSessionId: string;
begin
  Result := FSessionId;
end;

function TMemoCtl.MemoSessionOnly: Boolean;
begin
  Result := FSessionOnly and (FSessionId <> '');
end;

procedure TMemoCtl.Reload;
var
  LIds, LPin, LArch: TStringArray;
  I, J, N: Integer;
  LJson: string;
  LEntry: TMemoEntry;
  LErr: string;
  LFound: Boolean;
begin
  FEntries := nil;
  { 早退统一清 transient 序：FOrder/Fsel 不残留旧下标（空 home 或 IO
    全败时，可见行恒空，RowCount 回 0 不越界） }
  FOrder := nil;
  FSel := 0;
  if (FHome = '') then
    Exit;
  if not MemoStoreReadIndex(FHome, FKey, LIds, LPin, LArch) then
    if not MemoStoreRebuildIndex(FHome, FKey) then
      Exit;
  if not MemoStoreReadIndex(FHome, FKey, LIds, LPin, LArch) then
    Exit;
  N := System.Length(LIds);
  if N > kMemoMaxCount then
    N := kMemoMaxCount;
  System.SetLength(FEntries, N);
  for I := 0 to N - 1 do
  begin
    LJson := MemoStoreTakeJson(FHome, FKey, LIds[I]);
    if (LJson = '') or (not TryMemoEntryFromJson(LJson, LEntry, LErr)) then
    begin
      FEntries[I].Id := LIds[I];
      FEntries[I].Text := '';
      FEntries[I].CreatedAt := '';
      FEntries[I].UpdatedAt := '';
      FEntries[I].TopicHint := '';
      FEntries[I].SessionRef := '';
      FEntries[I].Pinned := False;
      FEntries[I].Archived := False;
      FEntries[I].Hash := 0;
      Continue;
    end;
    FEntries[I] := LEntry;
    LFound := False;
    for J := 0 to System.High(LPin) do
      if LPin[J] = LEntry.Id then
      begin
        LFound := True;
        Break;
      end;
    FEntries[I].Pinned := LFound;
    LFound := False;
    for J := 0 to System.High(LArch) do
      if LArch[J] = LEntry.Id then
      begin
        LFound := True;
        Break;
      end;
    FEntries[I].Archived := LFound;
  end;
  RebuildOrder;
  ClampSel;
end;

procedure TMemoCtl.RebuildOrder;
var
  LVis: TMemoIndexArray;
  I, LK: Integer;
begin
  FOrder := MemoSortIndices(FEntries);
  { 归档沉底（pinned 组内仍先；过滤在 VisibleRows 侧执行） }
  LVis := nil;
  LK := 0;
  for I := 0 to System.High(FOrder) do
    if not FEntries[FOrder[I]].Archived then
    begin
      System.SetLength(LVis, LK + 1);
      LVis[LK] := FOrder[I];
      Inc(LK);
    end;
  for I := 0 to System.High(FOrder) do
    if FEntries[FOrder[I]].Archived then
    begin
      System.SetLength(LVis, LK + 1);
      LVis[LK] := FOrder[I];
      Inc(LK);
    end;
  FOrder := LVis;
end;

procedure TMemoCtl.ClampSel;
var
  LVis: TMemoIndexArray;
begin
  LVis := VisibleRows;
  if System.Length(LVis) = 0 then
    FSel := 0
  else if FSel >= System.Length(LVis) then
    FSel := System.Length(LVis) - 1
  else if FSel < 0 then
    FSel := 0;
end;

function TMemoCtl.VisibleRows: TMemoIndexArray;
var
  LNeedle: string;
  I, LK: Integer;
begin
  Result := nil;
  LK := 0;
  LNeedle := LowerCase(Trim(FFilter));
  for I := 0 to System.High(FOrder) do
  begin
    { 本会话筛（弱关联视图）：开且有会话时只看同来源条目；无备注条目被筛掉 }
    if MemoSessionOnly and
      (FEntries[FOrder[I]].SessionRef <> FSessionId) then
      Continue;
    if (LNeedle <> '') and (not MemoMatchesEx(FEntries[FOrder[I]].Text,
      FEntries[FOrder[I]].TopicHint, FEntries[FOrder[I]].Id,
      FEntries[FOrder[I]].SessionRef, LNeedle)) then
      Continue;
    System.SetLength(Result, LK + 1);
    Result[LK] := FOrder[I];
    Inc(LK);
  end;
end;

function TMemoCtl.EmptyText: string;
begin
  if FHome = '' then
    Result := '备忘录无盘可用（home 未注入）'
  else if (Trim(FFilter) <> '') and MemoSessionOnly then
    Result := '本会话 + 过滤无匹配 · 清过滤或 s 看全部'
  else if MemoSessionOnly then
  begin
    if System.Length(FEntries) = 0 then
      Result := '暂无备忘 · n 新建'
    else
      Result := '本会话暂无备忘 · s 看全部';
  end
  else if Trim(FFilter) <> '' then
    Result := '无匹配 · 换个关键字'
  else if System.Length(FEntries) = 0 then
    Result := '暂无备忘 · n 新建'
  else
    Result := '';
end;

procedure TMemoCtl.OpenMemo;
begin
  FOpen := True;
  FConfirm := '';
  FInEdit := False;
  FInFilter := False;
  { 重开清过滤（Esc-清空语义的开合等价：跨开合不带旧串，列表恒回满）；
    本会话筛跨开合保留（归属项目桶内按会话找回场景） }
  FFilter := '';
  FSel := 0;
  FEdit := '';
  FNote := '';
  Reload;
end;

procedure TMemoCtl.Close;
begin
  FOpen := False;
  FConfirm := '';
  FInEdit := False;
  FInFilter := False;
end;

function TMemoCtl.IsOpen: Boolean;
begin
  Result := FOpen;
end;

function TMemoCtl.RowCount: Integer;
begin
  if not FOpen then
    Exit(0);
  Result := System.Length(VisibleRows);
end;

function TMemoCtl.KeyEvent(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
var
  LOp: TMemoKey;
  LVis: TMemoIndexArray;
  LEntry: TMemoEntry;
  LId, LJson, LNow, LTs: string;
  LOk: Boolean;
begin
  Result := 0;
  AHandled := IsOpen;
  if not FOpen then
    Exit;
  LOp := MemoKeyOf(True, FInEdit, FConfirm <> '', FInFilter, AEv);
  case LOp of
    mkNone:
      Exit(0);
    mkClose:
      begin
        { 过滤态 Esc 先退过滤并清空（与左树搜索 Esc 清空并退出同形）；
          其余关 overlay }
        if FInFilter and (FConfirm = '') and (not FInEdit) then
        begin
          FInFilter := False;
          FFilter := '';
          FSel := 0;
        end
        else if FInEdit then
        begin
          FInEdit := False;
          FEdit := '';
        end
        else if FConfirm <> '' then
          FConfirm := ''
        else
          Close;
        Exit(0);
      end;
    mkUp:
      begin
        if FSel > 0 then
          Dec(FSel);
        Exit(0);
      end;
    mkDown:
      begin
        LVis := VisibleRows;
        if FSel < System.Length(LVis) - 1 then
          Inc(FSel);
        Exit(0);
      end;
    mkFilter:
      begin
        FInFilter := not FInFilter;
        if not FInFilter then
        begin
          { 退出过滤态保留过滤串（与左树搜索同形）；Enter 同效 }
        end;
        Exit(0);
      end;
    mkSessionOnly:
      begin
        { 本会话筛（弱关联视图）：无会话备注时给提示，不切空视图 }
        if FSessionId = '' then
        begin
          FNote := '无会话备注 · s 不可用';
          Exit(0);
        end;
        FSessionOnly := not FSessionOnly;
        FSel := 0;
        if FSessionOnly then
          FNote := '只看本会话 · s 看全部'
        else
          FNote := '看全部备忘';
        Exit(0);
      end;
    mkNew:
      begin
        FInEdit := True;
        FEdit := '';
        FNote := '输入正文 · Enter 保存 · Esc 取消';
        Exit(0);
      end;
    mkNewTemplate:
      begin
        FInEdit := True;
        FEdit := MemoTemplateFourSections;
        FNote := '四节模板 · 改后 Enter 保存 · Esc 取消';
        Exit(0);
      end;
    mkAppend:
      begin
        if FInEdit then
          FEdit := FEdit + UTF8EncodeToStr(AEv.Ch)
        else if FInFilter then
        begin
          FFilter := FFilter + UTF8EncodeToStr(AEv.Ch);
          FSel := 0;
        end;
        Exit(0);
      end;
    mkBackspace:
      begin
        { 按码点删（与追加侧 UTF8EncodeToStr 对称；字节删会切断 CJK） }
        if FInEdit then
          FEdit := MemoEraseLastChar(FEdit)
        else if FInFilter then
        begin
          FFilter := MemoEraseLastChar(FFilter);
          FSel := 0;
        end;
        Exit(0);
      end;
    mkConfirm:
      begin
        { 确认态 Enter = 执行删除；编辑态 Enter = 保存；列表态 Enter = 预览提示 }
        if FConfirm <> '' then
        begin
          LVis := VisibleRows;
          if (FSel < 0) or (FSel >= System.Length(LVis)) then
          begin
            FConfirm := '';
            Exit(0);
          end;
          LEntry := FEntries[LVis[FSel]];
          if LEntry.Id <> FConfirm then
          begin
            FConfirm := '';
            FNote := '选中已变，删除已取消';
            Exit(0);
          end;
          LOk := MemoStoreDeleteChecked(FHome, FKey, FConfirm, LEntry.Text,
            MemoHashHex(LEntry.Hash));
          if LOk then
            FNote := '已删除 ' + FConfirm
          else
            FNote := '删除被拒绝（内容已变）';
          FConfirm := '';
          Reload;
          Exit(0);
        end;
        if FInEdit then
        begin
          if FHome = '' then
          begin
            FNote := '无盘可用，无法保存';
            Exit(0);
          end;
          if MemoIsBlank(FEdit) then
          begin
            { NO_REPLY：空存入拒收，不落盘 }
            FNote := '空备忘不保存（NO_REPLY）';
            FInEdit := False;
            FEdit := '';
            Exit(0);
          end;
          if System.Length(FEdit) > kMemoMaxBytes then
          begin
            FNote := '超 64KB 上限，拒绝保存';
            Exit(0);
          end;
          { 配额：满表拒收新条（store 侧同判为后盾；此处给明确提示） }
          if System.Length(FEntries) >= kMemoMaxCount then
          begin
            FNote := '已达 ' + IntToStr(kMemoMaxCount) + ' 条上限，删后再存';
            Exit(0);
          end;
          LNow := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
          LTs := FormatDateTime('%Y%m%dT%H%M%S', DateTimeNow);
          LId := MemoIdNew(LTs, QWord(GetTickCount64 mod 1000000));
          LEntry.Id := LId;
          LEntry.CreatedAt := LNow;
          LEntry.UpdatedAt := LNow;
          LEntry.Text := FEdit;
          LEntry.TopicHint := MemoPreview(FEdit, 72);
          { 来源备注：当前会话自动盖章（归属仍是项目桶，仅检索维度）；
            FSessionId 已归一，非法即空不拒收正文 }
          LEntry.SessionRef := FSessionId;
          LEntry.Pinned := False;
          LEntry.Archived := False;
          LEntry.Hash := MemoHashOf(FEdit);
          LJson := MemoEntryToJson(LEntry);
          if MemoStoreSaveJson(FHome, FKey, LId, LJson) then
            FNote := '已保存 ' + LId
          else
            FNote := '保存失败';
          FInEdit := False;
          FEdit := '';
          Reload;
          Exit(0);
        end;
        { 列表态 Enter：无独立详情页，提示可用动作 }
        FNote := 'n 新建 · T 模板 · p 置顶 · a 归档 · d 删除 · / 过滤 · s 本会话';
        Exit(0);
      end;
    mkPin:
      begin
        LVis := VisibleRows;
        if (FSel < 0) or (FSel >= System.Length(LVis)) then
          Exit(0);
        LId := FEntries[LVis[FSel]].Id;
        if LId = '' then
          Exit(0);
        LOk := MemoStoreSetPinned(FHome, FKey, LId,
          not FEntries[LVis[FSel]].Pinned);
        if LOk then
          FNote := '置顶已切换'
        else
          FNote := '置顶失败';
        Reload;
        Exit(0);
      end;
    mkArchive:
      begin
        LVis := VisibleRows;
        if (FSel < 0) or (FSel >= System.Length(LVis)) then
          Exit(0);
        LId := FEntries[LVis[FSel]].Id;
        if LId = '' then
          Exit(0);
        LOk := MemoStoreSetArchived(FHome, FKey, LId,
          not FEntries[LVis[FSel]].Archived);
        if LOk then
          FNote := '归档已切换'
        else
          FNote := '归档失败';
        Reload;
        ClampSel;
        Exit(0);
      end;
    mkDelete:
      begin
        LVis := VisibleRows;
        if (FSel < 0) or (FSel >= System.Length(LVis)) then
          Exit(0);
        LId := FEntries[LVis[FSel]].Id;
        if LId = '' then
          Exit(0);
        { 二次确认：展示 hash 前 8 + 全文首行，回车执行 }
        FConfirm := LId;
        FNote := '删除 ' + LId + ' [' +
          System.Copy(MemoHashHex(FEntries[LVis[FSel]].Hash), 1, 8) +
          '] · Enter 确认 · Esc 取消';
        Exit(0);
      end;
    mkDeleteYes:
      begin
        { 确认态 y/Enter 与 mkConfirm 删除分支同效（键分类已合流） }
        if FConfirm = '' then
          Exit(0);
        LVis := VisibleRows;
        if (FSel < 0) or (FSel >= System.Length(LVis)) then
        begin
          FConfirm := '';
          Exit(0);
        end;
        LEntry := FEntries[LVis[FSel]];
        if LEntry.Id <> FConfirm then
        begin
          FConfirm := '';
          FNote := '选中已变，删除已取消';
          Exit(0);
        end;
        LOk := MemoStoreDeleteChecked(FHome, FKey, FConfirm, LEntry.Text,
          MemoHashHex(LEntry.Hash));
        if LOk then
          FNote := '已删除 ' + FConfirm
        else
          FNote := '删除被拒绝（内容已变）';
        FConfirm := '';
        Reload;
        Exit(0);
      end;
  end;
end;

procedure TMemoCtl.RenderOverlay(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LRows: TStringArray;
  LVis: TMemoIndexArray;
  I, LRow, LShow, LMaxVis, LAvail, LTop, LCur: Integer;
  LG: TModalGeom;
  LLine, LTitle, LHint: string;
  LSelIdx: Integer;
begin
  if not FOpen then
    Exit;
  { 行装配：标题 + 过滤行 + 本会话筛行 + 条目行（预览首行 +
    pin/archive/会话来源标记）+ 编辑缓冲行 + 提示行
    （modal 高度走 ModalGeom 单源钳制） }
  LRows := nil;
  LVis := VisibleRows;
  if Trim(FFilter) <> '' then
  begin
    System.SetLength(LRows, System.Length(LRows) + 1);
    LRows[System.High(LRows)] := '/ ' + FFilter;
  end;
  if MemoSessionOnly then
  begin
    System.SetLength(LRows, System.Length(LRows) + 1);
    LRows[System.High(LRows)] := '只看本会话 ' + FSessionId + ' · s 看全部';
  end;
  for I := 0 to System.High(LVis) do
  begin
    LLine := '';
    if FEntries[LVis[I]].Pinned then
      LLine := LLine + '▲ ';
    if FEntries[LVis[I]].Archived then
      LLine := LLine + '[归档] ';
    LLine := LLine + FEntries[LVis[I]].Id + ' ' +
      MemoPreview(FEntries[LVis[I]].Text, 64);
    if (FEntries[LVis[I]].SessionRef <> '') and
      (FEntries[LVis[I]].SessionRef <> FSessionId) then
      LLine := LLine + ' @' + FEntries[LVis[I]].SessionRef;
    if LLine = '' then
      LLine := '(空条目)';
    System.SetLength(LRows, System.Length(LRows) + 1);
    LRows[System.High(LRows)] := LLine;
  end;
  if System.Length(LVis) = 0 then
  begin
    { 空集恒给空态行（过滤零命中时过滤行 + 无匹配行并存，不过滤时单空态行） }
    System.SetLength(LRows, System.Length(LRows) + 1);
    LRows[System.High(LRows)] := EmptyText;
  end;
  { 编辑态附行：新建缓冲逐行（模板多行，逐行展开） }
  if FInEdit then
  begin
    System.SetLength(LRows, System.Length(LRows) + 1);
    LRows[System.High(LRows)] := '— 输入 —';
    LLine := FEdit;
    while Pos(#10, LLine) > 0 do
    begin
      System.SetLength(LRows, System.Length(LRows) + 1);
      LRows[System.High(LRows)] :=
        System.Copy(LLine, 1, Pos(#10, LLine) - 1);
      System.Delete(LLine, 1, Pos(#10, LLine));
    end;
    System.SetLength(LRows, System.Length(LRows) + 1);
    LRows[System.High(LRows)] := LLine + '▍';
  end;
  if FNote <> '' then
  begin
    System.SetLength(LRows, System.Length(LRows) + 1);
    LRows[System.High(LRows)] := FNote;
  end;
  { 外壳走 modal（review 同形；行帽按 scrollback 高钳制，滚动走 modal Track） }
  LAvail := Integer(ALayout.Scrollback.Height) - 6;
  if LAvail < 1 then
    LAvail := 1;
  if System.Length(LRows) < LAvail then
    LMaxVis := System.Length(LRows)
  else
    LMaxVis := LAvail;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 76, LMaxVis,
    System.Length(LRows));
  if FConfirm <> '' then
    LTitle := ' memo · 删除确认 '
  else if FInEdit then
    LTitle := ' memo · 新建 '
  else
    LTitle := ' memo (n 新建 / T 模板 / p 置顶 / a 归档 / d 删除 / / 过滤 / s 本会话 / esc 关) ';
  ModalRenderBox(ABuf, LG, LTitle, FTheme);
  LRow := LG.Y + 3;
  LShow := System.Length(LRows);
  if LShow > LG.ViewH then
    LShow := LG.ViewH;
  LCur := FSel;
  if LCur < 0 then
    LCur := 0;
  if LCur >= System.Length(LRows) then
    LCur := System.Length(LRows) - 1;
  LSelIdx := -1;
  if System.Length(LVis) > 0 then
  begin
    { 选中行映射：过滤行/会话筛行各占首行时偏移；滚动顶部按显示选中行算 }
    LSelIdx := FSel;
    if Trim(FFilter) <> '' then
      Inc(LSelIdx);
    if MemoSessionOnly then
      Inc(LSelIdx);
  end;
  if LSelIdx >= 0 then
    LCur := LSelIdx;
  LTop := ModalListTop(LCur, LShow, System.Length(LRows));
  for I := LTop to LTop + LShow - 1 do
  begin
    LHint := LRows[I];
    SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LHint, LG.ContentW,
      I = LSelIdx, False, FTheme);
    Inc(LRow);
  end;
  LHint := ' memo ';
  ModalRenderTrack(ABuf, LG, System.Length(LRows), LTop, FTheme);
  ModalRenderFooter(ABuf, LG, LHint, False, FTheme);
end;

end.
