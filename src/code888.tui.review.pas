{**
 * tui.review — 变更复核 overlay 纯逻辑（Wave 4 刀 13）。
 *
 * unified diff 行渲染 + 四键审批状态机（y 接受 / s 会话接受 / n 拒绝 /
 * Esc 中止）+ hunk 级 keep/restore 选择（reverse-patch 构造）+
 * resume transcript 预览行格式化。
 *
 * K4.4：hunk 身份独立于渲染（TReviewHunkId + 复键，刷新重查后 toggle
 * 跟身份走）+ 压缩段显示侧（ReviewCompactedMarker/PreviewEx，复用
 * EK_META_COMPACTED 决策事件推导计数；调用方装配见 session.pas）。
 *
 * 数据源（调用方薄装配，不在本单元）：workspace diff 经
 * workspace.git 门面 OpenRepository → Diff('HEAD')（Files 文件分组）；
 * 恢复经 core ApplyPatch(reverse)；transcript 经
 * session LoadSessionById。副作用一律调用方执行，本单元只算
 * 状态与文本（单测零 IO）。
 *
 * 统一规则：关闭性决策（accept/session-accept/reject）对所有
 * 未 accepted hunks 做 restore（accept-all=零恢复；reject-all=全恢复；
 * 用户 toggle 即部分接受）。abort 只关 + 取消（零恢复）。
 * 未跟踪新建无 diff hunk，不在恢复域（诚实边界）。
 *
 * 对照 codex bottom_pane/diff_render（借四键 + hunk toggle + unified
 * 渲染义；拒其与执行审批同模态——本仓复核独立 overlay）。
 *}

{$mode objfpc}{$H+}

unit code888.tui.review;

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  code888.protocol;

const
  kReviewMaxRows = 400;   { overlay 行帽（超截断 marker） }
  kReviewMaxPreview = 12; { transcript 预览行帽 }

type
  TReviewHunk = record
    FileOld: string;
    FileNew: string;
    OldStart: Integer;
    OldCount: Integer;
    NewStart: Integer;
    NewCount: Integer;
    Header: string;       { @@ 头（不含换行；''=合成） }
    Lines: array of string; { ' '/'+'/'-' 前缀行 }
  end;
  TReviewHunkArray = array of TReviewHunk;

  { K4.4 hunk 身份（独立于渲染/正文：同身份不同 Lines 仍为同一 hunk；
    Accepted 复键与去重以此为准，只比文件对 + 新旧起止/计数，不扫正文）。 }
  TReviewHunkId = record
    FileOld: string;
    FileNew: string;
    OldStart: Integer;
    OldCount: Integer;
    NewStart: Integer;
    NewCount: Integer;
  end;

  TReviewDecision = (
    rdNone,           { 待决 }
    rdAccept,         { 接受：未选 hunks 恢复后关闭 }
    rdSessionAccept,  { 会话接受：同接受 + 本会话记住免问 }
    rdReject,         { 拒绝：未选 hunks 恢复后关闭（默认全不选=全恢复） }
    rdAbort           { 中止：零恢复 + 关闭 + 取消 turn }
  );

  TReviewKey = (
    rkNone,
    rkUp, rkDown,       { j/k 光标 }
    rkToggle,           { space/tab 翻转当前 hunk }
    rkAccept,           { y 接受 }
    rkSessionAccept,    { s 会话接受 }
    rkReject,           { n 拒绝 }
    rkAbort             { Esc 中止 }
  );

  TReviewState = record
    Open: Boolean;
    Hunks: TReviewHunkArray;
    Cursor: Integer;
    Accepted: array of Boolean; { 与 Hunks 等长 }
    Decision: TReviewDecision;
    RememberSession: Boolean;   { 会话接受记忆（调用方持久化） }
    Message: string;            { 恢复失败等行内消息 }
  end;

function EmptyReviewState: TReviewState;
procedure ReviewOpen(var S: TReviewState; const AHunks: array of TReviewHunk;
  ADefaultAccept: Boolean);
procedure ReviewClose(var S: TReviewState);
{ 按键推进纯状态机；ADecided=True 表示产出关闭性决策 }
function ReviewKey(var S: TReviewState; AKey: TReviewKey): Boolean;
{ 未 accepted hunks 的 reverse-patch（unified；空=零恢复） }
function ReviewReversePatch(const S: TReviewState): string;
{ overlay 行（unified 渲染 + 光标/选择标记；截帽 marker） }
function ReviewRenderRows(const S: TReviewState): TStringArray;
{ **整条 hunk** 被行帽吃掉的个数 —— 审查（2026-11-30，editor 批次4 medium）。
  `ReviewRenderRows` 在 kReviewMaxRows 处静默截断；单条 hunk 被截只是正文看不全
  （用户知道它存在），而整条 hunk 被截则用户**不知道它存在**却仍保持 accepted
  ⇒ 按 y 会一并应用从未看过的 AI 改动。调用方据此 fail-closed。 }
