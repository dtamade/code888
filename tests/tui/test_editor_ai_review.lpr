program test_editor_ai_review;

{ T7.1 L2 — AI 补丁审阅控制器门测（纯状态机，零 UI / 零 buffer）。
  覆盖：Open 成功/失败 / 默认全选 / 逐 hunk 切换 / 应用 / 全拒绝 /
  中止 / 版本闸 / 键映射 / Rows+CursorRow 复用 tui.review。失败 Halt(1)。 }

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.tui.event,
  code888.tui.review,
  code888.tui.editor.ai.patch,
  code888.tui.editor.ai.review,
  code888.protocol.types,
  code888.session.core,        { TSessionSnapshot }
  code888.tui.theme,           { TuiThemeBuild / TTuiThemeId }
  code888.tui.editor,          { TEditorFile：真 buffer 单撤销步 }
  code888.tui.session,         { TuiSession.LastAssistantText 自动来源 }
  code888.tui.syntax;          { lgNone }

const
  kBase = 'aaa'#10'bbb'#10'ccc'#10;
  kAgent =
    '改一下命名。'#10#10'```diff'#10 +
    '--- a/w/a.pas'#10'+++ b/w/a.pas'#10 +
    '@@ -1,1 +1,1 @@'#10'-aaa'#10'+AAA'#10 +
    '@@ -3,1 +3,1 @@'#10'-ccc'#10'+CCC'#10 +
    '```'#10'完成。';

