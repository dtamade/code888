unit code888.tui.editor.ai.review;

{**
 * T7.1 L2 — AI 补丁审阅控制器（纯状态机，零 IO / 零 buffer / 零绘制）。
 *
 * 把 L1 的 `editor.ai.patch` 纯模型与既有 `tui.review` 逐 hunk 状态机接成
 * 用户可见闭环的中枢：命令面板/loop 只需 ① `Open(patch, baseText, version)`
 * ② 开态把键交给 `Key` ③ 决策时取 `Apply` 产出的新文本，经既有
 * `TEditorFile.ApplyText`（core ReplaceContent，单撤销步）落 buffer。
 *
 * 为什么独立成叶：`session.editor.pas` 是 FROZEN「只许减」档（6217L/229M），
 * 不能追加字段/方法；`TReviewCtl` 现有装配是 workspace git diff 专用
 * （`TWorkspaceDiffHunkArray`），硬塞 AI patch 会污染既有复核面。本叶由 loop
 * 持有、在 `FSession.Render` 之后叠画（复用 `ModalRenderBox` + 命令面板同款
 * 几何），`ApplyEvent` 之前拦键；零侵入、零回归面。
 *
 * 复用：`tui.review.TReviewState`（rkUp/rkDown/rkToggle/rkAccept/rkReject/
 * rkAbort + ReviewOpen/ReviewKey/ReviewRenderRows/ReviewCursorRow 全单源）、
 * `editor.ai.patch.EditorAiProposalParse/Apply`（解析/版本闸/事务应用）、
 * `editor.ai.context.EditorAiExtractPatch`（agent 回复 → patch 文本）。
 * 本叶不重写任何审阅/补丁/渲染算法。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.tui.event,
  code888.tui.review,
  code888.tui.editor.ai.patch,
  code888.tui.editor.diff.semantic;

const
  { T7.1 L2 / R3：页脚键位提示（与命令面板 ModalRenderFooter 同款单源）。
    Title 只放主题+hunk 数，键位交页脚——旧版把整串提示塞 56 列标题会被
    ModalRenderBox 裁掉，用户实际看不到 y/n/Esc。loop 渲染与门测共用此常量。 }
  kEditorAiReviewFooter =
    ' 空格=切换  y=应用  n=拒绝  Esc=中止 ';

type
  { 审阅结果：调用方据此决定是否落 buffer。 }
  TEditorAiReviewOutcome = (earIdle, earOpen, earApplied, earRejected,
    earAborted, earStale, earApplySet);

  { T7.4：审阅行内的语义（词级）高亮列。StartCol 为 0-based 显示列。 }
  TEditorSemanticSpan = record
    StartCol: Integer;
    Width: Integer;
  end;
  TEditorSemanticSpanArray = array of TEditorSemanticSpan;
  TEditorSemanticRow = record
    RowIndex: Integer;
    Spans: TEditorSemanticSpanArray;
  end;

  TEditorAiReviewCtl = class
  private
    FProposal: TEditorAiProposal;
    FSet: TEditorAiProposalSet;
    FIsSet: Boolean;
    FState: TReviewState;
    FSemanticRows: array of TEditorSemanticRow;
    FLastDecision: TReviewDecision;
    FSourceSessionId: string;
    FOutcome: TEditorAiReviewOutcome;
    FNewText: string;
    FReason: string;
    FApplied: Integer;
    { 审查（2026-11-30，editor 批次4 high）：**提案的文档身份**。
      旧实现只比 `BaseVersion`，而版本在每次开面/关面都归零 ⇒ 在文件 A
      打开审阅、切到文件 B（版本同样 0）按 y 会通过闸，用 A 的 BaseText
      算出「A 内容 + 补丁」整篇写进 B ⇒ **静默用 A 的内容覆盖 B**。 }
    FOpenPath: string;
    procedure BuildSemanticRows;
  public
    constructor Create;
    destructor Destroy; override;

    { 从 agent 回复原文建提案（内部走 ExtractPatch → ProposalParse）。
      失败（无 fenced patch / 畸形 / 多文件 / 版本为负等）→ False + FReason，
      面板保持关闭，调用方把 FReason 落页脚提示。 }
    { AOpenPath = 打开提案时**当前编辑器文件**的路径（身份的一部分）。
      审查（2026-11-30，editor 批次4 high）：旧签名不收路径，而提案里的
      `Path` 字段全仓只赋值从不读取 ⇒ 在文件 A 打开审阅、切到文件 B
      （版本同样归零）按 y 会用 A 的内容整篇覆盖 B。 }
    function Open(const AAgentText, ABaseText: string;
      ABaseVersion: Int64; const AOpenPath: string = ''): Boolean;

    { T7.1 多文件：APatchText 为已抽出的 unified diff；ABases 按 patch 目标
      路径提供基线（正文+版本+实际打开路径）。失败 fail-soft，面板保持关闭。 }
    function OpenMulti(const APatchText: string;
      const ABases: array of TEditorAiBaseFile; AProposalId: Int64;
      const ASourceSessionId: string): Boolean;

    procedure Close;

    { 开态键路。ACurrentVersion = 调用方当前 `FDocVersion`（不是提案里的
      快照），版本闸据此判「审阅期间用户又编辑过」。AKey 由
      EditorAiReviewKeyOf 从 TKeyEvent 映射。ADecided=True 表示本次键产出
      了关闭性决策，调用方应读 Outcome/NewText。 }
    { ACurrentPath = 调用方当前编辑器文件路径。与打开时的 AOpenPath 不一致
      ⇒ 直接判 stale（不做任何应用）。 }
    function Key(AKey: TReviewKey; ACurrentVersion: Int64;
      out ADecided: Boolean; const ACurrentPath: string = '';
      const ACurrentSessionId: string = ''): Boolean;

    function IsOpen: Boolean;
    function IsMultiFile: Boolean;
    function IsSetMode: Boolean;
    function ProposalSet: TEditorAiProposalSet;
    function FileCount: Integer;
    function FileAt(AIndex: Integer): TEditorAiFileProposal;
    function AcceptedForFile(AIndex: Integer): TEditorAiAcceptArray;
    function LastDecision: TReviewDecision;
    function SourceSessionId: string;
    function Outcome: TEditorAiReviewOutcome;
    function Reason: string;
    function NewText: string;
    function AppliedCount: Integer;
    function HunkCount: Integer;
    { T7.4 L3b：安全合并按 hunk 的缓冲区旧区间做冲突预选。
      越界返回 0 / 忽略（fail-soft）。 }
    function HunkOldStart(AIndex: Integer): Integer;
    function HunkOldCount(AIndex: Integer): Integer;
    procedure SetAccepted(AIndex: Integer; AValue: Boolean);
    function Rows: TStringArray;       { 复用 ReviewRenderRows（含 > [x]/[ ] 标） }
    function CursorRow: Integer;       { 复用 ReviewCursorRow（展平行下标） }
    function Title: string;
    { T7.4：语义高亮（词级）行内列；无改动返回 0/False。 }
    function SemanticSpanCount(ARow: Integer): Integer;
    function SemanticSpan(ARow, AIndex: Integer;
      out AStartCol, AWidth: Integer): Boolean;
  end;

{ TKeyEvent → TReviewKey 的纯映射（调用方在 ApplyEvent 前拦截用）。
  只认审阅面板需要的键，其余 = rkNone（不吞键，交回正常键路）。
  字符键：空格/Tab 切换、j/k 上下、y 应用、s 会话接受、n 拒绝；
  Esc/Enter 由方向键/字符键之外的 Code 处理。 }
function EditorAiReviewKeyOf(const AEv: TKeyEvent): TReviewKey;

implementation

uses
  nextpas.core.text.conv,          { IntToStr }
  nextpas.core.text.width,         { StringDisplayWidth }
  code888.tui.editor.ai.context;

const
  { T7.4：词级比较预算（t3code 同口径 1000 对）；超出后停止强调，不截行。 }
  kEditorSemanticMaxPairs = 1000;

procedure TEditorAiReviewCtl.BuildSemanticRows;
var
  LHunk, LI, LPair, LRow, LPairs: Integer;
  LDelLines, LAddLines: TStringArray;
  LDelRows, LAddRows: array of Integer;
  LOldRanges, LNewRanges: TEditorSemanticRangeArray;
  LRange: TEditorSemanticRange;
  LContent: string;
  LStartCol, LWidth: Integer;

  procedure AppendSpan(ARow, AStartCol, AWidth: Integer);
  var
    LN, LK: Integer;
  begin
    if (AWidth <= 0) or (ARow < 0) or (ARow >= kReviewMaxRows) then
      Exit;
    for LK := 0 to System.High(FSemanticRows) do
      if FSemanticRows[LK].RowIndex = ARow then
      begin
        LN := System.Length(FSemanticRows[LK].Spans);
        System.SetLength(FSemanticRows[LK].Spans, LN + 1);
        FSemanticRows[LK].Spans[LN].StartCol := AStartCol;
        FSemanticRows[LK].Spans[LN].Width := AWidth;
        Exit;
      end;
    LN := System.Length(FSemanticRows);
    System.SetLength(FSemanticRows, LN + 1);
    FSemanticRows[LN].RowIndex := ARow;
    System.SetLength(FSemanticRows[LN].Spans, 1);
    FSemanticRows[LN].Spans[0].StartCol := AStartCol;
    FSemanticRows[LN].Spans[0].Width := AWidth;
  end;

  procedure AppendSide(ARow: Integer; const AContent: string;
    const ARanges: TEditorSemanticRangeArray);
  var
    LK: Integer;
  begin
    for LK := 0 to System.High(ARanges) do
    begin
      LRange := ARanges[LK];
      LContent := System.Copy(AContent, LRange.StartByte, LRange.LenBytes);
      LWidth := Integer(StringDisplayWidth(LContent));
      LStartCol := 6 + EditorSemanticColumnOf(AContent, LRange.StartByte);
      AppendSpan(ARow, LStartCol, LWidth);
    end;
  end;

  procedure PairBuffers;
  var
    LK, LN: Integer;
    LOldContent, LNewContent: string;
  begin
    LN := System.Length(LDelLines);
    if System.Length(LAddLines) < LN then
      LN := System.Length(LAddLines);
    LK := 0;
    while (LK < LN) and (LPairs < kEditorSemanticMaxPairs) do
    begin
      LOldContent := System.Copy(LDelLines[LK], 2,
        System.Length(LDelLines[LK]));
      LNewContent := System.Copy(LAddLines[LK], 2,
        System.Length(LAddLines[LK]));
      if EditorSemanticWordRanges(LOldContent, LNewContent,
        LOldRanges, LNewRanges) then
      begin
        AppendSide(LDelRows[LK], LOldContent, LOldRanges);
        AppendSide(LAddRows[LK], LNewContent, LNewRanges);
      end;
      Inc(LK);
      Inc(LPairs);
    end;
    LDelLines := nil;
    LAddLines := nil;
    LDelRows := nil;
    LAddRows := nil;
  end;

begin
  FSemanticRows := nil;
  if not FState.Open then
    Exit;
  LPairs := 0;
  LRow := 0;
  for LHunk := 0 to System.High(FState.Hunks) do
  begin
    if LRow >= kReviewMaxRows then
      Break;
    Inc(LRow);                       { hunk header row }
    for LI := 0 to System.High(FState.Hunks[LHunk].Lines) do
    begin
      if LRow >= kReviewMaxRows then
        Break;
      if FState.Hunks[LHunk].Lines[LI] <> '' then
        case FState.Hunks[LHunk].Lines[LI][1] of
          '-':
            begin
              System.SetLength(LDelLines, System.Length(LDelLines) + 1);
              LDelLines[System.High(LDelLines)] :=
                FState.Hunks[LHunk].Lines[LI];
              System.SetLength(LDelRows, System.Length(LDelRows) + 1);
              LDelRows[System.High(LDelRows)] := LRow;
            end;
          '+':
            begin
              System.SetLength(LAddLines, System.Length(LAddLines) + 1);
              LAddLines[System.High(LAddLines)] :=
                FState.Hunks[LHunk].Lines[LI];
              System.SetLength(LAddRows, System.Length(LAddRows) + 1);
              LAddRows[System.High(LAddRows)] := LRow;
            end;
        else
          PairBuffers;
        end;
      Inc(LRow);
    end;
    PairBuffers;
  end;
end;

constructor TEditorAiReviewCtl.Create;
begin
  inherited Create;
  FState := EmptyReviewState;
  FOutcome := earIdle;
  FNewText := '';
  FReason := '';
  FApplied := 0;
  FIsSet := False;
  FLastDecision := rdNone;
  FSourceSessionId := '';
end;

destructor TEditorAiReviewCtl.Destroy;
begin
  Close;
  inherited Destroy;
end;

procedure TEditorAiReviewCtl.Close;
begin
  FOpenPath := '';
  FSourceSessionId := '';
  FIsSet := False;
  FSet.Files := nil;
  FSet.Count := 0;
  FLastDecision := rdNone;
  FSemanticRows := nil;
  ReviewClose(FState);
  FProposal.Hunks := nil;
  FProposal.Count := 0;
  FNewText := '';
  FReason := '';
  FApplied := 0;
end;

function TEditorAiReviewCtl.Open(const AAgentText, ABaseText: string;
  ABaseVersion: Int64; const AOpenPath: string): Boolean;
var
  LPatch, LErr: string;
  LHidden: Integer;
begin
  Close;
  FOutcome := earIdle;
  FOpenPath := AOpenPath;
  FIsSet := False;
  Result := False;
  if not EditorAiExtractPatch(AAgentText, LPatch) then
  begin
    FReason := 'agent 回复里没有可审阅的补丁代码块';
    Exit;
  end;
  if not EditorAiProposalParse(LPatch, ABaseText, ABaseVersion,
    FProposal, LErr) then
  begin
    FReason := LErr;
    Exit;
  end;
  { 默认全部选中：Enter/接受即整单应用；用户可逐 hunk 反选。 }
  ReviewOpen(FState, FProposal.Hunks, True);
  { 审查（2026-11-30，editor 批次4 medium）：**放不进渲染预算就拒绝打开**。
    `ReviewRenderRows` 在 kReviewMaxRows（400 行）处静默截断，超帽的 hunk
    既不渲染、光标也到不了（`ReviewCursorRow` 返回 -1 被钳成 0），但它们
    **仍保持 accepted** ⇒ 用户看完前 ~100 个 hunk 按 y，`Key` 会用全量
    `FState.Accepted` 把**从未看过的 hunk 一并写进 buffer**——静默应用未审阅的
    AI 改动。
    修法：fail-closed 拒绝打开 + 具名原因（让调用方提示用户拆分补丁），
    而不是部分应用或静默丢 hunk。 }
  if ReviewHiddenHunkCount(FState) > 0 then
  begin
    LHidden := ReviewHiddenHunkCount(FState);
    Close;
    FReason := '补丁过大（' + IntToStr(LHidden) + ' 个 hunk 超出审阅面板 ' +
      IntToStr(kReviewMaxRows) + ' 行渲染预算，无法逐条审阅），' +
      '请让 agent 拆分后重新提交';
    Exit;
  end;
  BuildSemanticRows;
  FOutcome := earOpen;
  Result := True;
end;

function TEditorAiReviewCtl.OpenMulti(const APatchText: string;
  const ABases: array of TEditorAiBaseFile; AProposalId: Int64;
  const ASourceSessionId: string): Boolean;
var
  LFlat: TReviewHunkArray;
  LErr: string;
  LI, LJ, LTotal, LOff, LHidden: Integer;
begin
  Close;
  FOutcome := earIdle;
  FIsSet := True;
  Result := False;
  if not EditorAiProposalSetParse(APatchText, ABases, AProposalId,
    ASourceSessionId, FSet, LErr) then
  begin
    FReason := LErr;
    Exit;
  end;
  LTotal := EditorAiSetHunkCount(FSet);
  System.SetLength(LFlat, LTotal);
  LOff := 0;
  for LI := 0 to FSet.Count - 1 do
    for LJ := 0 to FSet.Files[LI].Count - 1 do
    begin
      LFlat[LOff] := FSet.Files[LI].Hunks[LJ];
      Inc(LOff);
    end;
  ReviewOpen(FState, LFlat, True);
  if ReviewHiddenHunkCount(FState) > 0 then
  begin
    LHidden := ReviewHiddenHunkCount(FState);
    Close;
    FReason := '补丁过大（' + IntToStr(LHidden) + ' 个 hunk 超出审阅面板 ' +
      IntToStr(kReviewMaxRows) + ' 行渲染预算，无法逐条审阅），' +
      '请让 agent 拆分后重新提交';
    Exit;
  end;
  FSourceSessionId := ASourceSessionId;
  BuildSemanticRows;
  FOutcome := earOpen;
  Result := True;
end;

function TEditorAiReviewCtl.Key(AKey: TReviewKey; ACurrentVersion: Int64;
  out ADecided: Boolean; const ACurrentPath: string;
  const ACurrentSessionId: string): Boolean;
var
  LAccepted: TEditorAiAcceptArray;
  LChanged, LOk: Boolean;
  LOldPath: string;
  LRows: Integer;
  LI: Integer;
begin
  ADecided := False;
  Result := False;
  if (not FState.Open) or (AKey = rkNone) then
    Exit;
  { 多 agent 安全：提案来源会话与当前会话不一致 ⇒ stale，绝不跨会话应用。 }
  if (FSourceSessionId <> '') and (ACurrentSessionId <> '') and
    (FSourceSessionId <> ACurrentSessionId) then
  begin
    LOldPath := FSourceSessionId;
    Close;
    FOutcome := earStale;
    FReason := '会话已切换（提案来自 ' + LOldPath + '），请重新生成补丁';
    ADecided := True;
    Result := True;
    Exit;
  end;
  { 只要开态且键被识别就吞键：ReviewKey 的返回仅表示「产出关闭性决策」，
    非决策键（rkToggle/rkUp/rkDown）返回 False 但已被面板消费，绝不能
    交回正常键路（否则空格会在正文里插字）。 }
  { 审查（2026-11-30，editor 批次4 high）：**文档身份闸先于一切**。
    提案是在某个文件上生成的；若当前编辑器已换到别的文件（或关面重开），
    即使版本号恰好相同（每次开面都归零）也绝不能应用——否则会用提案里
    `BaseText`（文件 A 的全文）算出「A + 补丁」整篇写进文件 B。
    路径不一致 ⇒ 直接判 stale，不做任何应用。多文件审阅跨文件，跳过此闸，
    由逐文件 BaseText/BaseVersion 预检兜底。 }
  if (not FIsSet) and (FOpenPath <> '') and (ACurrentPath <> '') and
    (FOpenPath <> ACurrentPath) then
  begin
    LOldPath := FOpenPath;
    Close;                       { Close 会清 FReason，故先存后写 }
    FOutcome := earStale;
    FReason := '文档已切换（提案针对 ' + LOldPath + '），请重新生成补丁';
    ADecided := True;
    Result := True;      { 键已被面板消费，绝不回落到正常键路 }
    Exit;
  end;
  Result := True;
  ReviewKey(FState, AKey);
  if FState.Decision = rdNone then
    Exit;
  ADecided := True;
  FLastDecision := FState.Decision;
  if FIsSet then
  begin
    { 多文件：接受只发 earApplySet，由 loop 按逐文件当前正文/版本预检并
      经各 buffer 的 ApplyText 落盘（每文件单撤销步）；拒绝/中止零改动。 }
    case FState.Decision of
      rdAccept, rdSessionAccept:
        FOutcome := earApplySet;
      rdReject:
        begin
          FOutcome := earRejected;
          FReason := '已拒绝补丁，原文保持不变';
        end;
      rdAbort:
        begin
          FOutcome := earAborted;
          FReason := '已中止审阅';
        end;
    else
      FOutcome := earRejected;
      FReason := '未知审阅决策，已按拒绝处理';
    end;
    ReviewClose(FState);
    Exit;
  end;
  { 非应用路径也必须把原文交回：调用方统一用 NewText 落 buffer，
    空串会被误当成「清空文档」。 }
  FNewText := FProposal.BaseText;
  FApplied := 0;
  case FState.Decision of
    rdAccept, rdSessionAccept:
      begin
        System.SetLength(LAccepted, FProposal.Count);
        for LI := 0 to FProposal.Count - 1 do
          LAccepted[LI] := (LI < System.Length(FState.Accepted)) and
            FState.Accepted[LI];
        LOk := EditorAiProposalApply(FProposal, LAccepted,
          ACurrentVersion, FNewText, FApplied, LChanged, FReason);
        if not LOk then
        begin
          if System.Pos('文档已变更', FReason) > 0 then
            FOutcome := earStale
          else
            FOutcome := earRejected;
        end
        else if (FApplied = 0) or (not LChanged) then
          FOutcome := earRejected     { 全拒绝 / 零改动 = 不落 buffer }
        else
          FOutcome := earApplied;
      end;
    rdReject:
      begin
        FOutcome := earRejected;
        FReason := '已拒绝补丁，原文保持不变';
      end;
    rdAbort:
      begin
        FOutcome := earAborted;
        FReason := '已中止审阅';
      end;
  else
    { 未来新增 TReviewDecision 成员：fail-closed 当拒绝，不静默应用。 }
    FOutcome := earRejected;
    FReason := '未知审阅决策，已按拒绝处理';
  end;
  ReviewClose(FState);
end;

function TEditorAiReviewCtl.IsOpen: Boolean;
begin
  Result := FState.Open;
end;

function TEditorAiReviewCtl.IsMultiFile: Boolean;
begin
  Result := FIsSet and (FSet.Count > 1);
end;

function TEditorAiReviewCtl.IsSetMode: Boolean;
begin
  Result := FIsSet;
end;

function TEditorAiReviewCtl.ProposalSet: TEditorAiProposalSet;
begin
  Result := FSet;
end;

function TEditorAiReviewCtl.FileCount: Integer;
begin
  if FIsSet then
    Result := FSet.Count
  else if FProposal.Count > 0 then
    Result := 1
  else
    Result := 0;
end;

function TEditorAiReviewCtl.FileAt(AIndex: Integer): TEditorAiFileProposal;
begin
  if FIsSet and (AIndex >= 0) and (AIndex < FSet.Count) then
    Exit(FSet.Files[AIndex]);
  Result.ProposalId := 0;
  Result.SourceSessionId := '';
  Result.Path := '';
  Result.ResolvedPath := '';
  Result.BaseVersion := 0;
  Result.BaseText := '';
  Result.Hunks := nil;
  Result.Count := 0;
  Result.IsCreate := False;
  Result.IsDelete := False;
end;

function TEditorAiReviewCtl.AcceptedForFile(
  AIndex: Integer): TEditorAiAcceptArray;
var
  LOffset, LI, LHunk: Integer;
begin
  Result := nil;
  if (not FIsSet) or (AIndex < 0) or (AIndex >= FSet.Count) then
    Exit;
  LOffset := 0;
  for LI := 0 to AIndex - 1 do
    Inc(LOffset, FSet.Files[LI].Count);
  System.SetLength(Result, FSet.Files[AIndex].Count);
  for LHunk := 0 to FSet.Files[AIndex].Count - 1 do
    Result[LHunk] := ((LOffset + LHunk) < System.Length(FState.Accepted)) and
      FState.Accepted[LOffset + LHunk];
end;

function TEditorAiReviewCtl.LastDecision: TReviewDecision;
begin
  Result := FLastDecision;
end;

function TEditorAiReviewCtl.SourceSessionId: string;
begin
  Result := FSourceSessionId;
end;

function TEditorAiReviewCtl.Outcome: TEditorAiReviewOutcome;
begin
  Result := FOutcome;
end;

function TEditorAiReviewCtl.Reason: string;
begin
  Result := FReason;
end;

function TEditorAiReviewCtl.NewText: string;
begin
  Result := FNewText;
end;

function TEditorAiReviewCtl.AppliedCount: Integer;
begin
  Result := FApplied;
end;

function TEditorAiReviewCtl.HunkCount: Integer;
begin
  if FIsSet then
    Result := EditorAiSetHunkCount(FSet)
  else
    Result := FProposal.Count;
end;

function TEditorAiReviewCtl.HunkOldStart(AIndex: Integer): Integer;
begin
  if (AIndex < 0) or (AIndex >= FProposal.Count) then
    Exit(0);
  Result := FProposal.Hunks[AIndex].OldStart;
end;

function TEditorAiReviewCtl.HunkOldCount(AIndex: Integer): Integer;
begin
  if (AIndex < 0) or (AIndex >= FProposal.Count) then
    Exit(0);
  Result := FProposal.Hunks[AIndex].OldCount;
end;

procedure TEditorAiReviewCtl.SetAccepted(AIndex: Integer; AValue: Boolean);
begin
  if (AIndex < 0) or (AIndex >= FProposal.Count) then
    Exit;
  if AIndex >= System.Length(FState.Accepted) then
    Exit;
  FState.Accepted[AIndex] := AValue;
end;

function TEditorAiReviewCtl.Rows: TStringArray;
begin
  Result := ReviewRenderRows(FState);
end;

function TEditorAiReviewCtl.CursorRow: Integer;
begin
  Result := ReviewCursorRow(FState);
end;

function TEditorAiReviewCtl.SemanticSpanCount(ARow: Integer): Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.High(FSemanticRows) do
    if FSemanticRows[LI].RowIndex = ARow then
      Exit(System.Length(FSemanticRows[LI].Spans));
  Result := 0;
end;

function TEditorAiReviewCtl.SemanticSpan(ARow, AIndex: Integer;
  out AStartCol, AWidth: Integer): Boolean;
var
  LI: Integer;
begin
  AStartCol := 0;
  AWidth := 0;
  Result := False;
  for LI := 0 to System.High(FSemanticRows) do
    if FSemanticRows[LI].RowIndex = ARow then
    begin
      if (AIndex < 0) or (AIndex >= System.Length(FSemanticRows[LI].Spans)) then
        Exit;
      AStartCol := FSemanticRows[LI].Spans[AIndex].StartCol;
      AWidth := FSemanticRows[LI].Spans[AIndex].Width;
      Exit(True);
    end;
end;

function TEditorAiReviewCtl.Title: string;
begin
  { R3：短主题（56 列盒内不被裁）；键位提示由 loop 经 ModalRenderFooter
    单源画在页脚，与命令面板/审批面板同一口径。 }
  if FIsSet and (FSet.Count > 1) then
    Result := ' 补丁审阅 · ' + IntToStr(FSet.Count) + ' 文件 · ' +
      IntToStr(EditorAiSetHunkCount(FSet)) + ' hunk'
  else
    Result := ' 补丁审阅 · ' + IntToStr(HunkCount) + ' hunk';
end;

function EditorAiReviewKeyOf(const AEv: TKeyEvent): TReviewKey;
begin
  Result := rkNone;
  { 审查（2026-11-30，editor 批次4 medium）：**修饰键必须先排除**。
    旧实现不判 Modifiers，而字符映射含 's'/'y' ⇒ 面板开态按 **Ctrl+S**
    （编辑器里是保存）会命中 `Ord('s')` 变 rkSessionAccept，直接把补丁写进
    buffer——**保存意图丢失、且静默改了文件**；Ctrl+Y（重做）同样变 rkAccept，
    Ctrl+N 变 rkReject。带修饰键的键一律不吞（交回正常键路）。
    另补 kcTab：本单元注释与页脚都承诺「空格/Tab 切换」，而旧实现只有
    Ord(#9) 走 kcChar 分支——多数终端把 Tab 报成 kcTab，于是 Tab 漏进正文
    并推高 FDocVersion，手中提案立刻变 stale。 }
  if AEv.Modifiers <> [] then
    Exit;
  case AEv.Code of
    kcUp:    Result := rkUp;
    kcDown:  Result := rkDown;
    kcEsc:   Result := rkAbort;
    kcEnter: Result := rkAccept;
    kcTab:   Result := rkToggle;
    kcChar:
      { TKeyEvent.Ch 是 UCS-4 码点（nextpas.core.tui.event 注释明确），与框架内
        findbar/navkey/editor 一致用精确码点比较。禁止 Chr(AEv.Ch and $FF)：
        低 8 位截断会让 U+0179 'Ź'（= 'y'）误触发「应用补丁」改写 buffer。
        非 ASCII 码点一律 rkNone（不吞键、交回正常键路）。 }
      case AEv.Ch of
        Ord(' '), Ord(#9):     Result := rkToggle;
        Ord('j'), Ord('J'):    Result := rkDown;
        Ord('k'), Ord('K'):    Result := rkUp;
        Ord('y'), Ord('Y'):    Result := rkAccept;
        Ord('s'), Ord('S'):    Result := rkSessionAccept;
        Ord('n'), Ord('N'):    Result := rkReject;
      end;
  else
    Result := rkNone;   { 其它键不吞，交回正常键路 }
  end;
end;

end.