function ReviewHiddenHunkCount(const S: TReviewState): Integer;
{ 光标 hunk 在展平行数组里的下标（纯函数，与 ReviewRenderRows 逐行同构，
  含 kReviewMaxRows 行帽）。**这是两个索引空间之间的唯一换算**：
  `S.Cursor` 是 **hunk 下标**，而 overlay 画的是**展平行下标**（一个 hunk = 1 行
  头 + N 行差异正文），两者只在「光标 hunk 之前每个 hunk 都没有正文」时碰巧
  相等——一旦前面任一 hunk 带正文，光标高亮就落到别的行上。返回 -1 = 光标越界
  或无 hunk（渲染侧按 0 处理并不高亮）。 }
function ReviewCursorRow(const S: TReviewState): Integer;
{ hunk 身份抽取（纯构造；const 零拷贝）。 }
function ReviewHunkIdOf(const H: TReviewHunk): TReviewHunkId;
{ 身份相等（文件对 + 新旧起止/计数全等；正文差异不影响身份）。 }
function ReviewHunkSameId(const A, B: TReviewHunkId): Boolean;
{ 按身份复键 Accepted（刷新重查后 toggle 不错位）：存量按身份保留，
  新增按 ADefaultAccept，消失丢弃；Cursor 钳界。O(旧×新) 比对，
  hunks 为已物化数，不扫文件正文。关闭态直接返回。 }
procedure ReviewRekeyAccepted(var S: TReviewState;
  const ANewHunks: array of TReviewHunk; ADefaultAccept: Boolean);
{ 压缩段标记行（K4.4 显示侧：复用 EK_META_COMPACTED 决策事件推导的 dropped
  计数；ACompactedTotal<=0 即 ''，无事件不打扰。纯函数。 }
function ReviewCompactedMarker(ACompactedTotal, AShownTotal: Integer): string;
{ transcript 预览（含压缩段标记行前置；无压缩与旧入口逐字节一致）。 }
function ReviewTranscriptPreviewEx(const AMsgs: array of TMessage;
  AMaxLines, ACompactedTotal: Integer): TStringArray;
{ transcript 预览（尾部 N 条消息首行；user/asst 角色前缀） }
function ReviewTranscriptPreview(const AMsgs: array of TMessage;
  AMaxLines: Integer): TStringArray;

implementation

function EmptyReviewState: TReviewState;
begin
  Result.Open := False;
  SetLength(Result.Hunks, 0);
  Result.Cursor := 0;
  SetLength(Result.Accepted, 0);
  Result.Decision := rdNone;
  Result.RememberSession := False;
  Result.Message := '';
end;

procedure ReviewOpen(var S: TReviewState; const AHunks: array of TReviewHunk;
  ADefaultAccept: Boolean);
var
  I: Integer;
begin
  S := EmptyReviewState;
  S.Open := True;
  SetLength(S.Hunks, Length(AHunks));
  for I := 0 to High(AHunks) do
    S.Hunks[I] := AHunks[I];
  SetLength(S.Accepted, Length(AHunks));
  for I := 0 to High(S.Accepted) do
    S.Accepted[I] := ADefaultAccept;
end;

procedure ReviewClose(var S: TReviewState);
begin
  S.Open := False;
  S.Decision := rdNone;
end;

function ReviewKey(var S: TReviewState; AKey: TReviewKey): Boolean;
var
  N: Integer;
begin
  Result := False;
  if not S.Open then
    Exit;
  N := Length(S.Hunks);
  case AKey of
    rkUp:
      if S.Cursor > 0 then
        Dec(S.Cursor);
    rkDown:
      if S.Cursor < N - 1 then
        Inc(S.Cursor);
    rkToggle:
      if (S.Cursor >= 0) and (S.Cursor < N) then
        S.Accepted[S.Cursor] := not S.Accepted[S.Cursor];
    rkAccept:
    begin
      S.Decision := rdAccept;
      Result := True;
    end;
    rkSessionAccept:
    begin
      S.Decision := rdSessionAccept;
      S.RememberSession := True;
      Result := True;
    end;
    rkReject:
    begin
      S.Decision := rdReject;
      Result := True;
    end;
    rkAbort:
    begin
      S.Decision := rdAbort;
      Result := True;
    end;
    rkNone: ; { 无键：纯状态零推进 }
  end;
end;

function ReverseHunkText(const H: TReviewHunk): string;
var
  I: Integer;
  S, Body: string;