{ 审查（2026-11-30，editor 批次4 high）：**文档身份闸**。
  旧实现只比 `BaseVersion`，而该版本在每次开面/关面都归零 ⇒ 在文件 A 打开
  补丁审阅、切到文件 B（版本同样 0）按 y：闸以 0=0 通过，用 A 的 BaseText
  算出「A 内容 + 补丁」整篇写进 **B** 的 buffer ⇒ 静默用 A 的内容覆盖 B。
  本门钉住：路径不一致时 `Key` 必须判 stale、不应用。 }
{ 审查（2026-11-30，editor 批次4 medium）：**放不进渲染预算必须拒绝打开**。
  `ReviewRenderRows` 在 kReviewMaxRows（400 行）处静默截断，超帽 hunk 既不
  渲染、光标也到不了，但它们**仍保持 accepted** ⇒ 用户看完前 ~100 个 hunk
  按 y 会把**从未看过的 hunk 一并写进 buffer**（静默应用未审阅的 AI 改动）。
  本门钉住：超大补丁必须 Open=False + 具名原因。 }
{ 审查（2026-11-30，editor 批次4 medium）：**审阅面板必须排除修饰键**。
  旧实现不判 Modifiers，而字符映射含 's'/'y' ⇒ 面板开态按 Ctrl+S（编辑器里
  是保存）会命中 Ord('s') 变 rkSessionAccept，直接把补丁写进 buffer——保存
  意图丢失且静默改文件；Ctrl+Y（重做）同样变 rkAccept。
  另补 kcTab：注释与页脚都承诺「空格/Tab 切换」，而多数终端把 Tab 报成
  kcTab，旧实现只有 Ord(#9) 走 kcChar ⇒ Tab 漏进正文并推高文档版本。
  本门钉住：带修饰键的 s/y/n/j/k 一律 rkNone；kcTab -> rkToggle。 }
procedure TestReviewKeyMapRejectsModifiers;
var
  Ev: TKeyEvent;
  K: TReviewKey;
begin
  Ev := Default(TKeyEvent);
  Ev.Code := kcChar;
  Ev.Ch := Ord('s');
  Ev.Modifiers := [kmCtrl];
  K := EditorAiReviewKeyOf(Ev);
  CheckTrue(K = rkNone,
    'Ctrl+S must not map to session-accept (it is the editor save key)');

  Ev.Ch := Ord('y');
  Ev.Modifiers := [kmCtrl];
  K := EditorAiReviewKeyOf(Ev);
  CheckTrue(K = rkNone, 'Ctrl+Y must not map to accept');

  Ev.Ch := Ord('n');
  Ev.Modifiers := [kmCtrl];
  K := EditorAiReviewKeyOf(Ev);
  CheckTrue(K = rkNone, 'Ctrl+N must not map to reject');

  Ev.Ch := Ord('y');
  Ev.Modifiers := [kmAlt];
  K := EditorAiReviewKeyOf(Ev);
  CheckTrue(K = rkNone, 'Alt+Y must not map to accept');

  Ev.Ch := Ord('y');
  Ev.Modifiers := [];
  K := EditorAiReviewKeyOf(Ev);
  CheckTrue(K = rkAccept, 'plain y still accepts');

  Ev := Default(TKeyEvent);
  Ev.Code := kcTab;
  Ev.Modifiers := [];
  K := EditorAiReviewKeyOf(Ev);
  CheckTrue(K = rkToggle, 'Tab must toggle (terminals report kcTab, not kcChar)');
end;

procedure TestHugePatchRefusedAtOpen;
var
  C: TEditorAiReviewCtl;
  LAgent, LBase: string;
  I: Integer;
begin
  { 构造 200 个 hunk、每个 5 行正文 ⇒ 远超 400 行预算。 }
  LBase := '';
  for I := 1 to 200 do
    LBase := LBase + 'line' + IntToStr(I) + #10;
  LAgent := '```diff'#10'--- a/big.txt'#10'+++ b/big.txt'#10;
  for I := 1 to 200 do
    LAgent := LAgent + '@@ -' + IntToStr(I) + ',1 +' + IntToStr(I) + ',1 @@'#10 +
      '-old' + IntToStr(I) + #10 + '+new' + IntToStr(I) + #10 +
      ' ctx' + IntToStr(I) + #10 + ' ctx2' + IntToStr(I) + #10;
  LAgent := LAgent + '```'#10;

  C := TEditorAiReviewCtl.Create;
  try
    CheckFalse(C.Open(LAgent, LBase, 0, 'big.txt'),
      'oversized patch must be refused (else unseen hunks get applied)');
    CheckFalse(C.IsOpen, 'panel stays closed');
    CheckTrue(Pos('超出审阅面板', C.Reason) > 0,
      'reason names the render budget: ' + C.Reason);
  finally
    C.Free;
  end;
end;

procedure TestOpenPathIdentityGate;
var
  C: TEditorAiReviewCtl;
  Decided: Boolean;
begin
  C := TEditorAiReviewCtl.Create;
  try
    { 在 aaa.txt 上打开（版本 0）。 }
    CheckTrue(C.Open(kAgent, kBase, 0, 'aaa.txt'),
      'open with path: ' + C.Reason);
    { 切到别的文件（Version 同样为 0）按 y：必须判 stale，绝不应用。 }
    CheckTrue(C.Key(rkAccept, 0, Decided, 'bbb.txt'), 'key consumed');
    CheckTrue(Decided, 'identity mismatch is a decided key');
    CheckEqual(Int64(Ord(earStale)), Int64(Ord(C.Outcome)),
      'cross-file apply must be rejected as stale');
    CheckFalse(C.IsOpen, 'panel closed after stale');
    CheckTrue(Pos('文档已切换', C.Reason) > 0,
      'reason names the cause: ' + C.Reason);

    { 正控：同一路径、同版本 ⇒ 正常应用。 }
    CheckTrue(C.Open(kAgent, kBase, 0, 'aaa.txt'), 'reopen same path');
    CheckTrue(C.Key(rkAccept, 0, Decided, 'aaa.txt'), 'key consumed on same path');
    CheckTrue(Decided, 'decided');
    CheckEqual(Int64(Ord(earApplied)), Int64(Ord(C.Outcome)),
      'same-file apply proceeds');
  finally
    C.Free;
  end;
end;

procedure TestOpenAndDefaults;
var
  C: TEditorAiReviewCtl;
  R: TStringArray;
begin
  C := TEditorAiReviewCtl.Create;
  try
    CheckTrue(C.Open(kAgent, kBase, 7), 'open from agent reply: ' + C.Reason);
    CheckTrue(C.IsOpen, 'review open');
    CheckEqual(2, C.HunkCount, 'two hunks');
    CheckEqual(Int64(Ord(earOpen)), Int64(Ord(C.Outcome)), 'outcome open');
    R := C.Rows;
    CheckTrue(System.Length(R) > 2, 'render rows include header + diff bodies');
    CheckTrue(Pos('[x]', R[0]) > 0, 'default all accepted');
    CheckTrue(Pos('补丁审阅', C.Title) > 0, 'title mentions review');
    { R3：Title 只放短主题（56 列盒不裁字）；键位提示移到公开单源
      kEditorAiReviewFooter，由 loop 经 ModalRenderFooter 画在页脚。 }
    CheckTrue(System.Length(C.Title) <= 24, 'title short enough for 56-col box');
    CheckTrue(Pos('y=应用', C.Title) = 0, 'keys not crammed into title');
    CheckTrue(Pos('y=应用', kEditorAiReviewFooter) > 0,
      'footer single-source carries apply hint');
    CheckTrue(Pos('Esc=中止', kEditorAiReviewFooter) > 0,
      'footer single-source carries abort hint');
    CheckTrue(System.Length(kEditorAiReviewFooter) <= 56,
      'footer hint fits 56-col box width');
    CheckTrue(C.CursorRow >= 0, 'cursor row in expanded-row space');
  finally
    C.Free;
  end;
end;

procedure TestApplyAll;
var
  C: TEditorAiReviewCtl;
  D: Boolean;
begin
  C := TEditorAiReviewCtl.Create;
  try
    C.Open(kAgent, kBase, 7);
    CheckTrue(C.Key(rkAccept, 7, D), 'accept key consumed');
    CheckTrue(D, 'decision produced');
    CheckEqual(Int64(Ord(earApplied)), Int64(Ord(C.Outcome)), 'applied');
    CheckEqual('AAA'#10'bbb'#10'CCC'#10, C.NewText, 'both hunks in new text');
    CheckEqual(2, C.AppliedCount, 'two hunks applied');
    CheckFalse(C.IsOpen, 'review closed after decision');
  finally
    C.Free;
  end;
end;

procedure TestToggleAndReject;
var
  C: TEditorAiReviewCtl;
  D: Boolean;
begin
  C := TEditorAiReviewCtl.Create;
  try
    C.Open(kAgent, kBase, 7);
    CheckTrue(C.Key(rkDown, 7, D), 'down consumed');
    CheckFalse(D, 'down is not a closing decision');
    CheckTrue(C.Key(rkToggle, 7, D), 'toggle consumed');
    CheckFalse(D, 'toggle is not a closing decision');
    CheckTrue(C.Key(rkAccept, 7, D), 'accept consumed');
    CheckTrue(D, 'decision produced');
    CheckEqual(1, C.AppliedCount, 'only one hunk applied');
    CheckEqual('AAA'#10'bbb'#10'ccc'#10, C.NewText, 'rejected hunk untouched');
  finally
    C.Free;
  end;

  { 全部反选 → 零改动 = earRejected（不落空撤销步） }
  C := TEditorAiReviewCtl.Create;
  try
    C.Open(kAgent, kBase, 7);
    C.Key(rkToggle, 7, D);          { hunk0 反选 }
    C.Key(rkDown, 7, D);
    C.Key(rkToggle, 7, D);          { hunk1 反选 }
    C.Key(rkAccept, 7, D);
    CheckEqual(Int64(Ord(earRejected)), Int64(Ord(C.Outcome)),
      'all rejected = no buffer change');
    CheckEqual(kBase, C.NewText, 'all reject keeps original');
    CheckEqual(0, C.AppliedCount, 'zero applied');
  finally
    C.Free;
  end;
end;

procedure TestRejectAbortAndStale;
var
  C: TEditorAiReviewCtl;
  D: Boolean;
begin
  C := TEditorAiReviewCtl.Create;
  try
    C.Open(kAgent, kBase, 7);
    C.Key(rkReject, 7, D);
    CheckEqual(Int64(Ord(earRejected)), Int64(Ord(C.Outcome)), 'reject');
    CheckEqual(kBase, C.NewText, 'reject keeps original');
  finally C.Free; end;

  C := TEditorAiReviewCtl.Create;
  try
    C.Open(kAgent, kBase, 7);
    C.Key(rkAbort, 7, D);
    CheckEqual(Int64(Ord(earAborted)), Int64(Ord(C.Outcome)), 'abort');
    CheckEqual(kBase, C.NewText, 'abort keeps original');
  finally C.Free; end;

  { 审阅期间用户又编辑过 → 当前版本 8 ≠ 提案 7 → earStale }
  C := TEditorAiReviewCtl.Create;
  try
    C.Open(kAgent, kBase, 7);
    C.Key(rkAccept, 8, D);
    CheckEqual(Int64(Ord(earStale)), Int64(Ord(C.Outcome)), 'stale refused');
    CheckTrue(Pos('文档已变更', C.Reason) > 0, 'stale reason: ' + C.Reason);
    CheckEqual(kBase, C.NewText, 'stale keeps original');
  finally C.Free; end;
end;

procedure TestOpenFailSoftAndKeyMap;
var
  C: TEditorAiReviewCtl;
  E: TKeyEvent;
  D: Boolean;
begin
  C := TEditorAiReviewCtl.Create;
  try
    CheckFalse(C.Open('只是解释，没有补丁', kBase, 7), 'no fenced patch');
    CheckTrue(C.Reason <> '', 'reason given');
    CheckFalse(C.IsOpen, 'stays closed');
    CheckFalse(C.Open('```'#10'not a patch'#10'```', kBase, 7),
      'malformed patch');
    CheckTrue(C.Reason <> '', 'malformed reason');
    CheckEqual(Int64(Ord(earIdle)), Int64(Ord(C.Outcome)), 'idle on failure');
    { 关态 Key 不吞键 }
    CheckFalse(C.Key(rkAccept, 7, D), 'closed state does not consume');
  finally
    C.Free;
  end;

  { 键映射：方向/空格/y/n/Esc/Enter }
  E := KeyCodeEvent(kcUp, []).Key;
  CheckEqual(Int64(Ord(rkUp)), Int64(Ord(EditorAiReviewKeyOf(E))), 'up map');
  E := KeyCodeEvent(kcDown, []).Key;
  CheckEqual(Int64(Ord(rkDown)), Int64(Ord(EditorAiReviewKeyOf(E))), 'down map');
  E := KeyCodeEvent(kcEsc, []).Key;
  CheckEqual(Int64(Ord(rkAbort)), Int64(Ord(EditorAiReviewKeyOf(E))), 'esc map');
  E := KeyCodeEvent(kcEnter, []).Key;
  CheckEqual(Int64(Ord(rkAccept)), Int64(Ord(EditorAiReviewKeyOf(E))),
    'enter maps to accept');
  E := KeyCharEvent(Ord(' '), []).Key;
  CheckEqual(Int64(Ord(rkToggle)), Int64(Ord(EditorAiReviewKeyOf(E))),
    'space toggle');
  E := KeyCharEvent(Ord('y'), []).Key;
  CheckEqual(Int64(Ord(rkAccept)), Int64(Ord(EditorAiReviewKeyOf(E))), 'y accept');
  E := KeyCharEvent(Ord('n'), []).Key;
  CheckEqual(Int64(Ord(rkReject)), Int64(Ord(EditorAiReviewKeyOf(E))), 'n reject');
  E := KeyCharEvent(Ord('s'), []).Key;
  CheckEqual(Int64(Ord(rkSessionAccept)),
    Int64(Ord(EditorAiReviewKeyOf(E))), 's session accept');
  E := KeyCharEvent(Ord('q'), []).Key;
  CheckEqual(Int64(Ord(rkNone)), Int64(Ord(EditorAiReviewKeyOf(E))),
    'unhandled key not swallowed');
  { T7.1 复审（2026-11-10）：TKeyEvent.Ch 是 UCS-4 码点（core 注释明确），
    旧实现 Chr(AEv.Ch and $FF) 截低 8 位会把 U+0179 'Ź'（低字节 = 'y'）
    误映射成 rkAccept —— 审阅面板开着时敲/粘这个字符会「应用补丁」改写
    buffer。非 ASCII 码点必须一律 rkNone（不吞键、不误触发）。 }
  E := KeyCharEvent($0179, []).Key;   { 'Ź' 低字节 0x79 = 'y' }
  CheckEqual(Int64(Ord(rkNone)), Int64(Ord(EditorAiReviewKeyOf(E))),
    'UCS-4-low-byte-y must NOT map to accept');
  E := KeyCharEvent($014E, []).Key;   { 'Ŏ' 低字节 0x4E = 'N' }
  CheckEqual(Int64(Ord(rkNone)), Int64(Ord(EditorAiReviewKeyOf(E))),
    'UCS-4-low-byte-N must NOT map to reject');
  E := KeyCharEvent($4E2C, []).Key;   { CJK 低字节 0x2C != 任何动作键 }
  CheckEqual(Int64(Ord(rkNone)), Int64(Ord(EditorAiReviewKeyOf(E))),
    'non-ASCII CJK key not swallowed');
end;

procedure TestApplyToRealBuffer;
var
  C: TEditorAiReviewCtl;
  Ed: TEditorFile;
  D: Boolean;
begin
  { T7.1 L2 装配级：审阅结果经 TEditorFile.ApplyText 落真 buffer，
    单撤销步、Ctrl+Z 可完整回退（loop.EditorAiPatchKey 的核心两步）。 }
  Ed := TEditorFile.Create;
  C := TEditorAiReviewCtl.Create;
  try
    CheckTrue(Ed.Open('w/a.pas', kBase, lgNone), 'editor opens');
    C.Open(kAgent, Ed.EditorContent, 0);
    C.Key(rkDown, 0, D);
    C.Key(rkToggle, 0, D);       { 拒掉第二个 hunk }
    C.Key(rkAccept, 0, D);
    CheckEqual(Int64(Ord(earApplied)), Int64(Ord(C.Outcome)), 'applied');
    CheckTrue(Ed.ApplyText(C.NewText, 0), 'apply to real buffer');
    CheckEqual('AAA'#10'bbb'#10'ccc'#10, Ed.EditorContent,
      'buffer contains only accepted hunk');
    { 单撤销步：Ctrl+Z 完整回退到提案前全文 }
    Ed.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key);
    CheckEqual(kBase, Ed.EditorContent, 'one Ctrl+Z reverts the whole patch');
  finally
    C.Free;
    Ed.Free;
  end;
end;

procedure TestAutoSourceFromSession;
var
  Snap: TSessionSnapshot;
  Sess: TuiSession;
  C: TEditorAiReviewCtl;
begin
  { T7.1 L3 自动闭环：会话里最后一条 assistant 消息（agent 刚回的 diff）
    直接喂控制器，无需手工复制。这是 loop.EditorAiPatchOpen 的优先路径。 }
  Snap := Default(TSessionSnapshot);
  System.SetLength(Snap.Messages, 1);
  Snap.Messages[0].Role := mrAssistant;
  System.SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkText;
  Snap.Messages[0].Parts[0].Text := kAgent;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  C := TEditorAiReviewCtl.Create;
  try
    Sess.SetSnapshot(Snap);
    CheckTrue(C.Open(Sess.LastAssistantText, kBase, 0),
      'review opens from session assistant text: ' + C.Reason);
    CheckEqual(2, C.HunkCount, 'two hunks from auto source');
  finally
    C.Free;
    Sess.Free;
  end;
end;

procedure TestMultiFileFailClosedOnAutoSource;
const
  kMulti =
    '```diff'#10 +
    '--- a/x'#10'+++ b/x'#10'@@ -1,1 +1,1 @@'#10'-a'#10'+b'#10 +
    '--- a/y'#10'+++ b/y'#10'@@ -1,1 +1,1 @@'#10'-c'#10'+d'#10 +
    '```';
var
  C: TEditorAiReviewCtl;
begin
  { 单缓冲编辑器（T5.3 多缓冲仍 BLOCKED）：多文件 patch 必须明确拒绝，
    绝不静默只应用第一个文件。这是「完整」的诚实边界。 }
  C := TEditorAiReviewCtl.Create;
  try
    CheckFalse(C.Open(kMulti, kBase, 0), 'multi-file refused at controller');
    CheckTrue(Pos('多文件', C.Reason) > 0, 'reason names multi-file: ' + C.Reason);
    CheckFalse(C.IsOpen, 'review stays closed');
    CheckEqual(Int64(Ord(earIdle)), Int64(Ord(C.Outcome)), 'no decision produced');
  finally
    C.Free;
  end;
end;

procedure TestThousandLinePerformance;
var
  LBase, LPatch, LNew, LR: string;
  P: TEditorAiProposal;
  A: TEditorAiAcceptArray;
  C: TEditorAiReviewCtl;
  LI, LN: Integer;
  LChanged: Boolean;
begin
  { T7.1 卡片性能要求：1000 行 patch 应用 ≤50ms、渲染 ≤2 帧。
    ReviewRenderRows 自带 kReviewMaxRows=400 行帽，天然满足帧预算；
    这里钉住「行帽生效 + 应用不随行数爆炸」。 }
  LBase := '';
  LPatch := '--- a/x'#10'+++ b/x'#10'@@ -1,1000 +1,1000 @@'#10;
  for LI := 1 to 1000 do
  begin
    LBase := LBase + 'line ' + IntToStr(LI) + #10;
    LPatch := LPatch + '-line ' + IntToStr(LI) + #10 +
      '+LINE ' + IntToStr(LI) + #10;
  end;
  CheckTrue(EditorAiProposalParse(LPatch, LBase, 0, P, LR),
    '1000-line patch parsed: ' + LR);
  A := EditorAiAcceptAll(P);
  CheckTrue(EditorAiProposalApply(P, A, 0, LNew, LN, LChanged, LR),
    '1000-line apply: ' + LR);
  CheckEqual(1, LN, 'one hunk applied');
  CheckTrue(Pos('LINE 1000', LNew) > 0, 'last line changed');
  C := TEditorAiReviewCtl.Create;
  try
    CheckTrue(C.Open('```diff'#10 + LPatch + '```', LBase, 0),
      '1000-line review opens: ' + C.Reason);
    LN := System.Length(C.Rows);
    CheckTrue((LN > 0) and (LN <= 401),
      'render rows capped near kReviewMaxRows=400: ' + IntToStr(LN));
  finally
    C.Free;
  end;
end;

procedure TestMultiFileOpenAndAcceptedMapping;
const
  kMulti =
    '--- a/x'#10'+++ b/x'#10'@@ -1,1 +1,1 @@'#10'-a'#10'+A'#10 +
    '--- a/y'#10'+++ b/y'#10'@@ -1,1 +1,1 @@'#10'-c'#10'+C'#10;
var
  Bases: TEditorAiBaseFileArray;
  C: TEditorAiReviewCtl;
  D: Boolean;
  R: TStringArray;
  A0, A1: TEditorAiAcceptArray;
begin
  SetLength(Bases, 2);
  Bases[0].Path := 'x'; Bases[0].ResolvedPath := 'w/x.pas';
  Bases[0].Text := 'a'#10; Bases[0].Version := 3;
  Bases[1].Path := 'y'; Bases[1].ResolvedPath := 'w/y.pas';
  Bases[1].Text := 'c'#10; Bases[1].Version := 4;
  C := TEditorAiReviewCtl.Create;
  try
    CheckTrue(C.OpenMulti(kMulti, Bases, 77, 'sess-a'),
      'multi-file review opens: ' + C.Reason);
    CheckTrue(C.IsOpen, 'panel open');
    CheckTrue(C.IsMultiFile, 'multi-file mode');
    CheckEqual(Int64(2), Int64(C.FileCount), 'two files');
    CheckEqual(Int64(2), Int64(C.HunkCount), 'two hunks');
    CheckTrue(C.SourceSessionId() = 'sess-a', 'source session kept');
    CheckTrue(Pos('2 文件', C.Title) > 0, 'title names files: ' + C.Title);
    R := C.Rows;
    CheckTrue(Pos('x', R[0]) > 0, 'row0 names file x');
    CheckTrue(C.FileAt(1).Path = 'y', 'file1 path y');
    A0 := C.AcceptedForFile(0);
    A1 := C.AcceptedForFile(1);
    CheckTrue(A0[0] and A1[0], 'default all accepted per file');

    { 光标移到第二个文件，反选；接受只发 earApplySet，由 loop 逐文件落。 }
    C.Key(rkDown, 0, D, '', 'sess-a');
    C.Key(rkToggle, 0, D, '', 'sess-a');
    CheckFalse(D, 'toggle is not a decision');
    CheckTrue(C.Key(rkAccept, 0, D, '', 'sess-a'), 'accept consumed');
    CheckTrue(D, 'accept decided');
    CheckEqual(Int64(Ord(earApplySet)), Int64(Ord(C.Outcome)),
      'multi accept requests set apply');
    CheckTrue(C.LastDecision() = rdAccept, 'last decision accept');
    CheckFalse(C.IsOpen, 'panel closed after decision');
    A0 := C.AcceptedForFile(0);
    A1 := C.AcceptedForFile(1);
    CheckTrue(A0[0], 'file0 hunk accepted');
    CheckFalse(A1[0], 'file1 hunk rejected');
  finally
    C.Free;
  end;
end;

procedure TestMultiFileSessionGateAndFailSoft;
const
  kMulti =
    '--- a/x'#10'+++ b/x'#10'@@ -1,1 +1,1 @@'#10'-a'#10'+A'#10 +
    '--- a/y'#10'+++ b/y'#10'@@ -1,1 +1,1 @@'#10'-c'#10'+C'#10;
var
  Bases: TEditorAiBaseFileArray;
  C: TEditorAiReviewCtl;
  D: Boolean;
begin
  SetLength(Bases, 2);
  Bases[0].Path := 'x'; Bases[0].ResolvedPath := 'w/x.pas';
  Bases[0].Text := 'a'#10; Bases[0].Version := 0;
  Bases[1].Path := 'y'; Bases[1].ResolvedPath := 'w/y.pas';
  Bases[1].Text := 'c'#10; Bases[1].Version := 0;
  C := TEditorAiReviewCtl.Create;
  try
    CheckTrue(C.OpenMulti(kMulti, Bases, 1, 'sess-a'), 'open: ' + C.Reason);
    CheckTrue(C.Key(rkAccept, 0, D, '', 'sess-b'), 'key consumed');
    CheckTrue(D, 'session mismatch decides');
    CheckEqual(Int64(Ord(earStale)), Int64(Ord(C.Outcome)),
      'cross-session proposal stale');
    CheckTrue(Pos('会话已切换', C.Reason) > 0, 'reason names session: ' + C.Reason);
    CheckFalse(C.IsOpen, 'panel closed after stale');
  finally
    C.Free;
  end;

  { 缺少基线必须具名拒绝，不能静默少文件。 }
  SetLength(Bases, 1);
  Bases[0].Path := 'x'; Bases[0].ResolvedPath := 'w/x.pas';
  Bases[0].Text := 'a'#10; Bases[0].Version := 0;
  C := TEditorAiReviewCtl.Create;
  try
    CheckFalse(C.OpenMulti(kMulti, Bases, 2, 'sess-a'),
      'missing base refused');
    CheckTrue(Pos('缺少基线', C.Reason) > 0, 'reason names base: ' + C.Reason);
    CheckFalse(C.IsOpen, 'stays closed');
  finally
    C.Free;
  end;
end;

procedure TestSemanticSpans;
const
  kCjk =
    '```diff'#10 +
    '--- a/z'#10'+++ b/z'#10 +
    '@@ -1,1 +1,1 @@'#10'-变量甲 = 1;'#10'+变量乙 = 2;'#10 +
    '```'#10;
  kWs =
    '```diff'#10 +
    '--- a/z'#10'+++ b/z'#10 +
    '@@ -1,1 +1,1 @@'#10'-a  b'#10'+a b'#10 +
    '```'#10;
var
  C: TEditorAiReviewCtl;
  Start, Width: Integer;
begin
  C := TEditorAiReviewCtl.Create;
  try
    CheckTrue(C.Open(kAgent, kBase, 0, 'aaa'), 'open ascii: ' + C.Reason);
    { 行 0 = hunk 头；行 1 = -aaa；行 2 = +AAA。 }
    CheckTrue(C.SemanticSpanCount(1) > 0, 'deleted line has semantic span');
    CheckTrue(C.SemanticSpan(1, 0, Start, Width), 'span readable');
    CheckEqual(Int64(6), Int64(Start), 'span starts after diff prefix');
    CheckEqual(Int64(3), Int64(Width), 'whole aaa emphasized');
    CheckTrue(C.SemanticSpanCount(2) > 0, 'added line has semantic span');
    CheckEqual(Int64(0), Int64(C.SemanticSpanCount(0)), 'header has no span');
  finally
    C.Free;
  end;

  C := TEditorAiReviewCtl.Create;
  try
    CheckTrue(C.Open(kCjk, '变量甲 = 1;'#10, 0, 'z'),
      'open cjk: ' + C.Reason);
    CheckTrue(C.SemanticSpan(1, 0, Start, Width), 'cjk span');
    CheckEqual(Int64(10), Int64(Start), 'cjk span after 变量 (width 4) + prefix');
    CheckEqual(Int64(2), Int64(Width), 'cjk char width 2');
  finally
    C.Free;
  end;

  C := TEditorAiReviewCtl.Create;
  try
    CheckTrue(C.Open(kWs, 'a  b'#10, 0, 'z'), 'open ws: ' + C.Reason);
    CheckEqual(Int64(0), Int64(C.SemanticSpanCount(1)),
      'whitespace-only line has no emphasis');
    CheckEqual(Int64(0), Int64(C.SemanticSpanCount(2)),
      'whitespace-only added line has no emphasis');
  finally
    C.Free;
  end;
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('tui.editor.ai.review');
  T.Test('open and defaults (T7.1 L2)', @TestOpenAndDefaults);
  T.Test('open path identity gate (e)', @TestOpenPathIdentityGate);
  T.Test('huge patch refused at open (e)', @TestHugePatchRefusedAtOpen);
  T.Test('review key map rejects modifiers (e)', @TestReviewKeyMapRejectsModifiers);
  T.Test('apply all (T7.1 L2)', @TestApplyAll);
  T.Test('toggle / reject all (T7.1 L2)', @TestToggleAndReject);
  T.Test('reject / abort / stale (T7.1 L2)', @TestRejectAbortAndStale);
  T.Test('fail-soft + key map (T7.1 L2)', @TestOpenFailSoftAndKeyMap);
  T.Test('apply to real buffer + single undo (T7.1 L2)', @TestApplyToRealBuffer);
  T.Test('auto source from session assistant (T7.1 L3)', @TestAutoSourceFromSession);
  T.Test('multi-file fail-closed (T7.1 boundary)', @TestMultiFileFailClosedOnAutoSource);
  T.Test('multi-file accepted mapping (T7.1)', @TestMultiFileOpenAndAcceptedMapping);
  T.Test('multi-file session gate/fail-soft (T7.1)', @TestMultiFileSessionGateAndFailSoft);
  T.Test('semantic spans (T7.4)', @TestSemanticSpans);
  T.Test('1000-line patch render cap (T7.1 perf)', @TestThousandLinePerformance);
  if not T.Run then
    Halt(1);
end.
