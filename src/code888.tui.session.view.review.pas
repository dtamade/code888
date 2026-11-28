{ 刀 8（S45j）—— 复核（review）纯面：状态机判据 + hunk 搬运 + 行渲染。

  T4 去向（见 docs/tui/view-ruling.md TUI view 裁决表 #18）：merge→review（叶）；
  模型/编排在 `code888.tui.session.review` + 叶 `code888.tui.review`，视图侧
  只留调用；本单元不改逻辑；REMOVAL_IN：无（keep 薄调用层）。

  持有什么：**什么都不持**。复核态按 `var` 传入（与 `code888.tui.review` 的
    原实现同形）。
  不持什么：差异查询（由桥注入）、overlay 绘制（属 `session.review`）。

  纯度：全部判据单源在 `code888.tui.review` 的纯面；本单元只做薄转发与
    hunk 身份复键 / 转录截断的编排。
}
unit code888.tui.session.view.review;

interface

uses
  code888.protocol,
  code888.tui.app,
  code888.tui.port,
  code888.tui.review,
  code888.tui.session.view.seam,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.text,
  nextpas.core.tui.color,
  nextpas.core.tui.style;

{ t17b：review 窄口（复核状态机/补丁/渲染/预览唯一入口）。 }
procedure SessionViewReviewOpen(var S: TReviewState;
  const AHunks: array of TReviewHunk; ADefaultAccept: Boolean);

procedure SessionViewReviewClose(var S: TReviewState);

function SessionViewReviewKey(var S: TReviewState; AKey: TReviewKey): Boolean;

function SessionViewReviewReversePatch(const S: TReviewState): string;

function SessionViewReviewRenderRows(const S: TReviewState): TStringArray;

{ 光标 hunk → 展平行下标（t13g；两个索引空间之间的唯一换算）。 }
function SessionViewReviewCursorRow(const S: TReviewState): Integer;

function SessionViewReviewTranscript(const AMsgs: array of TMessage;
  AMaxLines: Integer): TStringArray;

{ K4.4 压缩段显示侧 relay（含压缩标记行前置；无压缩与旧入口一致）。 }
function SessionViewReviewTranscriptEx(const AMsgs: array of TMessage;
  AMaxLines, ACompactedTotal: Integer): TStringArray;

{ K4.4 hunk 身份复键 relay（刷新重查后 Accepted 按身份保留）。 }
procedure SessionViewReviewRekey(var S: TReviewState;
  const ANewHunks: array of TReviewHunk; ADefaultAccept: Boolean);

function SessionViewReviewCopyHunks(
  const AQ: array of TWorkspaceDiffHunk): TReviewHunkArray;

procedure SessionViewReviewNoteSession(var AAccept: Boolean;
  ADecision: TReviewDecision);

{ 复核脚注纯函数（Message 非空直显；否则按决策映射；空决策回操作提示）。 }
function SessionViewReviewHint(const AMessage: string;
  ADecision: TReviewDecision): string;

{ 复核框高纯函数（行数 + 3，下限 5；与旧内联逐字节一致）。 }
function SessionViewReviewBoxHeight(ARowN: Integer): Integer;

{ R722 diff 失败文案单源（本单元双腿手写，改词须两改；
  此处叶常量唯一文本环 + 纯函数，两腿同词消费，门测同词钉住）。 }
const
  kReviewDiffFailedPrefix = 'diff failed: ';
function ReviewDiffFailedText(const AErr: string): string;
{ R724 复核非仓裸文案单源（本单元双腿手写，改词须两改；
  此处叶常量唯一文本环 + 纯函数，两腿同词消费，门测同词钉住）。 }
const
  kReviewNotGitText = 'not a git repository';
function ReviewNotGitText: string;
{ R725 hook 抛错前缀单源（本单元双腿手写，改词须两改；
  此处叶常量唯一文本环 + 纯函数，两腿同词消费，门测同词钉住）。 }
const
  kReviewHookThrowPrefix = 'HOOK-THROW:';
function ReviewHookThrowText(const AErr: string): string;
const
  kReviewSessionAcceptedText = 'session-accepted';
function ReviewSessionAcceptedSkippedText: string;
const
  kReviewRestoreFailedPrefix = 'restore failed: ';
function ReviewRestoreFailedText(const AErr: string): string;

procedure SessionViewReviewDiscover(var AReview: TReviewState;
  var ASessionAccept: Boolean; AReaderAssigned: Boolean;
  AOnQuery: TSessionDiffQueryFn;
  out AMessage: string);