begin
  { reverse：old/new 互换，+/- 互换，' ' 保持 }
  Body := '';
  for I := 0 to High(H.Lines) do
  begin
    if H.Lines[I] = '' then
      Continue;
    case H.Lines[I][1] of
      '+': Body := Body + '-' + Copy(H.Lines[I], 2, MaxInt) + #10;
      '-': Body := Body + '+' + Copy(H.Lines[I], 2, MaxInt) + #10;
    else
      Body := Body + H.Lines[I] + #10;
    end;
  end;
  S := '--- a/' + H.FileNew + #10 + '+++ b/' + H.FileOld + #10 +
    '@@ -' + IntToStr(H.NewStart) + ',' + IntToStr(H.NewCount) +
    ' +' + IntToStr(H.OldStart) + ',' + IntToStr(H.OldCount) + ' @@' + #10 +
    Body;
  Result := S;
end;

function ReviewReversePatch(const S: TReviewState): string;
var
  I: Integer;
  Part: string;
begin
  Result := '';
  for I := 0 to High(S.Hunks) do
  begin
    if (I < Length(S.Accepted)) and S.Accepted[I] then
      Continue;
    Part := ReverseHunkText(S.Hunks[I]);
    if Length(Result) + Length(Part) > 1048576 then
      Break;
    Result := Result + Part;
  end;
end;

function ReviewHiddenHunkCount(const S: TReviewState): Integer;
var
  I, LTotal, LShown: Integer;
begin
  { 审查（2026-11-30，editor 批次4 medium）：**只数「整条 hunk 被行帽吃掉」
    的个数**，而不是「总行数超帽」。
    区别很重要：单条 hunk 带 1000 行正文时，行帽只截它的**正文**——用户看得到
    这条 hunk 的头与 [x] 标记，知道它是一个整体（既有 `1000-line patch render
    cap` 门测钉的正是这个场景，必须继续通过）。
    而多条 hunk 累计超帽时，被截掉的是**整条 hunk**：它既不渲染、光标也到不了
    （`ReviewCursorRow` 返回 -1），用户**根本不知道它存在**，却因为默认全选而
    在按 y 时被一并写进 buffer。 }
  LTotal := 0;
  LShown := 0;
  for I := 0 to High(S.Hunks) do
  begin
    if LTotal >= kReviewMaxRows then
      Break;
    Inc(LShown);
    Inc(LTotal);                                  { hunk 头 1 行 }
    Inc(LTotal, System.Length(S.Hunks[I].Lines)); { 差异正文 }
  end;
  Result := System.Length(S.Hunks) - LShown;
end;

function ReviewRenderRows(const S: TReviewState): TStringArray;
var
  I, J, N: Integer;
  Mark: string;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(S.Hunks) do
  begin
    if N >= kReviewMaxRows then
      Break;
    if I = S.Cursor then
      Mark := '>'
    else
      Mark := ' ';
    if (I < Length(S.Accepted)) and S.Accepted[I] then
      Mark := Mark + '[x] '
    else
      Mark := Mark + '[ ] ';
    SetLength(Result, N + 1);
    Result[N] := Mark + S.Hunks[I].FileNew + '  ' + S.Hunks[I].Header;
    Inc(N);
    for J := 0 to High(S.Hunks[I].Lines) do
    begin
      if N >= kReviewMaxRows then
        Break;
      SetLength(Result, N + 1);
      Result[N] := '     ' + S.Hunks[I].Lines[J];
      Inc(N);
    end;
  end;
  if (Length(S.Hunks) > 0) and (N >= kReviewMaxRows) then
  begin
    SetLength(Result, N + 1);
    Result[N] := '...[truncated: review cap reached]';
  end;
  if Length(S.Hunks) = 0 then
  begin
    SetLength(Result, 1);
    Result[0] := '(no changes)';
  end;
end;

function ReviewCursorRow(const S: TReviewState): Integer;
var
  I, J, N: Integer;
begin
  { 与 ReviewRenderRows 逐行同构：每 hunk 先占 1 行头，再占 N 行正文，
    每次占用前都查 kReviewMaxRows 行帽。两处若不同构，这里算出的行号就会
    指到展平行数组之外——所以刻意写成同形而不是「复用」后者。 }
  Result := -1;
  if Length(S.Hunks) = 0 then
    Exit;
  N := 0;
  for I := 0 to High(S.Hunks) do
  begin
    if N >= kReviewMaxRows then
      Break;
    if I = S.Cursor then
      Exit(N);
    Inc(N);
    for J := 0 to High(S.Hunks[I].Lines) do
    begin
      if N >= kReviewMaxRows then
        Break;
      Inc(N);
    end;
  end;
