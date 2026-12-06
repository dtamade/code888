unit code888.tui.editor.ai.patch;

{**
 * T7.1 L1 — agent 补丁审阅的纯模型叶（零 IO / 零线程 / 零 UI / 零 buffer）。
 *
 * 「差的地方」= 选中代码问 agent 之后，回复只进会话、回不到编辑器。本单元
 * 把 agent 产出的 unified diff 变成「可逐 hunk 接受/拒绝、可版本校验、可
 * 事务应用」的提案，供页控接已有审阅面与编辑 buffer；不碰进程、不碰盘。
 *
 * 高复用（全局规则 §8，刻意不造第二套）：
 *   · unified diff 解析/应用 = `code888.tools.patch.ParseUnifiedPatch` /
 *     `ApplyPatchToLines` / `SplitPatchText` / `JoinPatchLines`（含 CRLF/CR/无
 *     尾换行保真），本单元只做「形状适配 + 逐 hunk 筛选」，零 patch 算法副本；
 *   · 逐 hunk 接受/拒绝/全部接受/渲染行/身份复键 = `code888.tui.review`
 *     的 `TReviewHunkArray` + `TReviewState` 状态机，本单元产出的 Hunks 可
 *     直接 `ReviewOpen`，不另写审阅状态；
 *   · 应用结果 = 新文本串，由调用方经既有 `TEditorCommandBase.ApplyText`
 *     （core `ReplaceContent`，单撤销步）落 buffer，本层不重复写漏斗。
 *
 * 纪律：
 *   · 畸形 patch / 空 hunk / 路径缺席 → False 且出参清空（fail-soft）；
 *   · BaseVersion 不匹配（提案解析后用户又编辑过）→ 整单拒绝，不半应用；
 *   · 多文件提案按 patch 顺序入集；同路径由 `editor.ai.queue` 串行，
 *     异路径独立预检/应用；每文件各自单撤销步；
 *   · 零 accepted hunk → 返回原文且 Ok（用户全拒绝 = 零改动，不产空撤销步）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  code888.tools.patch,
  code888.tui.review;

const
  { T7.1 L2：命令面板/loop 分派共用的字面量单源（与 LSP 命令名同形）。 }
  kEditorCmdAiPatch = '/editor.aiPatch';
  { 多文件提案帽：单次审阅最多文件数；工具层自身帽 32。 }
  kEditorAiPatchMaxFiles = 16;
  { 单提案 hunk 帽：1000 行 patch 渲染 ≤2 帧的口径上界。 }
  kEditorAiPatchMaxHunks = 256;

type
  { 逐 hunk 接受位（与 Hunks 等长；开放数组入参接受本数组）。 }
  TEditorAiAcceptArray = array of Boolean;

  { 一条补丁提案。Hunks 是 `tui.review` 的直接消费形状；BaseVersion 是
    `session.editor.FDocVersion` 快照（打开/关闭归零、每次真实编辑 +1）。 }
  TEditorAiProposal = record
    ProposalId: Int64;
    SourceSessionId: string;  { 多 agent 来源；同文件串行、异文件并行 }
    Path: string;             { 目标文件（相对/绝对由调用方比对，本层不解析） }
    BaseVersion: Int64;       { 提案生成时的文档版本 }
    BaseText: string;         { 提案生成时的全文快照（用于 apply 精确匹配） }
    Hunks: TReviewHunkArray;  { 逐 hunk 差异（含文件对/起止/前缀行） }
    Count: Integer;
    IsCreate: Boolean;
    IsDelete: Boolean;
  end;

  { 多文件基线：Path = patch 中的目标路径；ResolvedPath = 实际打开/读盘用的
    路径（相对/绝对差异由 loop 归一，本层只做精确匹配）。 }
  TEditorAiBaseFile = record
    Path: string;
    ResolvedPath: string;
    Text: string;
    Version: Int64;
  end;
  TEditorAiBaseFileArray = array of TEditorAiBaseFile;

  { 多文件提案中的单个文件条目。Path 保留 patch 路径用于展示，
    ResolvedPath 用于打开/应用；SourceSessionId 逐文件落账。 }
  TEditorAiFileProposal = record
    ProposalId: Int64;
    SourceSessionId: string;
    Path: string;
    ResolvedPath: string;
    BaseVersion: Int64;
    BaseText: string;
    Hunks: TReviewHunkArray;
    Count: Integer;
    IsCreate: Boolean;
    IsDelete: Boolean;
  end;
  TEditorAiFileProposalArray = array of TEditorAiFileProposal;

  TEditorAiProposalSet = record
    ProposalId: Int64;
    SourceSessionId: string;
    Files: TEditorAiFileProposalArray;
    Count: Integer;
  end;

  { 逐文件应用结果。Ok=False 的 Reason 可直接展示；Changed=False 表示该文件
    零 accepted hunk（NewText = 当前正文）。 }
  TEditorAiFileApply = record
    Path: string;
    ResolvedPath: string;
    Ok: Boolean;
    Applied: Integer;
    Changed: Boolean;
    NewText: string;
    Reason: string;
  end;
  TEditorAiFileApplyArray = array of TEditorAiFileApply;

  { 解析结果。Reason 为可展示的失败原因（'' = 成功）。 }
function EditorAiProposalParse(const APatchText, ABaseText: string;
  ABaseVersion: Int64; out AProposal: TEditorAiProposal;
  out AReason: string): Boolean;

{ 带提案身份的单文件解析（T7.1：ProposalId + SourceSessionId）。 }
function EditorAiProposalParseEx(const APatchText, ABaseText: string;
  ABaseVersion: Int64; AProposalId: Int64; const ASourceSessionId: string;
  out AProposal: TEditorAiProposal; out AReason: string): Boolean;

{ 多文件解析：每个 patch 文件须在 ABases 中有精确 Path 基线；缺基线/
  重复路径之外的结构错误一律 fail-soft。 }
function EditorAiProposalSetParse(const APatchText: string;
  const ABases: array of TEditorAiBaseFile; AProposalId: Int64;
  const ASourceSessionId: string; out ASet: TEditorAiProposalSet;
  out AReason: string): Boolean;

{ 应用：AAccepted[i] 为 True 的 hunk 才纳入。ACurrentVersion 与
  AProposal.BaseVersion 不等 → 整单拒绝（'版本已变更，请重新生成补丁'）。
  AChanged=False 表示零 hunk 被接受（ANewText = ABaseText，调用方不落撤销步）。
  AApplied 返回实际应用的 hunk 数。 }
function EditorAiProposalApply(const AProposal: TEditorAiProposal;
  const AAccepted: array of Boolean; ACurrentVersion: Int64;
  out ANewText: string; out AApplied: Integer; out AChanged: Boolean;
  out AReason: string): Boolean;

{ 多文件应用：ACurrentTexts/ACurrentVersions 与 ASet.Files 等长。逐文件
  预检「当前正文 = BaseText ∧ 版本 = BaseVersion」后应用；同路径条目由
  队列串行，异路径独立。返回 False = 至少一个 accepted 文件失败（AResults
  仍逐文件填好，调用方据 Ok 决定是否整体提交）。AResultReason = 首个失败原因。 }
function EditorAiProposalSetApply(const ASet: TEditorAiProposalSet;
  const AAccepted: array of Boolean; const ACurrentTexts: array of string;
  const ACurrentVersions: array of Int64;
  out AResults: TEditorAiFileApplyArray; out AReason: string): Boolean;

{ 便捷：生成全 True / 全 False 的接受位（与 Hunks 等长）。 }
function EditorAiAcceptAll(AProposal: TEditorAiProposal): TEditorAiAcceptArray;
function EditorAiAcceptNone(AProposal: TEditorAiProposal): TEditorAiAcceptArray;

function EditorAiSetFileCount(const ASet: TEditorAiProposalSet): Integer;
function EditorAiSetHunkCount(const ASet: TEditorAiProposalSet): Integer;
function EditorAiSetAcceptAll(const ASet: TEditorAiProposalSet):
  TEditorAiAcceptArray;

implementation

uses
  nextpas.core.text.conv,   { IntToStr }
  code888.tui.editor.ai.queue;

procedure ResetProposal(out AP: TEditorAiProposal);
begin
  AP.ProposalId := 0;
  AP.SourceSessionId := '';
  AP.Path := '';
  AP.BaseVersion := 0;
  AP.BaseText := '';
  AP.Hunks := nil;
  AP.Count := 0;
  AP.IsCreate := False;
  AP.IsDelete := False;
end;

procedure ResetFileProposal(out AP: TEditorAiFileProposal);
begin
  AP.ProposalId := 0;
  AP.SourceSessionId := '';
  AP.Path := '';
  AP.ResolvedPath := '';
  AP.BaseVersion := 0;
  AP.BaseText := '';
  AP.Hunks := nil;
  AP.Count := 0;
  AP.IsCreate := False;
  AP.IsDelete := False;
end;

procedure ResetProposalSet(out ASet: TEditorAiProposalSet);
begin
  ASet.ProposalId := 0;
  ASet.SourceSessionId := '';
  ASet.Files := nil;
  ASet.Count := 0;
end;

{ 把 tools.patch 的单文件形状适配成审阅 hunk（不复制 patch 算法）。 }
procedure FillFileHunks(const AFile: TPatchFile;
  out AHunks: TReviewHunkArray; out ACount: Integer);
var
  LI, LJ: Integer;
  LHeader: string;
begin
  ACount := System.Length(AFile.Hunks);
  System.SetLength(AHunks, ACount);
  for LI := 0 to ACount - 1 do
  begin
    AHunks[LI].FileOld := AFile.OldPath;
    AHunks[LI].FileNew := AFile.NewPath;
    AHunks[LI].OldStart := AFile.Hunks[LI].OldStart;
    AHunks[LI].OldCount := AFile.Hunks[LI].OldCount;
    AHunks[LI].NewStart := AFile.Hunks[LI].NewStart;
    AHunks[LI].NewCount := AFile.Hunks[LI].NewCount;
    { @@ 头由 tools.patch 的起止/计数机械重建（与 ReviewRenderRows 同形），
      不解析原始行；Header 只用于展示，丢失不影响身份（ReviewHunkId 只用
      文件对 + 起止/计数）。 }
    LHeader := '@@ -' + IntToStr(AFile.Hunks[LI].OldStart) + ',' +
      IntToStr(AFile.Hunks[LI].OldCount) + ' +' +
      IntToStr(AFile.Hunks[LI].NewStart) + ',' +
      IntToStr(AFile.Hunks[LI].NewCount) + ' @@';
    AHunks[LI].Header := LHeader;
    System.SetLength(AHunks[LI].Lines,
      System.Length(AFile.Hunks[LI].Lines));
    for LJ := 0 to System.Length(AFile.Hunks[LI].Lines) - 1 do
      AHunks[LI].Lines[LJ] := AFile.Hunks[LI].Lines[LJ];
  end;
end;

function BaseIndex(const ABases: array of TEditorAiBaseFile;
  const APath: string): Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.High(ABases) do
    if ABases[LI].Path = APath then
      Exit(LI);
  Result := -1;
end;

function EditorAiProposalParse(const APatchText, ABaseText: string;
  ABaseVersion: Int64; out AProposal: TEditorAiProposal;
  out AReason: string): Boolean;
begin
  Result := EditorAiProposalParseEx(APatchText, ABaseText, ABaseVersion, 0,
    '', AProposal, AReason);
end;

function EditorAiProposalParseEx(const APatchText, ABaseText: string;
  ABaseVersion: Int64; AProposalId: Int64; const ASourceSessionId: string;
  out AProposal: TEditorAiProposal; out AReason: string): Boolean;
var
  LFiles: TPatchFileArray;
  LFile: TPatchFile;
  LErr: string;
  LI: Integer;
  LCount: Integer;
  LHunks: TReviewHunkArray;
begin
  ResetProposal(AProposal);
  AReason := '';
  Result := False;
  if (APatchText = '') or (Trim(APatchText) = '') then
  begin
    AReason := '空补丁';
    Exit;
  end;
  if not ParseUnifiedPatch(APatchText, LFiles, LErr) then
  begin
    AReason := LErr;
    Exit;
  end;
  if System.Length(LFiles) = 0 then
  begin
    AReason := '补丁无文件头';
    Exit;
  end;
  if System.Length(LFiles) > 1 then
  begin
    AReason := '多文件补丁请使用多文件审阅';
    Exit;
  end;
  LFile := LFiles[0];
  if System.Length(LFile.Hunks) = 0 then
  begin
    AReason := '补丁无 hunk';
    Exit;
  end;
  if System.Length(LFile.Hunks) > kEditorAiPatchMaxHunks then
  begin
    AReason := 'hunk 过多（>' + IntToStr(kEditorAiPatchMaxHunks) + '）';
    Exit;
  end;
  if LFile.IsDelete then
    AProposal.Path := LFile.OldPath
  else
    AProposal.Path := LFile.NewPath;
  if AProposal.Path = '' then
  begin
    AReason := '补丁缺少目标路径';
    Exit;
  end;
  AProposal.ProposalId := AProposalId;
  AProposal.SourceSessionId := ASourceSessionId;
  AProposal.IsCreate := LFile.IsCreate;
  AProposal.IsDelete := LFile.IsDelete;
  AProposal.BaseVersion := ABaseVersion;
  AProposal.BaseText := ABaseText;
  FillFileHunks(LFile, LHunks, LCount);
  AProposal.Hunks := LHunks;
  AProposal.Count := LCount;
  Result := True;
end;

function EditorAiProposalSetParse(const APatchText: string;
  const ABases: array of TEditorAiBaseFile; AProposalId: Int64;
  const ASourceSessionId: string; out ASet: TEditorAiProposalSet;
  out AReason: string): Boolean;
var
  LFiles: TPatchFileArray;
  LFile: TPatchFile;
  LErr, LPath: string;
  LI, LBase, LTotal: Integer;
begin
  ResetProposalSet(ASet);
  AReason := '';
  Result := False;
  if (APatchText = '') or (Trim(APatchText) = '') then
  begin
    AReason := '空补丁';
    Exit;
  end;
  if not ParseUnifiedPatch(APatchText, LFiles, LErr) then
  begin
    AReason := LErr;
    Exit;
  end;
  if System.Length(LFiles) = 0 then
  begin
    AReason := '补丁无文件头';
    Exit;
  end;
  if System.Length(LFiles) > kEditorAiPatchMaxFiles then
  begin
    AReason := '文件过多（>' + IntToStr(kEditorAiPatchMaxFiles) + '）';
    Exit;
  end;
  LTotal := 0;
  for LI := 0 to System.High(LFiles) do
    Inc(LTotal, System.Length(LFiles[LI].Hunks));
  if LTotal = 0 then
  begin
    AReason := '补丁无 hunk';
    Exit;
  end;
  if LTotal > kEditorAiPatchMaxHunks then
  begin
    AReason := 'hunk 过多（>' + IntToStr(kEditorAiPatchMaxHunks) + '）';
    Exit;
  end;
  ASet.ProposalId := AProposalId;
  ASet.SourceSessionId := ASourceSessionId;
  System.SetLength(ASet.Files, System.Length(LFiles));
  for LI := 0 to System.High(LFiles) do
  begin
    LFile := LFiles[LI];
    if LFile.IsDelete then
      LPath := LFile.OldPath
    else
      LPath := LFile.NewPath;
    if LPath = '' then
    begin
      AReason := '补丁缺少目标路径';
      ResetProposalSet(ASet);
      Exit;
    end;
    LBase := BaseIndex(ABases, LPath);
    if LBase < 0 then
    begin
      AReason := '补丁目标缺少基线（' + LPath + '），请先打开或读取该文件';
      ResetProposalSet(ASet);
      Exit;
    end;
    ResetFileProposal(ASet.Files[LI]);
    ASet.Files[LI].ProposalId := AProposalId;
    ASet.Files[LI].SourceSessionId := ASourceSessionId;
    ASet.Files[LI].Path := LPath;
    ASet.Files[LI].ResolvedPath := ABases[LBase].ResolvedPath;
    if ASet.Files[LI].ResolvedPath = '' then
      ASet.Files[LI].ResolvedPath := LPath;
    ASet.Files[LI].BaseVersion := ABases[LBase].Version;
    ASet.Files[LI].BaseText := ABases[LBase].Text;
    ASet.Files[LI].IsCreate := LFile.IsCreate;
    ASet.Files[LI].IsDelete := LFile.IsDelete;
    FillFileHunks(LFile, ASet.Files[LI].Hunks, ASet.Files[LI].Count);
  end;
  ASet.Count := System.Length(ASet.Files);
  Result := ASet.Count > 0;
end;

function EditorAiProposalApply(const AProposal: TEditorAiProposal;
  const AAccepted: array of Boolean; ACurrentVersion: Int64;
  out ANewText: string; out AApplied: Integer; out AChanged: Boolean;
  out AReason: string): Boolean;
var
  LSel: TPatchFile;
  LOrig, LNew: TStringArray;
  LEndsNL, LNewEndsNL: Boolean;
  LEOL: string;
  LErr: string;
  LI, LJ, LH: Integer;
  LAny: Boolean;
begin
  ANewText := AProposal.BaseText;
  AApplied := 0;
  AChanged := False;
  AReason := '';
  Result := False;
  if AProposal.Count <= 0 then
  begin
    AReason := '提案为空';
    Exit;
  end;
  { 版本闸先于一切：提案解析后文档被编辑过，旧行号/上下文已不可信。 }
  if ACurrentVersion <> AProposal.BaseVersion then
  begin
    AReason := '文档已变更（版本 ' + IntToStr(AProposal.BaseVersion) +
      ' → ' + IntToStr(ACurrentVersion) + '），请重新生成补丁';
    Exit;
  end;
  { 只把 accepted hunk 装进 tools.patch 的 TPatchFile；零 accepted = 原文。 }
  LSel.OldPath := AProposal.Hunks[0].FileOld;
  LSel.NewPath := AProposal.Hunks[0].FileNew;
  LSel.IsCreate := AProposal.IsCreate;
  LSel.IsDelete := AProposal.IsDelete;
  LSel.Hunks := nil;
  LAny := False;
  for LI := 0 to AProposal.Count - 1 do
  begin
    if (LI >= System.Length(AAccepted)) or (not AAccepted[LI]) then
      Continue;
    LAny := True;
    System.SetLength(LSel.Hunks, System.Length(LSel.Hunks) + 1);
    LH := System.High(LSel.Hunks);
    LSel.Hunks[LH].OldStart := AProposal.Hunks[LI].OldStart;
    LSel.Hunks[LH].OldCount := AProposal.Hunks[LI].OldCount;
    LSel.Hunks[LH].NewStart := AProposal.Hunks[LI].NewStart;
    LSel.Hunks[LH].NewCount := AProposal.Hunks[LI].NewCount;
    System.SetLength(LSel.Hunks[LH].Lines,
      System.Length(AProposal.Hunks[LI].Lines));
    for LJ := 0 to System.Length(AProposal.Hunks[LI].Lines) - 1 do
      LSel.Hunks[LH].Lines[LJ] := AProposal.Hunks[LI].Lines[LJ];
    Inc(AApplied);
  end;
  if not LAny then
  begin
    { 全拒绝：零改动、不产空撤销步。 }
    Result := True;
    Exit;
  end;
  { tools.patch 单源应用：精确上下文匹配，越界/冲突 fail-soft（AReason 具名）。
    SplitPatchText/JoinPatchLines 带 AEOL 保留原换行种类。 }
  SplitPatchText(AProposal.BaseText, LOrig, LEndsNL, LEOL);
  if not ApplyPatchToLines(LOrig, LEndsNL, LSel, LNew, LNewEndsNL, LErr) then
  begin
    AReason := LErr;
    AApplied := 0;
    Exit;
  end;
  ANewText := JoinPatchLines(LNew, LNewEndsNL, LEOL);
  AChanged := ANewText <> AProposal.BaseText;
  Result := True;
end;

function EditorAiProposalSetApply(const ASet: TEditorAiProposalSet;
  const AAccepted: array of Boolean; const ACurrentTexts: array of string;
  const ACurrentVersions: array of Int64;
  out AResults: TEditorAiFileApplyArray; out AReason: string): Boolean;
var
  LQ: TEditorAiProposalQueue;
  LI, LOffset, LHunk, LIndex: Integer;
  LFile: TEditorAiFileProposal;
  LProp: TEditorAiProposal;
  LFileAccepted: TEditorAiAcceptArray;
  LCurrentText: string;
  LCurrentVersion: Int64;
  LApplied: Integer;
  LChanged, LOk, LAnyAccepted: Boolean;
  LFileReason: string;

  function PriorResultForPath(const APath: string;
    var AText: string; var AVersion: Int64): Boolean;
  var
    LJ: Integer;
  begin
    Result := False;
    for LJ := 0 to System.High(AResults) do
      if AResults[LJ].Ok and AResults[LJ].Changed and
        (AResults[LJ].ResolvedPath = APath) then
      begin
        AText := AResults[LJ].NewText;
        AVersion := ACurrentVersions[LJ] + 1;
        Result := True;
      end;
  end;

begin
  AResults := nil;
  AReason := '';
  Result := False;
  if ASet.Count <= 0 then
  begin
    AReason := '提案集为空';
    Exit;
  end;
  if (System.Length(ACurrentTexts) < ASet.Count) or
    (System.Length(ACurrentVersions) < ASet.Count) then
  begin
    AReason := '基线数量与提案文件数不一致';
    Exit;
  end;
  System.SetLength(AResults, ASet.Count);
  for LI := 0 to ASet.Count - 1 do
  begin
    AResults[LI].Path := ASet.Files[LI].Path;
    AResults[LI].ResolvedPath := ASet.Files[LI].ResolvedPath;
    AResults[LI].Ok := True;
    AResults[LI].Applied := 0;
    AResults[LI].Changed := False;
    AResults[LI].NewText := ACurrentTexts[LI];
    AResults[LI].Reason := '';
  end;
  LQ := TEditorAiProposalQueue.Create;
  try
    for LI := 0 to ASet.Count - 1 do
      LQ.Add(ASet.Files[LI].ProposalId, ASet.Files[LI].ResolvedPath,
        ASet.Files[LI].SourceSessionId);
    Result := True;
    while LQ.NextReady >= 0 do
    begin
      LIndex := LQ.NextReady;
      LFile := ASet.Files[LIndex];
      LOffset := 0;
      for LI := 0 to LIndex - 1 do
        Inc(LOffset, ASet.Files[LI].Count);
      System.SetLength(LFileAccepted, LFile.Count);
      LAnyAccepted := False;
      for LHunk := 0 to LFile.Count - 1 do
      begin
        LFileAccepted[LHunk] :=
          ((LOffset + LHunk) < System.Length(AAccepted)) and
          AAccepted[LOffset + LHunk];
        if LFileAccepted[LHunk] then
          LAnyAccepted := True;
      end;
      if not LAnyAccepted then
      begin
        AResults[LIndex].Ok := True;
        AResults[LIndex].Changed := False;
        AResults[LIndex].NewText := ACurrentTexts[LIndex];
        LQ.Resolve(LIndex, True);
        Continue;
      end;
      { 同路径前序成功条目 = 本条的当前正文/版本（串行推进）。 }
      LCurrentText := ACurrentTexts[LIndex];
      LCurrentVersion := ACurrentVersions[LIndex];
      PriorResultForPath(LFile.ResolvedPath, LCurrentText, LCurrentVersion);
      if LCurrentText <> LFile.BaseText then
      begin
        AResults[LIndex].Ok := False;
        AResults[LIndex].Reason := '文件内容已变更（' + LFile.Path +
          '），请 rebase 后重新生成补丁';
        if AReason = '' then
          AReason := AResults[LIndex].Reason;
        Result := False;
        LQ.Resolve(LIndex, False);
        Continue;
      end;
      if LCurrentVersion <> LFile.BaseVersion then
      begin
        AResults[LIndex].Ok := False;
        AResults[LIndex].Reason := '版本已变更（' + LFile.Path +
          '），请 rebase 后重新生成补丁';
        if AReason = '' then
          AReason := AResults[LIndex].Reason;
        Result := False;
        LQ.Resolve(LIndex, False);
        Continue;
      end;
      LProp.ProposalId := LFile.ProposalId;
      LProp.SourceSessionId := LFile.SourceSessionId;
      LProp.Path := LFile.Path;
      LProp.BaseVersion := LCurrentVersion;
      LProp.BaseText := LCurrentText;
      LProp.Hunks := LFile.Hunks;
      LProp.Count := LFile.Count;
      LProp.IsCreate := LFile.IsCreate;
      LProp.IsDelete := LFile.IsDelete;
      LOk := EditorAiProposalApply(LProp, LFileAccepted, LCurrentVersion,
        AResults[LIndex].NewText, LApplied, LChanged, LFileReason);
      AResults[LIndex].Ok := LOk;
      AResults[LIndex].Applied := LApplied;
      AResults[LIndex].Changed := LChanged;
      AResults[LIndex].Reason := LFileReason;
      if not LOk then
      begin
        if AReason = '' then
          AReason := LFileReason;
        Result := False;
      end;
      LQ.Resolve(LIndex, LOk);
    end;
    { 队列不应残留 pending：Ready 在唯一无前序时必返回。防御性兜底。 }
    if LQ.PendingCount > 0 then
    begin
      if AReason = '' then
        AReason := '提案队列存在未决议条目';
      Result := False;
    end;
  finally
    LQ.Free;
  end;
end;

function EditorAiSetFileCount(const ASet: TEditorAiProposalSet): Integer;
begin
  Result := ASet.Count;
end;

function EditorAiSetHunkCount(const ASet: TEditorAiProposalSet): Integer;
var
  LI: Integer;
begin
  Result := 0;
  for LI := 0 to ASet.Count - 1 do
    Inc(Result, ASet.Files[LI].Count);
end;

function EditorAiSetAcceptAll(const ASet: TEditorAiProposalSet):
  TEditorAiAcceptArray;
var
  LI: Integer;
begin
  Result := nil;
  System.SetLength(Result, EditorAiSetHunkCount(ASet));
  for LI := 0 to System.High(Result) do
    Result[LI] := True;
end;

function EditorAiAcceptAll(AProposal: TEditorAiProposal): TEditorAiAcceptArray;
var
  LI: Integer;
begin
  Result := nil;
  System.SetLength(Result, AProposal.Count);
  for LI := 0 to AProposal.Count - 1 do
    Result[LI] := True;
end;

function EditorAiAcceptNone(AProposal: TEditorAiProposal): TEditorAiAcceptArray;
var
  LI: Integer;
begin
  Result := nil;
  System.SetLength(Result, AProposal.Count);
  for LI := 0 to AProposal.Count - 1 do
    Result[LI] := False;
end;

end.