function SessionViewReviewDecide(var AReview: TReviewState;
  var ASessionAccept: Boolean; AOnClose: TSessionReviewCloseFn;
  AOnRestore: TSessionReviewRestoreFn;
  out AEffects: array of TTuiEffect): Integer;

implementation

procedure SessionViewReviewOpen(var S: TReviewState;
  const AHunks: array of TReviewHunk; ADefaultAccept: Boolean);
begin
  ReviewOpen(S, AHunks, ADefaultAccept);
end;

procedure SessionViewReviewClose(var S: TReviewState);
begin
  ReviewClose(S);
end;

function SessionViewReviewKey(var S: TReviewState; AKey: TReviewKey): Boolean;
begin
  Result := ReviewKey(S, AKey);
end;

function SessionViewReviewReversePatch(const S: TReviewState): string;
begin
  Result := ReviewReversePatch(S);
end;

function SessionViewReviewRenderRows(const S: TReviewState): TStringArray;
begin
  Result := ReviewRenderRows(S);
end;

function SessionViewReviewCursorRow(const S: TReviewState): Integer;
begin
  Result := ReviewCursorRow(S);
end;

function SessionViewReviewTranscript(const AMsgs: array of TMessage;
  AMaxLines: Integer): TStringArray;
begin
  Result := ReviewTranscriptPreview(AMsgs, AMaxLines);
end;

function SessionViewReviewTranscriptEx(const AMsgs: array of TMessage;
  AMaxLines, ACompactedTotal: Integer): TStringArray;
begin
  Result := ReviewTranscriptPreviewEx(AMsgs, AMaxLines, ACompactedTotal);
end;

procedure SessionViewReviewRekey(var S: TReviewState;
  const ANewHunks: array of TReviewHunk; ADefaultAccept: Boolean);
begin
  ReviewRekeyAccepted(S, ANewHunks, ADefaultAccept);
end;

function SessionViewReviewCopyHunks(
  const AQ: array of TWorkspaceDiffHunk): TReviewHunkArray;
var
  LI, LN: Integer;
begin
  System.SetLength(Result, System.Length(AQ));
  LN := 0;
  for LI := 0 to System.Length(AQ) - 1 do
  begin
    if System.Length(AQ[LI].Lines) = 0 then
      Continue;
    Result[LN].FileOld := AQ[LI].FileOld;
    Result[LN].FileNew := AQ[LI].FileNew;
    Result[LN].OldStart := AQ[LI].OldStart;
    Result[LN].OldCount := AQ[LI].OldCount;
    Result[LN].NewStart := AQ[LI].NewStart;
    Result[LN].NewCount := AQ[LI].NewCount;
    Result[LN].Header := AQ[LI].Header;
    Result[LN].Lines := System.Copy(AQ[LI].Lines, 0,
      System.Length(AQ[LI].Lines));
    Inc(LN);
  end;
  System.SetLength(Result, LN);
end;

procedure SessionViewReviewNoteSession(var AAccept: Boolean;
  ADecision: TReviewDecision);
begin
  if ADecision = rdSessionAccept then
    AAccept := True;
end;

function SessionViewReviewHint(const AMessage: string;
  ADecision: TReviewDecision): string;
begin
  if AMessage <> '' then
    Exit(AMessage);
  case ADecision of
    rdAccept: Result := 'accepted';
    rdSessionAccept: Result := kReviewSessionAcceptedText;
    rdReject: Result := 'rejected';
    rdAbort: Result := 'aborted';
  else
    Result := 'j/k move · space toggle · y/s/n/esc decide';
  end;
end;

function SessionViewReviewBoxHeight(ARowN: Integer): Integer;
begin
  Result := ARowN + 3;
  if Result < 5 then
    Result := 5;
end;

{ R722 diff 失败文案单源实现（与 kReviewDiffFailedPrefix 同词；改词即两腿同红）。 }
function ReviewDiffFailedText(const AErr: string): string;
begin
  Result := kReviewDiffFailedPrefix + AErr;
end;

{ R724 复核非仓裸文案单源实现（与 kReviewNotGitText 同词；改词即两腿同红）。 }
function ReviewNotGitText: string;
begin
  Result := kReviewNotGitText;
end;

