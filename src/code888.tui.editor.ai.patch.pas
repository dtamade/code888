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
 *   · 畸形 patch / 多文件 / 空 hunk / 路径缺席 → False 且出参清空（fail-soft）；
 *   · BaseVersion 不匹配（提案解析后用户又编辑过）→ 整单拒绝，不半应用；
 *   · 同文件多 hunk 按序一次应用；异文件当前不支持（T5.3 多缓冲后再扩），
 *     明确返回 False 不静默丢文件；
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
  { 单次提案的文件数帽（P0 单文件；留常量给多文件扩展）。 }
  kEditorAiPatchMaxFiles = 1;
  { 单提案 hunk 帽：1000 行 patch 渲染 ≤2 帧的口径上界。 }
  kEditorAiPatchMaxHunks = 256;

type
  { 逐 hunk 接受位（与 Hunks 等长；开放数组入参接受本数组）。 }
  TEditorAiAcceptArray = array of Boolean;

  { 一条补丁提案。Hunks 是 `tui.review` 的直接消费形状；BaseVersion 是
    `session.editor.FDocVersion` 快照（打开/关闭归零、每次真实编辑 +1）。 }
  TEditorAiProposal = record
    Path: string;             { 目标文件（相对/绝对由调用方比对，本层不解析） }
    BaseVersion: Int64;       { 提案生成时的文档版本 }
    BaseText: string;         { 提案生成时的全文快照（用于 apply 精确匹配） }
    Hunks: TReviewHunkArray;  { 逐 hunk 差异（含文件对/起止/前缀行） }
    Count: Integer;
    IsCreate: Boolean;
    IsDelete: Boolean;
  end;

  { 解析结果。Reason 为可展示的失败原因（'' = 成功）。 }
function EditorAiProposalParse(const APatchText, ABaseText: string;
  ABaseVersion: Int64; out AProposal: TEditorAiProposal;
  out AReason: string): Boolean;

{ 应用：AAccepted[i] 为 True 的 hunk 才纳入。ACurrentVersion 与
  AProposal.BaseVersion 不等 → 整单拒绝（'版本已变更，请重新生成补丁'）。
  AChanged=False 表示零 hunk 被接受（ANewText = ABaseText，调用方不落撤销步）。
  AApplied 返回实际应用的 hunk 数。 }
function EditorAiProposalApply(const AProposal: TEditorAiProposal;
  const AAccepted: array of Boolean; ACurrentVersion: Int64;
  out ANewText: string; out AApplied: Integer; out AChanged: Boolean;
  out AReason: string): Boolean;

{ 便捷：生成全 True / 全 False 的接受位（与 Hunks 等长）。 }
function EditorAiAcceptAll(AProposal: TEditorAiProposal): TEditorAiAcceptArray;
function EditorAiAcceptNone(AProposal: TEditorAiProposal): TEditorAiAcceptArray;

implementation

uses
  nextpas.core.text.conv;   { IntToStr }

procedure ResetProposal(out AP: TEditorAiProposal);
begin
  AP.Path := '';
  AP.BaseVersion := 0;
  AP.BaseText := '';
  AP.Hunks := nil;
  AP.Count := 0;
  AP.IsCreate := False;
  AP.IsDelete := False;
end;

function EditorAiProposalParse(const APatchText, ABaseText: string;
  ABaseVersion: Int64; out AProposal: TEditorAiProposal;
  out AReason: string): Boolean;
var
  LFiles: TPatchFileArray;
  LFile: TPatchFile;
  LErr: string;
  LI, LH, LJ: Integer;
  LHeader: string;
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
  if System.Length(LFiles) > kEditorAiPatchMaxFiles then
  begin
    AReason := '多文件补丁暂不支持（当前只审阅单个打开文件）';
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
  AProposal.IsCreate := LFile.IsCreate;
  AProposal.IsDelete := LFile.IsDelete;
  AProposal.BaseVersion := ABaseVersion;
  AProposal.BaseText := ABaseText;
  System.SetLength(AProposal.Hunks, System.Length(LFile.Hunks));
  for LI := 0 to System.Length(LFile.Hunks) - 1 do
  begin
    AProposal.Hunks[LI].FileOld := LFile.OldPath;
    AProposal.Hunks[LI].FileNew := LFile.NewPath;
    AProposal.Hunks[LI].OldStart := LFile.Hunks[LI].OldStart;
    AProposal.Hunks[LI].OldCount := LFile.Hunks[LI].OldCount;
    AProposal.Hunks[LI].NewStart := LFile.Hunks[LI].NewStart;
    AProposal.Hunks[LI].NewCount := LFile.Hunks[LI].NewCount;
    { @@ 头由 tools.patch 的起止/计数机械重建（与 ReviewRenderRows 同形），
      不解析原始行；Header 只用于展示，丢失不影响身份（ReviewHunkId 只用
      文件对 + 起止/计数）。 }
    LHeader := '@@ -' + IntToStr(LFile.Hunks[LI].OldStart) + ',' +
      IntToStr(LFile.Hunks[LI].OldCount) + ' +' +
      IntToStr(LFile.Hunks[LI].NewStart) + ',' +
      IntToStr(LFile.Hunks[LI].NewCount) + ' @@';
    AProposal.Hunks[LI].Header := LHeader;
    System.SetLength(AProposal.Hunks[LI].Lines,
      System.Length(LFile.Hunks[LI].Lines));
    for LJ := 0 to System.Length(LFile.Hunks[LI].Lines) - 1 do
      AProposal.Hunks[LI].Lines[LJ] := LFile.Hunks[LI].Lines[LJ];
  end;
  AProposal.Count := System.Length(AProposal.Hunks);
  Result := True;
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