end;

function ReviewHunkIdOf(const H: TReviewHunk): TReviewHunkId;
begin
  Result.FileOld := H.FileOld;
  Result.FileNew := H.FileNew;
  Result.OldStart := H.OldStart;
  Result.OldCount := H.OldCount;
  Result.NewStart := H.NewStart;
  Result.NewCount := H.NewCount;
end;

function ReviewHunkSameId(const A, B: TReviewHunkId): Boolean;
begin
  Result := (A.FileOld = B.FileOld) and (A.FileNew = B.FileNew) and
    (A.OldStart = B.OldStart) and (A.OldCount = B.OldCount) and
    (A.NewStart = B.NewStart) and (A.NewCount = B.NewCount);
end;

procedure ReviewRekeyAccepted(var S: TReviewState;
  const ANewHunks: array of TReviewHunk; ADefaultAccept: Boolean);
var
  I, J, N: Integer;
  LKept: array of Boolean;
  LId: TReviewHunkId;
  LFound: Boolean;
begin
  if not S.Open then
    Exit;
  N := Length(ANewHunks);
  SetLength(LKept, N);
  for I := 0 to N - 1 do
  begin
    LId := ReviewHunkIdOf(ANewHunks[I]);
    LFound := False;
    for J := 0 to High(S.Hunks) do
      if (J < Length(S.Accepted)) and
        ReviewHunkSameId(LId, ReviewHunkIdOf(S.Hunks[J])) then
      begin
        LKept[I] := S.Accepted[J];
        LFound := True;
        Break;
      end;
    if not LFound then
      LKept[I] := ADefaultAccept;
  end;
  SetLength(S.Hunks, N);
  for I := 0 to N - 1 do
    S.Hunks[I] := ANewHunks[I];
  S.Accepted := LKept;
  if N = 0 then
    S.Cursor := 0
  else if S.Cursor > N - 1 then
    S.Cursor := N - 1;
end;

function ReviewCompactedMarker(ACompactedTotal, AShownTotal: Integer): string;
begin
  if ACompactedTotal <= 0 then
    Exit('');
  Result := '… ' + IntToStr(ACompactedTotal) + ' 条历史已压缩';
  if AShownTotal > 0 then
    Result := Result + '（仅显示后 ' + IntToStr(AShownTotal) + ' 条）';
end;

function ReviewTranscriptRows(const AMsgs: array of TMessage;
  AMaxLines: Integer): TStringArray; forward;

function ReviewTranscriptPreviewEx(const AMsgs: array of TMessage;
  AMaxLines, ACompactedTotal: Integer): TStringArray;
var
  LRows: TStringArray;
  LMark: string;
  I: Integer;
begin
  LRows := ReviewTranscriptRows(AMsgs, AMaxLines);
  LMark := ReviewCompactedMarker(ACompactedTotal, Length(LRows));
  if LMark = '' then
    Exit(LRows);
  { 标记行为 chrome 行，前置于消息行之前（消息行帽口径不变）。 }
  SetLength(LRows, Length(LRows) + 1);
  for I := High(LRows) downto 1 do
    LRows[I] := LRows[I - 1];
  LRows[0] := LMark;
  Result := LRows;
end;

function MsgFirstLine(const M: TMessage): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(M.Parts) do
    if M.Parts[I].Kind = pkText then
    begin
      Result := M.Parts[I].Text;
      Break;
    end;
  I := Pos(#10, Result);
  if I > 0 then
    Result := Copy(Result, 1, I - 1);
  if Length(Result) > 72 then
    Result := Copy(Result, 1, 72) + '…';
end;

function ReviewTranscriptPreview(const AMsgs: array of TMessage;
  AMaxLines: Integer): TStringArray;
begin
  Result := ReviewTranscriptPreviewEx(AMsgs, AMaxLines, 0);
end;

function ReviewTranscriptRows(const AMsgs: array of TMessage;
  AMaxLines: Integer): TStringArray;
var
  Start, I, N: Integer;
  Role: string;
begin
  Result := nil;
  if AMaxLines <= 0 then
    AMaxLines := kReviewMaxPreview;
  if AMaxLines > kReviewMaxPreview * 4 then
    AMaxLines := kReviewMaxPreview * 4;
  N := Length(AMsgs);
  Start := N - AMaxLines;
  if Start < 0 then
    Start := 0;
  for I := Start to N - 1 do
  begin
    case AMsgs[I].Role of
      mrUser: Role := 'you';
      mrAssistant: Role := 'agent';
      mrSystem: Role := 'sys';
      mrTool: Role := 'tool';
    end;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Role + ': ' + MsgFirstLine(AMsgs[I]);
  end;
end;

end.