{ R725 hook 抛错前缀单源实现（与 kReviewHookThrowPrefix 同词；改词即两腿同红）。 }
function ReviewHookThrowText(const AErr: string): string;
begin
  Result := kReviewHookThrowPrefix + AErr;
end;

function ReviewSessionAcceptedSkippedText: string;
begin
  Result := kReviewSessionAcceptedText + ': review skipped (esc closes)';
end;

function ReviewRestoreFailedText(const AErr: string): string;
begin
  Result := kReviewRestoreFailedPrefix + AErr;
end;

procedure SessionViewReviewDiscover(var AReview: TReviewState;
  var ASessionAccept: Boolean; AReaderAssigned: Boolean;
  AOnQuery: TSessionDiffQueryFn;
  out AMessage: string);
var
  QHunks: TWorkspaceDiffHunkArray;
  Hunks: TReviewHunkArray;
  QErr: string;
  QOk: Boolean;
begin
  AMessage := '';
  if ASessionAccept then
  begin
    SessionViewReviewOpen(AReview, [], True);
    AMessage := ReviewSessionAcceptedSkippedText;
    Exit;
  end;
  if not AReaderAssigned then
  begin
    SessionViewReviewOpen(AReview, [], True);
    AMessage := ReviewNotGitText;
    Exit;
  end;
  QErr := '';
  QHunks := nil;
  QOk := False;
  try
    QOk := AOnQuery('', 'HEAD', QHunks, QErr);
  except
    on E: Exception do
    begin
      QOk := False;
      QErr := ReviewHookThrowText(E.Message);
      QHunks := nil;
    end;
  end;
  if Pos(kReviewHookThrowPrefix, QErr) = 1 then
  begin
    SessionViewReviewOpen(AReview, [], True);
    AMessage := ReviewDiffFailedText(QErr);
    Exit;
  end;
  if not QOk then
  begin
    SessionViewReviewOpen(AReview, [], True);
    if (QErr = '') or (Pos(kReviewNotGitText, QErr) > 0) or
      (QErr = 'empty work root') then
      AMessage := ReviewNotGitText
    else
      AMessage := ReviewDiffFailedText(QErr);
    Exit;
  end;
  Hunks := SessionViewReviewCopyHunks(QHunks);
  SessionViewReviewOpen(AReview, Hunks, True);
end;

function SessionViewReviewDecide(var AReview: TReviewState;
  var ASessionAccept: Boolean; AOnClose: TSessionReviewCloseFn;
  AOnRestore: TSessionReviewRestoreFn;
  out AEffects: array of TTuiEffect): Integer;
var
  Patch, RErr: string;
  LAcceptIntent: Boolean;
begin
  Result := 0;
  LAcceptIntent := False;
  case AReview.Decision of
    rdAccept, rdSessionAccept, rdReject:
    begin
      { 审查批次4 high-1（2026-11-28）：**session-accept 必须在 restore 成功后才落账**。
        旧实现先 NoteSession 再 restore，失败分支只置 Decision := rdNone、
        **不回滚 ASessionAccept** ⇒ 用户按 s（本会话免问）后若 restore 失败
        （bridge 不可用/抛错），本会话之后每次 /review 都被
        SessionViewReviewDiscover 判「已接受」而**静默跳过复核**（fail-open）。 }
      LAcceptIntent := (AReview.Decision = rdSessionAccept);
      Patch := SessionViewReviewReversePatch(AReview);
      if Patch <> '' then
      begin
        if not Assigned(AOnRestore) then
        begin
          AReview.Message := ReviewRestoreFailedText('workspace bridge unavailable');
          AReview.Decision := rdNone;
          Exit(0);
        end;
        RErr := '';
        try
          RErr := AOnRestore(Patch);
        except
          on E: Exception do
            RErr := ReviewHookThrowText(E.Message);
        end;
        if RErr <> '' then
        begin
          AReview.Message := ReviewRestoreFailedText(RErr);
          AReview.Decision := rdNone;
          Exit(0);
        end;
      end;
      { restore 已成功（或无需 restore）：此时才记录 session-accept。 }
      if LAcceptIntent then
        SessionViewReviewNoteSession(ASessionAccept, rdSessionAccept);
      AOnClose;
    end;
    rdAbort:
    begin
      AOnClose;
      if Result < System.Length(AEffects) then
      begin
        AEffects[Result].Kind := efCancelRun;
        AEffects[Result].Payload := '';
      end;
      Inc(Result);
    end;
  end;
end;

end.
