program test_session;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.test,
  nextpas.core.time,
  nextpas.core.time.base,
  code888.tui.layout,
  nextpas.core.base,
  nextpas.core.encoding,
  nextpas.core.text,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.clipboard,
  nextpas.core.tui.color,
  nextpas.core.tui.event,
  nextpas.core.tui.interaction,
  nextpas.core.tui.terminal,
  nextpas.core.tui.style,
  nextpas.core.tui.image_cap,
  nextpas.core.tui.ansi.parse,
  nextpas.core.fs,
  nextpas.core.path,
  code888.session,
  code888.session.export,
  code888.session.index,
  code888.protocol,
  code888.tools,
  code888.tui.theme,
  code888.tui.editor.ai.context,  { T7.3：诊断上下文打包 }
  code888.tui.motion,
  code888.tui.scrollback.model,
  code888.tui.scrollback.types,
  code888.tui.render,
  code888.tui.img,
  code888.tui.clipimage,
  code888.tui.cliptext,
  code888.tui.app,
  code888.tui.port,
  code888.tui.app.view,
  code888.tui.app.status,
  code888.session.migration,
  code888.session.core,
  code888.tui.complete,
  code888.tui.input,
  code888.tui.tree,
  code888.tui.session,
  code888.tui.session.input,
  code888.tui.session.escarm,
  code888.tui.session.derive,
  code888.tui.session.keyroute,
  code888.tui.session.confirm.prompt,
  code888.tui.session.confirm.types,
  code888.runtime.breakpoint,
  code888.tui.session.state,
  code888.tui.session.export,
  code888.tui.session.nodemodal,
  code888.tui.settings,
  code888.tui.slash,
  code888.tui.sessiontree,
  code888.tui.foldpersist,
  code888.tui.session.clipboard,
  code888.tui.session.view.permission,
  code888.tui.session.view.plan,
  code888.tui.session.view.question,
  code888.tui.session.view.approval,
  code888.tui.session.view.subview,
  code888.tui.session.view.frame,
  code888.tui.session.view.status,
  code888.tui.session.view.slash,
  code888.tui.session.statusbar,
  code888.tui.statusproc,
  code888.tui.review,
  code888.tui.filepane,
  code888.tui.session.view.panel,
  code888.tui.loop.services,
  nextpas.core.tui.widget.file_tree,
  tuitest.fakeport,
  tuitest.pngheader,
  tuitest.rowasstring,
  code888.version;

type
  TFakeK103 = class
    Launches: Integer;
    AutoFinish: Boolean;
    Text: string;
    Err: string;
    R: TStatusCmdRunner;
    procedure Start(const ACmd: string);
  end;

procedure TFakeK103.Start(const ACmd: string);
begin
  Inc(Launches);
  if AutoFinish and (R <> nil) then
    R.FinishRun(Text, Err);
end;

var
  T: TTestSuite;

function MakeSnap(AText: string): TSessionSnapshot;
var
  S: TSessionSnapshot;
begin
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 1);
  S.Messages[0].Id := 'm1';
  S.Messages[0].Role := mrAssistant;
  SetLength(S.Messages[0].Parts, 1);
  S.Messages[0].Parts[0].Kind := pkText;
  S.Messages[0].Parts[0].Text := AText;
  Result := S;
end;

{ R-B33：单条 pending tool_use 快照（确认卡从 FMsgs 取 input）。 }
function MakeToolSnap(const ATool, AInput: string): TSessionSnapshot;
var
  S: TSessionSnapshot;
  M: TMessage;
begin
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 1);
  M := Default(TMessage);
  M.Id := 'm1';
  M.Role := mrAssistant;
  SetLength(M.Parts, 1);
  M.Parts[0].Kind := pkToolUse;
  M.Parts[0].ToolUse.Id := 'c1';
  M.Parts[0].ToolUse.Name := ATool;
  M.Parts[0].ToolUse.Input := AInput;
  M.Parts[0].ToolUse.Status := tsPending;
  S.Messages[0] := M;
  Result := S;
end;

{ 长期机制第 5 轮：构造带失败 tool_result 的快照（真 tmux 屏证据
  realuse-r5-screen.txt：step limit 失败时 banner 却给授权动作）。 }
function MakeFailSnap(const AErr: string): TSessionSnapshot;
var
  S: TSessionSnapshot;
begin
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 1);
  S.Messages[0].Id := 'm1';
  S.Messages[0].Role := mrTool;
  SetLength(S.Messages[0].Parts, 1);
  S.Messages[0].Parts[0].Kind := pkToolResult;
  S.Messages[0].Parts[0].ToolResult.Id := 'c1';
  S.Messages[0].Parts[0].ToolResult.Ok := False;
  S.Messages[0].Parts[0].ToolResult.Error := AErr;
  Result := S;
end;

{ 刀 23：图片消息 snapshot（mrUser + pkImage 单 part） }
function MakeImageSnap(const ARef: string): TSessionSnapshot;
var
  S: TSessionSnapshot;
begin
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 1);
  S.Messages[0].Id := 'm1';
  S.Messages[0].Role := mrUser;
  SetLength(S.Messages[0].Parts, 1);
  S.Messages[0].Parts[0].Kind := pkImage;
  S.Messages[0].Parts[0].ImageRef := ARef;
  Result := S;
end;

{ 去空格版行串（全角字符的 Skip 尾格会转空格，含全角文本的连续子串
  断言用本函数避开——core 标记位 cell 的 glyph 不参与匹配） }
function RowText(ABuf: TBuffer; AY: Integer): string;
var
  I: Integer;
  LG: string;
begin
  Result := '';
  for I := 0 to ABuf.Width - 1 do
  begin
    LG := CellGlyphAsString(ABuf.CellAt(I, AY)^);
    if LG <> ' ' then
      Result := Result + LG;
  end;
end;

{ R-B28：按内容定位行（布局动态后，固定行号断言改为语义定位）。 }
function FindRow(ABuf: TBuffer; const AMarker: string; AStart: Integer = 0): Integer;
var
  I: Integer;
begin
  for I := AStart to ABuf.Height - 1 do
    if (Pos(AMarker, RowAsString(ABuf, I)) > 0) or
       (Pos(AMarker, RowText(ABuf, I)) > 0) then
      Exit(I);
  Result := -1;
end;

{ R-B30：子串出现次数（确认盒 footer 单源断言用）。 }
function RB30Count(const S, ASub: string): Integer;
var
  I, J: Integer;
begin
  Result := 0;
  I := 1;
  while I <= System.Length(S) do
  begin
    J := Pos(ASub, System.Copy(S, I, MaxInt));
    if J = 0 then
      Break;
    Inc(Result);
    I := I + J + System.Length(ASub) - 1;
  end;
end;

function AllAsString(ABuf: TBuffer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to ABuf.Height - 1 do
    Result := Result + #10 + RowAsString(ABuf, I);
end;

{ R-B68：按**单元格**取一行文本（列精确）。`RowAsString` 返回 UTF-8 字节串，
  `Pos` 得到的是**字节**下标——框线 `│` 是 3 字节，拿它当列点鼠标会偏几位
  （本轮实测：`[x]` 真实列 90，`Pos` 给出 91，点 92 落在框外）。 }
function CellTextAt(ABuf: TBuffer; AX, AY, AN: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to AN - 1 do
    Result := Result + CellGlyphAsString(ABuf.CellAt(AX + I, AY)^);
end;

{ 在 AY 行找 AStr 的起始**列**（-1 未命中）。 }
function FindCellCol(ABuf: TBuffer; AY: Integer; const AStr: string): Integer;
var
  C, N: Integer;
begin
  Result := -1;
  N := System.Length(AStr);
  if N = 0 then
    Exit;
  for C := 0 to ABuf.Width - N do
    if CellTextAt(ABuf, C, AY, N) = AStr then
      Exit(C);
end;

{ R-B66：只取模态框内的列（100 列终端下盒 X=8、宽 84 → 列 9..90）。
  背后滚动区也会画工具名，不切列会得到恒真的污染断言。 }
function ModalSliceHas(ABuf: TBuffer; const AMarker: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to ABuf.Height - 1 do
    if Pos(AMarker, System.Copy(RowAsString(ABuf, I), 9, 82)) > 0 then
      Exit(True);
end;

{ 全角安全的整屏行串（去空格 + 去 Skip 尾格 → 中英连续子串可断言；
  与 RowText 同形，跨行拼接供含中文的整屏断言用） }
function AllText(ABuf: TBuffer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to ABuf.Height - 1 do
    Result := Result + #10 + RowText(ABuf, I);
end;

{ S15 子代理面板：状态点 + 名称 + 耗时（右对齐）；空态整块隐藏；截断 }
procedure TestSubagentsPanel;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Ext: TTuiSideExt;
  Sub: TSubagentInfo;
  R: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello'));
  { 空态：无 Subagents 标题 }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 60), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('Subagents', AllAsString(B)) = 0, 'empty hides panel');
  { 注入 3 条：running / done / failed }
  Ext := Default(TTuiSideExt);
  SetLength(Ext.Subagents, 3);
  Sub.Id := 's1'; Sub.Name := 'agent-fix-build';
  Sub.Status := ssRunning; Sub.StartedAt := 5;
  Ext.Subagents[0] := Sub;
  Sub.Id := 's2'; Sub.Name := 'agent-search-api';
  Sub.Status := ssDone; Sub.StartedAt := 120; Sub.DoneAt := 240;
  Ext.Subagents[1] := Sub;
  Sub.Id := 's3'; Sub.Name := 'agent-tests';
  Sub.Status := ssFailed; Sub.StartedAt := 0;
  Ext.Subagents[2] := Sub;
  Sess.UpdateSide(Ext);
  Sess.NowSeconds := 47;
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 60), TCell(CELL_EMPTY));
  Sess.Render(B);
  R := AllAsString(B);
  CheckTrue(Pos('Subagents', R) > 0, 'panel title shown');
  CheckTrue(Pos('●', R) > 0, 'running dot');
  CheckTrue(Pos('agent-fix-build', R) > 0, 'running name');
  CheckTrue(Pos('42s', R) > 0, 'running elapsed 47-5=42s');
  CheckTrue(Pos('○', R) > 0, 'done dot');
  CheckTrue(Pos('2m 0s', R) > 0, 'done elapsed 120s = 2m 0s');
  CheckTrue(Pos('✗', R) > 0, 'failed dot');
  { 长名截断 }
  Ext.Subagents[0].Name := 'agent-with-a-very-long-task-summary-that-overflows';
  Sess.UpdateSide(Ext);
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 60), TCell(CELL_EMPTY));
  Sess.Render(B);
  R := AllAsString(B);
  CheckTrue(Pos('agent-with-a-very-long-task-summary-that-overflows', R) = 0,
    'long name truncated');
  Sess.Free;
  B.Free;
end;


{ SESSION-TREE 左栏：真实帧路径 + 真实键路（SESSION-TREE.md §2/§6，
  验收 AC1/AC2）。数据经 SetTreeSessions 注入（loop 侧唯一入口，等价
  bridge ListRecent 只读面）；渲染与键路都走 TuiSession 的 shipped 入口。 }
function MkTreeMetas(AN: Integer): TSessionMetaArray;
var
  A: TSessionMetaArray;
  I: Integer;
begin
  SetLength(A, AN);
  for I := 0 to AN - 1 do
  begin
    A[I] := Default(TSessionMeta);
    A[I].Id := 's' + IntToStr(I);
    A[I].Title := '会话标题 ' + IntToStr(I);
    A[I].MessageCount := 4;
    A[I].WorkspaceKey := 'proj' + IntToStr(I div 4);
    A[I].Root := '/home/u/projects/proj' + IntToStr(I div 4);
    { 摘要行只读面（写侧派生随 meta 落盘；此处按 Id 注入可断言值） }
    A[I].LastUserText := '摘要' + IntToStr(I);
    A[I].Rounds := I + 1;
    { 同一时刻 → 同档内保序（TreeSort 稳定），下标与 Id 一一对应，
      便于键路断言读懂 }
    A[I].UpdatedAt := '2026-09-24T10:00:00Z';
  end;
  Result := A;
end;

function MkTreeSnap(const AId: string): TSessionSnapshot;
begin
  Result := MakeSnap('tree session');
  Result.Id := AId;
end;

procedure TestSessionTreeFrame;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  N, I: Integer;
  R: string;
  LFoundThumb: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MkTreeSnap('s0'));
  { 12 会话 / 3 项目 = 3 + 12×3 = 39 行，远超 40 高屏的内容视口 → 溢出 }
  Sess.SetTreeSessions(MkTreeMetas(12));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 40), TCell(CELL_EMPTY));
  Sess.Render(B);
  { 宽屏出树 }
  CheckTrue(Sess.TreeVisible, 'wide viewport shows tree');
  R := AllText(B);
  CheckTrue(Pos('Agents', R) > 0, 'toolbar row painted');
  CheckTrue(Pos('搜索会话…', R) > 0, 'search row painted');
  CheckTrue(Pos('▼proj0·4', R) > 0, 'project header painted');
  CheckTrue(Pos('├─○会话标题0', R) > 0, 'session title row painted');
  { 摘要1/摘要2：末条 user 文本 + 轮数段（只读面供给后不再留白） }
  CheckTrue(Pos('摘要0', R) > 0, 'summary1 row painted from meta');
  CheckTrue(Pos('1轮', R) > 0, 'summary2 carries rounds from meta');
  { 溢出：内容末列（x=30，末列 x=31 让给画布）画滚动条拇指 }
  LFoundThumb := False;
  for I := 0 to 39 do
    if (CellGlyphAsString(B.CellAt(30, I)^) = '█') or
       (CellGlyphAsString(B.CellAt(30, I)^) = '│') then
      LFoundThumb := True;
  CheckTrue(LFoundThumb, 'overflow draws scrollbar in last column');
  { ← 折叠光标所在项目；重复 ← 不再翻转；→ 展开回去 }
  Sess.ApplyEvent(KeyCodeEvent(kcRight, []).Key, Fx);
  CheckEqual(0, System.Length(Sess.State.Tree.Collapsed),
    'right on expanded project is a no-op');
  Sess.ApplyEvent(KeyCodeEvent(kcLeft, []).Key, Fx);
  CheckEqual(1, System.Length(Sess.State.Tree.Collapsed), 'left collapses project');
  Sess.Render(B);
  CheckTrue(Pos('▶proj0·4', AllText(B)) > 0, 'collapsed arrow painted');
  CheckTrue(Pos('会话标题3', AllText(B)) = 0, 'collapsed hides children');
  Sess.ApplyEvent(KeyCodeEvent(kcLeft, []).Key, Fx);
  CheckEqual(1, System.Length(Sess.State.Tree.Collapsed),
    'left on collapsed project is a no-op');
  Sess.ApplyEvent(KeyCodeEvent(kcRight, []).Key, Fx);
  CheckEqual(0, System.Length(Sess.State.Tree.Collapsed), 'right expands again');
  Sess.Render(B);
  CheckTrue(Pos('会话标题3', AllText(B)) > 0, 'expanded shows children');
  { 键路：↓ ×3 选中推进（钳制不回绕），↑ 回退，Home/End 跳首尾 }
  N := Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckTrue(N = 0, 'tree move emits no effect');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckEqual(3, Sess.State.Tree.Sel, 'down moves selection');
  Sess.ApplyEvent(KeyCodeEvent(kcUp, []).Key, Fx);
  CheckEqual(2, Sess.State.Tree.Sel, 'up moves back');
  { 视口跟随：End 跳到尾会话并滚到可见 }
  Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
  CheckEqual(11, Sess.State.Tree.Sel, 'end jumps to last');
  Sess.Render(B);
  CheckTrue(Pos('会话标题11', AllText(B)) > 0, 'viewport follows to tail');
  Sess.ApplyEvent(KeyCodeEvent(kcHome, []).Key, Fx);
  CheckEqual(0, Sess.State.Tree.Sel, 'home jumps to first');
  Sess.Render(B);
  CheckTrue(Pos('会话标题0', AllText(B)) > 0, 'viewport follows to head');
  { 钳制：↓ 到底不回绕到 0 }
  Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckEqual(11, Sess.State.Tree.Sel, 'down clamps at tail (no wrap)');
  Sess.ApplyEvent(KeyCodeEvent(kcHome, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcUp, []).Key, Fx);
  CheckEqual(0, Sess.State.Tree.Sel, 'up clamps at head (no wrap)');
  { Enter：经 runtime 窄口发 efResumeSession（TUI 不持可写 Session） }
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(1, N, 'enter emits one effect');
  CheckTrue(Fx[0].Kind = efResumeSession, 'enter resumes through narrow port');
  CheckEqual('s1', Fx[0].Payload, 'resume payload = selected id');
  { Enter 选中当前会话 = 空转（无窄口调用） }
  Sess.ApplyEvent(KeyCodeEvent(kcHome, []).Key, Fx);
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(0, N, 'enter on current session is a no-op');
  Sess.Free;
  B.Free;
end;

{ SESSION-TREE 搜索域（§6 搜索段）：Ctrl+F / 点搜索框激活 → 打字实时收窄
  可见树（标题 + 摘要）→ 退格放宽 / Esc 清空 / Enter 提交恢复；聚焦时字符
  不落 composer、其余键不误触全局快捷键；点内容面退出焦点。 }
procedure TestSessionTreeSearch;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  R: TRect;

  { 键路注入：本仓另有 code888.protocol.types.TEvent，故显式限定 core
    事件类型；Ch 需手工填（KeyCodeEvent 只填 Code/Modifiers）。三个注入器都
    回传 ApplyEvent 的返回值 = **effect 条数**（0 = 纯状态变化不发窄口）。 }
  function Key(ACode: TKeyCodeKind; AMods: TKeyModifiers): Integer;
  var
    LEv: nextpas.core.tui.event.TEvent;
  begin
    LEv := KeyCodeEvent(ACode, AMods);
    Result := Sess.ApplyEvent(LEv.Key, Fx);
  end;

  function TypeChar(ACh: Char; AMods: TKeyModifiers): Integer;
  var
    LEv: nextpas.core.tui.event.TEvent;
  begin
    LEv := KeyCodeEvent(kcChar, AMods);
    LEv.Key.Ch := Ord(ACh);
    Result := Sess.ApplyEvent(LEv.Key, Fx);
  end;

  procedure TypeStr(const AText: string);
  var
    LEv: nextpas.core.tui.event.TEvent;
    LI: Integer;
  begin
    { Ch 按契约是 **UCS-4 码位**（不是字节），故按码位取——直接
      Ord(AText[LI]) 会喂字节，让被测的 UTF-8 编码路径二次编码成乱码。
      注意 UTF8CodePointAt 的下标是 **0 基**（core 实现 LCurrent = AIndex）。 }
    for LI := 0 to Integer(UTF8CodePointCount(PByte(AText),
      System.Length(AText))) - 1 do
    begin
      LEv := KeyCodeEvent(kcChar, []);
      LEv.Key.Ch := UTF8CodePointAt(AText, LI);
      Sess.ApplyEvent(LEv.Key, Fx);
    end;
  end;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MkTreeSnap('s0'));
  Sess.SetTreeSessions(MkTreeMetas(12));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 40), TCell(CELL_EMPTY));
  Sess.Render(B);
  R := Sess.TreeBandRect;

  { 未聚焦：占位符上屏，全量会话可见 }
  CheckTrue(Pos('搜索会话…', AllText(B)) > 0, 'search placeholder painted');
  CheckTrue(Pos('会话标题3', AllText(B)) > 0, 'all sessions before filter');

  { Ctrl+F 激活：光标块 + esc 提示上屏。**纯状态变化必须零 effect**——
    ApplyEvent 的返回值是 effect 条数，loop 按它逐条发；多回 1 会去发一条
    从未写进 AEffects 的栈垃圾（实测崩在 EffectToPort）。}
  CheckEqual(0, TypeChar('f', [kmCtrl]), 'ctrl+f emits no effect');
  CheckTrue(Sess.TreeSearchActive, 'ctrl+f focuses search');
  Sess.Render(B);
  CheckTrue(Pos('▏', AllText(B)) > 0, 'focus draws cursor block');
  CheckTrue(Pos('esc', AllText(B)) > 0, 'focus draws esc hint');

  { 打字进过滤串，**不进 composer**；实时收窄可见树。标题形如
    '会话标题 1'（标题与序号间有空格），故过滤串取其中的子串 '标题 1'。}
  TypeStr('标题 1');
  CheckEqual('标题 1', Sess.State.Tree.Filter, 'typed filter lands on tree');
  CheckEqual('', Sess.State.Composer.Input.Text,
    'typing does not reach composer');
  Sess.Render(B);
  { '标题 1' 是子串 → 命中会话 1 / 10 / 11 三条 }
  CheckTrue(Pos('会话标题1', AllText(B)) > 0, 'match visible');
  CheckTrue(Pos('会话标题11', AllText(B)) > 0, 'substring match kept');
  CheckTrue(Pos('会话标题2', AllText(B)) = 0, 'non-match hidden');
  { 过滤后只剩 3 条（标题 1 / 10 / 11），项目计数同步收窄 }
  CheckTrue(Pos('proj0·1', AllText(B)) > 0, 'project count follows filter');
  { 选中按 Id 保持：原选中 s0 不在过滤结果里 → 落到首个可见 }
  CheckEqual(0, Sess.State.Tree.Sel, 'selection falls to first visible');
  { 过滤到 0 条：整列铺底，不留上一帧残留行 }
  TypeStr('不存在');
  Sess.Render(B);
  CheckTrue(Pos('会话标题1', AllText(B)) = 0, 'empty filter clears stale rows');
  CheckTrue(Pos('proj0·', AllText(B)) = 0, 'no project header when empty');
  { 退格回到 3 条，再退到全量 }
  while Sess.State.Tree.Filter <> '标题 1' do
    Key(kcBackspace, []);
  Sess.Render(B);
  CheckTrue(Pos('会话标题11', AllText(B)) > 0, 'backspace restores subset');
  CheckTrue(Pos('会话标题2', AllText(B)) = 0, 'subset still hides others');
  Key(kcBackspace, []);
  CheckEqual('标题 ', Sess.State.Tree.Filter, 'backspace drops last char');
  { 串已空时退格吞键零副作用（不退到 composer）}
  while Sess.State.Tree.Filter <> '' do
    Key(kcBackspace, []);
  CheckEqual(0, Key(kcBackspace, []), 'backspace on empty emits no effect');
  CheckEqual('', Sess.State.Tree.Filter, 'backspace on empty stays empty');
  CheckEqual('', Sess.State.Composer.Input.Text,
    'backspace on empty does not reach composer');
  CheckTrue(Sess.TreeSearchActive, 'backspace on empty keeps focus');

  { 聚焦时其余键不误触全局快捷键 }
  CheckEqual(0, TypeChar('f', [kmCtrl]), 'ctrl+f swallowed emits no effect');
  CheckTrue(Sess.TreeSearchActive, 'ctrl+f swallowed while focused');
  CheckEqual(0, TypeChar('p', [kmCtrl]), 'shortcut swallowed emits no effect');
  CheckEqual('', Sess.State.Composer.Input.Text,
    'shortcut swallowed while focused');
  CheckEqual('', Sess.State.Tree.Filter, 'shortcut does not filter');

  { Esc：清空过滤串 + 退出焦点，全量回来 }
  CheckEqual(0, Key(kcEsc, []), 'esc emits no effect');
  CheckFalse(Sess.TreeSearchActive, 'esc unfocuses');
  CheckEqual('', Sess.State.Tree.Filter, 'esc clears filter');
  Sess.Render(B);
  CheckTrue(Pos('会话标题2', AllText(B)) > 0, 'esc restores all');

  { 摘要过滤：'摘要5' 只命中会话 5（summary1 = '摘要' + 序号；注意 '摘要1'
    会连带命中 10/11，故这里取无歧义的 5）}
  TypeChar('f', [kmCtrl]);
  TypeStr('摘要5');
  CheckEqual('摘要5', Sess.State.Tree.Filter, 'summary filter typed');
  Sess.Render(B);
  CheckTrue(Pos('摘要5', AllText(B)) > 0, 'summary match visible');
  CheckTrue(Pos('会话标题2', AllText(B)) = 0, 'summary filter hides others');
  { Enter 提交：退出聚焦保留过滤串 + 经窄口恢复唯一命中会话 }
  Fx[0].Kind := efNone;
  Key(kcEnter, []);
  CheckFalse(Sess.TreeSearchActive, 'enter unfocuses');
  CheckEqual('摘要5', Sess.State.Tree.Filter, 'enter keeps filter');
  CheckTrue(Fx[0].Kind = efResumeSession, 'enter resumes via narrow port');
  CheckEqual('s5', Fx[0].Payload, 'enter resumes the single match');

  { 鼠标：点搜索框聚焦；再点内容面（会话行）退出焦点 }
  Sess.ApplyMouseEffect(mkDown, mbLeft, R.X + 6, R.Y + kTreeSearchRowY, 0, Fx);
  CheckTrue(Sess.TreeSearchActive, 'click search row focuses');
  Sess.ApplyMouseEffect(mkDown, mbLeft, R.X + 6, R.Y + kTreeChromeRows + 1, 0,
    Fx);
  CheckFalse(Sess.TreeSearchActive, 'click session row unfocuses');

  { 退出后字符归 composer（域已释放）：Enter 保留的过滤串不再被追加 }
  TypeChar('x', []);
  CheckEqual('摘要5', Sess.State.Tree.Filter, 'after exit chars skip the filter');
  CheckTrue(Sess.State.Composer.Input.Text <> '',
    'after exit chars reach composer');

  Sess.Free;
  B.Free;
end;

procedure TestSessionTreeNarrow;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MkTreeSnap('s0'));
  Sess.SetTreeSessions(MkTreeMetas(4));
  { 窄屏：不出树，主列不右移，键路照常落后续（↓ 落 scrollback 滚动） }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckFalse(Sess.TreeVisible, 'narrow viewport hides tree');
  CheckTrue(Pos('Agents', AllText(B)) = 0, 'narrow paints no tree');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckEqual(0, Sess.State.Tree.Sel, 'narrow keys do not move tree selection');
  Sess.Free;
  B.Free;
end;

{ SESSION-TREE 鼠标面：带归属 + 点会话行/项目头/[+] + 带内滚轮 + 树内
  滚动条 + hover 落账。带内事件整体归树（滚轮不滚消息），带外照旧。 }
procedure TestSessionTreeMouse;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  R: TRect;
  LY0, LVisH, I: Integer;
  LRedraw: Boolean;
  LHit: TTreeHit;
  LTop0, LOff0: Int64;
  LEmitted: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MkTreeSnap('s0'));
  Sess.SetTreeSessions(MkTreeMetas(12));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 40), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.TreeVisible, 'wide viewport shows tree');
  R := Sess.TreeBandRect;
  CheckEqual(0, R.X, 'tree band at left edge');
  CheckTrue(R.Width = 32, 'tree band width 32');
  LY0 := R.Y + kTreeChromeRows;   { 内容首行（项目头）绝对行 }
  LVisH := R.Height - kTreeChromeRows;

  { 点会话行：选中 + 窄口 efResumeSession（单击即切，锚 opencode 列表）。
    当前会话是 s0（快照 Id），故先点 s1（下一行块 = s0 三行之后）拿恢复，
    再点 s0 验 no-op 规则。}
  Fx[0].Kind := efNone;
  LRedraw := Sess.ApplyMouseEffect(mkDown, mbLeft, 6, LY0 + 4, 0, Fx);
  CheckTrue(LRedraw, 'click session row needs redraw');
  CheckTrue(Fx[0].Kind = efResumeSession, 'click resumes through narrow port');
  CheckEqual('s1', Fx[0].Payload, 'click payload = clicked id');
  CheckEqual(1, Sess.State.Tree.Sel, 'click moves cursor to clicked row');
  { 点当前会话 = 空转（零窄口调用，与键路 Enter 同一 no-op 规则）}
  Fx[0].Kind := efNone;
  LRedraw := Sess.ApplyMouseEffect(mkDown, mbLeft, 6, LY0 + 1, 0, Fx);
  CheckTrue(Fx[0].Kind = efNone, 'click current session is a no-op');
  CheckFalse(LRedraw, 'click current session needs no redraw');
  { 点摘要行同属该会话（三行一块，锚 grok 行级命中）}
  Fx[0].Kind := efNone;
  Sess.ApplyMouseEffect(mkDown, mbLeft, 6, LY0 + 5, 0, Fx);
  CheckTrue(Fx[0].Kind = efResumeSession, 'summary row hits same session');
  CheckEqual('s1', Fx[0].Payload, 'summary row payload same session');

  { 点项目头：折叠/展开（锚 opencode 侧栏 ▼/▶ 点按）}
  Fx[0].Kind := efNone;
  LRedraw := Sess.ApplyMouseEffect(mkDown, mbLeft, 6, LY0, 0, Fx);
  CheckTrue(LRedraw, 'click project header needs redraw');
  { S45b：折叠动作发 efTreeFoldSave（载荷 = 归一后的折叠集 JSON）落盘 }
  CheckTrue(Fx[0].Kind = efTreeFoldSave, 'project click emits fold save');
  CheckEqual(TuiFoldIdsToJson(Sess.State.Tree.Collapsed), Fx[0].Payload,
    'fold save payload = collapsed set');
  CheckEqual(1, System.Length(Sess.State.Tree.Collapsed),
    'click project header collapses');
  Sess.Render(B);
  CheckTrue(Pos('▶proj0·4', AllText(B)) > 0, 'collapsed arrow painted');
  Sess.ApplyMouseEffect(mkDown, mbLeft, 6, LY0, 0, Fx);
  CheckEqual(0, System.Length(Sess.State.Tree.Collapsed),
    'click again expands');

  { 点工具栏 '[+]'：新建会话（无载荷 efNewSession，与 /new 同一窄口）}
  Fx[0].Kind := efNone;
  LRedraw := Sess.ApplyMouseEffect(mkDown, mbLeft, R.X + 28, R.Y, 0, Fx);
  CheckTrue(Fx[0].Kind = efNewSession, 'click [+] emits new session');
  CheckEqual('', Fx[0].Payload, 'new session effect carries no payload');

  { 带内滚轮：只滚树，不滚消息（按带分轨）}
  LTop0 := Sess.TreeTopRow;
  LOff0 := Sess.State.View.Offset;
  LRedraw := Sess.ApplyMouseEffect(mkScrollDown, mbLeft, 6, LY0 + 1, 0, Fx);
  CheckTrue(LRedraw, 'wheel in band needs redraw');
  CheckTrue(Sess.TreeTopRow > LTop0, 'wheel scrolls the tree');
  { S45k：步长钉死。既有断言只判「动了」，把树带滚轮行数从 3 改成 5 照样绿
    ——S45k 拿它当负例时实测 45/0 纹丝不动。期望值用 shipped 的
    TreeWheelLines + shipped 的配置常量算出，不硬编码。}
  CheckEqual(LTop0 + TreeWheelLines(CODE888_TUI_SCROLL_WHEEL_LINES, LVisH),
    Sess.TreeTopRow, 'wheel steps exactly the configured wheel lines');
  CheckEqual(LOff0, Sess.State.View.Offset, 'wheel in band leaves messages');
  { T-34：`tui.scroll.step` 现在是真实消费者（不再只认编译期常量）——
    装配写 5 行后同一次滚轮走 5 行；setter 钳 1..100。 }
  Sess.SetScrollWheelLines(5);
  LTop0 := Sess.TreeTopRow;
  Sess.ApplyMouseEffect(mkScrollDown, mbLeft, 6, LY0 + 1, 0, Fx);
  CheckEqual(LTop0 + TreeWheelLines(5, LVisH), Sess.TreeTopRow,
    'wheel honors configured scroll.step');
  Sess.SetScrollWheelLines(0);
  CheckEqual(1, Sess.State.ScrollWheelLines, 'scroll.step clamps low');
  Sess.SetScrollWheelLines(1000);
  CheckEqual(100, Sess.State.ScrollWheelLines, 'scroll.step clamps high');
  Sess.SetScrollWheelLines(CODE888_TUI_SCROLL_WHEEL_LINES);
  { 滚到顶后钳制，不越界 }
  for I := 1 to 40 do
    Sess.ApplyMouseEffect(mkScrollUp, mbLeft, 6, LY0 + 1, 0, Fx);
  CheckEqual(0, Sess.TreeTopRow, 'wheel clamps at top');
  CheckEqual(LOff0, Sess.State.View.Offset, 'wheel never scrolls messages');

  { 带外滚轮：不动树（本快照仅 1 条消息、消息区不可滚，故只断言树侧
    「不被带外滚轮带走」这半边；可滚消息区的另一半由既有滚动门测覆盖）}
  LTop0 := Sess.TreeTopRow;
  Sess.ApplyMouseEffect(mkScrollDown, mbLeft, R.X + R.Width + 8,
    LY0 + 1, 0, Fx);
  CheckTrue(Sess.TreeTopRow = LTop0, 'wheel outside band leaves the tree');

  { hover：命中面变化才重渲（锚 grok hovered_row_id 语义）}
  LHit := Sess.TreeHoverHit;
  CheckTrue(LHit.Kind = thkNone, 'hover starts empty');
  LRedraw := Sess.ApplyMouseEffect(mkMoved, mbLeft, 6, LY0 + 1, 0, Fx);
  CheckTrue(LRedraw, 'first hover needs redraw');
  LHit := Sess.TreeHoverHit;
  CheckTrue(LHit.Kind = thkSession, 'hover tracks session row');
  CheckEqual(0, LHit.Session, 'hover row is the first session');
  LRedraw := Sess.ApplyMouseEffect(mkMoved, mbLeft, 8, LY0 + 1, 0, Fx);
  CheckFalse(LRedraw, 'same row hover does not redraw');
  LRedraw := Sess.ApplyMouseEffect(mkMoved, mbLeft, 6, LY0 + 4, 0, Fx);
  CheckTrue(LRedraw, 'hover moving to another row redraws');
  LHit := Sess.TreeHoverHit;
  CheckEqual(1, LHit.Session, 'hover follows to the new row');
  { 移出带外 → 清 hover（高亮不得留在树上）}
  LRedraw := Sess.ApplyMouseEffect(mkMoved, mbLeft, R.X + R.Width + 8,
    LY0 + 1, 0, Fx);
  CheckTrue(LRedraw, 'leaving band clears hover (redraw)');
  CheckTrue(Sess.TreeHoverHit.Kind = thkNone, 'hover cleared outside band');

  { 树内滚动条：槽位点击翻页 + 拇指拖动（几何全走 TuiScrollCtrl）}
  LTop0 := Sess.TreeTopRow;
  Fx[0].Kind := efNone;
  LRedraw := Sess.ApplyMouseEffect(mkDown, mbLeft, R.X + R.Width - 2,
    R.Y + R.Height - 1, 0, Fx);
  CheckTrue(LRedraw, 'scrollbar track click needs redraw');
  CheckTrue(Sess.TreeTopRow > LTop0, 'scrollbar track click pages down');
  { 回到顶部：拇指落在轨首行，再按住拖到底（拖拽目标与拇指位置无关，
    拖动按指针 Y 直接映射 offset）}
  for I := 1 to 40 do
    Sess.ApplyMouseEffect(mkScrollUp, mbLeft, 6, LY0 + 1, 0, Fx);
  CheckEqual(0, Sess.TreeTopRow, 'back to top for thumb grab');
  LTop0 := Sess.TreeTopRow;
  Sess.ApplyMouseEffect(mkDown, mbLeft, R.X + R.Width - 2, R.Y + 4, 0, Fx);
  LRedraw := Sess.ApplyMouseEffect(mkDrag, mbLeft, R.X + R.Width - 2,
    R.Y + R.Height - 1, 0, Fx);
  CheckTrue(LRedraw, 'thumb drag needs redraw');
  CheckTrue(Sess.TreeTopRow > LTop0, 'thumb drag moves viewport');
  { 释放后拖拽态清零：再拖不再生效（僵死拖拽自愈）}
  LTop0 := Sess.TreeTopRow;
  Sess.ApplyMouseEffect(mkUp, mbLeft, R.X + R.Width - 2, R.Y + R.Height - 1,
    0, Fx);
  LRedraw := Sess.ApplyMouseEffect(mkDrag, mbLeft, R.X + R.Width - 2,
    R.Y + 4, 0, Fx);
  CheckTrue(Sess.TreeTopRow = LTop0, 'drag after release is inert');
  { 带外按下即终止僵死拖拽（grok：终端合并/SSH 丢 Up 的自愈）}
  LEmitted := Sess.TreeMouseAt(R.X + R.Width + 8, LY0 + 1);
  CheckFalse(LEmitted, 'outside the band is not tree territory');
  { T-34：`tui.mouse=false` → 两个鼠标入口整体失活（零状态变化），
    重新开启后恢复。 }
  for I := 1 to 40 do
    Sess.ApplyMouseEffect(mkScrollUp, mbLeft, 6, LY0 + 1, 0, Fx);
  Sess.SetMouseEnabled(False);
  LTop0 := Sess.TreeTopRow;
  LRedraw := Sess.ApplyMouseEffect(mkScrollDown, mbLeft, 6, LY0 + 1, 0, Fx);
  CheckFalse(LRedraw, 'mouse disabled: wheel ignored');
  CheckEqual(LTop0, Sess.TreeTopRow, 'mouse disabled: tree unchanged');
  LRedraw := Sess.ApplyMouse(mkScrollDown, mbLeft, 6, LY0 + 1, 0);
  CheckFalse(LRedraw, 'mouse disabled: effect-less entry ignored');
  Sess.SetMouseEnabled(True);
  LRedraw := Sess.ApplyMouseEffect(mkScrollDown, mbLeft, 6, LY0 + 1, 0, Fx);
  CheckTrue(LRedraw, 'mouse re-enabled: wheel works again');

  Sess.Free;
  B.Free;
end;

{ 行内子串首列（-1 = 该行无此子串）；供列位断言避开全角 Skip 尾格。 }
function ColOf(ABuf: TBuffer; AY: Integer; const AText: string): Integer;
var
  R: string;
begin
  R := RowAsString(ABuf, AY);
  Result := Pos(AText, R) - 1;
end;

{ 行内列区间切片（[AFrom, ATo]，AFrom/ATo 为列号；越界自动收口）。 }
function RowSlice(ABuf: TBuffer; AY, AFrom, ATo: Integer): string;
var
  R: string;
  LFrom, LTo: Integer;
begin
  R := RowAsString(ABuf, AY);
  LFrom := AFrom + 1;
  if LFrom < 1 then
    LFrom := 1;
  LTo := ATo + 1;
  if LTo > System.Length(R) then
    LTo := System.Length(R);
  if LTo < LFrom then
    Exit('');
  Result := System.Copy(R, LFrom, LTo - LFrom + 1);
end;

{ SESSION-TREE：主列左缘（左树在场 = 32）。消息行、请求窗边框、悬停/
  点击命中的文本列都以主列左缘为基准——左树带与消息区互不覆盖。 }
procedure TestSessionTreeMainColumn;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  LC, I: Integer;
  LFound: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Snap := MakeSnap('main column text');
  Snap.Id := 's0';
  Sess.SetSnapshot(Snap);
  Sess.SetTreeSessions(MkTreeMetas(4));
  { 宽屏：树在左，消息从主列左缘起画（请求窗顶边含消息摘要） }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 40), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.TreeVisible, 'wide viewport shows tree');
  { 消息首行位置 + 列位：整屏前 12 行里找首次出现，列位须 ≥ 树宽 32 }
  LFound := -1;
  for I := 0 to 11 do
  begin
    LC := ColOf(B, I, 'main column text');
    if LC >= 0 then
    begin
      LFound := I;
      Break;
    end;
  end;
  CheckTrue(LFound >= 0, 'message text painted');
  if LFound >= 0 then
    CheckTrue(ColOf(B, LFound, 'main column text') >= 32,
      'message starts right of the tree column');
  { 树带（x 0..31）不得出现消息文本：树 chrome 与内容行逐行查 }
  for I := 0 to 9 do
    CheckEqual(0, Pos('main column text', RowSlice(B, I, 0, 31)),
      'tree band free of message text');
  { 窄屏无树：主列左缘 = 0，消息行贴左（既有行为不变） }
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckFalse(Sess.TreeVisible, 'narrow viewport hides tree');
  LFound := -1;
  for I := 0 to 11 do
    if ColOf(B, I, 'main column text') >= 0 then
    begin
      LFound := I;
      Break;
    end;
  CheckTrue(LFound >= 0, 'narrow message painted');
  if LFound >= 0 then
    CheckEqual(0, ColOf(B, LFound, 'main column text'),
      'narrow message starts at x=0');
  Sess.Free;
  B.Free;
end;

{ L4 窄屏抽屉覆盖层（shipped Render/ApplyEvent 真路径）：Ctrl+B 开（dim 覆盖
  + 树工具栏出现 + 内联树仍隐藏）、Esc 关（零 effect）、Tab 环内吞（子视图
  不动、抽屉仍开）、主列不挤压（关后消息回 x=0 未移位）、宽屏内联不变
  （Ctrl+B 不截胡、树仍在主列左 32）。 }
procedure TestDrawerOpenNarrow;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  I, LFound: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('main column text'));
  Sess.SetTreeSessions(MkTreeMetas(4));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 20), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckFalse(Sess.TreeVisible, 'drawer: narrow hides inline tree');
  CheckFalse(Sess.DrawerIsOpen, 'drawer: closed initially');
  LFound := -1;
  for I := 0 to 11 do
    if ColOf(B, I, 'main column text') = 0 then
    begin
      LFound := I;
      Break;
    end;
  CheckTrue(LFound >= 0, 'drawer: narrow message at x=0');
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), [kmCtrl]).Key, Fx);
  CheckTrue(Sess.DrawerIsOpen, 'drawer: ctrl+b opens');
  Sess.Render(B);
  CheckTrue(Pos('Agents', AllText(B)) > 0, 'drawer: tree toolbar painted');
  CheckFalse(Sess.TreeVisible, 'drawer: inline tree stays hidden');
  Sess.Free;
  B.Free;
end;

procedure TestDrawerEscClose;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('main column text'));
  Sess.SetTreeSessions(MkTreeMetas(4));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 20), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), [kmCtrl]).Key, Fx);
  Sess.Render(B);
  CheckTrue(Sess.DrawerIsOpen, 'drawer-esc: open precondition');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual(0, N, 'drawer-esc: close emits no effects');
  CheckFalse(Sess.DrawerIsOpen, 'drawer-esc: esc closes');
  Sess.Render(B);
  CheckTrue(Pos('Agents', AllText(B)) = 0, 'drawer-esc: toolbar gone');
  Sess.Free;
  B.Free;
end;

procedure TestDrawerTabSwallowed;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  LSub: TTuiSubview;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('main column text'));
  Sess.SetTreeSessions(MkTreeMetas(4));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 20), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), [kmCtrl]).Key, Fx);
  Sess.Render(B);
  CheckTrue(Sess.DrawerIsOpen, 'drawer-tab: open precondition');
  LSub := Sess.State.Subview;
  Sess.ApplyEvent(KeyCodeEvent(kcTab, []).Key, Fx);
  Sess.Render(B);
  CheckTrue(Sess.DrawerIsOpen, 'drawer-tab: tab keeps drawer open');
  CheckTrue(Sess.State.Subview = LSub, 'drawer-tab: subview untouched');
  CheckTrue(Pos('Agents', AllText(B)) > 0, 'drawer-tab: toolbar still painted');
  Sess.Free;
  B.Free;
end;

procedure TestDrawerNeverSqueeze;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  I, R, LFound: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('main column text'));
  Sess.SetTreeSessions(MkTreeMetas(4));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 20), TCell(CELL_EMPTY));
  Sess.Render(B);
  R := -1;
  for I := 0 to 11 do
    if ColOf(B, I, 'main column text') = 0 then
    begin
      R := I;
      Break;
    end;
  CheckTrue(R >= 0, 'drawer-squeeze: message row found');
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), [kmCtrl]).Key, Fx);
  Sess.Render(B);
  { 抽屉盒盖住消息行：盒区只要不再是消息文本即成立（盒边框/树内容/dim 底
    任一覆盖皆可，不钉死任一像素真相；布局未动由关后同位恢复证明）。 }
  CheckTrue(Pos('main column text', RowSlice(B, R, 0, 31)) = 0,
    'drawer-squeeze: drawer covers the message row');
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  Sess.Render(B);
  { 关后首帧：视口文本缓存的行号键在抽屉帧未推进，首帧可能跳过重画——
    再渲一帧收敛（生产 loop 逐帧 Render，残留至多一帧；此处显式收敛后断言）。 }
  Sess.Render(B);
  LFound := -1;
  for I := 0 to 11 do
    if ColOf(B, I, 'main column text') >= 0 then
    begin
      LFound := I;
      Break;
    end;
  CheckTrue(LFound >= 0, 'drawer-squeeze: message repainted after close');
  CheckEqual(0, ColOf(B, LFound, 'main column text'),
    'drawer-squeeze: message restored unshifted at x=0');
  Sess.Free;
  B.Free;
end;

procedure TestDrawerWideInlineUnchanged;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  I, LFound: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('main column text'));
  Sess.SetTreeSessions(MkTreeMetas(4));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 40), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.TreeVisible, 'drawer-wide: inline tree visible');
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), [kmCtrl]).Key, Fx);
  CheckFalse(Sess.DrawerIsOpen, 'drawer-wide: ctrl+b falls through');
  Sess.Render(B);
  CheckTrue(Sess.TreeVisible, 'drawer-wide: inline tree kept');
  LFound := -1;
  for I := 0 to 11 do
  begin
    if ColOf(B, I, 'main column text') >= 32 then
    begin
      LFound := I;
      Break;
    end;
  end;
  CheckTrue(LFound >= 0, 'drawer-wide: message right of the tree column');
  Sess.Free;
  B.Free;
end;
procedure TestSessionTreeFoldPersist;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  LKeys: TuiFoldIdArray;
  N: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MkTreeSnap('s0'));
  Sess.SetTreeSessions(MkTreeMetas(12));
  { 60 行高：3 项目全展开共 39 行，一屏装得下，末尾项目的折叠态可直接断言 }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 60), TCell(CELL_EMPTY));
  Sess.Render(B);   { 树带 rect 来自最近一帧渲染：先出一帧再走键路 }

  { 折叠 = 恰好一条落盘效果，载荷是当前折叠集（锚 reducer 归一单源） }
  Fx[0].Kind := efNone;
  N := Sess.ApplyEvent(KeyCodeEvent(kcLeft, []).Key, Fx);
  CheckEqual(1, N, 'collapse emits one effect');
  CheckTrue(Fx[0].Kind = efTreeFoldSave, 'collapse effect is fold save');
  CheckEqual(TuiFoldIdsToJson(Sess.State.Tree.Collapsed), Fx[0].Payload,
    'payload mirrors collapsed set');
  CheckEqual(1, System.Length(Sess.State.Tree.Collapsed), 'one project folded');
  Sess.Render(B);
  CheckTrue(Pos('▶proj0·4', AllText(B)) > 0, 'collapse repaints the tree');
  { 光标走到 proj1 那一组再折 → 载荷两个键，仍一条效果 }
  for N := 1 to 4 do
    Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Fx[0].Kind := efNone;
  N := Sess.ApplyEvent(KeyCodeEvent(kcLeft, []).Key, Fx);
  CheckEqual(1, N, 'second collapse emits one effect');
  CheckTrue(Fx[0].Kind = efTreeFoldSave, 'second collapse is fold save');
  CheckEqual(2, System.Length(Sess.State.Tree.Collapsed), 'two projects folded');
  { 展开回一个 → 载荷剩一个键（折叠集变了就该落一次盘） }
  N := Sess.ApplyEvent(KeyCodeEvent(kcRight, []).Key, Fx);
  CheckEqual(1, N, 'expand emits one effect');
  CheckEqual(1, System.Length(Sess.State.Tree.Collapsed),
    'one project left folded');
  Sess.Free;

  { 恢复面：注回的键集经归一（跳空串/去重保首）后重算项目分组 }
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MkTreeSnap('s0'));
  Sess.SetTreeSessions(MkTreeMetas(12));
  System.SetLength(LKeys, 3);
  LKeys[0] := 'proj2';
  LKeys[1] := '';
  LKeys[2] := 'proj2';
  Sess.RestoreTreeFold(LKeys);
  CheckEqual(1, System.Length(Sess.State.Tree.Collapsed),
    'restore normalizes the key set');
  CheckEqual('proj2', Sess.State.Tree.Collapsed[0], 'restore keeps first key');
  Sess.Render(B);
  CheckTrue(Pos('▶proj2·4', AllText(B)) > 0, 'restored project renders collapsed');
  CheckTrue(Pos('会话标题8', AllText(B)) = 0, 'restored project hides children');
  CheckTrue(Pos('会话标题0', AllText(B)) > 0, 'other projects stay expanded');
  { 恢复后再折 → 载荷是「恢复集 + 新增」，证明桶是跨会话的工作区集 }
  Fx[0].Kind := efNone;
  N := Sess.ApplyEvent(KeyCodeEvent(kcLeft, []).Key, Fx);
  CheckEqual(1, N, 'post-restore collapse emits one effect');
  System.SetLength(LKeys, 2);
  LKeys[0] := 'proj2';
  LKeys[1] := 'proj0';
  CheckEqual(TuiFoldIdsToJson(LKeys), Fx[0].Payload,
    'payload = restored set + new key');
  Sess.Free;
  B.Free;
end;

{ S20 门测：Tab 循环切换子视图（composer→slash→todo→plan→subagents→…），
  Esc 回 composer；切换条渲染在各态 }
procedure TestSubviewTab;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.State.Subview = svComposer, 'default subview composer');
  CheckTrue(Pos('composer', RowAsString(B,
    TuiLayout(100, 30, False, 1, False).Subview.Top - 1)) > 0,
    'tabbar shows composer');
  { Tab ×4：composer → slash → todo → plan → subagents }
  Sess.ApplyEvent(KeyCodeEvent(kcTab, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcTab, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcTab, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcTab, []).Key, Fx);
  Sess.Render(B);
  CheckTrue(Sess.State.Subview = svSubagents, 'tab cycles to subagents');
  { Tab 循环回 composer }
  Sess.ApplyEvent(KeyCodeEvent(kcTab, []).Key, Fx);
  Sess.Render(B);
  CheckTrue(Sess.State.Subview = svComposer, 'tab wraps to composer');
  { Esc → 回 composer }
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  Sess.Render(B);
  CheckTrue(Sess.State.Subview = svComposer, 'esc returns to composer');
  Sess.Free;
  B.Free;
end;

{ S20 门测：todo 空态占位 + 注入数据渲染 }
procedure TestSubviewTodo;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  SInfo: TTuiStatusInfo;
  LT: TTodoItemArray;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  SInfo := Default(TTuiStatusInfo);
  Sess.UpdateStatus(SInfo);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.Render(B);
  CheckTrue(Sess.State.Subview = svTodo, 'subview todo');
  CheckTrue(Pos('暂无待办', RowText(B, 25)) > 0, 'todo empty state');
  { 注入两条 → 渲染（刀 22 四态 glyph：✓ 完成 · ▶ 进行中；B2 优先级标记） }
  LT := Default(TTodoItemArray);
  System.SetLength(LT, 2);
  LT[0].Status := 'completed';
  LT[0].Content := 'feat: workbench container';
  LT[0].Priority := 'high';
  LT[1].Status := 'in_progress';
  LT[1].Content := 'feat: subview tabs';
  LT[1].Priority := 'low';
  Sess.UpdateTodo(LT);
  Sess.Render(B);
  CheckTrue(Pos('✓[高]feat:workbenchcontainer', RowText(B, 25)) > 0,
    'todo row 1');
  CheckTrue(Pos('▶[低]feat:subviewtabs', RowText(B, 26)) > 0,
    'todo row 2');
  Sess.Free;
  B.Free;
end;

{ S20 门测：subagents 空态（列表 T1 后由 runtime 填充） }
procedure TestSubviewSubagents;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.Render(B);
  CheckTrue(Sess.State.Subview = svSubagents, 'subview subagents');
  CheckTrue(Pos('无运行子代理', RowText(B, 25)) > 0,
    'subagents empty state');
  Sess.Free;
  B.Free;
end;

{ 刀 22：plan 子视图——空态占位 + 注入内容多行渲染 + 截断 }
procedure TestSubviewPlan;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  { 空态 }
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.Render(B);
  CheckTrue(Sess.State.Subview = svPlan, 'subview plan');
  CheckTrue(Pos('暂无计划', RowText(B, 25)) > 0, 'plan empty state');
  { 注入内容 → 多行渲染 }
  Sess.UpdatePlan('1. read files' + #10 + '2. write tests');
  Sess.Render(B);
  CheckTrue(Pos('1.readfiles', RowText(B, 25)) > 0, 'plan row 1');
  CheckTrue(Pos('2.writetests', RowText(B, 26)) > 0, 'plan row 2');
  { 窄视口截断（宽 20：'1. read files' 12 字符 < 20，'2. write tests long' 截断） }
  Sess.UpdatePlan('2. write tests long tail');
  Sess.Render(B);
  CheckTrue(Pos('2.writetestslongtail', RowText(B, 25)) > 0,
    'plan line not truncated at width 100');
  Sess.Free;
  B.Free;
end;

{ S20 门测：slash 内嵌子视图区，不遮消息/状态/输入/切换条 }
procedure TestSlashEmbedded;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.ApplyMsg(TuiMsgTypeChar('/'), Fx);
  Sess.Render(B);
  CheckTrue(Pos('╭', RowAsString(B, 0)) = 1, 'request window top (S46)');
  CheckTrue(Pos('hello tui', RowAsString(B, 1)) > 0,
    'scrollback not covered');
  CheckTrue(Pos('❯', RowAsString(B, 22)) > 0, 'composer intact');
  CheckTrue(Pos('Enter', RowAsString(B, 23)) > 0, 'status row intact');
  CheckTrue(Pos('composer', RowAsString(B, 24)) > 0, 'tabbar intact');
  CheckTrue(Pos('/ ', RowAsString(B, 25)) > 0, 'slash filter row in subview');
  { 列表仅存在于子视图区内（26/27），不越 24/28 }
  CheckTrue(Pos('resume', RowAsString(B, 27)) > 0, 'slash command listed');
  Sess.Free;
  B.Free;
end;


{ S21 门测：滚轮滚 3 行 / follow 物化 / 回底语义 }
procedure TestScrollWheel;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  L: TAnsiLineArray;
  I, LAvail: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  LAvail := TuiLayout(100, 30, False, 1, False).Scrollback.Height;
  Sess.Render(B);
  { 内容不足一屏：滚轮无感（钳制） }
  Sess.ApplyMouse(mkScrollUp, mbLeft, 10, 5, 0);
  CheckTrue(Sess.State.View.Mode = smFollow, 'wheel on small content stays follow');
  { 注入 40 行 → 可滚；滚轮上滚 3 行 → smFixed + offset = LMax-3 }
  L := Default(TAnsiLineArray);
  System.SetLength(L, 40);
  for I := 0 to 39 do
    L[I].Chars := 'row ' + IntToStr(I);
  Sess.Model.AppendLines('u1', L);
  Sess.Render(B);
  Sess.ApplyMouse(mkScrollUp, mbLeft, 10, 5, 0);
  CheckTrue(Sess.State.View.Mode = smFixed, 'wheel up -> fixed');
  { 刀 20：滚动进流分帧——断言前推进（1s → 流落地）}
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(41 - LAvail - 3, Sess.State.View.Offset,
    'wheel up scrolls 3');
  { 滚轮下滚 3 → 21；再滚 → 24（dispatch 无上钳，渲染层 ViewRow0 钉底） }
  Sess.ApplyMouse(mkScrollDown, mbLeft, 10, 5, 0);
  Sess.ApplyMouse(mkScrollDown, mbLeft, 10, 5, 0);
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(41 - LAvail - 3 + 6, Sess.State.View.Offset,
    'wheel down accumulates');
  Sess.Free;
  B.Free;
end;

{ S21 门测：轨道点击翻页 / 拖拽映射 / 拖拽结束 }
procedure TestScrollTrack;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  L: TAnsiLineArray;
  I: Integer;
  LTrack, LAvail: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  L := Default(TAnsiLineArray);
  System.SetLength(L, 40);
  for I := 0 to 39 do
    L[I].Chars := 'row ' + IntToStr(I);
  Sess.Model.AppendLines('u1', L);
  Sess.Render(B);
  LAvail := TuiLayout(100, 30, False, 1, False).Scrollback.Height;
  LTrack := 99;  { scrollback 右侧 1 列（100-1） }
  { follow 时 thumb 在轨道底部（offset=21 → start 11..20）：
    轨道上方 y=1 → pageUp → fixed + 顶 }
  Sess.ApplyMouse(mkDown, mbLeft, LTrack, 1, 0);
  Sess.ApplyMouse(mkUp, mbLeft, LTrack, 1, 0);
  CheckTrue(Sess.State.View.Mode = smFixed, 'track click -> fixed');
  { 刀 20：轨道翻页进流分帧——断言前推进 }
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(0, Sess.State.View.Offset, 'track above -> top');
  { 顶时 thumb=0..9：轨道下方 y=15 → pageDown → 20 }
  Sess.ApplyMouse(mkDown, mbLeft, LTrack, 15, 0);
  Sess.ApplyMouse(mkUp, mbLeft, LTrack, 15, 0);
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(LAvail, Sess.State.View.Offset, 'track below -> page down');
  { 拖拽：回顶后 thumb=0..9；按下 thumb(5) → 拖到 y=10 → OffsetFromDragY }
  Sess.ApplyMouse(mkDown, mbLeft, LTrack, 1, 0);
  Sess.ApplyMouse(mkUp, mbLeft, LTrack, 1, 0);
  Sess.ApplyMouse(mkDown, mbLeft, LTrack, 5, 0);
  Sess.ApplyMouse(mkDrag, mbLeft, LTrack, 10, 0);
  CheckTrue(Sess.State.View.Offset > 0, 'drag maps offset');
  Sess.ApplyMouse(mkUp, mbLeft, LTrack, 10, 0);
  CheckTrue(Sess.State.View.Mode = smFixed, 'after drag stays fixed');
  Sess.Free;
  B.Free;
end;

{ S21 门测：自动隐藏——内容不溢出不画滚动条；溢出画 thumb }
procedure TestScrollbarAutoHide;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  L: TAnsiLineArray;
  I: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('█', RowText(B, 0)) = 0, 'no scrollbar when no overflow');
  L := Default(TAnsiLineArray);
  System.SetLength(L, 40);
  for I := 0 to 39 do
    L[I].Chars := 'row ' + IntToStr(I);
  Sess.Model.AppendLines('u1', L);
  Sess.Render(B);
  CheckTrue(Pos('│', RowText(B, 5)) > 0, 'scrollbar drawn when overflow');
  Sess.Free;
  B.Free;
end;

{ 刀 20 滚动输入流门测：统一夹具——Height=30 → FlushCap=15 }
procedure ScrollStreamSetup(out Sess: TuiSession; out Fx: array of TTuiEffect);
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.ApplyMsg(TuiMsgLayout(30), Fx);
  Sess.NowSeconds := 0.5;
end;

{ 进流不立即 + 16ms 分帧中间帧 + 落地精确 + 流结束 }
procedure TestScrollStreamBasic;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
begin
  ScrollStreamSetup(Sess, Fx);
  Sess.ApplyMsg(TuiMsgScrollBy(45), Fx);
  CheckTrue(Sess.ScrollStreamActive, 'push activates stream');
  CheckEqual(0, Sess.State.View.Offset, 'push does not jump');
  { 同刻推进（elapsed=0）→ 不动 }
  Sess.AdvanceScrollStream(0.5);
  CheckTrue(Sess.State.View.Offset = 0, 'zero elapsed no move');
  { 1 cadence（16ms）→ 半视口 15 的中间帧（45 需 3 帧）}
  Sess.AdvanceScrollStream(0.516);
  CheckTrue(Sess.ScrollStreamActive, 'mid-frame stream alive');
  CheckEqual(15, Sess.State.View.Offset, 'frame 1 = cap 15');
  { 再 2 cadence → 落地精确 45 }
  Sess.AdvanceScrollStream(0.548);
  CheckTrue(not Sess.ScrollStreamActive, 'landed stream ends');
  CheckEqual(45, Sess.State.View.Offset, 'landed exact target');
  Sess.Free;
end;

{ 同向连续（gap ≤ 80ms）→ 合并累计 Target；合并期间不动 }
procedure TestScrollStreamMerge;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
begin
  ScrollStreamSetup(Sess, Fx);
  Sess.ApplyMsg(TuiMsgScrollBy(10), Fx);
  Sess.NowSeconds := 0.53;  { gap 0.03 < 0.08 }
  Sess.ApplyMsg(TuiMsgScrollBy(5), Fx);
  CheckTrue(Sess.State.View.Offset = 0, 'merge does not jump');
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(15, Sess.State.View.Offset, 'same-dir merges target');
  CheckTrue(not Sess.ScrollStreamActive, 'merged stream ends');
  Sess.Free;
end;

{ 反向输入 → 断流开新流；未 flush 增量清零（基准=已渲染 offset，对齐
  grok-build mouse.rs）}
procedure TestScrollStreamReverse;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
begin
  ScrollStreamSetup(Sess, Fx);
  Sess.ApplyMsg(TuiMsgScrollBy(45), Fx);
  Sess.AdvanceScrollStream(0.516);  { flush 15，未 flush 30 }
  CheckEqual(15, Sess.State.View.Offset, 'pre-reverse flushed 15');
  Sess.NowSeconds := 0.53;
  Sess.ApplyMsg(TuiMsgScrollBy(-50), Fx);  { 反向 → 新流 Target = 15-50 → 0 }
  CheckEqual(15, Sess.State.View.Offset, 'reverse opens new stream');
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(0, Sess.State.View.Offset, 'unflushed delta dropped (grok semantics)');
  Sess.Free;
end;

{ gap 超限（> 80ms）→ 断流开新流：旧目标丢弃，基准=当前 offset }
procedure TestScrollStreamGap;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
begin
  ScrollStreamSetup(Sess, Fx);
  Sess.ApplyMsg(TuiMsgScrollBy(10), Fx);
  Sess.NowSeconds := 0.6;  { gap 0.1 > 0.08 }
  Sess.ApplyMsg(TuiMsgScrollBy(5), Fx);
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(5, Sess.State.View.Offset, 'gap breaks stream, old target dropped');
  Sess.Free;
end;

{ 半视口上限：单帧 ≤ FlushCap（高速滚轮不平移），多帧累计精确 }
procedure TestScrollStreamCap;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
begin
  ScrollStreamSetup(Sess, Fx);
  Sess.ApplyMsg(TuiMsgScrollBy(100), Fx);
  Sess.AdvanceScrollStream(0.516);  { 1 cadence }
  CheckEqual(15, Sess.State.View.Offset, 'single frame capped at half viewport');
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(100, Sess.State.View.Offset, 'multi-frame accumulates exact');
  Sess.Free;
end;

{ 动画禁用 → 立即模式（不进流），scrollBy/scrollToRow 都立即 }
procedure TestScrollStreamDisabled;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
begin
  ScrollStreamSetup(Sess, Fx);
  Sess.AnimationsEnabled := False;
  Sess.ApplyMsg(TuiMsgScrollBy(5), Fx);
  CheckTrue(not Sess.ScrollStreamActive, 'disabled: no stream');
  CheckEqual(5, Sess.State.View.Offset, 'disabled: scrollBy instant');
  Sess.ApplyMsg(TuiMsgScrollBy(-2), Fx);
  CheckEqual(3, Sess.State.View.Offset, 'disabled: negative instant');
  Sess.ApplyMsg(TuiMsgScrollToRow(50), Fx);
  CheckEqual(50, Sess.State.View.Offset, 'disabled: toRow instant');
  Sess.Free;
end;

{ taScrollToRow 进流（绝对定位走同一状态机）：正/负（到顶）}
procedure TestScrollStreamToRow;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
begin
  ScrollStreamSetup(Sess, Fx);
  Sess.ApplyMsg(TuiMsgScrollToRow(40), Fx);
  CheckTrue(Sess.ScrollStreamActive, 'toRow activates stream');
  CheckEqual(0, Sess.State.View.Offset, 'toRow does not jump');
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(40, Sess.State.View.Offset, 'toRow lands exact');
  Sess.NowSeconds := 1.5;
  Sess.ApplyMsg(TuiMsgScrollToRow(-1), Fx);  { 负 → 顶 }
  Sess.AdvanceScrollStream(2.0);
  CheckEqual(0, Sess.State.View.Offset, 'toRow negative -> top');
  Sess.Free;
end;

{ B2（S46§8.3）：连发绝对跳转——后一次替换在飞目标而非累加。
  旧路径走相对增量进流：ToRow 40 后 ToRow 60 得 Target=40+(60-0)=100 飞过头。 }
procedure TestScrollStreamToRowBurst;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
begin
  ScrollStreamSetup(Sess, Fx);
  Sess.ApplyMsg(TuiMsgScrollToRow(40), Fx);
  Sess.NowSeconds := 0.53;  { gap 0.03 < 0.08，同 burst }
  Sess.ApplyMsg(TuiMsgScrollToRow(60), Fx);
  CheckTrue(Sess.State.View.Offset = 0, 'burst does not jump');
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(60, Sess.State.View.Offset, 'burst: last jump wins');
  CheckTrue(not Sess.ScrollStreamActive, 'burst stream ends');
  Sess.Free;
  { 回跳当前位 → 取消在飞，画面不动 }
  ScrollStreamSetup(Sess, Fx);
  Sess.ApplyMsg(TuiMsgScrollToRow(40), Fx);
  Sess.NowSeconds := 0.53;
  Sess.ApplyMsg(TuiMsgScrollToRow(0), Fx);
  CheckTrue(not Sess.ScrollStreamActive, 'jump-to-current cancels stream');
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(0, Sess.State.View.Offset, 'cancelled stream stays');
  Sess.Free;
end;

{ 立即动作（scrollTop/scrollBottom）断流：流激活中途打断不回走 }
procedure TestScrollStreamInstantBreak;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
begin
  ScrollStreamSetup(Sess, Fx);
  Sess.ApplyMsg(TuiMsgScrollBy(45), Fx);
  Sess.ApplyMsg(TuiMsgSimple(taScrollTop), Fx);
  CheckTrue(not Sess.ScrollStreamActive, 'scrollTop breaks stream');
  CheckEqual(0, Sess.State.View.Offset, 'scrollTop instant');
  Sess.ApplyMsg(TuiMsgScrollBy(45), Fx);
  Sess.ApplyMsg(TuiMsgSimple(taScrollBottom), Fx);
  CheckTrue(not Sess.ScrollStreamActive, 'scrollBottom breaks stream');
  CheckTrue(Sess.State.View.Mode = smFollow, 'scrollBottom -> follow');
  { 断流后推进不得复活旧流 }
  Sess.AdvanceScrollStream(2.0);
  CheckTrue(Sess.State.View.Offset = 0, 'broken stream stays dead');
  Sess.Free;
end;

{ 任一可见行含子串（渲染断言辅助；位置敏感断言易被布局版本击碎） }
function AnyRowHas(ABuf: TBuffer; const ASub: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to ABuf.Height - 1 do
    if Pos(ASub, RowText(ABuf, I)) > 0 then
      Exit(True);
end;

{ S24 会话 picker：注入列表 → ↑↓/Enter/Esc 交互 + 渲染 }
procedure TestRecentPicker;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
  Metas: TSessionMetaArray;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('picker'));
  System.SetLength(Metas, 2);
  Metas[0].Id := 's-one';
  Metas[0].Title := '';
  Metas[0].MessageCount := 4;
  Metas[1].Id := 's-two';
  Metas[1].Title := '';
  Metas[1].MessageCount := 9;
  Sess.SetRecentPicker(Metas);
  CheckTrue(Sess.State.Recent.Open, 'picker opens after injection');
  { ↓ 切到第二条，Enter 产生 efResumeSession(s-two) 并关闭 }
  N := Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckTrue(N >= 0, 'down handled');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckTrue(N = 1, 'enter emits one effect');
  CheckEqual(Ord(efResumeSession), Ord(Fx[0].Kind), 'resume effect kind');
  CheckEqual('s-two', Fx[0].Payload, 'picked second session id');
  CheckFalse(Sess.State.Recent.Open, 'picker closed after pick');
{ 重启 picker：Esc 关闭不恢复 }
  Sess.SetRecentPicker(Metas);
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(N >= 0, 'esc handled');
  CheckFalse(Sess.State.Recent.Open, 'picker closed after esc');
  { 渲染：picker 盒子可见（ASCII 标题，规避 CJK 空格断言） }
  Sess.SetRecentPicker(Metas);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(AnyRowHas(B, 'sessions'), 'picker title row');
  CheckTrue(AnyRowHas(B, 's-one'), 'picker first row');
  B.Free;
  { S31：空会话（新开的，msgs=0）排首 → 默认选中跳到第一个非空会话 }
  System.SetLength(Metas, 2);
  Metas[0].Id := 's-empty';
  Metas[0].MessageCount := 0;
  Metas[1].Id := 's-hist';
  Metas[1].MessageCount := 2;
  Sess.SetRecentPicker(Metas);
  CheckEqual(1, Sess.State.Recent.Sel, 'default selects first non-empty');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckTrue(N = 1, 'enter emits one effect');
  CheckEqual('s-hist', Fx[0].Payload, 'entering restores non-empty session');
  { 全空会话列表 → 回退选 0（恢复它等价取消） }
  System.SetLength(Metas, 1);
  Metas[0].Id := 's-empty-only';
  Metas[0].MessageCount := 0;
  Sess.SetRecentPicker(Metas);
  CheckEqual(0, Sess.State.Recent.Sel, 'all-empty falls back to 0');
  { 还原 S24 初始数据：S26 过滤段依赖 s-one/s-two }
  System.SetLength(Metas, 2);
  Metas[0].Id := 's-one';
  Metas[0].MessageCount := 4;
  Metas[1].Id := 's-two';
  Metas[1].MessageCount := 9;
  { S26 过滤：字符 's-' 只留两条；'z' 无匹配仍可 Esc 关闭 }
  Sess.SetRecentPicker(Metas);
  N := Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  CheckTrue(N >= 0, 'filter char handled');
  N := Sess.ApplyEvent(KeyCharEvent(Ord('-'), []).Key, Fx);
  CheckTrue(N >= 0, 'filter char2 handled');
  CheckEqual('s-', Sess.State.Recent.Filter, 'filter string accumulated');
  N := Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckTrue(N >= 0, 'down on filtered handled');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckTrue(N = 1, 'enter on filtered emits one effect');
  CheckEqual('s-two', Fx[0].Payload, 'filtered pick maps to s-two');
  CheckFalse(Sess.State.Recent.Open, 'picker closed after filtered pick');
  Sess.SetRecentPicker(Metas);
  N := Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
  CheckTrue(N >= 0, 'no-match filter handled');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckFalse(AnyRowHas(B, 's-one'), 'no-match filter hides rows');
  B.Free;
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(N >= 0, 'esc on no-match handled');
  CheckFalse(Sess.State.Recent.Open, 'picker closed after esc');
  Sess.Free;
end;

{ P2-166 会话名册（只读）：Id 过滤、平坦列表、Esc 两段式、当前会话空转、
  空库与快照缺席 fail-soft 可见；渲染走 shipped SetRoster 入口。 }
procedure TestRosterPicker;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
  Metas: TSessionMetaArray;
  St: TTuiStatusInfo;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('roster'));
  System.SetLength(Metas, 2);
  Metas[0].Id := 's-one';
  Metas[0].MessageCount := 4;
  Metas[1].Id := 's-two';
  Metas[1].MessageCount := 9;
  Sess.SetRoster(Metas);
  CheckTrue(Sess.State.Recent.Open, 'roster opens after injection');
  CheckTrue(Sess.State.Recent.Mode = rmRoster, 'roster mode bit');
  CheckEqual(0, Sess.State.Recent.Sel, 'roster selects first non-empty');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(AnyRowHas(B, 'roster[2]'), 'roster title row');
  CheckTrue(AnyRowHas(B, 's-one'), 'roster first row');
  B.Free;
  { ↓ 到第二条，Enter 出 efResumeSession(s-two) 并关闭 }
  N := Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckTrue(N >= 0, 'roster down handled');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(1, N, 'roster enter emits one effect');
  CheckEqual(Ord(efResumeSession), Ord(Fx[0].Kind), 'roster resume kind');
  CheckEqual('s-two', Fx[0].Payload, 'roster picked second id');
  CheckFalse(Sess.State.Recent.Open, 'roster closed after pick');
  { 过滤按 Id：'s-t' 只留 s-two；Esc 第一段清串、第二段关闭 }
  Sess.SetRoster(Metas);
  Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('-'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('t'), []).Key, Fx);
  CheckEqual('s-t', Sess.State.Recent.Filter, 'roster filter accumulated');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(1, N, 'filtered roster enter one effect');
  CheckEqual('s-two', Fx[0].Payload, 'filtered roster maps to s-two');
  Sess.SetRoster(Metas);
  Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(Sess.State.Recent.Open, 'esc clears filter first');
  CheckEqual('', Sess.State.Recent.Filter, 'roster filter cleared');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckFalse(Sess.State.Recent.Open, 'esc closes after filter empty');
  { 只读：Ctrl+D 不夺键、不摘条目 }
  Sess.SetRoster(Metas);
  Sess.ApplyEvent(KeyCharEvent(Ord('d'), [kmCtrl]).Key, Fx);
  CheckTrue(Sess.State.Recent.Open, 'readonly ctrl-d keeps open');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(AnyRowHas(B, 's-one'), 'readonly ctrl-d keeps rows');
  B.Free;
  { 当前会话预选 + 行首 ●；Enter 当前会话 = 空转 + 显式提示 }
  St := Sess.State.Status;
  St.SessionId := 's-two';
  Sess.UpdateStatus(St);
  Sess.SetRoster(Metas);
  CheckEqual(1, Sess.State.Recent.Sel, 'roster preselects current session');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(AnyRowHas(B, '●s-two'), 'current session marker');
  B.Free;
  St := Sess.State.Status;
  St.SessionId := 's-one';
  Sess.UpdateStatus(St);
  Sess.SetRoster(Metas);
  CheckEqual(0, Sess.State.Recent.Sel, 'roster preselects s-one');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(0, N, 'current session enter emits no effect');
  CheckFalse(Sess.State.Recent.Open, 'current session enter closes');
  CheckTrue(Pos('当前会话', Sess.CopyHint) > 0, 'current session hint');
  St := Sess.State.Status;
  St.SessionId := '';
  Sess.UpdateStatus(St);
  { 空库：显式命令也开，空态可见，Enter 惰性 }
  Sess.SetRoster(nil);
  CheckTrue(Sess.State.Recent.Open, 'empty roster opens');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(AnyRowHas(B, 'nosessionsyet'), 'empty roster text');
  B.Free;
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(0, N, 'empty roster enter inert');
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  { 快照缺席 fail-soft：开面板给原因，Esc 可关 }
  Sess.SetRosterUnavailable('sessions: list unavailable');
  CheckTrue(Sess.State.Recent.Open, 'unavailable roster opens');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(AnyRowHas(B, 'listunavailable'), 'unavailable hint row');
  B.Free;
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckFalse(Sess.State.Recent.Open, 'unavailable esc closes');
  Sess.Free;
end;

{ ── 刀 62：会话 picker 层次·可操作性·可交互性 ────────────────────── }

type
  { 删除记录器：门测注入 OnPickerDelete（FailId 命中返回 False 模拟失败） }
  TPickerDelRec = class
    Calls: array of string;
    FailId: string;
    function Del(const AId: string): Boolean;
  end;

function TPickerDelRec.Del(const AId: string): Boolean;
begin
  System.SetLength(Calls, System.Length(Calls) + 1);
  Calls[System.High(Calls)] := AId;
  Result := (FailId = '') or (AId <> FailId);
end;

{ 首个含子串的行号；无则 -1（层次顺序断言用）。
  K62 用 RowAsString（保留空格）——针含空格（'alpha task'、'(no matches)'） }
function PickerRowOf(ABuf: TBuffer; const ASub: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to ABuf.Height - 1 do
    if Pos(ASub, RowAsString(ABuf, I)) > 0 then
      Exit(I);
end;

{ K62 层次：UpdatedAt 分组头 today/yesterday/older 依序出现，
  各会话条目落在正确组内 }
procedure TestPickerGroups;
var
  Sess: TuiSession;
  B: TBuffer;
  Metas: TSessionMetaArray;
  HT, HY, HO, E1, E2, E3: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('groups'));
  System.SetLength(Metas, 3);
  Metas[0].Id := 's-new';
  Metas[0].MessageCount := 1;
  Metas[0].UpdatedAt := '2026-08-23T10:00:00';
  Metas[1].Id := 's-yest';
  Metas[1].MessageCount := 2;
  Metas[1].UpdatedAt := '2026-08-22T09:30:00';
  Metas[2].Id := 's-old';
  Metas[2].MessageCount := 3;
  Metas[2].UpdatedAt := '2026-08-10T08:00:00';
  Sess.SetRecentPicker(Metas, '2026-08-23T12:00:00');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  HT := PickerRowOf(B, 'today');
  HY := PickerRowOf(B, 'yesterday');
  HO := PickerRowOf(B, 'older');
  E1 := PickerRowOf(B, 's-new');
  E2 := PickerRowOf(B, 's-yest');
  E3 := PickerRowOf(B, 's-old');
  CheckTrue(HT >= 0, 'today header rendered');
  CheckTrue(HY > HT, 'yesterday header after today');
  CheckTrue(HO > HY, 'older header last');
  CheckTrue((E1 > HT) and (E1 < HY), 'today entry inside group');
  CheckTrue((E2 > HY) and (E2 < HO), 'yesterday entry inside group');
  CheckTrue(E3 > HO, 'older entry inside group');
  B.Free;
  Sess.Free;
end;

{ K62 行层次：Title 主段 + 右对齐 meta「msgs·时间」；无 Title 回退 Id }
procedure TestPickerRowMeta;
var
  Sess: TuiSession;
  B: TBuffer;
  Metas: TSessionMetaArray;
  RS: string;
  LI: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('rowmeta'));
  System.SetLength(Metas, 2);
  Metas[0].Id := 's-one';
  Metas[0].Title := 'alpha task';
  Metas[0].MessageCount := 4;
  Metas[0].UpdatedAt := '2026-08-23T14:25:00';
  Metas[1].Id := 's-two';
  Metas[1].Title := '';
  Metas[1].MessageCount := 9;
  Metas[1].UpdatedAt := '2026-08-21T08:00:00';
  Sess.SetRecentPicker(Metas, '2026-08-23T20:00:00');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LI := PickerRowOf(B, 'alpha task');
  CheckTrue(LI >= 0, 'title row rendered');
  if LI >= 0 then
  begin
    RS := RowAsString(B, LI);
    CheckTrue(Pos('4·14:25', RS) > 0, 'meta segment msgs·time');
  end;
  LI := PickerRowOf(B, 's-two');
  CheckTrue(LI >= 0, 'id fallback row rendered');
  if LI >= 0 then
  begin
    RS := RowAsString(B, LI);
    CheckTrue(Pos('9·', RS) > 0, 'meta on id-fallback row');
  end;
  CheckTrue(PickerRowOf(B, 'msgs=') < 0, 'legacy flat meta gone');
  B.Free;
  Sess.Free;
end;

{ K62 可操作性：Home/End 跳转 + 视口滚动跟随选中项 }
procedure TestPickerScrollJump;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
  Metas: TSessionMetaArray;
  LI: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('scroll'));
  System.SetLength(Metas, 16);
  for LI := 0 to 15 do
  begin
    Metas[LI].Id := 's' + IntToStr(LI);
    Metas[LI].MessageCount := LI + 1;
    Metas[LI].UpdatedAt := '2026-08-23T10:00:00';
  end;
  Sess.SetRecentPicker(Metas, '2026-08-23T12:00:00');
  CheckEqual(0, Sess.RecentScrollTop, 'starts at top');
  CheckTrue(Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx) >= 0,
    'end handled');
  CheckEqual(15, Sess.State.Recent.Sel, 'end jumps last');
  CheckTrue(Sess.RecentScrollTop > 0, 'viewport follows selection');
  CheckTrue(Sess.ApplyEvent(KeyCodeEvent(kcHome, []).Key, Fx) >= 0,
    'home handled');
  CheckEqual(0, Sess.State.Recent.Sel, 'home jumps first');
  CheckEqual(0, Sess.RecentScrollTop, 'home resets scroll');
  Sess.Free;
end;

{ K62 两段式删除：首按武装不执行、再按回调摘除；失败保留并提示；
  移动选择解除武装 }
procedure TestPickerDeleteTwoStage;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  Metas: TSessionMetaArray;
  Rec: TPickerDelRec;
begin
  Rec := TPickerDelRec.Create;
  Rec.FailId := 's-fail';
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('del'));
  Sess.OnPickerDelete := @Rec.Del;
  System.SetLength(Metas, 3);
  Metas[0].Id := 's-a';
  Metas[0].MessageCount := 1;
  Metas[0].UpdatedAt := '2026-08-23T10:00:00';
  Metas[1].Id := 's-b';
  Metas[1].MessageCount := 1;
  Metas[1].UpdatedAt := '2026-08-23T11:00:00';
  Metas[2].Id := 's-fail';
  Metas[2].MessageCount := 1;
  Metas[2].UpdatedAt := '2026-08-23T12:00:00';
  Sess.SetRecentPicker(Metas, '2026-08-23T20:00:00');

  { 首按：武装提示可见，回调未执行 }
  CheckTrue(Sess.ApplyEvent(KeyCharEvent(Ord('d'), [kmCtrl]).Key, Fx) >= 0,
    'ctrl+d arm handled');
  CheckEqual(0, System.Length(Rec.Calls), 'arm does not call back');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(PickerRowOf(B, 'again') >= 0, 'arm hint rendered');
  B.Free;

  { 移动选择 → 解除武装，无回调 }
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(PickerRowOf(B, 'again') < 0, 'move disarms');
  B.Free;
  CheckEqual(0, System.Length(Rec.Calls), 'disarm does not call back');

  { 再武装 + 再按：回调执行、条目摘除、picker 保持打开 }
  Sess.ApplyEvent(KeyCharEvent(Ord('d'), [kmCtrl]).Key, Fx);
  CheckTrue(Sess.ApplyEvent(KeyCharEvent(Ord('d'), [kmCtrl]).Key, Fx) >= 0,
    'confirm handled');
  CheckEqual(1, System.Length(Rec.Calls), 'confirm calls once');
  CheckEqual('s-b', Rec.Calls[0], 'deleted selected id');
  CheckTrue(Sess.State.Recent.Open, 'picker stays open after delete');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(PickerRowOf(B, 's-b') < 0, 'deleted entry removed from list');
  B.Free;

  { 失败路径：回调 False → 条目保留 + 瞬态 failed 提示 }
  Sess.ApplyEvent(KeyCharEvent(Ord('f'), []).Key, Fx);   { 过滤到 s-fail }
  Sess.ApplyEvent(KeyCharEvent(Ord('d'), [kmCtrl]).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('d'), [kmCtrl]).Key, Fx);
  CheckEqual(2, System.Length(Rec.Calls), 'failed path also calls once');
  CheckTrue(Sess.State.Recent.Open, 'picker open after failed delete');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(PickerRowOf(B, 's-fail') >= 0, 'failed entry kept');
  CheckTrue(PickerRowOf(B, 'failed') >= 0, 'failure hint rendered');
  B.Free;
  { 下一按键清除瞬态提示 }
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(PickerRowOf(B, 'failed') < 0, 'hint transient');
  B.Free;
  Sess.Free;
  Rec.Free;
end;

{ K62 空态：过滤无匹配 → (no matches) 提示行 }
procedure TestPickerEmptyState;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  Metas: TSessionMetaArray;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('empty'));
  System.SetLength(Metas, 2);
  Metas[0].Id := 's-one';
  Metas[0].MessageCount := 4;
  Metas[1].Id := 's-two';
  Metas[1].MessageCount := 9;
  Sess.SetRecentPicker(Metas, '2026-08-23T20:00:00');
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(PickerRowOf(B, '(no matches)') >= 0, 'empty state hint');
  B.Free;
  Sess.Free;
end;

{ S33：路径补全——typing 请求目录基 → 注入 → 面板 → Tab 写入 / Esc 关 }
procedure TestCompletionPath;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
  Dirs: TDirEntryArray;
  K: TKeyEvent;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('comp'));
  System.SetLength(Dirs, 3);
  Dirs[0].Name := 'src'; Dirs[0].IsDir := True;
  Dirs[1].Name := 'smoke.py'; Dirs[1].IsDir := False;
  Dirs[2].Name := 'tests'; Dirs[2].IsDir := True;
  { typing './s' → '/' 时目录基未缓存 → efNeedDirList('./')；无目录候选 }
  Sess.ApplyEvent(KeyCharEvent(Ord('.'), []).Key, Fx);
  N := Sess.ApplyEvent(KeyCharEvent(Ord('/'), []).Key, Fx);
  CheckTrue(N = 1, 'path base request emitted on slash');
  CheckEqual(Ord(efNeedDirList), Ord(Fx[0].Kind), 'need dirlist effect');
  CheckEqual('./', Fx[0].Payload, 'base ./');
  N := Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  CheckTrue(N = 0, 'no repeat request while pending');
  CheckFalse(Sess.CompletionOpen, 'no candidates before dirs injected');
  { 注入目录 → 候选出现 → 渲染标题与候选行 }
  Sess.SetCompletionDirs('./', Dirs);
  CheckTrue(Sess.CompletionOpen, 'panel opens after dirs injected');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(AnyRowHas(B, 'completion'), 'completion title row');
  CheckTrue(AnyRowHas(B, 'smoke.py'), 'smoke.py candidate row');
  { ↑↓ 选择后 Tab 补全写回 editor（基 './' 保留） }
  K := Default(TKeyEvent);
  K.Code := kcDown;                    { src/ → smoke.py }
  Sess.ApplyEvent(K, Fx);
  K.Code := kcTab;
  Sess.ApplyEvent(K, Fx);
  CheckEqual('./smoke.py', Sess.EditorContent, 'tab fills path');
  CheckFalse(Sess.CompletionOpen, 'panel closes after tab');
  { 新路径基（'x/' 词中斜杠）→ 重新请求目录 → 注入后重开 }
  Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
  N := Sess.ApplyEvent(KeyCharEvent(Ord('/'), []).Key, Fx);
  CheckTrue(N = 1, 'new base requests dirlist');
  CheckEqual('./smoke.pyx/', Fx[0].Payload, 'new base payload');
  N := Sess.ApplyEvent(KeyCharEvent(Ord('t'), []).Key, Fx);
  CheckTrue(N = 0, 'same base no repeat request');
  CheckFalse(Sess.CompletionOpen, 'panel waits for dirs');
  Sess.SetCompletionDirs('./smoke.pyx/', Dirs);
  CheckTrue(Sess.CompletionOpen, 'panel reopens after injection');
  K.Code := kcEsc;
  Sess.ApplyEvent(K, Fx);
  CheckFalse(Sess.CompletionOpen, 'esc closes panel');
  { t13o：这条现在多钉一层——补全面板开着时 Esc 走**面板段**就返回，
    根本到不了 etComposer，所以输入框一个字都不能少。Esc 的分层是
    「模态 > 选区 > 面板 > composer」，composer 是最后一层。 }
  CheckTrue(Sess.EditorContent = './smoke.pyx/t', 'esc keeps input');
  B.Free;
  Sess.Free;
end;

{ t13w：Esc 第一按只 arm（不删字、零 effect），第二按 800ms 内才真清 + 进槽。
  本组钉三件事：① 第一按的「无事发生」本身就是保护（单按 Esc 再也丢不了数据，
  这正是 t13o/t13v 两刀都没给出的保证）；② 第二按清掉 + 草稿进槽（Ctrl+S 可召回，
  见 TestStashToggle）；③ 超过 TTL 的第二按只是重 arm（grok
  `idle_non_empty_esc_ttl_expiry_re_arms_without_clearing` 同形）。时间经
  `NowSeconds` 注入（门测时钟，不靠真时）。 }
procedure TestEscArmFire;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('esmarm'));
  Sess.SetNowSeconds(100.0);
  Sess.ApplyEvent(KeyCharEvent(Ord('d'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('r'), []).Key, Fx);
  CheckEqual('dr', Sess.EditorContent, 'typed into the editor');
  { 第一按：只标记。零 effect、字全在、arm 有效。 }
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual(0, N, 'first esc arms: no effect');
  CheckEqual('dr', Sess.EditorContent, 'first esc deletes nothing');
  CheckTrue(Sess.EscArmActive, 'arm is live after first esc');
  { 渲染面：状态后缀换成确认提示（工作台激活时 Hint 矩形让位，状态后缀是
    唯一可见的 shortcuts 面——探针实测旧后缀 `Esc取消` 仍在即红）。 }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 60), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('再按一次Esc清空', AllText(B)) > 0, 'arm hint rendered');
  CheckTrue(Pos('Esc取消', AllText(B)) = 0, 'idle suffix swapped out');
  B.Free;
  { 第二按（TTL 内）：真清 + 进槽。同样零 effect——清走编辑器直写。 }
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual(0, N, 'second esc fires: still no effect');
  CheckEqual('', Sess.EditorContent, 'draft cleared on second press');
  CheckEqual('', Sess.State.Composer.Input.Text, 'mirror follows via sync');
  CheckFalse(Sess.EscArmActive, 'arm consumed by fire');
  CheckTrue(Sess.EscHasStash, 'cleared draft is stashed');
  { 渲染面：composer 空 + 有槽 ⇒ 召回提示。 }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 60), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('召回草稿', AllText(B)) > 0, 'recall hint rendered');
  B.Free;
  { Ctrl+Z 复活（ReplaceContent 单步 undo——core Clear 不压栈，本刀不用它）。 }
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), [kmCtrl]).Key, Fx);
  CheckEqual('dr', Sess.EditorContent, 'ctrl+z resurrects the cleared draft');
  Sess.Free;
end;

{ t13w：TTL 过期 ⇒ 第二按只是重 arm（不删字）。 }
procedure TestEscArmExpiry;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('esmexp'));
  Sess.SetNowSeconds(200.0);
  Sess.ApplyEvent(KeyCharEvent(Ord('d'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('r'), []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(Sess.EscArmActive, 'armed');
  Sess.SetNowSeconds(200.0 + 0.8 + 0.1);
  CheckFalse(Sess.EscArmActive, 'arm expired past TTL');
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual('dr', Sess.EditorContent, 'expired second esc only re-arms');
  CheckTrue(Sess.EscArmActive, 're-armed');
  CheckFalse(Sess.EscHasStash, 'nothing stashed by a re-arm');
  Sess.Free;
end;

{ t13w：他键解 arm（打字取消待确认——grok 他键清同形）。 }
procedure TestEscArmDisarmedByOtherKey;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('esmdis'));
  Sess.SetNowSeconds(300.0);
  Sess.ApplyEvent(KeyCharEvent(Ord('d'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('r'), []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(Sess.EscArmActive, 'armed');
  Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
  CheckFalse(Sess.EscArmActive, 'typing disarms');
  CheckEqual('drx', Sess.EditorContent, 'typed on top of the draft');
  Sess.Free;
end;

{ t13w：Ctrl+S stash 开关。有字⇒进槽清空，无字有槽⇒召回清槽，
  空按吞键（防编辑器插控制字符——core HandleKey 对未识别 Ctrl+字母走
  InsertChar）。与 grok `handle_stash_prompt_key` 同开关语义。 }
procedure TestStashToggle;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('esmtog'));
  Sess.SetNowSeconds(400.0);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  N := Sess.ApplyEvent(KeyCharEvent(Ord('s'), [kmCtrl]).Key, Fx);
  CheckEqual(0, N, 'stash toggle emits no effect');
  CheckEqual('', Sess.EditorContent, 'non-empty stashes and clears');
  CheckTrue(Sess.EscHasStash, 'slot holds the draft');
  N := Sess.ApplyEvent(KeyCharEvent(Ord('s'), [kmCtrl]).Key, Fx);
  CheckEqual(0, N, 'pop emits no effect');
  CheckEqual('ab', Sess.EditorContent, 'empty pops the stash back');
  CheckFalse(Sess.EscHasStash, 'slot consumed by pop');
  { 空按无槽：吞键，编辑器不插字符。 }
  N := Sess.ApplyEvent(KeyCharEvent(Ord('s'), [kmCtrl]).Key, Fx);
  CheckEqual('', Sess.EditorContent, 'noop pop leaves the editor alone');
  Sess.Free;
end;

{ t13x：narrow 合并行也有 arm 面（70x20：Hint/Status 双空，确认/召回提示
  落合并行右侧，`❯` + 输入优先——LAYOUT §2.4 一行两用）。 }
procedure TestEscArmMergedRowNarrow;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('esmnar'));
  Sess.SetNowSeconds(500.0);
  { 静默基线：无 arm 无槽时合并行无提示串（锁不泄漏）。 }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 70, 20), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('再按一次', AllText(B)) = 0, 'idle narrow has no arm hint');
  CheckTrue(Pos('召回草稿', AllText(B)) = 0, 'idle narrow has no recall hint');
  B.Free;
  Sess.ApplyEvent(KeyCharEvent(Ord('d'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('r'), []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(Sess.EscArmActive, 'armed');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 70, 20), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('再按一次', AllText(B)) > 0, 'arm hint on narrow merged row');
  CheckTrue(Pos('dr', AllText(B)) > 0, 'input keeps priority on merged row');
  B.Free;
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(Sess.EscHasStash, 'cleared draft is stashed');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 70, 20), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('召回草稿', AllText(B)) > 0, 'recall hint on narrow merged row');
  B.Free;
  Sess.Free;
end;

{ t13x：short 合并行也有 arm 面（90x10：状态并入 composer 行，同一缝）。
  与 narrow 共缝但几何不同（Status 为空 vs Hint 为空），各钉一版。 }
procedure TestEscArmMergedRowShort;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('esmsh'));
  Sess.SetNowSeconds(600.0);
  Sess.ApplyEvent(KeyCharEvent(Ord('d'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('r'), []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(Sess.EscArmActive, 'armed');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 90, 10), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('再按一次', AllText(B)) > 0, 'arm hint on short merged row');
  CheckTrue(Pos('dr', AllText(B)) > 0, 'input keeps priority on merged row');
  B.Free;
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(Sess.EscHasStash, 'cleared draft is stashed');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 90, 10), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('召回草稿', AllText(B)) > 0, 'recall hint on short merged row');
  B.Free;
  Sess.Free;
end;

{ t13w：escarm 纯面。9 断言里 5 个是边界（过期/非目标/空槽），免得判据漂移。 }
procedure TestEscArmPredicate;
var
  A: TSessionEscArm;
begin
  SessionEscArmInit(A);
  CheckFalse(SessionEscArmActive(A, 0), 'fresh record is not armed');
  Check(SessionEscArmEscOp(False, A, 0) = eaoPass, 'non-target passes');
  Check(SessionEscArmEscOp(True, A, 0) = eaoArm, 'first esc arms');
  A.Armed := True;
  A.ArmedAt := 0.0;
  Check(SessionEscArmEscOp(True, A, 0.5) = eaoFire, 'second esc in TTL fires');
  Check(SessionEscArmEscOp(True, A, 0.8) = eaoFire, 'TTL edge still fires');
  Check(SessionEscArmEscOp(True, A, 0.81) = eaoArm, 'past TTL re-arms');
  Check(SessionStashOp(True, False) = stoStash, 'non-empty stashes');
  Check(SessionStashOp(False, True) = stoPop, 'empty with slot pops');
  Check(SessionStashOp(False, False) = stoNoop, 'empty without slot noops');
end;

{ t13o：Esc 真把 composer **编辑器**清掉（t13w 新语义：双击确认）。
  旧文「一按即清」已随 arm 退役，路径改成：第一按标记、第二按清 + 进槽。
  reducer 的 etComposer 分支与 `efComposerClear` 落地面原样保留（发射改走
  会话侧直写，reducer 侧是镜像已空后的 no-op——t13o 修的半动作不复发）。
  改前 reducer 的 etComposer 分支只清镜像（Composer.Input := Empty）就收工，
  而真编辑器是 core 的 IInputEditor、由 session 持有、reducer 拿不到 ⇒ 屏幕上
  的字一个没少；同时判据 ComposerDirty 读镜像、已经变假，第二次 Esc 连镜像
  路径都走不到。**探针实测**（改前）：「敲 abc 之后 EditorContent='abc'
  Mirror='abc'」→「Esc 之后 EditorContent='abc' Mirror=''」。
  本条走真路径：键盘打字 → Esc → 断言效果 → **按 loop 的做法应用效果** →
  断言编辑器真值归零 → 再敲字确认没有「旧草稿复活」。
  断言的是 `EditorContent`（编辑器真值）而不是镜像——镜像是被回填的派生态，
  拿它当判据正是本缺陷的成因。 }
procedure TestEscClearsComposerEditor;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('comp'));
  Sess.ApplyEvent(KeyCharEvent(Ord('d'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('r'), []).Key, Fx);
  CheckEqual('dr', Sess.EditorContent, 'typed into the editor');
  { t13w：第一按只 arm（零 effect、字全在），第二按才真清 + 进槽。 }
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual(0, N, 'first esc only arms (t13w)');
  CheckEqual('dr', Sess.EditorContent, 'armed esc deletes nothing');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual(0, N, 'second esc fires via session direct write (t13w)');
  CheckEqual('', Sess.EditorContent, 'editor really cleared by esc');
  CheckTrue(Sess.EscHasStash, 'cleared draft stashed (t13w)');
  { 这条**没有鉴别力**，明写出来免得下一个人拿它当负例：reducer 的 etComposer
    分支已经把镜像置空了，所以「镜像为空」在回同步与否时都成立（试过去掉
    SyncComposer 的负例，139/0 纹丝不动）。`Clear` 里那次回同步是**防御性**的
    ——它让 `ClearComposer` 单独调用也自洽、并守住 paste 单元自己写的
    「写完编辑器一律回同步」约定，而不是被这条断言钉住的。 }
  CheckEqual('', Sess.State.Composer.Input.Text, 'mirror agrees after clear');
  { 再敲：不得从旧草稿续写（改前会变成 'drx'——旧字其实一直没走） }
  Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
  CheckEqual('x', Sess.EditorContent, 'typing after esc does not revive draft');
  { 空 composer 上再按 Esc：判据已假 ⇒ 无效果、编辑器仍空 }
  Sess.ApplyEvent(KeyCharEvent(Ord('y'), []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  Sess.ClearComposer;
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue((N = 0) or (Fx[0].Kind <> efComposerClear),
    'esc on clean composer is a no-op');
  CheckEqual('', Sess.EditorContent, 'still clean');
  Sess.Free;
end;

{ t13v：`SessionSelEscOp` 纯谓词组。判据逐条钉住「抢什么、不抢什么」，
  9 个断言里 5 个是「不抢」（ssePass）——免得判据漂移成「Esc 包打天下」：
  非 Esc 键、两者都无、scrollback 无而 composer 无，都是落回 taEscape；
  带修饰的 Esc（Shift/Alt/Ctrl）一律按普通 Esc 同例（抢或放行只看选区）。 }
procedure TestSelEscOpPredicate;
begin
  Check(SessionSelEscOp(KeyCodeEvent(kcEsc, []).Key, False, False) = ssePass,
    'predicate: bare esc, nothing selected -> pass');
  Check(SessionSelEscOp(KeyCodeEvent(kcEsc, []).Key, True, False) = sseClearScrollback,
    'predicate: scrollback only -> clear it');
  Check(SessionSelEscOp(KeyCodeEvent(kcEsc, []).Key, False, True) = sseClearEditor,
    'predicate: composer only -> clear it');
  Check(SessionSelEscOp(KeyCodeEvent(kcEsc, []).Key, True, True) = sseClearEditor,
    'predicate: both -> composer first (visible highlight, no silent press)');
  Check(SessionSelEscOp(KeyCharEvent(Ord('c'), [kmCtrl]).Key, True, True) = ssePass,
    'predicate: ctrl+c is not an esc, passes through');
  Check(SessionSelEscOp(KeyCodeEvent(kcEnter, []).Key, True, True) = ssePass,
    'predicate: enter passes through even with selections');
  Check(SessionSelEscOp(KeyCodeEvent(kcEsc, [kmShift]).Key, False, True) = sseClearEditor,
    'predicate: shift+esc still clears the composer selection (input maps esc regardless of modifiers)');
  Check(SessionSelEscOp(KeyCodeEvent(kcEsc, [kmAlt]).Key, True, False) = sseClearScrollback,
    'predicate: alt+esc still clears the scrollback selection');
  Check(SessionSelEscOp(KeyCodeEvent(kcEsc, [kmCtrl]).Key, False, False) = ssePass,
    'predicate: ctrl+esc with nothing selected still passes through');
end;

{ t13v：Esc 有选区时**只清选区、不清全文**。
  本刀修的缺陷：composer 里选着一段字（Ctrl+A 或 Shift+移动）按 Esc，
  会掉进 t13o 的 `etComposer` 把**整条草稿**清掉——单按 Esc 就丢数据，比
  t13o 修的那个还要疼。走真路径：打字 → 全选 → Esc → 文本一字不少、
  选区已空、且**没出任何 effect**（选区段零 effect，Esc 被吞了，根本没变成
  taEscape）。再按一次 Esc：选区已无，本次轮到全文清空（沿 t13o 旧义，
  沿用上方 TestEscClearsComposerEditor 那条落实）。
  composer 排第一的判据也在这里钉住：见 TestEscComposerWinsOverScrollback。 }
procedure TestEscClearsComposerSelection;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('escsel'));
  Sess.ApplyEvent(KeyCharEvent(Ord('d'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('r'), []).Key, Fx);
  CheckEqual('dr', Sess.EditorContent, 'typed into the editor');
  { Ctrl+A 全选（走 core SelectAll） }
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), [kmCtrl]).Key, Fx);
  { Esc：文本全留，选区空，零 effect }
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual(0, N, 'esc on a selection emits no effect');
  CheckEqual('dr', Sess.EditorContent, 'esc clears only the selection, text intact');
  { 选区确实没了：此时 Ctrl+C 阶梯不再出「复制」分支可以间接证明——更直接
    的是连按两次 Esc：第一次 arm（字还在），第二次才清空（t13w 新义，
    旧文「按 t13o 旧义清空」已随 arm 退役）。 }
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual(0, N, 'esc after selection-clear only arms (t13w)');
  CheckEqual('dr', Sess.EditorContent, 'armed esc deletes nothing');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual(0, N, 'second esc fires (t13w)');
  CheckEqual('', Sess.EditorContent, 'draft cleared on the second press');
  CheckTrue(Sess.EscHasStash, 'cleared draft stashed (t13w)');
  Sess.Free;
end;

{ t13v：两者并存时 composer 选区优先。先在 scrollback 拖出残留选区（鼠标
  拖拽，本刀不动它），再在 composer 里全选——这一按 Esc 必须先清 composer
  的，因为它是用户此刻看得见的高亮、有可见反馈；先清 scrollback 那一按是
  暗改（见 SessionSelEscOp 的注）。之后再按一次 Esc，轮到 scrollback 残留。 }
procedure TestEscComposerWinsOverScrollback;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('escsel2'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { scrollback 拖出选区（t13n 旧路径：Anchor≠Head，否则 mkUp 单击会自清） }
  Sess.ApplyMouse(mkDown, mbLeft, 1, 1, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 8, 1, 1010);
  Sess.ApplyMouse(mkUp, mbLeft, 8, 1, 1020);
  CheckTrue(System.Length(Sess.SelectionText) > 0, 'drag left a scrollback selection');
  { composer 打字 + 全选 }
  Sess.ApplyEvent(KeyCharEvent(Ord('d'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('r'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), [kmCtrl]).Key, Fx);
  { 第一按：composer 选区被清，文本还在，scrollback 残留还在（没轮到它） }
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual(0, N, 'esc on composer selection emits no effect');
  CheckEqual('dr', Sess.EditorContent, 'composer text intact');
  CheckTrue(System.Length(Sess.SelectionText) > 0,
    'scrollback left untouched until the composer one is gone');
  { 第二按：轮到 scrollback 残留 }
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual(0, N, 'second esc also emits no effect');
  CheckEqual('', Sess.SelectionText, 'scrollback selection cleared on second press');
  CheckEqual('dr', Sess.EditorContent, 'composer text still intact');
  B.Free;
  Sess.Free;
end;

{ R882 T0.1：Ctrl+C 退出闸必须把 scrollback 选区算作「不让退」的事实。
  编辑页/ composer 都不在场时，鼠标拖出的选区仍应接住 Ctrl+C，而不是退出。 }
procedure TestCtrlCQuitScrollbackSelection;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('ctrlscroll'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  try
    Sess.Render(B);
    CheckEqual('', Sess.SelectionText, 'no scrollback selection before drag');
    CheckFalse(Sess.GrabsCtrlCFromQuit(KeyCharEvent(Ord('c'), [kmCtrl])),
      'no selection -> ctrl+c still quits');
    Sess.ApplyMouse(mkDown, mbLeft, 1, 1, 1000);
    Sess.ApplyMouse(mkDrag, mbLeft, 8, 1, 1010);
    Sess.ApplyMouse(mkUp, mbLeft, 8, 1, 1020);
    CheckTrue(System.Length(Sess.SelectionText) > 0,
      'scrollback selection exists');
    CheckTrue(Sess.GrabsCtrlCFromQuit(KeyCharEvent(Ord('c'), [kmCtrl])),
      'scrollback selection grabs ctrl+c');
  finally
    B.Free;
    Sess.Free;
  end;
end;

{ S33b：/optimize 结果回填——成功替换 composer 全文（标题态清除）、
  失败保留原文 + hint；Enter 提交 `/optimize` 空参 → 提示 }
procedure TestOptimizeBackfill;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
  K: TKeyEvent;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('opt'));
  { 真实流：用户先敲入劣质提示词（editor 原文） }
  Sess.ApplyMsg(TuiMsgTypeChar('帮我写个函数'), Fx);
  CheckEqual('帮我写个函数', Sess.EditorContent, 'original text typed');
  { 再执行 /optimize 带参（参数 = 待优化文本） }
  N := Sess.ApplyMsg(TuiMsgSlashCommand('/optimize 帮我写个函数'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efOptimizePrompt), 'optimize effect');
  CheckEqual('帮我写个函数', Fx[0].Payload, 'optimize payload');
  CheckTrue(Sess.State.Composer.Optimizing, 'optimizing flag on');
  { 模拟桥回注（成功）：文本替换 + 状态清除 }
  Sess.SetOptimizeResult('优化：请以快速排序实现', True);

  CheckEqual('优化：请以快速排序实现', Sess.EditorContent, 'backfilled text');
  CheckFalse(Sess.State.Composer.Optimizing, 'optimizing cleared');
  CheckEqual('', Sess.State.Composer.OptimizeHint, 'no hint on success');
  { core ReplaceContent 单快照：一次 Ctrl+Z 恢复原文（S33b 验收） }
  K := Default(TKeyEvent);
  K.Ch := Ord('z');
  K.Modifiers := [kmCtrl];
  Sess.ApplyEvent(K, Fx);
  CheckEqual('帮我写个函数', Sess.EditorContent, 'one undo restores original');
  { 再失败：原文保留 + hint }
  Sess.ApplyMsg(TuiMsgSlashCommand('/optimize 再试一次'), Fx);
  Sess.SetOptimizeResult('', False);
  CheckEqual('帮我写个函数', Sess.EditorContent, 'failed keeps text');
  CheckTrue(Sess.State.Composer.OptimizeHint <> '', 'failed hint set');
  { 空参数：dispatch 提示无效果 }
  N := Sess.ApplyMsg(TuiMsgSlashCommand('/optimize'), Fx);
  CheckEqual(0, N, 'no effect for empty optimize');
  CheckTrue(Sess.State.Composer.OptimizeHint <> '', 'empty-input hint');
  Sess.Free;
end;

{ 刀 23 SetImageProtocol：默认 / sixel → 降级（首行元数据）；
  kitty → 像素占位（头文件 PNG 解码失败则 fail-closed 留空格）；
  core 放置队列已迁出（TImageManager.Resolve 待 P5 回接），本测只断言
  buffer 文本面，不再断言放置计数 }
procedure TestSetImageProtocol;
var
  Sess: TuiSession;
  B: TBuffer;
  LURI: string;
begin
  LURI := 'data:image/png;base64,' + Base64Encode(TestPngHeader(1, 1));
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeImageSnap(LURI));
  { 默认（未启用 kitty）：降级，元数据行含 PNG 标记 }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 60), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('PNG', AllAsString(B)) > 0, '默认协议降级（元数据行）');
  B.Free;
  { sixel：无终端解码能力 → 同样降级 }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 60), TCell(CELL_EMPTY));
  Sess.SetImageProtocol(ipSixel);
  Sess.Render(B);
  CheckTrue(Pos('PNG', AllAsString(B)) > 0, 'sixel 降级（元数据行）');
  B.Free;
  { kitty：像素占位（头文件 PNG 半块解码失败 → fail-closed 无元数据行，不崩） }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 60), TCell(CELL_EMPTY));
  Sess.SetImageProtocol(ipKitty);
  Sess.Render(B);
  CheckTrue(Pos('PNG', AllAsString(B)) = 0, 'kitty 头文件无降级行（像素路径）');
  B.Free;
  Sess.Free;
end;

procedure TestEditorWordDeleteKeys;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  try
    Sess.ApplyMsg(TuiMsgTypeChar('hello world'), Fx);
    CheckEqual('hello world', Sess.EditorContent, 'typed text');
    { Delete 键：普通模式经过 TuiMapKey 让位 → editor.DeleteForward }
    Sess.ApplyEvent(KeyCodeEvent(kcDelete, []).Key, Fx);
    CheckEqual('hello world', Sess.EditorContent, 'delete at end is noop');
    Sess.ApplyMsg(TuiMsgComposerMove(-1), Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcDelete, []).Key, Fx);
    CheckEqual('hello worl', Sess.EditorContent, 'delete key removes char');
    { Ctrl+Backspace：让位 → editor.DeleteWordBackward }
    Sess.ApplyEvent(KeyCodeEvent(kcBackspace, [kmCtrl]).Key, Fx);
    CheckEqual('hello ', Sess.EditorContent, 'ctrl+backspace deletes word');
  finally
    Sess.Free;
  end;
end;

{ S38+3：Home/End 编辑态行首/尾（让位）+ Ctrl+Home/End 全局滚
  顶/底（阅读保留）+ Ctrl+←/→ 词移动 + Ctrl+Delete 前向删词 +
  Shift+← 选区删 }
procedure TestEditorHomeEndWordMove;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  S: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  try
    Sess.ApplyMsg(TuiMsgTypeChar('hello world'), Fx);
    { Home 无修饰 → 让位 editor 行首 }
    Sess.ApplyEvent(KeyCodeEvent(kcHome, []).Key, Fx);
    Sess.ApplyMsg(TuiMsgTypeChar('X'), Fx);
    CheckEqual('Xhello world', Sess.EditorContent, 'home moves to line start');
    { End 无修饰 → 行尾 }
    Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
    Sess.ApplyMsg(TuiMsgTypeChar('Y'), Fx);
    CheckEqual('Xhello worldY', Sess.EditorContent, 'end moves to line end');
    { Ctrl+Right 词移动：行首 → 'world' 前 }
    Sess.ApplyEvent(KeyCodeEvent(kcHome, []).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcRight, [kmCtrl]).Key, Fx);
    Sess.ApplyMsg(TuiMsgTypeChar('Q'), Fx);
    CheckEqual('Xhello QworldY', Sess.EditorContent, 'ctrl+right moves by word');
    { Ctrl+Left 词移动：行首 → 行尾 → 词首 }
    Sess.ApplyEvent(KeyCodeEvent(kcHome, []).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcLeft, [kmCtrl]).Key, Fx);
    Sess.ApplyMsg(TuiMsgTypeChar('R'), Fx);
    CheckEqual('Xhello RQworldY', Sess.EditorContent, 'ctrl+left moves by word');
    { Ctrl+Delete 前向删词：'Xhello QRworldY' 行首删到 'world' 词首 }
    Sess.ApplyEvent(KeyCodeEvent(kcHome, []).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcDelete, [kmCtrl]).Key, Fx);
    S := Sess.EditorContent;
    Check(S = 'RQworldY', 'ctrl+delete removes first word');
    { Shift+Left 选区删：行尾 ←← 选末两字符 → Delete 删选区 }
    Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcLeft, [kmShift]).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcLeft, [kmShift]).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcDelete, []).Key, Fx);
    Check(Sess.EditorContent = 'RQworl',
      'shift+left selection deleted two chars');
    { Ctrl+Home/Ctrl+End → 全局滚动保留（内容不动、不崩溃） }
    Sess.ApplyEvent(KeyCodeEvent(kcHome, [kmCtrl]).Key, Fx);
    CheckTrue(Sess.EditorContent <> '', 'ctrl+home keeps content');
    Sess.ApplyEvent(KeyCodeEvent(kcEnd, [kmCtrl]).Key, Fx);
    CheckTrue(Sess.EditorContent <> '', 'ctrl+end keeps content');
  finally
    Sess.Free;
  end;
end;

{ R27 更名：S38+ 终端粘贴入口 = `PasteTerminalText`；本腿即「页不在场 →
  composer 原路」行径。 }
procedure TestPasteTerminalText;
var Sess: TuiSession;
    Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  try
    { S38+ 终端粘贴：整包文本进 composer editor（多行保留；面板静默关） }
    Sess.PasteTerminalText('def f():' + #10 + '  return 1');
    CheckEqual('def f():' + #10 + '  return 1', Sess.EditorContent,
      'paste text lands in editor');
    CheckTrue(not Sess.CompletionOpen, 'paste closes completion panel');
  finally
    Sess.Free;
  end;
end;

{ R27：终端粘贴去处路由单点——编辑页在场进页 buffer（composer 不落），
  页不在场走 composer（上一腿即此行径）。插入点 = 页光标；开面光标在
  字节 0（editor 门面 ReplaceContent(...,0)），故粘贴落在文首。 }
procedure TestPasteEditorPageRouting;
var
  Sess: TuiSession;
  Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  try
    CheckTrue(Sess.EditorOpen('routing.pas', 'ab' + #10 + 'cd', tfrOk, 5,
      False, True, ''), 'editor page opens (R27)');
    CheckTrue(Sess.EditorActive, 'editor page active (R27)');
    Sess.PasteTerminalText('XY');
    CheckEqual('XYab' + #10 + 'cd', Sess.EditorContentText,
      'paste lands in editor page buffer (R27)');
    CheckEqual('', Sess.EditorContent, 'composer untouched (R27)');
    CheckEqual(1, Sess.EditorDirtyKind, 'page dirty after paste (R27)');
  finally
    Sess.Free;
  end;
end;

{ R882 T0.2：遮挡层先于编辑页。编辑页在场时，confirm 的 y/n/Esc 与主题
  picker 的字符键必须先归 overlay；编辑页 buffer 零变化。 }
procedure TestEditorOverlayPriority;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);

  { confirm：y 只应答，不写文件 }
  Sess := TuiSession.Create(Th);
  try
    CheckTrue(Sess.EditorOpen('overlay.pas', 'abc', tfrOk, 3, False, True, ''),
      'editor page opens for confirm leg');
    Sess.SetConfirmPending('bash', 'permission policy requires confirmation');
    N := Sess.ApplyEvent(KeyCharEvent(Ord('y'), []).Key, Fx);
    CheckTrue((N = 1) and (Fx[0].Kind = efAnswerConfirm),
      'confirm gets y while editor page is open');
    CheckFalse(Sess.ConfirmOpen, 'confirm closed after y');
    CheckEqual('abc', Sess.EditorContentText, 'editor buffer untouched by confirm y');
  finally
    Sess.Free;
  end;

  { 主题 picker：字符键被吞，编辑页零变化 }
  Sess := TuiSession.Create(Th);
  try
    CheckTrue(Sess.EditorOpen('overlay.pas', 'abc', tfrOk, 3, False, True, ''),
      'editor page opens for picker leg');
    Sess.ApplyMsg(TuiMsgSlashCommand('/theme'), Fx);
    CheckTrue(Sess.State.Theme.PickerOpen, 'theme picker open');
    N := Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
    CheckEqual(0, N, 'picker swallows char with zero effect');
    CheckTrue(Sess.State.Theme.PickerOpen, 'picker stays open');
    CheckEqual('abc', Sess.EditorContentText, 'editor buffer untouched by picker char');
  finally
    Sess.Free;
  end;
end;

{ 刀 57：整段粘贴本地图片路径 → `[Image #N: path]` 占位符；
  不存在文件/普通文本原样粘贴 }
procedure TestPasteImagePath;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  LDir, LPath: string;
begin
  LDir := PathJoin2(GetTempDir, 'code888-k57-paste');
  if Exists(LDir) then RemoveAll(LDir);
  MkdirAll(LDir, $1ED);
  LPath := PathJoin2(LDir, 'shot.png');
  WriteFileText(LPath, 'fakepng');
  try
    Th := TuiThemeBuild(ttGrokNight);
    Sess := TuiSession.Create(Th);
    try
      Sess.PasteTerminalText(LPath);
      CheckEqual('[Image #1: ' + LPath + ']', Sess.EditorContent,
        'image path paste becomes placeholder');
      { 第二张：序号递增 }
      Sess.PasteTerminalText(LPath);
      CheckEqual('[Image #1: ' + LPath + '][Image #2: ' + LPath + ']',
        Sess.EditorContent, 'second placeholder increments number');
      Sess.Free;   { 重开一个会话验证失败面 }
      Sess := TuiSession.Create(Th);
      Sess.PasteTerminalText(PathJoin2(LDir, 'missing.png'));
      CheckEqual(PathJoin2(LDir, 'missing.png'), Sess.EditorContent,
        'missing file pasted as plain text');
      Sess.Free;
      Sess := TuiSession.Create(Th);
      Sess.PasteTerminalText('plain words');
      CheckEqual('plain words', Sess.EditorContent,
        'non-path text untouched');
    finally
      Sess.Free;
    end;
  finally
    RemoveAll(LDir);
  end;
end;

{ 刀 58：Ctrl+V 剪贴板位图直粘——GClipboardImageReader 注入假剪贴板，
  零子进程验证占位符插入/序号递增/落盘字节保真/非图与空剪贴板静默 }
var
  GTestClipBytes: TBytes;

function FakeClipboardImage: TBytes;
begin
  Result := GTestClipBytes;
end;

{ t13q：剪贴板**文本**链的注入点与生产链隔离开关。本用例只验图片，所以文本链
  必须**显式置空**——不置的话它会去读这台机器真实的剪贴板（本机上第一次跑
  就真读到了内容，`clipboard bitmap becomes placeholder` 直接红成一段不相干
  的文字）。任何新增的剪贴板生产链都有这个风险，**每个碰 Ctrl+V 的用例都要
  显式处置它**，不能指望「机器上恰好没有剪贴板」。 }
var
  GTestClipText: string;

function FakeClipboardText: string;
begin
  Result := GTestClipText;
end;

{ K66 流式渐进：UpdateStreamingTail(AThink, AText) 注入 → 转录尾块出现
  （thinking 通道同样驱动）；清空恢复；SetSnapshot 重投影保留在飞尾 }
procedure TestStreamingTail;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  LMsg: TMessage;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  try
    LMsg := Default(TMessage);
    LMsg.Id := 'u1';
    LMsg.Role := mrUser;
    SetLength(LMsg.Parts, 1);
    LMsg.Parts[0].Kind := pkText;
    LMsg.Parts[0].Text := 'hi';
    SetLength(Snap.Messages, 1);
    Snap.Messages[0] := LMsg;

    Sess.SetSnapshot(Snap);
    CheckTrue(Sess.StreamTailActive = False, 'no tail initially');
    CheckEqual(1, Sess.ScrollbackBlockCount, 'baseline blocks');

    { 仅 thinking → 尾块出现（思考通道独立驱动） }
    Sess.UpdateStreamingTail('thin', '');
    CheckTrue(Sess.StreamTailActive, 'tail active on thinking only');
    CheckEqual(2, Sess.ScrollbackBlockCount, 'tail block appended');

    { 文本到达：仍一块（同块替换） }
    Sess.UpdateStreamingTail('thin', 'Hel');
    CheckEqual(2, Sess.ScrollbackBlockCount, 'growth keeps one tail block');
    Sess.UpdateStreamingTail('thin', 'Hello');
    CheckEqual(2, Sess.ScrollbackBlockCount, 'text growth keeps one block');

    { 在飞期间其他快照到达（tool 事件等）→ 尾块不丢 }
    Sess.SetSnapshot(Snap);
    CheckEqual(2, Sess.ScrollbackBlockCount, 'snapshot reproject keeps tail');

    { 清空（turn 收尾）→ 恢复基线 }
    Sess.UpdateStreamingTail('', '');
    CheckTrue(Sess.StreamTailActive = False, 'tail cleared');
    CheckEqual(1, Sess.ScrollbackBlockCount, 'baseline restored');
  finally
    Sess.Free;
  end;
end;

{ t16 会话tick增量投影：单字符增量走stable-prefix+末块增量+世代守卫，
  无全串比对全量重投影；增量/全量一致性（块数/行数/逐行文本/世代快跳） }
procedure TestTickIncremental;
var
  SA, SB: TuiSession;
  Snap: TSessionSnapshot;
  I: Integer;
  S, Full: string;
  GenBefore, GenAfter: Int64;
  FastBefore, FullBefore: Integer;
  RowsA, RowsB: Integer;
begin
  System.SetLength(Snap.Messages, 2);
  Snap.Messages[0].Id := 'm1';
  Snap.Messages[0].Role := mrUser;
  System.SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkText;
  Snap.Messages[0].Parts[0].Text := 'hi';
  Snap.Messages[1].Id := 'm2';
  Snap.Messages[1].Role := mrAssistant;
  System.SetLength(Snap.Messages[1].Parts, 1);
  Snap.Messages[1].Parts[0].Kind := pkText;
  Snap.Messages[1].Parts[0].Text := 'hello';
  SA := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  SB := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    SA.SetSnapshot(Snap);
    SB.SetSnapshot(Snap);
    CheckEqual(1, SA.TickFullCount, 'baseline full once');
    CheckEqual(0, SA.TickFastCount, 'no fast yet');
    { 单字符增量×10（末块增量）：每步+1字符 }
    S := '';
    for I := 1 to 10 do
    begin
      S := S + 'x';
      SA.UpdateStreamingTail('', S);
    end;
    CheckEqual(10, SA.TickFastCount, 'single-char takes fast path');
    CheckEqual(1, SA.TickFullCount, 'no extra full on stable tail');
    { 全量对照：一次直达终态 }
    Full := S;
    SB.UpdateStreamingTail('', Full);
    { 增量/全量一致：块数/总行/逻辑行/逐行文本 }
    CheckEqual(SB.ScrollbackBlockCount, SA.ScrollbackBlockCount, 'blocks match full');
    CheckEqual(SB.Model.TotalRows, SA.Model.TotalRows, 'rows match full');
    CheckEqual(SB.Model.LogicalLineCount, SA.Model.LogicalLineCount, 'logical count match');
    RowsA := SA.Model.LogicalLineCount;
    RowsB := SB.Model.LogicalLineCount;
    CheckEqual(RowsB, RowsA, 'row count equal');
    for I := 0 to RowsA - 1 do
      CheckEqual(SB.Model.LogicalLineText(I), SA.Model.LogicalLineText(I),
        'line ' + IntToStr(I) + ' matches full');
    { 重复快照快跳：同史+同尾+同世代 → 零重投影（世代不变，免树/视图复位） }
    GenBefore := SA.Model.Generation;
    FastBefore := SA.TickFastCount;
    FullBefore := SA.TickFullCount;
    SA.SetSnapshot(Snap);
    GenAfter := SA.Model.Generation;
    CheckEqual(GenBefore, GenAfter, 'duplicate snapshot skips reproject');
    CheckEqual(FastBefore + 1, SA.TickFastCount, 'duplicate counts fast');
    CheckEqual(FullBefore, SA.TickFullCount, 'duplicate adds no full');
    CheckEqual(SB.ScrollbackBlockCount, SA.ScrollbackBlockCount, 'blocks kept after skip');
    { 新史全量：追加消息 → 全量回退（树/视图重建） }
    System.SetLength(Snap.Messages, 3);
    Snap.Messages[2].Id := 'm3';
    Snap.Messages[2].Role := mrUser;
    System.SetLength(Snap.Messages[2].Parts, 1);
    Snap.Messages[2].Parts[0].Kind := pkText;
    Snap.Messages[2].Parts[0].Text := 'again';
    SA.SetSnapshot(Snap);
    CheckEqual(FullBefore + 1, SA.TickFullCount, 'new message falls back full');
  finally
    SA.Free;
    SB.Free;
  end;
end;

procedure TestClipboardImagePaste;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  LDir, LPath1, LPath2, LAfter: string;
  LPng, LBack: TBytes;
begin
  { 真 PNG 签名头 + 载荷（过 TuiImageMimeOfBytes 魔数判定） }
  System.SetLength(LPng, 12);
  LPng[0] := $89; LPng[1] := Ord('P'); LPng[2] := Ord('N'); LPng[3] := Ord('G');
  LPng[4] := $0D; LPng[5] := $0A; LPng[6] := $1A; LPng[7] := $0A;
  LPng[8] := $00; LPng[9] := $00; LPng[10] := $01; LPng[11] := $02;
  LDir := PathJoin2(GetTempDir, 'code888-paste');
  if Exists(LDir) then RemoveAll(LDir);
  try
    Th := TuiThemeBuild(ttGrokNight);
    GClipboardImageReader := @FakeClipboardImage;
    GClipboardTextReader := @FakeClipboardText;
    code888.tui.cliptext.GClipboardProdDisabled := True;  { t13q 文本链隔离 }
    try
      GTestClipBytes := LPng;
      GTestClipText := '';
      Sess := TuiSession.Create(Th);
      try
        Sess.ApplyEvent(KeyCharEvent(Ord('v'), [kmCtrl]).Key, Fx);
        LPath1 := PathJoin2(LDir, 'paste-1.png');
        CheckEqual('[Image #1: ' + LPath1 + ']', Sess.EditorContent,
          'clipboard bitmap becomes placeholder');
        CheckTrue(Exists(LPath1), 'pasted image landed in temp file');
        { 字节保真：落盘内容 = 剪贴板原始字节 }
        LBack := ReadFile(LPath1);
        CheckEqual(12, System.Length(LBack), 'temp file byte count');
        CheckTrue((System.Length(LBack) > 0) and (LBack[0] = $89),
          'temp file keeps PNG magic');
        { 第二次：序号递增，空槽推进到 paste-2 }
        Sess.ApplyEvent(KeyCharEvent(Ord('v'), [kmCtrl]).Key, Fx);
        LPath2 := PathJoin2(LDir, 'paste-2.png');
        CheckEqual('[Image #1: ' + LPath1 + '][Image #2: ' + LPath2 + ']',
          Sess.EditorContent, 'second paste increments slot and number');
        { 非 PNG 垃圾字节 → 静默，composer 不动 }
        LAfter := Sess.EditorContent;
        System.SetLength(GTestClipBytes, 4);
        GTestClipBytes[0] := Ord('j'); GTestClipBytes[1] := Ord('u');
        GTestClipBytes[2] := Ord('n'); GTestClipBytes[3] := Ord('k');
        Sess.ApplyEvent(KeyCharEvent(Ord('v'), [kmCtrl]).Key, Fx);
        CheckEqual(LAfter, Sess.EditorContent, 'garbage clipboard silent');
        { 空剪贴板 → 静默 }
        System.SetLength(GTestClipBytes, 0);
        Sess.ApplyEvent(KeyCharEvent(Ord('v'), [kmCtrl]).Key, Fx);
        CheckEqual(LAfter, Sess.EditorContent, 'empty clipboard silent');
      finally
        Sess.Free;
      end;
      { reader 未注入回退 → 生产链静默（GClipboardProdDisabled 隔离桌面
        会话：DISPLAY 在位且剪贴板含图时 wl-paste/xclip 会真实成功） }
      GClipboardImageReader := nil;
      GClipboardTextReader := nil;    { t13q：Ctrl+V 先走文本链，见上注 }
      code888.tui.clipimage.GClipboardProdDisabled := True;
      code888.tui.cliptext.GClipboardProdDisabled := True;
      Sess := TuiSession.Create(Th);
      try
        Sess.ApplyEvent(KeyCharEvent(Ord('v'), [kmCtrl]).Key, Fx);
        CheckEqual('', Sess.EditorContent,
          'nil reader falls through production chain silently');
      finally
        Sess.Free;
      end;
    finally
      GClipboardImageReader := nil;
    end;
  finally
    if Exists(LDir) then RemoveAll(LDir);
  end;
end;

{ S33：命令/会话候选 + slash 模式互斥 }
procedure TestCompletionCommandSession;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
  Metas: TSessionMetaArray;
  Dirs: TDirEntryArray;
K: TKeyEvent;
begin
  System.SetLength(Dirs, 3);
  Dirs[0].Name := 'src'; Dirs[0].IsDir := True;
  Dirs[1].Name := 'smoke.py'; Dirs[1].IsDir := False;
  Dirs[2].Name := 'tests'; Dirs[2].IsDir := True;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('comps'));
  { 行首 '/' 走 slash 菜单，补全面板不打开（互斥） }
  Sess.ApplyEvent(KeyCharEvent(Ord('/'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('t'), []).Key, Fx);
  CheckFalse(Sess.CompletionOpen, 'slash mode suppresses completion panel');
  { 词中 '/'（非行首）→ 路径语义：根目录基 '/' + 注入 → Tab 补全 }
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);   { 退出 slash }
  Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('h'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('i'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord(' '), []).Key, Fx);
  N := Sess.ApplyEvent(KeyCharEvent(Ord('/'), []).Key, Fx);
  CheckTrue(N = 0, 'bare slash no request');
  N := Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  CheckTrue(N = 1, 'mid-text slash requests root dirlist');
  { 注入根目录条目 → 路径候选（'smok' 唯一命中 smoke.py）→ Tab 补全 }
  Sess.SetCompletionDirs('/', Dirs);
  Sess.ApplyEvent(KeyCharEvent(Ord('m'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('o'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('k'), []).Key, Fx);
  CheckTrue(Sess.CompletionOpen, 'mid-text slash opens path panel');
  K := Default(TKeyEvent);
  K.Code := kcTab;
  Sess.ApplyEvent(K, Fx);
  CheckTrue(Pos('/smoke.py', Sess.EditorContent) > 0, 'tab fills path name');
  { 会话候选：标题词（≥3 字符）命中（新会话避免残串干扰） }
  Sess.Free;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('comps'));
  System.SetLength(Metas, 1);
  Metas[0].Id := 's-aaa';
  Metas[0].Title := 'hello world';
  Metas[0].MessageCount := 3;
  Sess.SetCompletionSessions(Metas);
  Sess.ApplyEvent(KeyCharEvent(Ord('h'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('e'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('l'), []).Key, Fx);
  CheckTrue(Sess.CompletionOpen, 'session title word opens panel');
  K.Code := kcTab;
  Sess.ApplyEvent(K, Fx);
  CheckTrue(Pos('s-aaa ', Sess.EditorContent) > 0, 'session id tab fills');
  { 短词不弹（<3 字符噪音阈值） }
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  CheckFalse(Sess.CompletionOpen, 'short word keeps panel closed');
  Sess.Free;
end;

{ S26 右栏 Context：从快照派生 RecentTools（去重、从后往前、限 8 个） }
{ 审查批次1 high-1：**RecentTools 封顶不得跳过子代理归并**。
  根因：封顶处用 `Exit` 直接返回整个函数，而 `Result.Subagents := ...` 在两层
  循环之后（derive.pas:102）⇒ 会话里出现第 8 个不同工具名后，Subagents 永远为
  nil，右栏 subagents 面板与 svSubagents 子视图从此恒空且无提示。
  常规配置（bash/read/edit/write/grep/glob/todo/plan）就能触发。
  既有门测只用 2 个工具，抓不到。 }
{ 审查批次1 high-2：**WrapPromptBody 的行计数必须初始化**。
  FPC 不初始化局部整型 ⇒ 旧实现 LCount 为栈垃圾值；一旦残留 ≥200，确认卡正文
  在第一个换行段后就截断并显示 '…'，用户只看到长命令的头一小段却按「允许一次」
  批准整条命令（默认选中项）。本门：同一输入反复调用 200 次，结果必须恒等
  且不被意外截断（脏栈值会让结果随调用次序漂移）。 }
procedure DirtyStack(ADepth: Integer);
var
  LFrame: array[0..63] of Integer;
  I: Integer;
begin
  for I := 0 to 63 do
    LFrame[I] := 200 + ADepth;   { 刻意写 200+：模拟 LCount 读到脏值 }
  if ADepth > 0 then
    DirtyStack(ADepth - 1);
  { 让 LFrame 活到返回后，防止被优化掉 }
  if LFrame[0] = 0 then
    WriteLn(StdErr, 'dirty-stack never');
end;

{ 审查批次2 high-2：**OverlayActive 必须列出所有独占面板**。
  旧实现漏了 Doctor.Open 与 PermReview.Open，而它们的键路只在 KeyOp 内
  （keyroute.pas:1131/1160），KeyOp 仅在 OverlayActive=True 时才先跑 ⇒
  这两个面板打开时按键会被送进编辑页（「编辑页在场：一律吞键」），y/Enter/Esc
  被当正文写进文件、面板既不能确认也不能关闭。
  **门的形式说明（诚实）**：完整行为门需要构造 TKeyRouteCtl 的 20 个依赖
  （PConfirm/FReview/FState/... 全非 nil），成本与脆弱度都高；这里用
  「聚合清单完整性」门——断言 OverlayActive 的聚合表达式覆盖全部独占面板。
  它不能替代行为门，但能在有人删掉某一行时立即红。 }
procedure TestOverlayActiveAggregatesAllExclusivePanels;
var
  Src: string;
  Body: string;
  LPos, LEnd: Integer;
  Needles: array[0..3] of string;
  I: Integer;
begin
  { 门从仓库根运行（Makefile 的 test-tui 即如此）；找不到就跳过并如实记录。 }
  Src := '';
  if FileExists('src/code888.tui.session.keyroute.pas') then
    Src := ReadFileText('src/code888.tui.session.keyroute.pas')
  else if FileExists('../../src/code888.tui.session.keyroute.pas') then
    Src := ReadFileText('../../src/code888.tui.session.keyroute.pas');
  if Src = '' then
  begin
    CheckTrue(True, 'source not reachable from cwd; aggregation gate skipped');
    Exit;
  end;
  { 取 OverlayActive 实现体（从实现行到下一个 end;）。 }
  LPos := Pos('function TKeyRouteCtl.OverlayActive(AMemoOpen: Boolean): Boolean;', Src);
  CheckTrue(LPos > 0, 'OverlayActive implementation found');
  LEnd := Pos('end;', Copy(Src, LPos, 4000));
  CheckTrue(LEnd > 0, 'implementation body terminated');
  Body := Copy(Src, LPos, LEnd);
  { 独占面板清单：每个都必须在聚合表达式里出现。 }
  Needles[0] := 'PConfirm^.Open';
  Needles[1] := 'FReview.IsOpen';
  Needles[2] := 'Doctor.Open';
  Needles[3] := 'PermReview.Open';
  for I := 0 to 3 do
    CheckTrue(Pos(Needles[I], Body) > 0,
      'OverlayActive must aggregate ' + Needles[I] +
      ' (else its keys fall through to the editor)');
end;

{ 审查批次2 high-1：**主列滚动条 DragHit 必须在鼠标释放时复位**。
  旧实现只在 ApplyScrollBarHit 的 mkDown 分支赋值，全单元再无 `:= shNone`
  ⇒ 点一次滚动条后 DragHit 永远非 shNone，此后每次鼠标释放都在 MouseUpCb
  早退、MouseUp 永不执行：双击/三击选词、拖选自动复制、单击根块开模态全部
  永久失效，直到重建会话。左树同类实现（session.tree.pas:692/697）两处都复位。
  **门的形式说明（诚实）**：完整行为门要构造 TPointerCtl 的 14 个依赖，
  成本不成比例；这里断言「复位点存在」这一不变量——删掉复位行即红。 }
procedure TestPointerDragHitResetInvariant;
var
  Src, Body: string;
  LPos: Integer;
begin
  Src := '';
  if FileExists('src/code888.tui.session.pointerctl.pas') then
    Src := ReadFileText('src/code888.tui.session.pointerctl.pas')
  else if FileExists('../../src/code888.tui.session.pointerctl.pas') then
    Src := ReadFileText('../../src/code888.tui.session.pointerctl.pas');
  if Src = '' then
  begin
    CheckTrue(True, 'source not reachable from cwd; invariant gate skipped');
    Exit;
  end;
  { MouseUpCb 体内必须有 DragHit := shNone（消费后复位）。 }
  LPos := Pos('procedure TPointerCtl.MouseUpCb(ANowMs: Int64);', Src);
  CheckTrue(LPos > 0, 'MouseUpCb found');
  Body := Copy(Src, LPos, 2000);   { 该过程含大段注释，窗口需足够 }
  CheckTrue(Pos('DragHit := shNone', Body) > 0,
    'MouseUpCb must reset DragHit (else every later mouse-up is swallowed)');
end;

procedure TestConfirmWrapBodyCountStable;
var
  Lines: TStringArray;
  R: TStringArray;
  I: Integer;
  FirstLen: Integer;
begin
  { 先把栈「弄脏」：递归 12 层、每层占一个含大整型数组的帧并写入 200+，
    再调用 WrapPromptBody。未初始化 LCount 会读到底层残留值（≥200）而在第一段
    后就截断——这是能稳定复现该缺陷的方式（单纯重复调用不脏栈时不会触发）。 }
  DirtyStack(12);
  { 50 行正文（远小于 200 行帽）：任何一次调用都必须完整保留。 }
  System.SetLength(Lines, 50);
  for I := 0 to 49 do
    Lines[I] := 'line-' + IntToStr(I);
  R := code888.tui.session.confirm.prompt.WrapPromptBody(Lines, 40);
  FirstLen := System.Length(R);
  CheckEqual(Int64(50), Int64(FirstLen),
    'short body must not be truncated (dirty LCount would truncate early)');
  { 反复调用：结果必须稳定（脏栈值会随栈内容漂移）。 }
  for I := 1 to 200 do
  begin
    R := code888.tui.session.confirm.prompt.WrapPromptBody(Lines, 40);
    if System.Length(R) <> FirstLen then
      Break;
  end;
  CheckEqual(Int64(FirstLen), Int64(System.Length(R)),
    'wrap result must be stable across repeated calls');
end;

{ 审查批次4 high-1：**session-accept 必须在 restore 成功后才落账**。
  旧实现先 NoteSession 再 restore，失败分支只置 Decision := rdNone、不回滚
  ASessionAccept ⇒ 用户按 s（本会话免问）后若 restore 失败，本会话之后每次
  /review 都被判「已接受」而**静默跳过复核**（fail-open）。
  **门的形式（诚实）**：行为门需 of object 回调，FPC 下 `@Obj.Method` /
  TMethod 转换 / 直接赋同类型变量三种写法都会丢 Self 或报类型错（实测多轮），
  脆弱度不成比例。故用**顺序不变量门**：断言 NoteSession 的延迟形式出现在
  AOnRestore 调用之后。挪回旧位置即红。 }
{ Phase1 medium 批A（2026-11-28）：4 条修复的门测。
  ① ToolRisk 未知工具必须 crSensitive（旧实现末行 crSafe ⇒ 权限面 fail-open）
  ② SessionModalSearchBackspace 按码点退格（旧按字节 ⇒ 中文被撕成非法 UTF-8）
  ③ SessionConfirmBoxBackspace 同上
  ④ SessionConfirmDenyNormalize 截断不劈开码点 + 追加守卫按字节预算 }
{ Phase1 medium 批C（2026-11-28）：2 组不变量门。
  ① TTreeCtl.KeyOp/SearchKeyOp/NavKeyOp 的 Result 必须初始化
     （旧实现 pass-through 路径返回栈垃圾 ⇒ loop 按 N 发从未写入的 effect）
  ② WrapPromptBody 的 200 行截断标记必须落得下（旧实现 AddLine 丢弃它） }
{ Phase1 medium 批D（2026-11-28）：4 组不变量门。
  ① editor KeyOp 必须有 FRefState 键路（旧实现有 UI 承诺无输入路由，
     Esc 会关掉编辑页）
  ② view.frame 的滚动总高必须计入 ChromeRows 且在 SetWrapWidth 之后取
  ③ view.coord 的滚轮锚点必须走 SessionFollowRowMax（与 Row0 同口径）
  ④ tree.Render 抽屉开时不得清搜索焦点 }
{ Phase1 medium 批E（2026-11-28）：3 组不变量门。
  ① slash 命中数组先清零 + writer 见 0 终止（旧实现消费栈垃圾）
  ② slash 命中下标与写入串同坐标系（旧实现高亮左移一位）
  ③ 侧栏行按显示列裁剪（旧实现按字节切 CJK 出非法 UTF-8） }
{ Phase1 medium 批F（2026-11-28）：3 组不变量门。
  ① view.image 链接扫描容量按行数给（旧实现固定 64 ⇒ 高终端静默丢 span）
  ② view.picker 预览行裁剪到盒宽 + header 判底（旧实现画到盒外）
  ③ view.subview todo 跟随选中滚动（旧实现选第 5 项后 ❯ 画不出） }
{ Phase1 medium 收尾（2026-11-30）：slash filter 行必须按宽度裁剪。
  旧实现直接 SetString 不裁剪 ⇒ 用户输入很长的 `/` 过滤串时，过滤行画穿
  工作台右边框/右栏（overlay 直接画到主列外），破坏其它面板；用户可控无界写入。 }
procedure TestSlashFilterRowClipped;
var
  Src, Body: string;
  LPos: Integer;
begin
  Src := '';
  if FileExists('src/code888.tui.session.view.slash.pas') then
    Src := ReadFileText('src/code888.tui.session.view.slash.pas')
  else if FileExists('../../src/code888.tui.session.view.slash.pas') then
    Src := ReadFileText('../../src/code888.tui.session.view.slash.pas');
  if Src = '' then
  begin
    CheckTrue(True, 'source not reachable; skipped');
    Exit;
  end;
  LPos := Pos('LText := ClipToWidth(TuiSlashFilterText(AFilter), ASubW);', Src);
  CheckTrue(LPos > 0,
    'slash filter row must be clipped to ASubW (else a long filter string ' +
    'draws past the workbench border)');
  CheckTrue(Pos('ClipToWidth(ASuffix, ASubW - LUsed)', Src) > 0,
    'suffix must be clipped by the remaining width');
end;

procedure TestSessionMediumBatchFInvariants;
var
  Src, Body: string;
  LPos: Integer;
begin
  { ① image 链接容量 }
  Src := '';
  if FileExists('src/code888.tui.session.view.image.pas') then
    Src := ReadFileText('src/code888.tui.session.view.image.pas')
  else if FileExists('../../src/code888.tui.session.view.image.pas') then
    Src := ReadFileText('../../src/code888.tui.session.view.image.pas');
  if Src <> '' then
  begin
    CheckTrue(Pos('ABuf.Area.Height * 2', Src) > 0,
      'link overlay capacity must scale with buffer height ' +
      '(fixed 64 silently drops spans on tall terminals)');
    CheckFalse(Pos('SetLength(AOverlay, 64);', Src) > 0,
      'the fixed-64 allocation must be gone');
  end
  else
    CheckTrue(True, 'image source not reachable; skipped');

  { ② picker 预览裁剪 }
  Src := '';
  if FileExists('src/code888.tui.session.view.picker.pas') then
    Src := ReadFileText('src/code888.tui.session.view.picker.pas')
  else if FileExists('../../src/code888.tui.session.view.picker.pas') then
    Src := ReadFileText('../../src/code888.tui.session.view.picker.pas');
  if Src <> '' then
  begin
    LPos := Pos('function SessionViewPickerPreviewRows(', Src);
    CheckTrue(LPos > 0, 'preview rows found');
    LPos := Pos('function SessionViewPickerPreviewRows(', Copy(Src, LPos + 1, MaxInt));
    LPos := Pos('function SessionViewPickerPreviewRows(', Src) + LPos;
    Body := Copy(Src, LPos, 1500);
    CheckTrue(Pos('ClipToWidth(ALines[LI], AWidth)', Body) > 0,
      'preview rows must be clipped to the box width');
    CheckTrue(Pos('if Result >= ABottom then' + #10 + '    Exit;', Body) > 0,
      'preview header must stop at ABottom');
  end
  else
    CheckTrue(True, 'picker source not reachable; skipped');

  { ③ subview todo 跟随 }
  Src := '';
  if FileExists('src/code888.tui.session.view.subview.pas') then
    Src := ReadFileText('src/code888.tui.session.view.subview.pas')
  else if FileExists('../../src/code888.tui.session.view.subview.pas') then
    Src := ReadFileText('../../src/code888.tui.session.view.subview.pas');
  if Src <> '' then
  begin
    CheckTrue(Pos('LFirst := ASel - LVisible + 1;', Src) > 0,
      'todo subview must scroll to keep the selection visible ' +
      '(else the marker never renders past the visible window)');
    CheckTrue(Pos('for LI := LFirst to System.Length(ATodo) - 1 do', Src) > 0,
      'render loop must start at the computed first row');
  end
  else
    CheckTrue(True, 'subview source not reachable; skipped');
end;

procedure TestSessionMediumBatchEInvariants;
var
  Src, Body: string;
  LPos: Integer;
begin
  { ① + ② slash }
  Src := '';
  if FileExists('src/code888.tui.session.view.slash.pas') then
    Src := ReadFileText('src/code888.tui.session.view.slash.pas')
  else if FileExists('../../src/code888.tui.session.view.slash.pas') then
    Src := ReadFileText('../../src/code888.tui.session.view.slash.pas');
  if Src <> '' then
  begin
    CheckTrue(Pos('FillChar(LHits, SizeOf(LHits), 0);', Src) > 0,
      'slash hit array must be zeroed before matching (else the writer ' +
      'consumes stack garbage)');
    CheckTrue(Pos('if LByte = 0 then', Src) > 0,
      'slash writer must stop at the first zero hit');
    CheckTrue(Pos('LMatchName := System.Copy(LName, 2, System.Length(LName) - 1)', Src) > 0,
      'hit indices must share the coordinate space of the written name ' +
      '(TuiSlashMatch strips the leading slash)');
    CheckTrue(Pos('LMatchName, LHits, ATheme', Src) > 0,
      'writer must receive the slash-stripped name');
  end
  else
    CheckTrue(True, 'slash source not reachable; skipped');

  { ③ panel 按显示列裁剪 }
  Src := '';
  if FileExists('src/code888.tui.session.view.panel.pas') then
    Src := ReadFileText('src/code888.tui.session.view.panel.pas')
  else if FileExists('../../src/code888.tui.session.view.panel.pas') then
    Src := ReadFileText('../../src/code888.tui.session.view.panel.pas');
  if Src <> '' then
  begin
    CheckTrue(Pos('TuiEllipsize(Result, AWidth)', Src) > 0,
      'side panel rows must clip by display columns (byte Copy splits CJK)');
    CheckFalse(Pos('if System.Length(Result) > AWidth then' + #10 +
      '    Result := System.Copy(Result, 1, AWidth);', Src) > 0,
      'byte-wise clipping must be gone');
  end
  else
    CheckTrue(True, 'panel source not reachable; skipped');
end;

procedure TestSessionMediumBatchDInvariants;
var
  Src, Body: string;
  LPos: Integer;
begin
  { ① references 键路 }
  Src := '';
  if FileExists('src/code888.tui.session.editor.pas') then
    Src := ReadFileText('src/code888.tui.session.editor.pas')
  else if FileExists('../../src/code888.tui.session.editor.pas') then
    Src := ReadFileText('../../src/code888.tui.session.editor.pas');
  if Src <> '' then
  begin
    LPos := Pos('function TEditorPageCtl.KeyOp(', Src);
    CheckTrue(LPos > 0, 'editor KeyOp found');
    Body := Copy(Src, LPos, 12000);
    CheckTrue(Pos('if FRefState.Active then', Body) > 0,
      'editor KeyOp must route keys to the references panel ' +
      '(else Esc closes the page and the footer promises dead keys)');
    CheckTrue(Pos('ReferenceMove(', Body) > 0, 'references up/down routed');
    CheckTrue(Pos('ReferenceJump(', Body) > 0, 'references enter routed');
  end
  else
    CheckTrue(True, 'editor source not reachable; skipped');

  { ② frame chrome 计入总高 }
  Src := '';
  if FileExists('src/code888.tui.session.view.frame.pas') then
    Src := ReadFileText('src/code888.tui.session.view.frame.pas')
  else if FileExists('../../src/code888.tui.session.view.frame.pas') then
    Src := ReadFileText('../../src/code888.tui.session.view.frame.pas');
  if Src <> '' then
  begin
    CheckTrue(Pos('AModel.TotalRows + AFollow.ChromeRows', Src) > 0,
      'frame scroll total must include ChromeRows (else top content is hidden ' +
      'without a scrollbar and the wheel branch dies)');
  end
  else
    CheckTrue(True, 'frame source not reachable; skipped');

  { ③ 滚轮锚点同口径 }
  Src := '';
  if FileExists('src/code888.tui.session.view.coord.pas') then
    Src := ReadFileText('src/code888.tui.session.view.coord.pas')
  else if FileExists('../../src/code888.tui.session.view.coord.pas') then
    Src := ReadFileText('../../src/code888.tui.session.view.coord.pas');
  if Src <> '' then
  begin
    { 取**实现**（interface 声明在前，实现是第二次出现）。 }
    LPos := Pos('procedure SessionViewWheelAnchor(', Src);
    CheckTrue(LPos > 0, 'WheelAnchor declaration found');
    LPos := Pos('procedure SessionViewWheelAnchor(', Copy(Src, LPos + 1, MaxInt));
    CheckTrue(LPos > 0, 'WheelAnchor implementation found');
    LPos := Pos('procedure SessionViewWheelAnchor(', Src) + LPos;
    Body := Copy(Src, LPos, 1500);
    { 只认**赋值语句里的**调用（注释里也出现该名，不能误判）。 }
    CheckTrue(Pos('AView.Offset := SessionFollowRowMax(', Body) > 0,
      'wheel anchor must use SessionFollowRowMax (bare ATotal-AH jumps by ChromeRows)');
  end
  else
    CheckTrue(True, 'coord source not reachable; skipped');

  { ④ 抽屉不清搜索焦点 }
  Src := '';
  if FileExists('src/code888.tui.session.tree.pas') then
    Src := ReadFileText('src/code888.tui.session.tree.pas')
  else if FileExists('../../src/code888.tui.session.tree.pas') then
    Src := ReadFileText('../../src/code888.tui.session.tree.pas');
  if Src <> '' then
  begin
    CheckTrue(Pos('if not FDrawerOpen then' + #10 + '      FTreeSearch := False;', Src) > 0,
      'tree Render must keep search focus while the drawer is open ' +
      '(else Ctrl+F never focuses in narrow layout)');
  end
  else
    CheckTrue(True, 'tree source not reachable; skipped');
end;

procedure TestTreeAndPromptInvariants;
var
  Src, Body: string;
  LPos, LEnd: Integer;
begin
  { ① tree KeyOp 三个入口都要有 Result := 0 }
  Src := '';
  if FileExists('src/code888.tui.session.tree.pas') then
    Src := ReadFileText('src/code888.tui.session.tree.pas')
  else if FileExists('../../src/code888.tui.session.tree.pas') then
    Src := ReadFileText('../../src/code888.tui.session.tree.pas');
  if Src <> '' then
  begin
    LPos := Pos('function TTreeCtl.SearchKeyOp(', Src);
    CheckTrue(LPos > 0, 'SearchKeyOp found');
    Body := Copy(Src, LPos, 1500);
    CheckTrue(Pos('Result := 0;', Body) > 0,
      'SearchKeyOp must initialize Result (pass-through would return stack garbage)');
    LPos := Pos('function TTreeCtl.NavKeyOp(', Src);
    CheckTrue(LPos > 0, 'NavKeyOp found');
    Body := Copy(Src, LPos, 1500);
    CheckTrue(Pos('Result := 0;', Body) > 0, 'NavKeyOp must initialize Result');
    LPos := Pos('function TTreeCtl.KeyOp(', Src);
    CheckTrue(LPos > 0, 'KeyOp found');
    Body := Copy(Src, LPos, 2000);
    CheckTrue(Pos('Result := 0;', Body) > 0, 'KeyOp must initialize Result');
  end
  else
    CheckTrue(True, 'tree source not reachable; skipped');

  { ② 截断标记预算：阈值必须是 kConfirmBodyMaxLines - 1 }
  Src := '';
  if FileExists('src/code888.tui.session.confirm.prompt.pas') then
    Src := ReadFileText('src/code888.tui.session.confirm.prompt.pas')
  else if FileExists('../../src/code888.tui.session.confirm.prompt.pas') then
    Src := ReadFileText('../../src/code888.tui.session.confirm.prompt.pas');
  if Src <> '' then
  begin
    LPos := Pos('function WrapPromptBody(', Src);
    CheckTrue(LPos > 0, 'WrapPromptBody found');
    Body := Copy(Src, LPos, 8000);
    LEnd := Pos('kConfirmBodyMaxLines - 1', Body);
    CheckTrue(LEnd > 0,
      'truncation marker needs the reserved line (kConfirmBodyMaxLines - 1) ' +
      'else AddLine drops the marker and the body is silently cut');
  end
  else
    CheckTrue(True, 'prompt source not reachable; skipped');
end;

procedure TestSessionMediumBatchA;
var
  M: TTuiModalState;
  Box: TSessionConfirmBox;
  R: string;
  LFeedback: string;
begin
  { ① 未知工具（MCP/子代理）无桥理由 ⇒ 必须敏感。 }
  CheckEqual(Ord(crSensitive),
    Ord(ToolRisk('mcp__some_server__tool', '{}', '')),
    'unknown tool must be crSensitive (fail-closed)');
  { 白名单读类仍安全（防过度收紧）。 }
  CheckEqual(Ord(crSafe),
    Ord(ToolRisk('ReadFile', '{}', '')),
    'read-only tool stays crSafe');

  { ② modal 搜索退格：中文 3 字节，一次退格应删整个码点。 }
  M := Default(TTuiModalState);
  M.Search := 'ab' + UTF8EncodeToStr(LongWord($4E2D));   { 'ab中' }
  code888.tui.session.state.SessionModalSearchBackspace(M);
  CheckEqual('ab', M.Search,
    'modal search backspace must delete a whole code point (got len ' +
    IntToStr(System.Length(M.Search)) + ')');

  { ③ confirm 拒因退格：同上。 }
  Box := Default(TSessionConfirmBox);
  Box.Feedback := 'x' + UTF8EncodeToStr(LongWord($6587));   { 'x文' }
  code888.tui.session.state.SessionConfirmBoxBackspace(Box);
  CheckEqual('x', Box.Feedback, 'confirm feedback backspace deletes a code point');

  { ④ deny 理由按字节帽截断，但不得劈开码点。 }
  { 构造：198 个 ASCII + 一个 3 字节汉字 = 201 字节。帽 200 ⇒ 字节切会正好
    落在汉字第 2 字节（孤立续字节），码点边界切则回退到 198。 }
  LFeedback := StringOfChar('a', 198) + UTF8EncodeToStr(LongWord($4E2D));
  R := code888.tui.session.state.SessionConfirmDenyNormalize(LFeedback, 200);
  CheckTrue(System.Length(R) <= 200,
    'deny reason must respect the byte cap (got ' + IntToStr(System.Length(R)) + ')');
  CheckEqual(Int64(198), Int64(System.Length(R)),
    'deny reason falls back to the last code point boundary (198 ASCII bytes)');
  { 结果必须是合法 UTF-8：尾部不得是孤立的续字节。 }
  if R <> '' then
    CheckTrue((Byte(R[System.Length(R)]) and $C0) <> $80,
      'truncated deny reason must end on a code point boundary');
end;

procedure TestReviewSessionAcceptOrderingInvariant;
var
  Src, Body: string;
  LPos, LNote, LRestore: Integer;
begin
  Src := '';
  if FileExists('src/code888.tui.session.view.review.pas') then
    Src := ReadFileText('src/code888.tui.session.view.review.pas')
  else if FileExists('../../src/code888.tui.session.view.review.pas') then
    Src := ReadFileText('../../src/code888.tui.session.view.review.pas');
  if Src = '' then
  begin
    CheckTrue(True, 'source not reachable from cwd; ordering gate skipped');
    Exit;
  end;
  LPos := Pos('function SessionViewReviewDecide(var AReview: TReviewState;', Src);
  CheckTrue(LPos > 0, 'SessionViewReviewDecide found');
  Body := Copy(Src, LPos, 12000);   { 该函数含大段注释；实测 AOnRestore 偏移 ~6187 }
  LRestore := Pos('AOnRestore(Patch);', Body);
  LNote := Pos('SessionViewReviewNoteSession(ASessionAccept, rdSessionAccept)', Body);
  CheckTrue(LRestore > 0, 'restore call present');
  CheckTrue(LNote > 0,
    'session-accept must be recorded via the deferred form (rdSessionAccept)');
  CheckTrue(LNote > LRestore,
    'session-accept must be recorded AFTER the restore call (else a failed ' +
    'restore leaves the session marked accepted and review is silently skipped)');
end;

procedure TestSideRecentToolsCapKeepsSubagents;
var
  Snap: TSessionSnapshot;
  Side: TTuiSideExt;
  I: Integer;
  Names: array[0..8] of string;
begin
  Snap := MakeSnap('cap-sub');
  { 8 个不同工具（触发封顶）+ 1 个 run_agent（子代理来源）。 }
  Names[0] := 'bash'; Names[1] := 'read'; Names[2] := 'edit';
  Names[3] := 'write'; Names[4] := 'grep'; Names[5] := 'glob';
  Names[6] := 'todo'; Names[7] := 'plan'; Names[8] := TOOL_RUN_AGENT;
  System.SetLength(Snap.Messages, 9);
  for I := 0 to 8 do
  begin
    System.SetLength(Snap.Messages[I].Parts, 1);
    Snap.Messages[I].Parts[0].Kind := pkToolUse;
    if Names[I] = TOOL_RUN_AGENT then
      Snap.Messages[I].Parts[0].ToolUse := MakeToolCall('cap-sub-1',
        TOOL_RUN_AGENT, '{"prompt":"cap probe"}', tsPending)
    else
      Snap.Messages[I].Parts[0].ToolUse := MakeToolCall('cap-' + IntToStr(I),
        Names[I], '{}', tsCompleted);
  end;
  Side := code888.tui.session.derive.TuiSideFromSnapshot(Snap);
  CheckEqual(Int64(CODE888_TUI_MAX_RECENT_TOOLS),
    Int64(System.Length(Side.RecentTools)), 'recent tools capped');
  CheckTrue(System.Length(Side.Subagents) >= 1,
    'cap must NOT skip subagent merge (got ' +
    IntToStr(System.Length(Side.Subagents)) + ' subagents)');
end;

procedure TestSideFromSnapshot;
var
  Snap: TSessionSnapshot;
  Side: TTuiSideExt;
begin
  Snap := MakeSnap('side');
  System.SetLength(Snap.Messages, 3);
  System.SetLength(Snap.Messages[0].Parts, 2);
  Snap.Messages[0].Parts[0].Kind := pkToolUse;
  Snap.Messages[0].Parts[0].ToolUse.Name := 'bash';
  Snap.Messages[0].Parts[1].Kind := pkText;
  Snap.Messages[0].Parts[1].Text := 'hi';
  System.SetLength(Snap.Messages[1].Parts, 1);
  Snap.Messages[1].Parts[0].Kind := pkToolUse;
  Snap.Messages[1].Parts[0].ToolUse.Name := 'edit';
  System.SetLength(Snap.Messages[2].Parts, 2);
  Snap.Messages[2].Parts[0].Kind := pkToolUse;
  Snap.Messages[2].Parts[0].ToolUse.Name := 'bash';
  Snap.Messages[2].Parts[1].Kind := pkText;
  Snap.Messages[2].Parts[1].Text := 'again';
  Side := code888.tui.session.derive.TuiSideFromSnapshot(Snap);
  CheckEqual(2, System.Length(Side.RecentTools), 'dedup recent tools');
  CheckEqual('bash', Side.RecentTools[0], 'most recent tool first');
  CheckEqual('edit', Side.RecentTools[1], 'older tool second');
  CheckEqual('', Side.Model, 'model stays empty (no source yet)');
  CheckEqual(0, System.Length(Side.Subagents), 'subagents stays empty');
end;

{ S27 待办投影：未配对 tool_use = running；已配对不显示；空镜像 → 空 }
procedure TestTodoFromSnapshot;
var
  Snap: TSessionSnapshot;
  Todo: TTodoItemArray;
begin
  Snap := MakeSnap('todo');
  { 三个 tool_use：bash（未配对）/ edit（配对）/ grep（未配对） }
  System.SetLength(Snap.Messages, 3);
  System.SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkToolUse;
  Snap.Messages[0].Parts[0].ToolUse := MakeToolCall('t-bash', 'bash', '{}', tsPending);
  System.SetLength(Snap.Messages[1].Parts, 2);
  Snap.Messages[1].Parts[0].Kind := pkToolUse;
  Snap.Messages[1].Parts[0].ToolUse := MakeToolCall('t-edit', 'edit', '{}', tsPending);
  Snap.Messages[1].Parts[1].Kind := pkToolResult;
  Snap.Messages[1].Parts[1].ToolResult := MakeToolResultOkText('t-edit', 'ok');
  System.SetLength(Snap.Messages[2].Parts, 1);
  Snap.Messages[2].Parts[0].Kind := pkToolUse;
  Snap.Messages[2].Parts[0].ToolUse := MakeToolCall('t-grep', 'grep', '{}', tsPending);
  Todo := code888.tui.session.derive.TuiTodoFromSnapshot(Snap);
  CheckEqual(2, System.Length(Todo), 'unpaired tools shown');
  CheckEqual('in_progress', Todo[0].Status, 'todo status in_progress');
  CheckEqual('bash', Todo[0].Content, 'first todo is bash');
  CheckEqual('grep', Todo[1].Content, 'second todo is grep (edit paired)');
  { 全配对的镜像 → 无 todo }
  System.SetLength(Snap.Messages, 1);
  System.SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkToolUse;
  Snap.Messages[0].Parts[0].ToolUse := MakeToolCall('t-x', 'bash', '{}', tsPending);
  Todo := code888.tui.session.derive.TuiTodoFromSnapshot(Snap);
  CheckEqual(1, System.Length(Todo), 'single unpaired shown');
  System.SetLength(Snap.Messages[0].Parts, 2);
  Snap.Messages[0].Parts[1].Kind := pkToolResult;
  Snap.Messages[0].Parts[1].ToolResult := MakeToolResultOkText('t-x', 'ok');
  Todo := code888.tui.session.derive.TuiTodoFromSnapshot(Snap);
  CheckEqual(0, System.Length(Todo), 'all paired -> empty todo');
end;

{ 刀 22：显式 todo 工具清单（全量替换、四态、最近调用优先于派生） }
procedure TestTodoExplicitSnapshot;
var
  Snap: TSessionSnapshot;
  Todo: TTodoItemArray;
begin
  Snap := MakeSnap('todo-explicit');
  { 一次 todo 调用（3 项四态）}
  System.SetLength(Snap.Messages, 1);
  System.SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkToolUse;
  Snap.Messages[0].Parts[0].ToolUse := MakeToolCall('t-todo', 'todo',
    '{"items":[{"content":"a","status":"pending"},' +
    '{"content":"b","status":"in_progress"},' +
    '{"content":"c","status":"completed"}]}', tsPending);
  Todo := code888.tui.session.derive.TuiTodoFromSnapshot(Snap);
  CheckEqual(3, System.Length(Todo), 'explicit 3 items');
  CheckEqual('pending', Todo[0].Status, 'first pending');
  CheckEqual('in_progress', Todo[1].Status, 'second in_progress');
  CheckEqual('completed', Todo[2].Status, 'third completed');
  CheckEqual('b', Todo[1].Content, 'content parsed');

  { 最近调用覆盖：第二次调用（2 项）取代第一次 }
  System.SetLength(Snap.Messages[0].Parts, 2);
  Snap.Messages[0].Parts[1].Kind := pkToolUse;
  Snap.Messages[0].Parts[1].ToolUse := MakeToolCall('t-todo2', 'todo',
    '{"items":[{"content":"x"},{"content":"y","status":"cancelled"}]}',
    tsPending);
  Todo := code888.tui.session.derive.TuiTodoFromSnapshot(Snap);
  CheckEqual(2, System.Length(Todo), 'latest call wins');
  CheckEqual('x', Todo[0].Content, 'first of latest');
  CheckEqual('cancelled', Todo[1].Status, 'cancelled status');

  { 显式优先：todo 工具 + 未配对 tool_use 并存 → 以显式清单为准 }
  System.SetLength(Snap.Messages, 2);
  System.SetLength(Snap.Messages[1].Parts, 1);
  Snap.Messages[1].Parts[0].Kind := pkToolUse;
  Snap.Messages[1].Parts[0].ToolUse := MakeToolCall('t-bash', 'bash',
    '{}', tsPending);
  Todo := code888.tui.session.derive.TuiTodoFromSnapshot(Snap);
  CheckEqual(2, System.Length(Todo), 'explicit wins over derived');
  CheckEqual('x', Todo[0].Content, 'still explicit');
end;

{ B2：todo 优先级派生（显式携带 high/low；缺省 medium；非法回落 medium） }
procedure TestTodoPrioritySnapshot;
var
  Snap: TSessionSnapshot;
  Todo: TTodoItemArray;
begin
  Snap := MakeSnap('todo-priority');
  System.SetLength(Snap.Messages, 1);
  System.SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkToolUse;
  Snap.Messages[0].Parts[0].ToolUse := MakeToolCall('t-todo', 'todo',
    '{"items":[{"content":"a","priority":"high"},' +
    '{"content":"b"},' +
    '{"content":"c","priority":"bogus"}]}', tsPending);
  Todo := code888.tui.session.derive.TuiTodoFromSnapshot(Snap);
  CheckEqual(3, System.Length(Todo), '3 items');
  CheckEqual('high', Todo[0].Priority, 'high carried');
  CheckEqual('medium', Todo[1].Priority, 'missing defaults medium');
  CheckEqual('medium', Todo[2].Priority, 'invalid falls back medium');
end;

{ 刀 22：plan 工具内容提取（无调用 '' · 单次 · 最近覆盖） }
procedure TestPlanFromSnapshot;
var
  Snap: TSessionSnapshot;
begin
  Snap := MakeSnap('plan');
  { 无 plan 调用 → 空 }
  System.SetLength(Snap.Messages, 1);
  System.SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkToolUse;
  Snap.Messages[0].Parts[0].ToolUse := MakeToolCall('t-r', 'ReadFile',
    '{"path":"a"}', tsPending);
  CheckEqual('', code888.tui.session.derive.TuiPlanFromSnapshot(Snap), 'no plan -> empty');

  { 单次 plan 调用 → 提取 content }
  Snap.Messages[0].Parts[0].ToolUse := MakeToolCall('t-p', 'plan',
    '{"content":"1. read\n2. write"}', tsPending);
  CheckEqual('1. read' + #10 + '2. write', code888.tui.session.derive.TuiPlanFromSnapshot(Snap),
    'plan content extracted');

  { 两次调用 → 最近覆盖 }
  System.SetLength(Snap.Messages[0].Parts, 2);
  Snap.Messages[0].Parts[1].Kind := pkToolUse;
  Snap.Messages[0].Parts[1].ToolUse := MakeToolCall('t-p2', 'plan',
    '{"content":"revised"}', tsPending);
  CheckEqual('revised', code888.tui.session.derive.TuiPlanFromSnapshot(Snap), 'latest plan wins');
end;

{ B3b：plan 派生配对过滤（拒绝/失败不展示，回退旧批准版；在飞无配对展示） }
procedure TestPlanFromSnapshotDenied;
var
  Snap: TSessionSnapshot;
begin
  Snap := MakeSnap('plan');
  System.SetLength(Snap.Messages, 1);
  { 旧批准版（ok 配对） + 新拒绝版（denied 配对）→ 回退旧版 }
  System.SetLength(Snap.Messages[0].Parts, 4);
  Snap.Messages[0].Parts[0].Kind := pkToolUse;
  Snap.Messages[0].Parts[0].ToolUse := MakeToolCall('t-p1', 'plan',
    '{"content":"old approved"}', tsPending);
  Snap.Messages[0].Parts[1].Kind := pkToolResult;
  Snap.Messages[0].Parts[1].ToolResult := MakeToolResultOkText('t-p1', 'ok');
  Snap.Messages[0].Parts[2].Kind := pkToolUse;
  Snap.Messages[0].Parts[2].ToolUse := MakeToolCall('t-p2', 'plan',
    '{"content":"new denied"}', tsPending);
  Snap.Messages[0].Parts[3].Kind := pkToolResult;
  Snap.Messages[0].Parts[3].ToolResult :=
    MakeToolResultError('t-p2', esAuthorizing, 'user denied: plan');
  CheckEqual('old approved', code888.tui.session.derive.TuiPlanFromSnapshot(Snap),
    'denied plan falls back to approved');
  { 仅拒绝版 → 空（事件流留痕，视图隐藏） }
  System.SetLength(Snap.Messages[0].Parts, 2);
  Snap.Messages[0].Parts[0].Kind := pkToolUse;
  Snap.Messages[0].Parts[0].ToolUse := MakeToolCall('t-p2', 'plan',
    '{"content":"new denied"}', tsPending);
  Snap.Messages[0].Parts[1].Kind := pkToolResult;
  Snap.Messages[0].Parts[1].ToolResult :=
    MakeToolResultError('t-p2', esAuthorizing, 'user denied: plan');
  CheckEqual('', code888.tui.session.derive.TuiPlanFromSnapshot(Snap), 'only denied -> empty');
  { 在飞（无配对）→ 展示（用户要看全文才能批） }
  System.SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkToolUse;
  Snap.Messages[0].Parts[0].ToolUse := MakeToolCall('t-p3', 'plan',
    '{"content":"pending review"}', tsPending);
  CheckEqual('pending review', code888.tui.session.derive.TuiPlanFromSnapshot(Snap),
    'in-flight plan shown');
end;

{ S32 Subagents 投影：run_agent 调用配对 tool_result → running/done/failed；
  非 run_agent 工具不参与；名称取 prompt 首行 }
procedure TestSubagentsFromSnapshot;
var
  Snap: TSessionSnapshot;
  Subs: TSubagentInfoArray;
begin
  Snap := MakeSnap('sub');
  System.SetLength(Snap.Messages, 3);
  { 1: run_agent running（无配对）+ 无关 bash tool_use }
  System.SetLength(Snap.Messages[0].Parts, 2);
  Snap.Messages[0].Parts[0].Kind := pkToolUse;
  Snap.Messages[0].Parts[0].ToolUse := MakeToolCall('sub-a', TOOL_RUN_AGENT,
    '{"prompt":"audit deps"}', tsPending);
  Snap.Messages[0].Parts[1].Kind := pkToolUse;
  Snap.Messages[0].Parts[1].ToolUse := MakeToolCall('t-b', 'bash', '{}', tsPending);
  { 2: run_agent done（配对 ok） }
  System.SetLength(Snap.Messages[1].Parts, 2);
  Snap.Messages[1].Parts[0].Kind := pkToolUse;
  Snap.Messages[1].Parts[0].ToolUse := MakeToolCall('sub-b', TOOL_RUN_AGENT,
    '{"prompt":"lint the module"}', tsPending);
  Snap.Messages[1].Parts[1].Kind := pkToolResult;
  Snap.Messages[1].Parts[1].ToolResult := MakeToolResultOkText('sub-b', 'ok');
  { 3: run_agent failed（配对 !ok） }
  System.SetLength(Snap.Messages[2].Parts, 2);
  Snap.Messages[2].Parts[0].Kind := pkToolUse;
  Snap.Messages[2].Parts[0].ToolUse := MakeToolCall('sub-c', TOOL_RUN_AGENT,
    '{"prompt":"deploy"}', tsPending);
  Snap.Messages[2].Parts[1].Kind := pkToolResult;
  Snap.Messages[2].Parts[1].ToolResult := MakeToolResultError('sub-c', esExecuting, 'boom');

  Subs := code888.tui.session.derive.TuiSubagentsFromSnapshot(Snap);
  CheckEqual(3, System.Length(Subs), 'three run_agent entries');
  CheckEqual('subagent-1', Subs[0].Id, 'id 1');
  CheckEqual(Ord(ssRunning), Ord(Subs[0].Status), 'unpaired = running');
  CheckEqual('audit deps', Subs[0].Name, 'name from prompt');
  CheckEqual(Ord(ssDone), Ord(Subs[1].Status), 'ok result = done');
  CheckEqual('lint the module', Subs[1].Name, 'second name');
  CheckEqual(Ord(ssFailed), Ord(Subs[2].Status), 'error result = failed');
  { 名称截断到首行 }
  System.SetLength(Snap.Messages, 1);
  System.SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkToolUse;
  Snap.Messages[0].Parts[0].ToolUse := MakeToolCall('sub-d', TOOL_RUN_AGENT,
    '{"prompt":"line one' + #10 + 'line two"}', tsPending);
  Subs := code888.tui.session.derive.TuiSubagentsFromSnapshot(Snap);
  CheckEqual(1, System.Length(Subs), 'one running subagent');
  CheckEqual('line one', Subs[0].Name, 'name truncated to first line');
  { 空镜像 → 空 }
  Snap := MakeSnap('sub-empty');
  Subs := code888.tui.session.derive.TuiSubagentsFromSnapshot(Snap);
  CheckEqual(0, System.Length(Subs), 'empty snapshot -> empty');
end;

{ P2-7 后台归并：`job:` 回注配 `background:true` 调用（前景项同名 Id
  永不误配；未配对/空回注/坏串 background 键即原样；原数组不动；
  状态跟终态走 + 名称 ` (bg)` 溯源）。 }
procedure TestSubagentsMergeJobs;
var
  Snap: TSessionSnapshot;
  Subs, Merged: TSubagentInfoArray;
begin
  Snap := MakeSnap('sub-bg');
  System.SetLength(Snap.Messages, 2);
  { 1: background:true + job:J1 ok → done + (bg) }
  System.SetLength(Snap.Messages[0].Parts, 2);
  Snap.Messages[0].Parts[0].Kind := pkToolUse;
  Snap.Messages[0].Parts[0].ToolUse := MakeToolCall('J1', TOOL_RUN_AGENT,
    '{"prompt":"nightly build","background":true}', tsPending);
  Snap.Messages[0].Parts[1].Kind := pkToolUse;
  Snap.Messages[0].Parts[1].ToolUse := MakeToolCall('F1', TOOL_RUN_AGENT,
    '{"prompt":"foreground lint"}', tsPending);
  { 2: job:J1 ok + job:F1 ok（前景项同名回注亦在表，判据只看 background 键） }
  System.SetLength(Snap.Messages[1].Parts, 2);
  Snap.Messages[1].Parts[0].Kind := pkToolResult;
  Snap.Messages[1].Parts[0].ToolResult := MakeToolResultOkText('job:J1', 'built');
  Snap.Messages[1].Parts[1].Kind := pkToolResult;
  Snap.Messages[1].Parts[1].ToolResult := MakeToolResultOkText('job:F1', 'linted');
  Subs := code888.tui.session.derive.TuiSubagentsFromSnapshot(Snap);
  CheckEqual(2, System.Length(Subs), 'two run_agent rows');
  CheckEqual(Ord(ssRunning), Ord(Subs[0].Status), 'bg unpaired base running');
  Merged := code888.tui.session.derive.TuiSubagentsMergeJobs(Subs, Snap);
  CheckEqual(2, System.Length(Merged), 'merge keeps row count');
  CheckEqual(Ord(ssDone), Ord(Merged[0].Status), 'bg paired done');
  CheckTrue(System.Pos(' (bg)', Merged[0].Name) > 0, 'bg name tagged');
  CheckEqual(Ord(ssRunning), Ord(Merged[1].Status), 'foreground untouched');
  CheckTrue(System.Pos(' (bg)', Merged[1].Name) = 0, 'foreground untagged');
  CheckEqual(Ord(ssRunning), Ord(Subs[0].Status), 'input array unmutated');
  { 失败回注 → failed }
  Snap.Messages[1].Parts[0].ToolResult :=
    MakeToolResultError('job:J1', esExecuting, 'boom');
  Merged := code888.tui.session.derive.TuiSubagentsMergeJobs(Subs, Snap);
  CheckEqual(Ord(ssFailed), Ord(Merged[0].Status), 'bg error = failed');
  { 无 job: 回注 → 原样 }
  System.SetLength(Snap.Messages[1].Parts, 1);
  Snap.Messages[1].Parts[0].Kind := pkToolResult;
  Snap.Messages[1].Parts[0].ToolResult := MakeToolResultOkText('F1', 'linted');
  Merged := code888.tui.session.derive.TuiSubagentsMergeJobs(Subs, Snap);
  CheckEqual(Ord(ssRunning), Ord(Merged[0].Status), 'no job: stays running');
  { 坏串 background 键 → 前景项误配拒 }
  System.SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkToolUse;
  Snap.Messages[0].Parts[0].ToolUse := MakeToolCall('J1', TOOL_RUN_AGENT,
    'not-json', tsPending);
  System.SetLength(Snap.Messages[1].Parts, 1);
  Snap.Messages[1].Parts[0].Kind := pkToolResult;
  Snap.Messages[1].Parts[0].ToolResult := MakeToolResultOkText('job:J1', 'built');
  Subs := code888.tui.session.derive.TuiSubagentsFromSnapshot(Snap);
  Merged := code888.tui.session.derive.TuiSubagentsMergeJobs(Subs, Snap);
  CheckEqual(Ord(ssRunning), Ord(Merged[0].Status), 'bad input stays running');
  { 空表 → 空 }
  Snap := MakeSnap('sub-bg-empty');
  Subs := code888.tui.session.derive.TuiSubagentsFromSnapshot(Snap);
  Merged := code888.tui.session.derive.TuiSubagentsMergeJobs(Subs, Snap);
  CheckEqual(0, System.Length(Merged), 'empty stays empty');
end;

{ ── S32+: 键盘流录制矩阵 ────────────────────────────────────────────────── }

{ 注入字节序列 → 取第一个解析出的键事件；无事件返回 False }
function FeedBytes(const Term: TTerminal; const Bytes: array of Byte;
  out Ev: nextpas.core.tui.event.TEvent): Boolean;
begin
  Term.InjectInputBytesForTest(Bytes);
  Result := Term.PollQueuedEventForTest(True, Ev);
end;

{ 字节 → 键词法矩阵：单段 CSI/SS3/修饰/UTF-8/Ctrl 字节/分块写入。
  真实 xterm 一次写完完整序列——S30 记录的「［B 需拆段注入」于此实证。 }
procedure TestKeyStreamMatrix;
var
  Term: TTerminal;
  Ev: nextpas.core.tui.event.TEvent;
  OK: Boolean;
begin
  Term := TTerminal.Create;
  try
    { 单段 CSI 完整序列 }
    OK := FeedBytes(Term, [27, Ord('['), Ord('B')], Ev);
    Check(OK, 'ESC[B parsed');
    Check(Ev.Kind = evKey, 'arrow is key');
    CheckEqual(Ord(kcDown), Ord(Ev.Key.Code), 'ESC[B = Down (single write)');

    OK := FeedBytes(Term, [27, Ord('['), Ord('A')], Ev);
    Check(OK and (Ev.Key.Code = kcUp), 'ESC[A = Up');
    OK := FeedBytes(Term, [27, Ord('['), Ord('C')], Ev);
    Check(OK and (Ev.Key.Code = kcRight), 'ESC[C = Right');
    OK := FeedBytes(Term, [27, Ord('['), Ord('D')], Ev);
    Check(OK and (Ev.Key.Code = kcLeft), 'ESC[D = Left');
    OK := FeedBytes(Term, [27, Ord('['), Ord('H')], Ev);
    Check(OK and (Ev.Key.Code = kcHome), 'ESC[H = Home');
    OK := FeedBytes(Term, [27, Ord('['), Ord('F')], Ev);
    Check(OK and (Ev.Key.Code = kcEnd), 'ESC[F = End');
    OK := FeedBytes(Term, [27, Ord('['), Ord('3'), Ord('~')], Ev);
    Check(OK and (Ev.Key.Code = kcDelete), 'ESC[3~ = Delete');
    OK := FeedBytes(Term, [27, Ord('['), Ord('5'), Ord('~')], Ev);
    Check(OK and (Ev.Key.Code = kcPageUp), 'ESC[5~ = PageUp');
    OK := FeedBytes(Term, [27, Ord('['), Ord('6'), Ord('~')], Ev);
    Check(OK and (Ev.Key.Code = kcPageDown), 'ESC[6~ = PageDown');
    OK := FeedBytes(Term, [27, Ord('['), Ord('Z')], Ev);
    Check(OK and (Ev.Key.Code = kcBackTab), 'ESC[Z = BackTab');

    { 修饰词条：Ctrl+Down = ESC[1;5B }
    OK := FeedBytes(Term, [27, Ord('['), Ord('1'), Ord(';'), Ord('5'),
      Ord('B')], Ev);
    Check(OK, 'ESC[1;5B parsed');
    CheckEqual(Ord(kcDown), Ord(Ev.Key.Code), 'ESC[1;5B = Down');
    Check(kmCtrl in Ev.Key.Modifiers, 'ESC[1;5B = Ctrl+Down');

    { SS3 序列：F1-F4 + Home/End 为既有能力基线。
      CORE 缺陷（已归档 plans/KEYS.md）：SS3 箭头 A/B/C/D 缺失——
      应用模式（全屏 TUI）下方向键发 SS3，当前解析 prInvalid 全盘失效；
      修复走 nextpas.core worktree 反哺，矩阵在 core 落地后恢复四行断言。 }
    OK := FeedBytes(Term, [27, Ord('O'), Ord('P')], Ev);
    Check(OK and (Ev.Key.Code = kcF) and (Ev.Key.F = 1), 'ESC OP = F1 (SS3)');
    OK := FeedBytes(Term, [27, Ord('O'), Ord('H')], Ev);
    Check(OK and (Ev.Key.Code = kcHome), 'ESC OH = Home (SS3)');
    OK := FeedBytes(Term, [27, Ord('O'), Ord('F')], Ev);
    Check(OK and (Ev.Key.Code = kcEnd), 'ESC OF = End (SS3)');

    { 分块写入：ESC 先到（需等余段）→ 补 [B 才产出 Down }
    Term.InjectInputBytesForTest([27]);
    OK := Term.PollQueuedEventForTest(False, Ev);
    Check(not OK, 'bare ESC needs more (chunked write)');
    OK := FeedBytes(Term, [Ord('['), Ord('B')], Ev);
    Check(OK, 'ESC then [B parsed');
    CheckEqual(Ord(kcDown), Ord(Ev.Key.Code), 'chunked ESC[B = Down');

    { ESC ESC → 裸 Esc }
    OK := FeedBytes(Term, [27, 27], Ev);
    Check(OK and (Ev.Key.Code = kcEsc), 'ESC ESC = bare Esc');

    { Ctrl 字节：0x1A = Ctrl+Z；0x03 = Ctrl+C }
    OK := FeedBytes(Term, [26], Ev);
    Check(OK, '0x1A parsed');
    CheckEqual(Ord('z'), Integer(Ev.Key.Ch), '0x1A ch = z');
    Check(kmCtrl in Ev.Key.Modifiers, '0x1A = Ctrl+Z');
    OK := FeedBytes(Term, [3], Ev);
    Check(OK and (Integer(Ev.Key.Ch) = Ord('c')) and
      (kmCtrl in Ev.Key.Modifiers), '0x03 = Ctrl+C charset');
    CheckEqual(Ord(taCancel), Ord(TuiMapKey(Ev.Key, 24).Action),
      '0x03 maps to cancel (TuiMapKey)');
    FillChar(Ev, SizeOf(Ev), 0);
    Ev.Key.Code := kcBackspace;
    CheckEqual(Ord(taBackspace), Ord(TuiMapKey(Ev.Key, 24).Action),
      'plain backspace maps to taBackspace');
    Ev.Key.Modifiers := [kmCtrl];
    CheckTrue(not TuiMapKey(Ev.Key, 24).Handled,
      'ctrl+backspace yields to editor word delete');
    FillChar(Ev, SizeOf(Ev), 0);
    Ev.Key.Code := kcDelete;
    CheckTrue(not TuiMapKey(Ev.Key, 24).Handled,
      'delete key yields to editor delete forward');
    { S39：Alt+↑/↓ → TuiMapKey 让位——根导航在 ApplyEvent（loop 快速
      路径此前把 kcUp/kcDown 恒映射 taScrollBy，Alt 导航不可达） }
    FillChar(Ev, SizeOf(Ev), 0);
    Ev.Key.Code := kcUp;
    Ev.Key.Modifiers := [kmAlt];
    CheckTrue(not TuiMapKey(Ev.Key, 24).Handled,
      'alt+up yields to ApplyEvent root nav');
    Ev.Key.Code := kcDown;
    CheckTrue(not TuiMapKey(Ev.Key, 24).Handled,
      'alt+down yields to ApplyEvent root nav');
    { 普通 ↑↓ 也让位 ApplyEvent（S40：多行 composer 编辑器光标优先；
      空 composer 滚动/单行回落滚动仍在 ApplyEvent 语境分支，S38 语义保留） }
    Ev.Key.Modifiers := [];
    CheckTrue(not TuiMapKey(Ev.Key, 24).Handled,
      'plain down yields to ApplyEvent (editor/scroll context)');
    Ev.Key.Code := kcUp;
    CheckTrue(not TuiMapKey(Ev.Key, 24).Handled,
      'plain up yields to ApplyEvent (editor/scroll context)');

    { UTF-8 多字节：'好' = E5 A5 BD }
    OK := FeedBytes(Term, [$E5, $A5, $BD], Ev);
    Check(OK, 'CJK parsed');
    CheckEqual(Ord(kcChar), Ord(Ev.Key.Code), 'CJK is char');
    CheckEqual($597D, Integer(Ev.Key.Ch), 'CJK codepoint ok');

    { 退格/回车/Tab 单字节语义 }
    OK := FeedBytes(Term, [8], Ev);
    Check(OK and (Ev.Key.Code = kcBackspace), '0x08 = Backspace');
    OK := FeedBytes(Term, [13], Ev);
    Check(OK and (Ev.Key.Code = kcEnter), '0x0D = Enter');
    OK := FeedBytes(Term, [9], Ev);
    Check(OK and (Ev.Key.Code = kcTab), '0x09 = Tab');
  finally
    Term.Free;
  end;
end;

{ 字节 → 会话状态机端到端：打字 + 单段 CSI 导航 + 删除定位 + Ctrl+Z 让位 undo }
procedure TestKeyStreamSession;
var
  Sess: TuiSession;
  Term: TTerminal;
  Fx: array[0..3] of TTuiEffect;
  Ev: nextpas.core.tui.event.TEvent;

  procedure Feed(const Bytes: array of Byte);
  begin
    if FeedBytes(Term, Bytes, Ev) then
      Sess.ApplyEvent(Ev.Key, Fx);
  end;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('key'));
  Term := TTerminal.Create;
  try
    { 打字（单字节 + UTF-8 混合） }
    Feed([Ord('h')]);
    Feed([Ord('i')]);
    Feed([$E5, $A5, $BD]);               { 好 }
    CheckEqual('hi' + TuiUcsToUtf8($597D), Sess.EditorContent,
      'typed ascii + cjk via bytes');
    { 单段 CSI 左移 ×2 → 光标移到 'i' 前 }
    Feed([27, Ord('['), Ord('D')]);
    Feed([27, Ord('['), Ord('D')]);
    { Delete 删除光标后字符——光标在 'h' 后（grapheme 左移×2）：
      删掉 'i'（删除定位法证明光标位置） }
    Feed([27, Ord('['), Ord('3'), Ord('~')]);
    CheckEqual('h' + TuiUcsToUtf8($597D), Sess.EditorContent,
      'delete removes char before cursor');
    { 输入 'a' → 插在光标处（'h' 后） }
    Feed([Ord('a')]);
    CheckEqual('ha' + TuiUcsToUtf8($597D), Sess.EditorContent,
      'insert at cursor');

    { Ctrl+Z（0x1A）→ TuiMapKey 让位 core HandleKey → undo 生效而非插入字符 }
    Feed([Ord('q')]);
    CheckEqual('haq' + TuiUcsToUtf8($597D), Sess.EditorContent, 'typed q');
    Feed([26]);
    CheckEqual('ha' + TuiUcsToUtf8($597D), Sess.EditorContent,
      'Ctrl+Z undoes q (delegated to core editor)');

    { Enter 提交：composer 清空 + 触发 run }
    Feed([13]);
    CheckEqual('', Sess.EditorContent, 'enter clears composer');
    CheckTrue(Fx[0].Kind = efRunRequest, 'enter fires run request');
  finally
    Term.Free;
    Sess.Free;
  end;
end;


{ S34: 内置提示词补全流——输入意图词 → 面板 → Tab 采纳 → Enter 发送 }
procedure TestPromptCompletionFlow;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
  LEntries: TCompletionEntryArray;
  LI: Integer;
  LFound: Boolean;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('prompt'));
  try
    { 键入「重构」（CJK 意图词）——1 字「重」也应触发 }
    Sess.ApplyEvent(KeyCharEvent($91CD, []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent($6784, []).Key, Fx);
    CheckTrue(Sess.CompletionOpen, 'prompt candidates open');
    { 候选含 refactor 提示（csPrompt 源） }
    LEntries := Sess.CompletionCandidates;
    LFound := False;
    for LI := 0 to System.Length(LEntries) - 1 do
      if (LEntries[LI].Source = csPrompt) and
        (System.Pos('重构', LEntries[LI].Text) > 0) then
        LFound := True;
    CheckTrue(LFound, 'refactor prompt in candidates');

    { Tab 采纳 → composer 替换为提示全文（单 undo） }
    Sess.ApplyEvent(KeyCodeEvent(kcTab, []).Key, Fx);
    CheckFalse(Sess.CompletionOpen, 'panel closed after accept');
    CheckTrue(System.Pos('重构这段代码', Sess.EditorContent) > 0,
      'prompt text filled into composer');

    { Enter 发送整行 }
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckEqual('', Sess.EditorContent, 'composer cleared');
    CheckTrue(Fx[0].Kind = efRunRequest, 'run fired');
    CheckTrue(System.Pos('重构这段代码', Fx[0].Payload) > 0,
      'payload is the full prompt');
  finally
    Sess.Free;
  end;
end;

{ S16b 状态行动画：spinner 帧推进 / shimmer band / 呼吸光标 / 关闭降级 / 新内容指示 }
procedure TestStatusAnimation;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  SInfo: TTuiStatusInfo;
  Fx: array[0..3] of TTuiEffect;
  R: string;
  L: TAnsiLineArray;
  Lay: TTuiLayout;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  SInfo := Default(TTuiStatusInfo);
  SInfo.State := 'running';
  SInfo.SessionId := 's1';
  Sess.UpdateStatus(SInfo);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Lay := TuiLayout(100, 30, False, 1, False);
  { 帧 0：spinner '⠋' }
  Sess.NowSeconds := 0;
  Sess.Render(B);
  R := RowAsString(B, Lay.Status.Y);
  CheckTrue(Pos('⠋', R) > 0, 'spinner frame 0');
  CheckTrue(Pos('▍', R) > 0, 'breathing cursor shown');
  { 帧推进：1/kMotionFps 秒 → 帧 1 '⠙' }
  Sess.NowSeconds := 1.0 / kMotionFps;
  Sess.Render(B);
  CheckTrue(Pos('⠙', RowAsString(B, Lay.Status.Y)) > 0, 'spinner frame 1');
  { shimmer band：状态文本前段被 Focus 样式覆盖（fg=Bg/bg=Primary） }
  CheckTrue(
    ColorEquals(B.CellAt(2, Lay.Status.Y)^.Bg, Th.Primary) or
    ColorEquals(B.CellAt(3, Lay.Status.Y)^.Bg, Th.Primary) or
    ColorEquals(B.CellAt(4, Lay.Status.Y)^.Bg, Th.Primary) or
    ColorEquals(B.CellAt(5, Lay.Status.Y)^.Bg, Th.Primary) or
    ColorEquals(B.CellAt(6, Lay.Status.Y)^.Bg, Th.Primary),
    'shimmer band highlight present');
  { 关闭动画 → 无 spinner/无呼吸 }
  Sess.AnimationsEnabled := False;
  Sess.Render(B);
  R := RowAsString(B, Lay.Status.Y);
  CheckTrue(Pos('⠋', R) = 0, 'spinner off when disabled');
  CheckTrue(Pos('▍', R) = 0, 'cursor off when disabled');
  { 新内容指示（P2-169）：锚行在 workbench Hint（100x30 → row 20），
    文案与静态回底提示同源 `▼1 new（Ctrl+L 回底）`；闪 2 次后静态。 }
  Sess.AnimationsEnabled := True;
  Sess.ApplyMsg(TuiMsgSimple(taScrollTop), Fx);
  Sess.NowSeconds := 0;
  Sess.Render(B);
  L := Default(TAnsiLineArray);
  System.SetLength(L, 1);
  L[0].Chars := 'new line!';
  Sess.Model.AppendLines('u1', L);
  SInfo.State := 'idle';
  Sess.UpdateStatus(SInfo);
  Sess.Render(B);
  CheckTrue((Pos('▼1 new', RowAsString(B, Lay.Hint.Y)) > 0) and
    (Pos('Ctrl+L', RowAsString(B, Lay.Hint.Y)) > 0),
    'unseen anchor row 20 + unified copy');
  CheckTrue(Sess.NeedsAnimationFrame, 'frame demand during fade/blink');

  Sess.NowSeconds := 0.2;
  Sess.Render(B);
  CheckTrue(Pos('▼', RowAsString(B, Lay.Hint.Y)) = 0, 'blink phase 1 hidden');
  Sess.NowSeconds := 0.4;
  Sess.Render(B);
  CheckTrue(Pos('▼1 new', RowAsString(B, Lay.Hint.Y)) > 0, 'blink phase 2 visible');
  CheckTrue(Sess.NeedsAnimationFrame, 'frame demand after fade, blink on');
  Sess.NowSeconds := 0.6;
  Sess.Render(B);
  CheckTrue(Pos('▼', RowAsString(B, Lay.Hint.Y)) = 0, 'blink phase 3 hidden');
  Sess.NowSeconds := 0.8;
  Sess.Render(B);
  CheckTrue(Pos('▼1 new', RowAsString(B, Lay.Hint.Y)) > 0, 'static after 800ms');
  CheckFalse(Sess.NeedsAnimationFrame, 'no frame demand after windows');

  { 关闭动效 → 常显不闪（同门） }
  Sess.AnimationsEnabled := False;
  Sess.NowSeconds := 1.0;
  Sess.Render(B);
  CheckTrue(Pos('▼1 new', RowAsString(B, Lay.Hint.Y)) > 0, 'static when anim off');
  Sess.AnimationsEnabled := True;

  { 回底 → 指示消失，增量消费 }
  Sess.ApplyMsg(TuiMsgSimple(taScrollBottom), Fx);
  Sess.Render(B);
  CheckTrue(Pos('▼', RowAsString(B, Lay.Hint.Y)) = 0, 'indicator gone when follow');
  CheckFalse(Sess.NeedsAnimationFrame, 'no frame demand when following');
  B.Free;
  Sess.Free;
end;

{ 会话初始渲染：滚动区 + 提示行 + 状态条 + 输入行全屏合成（30 行 → normal） }
procedure TestSessionRender;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Lay: TTuiLayout;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Lay := TuiLayout(100, 30, False, 1, False);
  CheckTrue(Pos('╭', RowAsString(B, 0)) = 1, 'request window top (S46)');
  CheckTrue(Pos('hello tui', RowAsString(B, 1)) > 0, 'scrollback first row');
  CheckTrue(Pos('Enter', RowAsString(B, Lay.Status.Y)) > 0,
    'workbench status row');
  CheckTrue(Pos('Idle', RowAsString(B, Lay.Status.Y)) > 0,
    'status text in workbench (k76 runtime word)');
  CheckTrue(Pos('❯', RowAsString(B, Lay.Composer.Y)) > 0, 'composer row');
  CheckTrue(Pos('╭', RowAsString(B, Lay.Workbench.Y)) > 0,
    'workbench top border');
  CheckTrue(Pos('╰', RowAsString(B, Lay.Workbench.Bottom - 1)) > 0,
    'workbench bottom border');
  { 配色层级（WORKBENCH §3.1）：输入区/状态行 Surface 底（vs 消息区 bg0） }
  { 断言避开全角字 Skip 尾格（core 标记位，bg 无意义），取 ASCII 区 }
  { 状态行底色按文本 span 铺（StatusSpan 区间；span 外为容器底）。
    文本止于 x=67，span 内 68-97 为 Surface 底；取 span 内文本后列。 }
  CheckTrue(ColorEquals(B.CellAt(60, Lay.Composer.Y)^.Bg, Th.Surface),
    'input row surface bg');
  CheckTrue(ColorEquals(B.CellAt(80, Lay.Status.Y)^.Bg, Th.Surface),
    'status row surface bg');
  CheckTrue(not ColorEquals(B.CellAt(10, 0)^.Bg, Th.Surface),
    'scrollback stays on bg');
  Sess.Free;
  B.Free;
end;

{ slash 弹出层（§5.2）：覆盖 scrollback 底部，独立于 Hint；composer 输入保留 }
procedure TestSlashOverlay;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  { 未开 slash：无菜单，正常三区（R-B28：composer 态工作台 5 行） }
  Sess.Render(B);
  { 容器模式：快捷键提示并入状态行（RenderHint 容器模式折叠） }
  CheckTrue(Pos('Enter', RowAsString(B,
    TuiLayout(100, 30, False, 1, False).Status.Y)) > 0,
    'hint merged in status row');
  { 输入 '/' → 分组列表弹出层盖 scrollback 底部（提示 24/组头 23/命令 22 起） }
  Sess.ApplyMsg(TuiMsgTypeChar('/'), Fx);
  Sess.Render(B);
  CheckTrue(Pos('resume', RowAsString(B, 27)) > 0, 'overlay lists commands');
  CheckTrue(Pos('/', RowAsString(B, 26)) = 0, 'group header row (no slash)');
  CheckTrue(Pos('Esc', RowAsString(B, 28)) > 0, 'overlay hint row');
  CheckTrue(Pos('❯', RowAsString(B, 22)) > 0, 'composer input preserved');
  { fuzzy 过滤：hp → 只剩 /help（'h' 单字如今也命中 /theme，故用两字锁定） }
  Sess.ApplyMsg(TuiMsgTypeChar('h'), Fx);
  Sess.ApplyMsg(TuiMsgTypeChar('p'), Fx);
  Sess.Render(B);
  CheckTrue(Pos('help', RowAsString(B, 27)) > 0, 'filter hp matches help');
  CheckTrue(Pos('theme', RowAsString(B, 27)) = 0, 'filter hp excludes theme');
  CheckTrue(Pos('quit', RowAsString(B, 27)) = 0, 'filter hp excludes quit');
  CheckTrue(Pos('/ hp', RowAsString(B, 25)) > 0, 'filter row shows input');
  { Esc 关闭 → 恢复 }
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  Sess.Render(B);
  CheckTrue(Pos('Enter', RowAsString(B, 23)) > 0, 'hint restored after esc');
  Sess.Free;
  B.Free;
end;

{ narrow+short：无 hint、无提示行，slash 弹出层仍可用 }
procedure TestNarrowShort;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 10), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('╭', RowAsString(B, 0)) = 1, 'request window top (S46)');
  CheckTrue(Pos('hello tui', RowAsString(B, 1)) > 0, 'narrow scrollback');
  CheckTrue(Pos('Enter', RowAsString(B, 8)) = 0, 'no hint row on narrow');
  CheckTrue(Pos('❯', RowAsString(B, 9)) > 0, 'composer merged row 9');
  { slash 弹出：short 档（scrollback 高 9 ≥ 3）提示行 + 组列表截断显示 }
  Sess.ApplyMsg(TuiMsgTypeChar('/'), Fx);
  Sess.Render(B);
  CheckTrue(Pos('Esc', RowAsString(B, 8)) > 0, 'slash hint on narrow');
  CheckTrue(Pos('resume', RowAsString(B, 7)) > 0, 'slash overlay works on narrow');
  Sess.Free;
  B.Free;
end;

{ 右栏面板（S11）：wide+tall 渲染 Budget/Context/Tools；窄屏自动隐藏；/panels 布局切换 }
procedure TestSidePanels;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  SExt: TTuiSideExt;
  SInfo: TTuiStatusInfo;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  { 注入右栏数据 }
  SExt := Default(TTuiSideExt);
  SExt.Model := 'deepseek-v4-flash';
  SetLength(SExt.RecentTools, 2);
  SExt.RecentTools[0] := 'bash';
  SExt.RecentTools[1] := 'read';
  Sess.UpdateSide(SExt);
  SInfo := Default(TTuiStatusInfo);
  SInfo.BudgetPct := 62;
  Sess.UpdateStatus(SInfo);
  { wide+tall（200×60）：side 44 列 }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 60), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('Budget', RowAsString(B, 1)) > 0, 'budget panel title');
  CheckTrue(Pos('Context', RowAsString(B, 3)) > 0, 'context panel title');
  CheckTrue(Pos('deepseek-v4-flash', RowAsString(B, 4)) > 0, 'model shown');
  CheckTrue(Pos('Tools', RowAsString(B, 6)) > 0, 'tools panel title');
  CheckTrue(Pos('bash', RowAsString(B, 7)) > 0, 'recent tool listed');
  CheckTrue(Pos('hello tui', RowAsString(B, 2)) > 0, 'scrollback intact');
  B.Free;
  { 窄屏（120×30，side 放不下）：无面板、主列满宽 }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('╭', RowAsString(B, 0)) = 1, 'request window top (S46)');
  CheckTrue(Pos('hello tui', RowAsString(B, 1)) > 0, 'narrow: full main column');
  B.Free;
  { /panels 关闭 → wide 屏仍无面板 }
  Sess.ApplyMsg(TuiMsgSimple(taTogglePanels), Fx);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 60), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('Budget', RowAsString(B, 1)) = 0, 'panels off hides side');
  B.Free;
  Sess.Free;
end;

{ 折叠渲染（S12）：大 tool result 渲染为截断 + 摘要；ToggleFoldAtRow0 展开 }
procedure TestFoldRender;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Snap := Default(TSessionSnapshot);
  SetLength(Snap.Messages, 1);
  Snap.Messages[0].Id := 't1';
  Snap.Messages[0].Role := mrTool;
  SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkToolResult;
  Snap.Messages[0].Parts[0].ToolResult.Id := 't1';
  Snap.Messages[0].Parts[0].ToolResult.Ok := True;
  Snap.Messages[0].Parts[0].ToolResult.Text := 'r1'#10'r2'#10'r3'#10'r4'#10'r5'#10 +
    'r6'#10'r7'#10'r8'#10'r9'#10'r10';
  Sess.SetSnapshot(Snap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 20), TCell(CELL_EMPTY));
  Sess.Render(B);
  { D5：无配对 → 通用摘要首行（B1），原文顺延；折叠预算含摘要 }
  CheckTrue(Pos('Tool result', RowAsString(B, 1)) > 0, 'summary head shown');
  CheckTrue(Pos('r1', RowAsString(B, 2)) > 0, 'head rows shown');
  CheckTrue(Pos('more', RowAsString(B, 9)) > 0, 'fold summary row 9');
  CheckTrue(Pos('r10', RowAsString(B, 10)) = 0, 'tail rows hidden');
  { 展开视口首行块 }
  Sess.ApplyMsg(TuiMsgSimple(taScrollTop), Fx);
  Sess.Render(B);
  CheckTrue(Sess.ToggleFoldAtRow0, 'toggle first block');
  Sess.Render(B);
  CheckTrue(Pos('r10', RowAsString(B, 11)) > 0, 'expanded tail rows visible');
  Sess.Free;
  B.Free;
end;

{ S45h 折叠编排判据：ToggleFoldAtRow0 必须作用在**视口首行所在的块**上。
  既有 TestFoldRender 只在「首行 = 块 0」处展开，与「把块下标换成常量 0」
  的判据恒真——门测咬不住（本轮负例实测：换常量后 test_session 仍 135/0）。
  本条把视口滚到**第二个根的 tool result 块**再切，断言该块的展开/收起状态
  翻转；判据换成常量 0 时切的是第一个根的块，第二个根的块纹丝不动 ⇒ 红。
  （可折叠性只对 tool result 块成立——viewport 的 FoldLimitFor 对普通文本块
  返回 0，故第二个根必须是 tool result，正文块用 40 行文本把视口顶出滚动。） }
procedure TestToggleFoldRow0Block;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  A: array of TMessage;
  C: TToolCall;
  R: TToolResult;
  Fx: array[0..3] of TTuiEffect;
  LI, LJ, LS, LFound: Integer;
  LAlpha, LBravo, LZulu: string;
  LBefore: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  LAlpha := '';
  for LI := 1 to 4 do
    LAlpha := LAlpha + 'ALPHA-' + IntToStr(LI) + #10;
  LBravo := '';
  for LI := 1 to 12 do
    LBravo := LBravo + 'BRAVO-' + IntToStr(LI) + #10;
  LZulu := '';
  for LI := 1 to 60 do
    LZulu := LZulu + 'ZULU-' + IntToStr(LI) + #10;
  SetLength(A, 6);
  A[0].Id := 'u1'; A[0].Role := mrUser;
  SetLength(A[0].Parts, 1); A[0].Parts[0] := MakeTextPart('第一根');
  A[1].Id := 'a1'; A[1].Role := mrAssistant; A[1].Phase := mpFinalAnswer;
  SetLength(A[1].Parts, 1); A[1].Parts[0] := MakeTextPart(LAlpha);
  A[2].Id := 'u2'; A[2].Role := mrUser;
  SetLength(A[2].Parts, 1); A[2].Parts[0] := MakeTextPart('第二根');
  A[3].Id := 'a2'; A[3].Role := mrAssistant;
  C := Default(TToolCall); C.Id := 'call-2'; C.Name := 'bash';
  SetLength(A[3].Parts, 1); A[3].Parts[0] := MakeToolUsePart(C);
  A[4].Id := 't2'; A[4].Role := mrTool;
  R := Default(TToolResult); R.Id := 'call-2'; R.Ok := True;
  R.BodyKind := trbText; R.Text := LBravo;
  SetLength(A[4].Parts, 1); A[4].Parts[0] := MakeToolResultPart(R);
  A[5].Id := 'a3'; A[5].Role := mrAssistant; A[5].Phase := mpFinalAnswer;
  SetLength(A[5].Parts, 1); A[5].Parts[0] := MakeTextPart(LZulu);
  Snap := Default(TSessionSnapshot);
  Snap.Messages := A;
  Sess.SetSnapshot(Snap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 24), TCell(CELL_EMPTY));
  { 滚到首行落在第二个根的 tool result 正文块内（有界扫描，不把行号硬编进
    门测）：条件 = 首行属第二个根 + 屏顶两行已出现 BRAVO- 正文。
    滚动动作走 16ms 分帧流，必须 AdvanceScrollStream 落地后才算生效。 }
  LFound := -1;
  for LJ := 0 to 60 do
  begin
    Sess.ApplyMsg(TuiMsgScrollToRow(LJ), Fx);
    LS := 0;
    while (LS < 8) and Sess.ScrollStreamActive do
    begin
      Sess.AdvanceScrollStream(0.6);
      Inc(LS);
    end;
    Sess.Render(B);
    if (Sess.RootIdAtRow0 = 'u2') and
       (Pos('BRAVO-', RowAsString(B, 0) + RowAsString(B, 1)) > 0) then
    begin
      LFound := LJ;
      Break;
    end;
  end;
  CheckTrue(LFound >= 0, 'row0 parked on the second root tool block');
  LBefore := Pos('BRAVO-12', AllAsString(B)) > 0;
  CheckTrue(Sess.ToggleFoldAtRow0, 'toggle row0 block');
  Sess.Render(B);
  CheckTrue((Pos('BRAVO-12', AllAsString(B)) > 0) <> LBefore,
    'row0 block fold state flipped');
  { 第一个根没被误折：滚回顶部，其 40 行正文仍在 }
  Sess.ApplyMsg(TuiMsgScrollToRow(-1), Fx);
  LS := 0;
  while (LS < 8) and Sess.ScrollStreamActive do
  begin
    Sess.AdvanceScrollStream(0.6);
    Inc(LS);
  end;
  Sess.Render(B);
  CheckTrue(Pos('ALPHA-1', AllAsString(B)) > 0, 'first root body untouched');
  Sess.Free;
  B.Free;
end;

{ follow 模式：视口跟随末尾 }
procedure TestFollowTail;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Snap := MakeSnap('row1'#10'row2'#10'row3'#10'row4');
  Sess.SetSnapshot(Snap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 6), TCell(CELL_EMPTY));
  Sess.Render(B);
  { S46：跟随按视图行锚定（R1 舍顶：窗放不下保内容 + 底）+ P0-1 收敛：
    2E 高估回扣后尾部贴底，无空白行（旧过头帧把底边框悬在第 3 行） }
  CheckTrue(Pos('row1', RowAsString(B, 0)) > 0, 'converged head visible');
  CheckTrue(Pos('row3', RowAsString(B, 2)) > 0, 'second tail row visible');
  CheckTrue(Pos('row4', RowAsString(B, 3)) > 0, 'tail row visible');
  CheckTrue(Pos('╰', RowAsString(B, 4)) = 1, 'window bottom closes tail');
  Sess.Free;
  B.Free;
end;

{ L5 作废语义锁（Render 宽变分支直调的 shipped 函数）：Invalidate 只清 Slack，
  滞留 ChromeRows 与世代 Gen 保持（下帧重收敛）；若改成连滞留/世代一起清，
  高变帧会丢跟随上下文，本测试即红。 }
procedure TestFollowInvalidateKeepsChromeAndGen;
var
  A: TSessionFollowAnchor;
begin
  SessionFollowInit(A);
  A.ChromeRows := 3;
  A.Slack := 2;
  A.Gen := 41;
  SessionFollowInvalidate(A);
  CheckEqual(0, A.Slack, 'invalidate clears slack');
  CheckEqual(3, A.ChromeRows, 'invalidate keeps chrome rows');
  CheckEqual(41, A.Gen, 'invalidate keeps generation');
end;

{ S46 P0-1 真收敛钉：高窗（10 行 > 视口 5）R1 舍顶 → 2E 高估 1 行；
  无收敛时底边框悬空 + 尾行被顶掉（B3=╰/B4 空）；收敛后贴底无空行 }
procedure TestFollowTallConverge;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  I: Integer;
  LText: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  LText := 'r1';
  for I := 2 to 10 do
    LText := LText + #10'r' + IntToStr(I);
  Snap := MakeSnap(LText);
  Sess.SetSnapshot(Snap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 6), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('r7', RowAsString(B, 0)) > 0, 'converged head r7');
  CheckTrue(Pos('r10', RowAsString(B, 3)) > 0, 'tail r10 visible');
  CheckTrue(Pos('╰', RowAsString(B, 4)) = 1, 'bottom flush no blanks');
  Sess.Free;
  B.Free;
end;


{ S19 多行输入（core IInputEditor）：Shift+Enter 换行、undo/redo、选区删除、
  动态工作台高（输入行数 → Workbench 增高 → scrollback 压缩） }
procedure TestWorkbenchMultiline;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.ApplyMsg(TuiMsgTypeChar('a'), Fx);
  Sess.ApplyMsg(TuiMsgTypeChar('b'), Fx);
  { Shift+Enter → 换行（editor 消费，不触发发送） }
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, [kmShift]).Key, Fx);
  Sess.ApplyMsg(TuiMsgTypeChar('c'), Fx);
  CheckEqual('ab' + LineEnding + 'c', Sess.EditorContent, 'multiline content');
  { Enter（无修饰）→ 发送完整多行文本 }
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckTrue(Fx[0].Kind = efRunRequest, 'multiline run request');
  CheckEqual('ab' + LineEnding + 'c', Fx[0].Payload, 'multiline payload');
  CheckEqual('', Sess.EditorContent, 'editor cleared after send');
  Sess.Free;
end;

{ S19 undo/redo + 选区删除（core IInputEditor 能力门测） }
procedure TestWorkbenchUndoSelect;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.ApplyMsg(TuiMsgTypeChar('x'), Fx);
  Sess.ApplyMsg(TuiMsgTypeChar('y'), Fx);
  CheckEqual('xy', Sess.EditorContent, 'typed xy');
  { Ctrl+Z → undo }
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), [kmCtrl]).Key, Fx);
  CheckEqual('x', Sess.EditorContent, 'undo y');
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), [kmCtrl]).Key, Fx);
  CheckEqual('', Sess.EditorContent, 'undo x');
  { Ctrl+Y → redo }
  Sess.ApplyEvent(KeyCharEvent(Ord('y'), [kmCtrl]).Key, Fx);
  CheckEqual('x', Sess.EditorContent, 'redo x');
  { Ctrl+A 全选 + 输入覆盖选区 }
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), [kmCtrl]).Key, Fx);
  Sess.ApplyMsg(TuiMsgTypeChar('z'), Fx);
  CheckEqual('z', Sess.EditorContent, 'select-all overwrite');
  Sess.Free;
end;

{ S19 多行输入动态高：输入行数增长 → Workbench 增高，输入区可见多行 }
procedure TestWorkbenchDynamicHeight;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  Lay: TTuiLayout;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Lay := TuiLayout(100, 30, False, 1, False);
  CheckTrue(Pos('❯', RowAsString(B, Lay.Composer.Y)) > 0,
    'single-line input row');
  { 两行输入 → 输入区变 2 行（状态/切换条/底边保持，顶边/输入上移） }
  Sess.ApplyMsg(TuiMsgTypeChar('a'), Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, [kmShift]).Key, Fx);
  Sess.ApplyMsg(TuiMsgTypeChar('b'), Fx);
  Sess.Render(B);
  Lay := TuiLayout(100, 30, False, 2, False);
  CheckTrue(Pos('a', RowAsString(B, Lay.Composer.Y)) > 0, 'line1');
  CheckTrue(Pos('b', RowAsString(B, Lay.Composer.Y + 1)) > 0, 'line2');
  CheckTrue(Pos('╭', RowAsString(B, Lay.Workbench.Y)) > 0,
    'top border moved up');
  CheckTrue(Pos('╰', RowAsString(B, Lay.Workbench.Bottom - 1)) > 0,
    'bottom border pinned');
  Sess.Free;
  B.Free;
end;
{ ApplyEvent：Enter → 出 effect + composer 清空 }
procedure TestApplyEventEnter;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.ApplyMsg(TuiMsgTypeChar('ls'), Fx);
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(1, N, 'enter effect');
  CheckTrue(Fx[0].Kind = efRunRequest, 'run request');
  CheckEqual('ls', Fx[0].Payload, 'payload');
  CheckEqual('', Sess.State.Composer.Input.Text, 'composer cleared');
  Sess.Free;
end;

{ ApplyEvent：PageUp → 滚动（fixed 模式） }
procedure TestApplyEventPageUp;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.ApplyEvent(KeyCodeEvent(kcPageUp, []).Key, Fx);
  CheckTrue(Sess.State.View.Mode = smFixed, 'pageup -> fixed');
  CheckTrue(Sess.State.View.Offset = 0, 'clamp at 0');
  Sess.Free;
end;

{ ApplyEvent：End → 回底（follow） }
procedure TestApplyEventEnd;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.ApplyMsg(TuiMsgScrollBy(5), Fx);
  CheckTrue(Sess.State.View.Mode = smFixed, 'now fixed');
  Sess.ApplyEvent(KeyCodeEvent(kcEnd, [kmCtrl]).Key, Fx);
  CheckTrue(Sess.State.View.Mode = smFollow, 'ctrl+end -> follow');
  Sess.Free;
end;

{ S38：普通模式 ↑↓ 逐行滚动（此前 kcUp/kcDown 无映射，静默丢弃） }
procedure TestApplyEventArrowScroll;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  { 刀 20：滚动进流分帧——动作间推进模拟真实时序（同刻连发 = 合并流，
    反向清零，对齐 grok-build mouse.rs）}
  Sess.ApplyMsg(TuiMsgScrollBy(5), Fx);
  Sess.AdvanceScrollStream(1.0);
  Sess.ApplyEvent(KeyCodeEvent(kcUp, []).Key, Fx);
  Sess.AdvanceScrollStream(1.0);
  CheckTrue(Sess.State.View.Offset = 4, 'up scrolls one line');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.AdvanceScrollStream(1.0);
  CheckTrue(Sess.State.View.Offset = 5, 'down scrolls one line');
  { 有内容时 ↑↓ 属于编辑器（多行光标），不滚动 }
  Sess.ApplyMsg(TuiMsgTypeChar('abc'), Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcUp, []).Key, Fx);
  Sess.AdvanceScrollStream(1.0);
  CheckTrue(Sess.State.View.Offset = 5, 'typed: up stays (editor owns)');
  Sess.Free;
end;

{ S40：多行 composer ↑↓ 编辑器光标优先（loop 快速路径让位 ApplyEvent
  后，真终端 ↑↓ 必须落到 editor 光标而非消息滚动）——Shift+Enter 建
  两行 → ↑ 回上一行 → 键入字符落第一行；↓ 回末行 → 落第二行 }
procedure TestMultilineComposerUpDown;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  try
    Sess.ApplyMsg(TuiMsgTypeChar('aa'), Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, [kmShift]).Key, Fx);  { 换行 }
    Sess.ApplyMsg(TuiMsgTypeChar('bb'), Fx);
    CheckEqual('aa'#10'bb', Sess.EditorContent, 'shift+enter builds two lines');
    { ↑ → 光标回上一行 → 键入 X 落在第一行 }
    Sess.ApplyEvent(KeyCodeEvent(kcUp, []).Key, Fx);
    Sess.ApplyMsg(TuiMsgTypeChar('X'), Fx);
    CheckEqual('aaX'#10'bb', Sess.EditorContent, 'up moves caret to line 1');
    { ↓ → 光标回末行 → 键入 Y 落在第二行 }
    Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
    Sess.ApplyMsg(TuiMsgTypeChar('Y'), Fx);
    CheckEqual('aaX'#10'bbY', Sess.EditorContent, 'down moves caret to line 2');
  finally
    Sess.Free;
  end;
end;

{ S38：slash 菜单态 ↑↓ 选择 + Enter 空 filter 执行选中命令
  （此前菜单态无 ↑↓ 入口、空 filter Enter 直接清空菜单） }
procedure TestSlashMenuArrowEnter;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  N, I, LNew: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  { 键入 '/' 进入菜单态 }
  Sess.ApplyEvent(KeyCharEvent(Ord('/'), []).Key, Fx);
  CheckTrue(Sess.State.Mode = tmSlashMenu, 'slash menu open');
  CheckTrue(Sess.State.Slash.Sel = 0, 'sel starts at 0');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckTrue(Sess.State.Slash.Sel = 1, 'down selects next');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckTrue(Sess.State.Slash.Sel = 2, 'down again');
  Sess.ApplyEvent(KeyCodeEvent(kcUp, []).Key, Fx);
  CheckTrue(Sess.State.Slash.Sel = 1, 'up selects prev');
  { 表序单源：按名定位 /new（新增命令会移动下标，不写死位置） }
  LNew := 0;
  for I := 0 to System.Length(TuiSlashCommands) - 1 do
    if TuiSlashCommands[I].Name = '/new' then
    begin
      LNew := I;
      Break;
    end;
  while Sess.State.Slash.Sel < LNew do
    Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  while Sess.State.Slash.Sel > LNew do
    Sess.ApplyEvent(KeyCodeEvent(kcUp, []).Key, Fx);
  CheckTrue(Sess.State.Slash.Sel = LNew, 'sel at /new');
  { Enter 空 filter（定位到 /new）→ efNewSession }
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckTrue(N = 1, 'enter executes selection');
  CheckTrue((N = 1) and (Fx[0].Kind = efNewSession),
    'selected /new executed (S38)');
  Sess.Free;
end;

{ ApplyEvent：Esc 退出 slash 模式 }
procedure TestApplyEventEscSlash;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.ApplyMsg(TuiMsgTypeChar('/'), Fx);
  CheckTrue(Sess.State.Composer.SlashMode, 'slash on');
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckFalse(Sess.State.Composer.SlashMode, 'slash off');
  { D36：slash 菜单为可消解模态——Esc 只关菜单，保留已输 '/' 可继续打字 }
  CheckEqual('/', Sess.State.Composer.Input.Text, 'composer kept');
  Sess.Free;
end;

{ 窄终端 wrap：行宽跟随布局（ASCII 断言；全角宽字形由 scrollback 套件覆盖） }
procedure TestNarrowWrap;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('abcdefghijklmnopqrstuvwxyz'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 12, 20), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('╭', RowAsString(B, 0)) = 1, 'request window top (S46)');
  CheckEqual('abcdefghijkl', System.Copy(RowAsString(B, 1), 1, 12),
    'wrap first row = first 12 cols');
  CheckEqual('mnopqrstuvwx', System.Copy(RowAsString(B, 2), 1, 12),
    'wrap second row');
  Sess.Free;
  B.Free;
end;

{ ---------- S22 响应树集成 ---------- }

{ 树快照：u1(user) a1(commentary) a2(tooluse bash) t1(tool ok) a3(final) }
function MakeSnapTree: TSessionSnapshot;
var
  A: array of TMessage;
  C: TToolCall;
  R: TToolResult;
begin
  SetLength(A, 5);
  A[0].Id := 'u1'; A[0].Role := mrUser;
  SetLength(A[0].Parts, 1);
  A[0].Parts[0] := MakeTextPart('请修复 bug');
  A[1].Id := 'a1'; A[1].Role := mrAssistant;
  SetLength(A[1].Parts, 1);
  A[1].Parts[0] := MakeThinkingPart('我来看');
  A[2].Id := 'a2'; A[2].Role := mrAssistant;
  C := Default(TToolCall); C.Id := 'call-1'; C.Name := 'bash';
  SetLength(A[2].Parts, 1);
  A[2].Parts[0] := MakeToolUsePart(C);
  A[3].Id := 't1'; A[3].Role := mrTool;
  R := Default(TToolResult); R.Id := 'call-1'; R.Ok := True;
  R.BodyKind := trbText; R.Text := 'ok';
  SetLength(A[3].Parts, 1);
  A[3].Parts[0] := MakeToolResultPart(R);
  A[4].Id := 'a3'; A[4].Role := mrAssistant;
  A[4].Phase := mpFinalAnswer;
  SetLength(A[4].Parts, 1);
  A[4].Parts[0] := MakeTextPart('已修复');
  Result := Default(TSessionSnapshot);
  Result.Messages := A;
end;

function MakeTreeSession: TuiSession;
begin
  Result := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Result.SetSnapshot(MakeSnapTree);
end;

{ S44 fixture：双根快照（u1 失败 bash：Nodes[2] rkTool Failed / u2 无工具；
  TestModalJumpFail 同构 → Nodes 0..5、u2 根下标 4、u1 子树 [0,4)） }
function MakeJumpFailSnap: TSessionSnapshot;
var
  A: array of TMessage;
  I: Integer;
  R: TToolResult;
  C: TToolCall;
begin
  SetLength(A, 6);
  A[0].Id := 'u1'; A[0].Role := mrUser;
  SetLength(A[0].Parts, 1); A[0].Parts[0] := MakeTextPart('跑一下');
  A[1].Id := 'a1'; A[1].Role := mrAssistant;
  C := Default(TToolCall); C.Id := 'c-fail'; C.Name := 'bash';
  SetLength(A[1].Parts, 1); A[1].Parts[0] := MakeToolUsePart(C);
  A[2].Id := 't1'; A[2].Role := mrTool;
  R := Default(TToolResult); R.Id := 'c-fail'; R.Ok := False;
  R.BodyKind := trbError; R.Error := 'boom';
  SetLength(A[2].Parts, 1); A[2].Parts[0] := MakeToolResultPart(R);
  A[3].Id := 'a2'; A[3].Role := mrAssistant; A[3].Phase := mpFinalAnswer;
  SetLength(A[3].Parts, 1); A[3].Parts[0] := MakeTextPart('失败了');
  A[4].Id := 'u2'; A[4].Role := mrUser;
  SetLength(A[4].Parts, 1); A[4].Parts[0] := MakeTextPart('再试');
  A[5].Id := 'a3'; A[5].Role := mrAssistant; A[5].Phase := mpFinalAnswer;
  SetLength(A[5].Parts, 1); A[5].Parts[0] := MakeTextPart('好');
  Result := Default(TSessionSnapshot);
  SetLength(Result.Messages, 6);
  for I := 0 to 5 do
    Result.Messages[I] := A[I];
end;

{ S46 P0-1 双根跟随：两窗背靠背（4 边框 + 6 内容 = 10 行满视口），
  窗间行号无漂移，尾窗底边框贴底 }
procedure TestFollowTwoRoots;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeJumpFailSnap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 80, 12), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('╭', RowAsString(B, 0)) = 1, 'first window opens');
  CheckTrue(Pos('✗', RowAsString(B, 0)) > 0, 'failed glyph on first window');
  CheckTrue(Pos('✖', RowAsString(B, 3)) = 1, 'failed tool summary row');
  CheckTrue(Pos('失败', RowText(B, 5)) > 0, 'first window tail');
  CheckTrue(Pos('╰', RowAsString(B, 6)) = 1, 'first window closes');
  CheckTrue(Pos('╭', RowAsString(B, 7)) = 1, 'second window opens');
  CheckTrue(Pos('再试', RowText(B, 8)) > 0, 'second window head');
  CheckTrue(Pos('好', RowText(B, 9)) > 0, 'second window tail');
  CheckTrue(Pos('╰', RowAsString(B, 10)) = 1, 'second window flush bottom');
  Sess.Free;
  B.Free;
end;

{ S46：底边框单击 = 根头语义（开 u1 模态，不起选；与顶边框同效） }
procedure TestChromeBottomClick;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('╰', RowAsString(B, 7)) = 1, 'bottom chrome row');
  Sess.ApplyMouse(mkDown, mbLeft, 5, 7, 0);
  Sess.ApplyMouse(mkDrag, mbLeft, 8, 8, 10);
  Sess.ApplyMouse(mkUp, mbLeft, 8, 8, 20);
  CheckEqual('u1', Sess.State.Modal.Root, 'bottom chrome opens root modal');
  CheckEqual('', Sess.SelectionText, 'chrome never starts selection');
  Sess.Free;
  B.Free;
end;

{ S46 P1-1：fold 切换不增世代 → 滞留手动作废；未重渲前命中走旧路径
  （曾是边框的首行回到内容映射：不起模态、正常起选；重渲后摘要行） }
procedure TestFoldStaleFallsBack;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('╭', RowAsString(B, 0)) = 1, 'top chrome before fold');
  Sess.FoldRoot('u1');
  { 未重渲：旧路径（无滞留）→ 内容行起选，不开模态 }
  Sess.ApplyMouse(mkDown, mbLeft, 5, 0, 0);
  Sess.ApplyMouse(mkDrag, mbLeft, 10, 0, 10);
  Sess.ApplyMouse(mkUp, mbLeft, 10, 0, 20);
  CheckEqual('', Sess.State.Modal.Root, 'stale frame opens no modal');
  CheckTrue(Sess.SelectionText <> '', 'stale frame falls back to content');
  { 重渲后：折叠摘要行（滞留刷新，不再是边框） }
  Sess.Render(B);
  CheckTrue(Pos('❯', RowText(B, 0)) > 0, 'folded summary after rerender');
  Sess.Free;
  B.Free;
end;

{ D3：环可见（失败 x + 普通 o 落右下格；当前只加粗不换字形） }
procedure TestNavRingVisible;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeJumpFailSnap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 80, 12), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckEqual('x', CellGlyphAsString(B.CellAt(70, 3)^), 'failed tick cell');
  CheckEqual('o', CellGlyphAsString(B.CellAt(72, 3)^), 'done tick cell');
  Sess.Free;
  B.Free;
end;

{ D3 高快照：三根 + 尾根 30 行（LMax > 0，跳转可观测；同 S39 形状） }
function MakeNavTallSnap: TSessionSnapshot;
var
  A: array of TMessage;
  S: TSessionSnapshot;
begin
  SetLength(A, 6);
  A[0].Id := 'u1'; A[0].Role := mrUser;
  SetLength(A[0].Parts, 1); A[0].Parts[0] := MakeTextPart('第一');
  A[1].Id := 'a1'; A[1].Role := mrAssistant; A[1].Phase := mpFinalAnswer;
  SetLength(A[1].Parts, 1); A[1].Parts[0] := MakeTextPart('答一');
  A[2].Id := 'u2'; A[2].Role := mrUser;
  SetLength(A[2].Parts, 1); A[2].Parts[0] := MakeTextPart('第二');
  A[3].Id := 'a2'; A[3].Role := mrAssistant; A[3].Phase := mpFinalAnswer;
  SetLength(A[3].Parts, 1); A[3].Parts[0] := MakeTextPart('答二');
  A[4].Id := 'u3'; A[4].Role := mrUser;
  SetLength(A[4].Parts, 1); A[4].Parts[0] := MakeTextPart('第三');
  A[5].Id := 'a3'; A[5].Role := mrAssistant; A[5].Phase := mpFinalAnswer;
  SetLength(A[5].Parts, 1); A[5].Parts[0] := MakeTextPart('答三');
  S := Default(TSessionSnapshot);
  S.Messages := A;
  Result := S;
end;

{ R-B70：**导航环坐标约定**（证伪一条错误登记 + 钉住几何）。
  登记曾是「`SessionNavFrame` 的 `Rect.Y` 丢 `AScrollY`、paint 时又加回 →
  双重叠加，只是 `TopPad=1` 下恰好正确」。代码面复核：Rect.Y **按设计**就是
  滚动区本地坐标（`AScrollH - kNavHeight - 1`，不含 AScrollY），paint 加
  `Scrollback.Y`、鼠标减 `FViewport.Top`（两者恒等）——三处自洽，**不是**
  双重叠加。`AScrollY` 是死参数，正是它让这条被误读。
  本门钉住约定：①`Rect.Y` 本地（不得预加 Scrollback.Y）；②环底距滚动区底
  1 行；③每个 tick 的**绘制**位置与**命中**位置一致（本地坐标）；
  ④把绝对 AY 直接喂 `SessionNavTickAt` 必须 -1（证明 Rect 不是绝对值）。 }
procedure TestNavRingGeometryConvention;
var
  Sess: TuiSession;

  procedure RunOne(AW, AH: Integer);
  var
    B: TBuffer;
    LNav: TSessionNavRing;
    LTop, LH, LI, LDX, LDY, LN, LX, LY, LHits: Integer;
    LG: string;
  begin
    B := TBuffer.CreateFilled(TRect.Make(0, 0, AW, AH), TCell(CELL_EMPTY));
    Sess.Render(B);
    LNav := Sess.NavRingForTest;
    LTop := Sess.ViewportTopForTest;
    LH := Sess.ViewportHForTest;
    if AH >= 48 then
      CheckEqual(1, LTop, 'tall layout TopPad=1 (fixture sanity)');
    CheckTrue(LNav.Visible,
      'ring visible at ' + IntToStr(AW) + 'x' + IntToStr(AH));
    CheckEqual(LH - 1, LNav.Rect.Y + kNavHeight,
      'ring bottom sits one row above scrollback bottom (Rect.Y is LOCAL)');
    CheckTrue(LNav.Rect.Y >= 0, 'local Rect.Y non-negative');
    CheckEqual(AW - kNavWidth - 1, LNav.Rect.X,
      'Rect.X is absolute (scrollback X = 0 in wide layout)');
    LN := LNav.TickCount;
    CheckTrue(LN >= 2, 'at least two ticks');
    LHits := 0;
    for LI := 0 to LN - 1 do
      if NavTickCell(LI, LN, LDX, LDY) then
      begin
        LX := LNav.Rect.X + LDX;
        LY := LTop + LNav.Rect.Y + LDY;
        LG := CellGlyphAsString(B.CellAt(LX, LY)^);
        CheckTrue((LG = 'o') or (LG = 'x') or (LG = '*'),
          'painted tick glyph at ' + IntToStr(LX) + ',' + IntToStr(LY) + ': ' + LG);
        CheckEqual(LI, SessionNavTickAt(LNav, LX, LY - LTop),
          'hit test agrees with paint (local coords)');
        { 绝对 AY 直接喂命中：只在环底行可分辨（Top=1 时其余行偏移一行
          仍落在环内），用它证明「Rect.Y 是本地值」。 }
        if (LTop > 0) and (LDY = kNavHeight - 1) then
          CheckEqual(-1, SessionNavTickAt(LNav, LX, LY),
            'bottom tick: absolute AY must not hit (Rect.Y is local)');
        Inc(LHits);
      end;
    CheckTrue(LHits >= 2, 'clickable ticks found');
    B.Free;
  end;

begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeNavTallSnap);
  { 短布局：80x12（TopPad=0） }
  RunOne(80, 12);
  Sess.Free;
  { 高布局：100x50（hcTall → TopPad=1）——若 Rect.Y 预加 Scrollback.Y，
    本档必红（30 行仍是 hcNormal，TopPad=0，抓不到）。 }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeNavTallSnap);
  RunOne(100, 50);
  Sess.Free;
end;

{ D3：单击 tick 直达对应根（选区/模态不误触；100x30 环 X=90 Y=15） }
procedure TestNavJumpClick;
var
  Sess: TuiSession;
  B: TBuffer;
  L: TAnsiLineArray;
  I: Integer;
  LX, LY, LDX, LDY: Integer;
  Lay: TTuiLayout;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeNavTallSnap);
  L := Default(TAnsiLineArray);
  System.SetLength(L, 30);
  for I := 0 to 29 do
    L[I].Chars := 'more row ' + IntToStr(I);
  Sess.Model.AppendLines('a3', L);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { R-B28：scrollback 高度动态，tick 位置按 NavTickCell 现算（不再写死
    92/13）。环区几何：X=ScrollW-10，Y=ScrollH-6（9x5 环 + 1 列/行边距）。 }
  Lay := TuiLayout(100, 30, False, 1, False);
  CheckTrue(NavTickCell(1, 3, LDX, LDY), 'tick1 exists');
  LX := Lay.Scrollback.Right - 10 + LDX;
  LY := Lay.Scrollback.Height - 6 + LDY;
  Sess.ApplyMouse(mkDown, mbLeft, LX, LY, 0);
  Sess.ApplyMouse(mkUp, mbLeft, LX, LY, 10);
  CheckTrue(Sess.State.View.Mode = smFixed, 'jump fixes view');
  CheckEqual('', Sess.State.Modal.Root, 'tick click opens no modal');
  CheckEqual('', Sess.SelectionText, 'tick click starts no selection');
  Sess.AdvanceScrollStream(1.0);
  Sess.Render(B);
  CheckTrue(Pos('第二', RowText(B, 0)) > 0, 'landed on second request');
  Sess.Free;
  B.Free;
end;

{ D3：Alt+Home/End 首末请求直达 }
procedure TestNavAltHomeEnd;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  L: TAnsiLineArray;
  I: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeNavTallSnap);
  L := Default(TAnsiLineArray);
  System.SetLength(L, 30);
  for I := 0 to 29 do
    L[I].Chars := 'more row ' + IntToStr(I);
  Sess.Model.AppendLines('a3', L);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyEvent(KeyCodeEvent(kcEnd, [kmAlt]).Key, Fx);
  Sess.AdvanceScrollStream(1.0);
  Sess.Render(B);
  CheckTrue(Pos('第三', RowText(B, 0)) > 0, 'alt-end lands last request');
  Sess.ApplyEvent(KeyCodeEvent(kcHome, [kmAlt]).Key, Fx);
  Sess.AdvanceScrollStream(1.0);
  Sess.Render(B);
  CheckTrue(Pos('第一', RowText(B, 0)) > 0, 'alt-home lands first request');
  Sess.Free;
  B.Free;
end;

{ D3：单根会话无环（对应格留空） }
procedure TestNavHiddenSingleRoot;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('solo'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { 环区（21 行滚动区 → Y=15，X=90）留空 }
  CheckEqual('', TrimRight(Copy(RowAsString(B, 15), 91, 9)), 'no ring row 1');
  CheckEqual('', TrimRight(Copy(RowAsString(B, 17), 91, 9)), 'no ring row 2');
  Sess.Free;
  B.Free;
end;

{ D3：tick hover 变化才重渲（S45 同律） }
procedure TestNavHover;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeJumpFailSnap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 80, 12), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 70, 3, 0), 'enter tick rerenders');
  CheckTrue(not Sess.ApplyMouse(mkMoved, mbNone, 70, 3, 10),
    'same tick no rerender');
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 0, 0, 20), 'leave tick rerenders');
  Sess.Free;
  B.Free;
end;

{ D2：旧窗边框端到端弱化（三根全 done：顶1 暗、顶3 亮） }
procedure TestChromeDimSession;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeNavTallSnap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg,
    DefaultRenderTheme(Th).ToolResult.Fg), 'old window chrome dimmed');
  CheckTrue(ColorEquals(B.CellAt(0, 8)^.Fg,
    DefaultRenderTheme(Th).User.Fg), 'latest window chrome bright');
  Sess.Free;
  B.Free;
end;

{ S44 fixture：双根工具序列快照——每工具一对 (tooluse, result Ok)，尾部 final；
  左根 u1（下标 0）、右根下标 = 2 + 2*左工具数 }
function MakeToolPairSnap(const ALeft, ARight: array of string): TSessionSnapshot;
var
  A: array of TMessage;
  N, I, K: Integer;
  C: TToolCall;
  R: TToolResult;
begin
  N := 0;
  SetLength(A, 6 + 2 * (System.Length(ALeft) + System.Length(ARight)));
  A[N].Id := 'u1'; A[N].Role := mrUser;
  SetLength(A[N].Parts, 1); A[N].Parts[0] := MakeTextPart('左'); Inc(N);
  for I := 0 to System.Length(ALeft) - 1 do
  begin
    K := I + 1;
    A[N].Id := 'a' + IntToStr(K); A[N].Role := mrAssistant;
    C := Default(TToolCall); C.Id := 'l' + IntToStr(K); C.Name := ALeft[I];
    SetLength(A[N].Parts, 1); A[N].Parts[0] := MakeToolUsePart(C); Inc(N);
    A[N].Id := 't' + IntToStr(K); A[N].Role := mrTool;
    R := Default(TToolResult); R.Id := 'l' + IntToStr(K); R.Ok := True;
    R.BodyKind := trbText; R.Text := 'ok';
    SetLength(A[N].Parts, 1); A[N].Parts[0] := MakeToolResultPart(R); Inc(N);
  end;
  A[N].Id := 'f1'; A[N].Role := mrAssistant; A[N].Phase := mpFinalAnswer;
  SetLength(A[N].Parts, 1); A[N].Parts[0] := MakeTextPart('好'); Inc(N);
  A[N].Id := 'u2'; A[N].Role := mrUser;
  SetLength(A[N].Parts, 1); A[N].Parts[0] := MakeTextPart('右'); Inc(N);
  for I := 0 to System.Length(ARight) - 1 do
  begin
    K := I + 1;
    A[N].Id := 'a' + IntToStr(K + 100); A[N].Role := mrAssistant;
    C := Default(TToolCall); C.Id := 'r' + IntToStr(K); C.Name := ARight[I];
    SetLength(A[N].Parts, 1); A[N].Parts[0] := MakeToolUsePart(C); Inc(N);
    A[N].Id := 't' + IntToStr(K + 100); A[N].Role := mrTool;
    R := Default(TToolResult); R.Id := 'r' + IntToStr(K); R.Ok := True;
    R.BodyKind := trbText; R.Text := 'ok';
    SetLength(A[N].Parts, 1); A[N].Parts[0] := MakeToolResultPart(R); Inc(N);
  end;
  A[N].Id := 'f2'; A[N].Role := mrAssistant; A[N].Phase := mpFinalAnswer;
  SetLength(A[N].Parts, 1); A[N].Parts[0] := MakeTextPart('好'); Inc(N);
  SetLength(A, N);
  Result := Default(TSessionSnapshot);
  Result.Messages := A;
end;

{ S41 折叠持久化：FoldTreeIds 拷贝语义（改拷贝不影响 State）}
procedure TestFoldTreeIdsCopy;
var
  Sess: TuiSession;
  Ids: array of string;
begin
  Sess := MakeTreeSession;
  try
    CheckTrue(Sess.FoldRoot('u1'), 'fold root u1');
    Ids := Sess.FoldTreeIds;
    CheckEqual(1, System.Length(Ids), 'one fold id');
    CheckEqual('u1', Ids[0], 'fold id is u1');
    { 改拷贝不影响 State：下一份拷贝必须还是 u1 }
    Ids[0] := 'zzz';
    Ids := Sess.FoldTreeIds;
    CheckEqual('u1', Ids[0], 'mutating copy does not affect state');
  finally
    Sess.Free;
  end;
end;

{ S41 折叠持久化：RestoreFoldIds 替换语义（非合并）+ 跨 SetSnapshot
  陈旧过滤 + 去重；顺带修 /new 后跨会话残留折叠（替换天然清空） }
procedure TestRestoreFoldIds;
var
  Sess: TuiSession;
  Ids: array of string;
begin
  Sess := MakeTreeSession;
  try
    { 替换语义：已有折叠 u1 → restore [nope]（树中无此根）→ 空 }
    CheckTrue(Sess.FoldRoot('u1'), 'pre-fold u1');
    Sess.RestoreFoldIds(['nope']);
    CheckEqual(0, System.Length(Sess.FoldTreeIds), 'stale ids replaced');
    { 恢复既有根 }
    Sess.RestoreFoldIds(['u1']);
    CheckEqual(1, System.Length(Sess.FoldTreeIds), 'u1 restored');
    { 去重 }
    Sess.RestoreFoldIds(['u1', 'u1']);
    CheckEqual(1, System.Length(Sess.FoldTreeIds), 'restore dedups');
    { 跨 SetSnapshot 陈旧过滤：树换成无 u1 的快照 → restore 同 id 被过滤 }
    Sess.SetSnapshot(MakeSnap('hello'));   { 隐式根 m1；无 u1 }
    Sess.RestoreFoldIds(['u1']);
    CheckEqual(0, System.Length(Sess.FoldTreeIds),
      'stale across snapshot dropped');
    { 空输入替换 = 清空（/new 残留折叠收口） }
    Ids := nil;
    Sess.RestoreFoldIds(Ids);
    CheckEqual(0, System.Length(Sess.FoldTreeIds), 'restore empty clears');
  finally
    Sess.Free;
  end;
end;

{ 树级折叠：FoldRoot → Render 摘要行；点击摘要行展开 }
procedure TestTreeFoldRender;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.RootIdAtRow0 = 'u1', 'root id at row0');
  CheckTrue(Sess.FoldRoot('u1'), 'fold root -> folded');
  Sess.Render(B);
  CheckTrue(Pos('❯', RowText(B, 0)) > 0, 'fold summary line');
  CheckTrue(Pos('请修复', RowText(B, 0)) > 0, 'summary has user text');
  { 点击摘要行（视口 y=0）→ 展开 }
  Sess.ApplyMouse(mkDown, mbLeft, 5, 0, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 5, 0, 0);
  Sess.Render(B);
  CheckTrue(Pos('╭', RowText(B, 0)) = 1, 'click summary expands');
  Sess.Free;
  B.Free;
end;

{ 点击用户根块 → 对话模态打开（State.ModalRoot + 渲染） }
procedure TestTreeModalOpen;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 5, 0, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 5, 0, 0);
  CheckEqual('u1', Sess.State.Modal.Root, 'modal opens on user block click');
  Sess.Render(B);
  CheckTrue(Pos('dialog', AllAsString(B)) > 0, 'modal title');
  CheckTrue(Pos('u1', AllAsString(B)) > 0, 'modal title root');
  CheckTrue(Pos('reply', AllAsString(B)) > 0, 'modal final node');
  CheckTrue(Pos('bash', AllAsString(B)) > 0, 'modal tool node');
  Sess.Free;
  B.Free;
end;

{ R-B64：失败根打开模态必须能看到**完整**错误原因。
  对照结论（四家）：
  - codex：内容进同一 transcript viewport（滚动/选择/搜索共用）——拒绝：
    code888 失败轮本来就没有块，原因不在块流里，无从进 viewport。
  - opencode：Web DOM 自然滚动——形态不同，不适用。
  - grok-build：BlockViewerPane 按块类型给专门查看器、for_plain_text 兜底
    ——**采纳模式**：失败根也需要一个能装下完整原因的容器。
  - deepseek-harness：详情是携带运行时状态、可查询的维度；终态错误必须
    常驻可回放（turn-error-survives-same-turn-retry-history）——**采纳判据**。
  缺陷实证（探针直读 SessionExportDialogRowTexts）：失败根模态只有 1 行
  `❯ 测试失败面`，原因完全不在其中；10 个动作没有一个能看原因。块头被
  TuiEllipsize 截到 60 列后（R-B62 已如实登记为未决），完整原因在全产品
  内**没有任何一处**可读——这正是本刀要补的洞。
  判据：失败根模态的行文案必须包含完整原因原文（不被 60 列截断），
  且成功根不得凭空多出错误行。 }
procedure TestFailedRootModalShowsFullReason;
const
  kFullErr = '[turn_core] HTTP 0: http transport error: tcp connect failed ' +
    '(111) after 3 attempts to https://api.example.com/v1/chat/completions';
var
  Sess: TuiSession;
  B: TBuffer;
  S: TSessionSnapshot;
  LAll: string;
begin
  S := MakeSnapTree;
  S.State := 'Failed';
  S.ErrorText := kFullErr;
  S.ErrorAtMsgId := 'u1';
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 40), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 5, 0, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 5, 0, 0);
  CheckEqual('u1', Sess.State.Modal.Root, 'failed root opens modal');
  Sess.Render(B);
  LAll := AllAsString(B);
  { 完整原因必须可读——块头 60 列截断后剩下的部分在这里补全。
    ★ 注意：原因按内容宽折行，所以断言不能跨行匹配（'after 3 attempts'
    会被折行拆开）——按「每一段都在」的语义分别断言，并额外断言
    原文全部内容都出现（拼接后逐字比对）。 }
  CheckTrue(Pos('tcp connect failed', LAll) > 0,
    'modal shows reason head: ' + LAll);
  CheckTrue(Pos('api.example.com', LAll) > 0,
    'modal shows reason TAIL (block header truncates at 60 cols): ' + LAll);
  CheckTrue(Pos('attempts to', LAll) > 0,
    'modal shows middle of reason: ' + LAll);

  { 负控：成功轮（无错误）打开模态不得出现失败行 }
  Sess.SetSnapshot(MakeSnapTree);
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 5, 0, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 5, 0, 0);
  Sess.Render(B);
  LAll := AllAsString(B);
  CheckTrue(Pos('tcp connect failed', LAll) = 0,
    'success root modal has no error line');
  CheckTrue(Pos('✗ 失败', LAll) = 0,
    'success root modal has no failure marker');
  Sess.Free;
  B.Free;
end;

{ R-B64b：折行是**切分**不是截断——拼接必须与原文逐字相同。
  这一点必须单独钉死：上面那条渲染级门只能按片段断言（原因跨行被折行
  拆开，'after 3 attempts' 这种跨行串天然匹配不到），片段出现 ≠ 无丢字。
  判据：任意宽度下 Σ行 = 原文，且每行显示宽 ≤ 预算，且不裂 UTF-8。 }
procedure TestReasonLinesLossless;
var
  LText: string;
  LLines: TStringArray;
  I, W: Integer;
  LJoin: string;
begin
  LText := '[turn_core] HTTP 0: http transport error: tcp connect failed ' +
    '(111) after 3 attempts to https://api.example.com/v1/chat/completions';
  for W := 8 to 90 do
  begin
    LLines := SessionExportReasonLines(LText, W);
    CheckTrue(System.Length(LLines) >= 1, 'wrap ' + IntToStr(W) + ' non-empty');
    LJoin := '';
    for I := 0 to System.Length(LLines) - 1 do
    begin
      CheckTrue(Integer(StringDisplayWidth(LLines[I])) <= W,
        'wrap ' + IntToStr(W) + ' line ' + IntToStr(I) + ' fits, got ' +
        IntToStr(Integer(StringDisplayWidth(LLines[I]))));
      CheckTrue(UTF8ValidString(LLines[I]),
        'wrap ' + IntToStr(W) + ' line ' + IntToStr(I) + ' valid utf8');
      LJoin := LJoin + LLines[I];
    end;
    CheckTrue(LJoin = LText,
      'wrap ' + IntToStr(W) + ' lossless (' + IntToStr(System.Length(LJoin)) +
      ' / ' + IntToStr(System.Length(LText)) + ' bytes)');
  end;

  { 中文原因同样无损（多字节不得在折行点丢失） }
  LText := '连接失败：无法连接到 api.example.com 的服务端点，已重试三次仍然失败';
  for W := 6 to 40 do
  begin
    LLines := SessionExportReasonLines(LText, W);
    LJoin := '';
    for I := 0 to System.Length(LLines) - 1 do
    begin
      CheckTrue(UTF8ValidString(LLines[I]),
        'cjk wrap ' + IntToStr(W) + ' line ' + IntToStr(I) + ' valid utf8');
      LJoin := LJoin + LLines[I];
    end;
    CheckTrue(LJoin = LText, 'cjk wrap ' + IntToStr(W) + ' lossless');
  end;

  { ACols ≤ 0 = 不折行（单行原样） }
  LLines := SessionExportReasonLines(LText, 0);
  CheckEqual(1, System.Length(LLines), 'no width = single line');
  CheckEqual(LText, LLines[0], 'no width keeps text');
  { 空串 = 空数组（零扰动） }
  LLines := SessionExportReasonLines('', 40);
  CheckEqual(0, System.Length(LLines), 'empty reason = no lines');
end;

{ R-B65：**键盘必须能到达节点模态**（可访问性缺口）。
  R-B64 让失败根模态显示了完整原因，但模态只能**鼠标点击**打开：
  - `ModalActionAtRow` 只由鼠标路径调用；
  - `Alt+↑/↓` 只做根导航（`SessionNavLocateRoot` → `ScrollToRow`），不开模态；
  - `Tab` 在 5 个 `TTuiSubview` 间循环，**消息区不在其中**；
  - 无任何 slash 命令能开节点模态。
  实测（探针 `kb_probe`）：长失败原因 `api.example.com` 在键盘可达路径下
  完全不出现——R-B64 的成果对无鼠标用户等于零。

  四仓对照（本刀必做项）：
  - codex `pager_overlay`：整条 transcript 作为一个可滚动/可搜索 overlay，
    无逐块选中模型 —— **拒绝**：code888 已有 PageUp/PageDown 与
    Ctrl+Home/End 滚动，缺的不是「整条视图」而是「按块深入」。
  - opencode：Web DOM，浏览器原生 Tab/Enter 可达 —— **不适用**（形态不同）。
  - grok-build `actions/defaults.rs:381-393`：`OpenBlockViewer` 的
    `default_key: key!(Enter)`、`context: When::ScrollbackFocused`，
    配 `scrollback.set_selected(Some(i))` + `j`/`k` 逐块
    （`select_next`/`select_prev`，`is_selectable()` 滤掉隐藏块，
    `ensure_selected_visible` 跟随）—— **采纳模型**：打开详情必须是
    「选中对象 + 单键」的关系，不能只有坐标。
  - deepseek-harness `2026-07-30-tui-details-command.md`：详情是**有状态、
    可查询的维度**，经命令可达而不依赖鼠标 —— **采纳判据**。
  判据：视口首行所在的根必须能用**键盘单键**打开其模态，且模态里能看到
  完整失败原因（与 R-B64 串联）。键选 `Alt+Enter`（`Alt+↑/↓` 已是根导航，
  Alt+Enter 是它的自然延伸，且全仓零占用）。 }
procedure TestKeyboardOpensRootModal;
var
  Sess: TuiSession;
  B: TBuffer;
  K: TKeyEvent;
  Fx: array[0..3] of TTuiEffect;
  LAll: string;
  S: TSessionSnapshot;
begin
  S := MakeSnapTree;
  S.State := 'Failed';
  S.ErrorText := '[turn_core] HTTP 0: http transport error: tcp connect failed ' +
    '(111) after 3 attempts to https://api.example.com/v1/chat/completions';
  S.ErrorAtMsgId := 'u1';
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 40), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('❯', RowText(B, 0)) > 0,
    'starts on root block: [' + RowText(B, 0) + ']');
  CheckEqual('', Sess.State.Modal.Root, 'no modal before key');

  { Alt+Enter = 打开视口首行所在根的模态（键盘单键，无需鼠标） }
  K := Default(TKeyEvent); K.Code := kcEnter; K.Modifiers := [kmAlt];
  Fx[0] := Default(TTuiEffect); Fx[1] := Default(TTuiEffect);
  Sess.ApplyEvent(K, Fx);
  CheckEqual('u1', Sess.State.Modal.Root,
    'Alt+Enter opens root modal from keyboard');

  Sess.Render(B);
  LAll := AllAsString(B);
  { 与 R-B64 串联：键盘打开后同样能看到**完整**原因 }
  CheckTrue(Pos('tcp connect failed', LAll) > 0,
    'keyboard-opened modal shows reason head');
  CheckTrue(Pos('api.example.com', LAll) > 0,
    'keyboard-opened modal shows reason TAIL: ' + LAll);

  { 负控：Esc 关掉后不得残留 }
  K := Default(TKeyEvent); K.Code := kcEsc;
  Sess.ApplyEvent(K, Fx);
  CheckEqual('', Sess.State.Modal.Root, 'Esc closes keyboard-opened modal');
  Sess.Free;
  B.Free;
end;

{ R-B66/R-B67 共享 fixture：单根 + N 个工具对（每条 assistant 一个**不同**
  工具名，树才不会按名归并）→ 1 + N*2 个节点。 }
procedure AppendTallTurn(var S: TSessionSnapshot; const ARootId: string;
  N: Integer; AFailIdx: Integer = -1; const ANamePrefix: string = 'tx');
var
  L0, I: Integer;
  C: TToolCall;
  R: TToolResult;
begin
  L0 := System.Length(S.Messages);
  System.SetLength(S.Messages, L0 + 1 + N * 2);
  S.Messages[L0].Id := ARootId; S.Messages[L0].Role := mrUser;
  System.SetLength(S.Messages[L0].Parts, 1);
  S.Messages[L0].Parts[0] := MakeTextPart('长轮次');
  for I := 0 to N - 1 do
  begin
    S.Messages[L0 + 1 + I * 2].Id := ARootId + 'a' + IntToStr(I);
    S.Messages[L0 + 1 + I * 2].Role := mrAssistant;
    C := Default(TToolCall);
    C.Id := ARootId + 'c' + IntToStr(I);
    C.Name := ANamePrefix + IntToStr(I);
    System.SetLength(S.Messages[L0 + 1 + I * 2].Parts, 1);
    S.Messages[L0 + 1 + I * 2].Parts[0] := MakeToolUsePart(C);
    S.Messages[L0 + 2 + I * 2].Id := ARootId + 't' + IntToStr(I);
    S.Messages[L0 + 2 + I * 2].Role := mrTool;
    R := Default(TToolResult); R.Id := C.Id; R.Ok := I <> AFailIdx;
    R.BodyKind := trbText; R.Text := 'r' + IntToStr(I);
    System.SetLength(S.Messages[L0 + 2 + I * 2].Parts, 1);
    S.Messages[L0 + 2 + I * 2].Parts[0] := MakeToolResultPart(R);
  end;
end;

function MakeTallTurnSnap(N: Integer): TSessionSnapshot;
begin
  Result := Default(TSessionSnapshot);
  AppendTallTurn(Result, 'u1', N);
  Result.State := 'Done';
end;

{ R-B72：单根 + 指定工具失败（`locate ✗` 的可见条件）。 }
function MakeTallTurnFailSnap(N, AFailIdx: Integer): TSessionSnapshot;
begin
  Result := Default(TSessionSnapshot);
  AppendTallTurn(Result, 'u1', N, AFailIdx);
  Result.State := 'Done';
end;

{ R-B72/R-B74：双根（`diff` 的可见条件）；尾根可带失败工具。
  两轮工具名**不同**（tx* / ty*），否则 diff 为空、`[jump]` 本就 no-op。 }
function MakeTwoTallTurnsSnap(N, AFailIdx2: Integer): TSessionSnapshot;
begin
  Result := Default(TSessionSnapshot);
  AppendTallTurn(Result, 'u1', N, -1, 'tx');
  AppendTallTurn(Result, 'u2', N, AFailIdx2, 'ty');
  Result.State := 'Done';
end;


{ R-B66：**长子树模态必须能滚动**（内容不可达 = 静默丢数据）。
  取证（探针 `scroll_probe`，100×30）：根 + 40 个工具对 = **81 节点**，
  模态只画 16 行内容；`tx0` 可见而 `tx39` 永不可见，试 PageUp/PageDown/
  Shift+↑↓/End/Home/j 七种键，**可见集合一次都不变**。渲染侧 `LTop` 恒 0、
  `LShow = min(rows, ViewH)` 直接截断，`TTuiModalState` 里**没有任何滚动
  偏移字段**——鼠标也无处可滚（偏移不是状态，滚轮无处落）。

  四仓对照（本刀必做项）：
  - codex `pager_overlay.rs:284-298`：`scroll_offset` 显式状态 +
    scroll_up/down 单行、page_up/down 按 `page_height` 步进
    （`saturating_sub/add`），`:265-278` 用 `scroll_offset / max_scroll`
    画百分比 —— **采纳**：显式偏移 + 页步进 + 轨上位置可读。
  - opencode：Web DOM 原生滚动（`data-file-tree-virtualized-scroll` +
    `overscroll-behavior: contain`）—— **不适用**：浏览器免费给的，
    本仓 TUI 必须自建。
  - grok-build `views/block_viewer/mod.rs:149`：`list_state: ListPaneState`
    的 `scroll_offset()` 是渲染输入的单源，滚动条/鼠标滚轮
    （`selection.rs:290-295` `scroll_lines(±distance.clamp(1,5))`）共用同一
    偏移 —— **采纳**：偏移必须是显式状态，渲染/滚动条/鼠标同源。
  - deepseek-harness：详情区把 `details` 当布局/滚动维度
    （`scroll = details/top/view`）—— **采纳判据**：详情必须带位置
    维度，"只看开头" 等于没有详情。

  判据：①内容超长时尾部必须能滚到；②滚回顶部必须能回到首节点；
  ③关闭再开偏移归零（不得继承上次位置）。键选 `PageUp/PageDown`
  （与主滚动区同族，模态内此前落在 `mkoIgnore`，零占用）。 }
procedure TestModalScrollLongSubtree;
var
  Sess: TuiSession;
  B: TBuffer;
  K: TKeyEvent;
  Fx: array[0..3] of TTuiEffect;
  S: TSessionSnapshot;
  I, N: Integer;
begin
  N := 40;
  S := MakeTallTurnSnap(N);
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  K := Default(TKeyEvent); K.Code := kcEnter; K.Modifiers := [kmAlt];
  Sess.ApplyEvent(K, Fx);
  Sess.Render(B);
  CheckEqual('u1', Sess.State.Modal.Root, 'long subtree modal opens');
  CheckTrue(Sess.ModalNodes >= 81, 'fixture has 81+ nodes');
  { 首节点可见、末节点被截；只取模态框列（避开背后滚动区的同名文本）。 }
  CheckTrue(ModalSliceHas(B, 'tx0 '), 'first node visible before scroll');
  CheckTrue(not ModalSliceHas(B, 'tx39 '), 'last node clipped before scroll');
  { PageDown 翻到尾部：一直按到尾节点出现为止（上限 20 页；不是按固定次数，
    断言的是**可达性**——「按几次」属交互手感，不该写进门里）。 }
  for I := 1 to 20 do
  begin
    if ModalSliceHas(B, 'tx39 ') then
      Break;
    K := Default(TKeyEvent); K.Code := kcPageDown;
    Sess.ApplyEvent(K, Fx);
    Sess.Render(B);
  end;
  CheckTrue(ModalSliceHas(B, 'tx39 '),
    'PageDown reaches the LAST node (content must not be silently dropped)');
  { PageUp 回到头部：同样按到首节点重新出现为止。 }
  for I := 1 to 20 do
  begin
    if ModalSliceHas(B, 'tx0 ') then
      Break;
    K := Default(TKeyEvent); K.Code := kcPageUp;
    Sess.ApplyEvent(K, Fx);
    Sess.Render(B);
  end;
  CheckTrue(ModalSliceHas(B, 'tx0 '), 'PageUp returns to the first node');
  { 负控：关闭再开，偏移必须归零（不得继承上次位置） }
  K := Default(TKeyEvent); K.Code := kcEsc;
  Sess.ApplyEvent(K, Fx);
  CheckEqual('', Sess.State.Modal.Root, 'Esc closes long subtree modal');
  for I := 1 to 3 do
  begin
    K := Default(TKeyEvent); K.Code := kcPageDown;
    Sess.ApplyEvent(K, Fx);   { 关闭态按 PageDown 必须零副作用 }
  end;
  K := Default(TKeyEvent); K.Code := kcEnter; K.Modifiers := [kmAlt];
  Sess.ApplyEvent(K, Fx);
  Sess.Render(B);
  CheckTrue(not ModalSliceHas(B, 'tx39 '),
    'reopen starts at top (offset must not leak across modals)');
  Sess.Free;
  B.Free;
end;

{ R-B67：**模态在场时滚轮必须归模态**（不得穿透去滚背后滚动区）。
  真机取证（tmux 100×30，mock 30 轮 Exec；滚轮用 `send-keys -l` 逐字节
  透传 SGR `<64`/`<65`）：模态开着时滚轮向上，**左侧背景从 `step-23` 滚到
  `step-20`**，而模态首行 `❯ 跑 30 轮工具` **纹丝不动**。根因：鼠标路径
  完全不看模态——`SessionViewApplyMouse` 的 `mkScrollUp/Down` 直接走
  `AOnJumpScroll`。

  四仓对照（本刀必做项）：
  - codex `app/owned_transcript.rs:328-333`：`has_modal` 时
    `MouseEventKind::ScrollUp/ScrollDown` 仍算 `modal_transcript_mouse`
    送进模态层（其余鼠标事件才看 modal 是否拥有交互）—— **采纳**。
  - opencode `workspaces/selection/dialog.tsx:704` + `overscroll-behavior:
    contain`：模态内滚动锁只认自己的滚动容器，不许事件冒到背后 —— **采纳判据**。
  - grok-build `app/agent_view/viewer.rs:1179`：
    `MouseEventKind::ScrollUp => viewer.handle_scroll(-3)`，查看器直接吃滚轮
    （3 行/格）—— **采纳步进**。
  - deepseek-harness `session-question-dock-experimental.tsx:369`：
    `scroll = details/top/view` 按区域保存滚动维度 —— **采纳判据**
    （同一份 `Top`，键盘与滚轮共写）。

  判据：①模态开着时滚轮只改 `Modal.Top`，**`View.Offset` 必须不变**；
  ②滚轮向上能回到 `Top=0`；③模态关闭后滚轮仍滚背景（不得回归）。 }
procedure TestModalWheelScrollsModal;
var
  Sess: TuiSession;
  B: TBuffer;
  K: TKeyEvent;
  Fx: array[0..3] of TTuiEffect;
  S: TSessionSnapshot;
  LOff0: Int64;
begin
  S := MakeTallTurnSnap(40);
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  K := Default(TKeyEvent); K.Code := kcEnter; K.Modifiers := [kmAlt];
  Sess.ApplyEvent(K, Fx);
  Sess.Render(B);
  CheckEqual('u1', Sess.State.Modal.Root, 'modal open for wheel test');
  CheckEqual(0, Sess.State.Modal.Top, 'modal starts at top');
  LOff0 := Sess.State.View.Offset;
  { 滚轮落在模态框内 → 滚模态 }
  CheckTrue(Sess.ApplyMouseEffect(mkScrollDown, mbNone, 50, 15, 0, Fx),
    'wheel inside modal is consumed');
  CheckTrue(Sess.State.Modal.Top > 0, 'wheel down scrolls MODAL content');
  CheckEqual(LOff0, Sess.State.View.Offset,
    'wheel must NOT scroll the scrollback behind the modal');
  { 滚轮向上回顶（每次 3 行，按到顶为止） }
  while Sess.State.Modal.Top > 0 do
    Sess.ApplyMouseEffect(mkScrollUp, mbNone, 50, 15, 0, Fx);
  CheckEqual(0, Sess.State.Modal.Top, 'wheel up returns modal to top');
  { 负控：模态关闭后滚轮仍滚背景（不得回归） }
  K := Default(TKeyEvent); K.Code := kcEsc;
  Sess.ApplyEvent(K, Fx);
  Sess.Render(B);
  CheckEqual('', Sess.State.Modal.Root, 'modal closed');
  LOff0 := Sess.State.View.Offset;
  Sess.ApplyMouseEffect(mkScrollUp, mbNone, 50, 15, 0, Fx);
  Sess.Render(B);
  CheckTrue(Sess.State.View.Offset <> LOff0,
    'wheel still scrolls background when modal is closed');
  Sess.Free;
  B.Free;
end;

{ R-B68：**模态框内的点击必须归模态**（动作栏可点、`[x]` 可关、正文不穿透）。
  缺陷：`TNodeModalCtl.ActionAtRow` 把坐标喂 `SessionViewClickAction`（滚动区
  内容），完全不认模态盒——点动作栏没反应，点正文会选中/折叠甚至切换背后的块。

  四仓对照（本刀必做项）：
  - codex `app/owned_transcript.rs:325-333`：`has_modal` 时鼠标事件先判
    「模态是否拥有交互」，`centered_dialog` 之外的键/滚轮算模态层 —— **采纳**：
    命中判定以「模态盒」为单位，不以「背后内容」为单位。
  - opencode `workspaces/selection/dialog.tsx:700-706`：模态滚动锁只认自己的
    容器、显式拦截冒泡 —— **采纳判据**：框内事件不得落到背后。
  - grok-build `app/agent_view/viewer.rs:1179` 同段既有滚轮也有点击：查看器
    自己维护 `pane_area` 命中（`selection.rs:225-245` 用 `scrollbar_area()` /
    `pane_area` 判坐标）—— **采纳**：模态自己算盒、自己判命中。
  - deepseek-harness 详情区把滚动/位置当区域维度（`scroll = details/top/view`）
    —— **采纳判据**：模态的可见几何是状态，不是绘制副产物。

  判据：①点动作栏 `search` 必须选中并执行（与键盘 Enter 同一条派发）；
  ②点 `[x]` 关闭；③点正文不改 `Modal.Root` / `Modal.Sel`（不穿透）。 }
procedure TestModalSwallowsAndRoutesClicks;
var
  Sess: TuiSession;
  B: TBuffer;
  K: TKeyEvent;
  Fx: array[0..3] of TTuiEffect;
  S: TSessionSnapshot;
  LRow, LTitleRow, LCol, LSel0, I: Integer;
begin
  S := MakeTallTurnSnap(40);
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  K := Default(TKeyEvent); K.Code := kcEnter; K.Modifiers := [kmAlt];
  Sess.ApplyEvent(K, Fx);
  Sess.Render(B);
  CheckEqual('u1', Sess.State.Modal.Root, 'modal open for click test');

  { ① 动作栏：点 search 段（列取渲染后的真实位置，不猜几何） }
  LRow := -1;
  for I := 0 to B.Height - 1 do
    if Pos('[copy]', RowAsString(B, I)) > 0 then
    begin
      LRow := I;
      Break;
    end;
  CheckTrue(LRow >= 0, 'action bar row found');
  LCol := FindCellCol(B, LRow, 'search');
  CheckTrue(LCol >= 0, 'search action visible in bar');
  Sess.ApplyMouseEffect(mkDown, mbLeft, LCol + 1, LRow, 0, Fx);
  Sess.ApplyMouseEffect(mkUp, mbLeft, LCol + 1, LRow, 0, Fx);
  CheckEqual(2, Sess.State.Modal.Sel, 'click selects the clicked action');
  CheckTrue(Sess.State.Modal.SearchOpen,
    'click on [search] runs the action (same dispatch as Enter)');
  { 关搜索，回基础模态 }
  K := Default(TKeyEvent); K.Code := kcEsc;
  Sess.ApplyEvent(K, Fx);
  Sess.Render(B);
  CheckEqual('u1', Sess.State.Modal.Root, 'still on same root after search');

  { ③ 正文：点模态第一条内容行，不得切换根、不得改动作选中 }
  LTitleRow := -1;
  for I := 0 to B.Height - 1 do
    if Pos('dialog u1', RowAsString(B, I)) > 0 then
    begin
      LTitleRow := I;
      Break;
    end;
  CheckTrue(LTitleRow >= 0, 'modal title row found');
  LSel0 := Sess.State.Modal.Sel;
  { 点标题行（框内、远离 [x]）：属于「正文区」的穿透判定。 }
  LCol := FindCellCol(B, LTitleRow, 'dialog');
  CheckTrue(LCol >= 0, 'modal title text column found');
  Sess.ApplyMouseEffect(mkDown, mbLeft, LCol + 1, LTitleRow, 0, Fx);
  Sess.ApplyMouseEffect(mkUp, mbLeft, LCol + 1, LTitleRow, 0, Fx);
  CheckEqual('u1', Sess.State.Modal.Root,
    'click inside modal body must NOT reach the scrollback behind');
  CheckEqual(LSel0, Sess.State.Modal.Sel,
    'click inside modal body must not change action selection');

  { ② [x] 关闭 }
  Sess.Render(B);
  LTitleRow := -1;
  for I := 0 to B.Height - 1 do
    if Pos('[x]', RowAsString(B, I)) > 0 then
    begin
      LTitleRow := I;
      Break;
    end;
  CheckTrue(LTitleRow >= 0, 'close button visible');
  LCol := FindCellCol(B, LTitleRow, '[x]');
  CheckTrue(LCol >= 0, 'close button column found');
  Sess.ApplyMouseEffect(mkDown, mbLeft, LCol + 1, LTitleRow, 0, Fx);
  Sess.ApplyMouseEffect(mkUp, mbLeft, LCol + 1, LTitleRow, 0, Fx);
  CheckEqual('', Sess.State.Modal.Root, 'click [x] closes the modal');
  Sess.Free;
  B.Free;
end;

{ R-B69：**子模态（search/diff/fork/X/bp）框内点击也必须归模态**。
  R-B68 只回填了基础模态的 `FModalBox`；五个子模态的渲染函数没交回几何，
  于是 `BoxClick` 拿空盒直接返回 False——框内点击继续穿透到滚动区
  （`ActionAtRow` → `ModalOpenRoot` 会 `ResetModalState`，把刚开的搜索子模态
  连状态一起清掉）。

  四仓对照（沿用 R-B68 结论，本刀验证「同一规则必须覆盖所有层」）：
  - codex `app/owned_transcript.rs:325-333`：`has_modal` 判定不区分主/子模态。
  - opencode `dialog.tsx:700-706`：滚动锁按容器，嵌套层各自持有。
  - grok-build `block_viewer/selection.rs:225-245`：命中按 `pane_area`，
    查看器内部再分层。
  - deepseek-harness：区域滚动维度（`scroll = details/top/view`）逐层持有。

  判据：①子模态框内点击不改变其开态（不得被背后 `ModalOpenRoot` 清掉）；
  ②子模态 `[x]` 只关子模态（回基础模态，基础模态仍在）；
  ③基础模态 `[x]` 仍然全关（不回归）。 }
procedure TestSubModalSwallowsClicks;
var
  Sess: TuiSession;
  B: TBuffer;
  K: TKeyEvent;
  Fx: array[0..3] of TTuiEffect;
  S: TSessionSnapshot;
  LRow, LCol, I: Integer;
begin
  S := MakeTallTurnSnap(40);
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  K := Default(TKeyEvent); K.Code := kcEnter; K.Modifiers := [kmAlt];
  Sess.ApplyEvent(K, Fx);
  Sess.Render(B);
  { 基础模态 → 点 search 动作 }
  LRow := -1;
  for I := 0 to B.Height - 1 do
    if Pos('[copy]', RowAsString(B, I)) > 0 then
    begin
      LRow := I;
      Break;
    end;
  CheckTrue(LRow >= 0, 'action bar found');
  LCol := FindCellCol(B, LRow, 'search');
  CheckTrue(LCol >= 0, 'search action found');
  Sess.ApplyMouseEffect(mkDown, mbLeft, LCol + 1, LRow, 0, Fx);
  Sess.ApplyMouseEffect(mkUp, mbLeft, LCol + 1, LRow, 0, Fx);
  Sess.Render(B);
  CheckTrue(Sess.State.Modal.SearchOpen, 'search sub-modal open');

  { ① 点子模态标题行（框内正文）：不得被背后 ActionAtRow 清掉 }
  LRow := -1;
  for I := 0 to B.Height - 1 do
    if Pos('search u1', RowAsString(B, I)) > 0 then
    begin
      LRow := I;
      Break;
    end;
  CheckTrue(LRow >= 0, 'search sub-modal title found (search u1)');
  LCol := FindCellCol(B, LRow, 'search');
  CheckTrue(LCol >= 0, 'search title column found');
  Sess.ApplyMouseEffect(mkDown, mbLeft, LCol + 1, LRow, 0, Fx);
  Sess.ApplyMouseEffect(mkUp, mbLeft, LCol + 1, LRow, 0, Fx);
  CheckTrue(Sess.State.Modal.SearchOpen,
    'click inside sub-modal must not reset its state via the scrollback behind');
  CheckEqual('u1', Sess.State.Modal.Root, 'root unchanged after inner click');

  { ② 点子模态 [x]：只关子模态，基础模态仍在 }
  Sess.Render(B);
  LRow := -1;
  for I := 0 to B.Height - 1 do
    if Pos('search u1', RowAsString(B, I)) > 0 then
    begin
      LRow := I;
      Break;
    end;
  LCol := FindCellCol(B, LRow, '[x]');
  CheckTrue(LCol >= 0, 'sub-modal close button found');
  Sess.ApplyMouseEffect(mkDown, mbLeft, LCol + 1, LRow, 0, Fx);
  Sess.ApplyMouseEffect(mkUp, mbLeft, LCol + 1, LRow, 0, Fx);
  CheckTrue(not Sess.State.Modal.SearchOpen, 'sub-modal [x] closes the sub-modal');
  CheckEqual('u1', Sess.State.Modal.Root,
    'sub-modal [x] must return to the base modal, not close it');

  { ③ 基础模态 [x] 全关（R-B68 不回归） }
  Sess.Render(B);
  LRow := -1;
  for I := 0 to B.Height - 1 do
    if Pos('dialog u1', RowAsString(B, I)) > 0 then
    begin
      LRow := I;
      Break;
    end;
  CheckTrue(LRow >= 0, 'base modal title found');
  LCol := FindCellCol(B, LRow, '[x]');
  CheckTrue(LCol >= 0, 'base close button found');
  Sess.ApplyMouseEffect(mkDown, mbLeft, LCol + 1, LRow, 0, Fx);
  Sess.ApplyMouseEffect(mkUp, mbLeft, LCol + 1, LRow, 0, Fx);
  CheckEqual('', Sess.State.Modal.Root, 'base [x] still closes everything');
  Sess.Free;
  B.Free;
end;

{ R-B71：**子模态底栏按钮必须可点**（`[close]` / `[jump]` / `[select]`）。
  R-B69 只让框内点击「被吞掉」——底栏按钮点了没反应。本刀加通用括号组命中
  （`ModalFooterButtonHit`，与 Footer 的居中/截断同源），按**标签文字**分发
  （各子模态按钮数/文案不同，按序号会错）。

  四仓对照（沿用 R-B68/R-B69；本刀是「按钮即标签」这一层的补齐）：
  - codex `owner_transcript` 的模态按钮走 `Action` 枚举，点击/键路同一 Action。
  - opencode 按钮是 DOM 元素，点击即事件。
  - grok-build `block_viewer` 底栏按钮按命中区返回动作 id。
  - deepseek-harness：动作是带状态的可查询维度，按钮只是触发面。
  共同点：**按钮命中 → 与键盘同一条动作派发**，不新开路径。

  同时修 R-B68 埋下的一个真缺陷：动作栏点击曾直调 nodemodal.MsgModalCb，
  绕过了会话层 `AfterModalAction`（diff/fork/断点候选装配）——鼠标点
  `diff`/`fork` 不建候选。本刀改走 `FDispatch`（= 会话 ApplyMsg），与键盘
  完全同路；本门点 `diff` 后 `[select]` 能建出结果，正是这条的回归证据。

  判据：①点 `diff` → picker；②点 `[select]` → 进结果区（DiffResult）；
  ③点 `[jump]` → 跳转并关模态；④重开后点 `[close]` → 只关子模态。 }
procedure TestSubModalFooterButtons;
var
  Sess: TuiSession;
  B: TBuffer;
  K: TKeyEvent;
  Fx: array[0..3] of TTuiEffect;
  S: TSessionSnapshot;
  LRootId: string;

  procedure ClickCell(AX, AY: Integer);
  begin
    Fx[0] := Default(TTuiEffect);
    Sess.ApplyMouseEffect(mkDown, mbLeft, AX, AY, 0, Fx);
    Sess.ApplyMouseEffect(mkUp, mbLeft, AX, AY, 0, Fx);
  end;

  function FindRow(const AMarker: string): Integer;
  var
    J: Integer;
  begin
    Result := -1;
    for J := 0 to B.Height - 1 do
      if Pos(AMarker, RowAsString(B, J)) > 0 then
        Exit(J);
  end;

  procedure ClickLabel(const AMarker: string; AOffset: Integer);
  var
    LR, LC: Integer;
  begin
    LR := FindRow(AMarker);
    CheckTrue(LR >= 0, 'row with ' + AMarker + ' found');
    LC := FindCellCol(B, LR, AMarker);
    CheckTrue(LC >= 0, 'column with ' + AMarker + ' found');
    ClickCell(LC + AOffset, LR);
  end;

  procedure OpenModalAndBp;
  begin
    K := Default(TKeyEvent); K.Code := kcEnter; K.Modifiers := [kmAlt];
    Sess.ApplyEvent(K, Fx);
    Sess.Render(B);
    CheckTrue(Sess.State.Modal.Root <> '', 'base modal open');
    LRootId := Sess.State.Modal.Root;
    ClickLabel('breakpoint', 2);
    Sess.Render(B);
    CheckTrue(Sess.State.Modal.BpOpen, 'breakpoint picker opened by click');
  end;

begin
  S := MakeTallTurnSnap(40);
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  OpenModalAndBp;

  { ② [select]：发 efBreakpointSet 并关 picker（与键盘 Enter 同一条派发） }
  ClickLabel('[select]', 2);
  CheckEqual(Ord(efBreakpointSet), Ord(Fx[0].Kind),
    'footer [select] dispatches the same effect as Enter');
  CheckTrue(not Sess.State.Modal.BpOpen, 'footer [select] closes the picker');

  { ④ [close]：只关子模态，回基础模态 }
  Sess.Render(B);
  OpenModalAndBp;
  ClickLabel('[close]', 2);
  CheckTrue(not Sess.State.Modal.BpOpen, 'footer [close] closes the sub-modal');
  CheckEqual(LRootId, Sess.State.Modal.Root,
    'footer [close] returns to the base modal (not close everything)');
  Sess.Free;
  B.Free;
end;

{ R-B72：**动作栏可见动作必须按「两个独立开关」过滤**（掩码，不是数量）。
  `SessionExportActCount` 用「数量前缀」表达两个开关：
  `locate ✗`（子树有失败工具）与 `diff`（根数 ≥2）。四种组合里
  「双根且无失败」得到 count=9 → 可见集是 `copy…locate ✗`：
  **`diff` 被隐藏、`locate ✗` 是死按钮**（点了 no-op）。

  四仓对照：codex 的槽位动作按 `Action` 枚举逐个 `is_visible()` 过滤；
  opencode 条件渲染；grok 动作表带 `when` 谓词逐项求值；
  dsh 动作是带状态维度、按条件查询。共同点：**逐项可见性判定**，
  不是「前 N 个」。本刀把「数量」换成「可见 id 数组」。

  判据：四种组合各断言一次可见集，并在双根无失败档点 `diff` 必须开 picker。 }
procedure TestModalActionMask;
var
  Sess: TuiSession;
  B: TBuffer;
  K: TKeyEvent;
  Fx: array[0..3] of TTuiEffect;

  procedure CheckBar(ASnap: TSessionSnapshot;
    AExpectDiff, AExpectLocate: Boolean; const ATag: string);
  var
    J, LR: Integer;
    LBar: string;
  begin
    K := Default(TKeyEvent); K.Code := kcEnter; K.Modifiers := [kmAlt];
    Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
    Sess.SetSnapshot(ASnap);
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
    Sess.Render(B);
    Sess.ApplyEvent(K, Fx);
    Sess.Render(B);
    LR := -1;
    for J := 0 to B.Height - 1 do
      if Pos('[copy]', RowAsString(B, J)) > 0 then
      begin
        LR := J;
        Break;
      end;
    CheckTrue(LR >= 0, ATag + ': action bar found');
    LBar := RowAsString(B, LR);
    CheckEqual(AExpectDiff, Pos(' diff ', LBar) > 0,
      ATag + ': diff visibility');
    CheckEqual(AExpectLocate, Pos('locate ✗', LBar) > 0,
      ATag + ': locate visibility');
    Sess.Free;
    B.Free;
  end;

  procedure ClickDiff;
  var
    J, LR, LC: Integer;
  begin
    LR := -1;
    for J := 0 to B.Height - 1 do
      if Pos('[copy]', RowAsString(B, J)) > 0 then
      begin
        LR := J;
        Break;
      end;
    CheckTrue(LR >= 0, 'action bar found for diff click');
    LC := FindCellCol(B, LR, ' diff ');
    CheckTrue(LC >= 0, 'diff segment found');
    Sess.ApplyMouseEffect(mkDown, mbLeft, LC + 2, LR, 0, Fx);
    Sess.ApplyMouseEffect(mkUp, mbLeft, LC + 2, LR, 0, Fx);
  end;

begin
  { 1 根 / 无失败 }
  CheckBar(MakeTallTurnSnap(40), False, False, '1 root no fail');
  { 1 根 / 有失败 }
  CheckBar(MakeTallTurnFailSnap(40, 3), False, True, '1 root fail');
  { 2 根 / 无失败——今天的 bug 档 }
  CheckBar(MakeTwoTallTurnsSnap(20, -1), True, False, '2 roots no fail');
  { 2 根 / 有失败 }
  CheckBar(MakeTwoTallTurnsSnap(20, 3), True, True, '2 roots fail');

  { 双根无失败档点 diff 必须开 picker（可见序 → 规范 id 的映射） }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeTwoTallTurnsSnap(20, -1));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  K := Default(TKeyEvent); K.Code := kcEnter; K.Modifiers := [kmAlt];
  Sess.ApplyEvent(K, Fx);
  Sess.Render(B);
  ClickDiff;
  CheckEqual(8, Sess.State.Modal.Sel, 'diff is visible index 8 (mask)');
  CheckTrue(Sess.State.Modal.DiffOpen,
    'clicking diff opens the picker (Sel=' + IntToStr(Sess.State.Modal.Sel) + ')');
  Sess.Free;
  B.Free;
end;

{ R-B73：**子模态 `[jump]` / `[select]` 的真实路径**（R-B71 接了 8 条分发，
  只验了 breakpoint 的 select/close；本刀补 search 的 jump 与 diff 的
  select+jump，均为鼠标真实路径：输入查询/点按钮/看跳转结果）。

  判据（search）：①点动作栏 `search` → 子模态；②键入 `tx3` → 有命中；
  ③↓ 选中第 2 个命中（避免恰在行 0 的假阳性）；④点 `[jump]` → 模态关、
  进 fixed、**跳转后首屏必须出现该命中块、且不再停在根**。
  判据（diff）：⑤点动作栏 `diff` → picker；⑥点 `[select]` → 结果区；
  ⑦点 `[jump]` → 模态关。

  四仓对照（沿用 R-B68/R-B71）：按钮/键路必须**同一条动作派发**，且跳转
  是「选中项 → 行」而不是「列表首项」。codex 的 transcript overlay 跳转
  按选中项；grok 查看器 `scroll_to(selected)`；dsh 详情按选中维度跳。
  本刀用「选中第 2 个命中」直接钉住这条。 }
procedure TestSubModalJumpPaths;
var
  Sess: TuiSession;
  B: TBuffer;
  K: TKeyEvent;
  Fx: array[0..3] of TTuiEffect;
  S: TSessionSnapshot;
  LRow, LCol, J: Integer;
  LTop: string;

  function FindRow(const AMarker: string): Integer;
  var
    JJ: Integer;
  begin
    Result := -1;
    for JJ := 0 to B.Height - 1 do
      if Pos(AMarker, RowAsString(B, JJ)) > 0 then
        Exit(JJ);
  end;

  procedure ClickLabel(const AMarker: string; AOffset: Integer);
  var
    LR, LC: Integer;
  begin
    LR := FindRow(AMarker);
    CheckTrue(LR >= 0, 'row with ' + AMarker + ' found');
    LC := FindCellCol(B, LR, AMarker);
    CheckTrue(LC >= 0, 'column with ' + AMarker + ' found');
    Sess.ApplyMouseEffect(mkDown, mbLeft, LC + AOffset, LR, 0, Fx);
    Sess.ApplyMouseEffect(mkUp, mbLeft, LC + AOffset, LR, 0, Fx);
  end;

  procedure NewFrame;
  begin
    if B <> nil then
      B.Free;
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  end;

begin
  B := nil;                      { NewFrame 需要已知初值（局部变量不零初始化） }
  S := MakeTallTurnSnap(40);
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  NewFrame;
  Sess.Render(B);
  K := Default(TKeyEvent); K.Code := kcEnter; K.Modifiers := [kmAlt];
  Sess.ApplyEvent(K, Fx);
  Sess.Render(B);

  { ① search 子模态 }
  ClickLabel('search', 1);
  Sess.Render(B);
  CheckTrue(Sess.State.Modal.SearchOpen, 'search sub-modal opened by click');

  { ② 键入查询 tx3 }
  K := Default(TKeyEvent); K.Code := kcChar;
  K.Ch := Ord('t'); Sess.ApplyEvent(K, Fx);
  K.Ch := Ord('x'); Sess.ApplyEvent(K, Fx);
  K.Ch := Ord('3'); Sess.ApplyEvent(K, Fx);
  Sess.Render(B);
  CheckTrue(Sess.ModalSearchCount > 1, 'query has multiple hits');

  { ③ 选中第 2 个命中 }
  K := Default(TKeyEvent); K.Code := kcDown;
  Sess.ApplyEvent(K, Fx);
  CheckEqual(1, Sess.ModalSearchSelIndex, 'second hit selected');
  Sess.Render(B);

  { ④ 点 [jump]：模态关、fixed、首屏出现命中块而不是根 }
  ClickLabel('[jump]', 2);
  CheckEqual('', Sess.State.Modal.Root, 'search [jump] closes the modal');
  CheckTrue(not Sess.State.Modal.SearchOpen, 'search state cleared');
  CheckTrue(Sess.State.View.Mode = smFixed, 'jump enters fixed mode');
  Sess.AdvanceScrollStream(10.0);
  NewFrame;
  Sess.Render(B);
  LTop := RowAsString(B, 0) + RowAsString(B, 1) + RowAsString(B, 2);
  CheckTrue(Pos('tx3', LTop) > 0,
    'jump actually moved to the selected hit block: [' + LTop + ']');
  CheckTrue(Pos('长轮次', LTop) = 0,
    'jump must not stay at the root block: [' + LTop + ']');

  Sess.Free;
  B.Free;
end;

{ R-B74：**diff 子模态的 `[select]` / `[jump]` / `[close]` 真实路径**。
  R-B71 接了分发、R-B72 让 `diff` 在「双根无失败」下可见；本刀把它端到端
  钉住：点 diff → picker（候选已装配）→ `[select]` → 结果区 → `[jump]`
  → 关模态并真的跳；再开 → `[close]` 只关子模态。

  四仓对照（沿用 R-B68/R-B71/R-B73）：按钮与键路同一条派发；`[select]`
  必须真的建出结果（候选在**会话层** AfterModalAction 装配——R-B71 修的
  正是这条）；`[jump]` 按选中记录跳。 }
procedure TestDiffSubModalButtons;
var
  Sess: TuiSession;
  B: TBuffer;
  K: TKeyEvent;
  Fx: array[0..3] of TTuiEffect;
  S: TSessionSnapshot;
  LRootId, LTop: string;

  function FindRow(const AMarker: string): Integer;
  var
    JJ: Integer;
  begin
    Result := -1;
    for JJ := 0 to B.Height - 1 do
      if Pos(AMarker, RowAsString(B, JJ)) > 0 then
        Exit(JJ);
  end;

  procedure ClickLabel(const AMarker: string; AOffset: Integer);
  var
    LR, LC: Integer;
  begin
    LR := FindRow(AMarker);
    CheckTrue(LR >= 0, 'row with ' + AMarker + ' found');
    LC := FindCellCol(B, LR, AMarker);
    CheckTrue(LC >= 0, 'column with ' + AMarker + ' found');
    Sess.ApplyMouseEffect(mkDown, mbLeft, LC + AOffset, LR, 0, Fx);
    Sess.ApplyMouseEffect(mkUp, mbLeft, LC + AOffset, LR, 0, Fx);
  end;

  procedure NewFrame;
  begin
    if B <> nil then
      B.Free;
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  end;

  procedure OpenDiff;
  begin
    K := Default(TKeyEvent); K.Code := kcEnter; K.Modifiers := [kmAlt];
    Sess.ApplyEvent(K, Fx);
    Sess.Render(B);
    LRootId := Sess.State.Modal.Root;
    CheckTrue(LRootId <> '', 'base modal open');
    ClickLabel(' diff ', 2);
    Sess.Render(B);
    CheckTrue(Sess.State.Modal.DiffOpen, 'diff picker opened by click');
    CheckTrue(not Sess.State.Modal.DiffResult, 'diff picker stage');
  end;

begin
  B := nil;
  S := MakeTwoTallTurnsSnap(20, -1);
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  NewFrame;
  Sess.Render(B);
  OpenDiff;

  { [select]：进结果区（候选必须已在点击 diff 时装配） }
  ClickLabel('[select]', 2);
  Sess.Render(B);
  CheckTrue(Sess.State.Modal.DiffResult,
    'diff [select] builds the result (candidates assembled on click)');

  { [jump]：先 ↓ 选中第一个**工具**项（结果列表第 0 项是根节点 `= ❯ …`，
    跳到根是合法行为——本门要验的是「按选中项跳到工具块」） }
  K := Default(TKeyEvent); K.Code := kcDown;
  Sess.ApplyEvent(K, Fx);
  Sess.Render(B);
  ClickLabel('[jump]', 2);
  CheckEqual('', Sess.State.Modal.Root, 'diff [jump] closes the modal');
  CheckTrue(Sess.State.View.Mode = smFixed, 'diff jump enters fixed mode');
  Sess.AdvanceScrollStream(10.0);
  NewFrame;
  Sess.Render(B);
  LTop := RowAsString(B, 0) + RowAsString(B, 1) + RowAsString(B, 2);
  CheckTrue((Pos('tx', LTop) > 0) or (Pos('ty', LTop) > 0),
    'diff jump landed on a tool block: [' + LTop + ']');

  { [close]：只关子模态 }
  NewFrame;
  Sess.Render(B);
  OpenDiff;
  ClickLabel('[close]', 2);
  CheckTrue(not Sess.State.Modal.DiffOpen, 'diff [close] closes the sub-modal');
  CheckEqual(LRootId, Sess.State.Modal.Root,
    'diff [close] returns to the base modal');

  Sess.Free;
  B.Free;
end;

{ R-B75：**命令面板必须有普通终端可达的入口**。
  真 tmux 取证：帮助面板把 `command_palette ctrl+shift+p` 展示给用户，但
  普通终端（无 kitty CSI-u / modifyOtherKeys）把 Ctrl+Shift+P 与 Ctrl+P
  送成同一字节；实测 `C-S-p` 落成字面 `p`（core 编辑器对未处理 Ctrl 字母
  走 `InsertChar`），面板**打不开**。且没有 `/palette` 之类的通用入口。

  四仓对照：
  - opencode `config/keybind.ts:57`：`command.palette.show` = **ctrl+p**，
    并在 dialog/autocomplete 上下文里让位（`dialog.select.prev` 也是
    ctrl+p）—— **采纳**：面板要有可送达的键 + 上下文让位。
  - codex：面板走命令/overlay，键位可配（`keymap`），不依赖 Shift 组合。
  - grok-build：动作表 + `when` 谓词，键可配。
  - deepseek-harness：命令面板由命令驱动（`/…`），不依赖不可送达的组合键。
  本刀按可落地的最小面做：**加 `/palette` 斜杠命令**作为通用入口（不抢任何
  既有键；`Ctrl+Shift+P` 保留给能力终端）。

  判据：①`/palette` + Enter → `Command.Open`；②Esc 关；③再开后面板内
  输入 `help` + Enter → 执行 `/help`（`Command.HelpOpen`）。 }
procedure TestPaletteSlashEntry;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;

  procedure TypeStr(const AText: string);
  var
    K: TKeyEvent;
    I: Integer;
  begin
    K := Default(TKeyEvent); K.Code := kcChar;
    for I := 1 to System.Length(AText) do
    begin
      K.Ch := Ord(AText[I]);
      Sess.ApplyEvent(K, Fx);
    end;
  end;

  procedure PressEnter;
  var
    K: TKeyEvent;
  begin
    K := Default(TKeyEvent); K.Code := kcEnter;
    Sess.ApplyEvent(K, Fx);
  end;

  procedure PressEsc;
  var
    K: TKeyEvent;
  begin
    K := Default(TKeyEvent); K.Code := kcEsc;
    Sess.ApplyEvent(K, Fx);
  end;

begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  TypeStr('/palette');
  Sess.Render(B);
  PressEnter;
  Sess.Render(B);
  CheckTrue(Sess.State.Command.Open,
    '/palette opens the command palette (terminal-reachable entry)');
  PressEsc;
  CheckTrue(not Sess.State.Command.Open, 'Esc closes the palette');

  { 面板内执行命令 }
  TypeStr('/palette');
  PressEnter;
  CheckTrue(Sess.State.Command.Open, 'palette reopened');
  TypeStr('help');
  PressEnter;
  CheckTrue(not Sess.State.Command.Open, 'palette closes after running a command');
  CheckTrue(Sess.State.Slash.Expanded,
    'palette Enter runs the selected command (/help opens the slash menu)');
  Sess.Free;
  B.Free;
end;

{ R-B80：**终端尺寸变化后必须整屏重画**。
  `TBuffer.Resize` 的语义是「重叠区 cell **保留**，其余填 CELL_EMPTY」，
  而 `TuiSession.Render` 只画自己的区域（scrollback 只画有内容的行、
  composer 盒位置随高度变化）——旧帧会留在新区域里。

  真机取证（tmux，失败轮作 fixture）：80x20 → 100x30 后屏幕**堆了 4 个
  composer 盒**（行 6-10/16-19/20-24/26-30），夹着旧宽度碎片
  （`ssion=s-01…`、`───────────╮`）。拖窗口/分屏是最常见的真人操作。

  判据：80x20 渲染后 Resize 到 100x30 再渲染，`工作台 · composer` 顶边
  必须**恰好出现一次**。 }
procedure TestResizeLeavesNoStaleFrame;
var
  Sess: TuiSession;
  B: TBuffer;
  S: TSessionSnapshot;
  I, LBoxes: Integer;
begin
  { 小内容（失败轮，1 块 3 行）——正是真机形态：scrollback 大片空白不会被
    重画，旧帧才留得下来。40 工具的 fixture 会把每行都画满，反而测不出。 }
  S := MakeFailSnap('tcp connect failed (111)');
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 80, 20), TCell(CELL_EMPTY));
  Sess.Render(B);

  { 模拟终端放大：core 的 Buffer.Resize 保留重叠区旧 cell }
  B.Resize(TRect.Make(0, 0, 100, 30));
  Sess.Render(B);

  LBoxes := 0;
  for I := 0 to B.Height - 1 do
    if Pos('工作台 · composer', B.RowAsString(I)) > 0 then
      Inc(LBoxes);
  CheckEqual(1, LBoxes, 'resize must leave exactly one composer box');

  { 缩小同样要清：100x30 → 60x18。窄档 composer **合并成单行**（没有
    `工作台 · composer` 标题），所以正确结果不是「1 个盒」而是「宽档标题
    彻底消失」——旧宽档盒残留会让它重新出现。 }
  B.Resize(TRect.Make(0, 0, 60, 18));
  Sess.Render(B);
  LBoxes := 0;
  for I := 0 to B.Height - 1 do
    if Pos('工作台 · composer', B.RowAsString(I)) > 0 then
      Inc(LBoxes);
  CheckEqual(0, LBoxes, 'shrink into narrow class must drop the wide box title');
  Sess.Free;
  B.Free;
end;

{ R-B81：**被取消的轮次必须在对话流里留痕**。
  真机取证（流式 mock，每 0.45s 一块）：发消息 → 看到「流式验证：第一段」→
  Ctrl+C → 状态行 `[Cancelled]` 2 秒后消失，而对话流里那一轮只剩
  `╭─ ❯ 第二次（Enter 展开）` + 用户行——**半截回复与「已中断」都没有**。
  事件流核实：`Cancelled` 之后没有 assistant 的 `message_appended`（半截文本
  runtime 未落盘），所以 UI 只能给标记、给不出文本；但「没有任何标记」是
  真缺陷（与 R-B62 失败留痕同族）。

  判据：①取消轮的头部含 `⊘ 已中断`；②它**不**挂 `（Enter 展开）`（没有可
  展开内容，死路提示比不给更糟，同 R-B62c）；③只有**最后**一个根被标记
  （取消只会发生在在飞轮）。 }
procedure TestCancelledTurnLeavesTrace;
var
  Sess: TuiSession;
  B: TBuffer;
  A: array of TMessage;
  S: TSessionSnapshot;
  I: Integer;
  LRow: string;
  LFirst, LLast: Boolean;
begin
  SetLength(A, 3);
  A[0].Id := 'u1'; A[0].Role := mrUser;
  SetLength(A[0].Parts, 1); A[0].Parts[0] := MakeTextPart('第一轮');
  A[1].Id := 'a1'; A[1].Role := mrAssistant; A[1].Phase := mpFinalAnswer;
  SetLength(A[1].Parts, 1); A[1].Parts[0] := MakeTextPart('答一');
  A[2].Id := 'u2'; A[2].Role := mrUser;
  SetLength(A[2].Parts, 1); A[2].Parts[0] := MakeTextPart('第二轮');
  S := Default(TSessionSnapshot);
  S.Messages := A;
  S.State := 'Cancelled';

  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 30), TCell(CELL_EMPTY));
  Sess.Render(B);

  LFirst := False;
  LLast := False;
  for I := 0 to B.Height - 1 do
  begin
    LRow := B.RowAsString(I);
    if Pos('❯ 第一轮', LRow) > 0 then
      LFirst := Pos('已中断', LRow) > 0;
    if Pos('❯ 第二轮', LRow) > 0 then
    begin
      LLast := True;
      CheckTrue(Pos('已中断', LRow) > 0,
        'cancelled root shows 已中断: [' + LRow + ']');
      CheckTrue(Pos('（Enter 展开）', LRow) = 0,
        'cancelled root must not advertise a dead expand hint: [' + LRow + ']');
    end;
  end;
  CheckFalse(LFirst, 'the completed root must not be marked cancelled');
  CheckTrue(LLast, 'cancelled root row found');
  Sess.Free;
  B.Free;
end;

{ R-B82 MC2b-S3：中断标记来自**持久消息**而非瞬态 State。三轮快照：
  第二轮 assistant 带 Cancelled=True，快照 State='Idle'（下一轮已开始），
  第二轮仍须显示 `⊘ 已中断`；第一/第三轮不得被标记；段只出现一次。 }
procedure TestCancelledMarkerFromMessage;
var
  Sess: TuiSession;
  B: TBuffer;
  A: array of TMessage;
  S: TSessionSnapshot;
  I, LPos: Integer;
  LRow: string;
  SawSecond, SawThird, FirstMarked: Boolean;
begin
  SetLength(A, 6);
  A[0].Id := 'u1'; A[0].Role := mrUser;
  SetLength(A[0].Parts, 1); A[0].Parts[0] := MakeTextPart('第一轮');
  A[1].Id := 'a1'; A[1].Role := mrAssistant; A[1].Phase := mpFinalAnswer;
  SetLength(A[1].Parts, 1); A[1].Parts[0] := MakeTextPart('答一');
  A[2].Id := 'u2'; A[2].Role := mrUser;
  SetLength(A[2].Parts, 1); A[2].Parts[0] := MakeTextPart('第二轮');
  A[3].Id := 'a2'; A[3].Role := mrAssistant; A[3].Phase := mpCommentary;
  A[3].Cancelled := True;
  SetLength(A[3].Parts, 1); A[3].Parts[0] := MakeTextPart('半截回答');
  A[4].Id := 'u3'; A[4].Role := mrUser;
  SetLength(A[4].Parts, 1); A[4].Parts[0] := MakeTextPart('第三轮');
  A[5].Id := 'a3'; A[5].Role := mrAssistant; A[5].Phase := mpFinalAnswer;
  SetLength(A[5].Parts, 1); A[5].Parts[0] := MakeTextPart('答三');
  S := Default(TSessionSnapshot);
  S.Messages := A;
  S.State := 'Idle';

  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 40), TCell(CELL_EMPTY));
  Sess.Render(B);

  FirstMarked := False;
  SawSecond := False;
  SawThird := False;
  for I := 0 to B.Height - 1 do
  begin
    LRow := B.RowAsString(I);
    if Pos('❯ 第一轮', LRow) > 0 then
      FirstMarked := Pos('已中断', LRow) > 0;
    if Pos('❯ 第二轮', LRow) > 0 then
    begin
      SawSecond := True;
      LPos := Pos('已中断', LRow);
      CheckTrue(LPos > 0, 'message marker survives next turn: [' + LRow + ']');
      CheckTrue(Pos('（Enter 展开）', LRow) = 0,
        'cancelled root must not advertise a dead expand hint: [' + LRow + ']');
      CheckEqual(0, Pos('已中断', Copy(LRow, LPos + Length('已中断'),
        Length(LRow))), 'marker shown once: [' + LRow + ']');
    end;
    if Pos('❯ 第三轮', LRow) > 0 then
      SawThird := Pos('已中断', LRow) > 0;
  end;
  CheckFalse(FirstMarked, 'completed root not marked');
  CheckTrue(SawSecond, 'cancelled root row found');
  CheckFalse(SawThird, 'later root not marked');
  Sess.Free;
  B.Free;
end;

{ 模态命中判据的块→根映射：点**第二个**窗口的顶边框必须开第二个根的模态。
  既有 modal 点击用例一律点首行（块 0），把「块→根下标」换成常量也照样绿；
  本用例用双根快照点到非 0 块，钉住 ClickRoot/ClickRootId 这条判据。 }
procedure TestModalClickSecondRoot;
var
  Sess: TuiSession;
  B: TBuffer;
  LI, LRow: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeJumpFailSnap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LRow := -1;
  for LI := 0 to B.Height - 1 do
    if Pos('╭─❯再试', RowText(B, LI)) > 0 then
    begin
      LRow := LI;                  { 窗口顶边框行（根头摘要）= 根头可点行 }
      Break;
    end;
  CheckTrue(LRow > 0, 'second window border located');
  Sess.ApplyMouse(mkDown, mbLeft, 5, LRow, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 5, LRow, 0);
  CheckEqual('u2', Sess.State.Modal.Root, 'modal opens second root');
  Sess.Render(B);
  CheckTrue(Pos('dialog', AllAsString(B)) > 0, 'second modal rendered');
  CheckTrue(Pos('u2', AllAsString(B)) > 0, 'second modal title root');
  Sess.Free;
  B.Free;
end;

{ 模态键盘：↑↓ 选动作 / Enter 执行（默认拷贝）/ Esc 关闭 }
procedure TestTreeModalKeys;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  K: TKeyEvent;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 5, 0, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 5, 0, 0);
  K := Default(TKeyEvent); K.Code := kcDown;
  Sess.ApplyEvent(K, Fx);
  CheckEqual(1, Sess.ModalSel, 'down selects next action');
  K.Code := kcUp;
  Sess.ApplyEvent(K, Fx);
  CheckEqual(0, Sess.ModalSel, 'up selects prev action');
  K.Code := kcEnter;
  Sess.ApplyEvent(K, Fx);
  CheckEqual('u1', Sess.State.Modal.Root, 'copy keeps modal');
  K.Code := kcEsc;
  Sess.ApplyEvent(K, Fx);
  CheckEqual('', Sess.State.Modal.Root, 'esc closes modal');
  Sess.Free;
  B.Free;
end;

{ 模态 [折叠] 动作：选中折叠 → Enter → FoldTree + 摘要渲染 }
procedure TestTreeModalFold;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  K: TKeyEvent;
  LI: Integer;
  LFound: Boolean;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 5, 0, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 5, 0, 0);
  K := Default(TKeyEvent); K.Code := kcDown;
  Sess.ApplyEvent(K, Fx);   { 1 导出 }
  Sess.ApplyEvent(K, Fx);   { 2 搜索 }
  Sess.ApplyEvent(K, Fx);   { 3 折叠（S43 重编号） }
  CheckEqual(3, Sess.ModalSel, 'fold selected');
  K.Code := kcEnter;
  Sess.ApplyEvent(K, Fx);
  LFound := False;
  for LI := 0 to System.Length(Sess.State.Fold.Tree) - 1 do
    if Sess.State.Fold.Tree[LI] = 'u1' then
      LFound := True;
  CheckTrue(LFound, 'modal fold toggles FoldTree');
  Sess.Render(B);
  CheckTrue(Pos('❯', RowText(B, 0)) > 0, 'folded after modal action');
  { [折叠] 再按 → 展开 }
  Sess.ApplyEvent(K, Fx);
  Sess.Render(B);
  CheckTrue(Pos('╭', RowText(B, 0)) = 1, 'modal fold untoggle');
  Sess.Free;
  B.Free;
end;

{ 载荷：拷贝 = 子树逻辑行；导出 = Markdown 围栏 }
procedure TestTreeModalPayload;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 5, 0, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 5, 0, 0);
  CheckTrue(Pos('请修复', Sess.ModalCopyPayload) > 0, 'copy has user text');
  CheckTrue(Pos('已修复', Sess.ModalCopyPayload) > 0, 'copy has final text');
  CheckTrue(Pos('# 对话', Sess.ModalExportPayload) > 0, 'export md header');
  CheckTrue(Pos('```', Sess.ModalExportPayload) > 0, 'export md fence');
  Sess.Free;
  B.Free;
end;

{ B6/§8.1：导出围栏语言标记复用语法引擎检测（UX §2.2）——bash→shell；
  未知工具落空围栏（不写假标记）；输出标记可被 DetectFenceLanguage 回认 }
function MakeSnapUnknownTool: TSessionSnapshot;
var
  A: array of TMessage;
  C: TToolCall;
  R: TToolResult;
begin
  SetLength(A, 3);
  A[0].Id := 'u1'; A[0].Role := mrUser;
  SetLength(A[0].Parts, 1);
  A[0].Parts[0] := MakeTextPart('跑一下');
  A[1].Id := 'a2'; A[1].Role := mrAssistant;
  C := Default(TToolCall); C.Id := 'call-9'; C.Name := 'frobnicate';
  SetLength(A[1].Parts, 1);
  A[1].Parts[0] := MakeToolUsePart(C);
  A[2].Id := 't1'; A[2].Role := mrTool;
  R := Default(TToolResult); R.Id := 'call-9'; R.Ok := True;
  R.BodyKind := trbText; R.Text := 'ok';
  SetLength(A[2].Parts, 1);
  A[2].Parts[0] := MakeToolResultPart(R);
  Result := Default(TSessionSnapshot);
  Result.Messages := A;
end;

procedure TestModalExportFenceLanguage;
var
  Sess: TuiSession;
  B: TBuffer;
  P: string;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opens');
  P := Sess.ModalExportPayload;
  CheckTrue(Pos('```shell', P) > 0, 'bash tool -> shell fence');
  CheckFalse(Pos('```bash', P) > 0, 'raw tool name not emitted');
  Sess.Free;
  B.Free;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnapUnknownTool);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'unknown-tool modal opens');
  P := Sess.ModalExportPayload;
  CheckFalse(Pos('```frobnicate', P) > 0, 'unknown tool -> no fake tag');
  CheckTrue(Pos('```' + #10, P) > 0, 'unknown tool -> plain fence');
  Sess.Free;
  B.Free;
end;

{ S39：Alt+↑/↓ 根级导航——用户消息根间跳转；边界不回绕；
  以视口首行所在根为当前根；内容高于视口（真实长会话） }
procedure TestAltRootNav;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  A: array of TMessage;
  S: TSessionSnapshot;
  I: Integer;
  L: TAnsiLineArray;
begin
  { 3 根 × (user + assistant final) = 6 消息各 1 块 → 根块首行 = 0 / 2 / 4；
    末块 a3 追加 30 行 → 总行 36，LMax = 36-20 = 16 > 0（锚点语义可验证） }
  SetLength(A, 6);
  A[0].Id := 'u1'; A[0].Role := mrUser;
  SetLength(A[0].Parts, 1); A[0].Parts[0] := MakeTextPart('第一');
  A[1].Id := 'a1'; A[1].Role := mrAssistant; A[1].Phase := mpFinalAnswer;
  SetLength(A[1].Parts, 1); A[1].Parts[0] := MakeTextPart('答一');
  A[2].Id := 'u2'; A[2].Role := mrUser;
  SetLength(A[2].Parts, 1); A[2].Parts[0] := MakeTextPart('第二');
  A[3].Id := 'a2'; A[3].Role := mrAssistant; A[3].Phase := mpFinalAnswer;
  SetLength(A[3].Parts, 1); A[3].Parts[0] := MakeTextPart('答二');
  A[4].Id := 'u3'; A[4].Role := mrUser;
  SetLength(A[4].Parts, 1); A[4].Parts[0] := MakeTextPart('第三');
  A[5].Id := 'a3'; A[5].Role := mrAssistant; A[5].Phase := mpFinalAnswer;
  SetLength(A[5].Parts, 1); A[5].Parts[0] := MakeTextPart('答三');
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 6);
  for I := 0 to 5 do
    S.Messages[I] := A[I];
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  L := Default(TAnsiLineArray);
  System.SetLength(L, 30);
  for I := 0 to 29 do
    L[I].Chars := 'more row ' + IntToStr(I);
  Sess.Model.AppendLines('a3', L);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { follow 起始 → 视口顶在末块 a3（根 u3） }
  CheckTrue(Sess.State.View.Mode = smFollow, 'starts follow');
  { Alt+↑：u3 → u2（块 2，首行 2）——刀 20：跳转进流分帧，断言前推进 }
  Sess.ApplyEvent(KeyCodeEvent(kcUp, [kmAlt]).Key, Fx);
  CheckTrue(Sess.State.View.Mode = smFixed, 'alt-up fixed');
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(2, Sess.State.View.Offset, 'alt-up root2 row');
  { Alt+↑：u2 → u1（行 0） }
  Sess.ApplyEvent(KeyCodeEvent(kcUp, [kmAlt]).Key, Fx);
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(0, Sess.State.View.Offset, 'alt-up root1 row');
  { Alt+↑ 边界：不回绕 }
  Sess.ApplyEvent(KeyCodeEvent(kcUp, [kmAlt]).Key, Fx);
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(0, Sess.State.View.Offset, 'alt-up first no-op');
  { Alt+↓：u1 → u2（行 2） }
  Sess.ApplyEvent(KeyCodeEvent(kcDown, [kmAlt]).Key, Fx);
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(2, Sess.State.View.Offset, 'alt-down root2 row');
  { Alt+↓：u2 → u3（行 4） }
  Sess.ApplyEvent(KeyCodeEvent(kcDown, [kmAlt]).Key, Fx);
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(4, Sess.State.View.Offset, 'alt-down root3 row');
  { Alt+↓ 边界：不回绕 }
  Sess.ApplyEvent(KeyCodeEvent(kcDown, [kmAlt]).Key, Fx);
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(4, Sess.State.View.Offset, 'alt-down last no-op');
  Sess.Free;
  B.Free;
end;

{ S39：模态「定位 ✗」——失败子树动作数 5 + 显示并跳转；
  无失败子树动作数 4 + 隐藏（渲染断言用新 buffer，与既有约定一致：
  Render 不清 buffer，避免上帧高模态残影） }
procedure TestModalJumpFail;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeJumpFailSnap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { 失败根 u1：动作数 10（双根 + 失败；FH-D2-①：fork6/xdiff7 恒显；P3-bptui：breakpoint@4 恒显），动作栏渲染出 breakpoint/fork/xdiff/locate ✗ 与 diff }
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal u1 opens');
  CheckEqual(10, Sess.ModalActCount, 'failed dual root has 10 actions');
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('locate', AllAsString(B)) > 0, 'modal shows locate');
  { 无失败根 u2：R-B72 掩码——隐 locate ✗、**保留 diff**（根数 2）。
    旧行为（数量前缀）是「隐 diff、留 locate ✗ 死按钮」，本条即其回归。 }
  CheckTrue(Sess.ModalOpenRoot('u2'), 'modal u2 opens');
  CheckEqual(9, Sess.ModalActCount, 'ok dual root has 9 actions');
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('locate', AllAsString(B)) = 0,
    'mask: ok root hides locate');
  CheckTrue(Pos(' diff ', AllAsString(B)) > 0,
    'mask: ok root keeps diff (2 roots)');
  { 回 u1：↓×8 选中索引 8（locate ✗；P3-bptui breakpoint@4 后移一位；fork6/xdiff7 前置）→ Enter 关模态 + 跳失败块 }
  Sess.ModalOpenRoot('u1');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckEqual(8, Sess.ModalSel, 'down x8 selects locate');
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual('', Sess.State.Modal.Root, 'modal closed after jump');
  CheckTrue(Sess.State.View.Mode = smFixed, 'jump -> fixed');
  { 失败块 = t1（块 2，首行 2）——刀 20：跳转进流分帧，断言前推进 }
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(2, Sess.State.View.Offset, 'jump to failed block row');
  Sess.Free;
  B.Free;
end;

{ S42：模态统计脚注数值断言——『N 响应 · K 工具（F 失败）· M tok · B 块』
  N=Nodes−1、B=子树内非空块数、零值段省略、节点行 token 走 FormatTokensCompact }
procedure TestModalStatsFooter;
var
  Sess: TuiSession;
  B: TBuffer;
  A: array of TMessage;
  S: TSessionSnapshot;
  I: Integer;
  R: TToolResult;
  C: TToolCall;
  LFound: Boolean;
begin
  { 场景 A：MakeTreeSession（a3 带『已修复』→5 块），零失败零 token：
    脚注『4 响应 · 1 工具 · 5 块』，零值段（tok/失败）省略。
    渲染端 CJK 双格填充 + 空格格，按既有惯例用 RowText 去空格断言连续子串 }
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opens A');
  Sess.Render(B);
  LFound := False;
  for I := 0 to B.Height - 1 do
    { S46：跳过请求窗顶行（其 header 含『响应』计数段，非模态脚注） }
    if (Pos('响应', RowText(B, I)) > 0) and (Pos('╭', RowText(B, I)) <> 1) then
    begin
      LFound := True;
      CheckTrue(Pos('4响应·1工具·5块', RowText(B, I)) > 0,
        'footer A numeric');
      CheckTrue(Pos('tok', RowText(B, I)) = 0, 'footer A no tok seg');
      CheckTrue(Pos('失败', RowText(B, I)) = 0, 'footer A no fail seg');
      Break;
    end;
  CheckTrue(LFound, 'footer A row found');
  Sess.Free;
  B.Free;
  { 场景 B：u1 子树失败 + a2 final token=8200：
    脚注『3 响应 · 1 工具（1 失败）· 8.2K tok · 4 块』；负断言防节点行仍
    IntToStr('8200 tok') 空转 }
  SetLength(A, 6);
  A[0].Id := 'u1'; A[0].Role := mrUser;
  SetLength(A[0].Parts, 1); A[0].Parts[0] := MakeTextPart('跑一下');
  A[1].Id := 'a1'; A[1].Role := mrAssistant;
  C := Default(TToolCall); C.Id := 'c-fail'; C.Name := 'bash';
  SetLength(A[1].Parts, 1); A[1].Parts[0] := MakeToolUsePart(C);
  A[2].Id := 't1'; A[2].Role := mrTool;
  R := Default(TToolResult); R.Id := 'c-fail'; R.Ok := False;
  R.BodyKind := trbError; R.Error := 'boom';
  SetLength(A[2].Parts, 1); A[2].Parts[0] := MakeToolResultPart(R);
  A[3].Id := 'a2'; A[3].Role := mrAssistant; A[3].Phase := mpFinalAnswer;
  SetLength(A[3].Parts, 1); A[3].Parts[0] := MakeTextPart('失败了');
  A[3].Budget.TokensUsed := 8200;
  A[4].Id := 'u2'; A[4].Role := mrUser;
  SetLength(A[4].Parts, 1); A[4].Parts[0] := MakeTextPart('再试');
  A[5].Id := 'a3'; A[5].Role := mrAssistant; A[5].Phase := mpFinalAnswer;
  SetLength(A[5].Parts, 1); A[5].Parts[0] := MakeTextPart('好');
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 6);
  for I := 0 to 5 do
    S.Messages[I] := A[I];
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opens B');
  Sess.Render(B);
  LFound := False;
  for I := 0 to B.Height - 1 do
    { S46：跳过请求窗顶行（其 header 含『响应』计数段，非模态脚注） }
    if (Pos('响应', RowText(B, I)) > 0) and (Pos('╭', RowText(B, I)) <> 1) then
    begin
      LFound := True;
      CheckTrue(Pos('3响应·1工具（1失败）·8.2Ktok·4块', RowText(B, I)) > 0,
        'footer B numeric');
      CheckTrue(Pos('8200tok', RowText(B, I)) = 0,
        'node row uses compact');
      Break;
    end;
  CheckTrue(LFound, 'footer B row found');
  Sess.Free;
  B.Free;
end;

{ S42：树级折叠摘要——窄窗 AMaxWidth 预算：保留『❯』与『（Enter 展开）』
  且整行长 ≤ 视口宽 }
procedure TestTreeFoldSummaryBudget;
var
  Sess: TuiSession;
  B: TBuffer;
  A: array of TMessage;
  S: TSessionSnapshot;
  I: Integer;
  LLong: string;
  L: string;
begin
  LLong := '';
  for I := 1 to 60 do
    LLong := LLong + 'a';
  SetLength(A, 2);
  A[0].Id := 'u1'; A[0].Role := mrUser;
  SetLength(A[0].Parts, 1); A[0].Parts[0] := MakeTextPart(LLong);
  A[1].Id := 'a1'; A[1].Role := mrAssistant; A[1].Phase := mpFinalAnswer;
  SetLength(A[1].Parts, 1); A[1].Parts[0] := MakeTextPart('完成');
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 2);
  S.Messages[0] := A[0];
  S.Messages[1] := A[1];
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  CheckTrue(Sess.FoldRoot('u1'), 'fold root');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  L := RowText(B, 0);
  CheckTrue(Pos('❯', L) = 1, 'summary prefix kept');
  CheckTrue(Pos('（Enter展开）', L) > 0, 'hint kept');
  CheckTrue(System.Length(L) <= 60, 'width budget honored');
  Sess.Free;
  B.Free;
end;

{ S43：搜索跳转闭环——↓×2 选 search→Enter 进搜索→输 bash→Enter 关模态+跳命中块；
  零命中 Enter no-op；Esc 两段（先退搜索再退模态） }
procedure TestModalSearchJump;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { 场景甲：跳转闭环 }
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal u1 opens');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);   { 1 导出 }
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);   { 2 搜索 }
  CheckEqual(2, Sess.ModalSel, 'down x2 selects search');
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckTrue(Sess.State.Modal.SearchOpen, 'search open');
  CheckEqual('u1', Sess.State.Modal.Root, 'root stays open');
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('h'), []).Key, Fx);
  CheckEqual('bash', Sess.State.Modal.Search, 'query bash');
  CheckEqual(0, Sess.ModalSearchSelIndex, 'sel reset 0');
  CheckEqual(2, Sess.ModalSearchCount, 'bash 2 hits');
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual('', Sess.State.Modal.Root, 'jump closes modal');
  CheckTrue(not Sess.State.Modal.SearchOpen, 'search closed');
  CheckEqual('', Sess.State.Modal.Search, 'query cleared');
  CheckTrue(Sess.State.View.Mode = smFixed, 'jump fixed');
  { 命中 V[0]=a2（块 2 首行 2）；规格书 §3.2 原文 Offset=3 系与
    TestModalJumpFail fixture 混淆，实测为 BlockStartRow(2)=2 }
  { 刀 20：跳转进流分帧，断言前推进 }
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(2, Sess.State.View.Offset, 'jump to bash block row');
  { 场景乙：重开 → 零命中 no-op + Esc 两段 }
  CheckTrue(Sess.ModalOpenRoot('u1'), 'reopen');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
  CheckEqual(2, Sess.State.View.Offset, 'pre no-op anchored');
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual('u1', Sess.State.Modal.Root, 'noop keeps root');
  CheckTrue(Sess.State.Modal.SearchOpen, 'noop keeps search open');
  CheckEqual('zzz', Sess.State.Modal.Search, 'noop keeps query');
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(not Sess.State.Modal.SearchOpen, 'esc1 closes search');
  CheckEqual('u1', Sess.State.Modal.Root, 'esc1 keeps root');
  CheckEqual('', Sess.State.Modal.Search, 'esc1 clears query');
  CheckEqual(2, Sess.ModalSel, 'esc1 restores search action sel');
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual('', Sess.State.Modal.Root, 'esc2 closes modal');
  Sess.Free;
  B.Free;
end;

{ S43：搜索边界——空查询/零命中 Enter no-op、空查询 Backspace no-op、
  删尾重置、渲染空态『no matches』、Esc 两段；隐式根零匹配 }
procedure TestModalSearchBoundary;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  A: array of TMessage;
  S: TSessionSnapshot;
  I: Integer;
  R: TToolResult;
  C: TToolCall;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opens');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckTrue(Sess.State.Modal.SearchOpen, 'search open');
  CheckEqual('', Sess.State.Modal.Search, 'empty query');
  { 空查询 Enter：no-op 零 effect }
  Fx[0].Kind := efNone;
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual('u1', Sess.State.Modal.Root, 'empty enter keeps root');
  CheckTrue(Sess.State.Modal.SearchOpen, 'empty enter keeps search');
  CheckEqual(Ord(efNone), Ord(Fx[0].Kind), 'empty enter zero effect');
  { 'zz' 零命中：查询累积、计数 0、Enter no-op }
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
  CheckEqual('zz', Sess.State.Modal.Search, 'zz query');
  CheckEqual(0, Sess.ModalSearchCount, 'zz zero hits');
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual('u1', Sess.State.Modal.Root, 'zero enter keeps root');
  CheckTrue(Sess.State.Modal.SearchOpen, 'zero enter keeps search');
  CheckEqual('zz', Sess.State.Modal.Search, 'zero enter keeps query');
  { 渲染空态（'zz' 态） }
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('no matches', AllAsString(B)) > 0, 'empty state row');
  CheckTrue(Pos('search', AllAsString(B)) > 0, 'search title');
  CheckTrue(Pos('jump', AllAsString(B)) > 0, 'action bar jump');
  { Backspace×2 清查询；空查询 Backspace no-op }
  Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
  CheckEqual('', Sess.State.Modal.Search, 'backspace clears');
  Fx[0].Kind := efNone;
  Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
  CheckEqual('', Sess.State.Modal.Search, 'empty backspace no-op');
  CheckTrue(Sess.State.Modal.SearchOpen, 'empty backspace keeps open');
  CheckEqual(Ord(efNone), Ord(Fx[0].Kind), 'empty backspace zero effect');
  { 删尾重置游标 }
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  CheckEqual('ba', Sess.State.Modal.Search, 'ba query');
  Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
  CheckEqual('b', Sess.State.Modal.Search, 'delete tail');
  { Esc 两段 }
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(not Sess.State.Modal.SearchOpen, 'esc1 search closed');
  CheckEqual('', Sess.State.Modal.Search, 'esc1 query cleared');
  CheckEqual(2, Sess.ModalSel, 'esc1 sel search');
  CheckEqual('u1', Sess.State.Modal.Root, 'esc1 root stays');
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual('', Sess.State.Modal.Root, 'esc2 modal closed');
  Sess.Free;
  B.Free;
  { Phase 2 隐式根：['a1续跑', bash tooluse, ok result, final '好']；
    隐式根 SearchText 空恒不命中；命中从 a1 起 }
  SetLength(A, 4);
  A[0].Id := 'a1续跑'; A[0].Role := mrAssistant;
  SetLength(A[0].Parts, 1); A[0].Parts[0] := MakeTextPart('续跑');
  A[1].Id := 'a2'; A[1].Role := mrAssistant;
  C := Default(TToolCall); C.Id := 'c1'; C.Name := 'bash';
  SetLength(A[1].Parts, 1); A[1].Parts[0] := MakeToolUsePart(C);
  A[2].Id := 't1'; A[2].Role := mrTool;
  R := Default(TToolResult); R.Id := 'c1'; R.Ok := True;
  R.BodyKind := trbText; R.Text := 'ok';
  SetLength(A[2].Parts, 1); A[2].Parts[0] := MakeToolResultPart(R);
  A[3].Id := 'a3'; A[3].Role := mrAssistant; A[3].Phase := mpFinalAnswer;
  SetLength(A[3].Parts, 1); A[3].Parts[0] := MakeTextPart('好');
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 4);
  for I := 0 to 3 do
    S.Messages[I] := A[I];
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ModalOpenRoot('a1续跑'), 'implicit modal opens');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckTrue(Sess.State.Modal.SearchOpen, 'implicit search open');
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('h'), []).Key, Fx);
  CheckEqual(2, Sess.ModalSearchCount, 'implicit bash 2 hits');
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual('', Sess.State.Modal.Root, 'implicit jump closes');
  CheckTrue(not Sess.State.Modal.SearchOpen, 'implicit search closed');
  CheckTrue(Sess.State.View.Mode = smFixed, 'implicit fixed');
  { 命中 V[0]=a1（块 1 首行 1）→ 跳 t1？不：V[0]=Nodes[1]=a2 tooluse 块 1 }
  { 刀 20：跳转进流分帧，断言前推进 }
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(1, Sess.State.View.Offset, 'implicit jump to hit block');
  { 重开 → 'zz' 零命中 Enter no-op }
  CheckTrue(Sess.ModalOpenRoot('a1续跑'), 'implicit reopen');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual('a1续跑', Sess.State.Modal.Root, 'implicit zero keeps root');
  CheckTrue(Sess.State.Modal.SearchOpen, 'implicit zero keeps search');
  CheckEqual('zz', Sess.State.Modal.Search, 'implicit zero keeps query');
  Sess.Free;
  B.Free;
end;

{ S43：搜索模式框高——LBoxH=4+max(1,min(命中,8)) 上限 12、底部锚定；
  100×30 档 Scrollback Bottom=20 → 动作栏恒行 18 }
procedure TestModalSearchBoxHeight;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  A: array of TMessage;
  S: TSessionSnapshot;
  I: Integer;
  R: TToolResult;
  C: TToolCall;
  LOk: Boolean;
  LTitle: Integer;
begin
  { 场景 A：0 命中（搜 zzz）→ LBoxH=5、LY=14 }
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'A modal opens');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LTitle := FindRow(B, 'search');
  CheckTrue(LTitle >= 0, 'A title found');
  CheckTrue(Pos('>zzz·0命中', RowText(B, LTitle + 2)) > 0, 'A query row');
  CheckTrue(Pos('nomatches', RowText(B, LTitle + 3)) > 0, 'A empty state');
  CheckTrue(Pos('─', RowText(B, LTitle + 4)) > 0, 'A separator');
  CheckTrue(Pos('jump', RowText(B, LTitle + 5)) > 0, 'A action jump');
  CheckTrue(Pos('close', RowText(B, LTitle + 5)) > 0, 'A action close');
  CheckTrue(Pos('jump', RowText(B, LTitle + 7)) = 0, 'A box not at +7');
  Sess.Free;
  B.Free;
  { 场景 B：2 命中（bash → Nodes[2] commentary + Nodes[3] toolname）→ LBoxH=6、LY=13 }
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'B modal opens');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('h'), []).Key, Fx);
  CheckEqual(2, Sess.ModalSearchCount, 'B 2 hits');
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LTitle := FindRow(B, 'search');
  CheckTrue(LTitle >= 0, 'B title found');
  CheckTrue(Pos('>bash·2命中', RowText(B, LTitle + 2)) > 0, 'B query row');
  CheckTrue(Pos('thinking', RowText(B, LTitle + 3)) > 0, 'B hit1 thinking');
  CheckTrue(Pos('▸bash', RowText(B, LTitle + 4)) > 0, 'B hit2 tool');
  CheckTrue(Pos('─', RowText(B, LTitle + 5)) > 0, 'B separator');
  CheckTrue(Pos('jump', RowText(B, LTitle + 6)) > 0, 'B action jump');
  Sess.Free;
  B.Free;
  { 场景 C：9 命中（u1 '请修复 bash' + 4×(bash call + ok result)）
    → LBoxH=4+8=12、LY=7；第 9 条截断、分隔/动作栏恒位 }
  SetLength(A, 9);
  A[0].Id := 'u1'; A[0].Role := mrUser;
  SetLength(A[0].Parts, 1); A[0].Parts[0] := MakeTextPart('请修复 bash');
  for I := 1 to 8 do
  begin
    if I mod 2 = 1 then
    begin
      A[I].Id := 'a' + IntToStr(I); A[I].Role := mrAssistant;
      C := Default(TToolCall); C.Id := 'c' + IntToStr(I); C.Name := 'bash';
      SetLength(A[I].Parts, 1); A[I].Parts[0] := MakeToolUsePart(C);
    end
    else
    begin
      A[I].Id := 't' + IntToStr(I); A[I].Role := mrTool;
      R := Default(TToolResult); R.Id := 'c' + IntToStr(I - 1); R.Ok := True;
      R.BodyKind := trbText; R.Text := 'ok';
      SetLength(A[I].Parts, 1); A[I].Parts[0] := MakeToolResultPart(R);
    end;
  end;
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 9);
  for I := 0 to 8 do
    S.Messages[I] := A[I];
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'C modal opens');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('h'), []).Key, Fx);
  LOk := Sess.ModalSearchCount = 9;
  CheckTrue(LOk, 'C 9 hits');
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LTitle := FindRow(B, 'search');
  CheckTrue(LTitle >= 0, 'C title found');
  CheckTrue(Pos('>bash·9命中', RowText(B, LTitle + 2)) > 0, 'C query row');
  CheckTrue(Pos('❯', RowText(B, LTitle + 3)) > 0, 'C hit1 root');
  CheckTrue(Pos('▸bash', RowText(B, LTitle + 9)) > 0, 'C hit7 tool');
  CheckTrue(Pos('thinking', RowText(B, LTitle + 10)) > 0, 'C hit8 comment');
  CheckTrue(Pos('─', RowText(B, LTitle + 11)) > 0, 'C separator');
  CheckTrue(Pos('▸bash', RowText(B, LTitle + 11)) = 0, 'C 9th clipped');
  CheckTrue(Pos('jump', RowText(B, LTitle + 12)) > 0, 'C action jump');
  Sess.Free;
  B.Free;
end;

{ ── S44 子树对比（对比子模态 picker → 结果视图）─────────────────────── }

{ S44：ModalActCount 值域 10/9/8——失败双根 10 / 无失败双根 9（尾部连续隐藏
  只藏 diff、locate@8 可见 no-op；FH-D2-①：fork6/xdiff7 恒显；P3-bptui breakpoint@4 恒显）/ 单根无失败 8（两开关全隐） }
procedure TestModalActCountDomain;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeJumpFailSnap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  CheckTrue(Sess.ModalOpenRoot('u1'), 'domain u1 opens');
  CheckEqual(10, Sess.ModalActCount, 'failed dual root 10');
  CheckTrue(Sess.ModalOpenRoot('u2'), 'domain u2 opens');
  CheckEqual(9, Sess.ModalActCount, 'ok dual root 9');
  Sess.Render(B);
  CheckTrue(Pos('locate', AllAsString(B)) = 0,
    'mask: locate hidden without failed tool');
  CheckTrue(Pos(' diff ', AllAsString(B)) > 0,
    'mask: diff kept (2 roots)');
  Sess.Free;
  B.Free;
  { 单根无失败 → 8（两开关全隐；breakpoint@4/fork6/xdiff7 恒显） }
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  CheckTrue(Sess.ModalOpenRoot('u1'), 'single opens');
  CheckEqual(8, Sess.ModalActCount, 'single ok root 8');
  Sess.Render(B);
  CheckTrue(Pos('[diff]', AllAsString(B)) = 0, 'single hides diff');
  CheckTrue(Pos(' diff ', AllAsString(B)) = 0, 'single hides diff unselected form');
  CheckTrue(Pos('locate', AllAsString(B)) = 0, 'single hides locate');
  Sess.Free;
  B.Free;
end;

{ S44：对比子模态全流程——↓×8 选 diff → picker（候选=u2）→ Enter 出结果
  （一次计算）→ Enter 原子跳（关模态+Offset=2）→ Esc 两段回动作栏/关模态 }
procedure TestModalDiffFlow;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  V: array of Integer;
  ST: TuiDiffStats;
  LTitle: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeJumpFailSnap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { 1) 失败双根 → 域顶 10 }
  CheckTrue(Sess.ModalOpenRoot('u1'), 'flow u1 opens');
  CheckEqual(10, Sess.ModalActCount, 'flow count 10');
  { 2) ↓×9 选 diff(9) → Enter 进 picker（清搜索态） }
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckEqual(9, Sess.ModalSel, 'down x9 selects diff');
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckTrue(Sess.State.Modal.DiffOpen, 'picker opens');
  CheckTrue(not Sess.State.Modal.DiffResult, 'picker stage');
  CheckTrue(not Sess.State.Modal.SearchOpen, 'picker clears search');
  CheckEqual('u1', Sess.State.Modal.Root, 'picker keeps modal');
  { 3) 候选=RootIndex 剔除当前根 → [4]=u2；无上一根 → 首候选 0 }
  CheckEqual(1, Sess.ModalDiffCandidateCount, 'one candidate u2');
  CheckEqual(0, Sess.ModalDiffSelIndex, 'first-root fallback 0');
  SetLength(V, 8);
  CheckEqual(1, Sess.ModalDiffCandidates(V), 'cand copy');
  CheckEqual(4, V[0], 'candidate u2 node 4');
  { 4) ↓ 单候选不回绕 }
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckEqual(0, Sess.ModalDiffSelIndex, 'single candidate no wrap');
  { 5) picker 渲染（候选 1 → 框 5、LY=14：14 标题/15 提示/16 候选/17 分隔/18 动作栏） }
  Sess.Render(B);
  LTitle := FindRow(B, '选择对比根');
  CheckTrue(LTitle >= 0, 'picker title found');
  CheckTrue(Pos('1候选', RowText(B, LTitle + 2)) > 0, 'picker hint');
  CheckTrue(Pos('再试', RowText(B, LTitle + 3)) > 0,
    'candidate u2 short name');
  { 6) Enter → 结果（diff 在 picker Enter 一次计算） }
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckTrue(Sess.State.Modal.DiffResult, 'enter -> result');
  CheckEqual(1, Sess.ModalDiffItemCount, 'one record');
  ST := Sess.ModalDiffStatsGetter;
  CheckEqual(1, ST.Total, 'stats total');
  CheckEqual(1, ST.LeftTools, 'stats left');
  CheckEqual(0, ST.RightTools, 'stats right');
  CheckEqual(0, ST.Kept, 'stats kept');
  CheckEqual(1, ST.Dropped, 'stats drop real fixture');
  CheckEqual(0, ST.Added, 'stats added');
  { 7) 结果渲染（记录 1 → 框 5、LY=14） }
  Sess.Render(B);
  LTitle := FindRow(B, '1步·1删');
  CheckTrue(LTitle >= 0, 'stats row found');
  CheckTrue(Pos('同', RowText(B, LTitle)) = 0, 'kept omitted');
  CheckTrue(Pos('-▸bash', RowText(B, LTitle + 1)) > 0, 'drop step row');
  CheckTrue(Pos('✗', RowText(B, LTitle + 1)) > 0, 'fail marker');
  CheckTrue(Pos('jump', RowText(B, LTitle + 3)) > 0, 'result jump');
  CheckTrue(Pos('close', RowText(B, LTitle + 3)) > 0, 'result close');
  { 8) Enter 选中行 0 → 原子跳（复位对比态→关模态→Offset=2） }
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual('', Sess.State.Modal.Root, 'jump closes modal');
  CheckTrue(not Sess.State.Modal.DiffOpen, 'jump closes diff');
  CheckTrue(not Sess.State.Modal.DiffResult, 'jump closes result');
  CheckTrue(Sess.State.View.Mode = smFixed, 'jump fixed');
  { 刀 20：跳转进流分帧，断言前推进 }
  Sess.AdvanceScrollStream(1.0);
  CheckEqual(2, Sess.State.View.Offset, 'jump to dropped node block row 2');
  { 9) Esc 两段 + S22 第三段 }
  CheckTrue(Sess.ModalOpenRoot('u1'), 'reopen');
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckTrue(Sess.State.Modal.DiffResult, 'result again');
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(not Sess.State.Modal.DiffResult, 'esc1 to picker');
  CheckEqual(0, Sess.ModalDiffSelIndex, 'esc1 keeps sel');
  CheckEqual('u1', Sess.State.Modal.Root, 'esc1 keeps modal');
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(not Sess.State.Modal.DiffOpen, 'esc2 diff closed');
  CheckEqual(9, Sess.ModalSel, 'esc2 sel diff action');
  CheckEqual('u1', Sess.State.Modal.Root, 'esc2 keeps modal');
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual('', Sess.State.Modal.Root, 'esc3 S22 closes modal');
  Sess.Free;
  B.Free;
end;

{ P3-bptui 门测：断点调用选择器 E2E（真 TuiSession 路径：SetSnapshot 留存
  FMsgs → 模态动作 breakpoint 开 picker → 候选派生自快照 tool_use →
  Enter 发 efBreakpointSet 载荷 tool#10input → 关 picker 回动作栏）。
  fixture tool_use 须带 Input 原文（exact-only 键不重序列化，input 直通）。 }
procedure TestBreakpointPickerFlow;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  A: array of TMessage;
  S: TSessionSnapshot;
  C: TToolCall;
  I: Integer;
  LTool, LInput: string;
  LOn: Boolean;
  LEv: nextpas.core.tui.event.TEvent;
begin
  SetLength(A, 3);
  A[0].Id := 'u1'; A[0].Role := mrUser;
  SetLength(A[0].Parts, 1); A[0].Parts[0] := MakeTextPart('跑一下');
  A[1].Id := 'a1'; A[1].Role := mrAssistant;
  C := Default(TToolCall); C.Id := 'c1'; C.Name := 'bash';
  C.Input := '{"cmd":"ls"}';
  SetLength(A[1].Parts, 1); A[1].Parts[0] := MakeToolUsePart(C);
  A[2].Id := 'a2'; A[2].Role := mrAssistant; A[2].Phase := mpFinalAnswer;
  SetLength(A[2].Parts, 1); A[2].Parts[0] := MakeTextPart('好');
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 3);
  for I := 0 to 2 do
    S.Messages[I] := A[I];
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  try
    Sess.SetSnapshot(S);
    Sess.Render(B);
    CheckTrue(Sess.ModalOpenRoot('u1'), 'bp modal opens');
    { ↓×4 选 breakpoint(4) → Enter 开 picker（候选=快照派生 1 条 bash） }
    for I := 1 to 4 do
      Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
    CheckEqual(4, Sess.ModalSel, 'down x4 selects breakpoint');
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckTrue(Sess.State.Modal.BpOpen, 'bp picker opens');
    CheckEqual(1, Sess.ModalBpCandidateCountForTest, 'bp one candidate');
    Sess.Render(B);
    CheckTrue(Pos('选择调用', AllText(B)) > 0, 'bp picker title renders');
    CheckTrue(Pos('bash', AllAsString(B)) > 0, 'bp candidate row renders');
    { Enter → efBreakpointSet 载荷 tool#10input → 关 picker 回动作栏 }
    for I := 0 to 3 do
    begin
      Fx[I].Kind := efNone;
      Fx[I].Payload := '';
    end;
    I := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckTrue(I >= 1, 'bp emits effect');
    CheckTrue(Fx[0].Kind = efBreakpointSet, 'bp set effect kind');
    { P2-52：Enter 启用点显式 on（BuildEx(True) 形；ParseEx 直出 True；
      wire 与旧缺省逐字节同形，见 test_rpc 缺省无键腿）。 }
    CheckTrue(TuiBreakpointSetPayloadParseEx(Fx[0].Payload, LTool, LInput, LOn),
      'bp payload parses');
    CheckEqual('bash', LTool, 'bp payload tool');
    CheckEqual('{"cmd":"ls"}', LInput, 'bp payload input passthrough');
    CheckTrue(LOn, 'bp payload explicit on');
    CheckEqual(TuiBreakpointSetPayloadBuildEx('bash', '{"cmd":"ls"}', True),
      Fx[0].Payload, 'bp payload explicit on wire shape');
    CheckTrue(not Sess.State.Modal.BpOpen, 'bp closes picker');
    CheckEqual(4, Sess.ModalSel, 'bp esc sel lands breakpoint');
    { P2-50 Space 设禁用点（真 picker 路径：重开 → Space → off 载荷 →
      关 picker 回动作栏；Enter 启用腿零回归）。 }
    Sess.ApplyMsg(TuiMsgModalAction(kModalActBreakpoint), Fx);
    CheckTrue(Sess.State.Modal.BpOpen, 'bp reopens for space');
    for I := 0 to 3 do
    begin
      Fx[I].Kind := efNone;
      Fx[I].Payload := '';
    end;
    LEv := KeyCodeEvent(kcChar, []);
    LEv.Key.Ch := 32;
    I := Sess.ApplyEvent(LEv.Key, Fx);
    CheckTrue(I >= 1, 'bp space emits effect');
    CheckTrue(Fx[0].Kind = efBreakpointSet, 'bp space set effect kind');
    CheckTrue(TuiBreakpointSetPayloadParseEx(Fx[0].Payload, LTool, LInput, LOn),
      'bp space payload parses');
    CheckEqual('bash', LTool, 'bp space payload tool');
    CheckEqual('{"cmd":"ls"}', LInput, 'bp space payload input passthrough');
    CheckFalse(LOn, 'bp space payload off');
    CheckTrue(not Sess.State.Modal.BpOpen, 'bp space closes picker');
    CheckEqual(4, Sess.ModalSel, 'bp space sel lands breakpoint');
    { Esc 关 picker 回动作栏腿：重开 → Esc → 选中落 breakpoint }
    Sess.ApplyMsg(TuiMsgModalAction(kModalActBreakpoint), Fx);
    CheckTrue(Sess.State.Modal.BpOpen, 'bp reopens via action');
    Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    CheckTrue(not Sess.State.Modal.BpOpen, 'bp esc closes picker');
    CheckEqual(4, Sess.ModalSel, 'bp esc sel lands breakpoint');
    { /breakpoint list → efBreakpointList；clear → efBreakpointClear 载 id }
    Sess.ApplyMsg(TuiMsgSlashCommand('/breakpoint'), Fx);
    CheckTrue(Fx[0].Kind = efBreakpointList, 'slash bare lists');
    Sess.ApplyMsg(TuiMsgSlashCommand('/breakpoint clear bash'), Fx);
    CheckTrue(Fx[0].Kind = efBreakpointClear, 'slash clear clears');
    CheckEqual('bash', Fx[0].Payload, 'slash clear carries id');
  finally
    Sess.Free;
    B.Free;
  end;
end;

{ S44：10 项动作栏 65 列边界（dialog 盒 56→72，ContentW 70；diff 不截断）+ 结果视图行断言 }
procedure TestModalDiffRender;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  LTitle: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeJumpFailSnap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'render u1 opens');
  Sess.Render(B);
  CheckTrue(Pos(' diff ', AllAsString(B)) > 0, '10-item bar shows diff unselected (65col)');
  CheckTrue(Pos('[fork]', AllAsString(B)) = 0, 'fork unselected at sel0');
  CheckTrue(Pos(' fork ', AllAsString(B)) > 0, '10-item bar shows fork');
  CheckTrue(Pos(' xdiff ', AllAsString(B)) > 0, '10-item bar shows xdiff');
  CheckTrue(Pos('breakpoint', AllAsString(B)) > 0, '10-item bar shows breakpoint');
  CheckTrue(Pos('locate', AllAsString(B)) > 0, 'failed bar locate');
  { 进 picker（↓×9 选 diff@9）→ Enter → 结果行断言 }
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  Sess.Render(B);
  LTitle := FindRow(B, '1步');
  CheckTrue(LTitle >= 0, 'render stats found');
  CheckTrue(Pos('1删', RowText(B, LTitle)) > 0, 'render stats 1drop');
  CheckTrue(Pos('同', RowText(B, LTitle)) = 0, 'render kept omitted');
  CheckTrue(Pos('-▸bash·✗', RowText(B, LTitle + 1)) > 0, 'render drop row');
  CheckTrue(Pos('─', RowText(B, LTitle + 2)) > 0, 'render separator');
  CheckTrue(Pos('jump', RowText(B, LTitle + 3)) > 0, 'render jump');
  CheckTrue(Pos('close', RowText(B, LTitle + 3)) > 0, 'render close');
  Sess.Free;
  B.Free;
end;

{ S44：边界——无差异空态/双空/单根零候选防御/对比自身不可达 }
procedure TestModalDiffBoundary;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  ST: TuiDiffStats;
  LTitle: Integer;
begin
  { ① 无差异态：双根各 [bash ok] → 1 keep，'no differences' 空态不逐行 '=' }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeToolPairSnap(['bash'], ['bash']));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'nodiff u1 opens');
  CheckEqual(9, Sess.ModalActCount, 'nodiff count 9');
  { 无失败双根 → diff 仅 count=10 可达（D2 尾部连续隐藏）——直调开 picker（同 ③ 范式） }
  Sess.ApplyMsg(TuiMsgModalAction(kModalActDiff), Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(1, Sess.ModalDiffItemCount, 'nodiff one keep');
  ST := Sess.ModalDiffStatsGetter;
  CheckEqual(1, ST.Total, 'nodiff total');
  CheckEqual(1, ST.Kept, 'nodiff kept');
  CheckEqual(0, ST.Dropped, 'nodiff dropped');
  Sess.Render(B);
  LTitle := FindRow(B, '1步·1同');
  CheckTrue(LTitle >= 0, 'nodiff stats');
  CheckTrue(Pos('nodifferences', RowText(B, LTitle + 1)) > 0,
    'no-diff empty state');
  CheckTrue(Pos('= ', AllAsString(B)) = 0, 'no keep rows rendered');
  { jump dim：Dropped=0 且 Added=0 → Enter no-op }
  Fx[0].Kind := efNone;
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual('u1', Sess.State.Modal.Root, 'noop keeps modal');
  CheckTrue(Sess.State.Modal.DiffResult, 'noop stays result');
  CheckTrue(Fx[0].Kind = efNone, 'noop zero effect');
  Sess.Free;
  B.Free;
  { ② 双空：两根各 [user, final] → 0 记录，'0步' + 空态 }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeToolPairSnap([], []));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'duo u1 opens');
  CheckEqual(9, Sess.ModalActCount, 'duo count 9');
  { 双空无失败 → diff UI 不可达（count=9）——直调开 picker }
  Sess.ApplyMsg(TuiMsgModalAction(kModalActDiff), Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(0, Sess.ModalDiffItemCount, 'duo empty items');
  Sess.Render(B);
  LTitle := FindRow(B, '0步');
  CheckTrue(LTitle >= 0, 'duo empty stats');
  CheckTrue(Pos('nodifferences', RowText(B, LTitle + 1)) > 0,
    'duo empty state');
  Fx[0].Kind := efNone;
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckTrue(Fx[0].Kind = efNone, 'duo empty noop');
  Sess.Free;
  B.Free;
  { ③ 单根防御：MakeTreeSession（单根无失败，动作栏不可达 diff）→ 直调
    taModalAction(kModalActDiff) → picker 打开但 0 候选 'no targets'、Enter no-op }
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'single opens');
  Sess.ApplyMsg(TuiMsgModalAction(kModalActDiff), Fx);
  CheckTrue(Sess.State.Modal.DiffOpen, 'single diff opens');
  CheckEqual(0, Sess.ModalDiffCandidateCount, 'single root zero candidates');
  Sess.Render(B);
  LTitle := FindRow(B, 'notargets');
  CheckTrue(LTitle >= 0, 'no targets hint');
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckTrue(not Sess.State.Modal.DiffResult, 'zero candidate enter no-op');
  Sess.Free;
  B.Free;
end;

{ 刀 37 mermaid affordance 单击：art 末行 [Copy Source] 区间单击 →
  命中源码入 MermaidCopyPayload（复制走 FClipboard，cmNone 测试下仅载荷）；
  标签列/行外/非 mermaid 消息不命中（载荷清空，无模态误触） }
procedure TestMermaidAffordanceCopy;
var
  Sess: TuiSession;
  B: TBuffer;
  LJoined: string;
  I: Integer;
begin
  { 单图：8 art 行 → affordance 行 = 视口 y 9（S46 请求窗顶行 +1）；[Copy Source] 显示列 12-24 }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap(
    '```mermaid'#10 +
    'graph TD'#10 + '  A --> B'#10 +
    '```'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LJoined := '';
  for I := 0 to 29 do
    LJoined := LJoined + RowAsString(B, I);
  CheckTrue(Pos('◇ mermaid', LJoined) > 0, 'affordance row rendered');
  CheckTrue(Pos('[Copy Source]', LJoined) > 0, 'copy button rendered');
  { 标签列不命中（未命中 → 载荷清空）；刀 47：标签区 = 折叠切换——
    先折叠再展开恢复（防后续按钮断言行号漂移——折叠态 affordance 行 = 2） }
  Sess.ApplyMouse(mkDown, mbLeft, 3, 9, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 3, 9, 0);
  CheckEqual('', Sess.MermaidCopyPayload, 'label click no hit');
  Sess.Render(B); { S46：折叠改模型 → 重渲刷新滞留（生产帧纪律） }
  Sess.ApplyMouse(mkDown, mbLeft, 3, 2, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 3, 2, 0);
  CheckEqual('', Sess.MermaidCopyPayload, 'unfold label no hit');
  Sess.Render(B); { S46：同上 }
  { [Copy Source] 首列/中列/末列命中 → 源码载荷 }
  Sess.ApplyMouse(mkDown, mbLeft, 12, 9, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 12, 9, 0);
  CheckEqual('graph TD'#10'  A --> B'#10, Sess.MermaidCopyPayload,
    'hit first col -> source');
  Sess.ApplyMouse(mkDown, mbLeft, 18, 9, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 18, 9, 0);
  CheckEqual('graph TD'#10'  A --> B'#10, Sess.MermaidCopyPayload,
    'hit mid col -> source');
  Sess.ApplyMouse(mkDown, mbLeft, 24, 9, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 24, 9, 0);
  CheckEqual('graph TD'#10'  A --> B'#10, Sess.MermaidCopyPayload,
    'hit last col -> source');
  CheckEqual('', Sess.State.Modal.Root, 'no modal on affordance click');
  { 越界列 / art 行不命中 }
  Sess.ApplyMouse(mkDown, mbLeft, 30, 9, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 30, 9, 0);
  CheckEqual('', Sess.MermaidCopyPayload, 'beyond button no hit');
  Sess.ApplyMouse(mkDown, mbLeft, 15, 4, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 15, 4, 0);
  CheckEqual('', Sess.MermaidCopyPayload, 'art row no hit');
  Sess.Free;
  B.Free;
  { 两图：各自 affordance 行命中各自源码 }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap(
    '```mermaid'#10 +
    'graph TD'#10 + '  A --> B'#10 +
    '```'#10 +
    '```mermaid'#10 +
    'flowchart LR'#10 + '  X --> Y'#10 +
    '```'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { 图 1（TD 8 art 行）affordance = y 9；图 2（LR 4 art 行）affordance = y 13 }
  Sess.ApplyMouse(mkDown, mbLeft, 15, 9, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 15, 9, 0);
  CheckEqual('graph TD'#10'  A --> B'#10, Sess.MermaidCopyPayload,
    'two-diagram first source');
  Sess.ApplyMouse(mkDown, mbLeft, 15, 13, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 15, 13, 0);
  CheckEqual('flowchart LR'#10'  X --> Y'#10, Sess.MermaidCopyPayload,
    'two-diagram second source');
  Sess.Free;
  B.Free;
  { 非 mermaid 消息：单击不误触（载荷空 + 无模态） }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('普通文本消息'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 15, 1, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 15, 1, 0);
  CheckEqual('', Sess.MermaidCopyPayload, 'plain message no hit');
  CheckEqual('', Sess.State.Modal.Root, 'plain message no modal');
  Sess.Free;
  B.Free;
end;

{ 刀 47：mermaid 节点单击——节点盒内（整盒 = 命中区，含边框行）→ 节点
  标签入 NodeCopyPayload；盒外/affordance 行/非 mermaid 消息不命中
  （载荷清空，无模态误触）；折叠态 NodeHits 清空 → 单击不命中。 }
procedure TestMermaidNodeClick;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap(
    '```mermaid'#10 +
    'graph TD'#10 + '  A --> B'#10 +
    '```'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { A 盒（块内行 0..2 列 0..4）：标签行/顶边框行命中 → 复制 'A'（S46 +1） }
  Sess.ApplyMouse(mkDown, mbLeft, 2, 2, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 2, 2, 0);
  CheckEqual('A', Sess.NodeCopyPayload, 'click node A copies label');
  CheckEqual('', Sess.State.Modal.Root, 'no modal on node click');
  Sess.ApplyMouse(mkDown, mbLeft, 0, 1, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 0, 1, 0);
  CheckEqual('A', Sess.NodeCopyPayload, 'box top border row also hit');
  { B 盒（块内行 5..7）→ 复制 'B' }
  Sess.ApplyMouse(mkDown, mbLeft, 4, 6, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 4, 6, 0);
  CheckEqual('B', Sess.NodeCopyPayload, 'click node B copies label');
  { 盒外（边线行 4 列 0）→ 载荷清空 }
  Sess.ApplyMouse(mkDown, mbLeft, 0, 5, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 0, 5, 0);
  CheckEqual('', Sess.NodeCopyPayload, 'outside box no hit');
  { affordance 行（按钮区）→ 不触发节点复制 }
  Sess.ApplyMouse(mkDown, mbLeft, 12, 9, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 12, 9, 0);
  CheckEqual('', Sess.NodeCopyPayload, 'affordance button not node');
  { 标签区单击 = 折叠切换（不复制节点/源码载荷）→ 折叠生效 }
  Sess.ApplyMouse(mkDown, mbLeft, 3, 9, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 3, 9, 0);
  CheckEqual('', Sess.NodeCopyPayload, 'fold label no node copy');
  CheckEqual(2, System.Length(Sess.Model.BlockAt(0).Lines),
    'folded after label click');
  { 折叠态：NodeHits 清空 → 节点单击不命中（载荷清空；重渲后点摘要行） }
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 2, 1, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 2, 1, 0);
  CheckEqual('', Sess.NodeCopyPayload, 'folded node click no hit');
  Sess.Free;
  B.Free;
  { 非 mermaid 消息：单击不误触（载荷空 + 无模态） }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('普通文本消息'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 15, 1, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 15, 1, 0);
  CheckEqual('', Sess.NodeCopyPayload, 'plain message no node hit');
  Sess.Free;
  B.Free;
end;

{ 刀 48：剪贴板复制发射——sink 捕获载荷（core TClipboard 直写 fd1 不可测，
  测试钩子 = CopyToClipboard 出口）；方法映射；cmNone 静默 }
type
  TCopyCapture = class
    Texts: array of string;
    procedure Sink(const AText: string);
  end;

procedure TCopyCapture.Sink(const AText: string);
begin
  SetLength(Texts, System.Length(Texts) + 1);
  Texts[System.High(Texts)] := AText;
end;

procedure TestClipboardEmission;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  Cap: TCopyCapture;
  LBlk: TScrollbackBlock;
begin
  { ① 方法映射（csAuto 依赖环境探测——只验确定性三态） }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Cap := TCopyCapture.Create;
  Sess.CopySink := @Cap.Sink;
  Sess.ApplyClipboard(csOsc52);
  CheckTrue(Sess.ClipboardMethod = cmOSC52, 'apply osc52');
  Sess.ApplyClipboard(csExternal);
  CheckTrue(Sess.ClipboardMethod = cmExternal, 'apply external');
  Sess.ApplyClipboard(csOff);
  CheckTrue(Sess.ClipboardMethod = cmNone, 'apply off');
  Sess.Free;
  Cap.Free;
  { ② 节点点击复制发射（刀 47 latch + 刀 48 发射双断言） }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Cap := TCopyCapture.Create;
  Sess.CopySink := @Cap.Sink;
  Sess.ApplyClipboard(csOsc52);
  Sess.SetSnapshot(MakeSnap(
    '```mermaid'#10 +
    'graph TD'#10 + '  A --> B'#10 +
    '```'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LBlk := Sess.Model.BlockAt(0);
  Sess.ApplyMouse(mkDown, mbLeft, 2, 2, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 2, 2, 0);
  CheckEqual('A', Sess.NodeCopyPayload, 'node latch A');
  CheckEqual(1, System.Length(Cap.Texts), 'node emitted once');
  CheckEqual('A', Cap.Texts[0], 'node sink payload');
  { ③ affordance 按钮 → 源码发射 }
  Sess.ApplyMouse(mkDown, mbLeft, 12, 9, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 12, 9, 0);
  CheckEqual(2, System.Length(Cap.Texts), 'source emitted');
  CheckEqual(LBlk.MermaidAffords[0].Source, Cap.Texts[1], 'source sink payload');
  { ④ cmNone → 静默（sink 不调用；载荷 latch 仍置位） }
  Sess.ApplyClipboard(csOff);
  Sess.ApplyMouse(mkDown, mbLeft, 2, 2, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 2, 2, 0);
  CheckEqual(2, System.Length(Cap.Texts), 'cmNone silent');
  CheckEqual('A', Sess.NodeCopyPayload, 'latch survives cmNone');
  Sess.Free;
  B.Free;
  Cap.Free;
  { ⑤ 选区拖选释放复制（smWordSelect 语义） }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Cap := TCopyCapture.Create;
  Sess.CopySink := @Cap.Sink;
  Sess.ApplyClipboard(csOsc52);
  Sess.SetSnapshot(MakeSnap('ab cd'#10'ef gh'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 2, 1, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 3, 2, 1010);
  Sess.ApplyMouse(mkUp, mbLeft, 3, 2, 1020);
  CheckEqual(1, System.Length(Cap.Texts), 'selection emitted');
  CheckEqual(Sess.SelectionText, Cap.Texts[0], 'selection sink payload');
  Sess.Free;
  B.Free;
  Cap.Free;
  { ⑥ 模态拷贝动作发射（S22 kModalActCopy） }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Cap := TCopyCapture.Create;
  Sess.CopySink := @Cap.Sink;
  Sess.ApplyClipboard(csOsc52);
  Sess.SetSnapshot(MakeSnapTree);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opens');
  Fx[0].Kind := efNone;
  Sess.ApplyMsg(TuiMsgModalAction(kModalActCopy), Fx);
  CheckEqual(1, System.Length(Cap.Texts), 'modal copy emitted');
  CheckEqual(Sess.ModalCopyPayload, Cap.Texts[0], 'modal copy sink payload');
  Sess.Free;
  B.Free;
  Cap.Free;
end;

{ t13q：composer 的剪贴板**双向**链路。改前读入侧只有图片、写出侧根本不接
  编辑器选区——core 的 `IInputEditor` 明写「选区读写(宿主剪贴板集成用)」的
  `HasSelection`/`SelectedText`/`DeleteSelected` 在 src/ 里零调用点，于是
  ① 从浏览器复制一段文字、Ctrl+V：键被纯图片分支吃掉、去读图片、静默返回空；
  ② 输入框里选中一段、Ctrl+C：复制停在编辑器内部缓冲区，粘不到别处。

  走真路径（真实按键 → 键路决策 → 键段执行 → 编辑器），剪贴板两侧都用注入点
  （文本注入点 + 图片注入点 + 生产链隔离开关，见上注）。

  剪贴板写出用 `CopySink` 捕获——那是仓里既有的测试缝（`TClipOpCtl.Copy` 的
  ckeSink 分支），不新造 latch。 }
procedure TestComposerClipboard;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  Cap: TCopyCapture;
  St: TTuiStatusInfo;
  LBig: string;
begin
  { ── 读入：Ctrl+V 贴文本 ── }
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  GClipboardImageReader := @FakeClipboardImage;
  GClipboardTextReader := @FakeClipboardText;
  code888.tui.cliptext.GClipboardProdDisabled := True;
  code888.tui.clipimage.GClipboardProdDisabled := True;
  GTestClipBytes := nil;
  GTestClipText := 'pasted text';
  try
    Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('v'), [kmCtrl]).Key, Fx);
    CheckEqual('xpasted text', Sess.EditorContent, 'ctrl+v pastes clipboard text');
    { 工具补的尾随换行必须剥掉：否则用户莫名其妙多按一次退格 }
    GTestClipText := 'line1'#10;
    Sess.ApplyEvent(KeyCharEvent(Ord('v'), [kmCtrl]).Key, Fx);
    CheckEqual('xpasted textline1', Sess.EditorContent,
      'trailing newline stripped');

    { 超体积上限：**拒绝**且落提示，不截断（半段文本比不粘更坏） }
    SetLength(LBig, CODE888_TUI_CLIP_PASTE_MAX_BYTES + 1);
    FillChar(LBig[1], System.Length(LBig), 'z');
    GTestClipText := LBig;
    Sess.ApplyEvent(KeyCharEvent(Ord('v'), [kmCtrl]).Key, Fx);
    CheckEqual('xpasted textline1', Sess.EditorContent,
      'oversized clipboard text rejected, nothing pasted');
    CheckTrue(Pos('超上限', Sess.CopyHint) > 0,
      'oversized paste explains itself in the hint');

    { 文本本身就是一条图片路径 → 落图片链（图片链空 ⇒ 一个字都不粘）。
      判据复用刀 57 已有的 SessionViewLooksLikeImagePath。 }
    GTestClipText := '/nonexistent/pic.png';
    Sess.ApplyEvent(KeyCharEvent(Ord('v'), [kmCtrl]).Key, Fx);
    CheckEqual('xpasted textline1', Sess.EditorContent,
      'image-path clipboard text goes to the image chain, not as text');
  finally
    GClipboardTextReader := nil;
    GTestClipText := '';
    Sess.Free;
    B.Free;
  end;

  { ── 写出：Ctrl+C / Ctrl+X（有选区才截胡）── }
  Sess := MakeTreeSession;
  Cap := TCopyCapture.Create;
  Sess.CopySink := @Cap.Sink;
  Sess.ApplyClipboard(csOsc52);
  GClipboardImageReader := @FakeClipboardImage;
  GClipboardTextReader := @FakeClipboardText;
  code888.tui.cliptext.GClipboardProdDisabled := True;
  GTestClipBytes := nil;
  GTestClipText := '';
  try
    Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('c'), []).Key, Fx);
    { 无选区的 Ctrl+C 不截胡：三仓都没有把 Ctrl+C 绑复制（codex=中断、
      grok=清草稿、opencode 在分发层「有选区才复制」）。这里锁住「不抢按键
      定义」这条——有选区才截，没选区照旧穿到编辑器（那里是空操作）。 }
    Sess.ApplyEvent(KeyCharEvent(Ord('c'), [kmCtrl]).Key, Fx);
    CheckEqual(0, System.Length(Cap.Texts),
      'ctrl+c without a selection is not intercepted');
    { 有选区 → 走 TClipboard 出口，载荷就是选中的那段 }
    Sess.ApplyEvent(KeyCharEvent(Ord('a'), [kmCtrl]).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('c'), [kmCtrl]).Key, Fx);
    CheckEqual(1, System.Length(Cap.Texts), 'ctrl+c emitted one payload');
    CheckEqual('abc', Cap.Texts[0], 'ctrl+c payload is the editor selection');
    { Ctrl+X = 复制 + 删除选区（core DeleteSelected 入撤销栈，单步 Undo 恢复），
      且删完镜像必须回同步——否则又出现「镜像有字、编辑器没有」的分家。 }
    Sess.ApplyEvent(KeyCharEvent(Ord('x'), [kmCtrl]).Key, Fx);
    CheckEqual(2, System.Length(Cap.Texts), 'ctrl+x emitted one payload');
    CheckEqual('abc', Cap.Texts[1], 'ctrl+x payload is the editor selection');
    CheckEqual('', Sess.EditorContent, 'ctrl+x cleared the editor');
    CheckEqual('', Sess.State.Composer.Input.Text, 'mirror agrees after cut');
  finally
    GClipboardTextReader := nil;
    Sess.Free;
    Cap.Free;
  end;

  { ── Ctrl+C 阶梯第二级：无选区 + turn 在飞 ⇒ 中断 ── }
  { `LAYOUT §6` 承诺过「Ctrl+C = 中断当前运行」、此前没有任何实现路径
    （efCancelRun 只有 /cancel 与 Esc→etTask 两个来源）。与 Esc→etTask 走
    同一个 taCancel 动作 ⇒ 同一条 efCancelRun 出口。 }
  Sess := MakeTreeSession;
  { running 态经 UpdateStatus 注入（SetSnapshot 不写 Status——状态由 loop 的
    状态泵灌，见 TLoopStatePump.PumpSnapshot） }
  St := Default(TTuiStatusInfo);
  St.State := 'running';
  Sess.UpdateStatus(St);
  Fx[0].Kind := efNone;   { 断言前清干净，别读到上一次调用留下的效果 }
  try
    Sess.ApplyEvent(KeyCharEvent(Ord('c'), [kmCtrl]).Key, Fx);
    CheckTrue(Sess.State.Status.State = 'running', 'turn is running');
    CheckTrue((Fx[0].Kind = efCancelRun), 'ctrl+c interrupts a running turn');
  finally
    Sess.Free;
  end;
end;

{ B6/§8.2：新开模态 Enter = 执行初选 = 拷贝（模态不关；Esc 仍关闭已覆盖）——
  三仓一致：codex select(highlighted) / opencode submit 聚焦动作 /
  grok Enter 确认 + Esc 取消 }
procedure TestModalEnterDefaultsToCopy;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  K: TKeyEvent;
  Cap: TCopyCapture;
begin
  Sess := MakeTreeSession;
  Cap := TCopyCapture.Create;
  Sess.CopySink := @Cap.Sink;
  Sess.ApplyClipboard(csOsc52);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opens');
  CheckEqual(0, Sess.ModalSel, 'fresh modal selects copy');
  K := Default(TKeyEvent); K.Code := kcEnter;
  Sess.ApplyEvent(K, Fx);
  CheckEqual(1, System.Length(Cap.Texts), 'enter emits copy');
  CheckEqual(Sess.ModalCopyPayload, Cap.Texts[0], 'enter copy payload');
  CheckEqual('u1', Sess.State.Modal.Root, 'copy keeps modal');
  Sess.Free;
  B.Free;
  Cap.Free;
end;

{ 刀 48：载荷上限（锚 codex OSC52_MAX_RAW_BYTES=100_000——仅 OSC52 限，
  external 无此限、cmNone 恒不可复制） }
procedure TestClipboardEligible;
var
  L: string;
begin
  SetLength(L, 100000);
  FillChar(L[1], 100000, 'x');
  CheckTrue(code888.tui.session.clipboard.TuiClipboardEligible(cmOSC52, L), 'osc52 at cap ok');
  SetLength(L, 100001);
  FillChar(L[1], 100001, 'x');
  CheckFalse(code888.tui.session.clipboard.TuiClipboardEligible(cmOSC52, L), 'osc52 over cap rejected');
  CheckTrue(code888.tui.session.clipboard.TuiClipboardEligible(cmExternal, L), 'external over cap ok');
  CheckFalse(code888.tui.session.clipboard.TuiClipboardEligible(cmNone, 'x'), 'cmNone ineligible');
  CheckFalse(code888.tui.session.clipboard.TuiClipboardEligible(cmOSC52, ''), 'empty ineligible');
end;

{ 刀 53：tmux DCS passthrough 信封——core record 构造纯函数单点 +
  session 镜像 core Detect 的 TmuxPassthrough（显式 osc52 在 tmux 内
  同样需要信封穿透；sink 路径与 core record 无关零回归） }
procedure TestClipboardDcsPassthrough;
var
  Sess: TuiSession;
  LCB: TClipboard;
begin
  { 构造纯函数：Method + 信封开关双字段精确 }
  LCB := code888.tui.session.clipboard.TuiBuildClipboard(cmOSC52, True);
  CheckTrue((LCB.Method = cmOSC52) and LCB.TmuxPassthrough,
    'build osc52 + tmux envelope');
  LCB := code888.tui.session.clipboard.TuiBuildClipboard(cmExternal, False);
  CheckTrue((LCB.Method = cmExternal) and (not LCB.TmuxPassthrough),
    'build external without envelope');
  LCB := code888.tui.session.clipboard.TuiBuildClipboard(cmNone, True);
  CheckTrue((LCB.Method = cmNone) and LCB.TmuxPassthrough,
    'build none keeps flag field');
  { session 面：ApplyClipboard 后 getter 镜像 core 探测恒等式
    （CI 无 TMUX → False；tmux pane 内跑 → True——两侧都过） }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.ApplyClipboard(csOsc52);
  CheckTrue(Sess.ClipboardMethod = cmOSC52, 'k53 apply osc52');
  CheckTrue(Sess.ClipboardTmuxPassthrough = TClipboard.Detect.TmuxPassthrough,
    'k53 getter mirrors core detect');
  Sess.ApplyClipboard(csOff);
  CheckTrue(Sess.ClipboardTmuxPassthrough = TClipboard.Detect.TmuxPassthrough,
    'k53 off keeps mirror');
  Sess.Free;
end;

{ R-B52：待接受项目层规则的常驻提示——渲染前插可见，且不受 CopyHint
  的 2 秒 TTL 影响（用常驻槽位，不借 CopyHint，否则用户来不及看见）。 }
procedure TestProjectPendingNoteRender;
var
  Sess: TuiSession;
  B: TBuffer;
  LJoined: string;
  I: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('hello'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 30), TCell(CELL_EMPTY));
  try
    { 无待接受：状态行不出现（零扰动）。 }
    Sess.SetProjectPendingNote('');
    Sess.Render(B);
    LJoined := '';
    for I := 0 to B.Height - 1 do
      LJoined := LJoined + RowText(B, I);
    CheckTrue(Pos('projectwantstowiden', LJoined) = 0, 'empty note invisible');

    { 有提示：渲染可见（CJK/空格按约定去空格匹配）。 }
    Sess.SetProjectPendingNote('project wants to widen 1 rule(s)');
    Sess.Render(B);
    LJoined := '';
    for I := 0 to B.Height - 1 do
      LJoined := LJoined + RowText(B, I);
    CheckTrue(Pos('projectwantstowiden1', LJoined) > 0, 'note rendered');

    { 常驻：CopyHint 到 2 秒就过期（回 True 并清空），ProjectNote 不动
      ——两者不同寿命，是本刀的核心区别（借 CopyHint 就等于没提示）。 }
    Sess.SetCopyHint('copied 3 bytes');
    CheckEqual('copied 3 bytes', Sess.CopyHint, 'copy hint set');
    CheckTrue(Sess.AdvanceCopyHint(10.0), 'copy hint expires');
    CheckEqual('', Sess.CopyHint, 'copy hint cleared at expiry');
    Sess.Render(B);
    LJoined := '';
    for I := 0 to B.Height - 1 do
      LJoined := LJoined + RowText(B, I);
    CheckTrue(Pos('projectwantstowiden1', LJoined) > 0, 'note has no TTL');

    { 清零后消失。 }
    Sess.SetProjectPendingNote('');
    Sess.Render(B);
    LJoined := '';
    for I := 0 to B.Height - 1 do
      LJoined := LJoined + RowText(B, I);
    CheckTrue(Pos('projectwantstowiden', LJoined) = 0, 'cleared note gone');
  finally
    B.Free;
    Sess.Free;
  end;
end;

{ 刀 50：复制结果状态行反馈——grok ClipboardDelivery 三态语义本地化：
  osc52 发射成功 = Unverified（'请验证粘贴'）、external = Confirmed（✓）；
  瞬态生命周期 AdvanceCopyHint 过期翻转驱动重渲（同刀 20 流推进范式）。 }
procedure TestCopyHintSelectionEmit;
var
  Sess: TuiSession;
  B: TBuffer;
  Cap: TCopyCapture;
  LJoined: string;
  I: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Cap := TCopyCapture.Create;
  Sess.CopySink := @Cap.Sink;
  Sess.ApplyClipboard(csOsc52);
  Sess.SetSnapshot(MakeSnap('ab cd'#10'ef gh'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { 拖选未释放 → 无 hint（S46：内容行 +1） }
  Sess.ApplyMouse(mkDown, mbLeft, 2, 1, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 3, 2, 1010);
  CheckEqual('', Sess.CopyHint, 'no hint before release');
  { 释放 → osc52 语义 hint（' cd'#10'ef g' = 8 字节）+ 渲染前插可见 }
  Sess.ApplyMouse(mkUp, mbLeft, 3, 2, 1020);
  CheckEqual('已复制 8 字节 · 请验证粘贴', Sess.CopyHint,
    'osc52 hint on release');
  { 渲染前插可见——CJK 全角尾格转空格，按约定用去空格行串（RowText）
    + 无空格针匹配 }
  Sess.Render(B);
  LJoined := '';
  for I := 0 to B.Height - 1 do
    LJoined := LJoined + RowText(B, I);
  CheckTrue(Pos('已复制8字节', LJoined) > 0, 'hint rendered in status row');
  { 过期翻转：恰到期清空并报 True（loop 借此置重渲），稳态 False }
  CheckTrue(Sess.AdvanceCopyHint(2.0), 'expire transition true');
  CheckEqual('', Sess.CopyHint, 'hint cleared at expiry');
  CheckFalse(Sess.AdvanceCopyHint(3.0), 'steady state false');
  Sess.Render(B);
  LJoined := '';
  for I := 0 to B.Height - 1 do
    LJoined := LJoined + RowText(B, I);
  CheckTrue(Pos('已复制', LJoined) = 0, 'hint gone after expiry render');
  B.Free;
  Sess.Free;
  Cap.Free;
end;

{ K83：retry note 投影——快照透传 + 状态行前插（slmOff 整行留白契约
  优先）。opencode 锚：retry 为会话级 status 投影、TUI 状态行承载 }
procedure TestK83RetryNoteStatusLine;
var
  Sess: TuiSession;
  Snap: TSessionSnapshot;
  LText: string;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    Snap := MakeSnap('hello');
    Snap.RetryNote := '重试 2/5 · transport · 等 3.2s';
    Sess.SetSnapshot(Snap);
    CheckEqual(Snap.RetryNote, Sess.RetryNote, 'note projected from snapshot');

    { 组装面：note 前插最前 + 基础段仍在（默认 builtin 态） }
    LText := Sess.StatusLinePreview;
    CheckTrue(Pos(Snap.RetryNote, LText) = 1, 'note prepended first');
    CheckTrue(Length(LText) > Length(Snap.RetryNote), 'base segments follow');

    { 快照 note 清空 → 展示态随之消失（快照派生态零新增时钟） }
    Snap.RetryNote := '';
    Sess.SetSnapshot(Snap);
    CheckEqual('', Sess.RetryNote, 'cleared via snapshot');
    CheckTrue(Pos('重试', Sess.StatusLinePreview) = 0, 'no stale note');

    { slmOff：整行留白契约优先，不出 note（CopyHint 同守卫） }
    Snap.RetryNote := '重试 1/2 · other · 等 0.5s';
    Sess.SetSnapshot(Snap);
    Sess.ApplyStatusLine(slmOff, nil);
    CheckEqual('', Sess.StatusLinePreview, 'off keeps line blank');
  finally
    Sess.Free;
  end;
end;

{ K88：倒计时活段——结构化 remain → UI 侧衰减组装「· 等 Ns」；
  UpdateRetryCountdown 秒翻转沿返回 True（loop 重渲依据）+ cadence
  武装判据 RetryCountdownActive。UI 单调钟自持衰减（快照只带窗口长度，
  免跨钟基对齐——重试窗口无快照推送，构建时折算撑不过投递间隙） }
procedure TestK88PreviewCountdown;
var
  Sess: TuiSession;
  Snap: TSessionSnapshot;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    Snap := MakeSnap('hello');
    Sess.NowSeconds := 100.0;
    Snap.RetryNote := '重试 2/5 · transport';
    Snap.RetryRemainMs := 3000;
    Sess.SetSnapshot(Snap);
    CheckTrue(Sess.RetryCountdownActive, 'active on window');
    CheckTrue(Pos('等 3s', Sess.StatusLinePreview) > 0, 'initial tail');

    { 衰减序列：翻转 True / 同秒稳态 False }
    CheckTrue(Sess.UpdateRetryCountdown(100.5), 'flip 3→2');
    CheckTrue(Pos('等 2s', Sess.StatusLinePreview) > 0, 'tail updated');
    CheckFalse(Sess.UpdateRetryCountdown(100.9), 'steady within second');
    CheckTrue(Sess.UpdateRetryCountdown(101.2), 'flip 2→1');
    CheckTrue(Pos('等 1s', Sess.StatusLinePreview) > 0, 'tail one');
    CheckFalse(Sess.UpdateRetryCountdown(101.9), 'steady again');
    { 归零：负窗 clamp——尾段诚实消失，cadence 随之解除武装 }
    CheckTrue(Sess.UpdateRetryCountdown(102.2), 'flip to zero');
    CheckTrue(Pos('等 ', Sess.StatusLinePreview) = 0, 'no tail at zero');
    CheckFalse(Sess.UpdateRetryCountdown(102.9), 'zero steady');
    CheckFalse(Sess.RetryCountdownActive, 'inactive at zero remain');

    { 快照清除 → 段整体消失零残留 }
    Snap.RetryNote := '';
    Snap.RetryRemainMs := 0;
    Sess.SetSnapshot(Snap);
    CheckFalse(Sess.RetryCountdownActive, 'inactive after clear');
    CheckTrue(Pos('等 ', Sess.StatusLinePreview) = 0, 'no stale countdown');
  finally
    Sess.Free;
  end;
end;

{ K2.4b：倒计时单源委托——SessionRetryDecayS 经 runtime.retry.RetryRemainNow 折算；
  单调递减/负窗 clamp 与时钟回归守卫（回归返回原窗，不膨胀） }
procedure TestK24bDecayDelegatesSingleSource;
begin
  CheckEqual(3, SessionRetryDecayS(3000, 100.0, 100.0), 'zero elapsed');
  CheckEqual(2, SessionRetryDecayS(3000, 100.0, 100.5), '500ms elapsed');
  CheckEqual(0, SessionRetryDecayS(3000, 100.0, 103.5), 'over window clamped');
  CheckEqual(0, SessionRetryDecayS(0, 100.0, 100.5), 'zero window');
  CheckEqual(3, SessionRetryDecayS(3000, 101.0, 100.0), 'clock regression guarded');
end;

{ G23 turn 进度：纯文本（非活跃即空；秒截断；默认状态行不自动拼接，
  显式开，故此处只直测纯面）。 }
procedure TestG23TurnProgress;
begin
  CheckEqual('', SessionTurnProgressText(False, 12.0), 'idle empty');
  CheckEqual('', SessionTurnProgressText(True, -1.0), 'negative clamped empty');
  CheckEqual('working 0s', SessionTurnProgressText(True, 0.2), 'zero sec');
  CheckEqual('working 12s', SessionTurnProgressText(True, 12.7), 'truncated');
end;

{ K84：picker 重命名——Ctrl+R 进子模态（编辑器预填当前题）→ 编辑 →
  Enter 提交回调收 (Id, 新题) 且列表即时刷新；Esc 取消；失败瞬态提示
  保持模式。opencode DialogSessionRename 锚（预填+confirm/cancel） }
type
  TK84RenameCapture = class
  public
    Id, Title: string;
    Calls: Integer;
    Ret: Boolean;
    function Rename(const AId, ANewTitle: string): Boolean;
  end;

function TK84RenameCapture.Rename(const AId, ANewTitle: string): Boolean;
begin
  Inc(Calls);
  Id := AId;
  Title := ANewTitle;
  Result := Ret;
end;

procedure TestK84PickerRename;
var
  Sess: TuiSession;
  Metas: TSessionMetaArray;
  Fx: array[0..3] of TTuiEffect;
  Cap: TK84RenameCapture;
  B: TBuffer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Cap := TK84RenameCapture.Create;
  try
    SetLength(Metas, 2);
    Metas[0].Id := 's1';
    Metas[0].Title := 'first';
    Metas[0].MessageCount := 3;
    Metas[1].Id := 's2';
    Metas[1].Title := 'second';
    Metas[1].MessageCount := 1;
    Sess.SetRecentPicker(Metas, '2026-08-25T00:00:00Z');
    Sess.OnPickerRename := @Cap.Rename;
    Cap.Ret := True;

    { Ctrl+R 进 rename 子模态，编辑器预填选中项当前题 }
    Sess.ApplyEvent(KeyCharEvent(Ord('r'), [kmCtrl]).Key, Fx);
    CheckTrue(Sess.PickerRenameMode, 'rename mode on');
    CheckEqual('first', Sess.PickerRenameText, 'prefilled title');

    { End 跳尾 + 追加字符 + Enter 提交——回调收 (s1, first!)，
      列表镜像即时更新，模式退出 }
    Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('!'), []).Key, Fx);
    CheckEqual('first!', Sess.PickerRenameText, 'edited text');
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckFalse(Sess.PickerRenameMode, 'mode off after submit');
    CheckEqual(Int64(1), Int64(Cap.Calls), 'one callback call');
    CheckEqual('s1', Cap.Id, 'callback id');
    CheckEqual('first!', Cap.Title, 'callback new title');

    { Esc 取消——无回调调用 }
    Sess.ApplyEvent(KeyCharEvent(Ord('r'), [kmCtrl]).Key, Fx);
    CheckTrue(Sess.PickerRenameMode, 'mode re-entered');
    Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    CheckFalse(Sess.PickerRenameMode, 'esc cancels');
    CheckEqual(Int64(1), Int64(Cap.Calls), 'no callback on cancel');

    { 失败路径：改题后提交、回调 False → 瞬态提示渲染 + 保持输入态可重试 }
    Cap.Ret := False;
    Sess.ApplyEvent(KeyCharEvent(Ord('r'), [kmCtrl]).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('?'), []).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckTrue(Sess.PickerRenameMode, 'stays in mode on failure');
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
    Sess.Render(B);
    CheckTrue(AnyRowHas(B, 'rename'), 'fail hint rendered');
    B.Free;
  finally
    Sess.Free;
    Cap.Free;
  end;
end;

{ K93：picker move 子模态——Ctrl+O 进（预填选中项当前物理根）→ 编辑 →
  Enter 提交回调收 (Id, WorkspaceKey, DstRoot) 三元组且列表行即时移除；
  Esc 取消零回调；失败瞬态提示保持模式可重试；同根幂等退出零回调。
  opencode dialog-move-session 锚（同项目目录迁移）。键位注记：Ctrl+M
  字节 13 与 Enter 同源（core ParseSingleByte 10/13→kcEnter）物理不可达，
  O=单字节空闲且无流控语义 }
type
  TK93MoveCapture = class
  public
    Id, WKey, Dst: string;
    WithChanges: Boolean;
    Outc: TSessionMoveOutcome;
    Calls: Integer;
    function Move(const AId, AWorkspaceKey, ADstRoot: string;
      AWithChanges: Boolean): TSessionMoveOutcome;
  end;

function TK93MoveCapture.Move(const AId, AWorkspaceKey, ADstRoot: string;
  AWithChanges: Boolean): TSessionMoveOutcome;
begin
  Inc(Calls);
  Id := AId;
  WKey := AWorkspaceKey;
  Dst := ADstRoot;
  WithChanges := AWithChanges;
  Result := Outc;
end;

procedure TestK93PickerMoveModal;
var
  Sess: TuiSession;
  Metas: TSessionMetaArray;
  Fx: array[0..3] of TTuiEffect;
  Cap: TK93MoveCapture;
  B: TBuffer;
  LI: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Cap := TK93MoveCapture.Create;
  try
    SetLength(Metas, 2);
    Metas[0].Id := 's1';
    Metas[0].Title := 'first';
    Metas[0].Root := 'k93lab/lab';
    Metas[0].WorkspaceKey := 'lab-key';
    Metas[0].MessageCount := 3;
    Metas[1].Id := 's2';
    Metas[1].Title := 'second';
    Metas[1].MessageCount := 1;
    Sess.SetRecentPicker(Metas, '2026-08-25T00:00:00Z');
    Sess.OnPickerMove := @Cap.Move;
    Cap.Outc := smoMoved;

    { Ctrl+O 进 move 子模态，编辑器预填选中项当前物理根 }
    Sess.ApplyEvent(KeyCharEvent(Ord('o'), [kmCtrl]).Key, Fx);
    CheckTrue(Sess.PickerMoveMode, 'move mode on');
    CheckEqual('k93lab/lab', Sess.PickerMoveText, 'prefilled root');

    { 跳尾去尾段改写 + Enter 提交——回调收三元组，模式退出 }
    Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
    for LI := 1 to 3 do
      Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
    CheckEqual('k93lab/', Sess.PickerMoveText, 'tail trimmed');
    Sess.ApplyEvent(KeyCharEvent(Ord('m'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('i'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('n'), []).Key, Fx);
    CheckEqual('k93lab/main', Sess.PickerMoveText, 'edited dst');
    { K99：Ctrl+T 随迁开关——开档渲染标记、关档复位，默认提交不带变更 }
    Sess.ApplyEvent(KeyCharEvent(Ord('t'), [kmCtrl]).Key, Fx);
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
    Sess.Render(B);
    CheckTrue(AnyRowHas(B, 'changes(ctrl+t)'), 'toggle-on marker rendered');
    B.Free;
    Sess.ApplyEvent(KeyCharEvent(Ord('t'), [kmCtrl]).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckFalse(Sess.PickerMoveMode, 'mode off after submit');
    CheckEqual(Int64(1), Int64(Cap.Calls), 'one callback call');
    CheckEqual('s1', Cap.Id, 'callback id');
    CheckEqual('lab-key', Cap.WKey, 'callback workspace key');
    CheckEqual('k93lab/main', Cap.Dst, 'callback dst root');
    CheckFalse(Cap.WithChanges, 'default submit without changes');

    { 成功后行从镜像移除：渲染不再含被移条目题，其余条目保留 }
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
    Sess.Render(B);
    CheckFalse(AnyRowHas(B, 'first'), 'moved row removed from list');
    CheckTrue(AnyRowHas(B, 'second'), 'other row kept');
    B.Free;

    { Esc 取消——无回调调用 }
    Sess.ApplyEvent(KeyCharEvent(Ord('o'), [kmCtrl]).Key, Fx);
    CheckTrue(Sess.PickerMoveMode, 'mode re-entered on remaining row');
    Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    CheckFalse(Sess.PickerMoveMode, 'esc cancels');
    CheckEqual(Int64(1), Int64(Cap.Calls), 'no callback on cancel');

    { 失败路径：改 dst 后提交、回调 smoFailed → 瞬态提示渲染 + 保持输入态可重试 }
    Cap.Outc := smoFailed;
    Sess.ApplyEvent(KeyCharEvent(Ord('o'), [kmCtrl]).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('t'), [kmCtrl]).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckTrue(Sess.PickerMoveMode, 'stays in mode on failure');
    CheckTrue(Cap.WithChanges, 'with-changes flag passed through');
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
    Sess.Render(B);
    CheckTrue(AnyRowHas(B, 'move'), 'fail hint rendered');
    B.Free;

    { 同根幂等：dst 与当前 Root 相同（含空 Root 预填直提）→ 温和退出零回调，
      行保留——域层同键幂等的 UI 镜像 }
    Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('o'), [kmCtrl]).Key, Fx);
    CheckTrue(Sess.PickerMoveMode, 'mode entered for idempotent case');
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckFalse(Sess.PickerMoveMode, 'same-root exits quietly');
    CheckEqual(Int64(2), Int64(Cap.Calls), 'no callback on same-root');
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
    Sess.Render(B);
    CheckTrue(AnyRowHas(B, 'second'), 'row kept on same-root exit');
    B.Free;

    { K100 部分成功：回调 smoMovedSourceDirty → 行移除（迁移已成立）+
      状态行瞬态提示源清理失败（不谎报全好） }
    Cap.Outc := smoMovedSourceDirty;
    Sess.ApplyEvent(KeyCharEvent(Ord('o'), [kmCtrl]).Key, Fx);
    CheckTrue(Sess.PickerMoveMode, 'mode entered for partial case');
    Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckFalse(Sess.PickerMoveMode, 'partial outcome closes modal');
    CheckEqual(Int64(3), Int64(Cap.Calls), 'partial callback invoked');
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
    Sess.Render(B);
    CheckFalse(AnyRowHas(B, 'second'), 'row removed on partial outcome');
    B.Free;
    { 提示走状态行前插段——picker 覆盖层后画会盖住底部行，故按 K83
      门测直测面断言文本而非扫屏 }
    CheckTrue(Pos('source cleanup failed', Sess.StatusLinePreview) > 0,
      'status hint shows residue');
  finally
    Sess.Free;
    Cap.Free;
  end;
end;

{ 刀 50：超上限取消——模态拷贝整条消息（超限的现实触发面：鼠标选区受
  视口宽×可见行约束天然小，整消息拷贝才可能 >kOsc52MaxBytes）→ sink 不
  调用、状态行反馈取消原因（用户以为已复制实则没有，必须可见）。 }
procedure TestCopyHintCapExceeded;
var
  Sess: TuiSession;
  B: TBuffer;
  Cap: TCopyCapture;
  Snap: TSessionSnapshot;
  Big: string;
  Fx: array[0..3] of TTuiEffect;
begin
  SetLength(Big, kOsc52MaxBytes + 1);
  FillChar(Big[1], System.Length(Big), 'x');
  Snap := Default(TSessionSnapshot);
  SetLength(Snap.Messages, 1);
  Snap.Messages[0].Id := 'u1';
  Snap.Messages[0].Role := mrUser;
  SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkText;
  Snap.Messages[0].Parts[0].Text := Big;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Cap := TCopyCapture.Create;
  Sess.CopySink := @Cap.Sink;
  Sess.ApplyClipboard(csOsc52);
  Sess.SetSnapshot(Snap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opens');
  Fx[0].Kind := efNone;
  Sess.ApplyMsg(TuiMsgModalAction(kModalActCopy), Fx);
  CheckEqual(0, System.Length(Cap.Texts), 'over-cap emits nothing');
  CheckEqual('已取消：超 100000 字节上限', Sess.CopyHint,
    'cap-cancel hint visible');
  Sess.Free;
  B.Free;
  Cap.Free;
end;

{ 刀 50：静默面——显式 off（用户选择）与空载荷（单击清选区交互噪声）
  不出 hint；纯函数边界直证。 }
procedure TestCopyHintSilentCases;
var
  Sess: TuiSession;
  B: TBuffer;
  Cap: TCopyCapture;
begin
  { off：拖选照常反色但零发射零 hint }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Cap := TCopyCapture.Create;
  Sess.CopySink := @Cap.Sink;
  Sess.ApplyClipboard(csOff);
  Sess.SetSnapshot(MakeSnap('ab cd'#10'ef gh'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 2, 0, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 3, 1, 1010);
  Sess.ApplyMouse(mkUp, mbLeft, 3, 1, 1020);
  CheckEqual(0, System.Length(Cap.Texts), 'off emits nothing');
  CheckEqual('', Sess.CopyHint, 'off stays silent');
  { 单击清选区（空载荷）→ 静默 }
  Sess.ApplyClipboard(csOsc52);
  Sess.ApplyMouse(mkDown, mbLeft, 0, 0, 3000);
  Sess.ApplyMouse(mkUp, mbLeft, 0, 0, 3010);
  CheckEqual('', Sess.CopyHint, 'empty selection silent');
  { 纯函数边界：空载荷 / cmNone / 失败态文案 }
  CheckEqual('', code888.tui.session.clipboard.TuiCopyHintText(cmOSC52, '', True, True), 'pure empty silent');
  CheckEqual('', code888.tui.session.clipboard.TuiCopyHintText(cmNone, 'abc', False, False),
    'pure cmNone silent');
  CheckEqual('复制失败', code888.tui.session.clipboard.TuiCopyHintText(cmExternal, 'abc', True, False),
    'pure failure text');
  CheckEqual('✓ 已复制 3 字节', code888.tui.session.clipboard.TuiCopyHintText(cmExternal, 'abc', True, True),
    'pure external confirmed text');
  B.Free;
  Sess.Free;
  Cap.Free;
end;

{ 刀 49：mermaid art 块相邻行选区导出——刀 48 tmux E2E 实证拖选 art 块后
  的 fake-reply 行（视图行 9）选中可见但复制静默。本测锁定语义：art 块
  相邻普通行的拖选释放复制与纯文本行为一致（sink 收到所见行文本）。 }
procedure TestMermaidAdjacentSelectionCopy;
var
  Sess: TuiSession;
  B: TBuffer;
  Snap: TSessionSnapshot;
  Cap: TCopyCapture;
  LR, LC: Integer;
begin
  Snap := Default(TSessionSnapshot);
  SetLength(Snap.Messages, 2);
  Snap.Messages[0].Id := 'u1';
  Snap.Messages[0].Role := mrUser;
  SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkText;
  Snap.Messages[0].Parts[0].Text :=
    '```mermaid'#10 + 'graph TD'#10 + '  A --> B'#10 + '```';
  Snap.Messages[1].Id := 'a1';
  Snap.Messages[1].Role := mrAssistant;
  SetLength(Snap.Messages[1].Parts, 1);
  Snap.Messages[1].Parts[0].Kind := pkText;
  Snap.Messages[1].Parts[0].Text := 'fake-reply';
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Cap := TCopyCapture.Create;
  Sess.CopySink := @Cap.Sink;
  Sess.ApplyClipboard(csOsc52);
  Sess.SetSnapshot(Snap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { 刀 49 诊断：模型几何（失败消息携带实际值定位断点） }
  CheckEqual(Int64(10), Sess.Model.TotalRows, 'diag total rows');
  CheckEqual(10, Sess.Model.LogicalLineCount, 'diag logical count');
  CheckEqual('fake-reply', Sess.Model.LogicalLineText(9), 'diag logical 9 text');
  if Sess.Model.ViewRowToLogicalPos(0, 9, 0, LR, LC) then
    CheckEqual(9, LR, 'diag view row 9 maps logical')
  else
    CheckTrue(False, 'diag view row 9 unmapped');
  { 刀 49 诊断：hover 路径（LocateViewPos）对行 10 的映射 }
  Sess.ApplyMouse(mkMoved, mbNone, 0, 10, 900);
  CheckEqual(10, Sess.HoverViewRow, 'diag hover view row');
  CheckEqual(10, Sess.HoverBufferRow, 'diag hover buffer row');
  { 拖选 fake-reply 行（逻辑行 9，列 0..9）→ 释放复制。
    刀 49：选区首行 ≠ 逻辑行 0 时导出曾为空（SelText 以绝对行号索引
    相对行数组）——回归门：相邻 art 块的中段拖选必须完整导出。
    S46：fake-reply 在视图行 10（窗顶行 +1）。 }
  Sess.ApplyMouse(mkDown, mbLeft, 0, 10, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 9, 10, 1010);
  CheckEqual('fake-reply', Sess.SelectionText,
    'adjacent row selection text visible');
  Sess.ApplyMouse(mkUp, mbLeft, 9, 10, 1020);
  CheckEqual(1, System.Length(Cap.Texts), 'adjacent row copy emitted');
  CheckEqual('fake-reply', Cap.Texts[0], 'adjacent row sink payload');
  Sess.Free;
  B.Free;
  Cap.Free;
end;

{ 刀 49：视口内内容行之下的空白区（AY ≥ 内容行数）鼠标映射失败——
  按下/拖动不得制造脏选区（Word 无符号哨兵曾使 LP.Y<0 死检查失效，
  Y=65535 的幽灵选区被创建）；随后正常拖选不受污染。 }
procedure TestUnmappedRowsNoGhostSelection;
var
  Sess: TuiSession;
  B: TBuffer;
  Snap: TSessionSnapshot;
  Cap: TCopyCapture;
begin
  Snap := Default(TSessionSnapshot);
  SetLength(Snap.Messages, 2);
  Snap.Messages[0].Id := 'u1';
  Snap.Messages[0].Role := mrUser;
  SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkText;
  Snap.Messages[0].Parts[0].Text :=
    '```mermaid'#10 + 'graph TD'#10 + '  A --> B'#10 + '```';
  Snap.Messages[1].Id := 'a1';
  Snap.Messages[1].Role := mrAssistant;
  SetLength(Snap.Messages[1].Parts, 1);
  Snap.Messages[1].Parts[0].Kind := pkText;
  Snap.Messages[1].Parts[0].Text := 'fake-reply';
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Cap := TCopyCapture.Create;
  Sess.CopySink := @Cap.Sink;
  Sess.ApplyClipboard(csOsc52);
  Sess.SetSnapshot(Snap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { 内容共 10 行，视口高 20 —— 行 15 未映射 }
  Sess.ApplyMouse(mkDown, mbLeft, 0, 15, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 9, 16, 1010);
  CheckEqual('', Sess.SelectionText, 'ghost selection must stay empty');
  Sess.ApplyMouse(mkUp, mbLeft, 9, 16, 1020);
  CheckEqual(0, System.Length(Cap.Texts), 'ghost selection copies nothing');
  { 同会话内正常拖选不受污染（S46：fake-reply 在视图行 10） }
  Sess.ApplyMouse(mkDown, mbLeft, 0, 10, 2000);
  Sess.ApplyMouse(mkDrag, mbLeft, 9, 10, 2010);
  Sess.ApplyMouse(mkUp, mbLeft, 9, 10, 2020);
  CheckEqual(1, System.Length(Cap.Texts), 'valid selection after ghost');
  CheckEqual('fake-reply', Cap.Texts[0], 'payload intact after ghost');
  Sess.Free;
  B.Free;
  Cap.Free;
end;

{ 刀 47：整图折叠切换——affordance 行标签区（列 < 12）单击 → 折叠
  （art → 1 摘要行 + affordance 行保留 + NodeHits 清空）；折叠态按钮
  复制源码仍可用；再点标签区 → 展开恢复（art + NodeHits）。 }
procedure TestMermaidFoldToggle;
var
  Sess: TuiSession;
  B: TBuffer;
  LJoined: string;
  I: Integer;
  LArtRowCnt: Integer;
  LAffRow: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap(
    '```mermaid'#10 +
    'graph TD'#10 + '  A --> B'#10 +
    '```'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LArtRowCnt := Sess.Model.BlockAt(0).MermaidAffords[0].Row;
  { 折叠前：art 可见 }
  LJoined := '';
  for I := 0 to 29 do
    LJoined := LJoined + RowAsString(B, I);
  CheckTrue(Pos('┌───┐', LJoined) > 0, 'art visible before fold');
  { 标签区单击（列 3，affordance 行 + S46 窗顶行）→ 折叠 }
  Sess.ApplyMouse(mkDown, mbLeft, 3, LArtRowCnt + 1, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 3, LArtRowCnt + 1, 0);
  Sess.Render(B);
  CheckEqual(2, System.Length(Sess.Model.BlockAt(0).Lines),
    'folded: 1 summary + 1 affordance');
  CheckEqual(0, System.Length(Sess.Model.BlockAt(0).MermaidNodeHits),
    'folded: node hits cleared');
  LJoined := '';
  for I := 0 to 29 do
    LJoined := LJoined + RowAsString(B, I);
  CheckTrue(Pos('▸', LJoined) > 0, 'fold summary visible');
  CheckTrue(Pos('◇ mermaid', LJoined) > 0, 'folded label kept');
  CheckTrue(Pos('[Copy Source]', LJoined) > 0, 'folded button kept');
  { 折叠态按钮区复制源码仍可用（affordance 行号已变 = 1——重取；视图 +1） }
  LAffRow := Sess.Model.BlockAt(0).MermaidAffords[0].Row;
  CheckEqual(1, LAffRow, 'folded affordance row moved to 1');
  Sess.ApplyMouse(mkDown, mbLeft, 12, LAffRow + 1, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 12, LAffRow + 1, 0);
  CheckEqual('graph TD'#10'  A --> B'#10, Sess.MermaidCopyPayload,
    'folded copy source still works');
  CheckEqual('', Sess.NodeCopyPayload, 'fold label no node copy');
  { 再点标签区（当前行 + S46 窗顶行）→ 展开恢复 }
  Sess.ApplyMouse(mkDown, mbLeft, 3, LAffRow + 1, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 3, LAffRow + 1, 0);
  Sess.Render(B);
  CheckEqual(LArtRowCnt + 1, System.Length(Sess.Model.BlockAt(0).Lines),
    'unfolded rows restored');
  CheckTrue(System.Length(Sess.Model.BlockAt(0).MermaidNodeHits) > 0,
    'unfolded node hits back');
  LJoined := '';
  for I := 0 to 29 do
    LJoined := LJoined + RowAsString(B, I);
  CheckTrue(Pos('┌───┐', LJoined) > 0, 'art visible after unfold');
  Sess.Free;
  B.Free;
end;

{ 刀 38：/mermaid 设置切换——无参 auto↔off 循环 + 带参三值 + 非法回退；
  reducer 改 State.RenderMermaid + efMermaidSetting 载荷；effect 消费
  （ApplyRenderMermaid）后既有块即时重投影（off 去 affordance 行，
  单击路由随 MermaidAffords 清空失效；auto/on 恢复可点）。 }
procedure TestMermaidSettingSlash;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
  LJoined: string;
  I: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap(
    '```mermaid'#10 +
    'graph TD'#10 + '  A --> B'#10 +
    '```'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { 默认 auto：affordance 行在渲染层可见 }
  LJoined := '';
  for I := 0 to 29 do
    LJoined := LJoined + RowAsString(B, I);
  CheckTrue(Pos('◇ mermaid', LJoined) > 0, 'auto shows affordance row');
  CheckTrue(Sess.RenderMermaidMode = rmAuto, 'default mode auto');
  { /mermaid 无参 → off：reducer 状态 + effect 载荷 }
  N := Sess.ApplyMsg(TuiMsgSlashCommand('/mermaid'), Fx);
  CheckTrue(N = 1, 'one effect');
  CheckTrue(Fx[0].Kind = efMermaidSetting, 'effect is mermaid setting');
  CheckEqual('off', Fx[0].Payload, 'toggle payload off');
  CheckTrue(Sess.RenderMermaidMode = rmOff, 'mode off after toggle');
  { loop 消费 effect → 既有块重投影：affordance 行消失。
    新帧 buffer（core 每帧 BeginFrame 重置；测试复用 buffer 会残留旧行） }
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.ApplyRenderMermaid(Fx[0].Payload);
  Sess.Render(B);
  LJoined := '';
  for I := 0 to 29 do
    LJoined := LJoined + RowAsString(B, I);
  CheckTrue(Pos('◇ mermaid', LJoined) = 0, 'off hides affordance row');
  CheckTrue(Pos('[Copy Source]', LJoined) = 0, 'off hides copy button');
  { off 下单击原按钮列（S46 +1）→ 无命中（MermaidAffords 清空） }
  Sess.ApplyMouse(mkDown, mbLeft, 15, 9, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 15, 9, 0);
  CheckEqual('', Sess.MermaidCopyPayload, 'off click no hit');
  { 再 /mermaid 无参 → auto：恢复 }
  N := Sess.ApplyMsg(TuiMsgSlashCommand('/mermaid'), Fx);
  CheckEqual('auto', Fx[0].Payload, 'toggle payload auto');
  CheckTrue(Sess.RenderMermaidMode = rmAuto, 'mode auto after toggle');
  Sess.ApplyRenderMermaid(Fx[0].Payload);
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LJoined := '';
  for I := 0 to 29 do
    LJoined := LJoined + RowAsString(B, I);
  CheckTrue(Pos('◇ mermaid', LJoined) > 0, 'auto restores affordance row');
  Sess.ApplyMouse(mkDown, mbLeft, 15, 9, 0);
  Sess.ApplyMouse(mkUp, mbLeft, 15, 9, 0);
  CheckEqual('graph TD'#10'  A --> B'#10, Sess.MermaidCopyPayload,
    'auto click hits again');
  { 带参三值：off / on（≡auto 显示）/ 非法 → auto }
  N := Sess.ApplyMsg(TuiMsgSlashCommand('/mermaid off'), Fx);
  CheckEqual('off', Fx[0].Payload, 'explicit off');
  CheckTrue(Sess.RenderMermaidMode = rmOff, 'explicit off mode');
  N := Sess.ApplyMsg(TuiMsgSlashCommand('/mermaid on'), Fx);
  CheckEqual('on', Fx[0].Payload, 'explicit on');
  CheckTrue(Sess.RenderMermaidMode = rmOn, 'explicit on mode');
  N := Sess.ApplyMsg(TuiMsgSlashCommand('/mermaid yes'), Fx);
  CheckEqual('auto', Fx[0].Payload, 'invalid -> auto');
  CheckTrue(Sess.RenderMermaidMode = rmAuto, 'invalid mode auto');
  Sess.Free;
  B.Free;
end;

{ K102：/status 运行时切换（状态行挂账「交互 toggle」清偿）——无参
  builtin↔off 循环 + off/on 显式 + 段集显式（宽容解析锚刀 40，未知段跳过）
  + 全未知保持现段集并提示合法名单；反馈经 efStatusNote → loop 消费
  SetCopyHint 状态行前插段。会话为唯一真源：mode/items 迁入 AState
  （reducer 直改，对齐刀 38 /mermaid 范式） }
procedure TestStatusSlashToggle;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    { 无参循环：builtin → off }
    N := Sess.ApplyMsg(TuiMsgSlashCommand('/status'), Fx);
    CheckTrue(N = 1, 'one effect');
    CheckTrue(Fx[0].Kind = efStatusNote, 'effect is status note');
    CheckTrue(Sess.StatusLineMode = slmOff, 'toggle -> off');
    CheckTrue(Pos('off', Fx[0].Payload) > 0, 'note says off');
    { 再无参：off → builtin；段集保持未设置（渲染层默认全套兜底） }
    N := Sess.ApplyMsg(TuiMsgSlashCommand('/status'), Fx);
    CheckTrue(Sess.StatusLineMode = slmBuiltin, 'toggle back -> builtin');
    CheckEqual(Int64(0), Int64(System.Length(Sess.StatusLineItems)),
      'unset items stay empty (renderer full-set fallback)');
    CheckTrue(Pos('status', Fx[0].Payload) > 0, 'note names mode');
    { 显式 off / on }
    Sess.ApplyMsg(TuiMsgSlashCommand('/status off'), Fx);
    CheckTrue(Sess.StatusLineMode = slmOff, 'explicit off');
    Sess.ApplyMsg(TuiMsgSlashCommand('/status on'), Fx);
    CheckTrue(Sess.StatusLineMode = slmBuiltin, 'explicit on');
    { 段集显式：宽容解析 + 非法段跳过 }
    Sess.ApplyMsg(TuiMsgSlashCommand('/status cwd,budget'), Fx);
    CheckTrue(Sess.StatusLineMode = slmBuiltin, 'items arg -> builtin');
    CheckEqual(Int64(2), Int64(System.Length(Sess.StatusLineItems)),
      'two segments');
    CheckTrue(Sess.StatusLineItems[0] = slCwd, 'first cwd');
    CheckTrue(Sess.StatusLineItems[1] = slBudget, 'second budget');
    Sess.ApplyMsg(TuiMsgSlashCommand('/status cwd,bogus,timer'), Fx);
    CheckEqual(Int64(2), Int64(System.Length(Sess.StatusLineItems)),
      'unknown skipped');
    CheckTrue(Sess.StatusLineItems[1] = slTimer, 'lenient keeps timer');
    { 全未知：保持现段集 + 提示带合法名单 }
    Sess.ApplyMsg(TuiMsgSlashCommand('/status bogus1,bogus2'), Fx);
    CheckEqual(Int64(2), Int64(System.Length(Sess.StatusLineItems)),
      'all-unknown keeps items');
    CheckTrue(Pos('state', Fx[0].Payload) > 0, 'hint lists valid names');
  finally
    Sess.Free;
  end;
end;

{ K103：command 型状态行——第七段 'command' 合法（/status command token）+ 段渲染
  （AInfo.CommandSeg 空跳过）+ TTuiStatusInfo/TTuiState 快照 CommandSeg + session
  ApplyStatusCommandOutput + off/无段隐藏≠烧进程（活性门）+ 默认零回归。 }
procedure TestStatusCommand;
var
  Sess: TuiSession;
  St: TTuiStatusInfo;
  Fx: array[0..3] of TTuiEffect;
  LJoined: string;
  LItems: TStatusLineItemArray;
  X: TStatusLineItem;
var
  F: TFakeK103;
begin
  { 七名解析：TryParse/Name/Default 零回归 }
  CheckEqual('command', StatusLineItemName(slCommand), 'name command');
  CheckTrue(TryParseStatusLineItem('command', X) and (X = slCommand), 'parse command');
  CheckFalse(TryParseStatusLineItem('Command', X), 'case-sensitive command');
  LItems := ParseStatusLineItems(['command', 'state']);
  CheckEqual(2, System.Length(LItems), 'parse command ordered');
  CheckTrue(LItems[0] = slCommand, 'first command');
  CheckTrue(HasStatusItem(LItems, slCommand), 'has command');
  CheckFalse(HasStatusItem(StatusLineItemsDefault, slCommand), 'default lacks command');
  CheckEqual(6, System.Length(StatusLineItemsDefault), 'default 6 (model appended)');
  CheckTrue(HasStatusItem(StatusLineItemsDefault, slModel), 'default carries model');

  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    { /status command token 合法（reducer 唯一真源，K102 范式） }
    Sess.ApplyMsg(TuiMsgSlashCommand('/status command'), Fx);
    CheckTrue(Sess.StatusLineMode = slmBuiltin, 'items -> builtin');
    CheckEqual(1, System.Length(Sess.StatusLineItems), '/status command items');
    CheckTrue(Sess.StatusLineItems[0] = slCommand, 'single command');
    Sess.ApplyMsg(TuiMsgSlashCommand('/status state,command'), Fx);
    CheckEqual(2, System.Length(Sess.StatusLineItems), 'two segs');
    CheckTrue(Sess.StatusLineItems[1] = slCommand, 'second command');
    { 渲染段：CommandSeg 空跳过，非空即现，顺序保持 }
    Sess.SetSnapshot(MakeSnap('hi'));
    St := Default(TTuiStatusInfo);
    St.State := 'running';
    Sess.UpdateStatus(St);
    SetLength(LItems, 1);
    LItems[0] := slCommand;
    Sess.ApplyStatusLine(slmBuiltin, LItems);
    CheckEqual('', Sess.StatusLinePreview, 'empty command skipped');
    Sess.ApplyStatusCommandOutput('hello-cmd');
    LJoined := Sess.StatusLinePreview;
    CheckTrue(Pos('hello-cmd', LJoined) > 0, 'command segment rendered');
    { 空 CommandSeg 跳过（既有渲染语义天然一致≈grok “行让出”） }
    Sess.ApplyStatusCommandOutput('');
    CheckEqual('', Sess.StatusLinePreview, 'empty again skipped');
    { off 门：slmOff 隐藏≠继续烧进程（渲染层空，Pump 活性门不 launch） }
    Sess.ApplyStatusCommandOutput('still-here');
    Sess.ApplyStatusLine(slmOff, LItems);
    CheckEqual('', Sess.StatusLinePreview, 'off hides command even if seg present');
    { 默认段集零回归：未设 items 时，默认全套不含 command }
    Sess.ApplyStatusLine(slmBuiltin, nil);
    CheckEqual(0, System.Length(Sess.StatusLineItems), 'nil items empty (renderer fallback)');
    CheckFalse(HasStatusItem(StatusLineItemsDefault, slCommand), 'fallback still lacks command');

    { Pump 活性判定：slmOff/无 slCommand 时不 launch（隐藏≠烧进程） }
    Sess.ApplyStatusCommandOutput('');
    F := TFakeK103.Create;
    try
      Sess.ConfigureStatusCommand('echo hi', '/tmp', 1);
      F.R := Sess.StatusRunner;
      F.Launches := 0; F.AutoFinish := True; F.Text := 't'; F.Err := '';
      Sess.StatusRunner.SetRunProc(@F.Start);
      { off → 不 launch }
      Sess.ApplyStatusLine(slmOff, LItems);
      Sess.PumpStatusCommand(0);
      CheckEqual(0, F.Launches, 'off no launch');
      { 无 slCommand 段 → 不 launch }
      SetLength(LItems, 1); LItems[0] := slState;
      Sess.ApplyStatusLine(slmBuiltin, LItems);
      Sess.PumpStatusCommand(1);
      CheckEqual(0, F.Launches, 'no slCommand no launch');
      { builtin + 含 slCommand → 首拉立即 }
      SetLength(LItems, 1); LItems[0] := slCommand;
      Sess.ApplyStatusLine(slmBuiltin, LItems);
      Sess.PumpStatusCommand(2);
      CheckEqual(1, F.Launches, 'active fires');
      CheckEqual('', Sess.StatusLinePreview, 'not yet delivered after launch tick');
      Sess.PumpStatusCommand(3);
      CheckEqual('t', Sess.StatusLinePreview, 'first deliver t');
      { 同值去重：interval 1, next due 4, launch same text, dedup keeps preview }
      Sess.PumpStatusCommand(4);
      CheckEqual(2, F.Launches, 'second launch same text');
      CheckEqual('t', Sess.StatusLinePreview, 'still t before absorb second');
      Sess.PumpStatusCommand(5);
      CheckEqual('t', Sess.StatusLinePreview, 'same value not redelivered (dedup)');
      { 变值再投 }
      F.Text := 'other';
      Sess.PumpStatusCommand(6);
      Sess.PumpStatusCommand(7);
      CheckTrue(Pos('other', Sess.StatusLinePreview) > 0, 'changed value updates');
      Sess.StatusRunner.SetRunProc(nil);
    finally
      F.Free;
    end;
  finally
    Sess.Free;
  end;
end;

{ K104-3 D2: UpdateViewport 透传 }
procedure TestUpdateViewportPassthrough;
var
  Sess: TuiSession;
  LItems: TStatusLineItemArray;
  I: Integer;
  S: string;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    SetLength(LItems, 1); LItems[0] := slCommand;
    Sess.ApplyStatusLine(slmBuiltin, LItems);
    Sess.ConfigureStatusCommand('echo $COLUMNS:$LINES', '/tmp', 1);
    Sess.UpdateViewport(80, 24);
    Sess.PumpStatusCommand(0);
    S := '';
    for I := 1 to 3000 do
    begin
      Sess.PumpStatusCommand(0.016 * I);
      S := Sess.StatusLinePreview;
      if Pos('80:24', S) > 0 then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
    end;
    CheckTrue(Pos('80:24', S) > 0, 'viewport passthrough injected');
    { zero viewport does not inject empty }
    Sess.UpdateViewport(0, 0);
    Sess.ConfigureStatusCommand('echo $COLUMNS:$LINES', '/tmp', 1);
    Sess.PumpStatusCommand(100);
    { second round with 0 should not inject 0:0, just empty or previous? we only ensure no crash and still pump }
    CheckTrue(True, 'zero viewport no crash');
  finally
    Sess.Free;
  end;
end;

{ K108：状态行 padding 0..16 钳制 + 渲染两侧留白（锚 grok MAX_PADDING_PER_SIDE） }
procedure TestStatusPaddingRender;
var
  Sess: TuiSession;
  B: TBuffer;
  St: TTuiStatusInfo;
  L: TTuiLayout;
  Y: Integer;
  Row0, Row4: string;
  P0, P4: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('pad'));
  St := Default(TTuiStatusInfo);
  St.State := 'idle';
  Sess.UpdateStatus(St);
  Sess.ApplyStatusLine(slmBuiltin, nil, -5);
  CheckEqual(0, Sess.State.StatusLine.Padding, 'pad clamp negative -> 0');
  Sess.ApplyStatusLine(slmBuiltin, nil, 20);
  CheckEqual(16, Sess.State.StatusLine.Padding, 'pad clamp 20 -> 16');
  Sess.ApplyStatusLine(slmBuiltin, nil, 0);
  CheckEqual(0, Sess.State.StatusLine.Padding, 'pad 0 stored');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  L := TuiLayout(100, 30, False, 1, False);
  Y := L.Status.Y;
  Row0 := RowAsString(B, Y);
  P0 := Pos('[idle]', Row0);
  B.Free;
  Sess.ApplyStatusLine(slmBuiltin, nil, 4);
  CheckEqual(4, Sess.State.StatusLine.Padding, 'pad 4 stored');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Row4 := RowAsString(B, Y);
  P4 := Pos('[idle]', Row4);
  CheckTrue(P0 > 0, 'pad0 has idle');
  CheckTrue(P4 > 0, 'pad4 has idle');
  CheckEqual(P0 + 4, P4, 'workbench pad shifts text by 4');
  B.Free;
  Sess.ApplyStatusLine(slmBuiltin, nil, 6);
  CheckEqual(6, Sess.State.StatusLine.Padding, 'pad 6 still');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Row4 := RowAsString(B, Y);
  CheckTrue(Pos('[idle]', Row4) > 0, 'pad6 still renders');
  Sess.Free;
  B.Free;
end;

{ 刀 40：状态行设置——ApplyStatusLine 注入 mode/items；渲染消费：
  默认 builtin + 默认段集 → '[running]' 文本在；timer 段 + TurnStartedAt +
  NowSeconds → 'timer=42s'；off → 状态行空（整行留白） }
procedure TestStatusLineApply;
var
  Sess: TuiSession;
  B: TBuffer;
  St: TTuiStatusInfo;
  LJoined: string;
  I: Integer;
  LItems: TStatusLineItemArray;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('hi'));
  St := Default(TTuiStatusInfo);
  St.State := 'running';
  Sess.UpdateStatus(St);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LJoined := '';
  for I := 0 to 29 do
    LJoined := LJoined + RowAsString(B, I);
  CheckTrue(Pos('[running]', LJoined) > 0, 'default builtin shows state');
  CheckTrue(Sess.StatusLineMode = slmBuiltin, 'default mode builtin');
  { timer 段：TurnStartedAt + NowSeconds → timer=42s }
  SetLength(LItems, 1);
  LItems[0] := slTimer;
  Sess.ApplyStatusLine(slmBuiltin, LItems);
  St.TurnStartedAt := 100;
  Sess.UpdateStatus(St);
  Sess.NowSeconds := 142;
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LJoined := '';
  for I := 0 to 29 do
    LJoined := LJoined + RowAsString(B, I);
  CheckTrue(Pos('timer=42s', LJoined) > 0, 'timer segment rendered');
  { off → 状态行空（无状态文本；行留白） }
  Sess.ApplyStatusLine(slmOff, LItems);
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LJoined := '';
  for I := 0 to 29 do
    LJoined := LJoined + RowAsString(B, I);
  CheckTrue(Pos('timer=', LJoined) = 0, 'off hides timer');
  CheckTrue(Pos('[running]', LJoined) = 0, 'off hides state text');
  CheckTrue(Sess.StatusLineMode = slmOff, 'mode off after apply');
  { items getter 镜像 }
  Sess.ApplyStatusLine(slmBuiltin, LItems);
  CheckTrue(Sess.StatusLineItems[0] = slTimer, 'items getter');
  Sess.Free;
  B.Free;
end;

{ B3a 门测：confirm 模态键位（y/Y/Enter 批准，Esc 拒绝，无关键忽略，
  Ctrl 组合穿透与无模态同路）+ B69：n 进拒绝理由输入态（字符累积/退格/
  Enter 提交附理由/Esc 空拒绝） }
procedure TestConfirmModalKeys;
var
  Sess, Ref: TuiSession;
  Fx, FxRef: array[0..3] of TTuiEffect;
  N, NRef, I: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('hello tui'));
  CheckFalse(Sess.ConfirmOpen, 'confirm closed initially');
  Sess.SetConfirmPending('__doom_loop__', 'doom loop detected: repeated tool bash');
  CheckTrue(Sess.ConfirmOpen, 'confirm open after pending');
  CheckEqual('__doom_loop__', Sess.ConfirmTool, 'tool kept as protocol value');
  CheckEqual('doom loop detected: repeated tool bash', Sess.ConfirmReason,
    'reason kept');
  { 无关键忽略 }
  N := Sess.ApplyEvent(KeyCharEvent(Ord('q'), []).Key, Fx);
  CheckEqual(0, N, 'unrelated key ignored');
  CheckTrue(Sess.ConfirmOpen, 'still open after unrelated key');
  { Ctrl+C 穿透：与无模态同路（同返回数 + 同 effect 种），模态不消费 }
  Ref := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Ref.SetSnapshot(MakeSnap('hello tui'));
  NRef := Ref.ApplyEvent(KeyCharEvent(Ord('c'), [kmCtrl]).Key, FxRef);
  N := Sess.ApplyEvent(KeyCharEvent(Ord('c'), [kmCtrl]).Key, Fx);
  CheckEqual(NRef, N, 'ctrl+c same count with/without modal');
  for I := 0 to N - 1 do
    CheckTrue(Fx[I].Kind = FxRef[I].Kind, 'ctrl+c same effect kind');
  CheckTrue(Sess.ConfirmOpen, 'still open after ctrl+c');
  Ref.Free;
  { Y 批准（大写） }
  N := Sess.ApplyEvent(KeyCharEvent(Ord('Y'), []).Key, Fx);
  CheckEqual(1, N, 'Y answers');
  CheckTrue(Fx[0].Kind = efAnswerConfirm, 'effect is answer-confirm');
  CheckEqual('approve', Fx[0].Payload, 'Y approves');
  CheckFalse(Sess.ConfirmOpen, 'closed after answer');
  { B69：n 进理由输入态（不立即应答）→ 打字 → Enter 提交附理由 }
  Sess.SetConfirmPending('bash', 'permission policy requires confirmation');
  N := Sess.ApplyEvent(KeyCharEvent(Ord('n'), []).Key, Fx);
  CheckEqual(0, N, 'n opens feedback input, no effect yet');
  CheckTrue(Sess.ConfirmOpen, 'still open in feedback input');
  N := Sess.ApplyEvent(KeyCharEvent(Ord('o'), []).Key, Fx);
  CheckEqual(0, N, 'typing emits no effect');
  N := Sess.ApplyEvent(KeyCharEvent(Ord('k'), []).Key, Fx);
  CheckEqual(0, N, 'typing emits no effect');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(1, N, 'enter submits deny');
  CheckTrue(Fx[0].Kind = efAnswerConfirm, 'effect is answer-confirm');
  CheckEqual('deny' + #10 + 'ok', Fx[0].Payload, 'feedback rides payload');
  CheckFalse(Sess.ConfirmOpen, 'closed after submit');
  { B69：输入态退格删字 + Esc 空拒绝 }
  Sess.SetConfirmPending('bash', 'permission policy requires confirmation');
  Sess.ApplyEvent(KeyCharEvent(Ord('n'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('y'), []).Key, Fx);
  N := Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
  CheckEqual(0, N, 'backspace emits no effect');
  { R-B33：拒绝输入态 Esc = 返回权限阶段（不再直接拒绝）；再 Esc 才拒绝。 }
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual(0, N, 'esc backs out of feedback');
  CheckTrue(Sess.ConfirmOpen, 'still open after backing out');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual(1, N, 'esc again answers');
  CheckEqual('deny', Fx[0].Payload, 'second esc denies');
  { Enter 批准 }
  Sess.SetConfirmPending('bash', 'permission policy requires confirmation');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(1, N, 'enter answers');
  CheckEqual('approve', Fx[0].Payload, 'enter approves');
  { Esc 拒绝 }
  Sess.SetConfirmPending('bash', 'permission policy requires confirmation');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual(1, N, 'esc answers');
  CheckEqual('deny', Fx[0].Payload, 'esc denies');
  { P3-bptui：断点命中无 Always——a 吞键零 effect，待决保持；
    y/Enter 放行一次，n/Esc 阻断本次 }
  Sess.SetConfirmPending('__breakpoint__:bash', 'breakpoint hit: bash');
  N := Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  CheckEqual(0, N, 'bp a swallowed, no effect');
  CheckTrue(Sess.ConfirmOpen, 'bp still open after a');
  N := Sess.ApplyEvent(KeyCharEvent(Ord('y'), []).Key, Fx);
  CheckEqual(1, N, 'bp y answers');
  CheckEqual('approve', Fx[0].Payload, 'bp y one-shot approve');
  Sess.SetConfirmPending('__breakpoint__:bash', 'breakpoint hit: bash');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(1, N, 'bp enter answers');
  CheckEqual('approve', Fx[0].Payload, 'bp enter one-shot approve');
  Sess.SetConfirmPending('__breakpoint__:bash', 'breakpoint hit: bash');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual(1, N, 'bp esc answers');
  CheckEqual('deny', Fx[0].Payload, 'bp esc denies');
  Sess.Free;
end;

{ B3a 门测：confirm 渲染盒（tool 哨兵展示/reason/批准拒绝键） }
procedure TestConfirmModalRender;
var
  Sess: TuiSession;
  B: TBuffer;
  LJoined: string;
  I: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.SetConfirmPending('__doom_loop__', 'doom loop detected: repeated tool bash');
  Sess.Render(B);
  LJoined := AllText(B);
  CheckTrue(Pos('doom-loop', LJoined) > 0, 'sentinel shown as doom-loop');
  CheckTrue(Pos('doomloopdetected', LJoined) > 0, 'reason shown');
  { 宽字符续格打断相邻汉字子串（RowAsString 逐格拼接）→ 单字 + ASCII 键断言 }
  { R-B33：卡片是两/三按钮，不再画 [y]/[n] 快捷键行；doom-loop 无 always。 }
  CheckTrue(Pos('拒绝', LJoined) > 0, 'deny button shown');
  CheckTrue(Pos('允许一次', LJoined) > 0, 'allow-once button shown');
  CheckTrue(Pos('始终允许', LJoined) = 0, 'doom-loop has no always button');
  CheckTrue(Pos('[y]', LJoined) = 0, 'no y key hint');
  CheckTrue(Pos('[n]', LJoined) = 0, 'no n key hint');
  Sess.Free;
  B.Free;
end;

{ P3-bptui 门测：断点命中渲染（'确认 · 断点 <id>' + 放行一次/阻断本次行，无 [a]） }
procedure TestBreakpointConfirmRender;
var
  Sess: TuiSession;
  B: TBuffer;
  LJoined: string;
  I: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.SetConfirmPending('__breakpoint__:bash', 'breakpoint hit: bash');
  Sess.Render(B);
  LJoined := AllText(B);
  CheckTrue(Pos('断点', LJoined) > 0, 'bp title shows breakpoint');
  CheckTrue(Pos('bash', LJoined) > 0, 'bp title shows id');
  CheckTrue(Pos('放行一次', LJoined) > 0, 'bp one-shot label shown');
  CheckTrue(Pos('阻断本次', LJoined) > 0, 'bp deny label shown');
  CheckTrue(Pos('始终允许', LJoined) = 0, 'bp hides always button');
  CheckTrue(Pos('[y]', LJoined) = 0, 'bp no key hint');
  Sess.Free;
  B.Free;
end;

{ B69 门测：confirm 理由输入态渲染（n 进入后输入行 + 提交提示） }
procedure TestConfirmFeedbackRender;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  LJoined: string;
  I: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.SetConfirmPending('bash', 'permission policy requires confirmation');
  Sess.ApplyEvent(KeyCharEvent(Ord('n'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('o'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('k'), []).Key, Fx);
  Sess.Render(B);
  LJoined := AllText(B);
  CheckTrue(Pos('>ok', LJoined) > 0, 'feedback input line shown');
  CheckTrue(Pos('拒绝并发送', LJoined) > 0, 'send-deny button shown');
  CheckTrue(Pos('返回', LJoined) > 0, 'back button shown');
  Sess.Free;
  B.Free;
end;

{ B78: efAnswerConfirm 载荷编解码契约直测（B69 单源解析 ConfirmFeedbackOf，
  发射见 EmitConfirmAnswer：approve → 'approve'；deny+理由 → 'deny'#10'理由'；
  空理由退化裸 'deny'）。拒因直达模型，解析错位即模型盲改重提——端到端
  modal 键位用例抓不住错位类（空理由/裸拒绝/approve 串味），此处钉死。 }
procedure TestConfirmFeedbackParse;
begin
  CheckEqual('', code888.tui.session.state.SessionConfirmFeedbackOf(''), 'empty payload');
  CheckEqual('', code888.tui.session.state.SessionConfirmFeedbackOf('approve'), 'approve carries none');
  CheckEqual('', code888.tui.session.state.SessionConfirmFeedbackOf('deny'), 'bare deny, no feedback');
  CheckEqual('too vague', code888.tui.session.state.SessionConfirmFeedbackOf('deny' + #10 + 'too vague'),
    'feedback verbatim');
  CheckEqual('', code888.tui.session.state.SessionConfirmFeedbackOf('deny' + #10), 'deny+newline, still none');
  CheckEqual('a' + #10 + 'b', code888.tui.session.state.SessionConfirmFeedbackOf('deny' + #10 + 'a' + #10 + 'b'),
    'multiline feedback kept whole');
  CheckEqual('太含糊，加步骤', code888.tui.session.state.SessionConfirmFeedbackOf('deny' + #10 + '太含糊，加步骤'),
    'utf8 feedback byte-verbatim');
  CheckEqual('', code888.tui.session.state.SessionConfirmFeedbackOf('denyX'), 'near-prefix not deny');
  CheckEqual('', code888.tui.session.state.SessionConfirmFeedbackOf('xdeny' + #10 + 'y'), 'head-anchored');
  CheckEqual('', code888.tui.session.state.SessionConfirmFeedbackOf('DENY' + #10 + 'y'), 'case-sensitive');
end;

{ B82: 拒因提交归一化直测（SubmitConfirmDeny：去首尾空/纯空退化裸拒绝/
  200 字节 cap 端到端；B69 链最后一处无钉逻辑，走真实 ApplyEvent 键路） }
procedure TestConfirmDenySubmitNormalize;
var
  Sess: TuiSession;
  Fx: array[0..3] of TTuiEffect;
  N, I: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('hello tui'));
  { 首尾空 strip 后附载 }
  Sess.SetConfirmPending('bash', 'permission policy requires confirmation');
  Sess.ApplyEvent(KeyCharEvent(Ord('n'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord(' '), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('o'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('k'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord(' '), []).Key, Fx);
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(1, N, 'enter submits deny');
  CheckEqual('deny' + #10 + 'ok', Fx[0].Payload, 'surrounding blank trimmed');
  { 纯空退化裸拒绝（不断出 'deny'#10'   ' 污模型） }
  Sess.SetConfirmPending('bash', 'permission policy requires confirmation');
  Sess.ApplyEvent(KeyCharEvent(Ord('n'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord(' '), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord(' '), []).Key, Fx);
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(1, N, 'enter submits blank deny');
  CheckEqual('deny', Fx[0].Payload, 'blank-only degrades to bare deny');
  { 200 字节 cap 端到端（键入 250 生效 200） }
  Sess.SetConfirmPending('bash', 'permission policy requires confirmation');
  Sess.ApplyEvent(KeyCharEvent(Ord('n'), []).Key, Fx);
  for I := 1 to 250 do
    Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(1, N, 'enter submits capped deny');
  CheckEqual(200, System.Length(code888.tui.session.state.SessionConfirmFeedbackOf(Fx[0].Payload)),
    'feedback capped at 200 bytes');
  Sess.Free;
end;

{ B3a 附带回归：出队计数如实（Alt+↑ 根导航 / picker Home-End / 模态拷贝
  均为纯状态零 effect；此前谎报致 loop 消费未填充 Fx——Alt+↑ 真机
  EAccessViolation，冒烟 8.4a 定点崩） }
procedure TestEffectCountIntegrity;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  Metas: TSessionMetaArray;
  A: array of TMessage;
  S: TSessionSnapshot;
  L: TAnsiLineArray;
  N, I: Integer;
begin
  { Alt+↑ 根导航：双根长会话，视口顶在末根 → 跳前一根，如实 0 }
  SetLength(A, 4);
  A[0].Id := 'u1'; A[0].Role := mrUser;
  SetLength(A[0].Parts, 1); A[0].Parts[0] := MakeTextPart('第一');
  A[1].Id := 'a1'; A[1].Role := mrAssistant; A[1].Phase := mpFinalAnswer;
  SetLength(A[1].Parts, 1); A[1].Parts[0] := MakeTextPart('答一');
  A[2].Id := 'u2'; A[2].Role := mrUser;
  SetLength(A[2].Parts, 1); A[2].Parts[0] := MakeTextPart('第二');
  A[3].Id := 'a2'; A[3].Role := mrAssistant; A[3].Phase := mpFinalAnswer;
  SetLength(A[3].Parts, 1); A[3].Parts[0] := MakeTextPart('答二');
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 4);
  for I := 0 to 3 do
    S.Messages[I] := A[I];
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  L := Default(TAnsiLineArray);
  System.SetLength(L, 30);
  for I := 0 to 29 do
    L[I].Chars := 'more row ' + IntToStr(I);
  Sess.Model.AppendLines('a2', L);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  N := Sess.ApplyEvent(KeyCodeEvent(kcUp, [kmAlt]).Key, Fx);
  CheckEqual(0, N, 'alt-up nav reports zero effects');
  CheckTrue(Sess.State.View.Mode = smFixed, 'nav still jumps');
  Sess.Free;
  B.Free;
  { picker Home/End：纯状态，零 effect（此前谎报 1） }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('k'));
  System.SetLength(Metas, 3);
  for I := 0 to 2 do
  begin
    Metas[I].Id := 's' + IntToStr(I);
    Metas[I].MessageCount := I + 1;
    Metas[I].UpdatedAt := '2026-08-23T10:00:00';
  end;
  Sess.SetRecentPicker(Metas, '2026-08-23T12:00:00');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
  CheckEqual(0, N, 'picker end reports zero effects');
  CheckEqual(2, Sess.State.Recent.Sel, 'end still jumps last');
  N := Sess.ApplyEvent(KeyCodeEvent(kcHome, []).Key, Fx);
  CheckEqual(0, N, 'picker home reports zero effects');
  CheckEqual(0, Sess.State.Recent.Sel, 'home still jumps first');
  Sess.Free;
  { 模态拷贝：剪贴板 IO 无出队（此前不置 Result，未定义计数） }
  Sess := MakeTreeSession;
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opened');
  N := Sess.ApplyMsg(TuiMsgModalAction(kModalActCopy), Fx);
  CheckEqual(0, N, 'modal copy reports zero effects');
  Sess.Free;
end;

{ B4：todo 子视图导航（↑↓/Home/End，空 composer 才生效；纯状态零 effect；
  选中 ❯ / 全完成紧凑 / 溢出 +N more；composer 非空让位编辑） }
procedure TestTodoSubviewNav;
var
  Sess: TuiSession;
  B: TBuffer;
  LT: TTodoItemArray;
  Fx: array[0..3] of TTuiEffect;
  N, I: Integer;
  LJoined: string;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('hello tui'));
  System.SetLength(LT, 3);
  LT[0].Status := 'pending'; LT[0].Content := 'first'; LT[0].Priority := 'medium';
  LT[1].Status := 'in_progress'; LT[1].Content := 'second'; LT[1].Priority := 'medium';
  LT[2].Status := 'completed'; LT[2].Content := 'third'; LT[2].Priority := 'medium';
  Sess.UpdateTodo(LT);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  CheckTrue(Sess.State.Subview = svTodo, 'in todo subview');
  { 初选首行 }
  CheckEqual(0, Sess.TodoSel, 'initial selection first');
  Sess.Render(B);
  CheckTrue(Pos('❯', RowText(B, 25)) > 0, 'marker on first row');
  { ↓×2 到末，钳制不回绕；全程零 effect }
  N := Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckEqual(0, N, 'down reports zero effects');
  CheckEqual(1, Sess.TodoSel, 'down moves');
  N := Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckEqual(2, Sess.TodoSel, 'down reaches last');
  N := Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckEqual(0, N, 'down at last still zero');
  CheckEqual(2, Sess.TodoSel, 'down clamps at last');
  Sess.Render(B);
  CheckTrue(Pos('❯', RowText(B, 27)) > 0, 'marker follows to third row');
  { ↑ 回并 Home/End 首尾 }
  N := Sess.ApplyEvent(KeyCodeEvent(kcUp, []).Key, Fx);
  CheckEqual(0, N, 'up reports zero effects');
  CheckEqual(1, Sess.TodoSel, 'up moves');
  N := Sess.ApplyEvent(KeyCodeEvent(kcHome, []).Key, Fx);
  CheckEqual(0, N, 'home reports zero effects');
  CheckEqual(0, Sess.TodoSel, 'home jumps first');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
  CheckEqual(2, Sess.TodoSel, 'end jumps last');
  N := Sess.ApplyEvent(KeyCodeEvent(kcUp, []).Key, Fx);
  CheckEqual(1, Sess.TodoSel, 'up from last');
  Sess.Free;
  { composer 非空 → 让位编辑，选中不动 }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('hello tui'));
  Sess.UpdateTodo(LT);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.ApplyMsg(TuiMsgTypeChar('x'), Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckEqual(0, Sess.TodoSel, 'non-empty composer keeps selection');
  Sess.Free;
  { 换新清单钳制选中 }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('hello tui'));
  Sess.UpdateTodo(LT);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
  CheckEqual(2, Sess.TodoSel, 'at last before shrink');
  System.SetLength(LT, 1);
  Sess.UpdateTodo(LT);
  CheckEqual(0, Sess.TodoSel, 'shrink clamps selection');
  Sess.Free;
  { 全完成紧凑行 }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('hello tui'));
  System.SetLength(LT, 2);
  LT[0].Status := 'completed'; LT[0].Content := 'a'; LT[0].Priority := 'medium';
  LT[1].Status := 'cancelled'; LT[1].Content := 'b'; LT[1].Priority := 'medium';
  Sess.UpdateTodo(LT);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LJoined := '';
  for I := 0 to 29 do
    LJoined := LJoined + RowText(B, I);
  CheckTrue(Pos('全部完成', LJoined) > 0, 'all-done compact row');
  Sess.Free;
  { 溢出 +N more }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('hello tui'));
  System.SetLength(LT, 10);
  for I := 0 to 9 do
  begin
    LT[I].Status := 'pending';
    LT[I].Content := 'item' + IntToStr(I);
    LT[I].Priority := 'medium';
  end;
  Sess.UpdateTodo(LT);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  Sess.ApplyMsg(TuiMsgSimple(taSubviewNext), Fx);
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LJoined := '';
  for I := 0 to 29 do
    LJoined := LJoined + RowText(B, I);
  CheckTrue(Pos('more', LJoined) > 0, 'overflow shows more');
  Sess.Free;
  B.Free;
end;

{ t15：复核差异全经 IWorkspaceRead 桥接（会话零直连；Fake 注入可测） }

type
  TReviewRestoreCap = class
  public
    Calls: Integer;
    LastPatch: string;
    ErrRet: string;
    RaiseIt: Boolean;
    function Restore(const APatch: string): string;
  end;

function TReviewRestoreCap.Restore(const APatch: string): string;
begin
  Inc(Calls);
  LastPatch := APatch;
  if RaiseIt then
    raise Exception.Create('kaput');
  Result := ErrRet;
end;

type
  TThrowRead = class(TInterfacedObject, IWorkspaceRead)
  public
    function RepoDiscover(const AStartPath: string): string;
    function DiffQuery(const AWorkRoot, ARef: string;
      out AHunks: TWorkspaceDiffHunkArray; out AError: string): Boolean;
  end;

function TThrowRead.RepoDiscover(const AStartPath: string): string;
begin
  Result := '';
end;

function TThrowRead.DiffQuery(const AWorkRoot, ARef: string;
  out AHunks: TWorkspaceDiffHunkArray; out AError: string): Boolean;
begin
  AHunks := nil;
  AError := '';
  raise Exception.Create('kaboom');
end;

function ReviewOverlayText(ASess: TuiSession): string;
var
  B: TBuffer;
  LJoined: string;
  I: Integer;
begin
  Result := '';
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  try
    ASess.Render(B);
    for I := 0 to B.Height - 1 do
      LJoined := LJoined + #10 + RowAsString(B, I);
    Result := LJoined;
  finally
    B.Free;
  end;
end;

procedure FillT15Hunks(out AHunks: TWorkspaceDiffHunkArray);
begin
  System.SetLength(AHunks, 2);
  AHunks[0].FileOld := 'a.txt';
  AHunks[0].FileNew := 'a.txt';
  AHunks[0].OldStart := 1;
  AHunks[0].OldCount := 2;
  AHunks[0].NewStart := 1;
  AHunks[0].NewCount := 2;
  AHunks[0].Header := '@@ -1,2 +1,2 @@';
  System.SetLength(AHunks[0].Lines, 2);
  AHunks[0].Lines[0] := ' ctx';
  AHunks[0].Lines[1] := '-old';
  AHunks[1].FileOld := 'b.txt';
  AHunks[1].FileNew := 'b.txt';
  AHunks[1].OldStart := 1;
  AHunks[1].OldCount := 1;
  AHunks[1].NewStart := 1;
  AHunks[1].NewCount := 1;
  AHunks[1].Header := '@@ -1,1 +1,1 @@';
  System.SetLength(AHunks[1].Lines, 0);
end;

{ 成功映射：DiffQuery(WorkRoot,'HEAD') + 空 hunk 过滤 + 文件映射 }
procedure TestReviewDiffViaBridge;
var
  Sess: TuiSession;
  F: TFakeRuntimePort;
  RI: IWorkspaceRead;
  H: TWorkspaceDiffHunkArray;
  R: string;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  F := TFakeRuntimePort.Create;
  try
    RI := F as IWorkspaceRead;
    FillT15Hunks(H);
    F.FakeDiffOk := True;
    F.FakeDiffHunks := H;
    Sess.SetSnapshot(MakeSnap('review probe a.txt'));
    Sess.SetWorkRoot(PathJoin2(GetTempDir, 'code888-t15-root'));
    Sess.SetWorkspaceRead(RI);
    Sess.OpenReviewDiff;
    CheckTrue(Sess.ReviewOpen, 'review opens via bridge');
    CheckEqual(PathJoin2(GetTempDir, 'code888-t15-root'), F.DiffQueryRoots[0], 'bridge gets work root');
    CheckEqual('HEAD', F.DiffQueryRefs[0], 'bridge ref HEAD');
    CheckEqual(3, Sess.ReviewRowCount, 'one hunk = header + 2 lines');
    R := ReviewOverlayText(Sess);
    CheckTrue(Pos('a.txt', R) > 0, 'mapped file shown');
    CheckTrue(Pos('b.txt', R) = 0, 'empty hunk filtered');
  finally
    Sess.Free;
    RI := nil;
  end;
end;

{ t13g 端到端：光标的「>」标记与焦点高亮必须落在**同一行**。
  '>' 由 ReviewRenderRows 按 **hunk 下标**烤进行文本，渲染侧的焦点样式按
  **展平行下标**上色——两个索引空间。对错了不会报错，只会让标记和高亮分家：
  光标在第 2 个 hunk 时，'>' 在第 3 行、焦点样式却画在第 1 行（前一 hunk 的
  一条差异正文上）。纯函数门测（test_review 的 cursor hunk -> row mapping）
  绿不代表接线对了，这条走真渲染面。 }
procedure TestReviewCursorRowAlign;
var
  Sess: TuiSession;
  F: TFakeRuntimePort;
  RI: IWorkspaceRead;
  H: TWorkspaceDiffHunkArray;
  B: TBuffer;
  Th: TTuiTheme;
  FStyle: TStyle;
  S: string;
  I, X, RMark, RFocus: Integer;
  C: PCell;
  HasFocus: Boolean;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  FStyle := ThemeStyleFocus(Th);
  { 两个 hunk 各带 2 行正文 → 展平行 0..5：行 0/3 是 hunk 头，
    行 1,2/4,5 是差异正文。hunk1 的头在**第 3 行**。 }
  System.SetLength(H, 2);
  H[0].FileOld := 'p.txt'; H[0].FileNew := 'p.txt';
  H[0].OldStart := 1; H[0].OldCount := 2;
  H[0].NewStart := 1; H[0].NewCount := 2;
  H[0].Header := '@@ -1,2 +1,2 @@';
  System.SetLength(H[0].Lines, 2);
  H[0].Lines[0] := ' ctx';
  H[0].Lines[1] := '-old';
  H[1].FileOld := 'q.txt'; H[1].FileNew := 'q.txt';
  H[1].OldStart := 7; H[1].OldCount := 2;
  H[1].NewStart := 7; H[1].NewCount := 2;
  H[1].Header := '@@ -7,2 +7,2 @@';
  System.SetLength(H[1].Lines, 2);
  H[1].Lines[0] := ' ctx2';
  H[1].Lines[1] := '-old2';
  Sess := TuiSession.Create(Th);
  F := TFakeRuntimePort.Create;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  try
    RI := F as IWorkspaceRead;
    F.FakeDiffOk := True;
    F.FakeDiffHunks := H;
    Sess.SetSnapshot(MakeSnap('review align probe'));
    Sess.SetWorkRoot(PathJoin2(GetTempDir, 'code888-t13g-root'));
    Sess.SetWorkspaceRead(RI);
    Sess.OpenReviewDiff;
    CheckTrue(Sess.ReviewOpen, 'review opens');
    CheckEqual(6, Sess.ReviewRowCount, 'two hunks x (header + 2) = 6 rows');
    { 光标下移一个 hunk → 落在展平行 3，不是 1 }
    Sess.ReviewKeyEvent(rkDown, Fx);
    Sess.Render(B);
    RMark := -1;
    RFocus := -1;
    for I := 0 to B.Height - 1 do
    begin
      S := RowAsString(B, I);
      HasFocus := False;
      for X := 0 to B.Width - 1 do
      begin
        C := B.CellAt(X, I);
        if (C <> nil) and ColorEquals(C^.Fg, FStyle.Fg) and
           ColorEquals(C^.Bg, FStyle.Bg) then
        begin
          HasFocus := True;
          Break;
        end;
      end;
      if HasFocus then
        RFocus := I;
      if (RMark < 0) and (Pos('>[', S) > 0) and (Pos('q.txt', S) > 0) then
        RMark := I;
    end;
    CheckTrue(RMark >= 0, 'cursor mark on the q.txt hunk header');
    CheckTrue(RFocus >= 0, 'some row painted in focus style');
    CheckEqual(RMark, RFocus,
      'cursor mark and highlight on the same row (was: mark row 3, focus row 1)');
  finally
    B.Free;
    Sess.Free;
    { F 由 RI 这个接口引用持有——**不要 F.Free()**：先 Free 再让接口归零
      就是拿已释放的对象去减引用计数，FPC 抛 EInvalidPointer（实测整条套件
      在这里中止）。同款测试一律把 F 的所有权交给接口。 }
    RI := nil;
  end;
end;

{ 错误映射：非仓/打开失败/空根/nil 桥全收敛行内诊断 }
procedure TestReviewDiffErrors;var
  Sess: TuiSession;
  F: TFakeRuntimePort;
  RI: IWorkspaceRead;
  R: string;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  F := TFakeRuntimePort.Create;
  try
    RI := F as IWorkspaceRead;
    F.FakeDiffOk := False;
    F.FakeDiffError := 'not a git repository: /tmp/t15-root';
    Sess.SetSnapshot(MakeSnap('review probe not-repo'));
    Sess.SetWorkRoot(PathJoin2(GetTempDir, 'code888-t15-root'));
    Sess.SetWorkspaceRead(RI);
    Sess.OpenReviewDiff;
    CheckTrue(Sess.ReviewOpen, 'failure still opens empty overlay');
    R := ReviewOverlayText(Sess);
    CheckTrue(Pos('not a git repository', R) > 0, 'not-repo message kept');
    CheckTrue(Pos('diff failed', R) = 0, 'not-repo not mislabelled');
  finally
    Sess.Free;
    RI := nil;
  end;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  F := TFakeRuntimePort.Create;
  try
    RI := F as IWorkspaceRead;
    F.FakeDiffOk := False;
    F.FakeDiffError := 'open failed: /tmp/x';
    Sess.SetSnapshot(MakeSnap('review probe open fail'));
    Sess.SetWorkRoot(PathJoin2(GetTempDir, 'code888-t15-x'));
    Sess.SetWorkspaceRead(RI);
    Sess.OpenReviewDiff;
    R := ReviewOverlayText(Sess);
    CheckTrue(Pos('diff failed: open failed', R) > 0, 'open error surfaces');
  finally
    Sess.Free;
    RI := nil;
  end;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  F := TFakeRuntimePort.Create;
  try
    RI := F as IWorkspaceRead;
    F.FakeDiffOk := False;
    F.FakeDiffError := 'empty work root';
    Sess.SetSnapshot(MakeSnap('review probe empty root'));
    Sess.SetWorkspaceRead(RI);
    Sess.OpenReviewDiff;
    R := ReviewOverlayText(Sess);
    CheckTrue(Pos('not a git repository', R) > 0, 'empty root maps not-repo');
  finally
    Sess.Free;
    RI := nil;
  end;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    Sess.SetSnapshot(MakeSnap('review probe nil bridge'));
    Sess.SetWorkRoot(PathJoin2(GetTempDir, 'code888-t15-root'));
    Sess.OpenReviewDiff;
    CheckTrue(Sess.ReviewOpen, 'nil bridge opens empty');
    R := ReviewOverlayText(Sess);
    CheckTrue(Pos('not a git repository', R) > 0, 'nil bridge fail-closed');
  finally
    Sess.Free;
  end;
end;

{ 桥抛异常 → 行内诊断，不抛穿透 }
procedure TestReviewDiffThrow;
var
  Sess: TuiSession;
  RI: IWorkspaceRead;
  R: string;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  RI := TThrowRead.Create as IWorkspaceRead;
  try
    Sess.SetSnapshot(MakeSnap('review probe throw'));
    Sess.SetWorkRoot(PathJoin2(GetTempDir, 'code888-t15-root'));
    Sess.SetWorkspaceRead(RI);
    Sess.OpenReviewDiff;
    CheckTrue(Sess.ReviewOpen, 'throw still opens empty');
    R := ReviewOverlayText(Sess);
    CheckTrue(Pos('HOOK-THROW:kaboom', R) > 0, 'throw surfaces');
  finally
    Sess.Free;
    RI := nil;
  end;
end;

{ 恢复成功：toggle 露出 reverse-patch → 钩子落盘 → 关闭 }
procedure TestReviewRestoreOk;
var
  Sess: TuiSession;
  F: TFakeRuntimePort;
  RI: IWorkspaceRead;
  Cap: TReviewRestoreCap;
  Fx: array[0..3] of TTuiEffect;
  H: TWorkspaceDiffHunkArray;
  N: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  F := TFakeRuntimePort.Create;
  Cap := TReviewRestoreCap.Create;
  try
    RI := F as IWorkspaceRead;
    FillT15Hunks(H);
    System.SetLength(H, 1);
    F.FakeDiffOk := True;
    F.FakeDiffHunks := H;
    Sess.SetSnapshot(MakeSnap('review probe restore'));
    Sess.SetWorkRoot(PathJoin2(GetTempDir, 'code888-t15-root'));
    Sess.SetWorkspaceRead(RI);
    Sess.OnReviewRestore := @Cap.Restore;
    Sess.OpenReviewDiff;
    CheckTrue(Sess.ReviewOpen, 'open before restore');
    N := Sess.ReviewKeyEvent(rkToggle, Fx);
    CheckEqual(0, N, 'toggle reports zero');
    N := Sess.ReviewKeyEvent(rkAccept, Fx);
    CheckEqual(0, N, 'accept with restore reports zero');
    CheckEqual(1, Cap.Calls, 'restore called once');
    CheckTrue(Pos('+old', Cap.LastPatch) > 0, 'reverse patch carries +old');
    CheckFalse(Sess.ReviewOpen, 'closed after restore ok');
  finally
    Sess.Free;
    RI := nil;
    Cap.Free;
  end;
end;

{ 恢复失败全路径：钩子诊断/nil 钩子/钩子抛异常 → 驻留 + Decision 复位 }
procedure TestReviewRestoreFail;
var
  Sess: TuiSession;
  F: TFakeRuntimePort;
  RI: IWorkspaceRead;
  Cap: TReviewRestoreCap;
  Fx: array[0..3] of TTuiEffect;
  H: TWorkspaceDiffHunkArray;
  R: string;
  N: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  F := TFakeRuntimePort.Create;
  Cap := TReviewRestoreCap.Create;
  try
    RI := F as IWorkspaceRead;
    FillT15Hunks(H);
    System.SetLength(H, 1);
    F.FakeDiffOk := True;
    F.FakeDiffHunks := H;
    Cap.ErrRet := 'boom';
    Sess.SetSnapshot(MakeSnap('review probe restore fail'));
    Sess.SetWorkRoot(PathJoin2(GetTempDir, 'code888-t15-root'));
    Sess.SetWorkspaceRead(RI);
    Sess.OnReviewRestore := @Cap.Restore;
    Sess.OpenReviewDiff;
    Sess.ReviewKeyEvent(rkToggle, Fx);
    N := Sess.ReviewKeyEvent(rkReject, Fx);
    CheckEqual(0, N, 'failed restore reports zero');
    CheckTrue(Sess.ReviewOpen, 'stays open after failed restore');
    R := ReviewOverlayText(Sess);
    CheckTrue(Pos('restore failed: boom', R) > 0, 'hook error surfaces');
    N := Sess.ReviewKeyEvent(rkAbort, Fx);
    CheckEqual(1, N, 'decision reset allows abort');
    CheckEqual(Ord(efCancelRun), Ord(Fx[0].Kind), 'abort cancels run');
    CheckFalse(Sess.ReviewOpen, 'abort closes');
  finally
    Sess.Free;
    RI := nil;
    Cap.Free;
  end;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  F := TFakeRuntimePort.Create;
  try
    RI := F as IWorkspaceRead;
    FillT15Hunks(H);
    System.SetLength(H, 1);
    F.FakeDiffOk := True;
    F.FakeDiffHunks := H;
    Sess.SetSnapshot(MakeSnap('review probe nil hook'));
    Sess.SetWorkRoot(PathJoin2(GetTempDir, 'code888-t15-root'));
    Sess.SetWorkspaceRead(RI);
    Sess.OpenReviewDiff;
    Sess.ReviewKeyEvent(rkToggle, Fx);
    Sess.ReviewKeyEvent(rkAccept, Fx);
    CheckTrue(Sess.ReviewOpen, 'nil hook stays open');
    R := ReviewOverlayText(Sess);
    CheckTrue(Pos('restore failed: workspace bridge unavailable', R) > 0,
      'nil hook fail-closed');
  finally
    Sess.Free;
    RI := nil;
  end;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  F := TFakeRuntimePort.Create;
  Cap := TReviewRestoreCap.Create;
  try
    RI := F as IWorkspaceRead;
    FillT15Hunks(H);
    System.SetLength(H, 1);
    F.FakeDiffOk := True;
    F.FakeDiffHunks := H;
    Cap.RaiseIt := True;
    Sess.SetSnapshot(MakeSnap('review probe hook throw'));
    Sess.SetWorkRoot(PathJoin2(GetTempDir, 'code888-t15-root'));
    Sess.SetWorkspaceRead(RI);
    Sess.OnReviewRestore := @Cap.Restore;
    Sess.OpenReviewDiff;
    Sess.ReviewKeyEvent(rkToggle, Fx);
    Sess.ReviewKeyEvent(rkAccept, Fx);
    CheckTrue(Sess.ReviewOpen, 'throw hook stays open');
    R := ReviewOverlayText(Sess);
    CheckTrue(Pos('HOOK-THROW:kaput', R) > 0, 'hook throw surfaces');
  finally
    Sess.Free;
    RI := nil;
    Cap.Free;
  end;
end;

{ 会话接受记忆：后续 /review 直开空态提示，不再碰桥 }
procedure TestReviewSessionAccept;
var
  Sess: TuiSession;
  F: TFakeRuntimePort;
  RI: IWorkspaceRead;
  Fx: array[0..3] of TTuiEffect;
  H: TWorkspaceDiffHunkArray;
  R: string;
  CallsBefore: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  F := TFakeRuntimePort.Create;
  try
    RI := F as IWorkspaceRead;
    FillT15Hunks(H);
    System.SetLength(H, 1);
    F.FakeDiffOk := True;
    F.FakeDiffHunks := H;
    Sess.SetSnapshot(MakeSnap('review probe session memory'));
    Sess.SetWorkRoot(PathJoin2(GetTempDir, 'code888-t15-root'));
    Sess.SetWorkspaceRead(RI);
    Sess.OpenReviewDiff;
    Sess.ReviewKeyEvent(rkSessionAccept, Fx);
    CheckFalse(Sess.ReviewOpen, 'session-accept closes');
    CallsBefore := System.Length(F.DiffQueryRoots);
    Sess.SetWorkspaceRead(nil);
    Sess.OpenReviewDiff;
    CheckTrue(Sess.ReviewOpen, 'memory opens hint');
    R := ReviewOverlayText(Sess);
    CheckTrue(Pos('session-accepted', R) > 0, 'memory hint shown');
    CheckEqual(Int64(CallsBefore), Int64(System.Length(F.DiffQueryRoots)),
      'memory skips bridge');
  finally
    Sess.Free;
    RI := nil;
  end;
end;

{ S45n：编辑器**消息**派发缝（`ApplyMsg` → `MsgEditorCb` → keyroute 的
  `EditorDispatch`）。

  这条缝的来历：S45n 把 `TuiSession.DispatchMsgToEditor`（打字 / 退格 / 光标
  移动三条）并进了 `code888.tui.session.keyroute` 的 `EditorDispatch`——它和
  键路里那段键盘侧（`FEditor.HandleKey`）是同一个域的两半。**负例实测发现这条
  缝此前没有任何门测覆盖**：把 `taBackspace` 分支的
  `SessionComposerDeleteBackward` 换成 `SessionComposerMove(FEditor, 0)`
  （退格变空操作）后，136 条用例**纹丝不动**——因为既有退格用例走的全是键盘侧
  `Key(kcBackspace, …)`，不经过消息侧。

  根因不是「测试写漏了一条」，而是**生产路径上目前也没有人在用这条缝**：
  `TuiMsgTypeChar` / `TuiMsgComposerMove` 两个构造器除本仓 `code888.tui.app`
  的定义外**零生产调用点**（只有 `tests/tui/test_app.lpr` 拿它们测纯面
  `TuiDispatchMsg`，而那条测试用的是自己现造的编辑器回调，不经 `MsgEditorCb`）。
  真实打字走 `KeyOp` 的 `FEditor.HandleKey`。

  所以这里补的是**缝本身的门测**，不是某个既有行为的补测：三条分支各钉住
  （打字 / 光标移动 / 退格，另加退格在头的边界），断言的是「消息进编辑器 →
  composer 状态同步回来」这条链。补完之后 `taBackspace` 负例会真的转红。
  缝有没有生产调用者，是另一件事，挂 ROADMAP。
}
procedure TestEditorMsgDispatch;
var
  Sess: TuiSession;
  Fx: array[0..7] of TTuiEffect;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('editor msg dispatch probe'));

  { ① 打字：消息侧必须落到编辑器并同步回 composer 状态（这条同时钉住
    `FPaste.SyncComposer` 那一行——删掉它 State.Composer.Input.Text 不动） }
  Sess.ApplyMsg(TuiMsgTypeChar('x'), Fx);
  CheckEqual('x', Sess.State.Composer.Input.Text,
    'editor msg: type char reaches composer');
  Sess.ApplyMsg(TuiMsgTypeChar('y'), Fx);
  CheckEqual('xy', Sess.State.Composer.Input.Text,
    'editor msg: second char appends');

  { ② 光标移动：先退一格，再在**中间**插字——这条钉住 `SessionComposerMove`
    （换成不动光标的实现时终值会是 "xya" 而不是 "xay"，本条即红）。 }
  Sess.ApplyMsg(TuiMsgComposerMove(-1), Fx);
  Sess.ApplyMsg(TuiMsgTypeChar('a'), Fx);
  CheckEqual('xay', Sess.State.Composer.Input.Text,
    'editor msg: cursor move then insert at cursor');

  { ③ 退格：逐格删光标前的码位。这条钉住 `SessionComposerDeleteBackward`
    ——换成 Move/空操作时第一条即红。

    **光标语义（本轮实测钉住，勿凭直觉改）**：退格 = 删光标前一个码位 + 光标
    左移一格；光标在 0 时退格**不动**（不越界、不向前删）。于是从 "xay"
    （光标在 2）连按退格依次得到 "xy"（光标 1）→ "y"（光标 0）→ "y" → "y"。
    想删干净得先把光标移回尾——下面用 `taComposerMove` 的正向，顺便把
    `MoveRight` 那半边也钉住。 }
  Sess.ApplyMsg(TuiMsgSimple(taBackspace), Fx);
  CheckEqual('xy', Sess.State.Composer.Input.Text,
    'editor msg: backspace deletes before cursor');
  Sess.ApplyMsg(TuiMsgSimple(taBackspace), Fx);
  CheckEqual('y', Sess.State.Composer.Input.Text,
    'editor msg: backspace again deletes next char');
  Sess.ApplyMsg(TuiMsgSimple(taBackspace), Fx);
  CheckEqual('y', Sess.State.Composer.Input.Text,
    'editor msg: backspace at head does not delete forward');
  Sess.ApplyMsg(TuiMsgSimple(taBackspace), Fx);
  CheckEqual('y', Sess.State.Composer.Input.Text,
    'editor msg: backspace at head is a no-op');
  Sess.ApplyMsg(TuiMsgComposerMove(1), Fx);
  Sess.ApplyMsg(TuiMsgSimple(taBackspace), Fx);
  CheckEqual('', Sess.State.Composer.Input.Text,
    'editor msg: move right then backspace drains to empty');
  Sess.ApplyMsg(TuiMsgSimple(taBackspace), Fx);
  CheckEqual('', Sess.State.Composer.Input.Text,
    'editor msg: backspace on empty is a no-op');

  Sess.Free;
end;

{ K4 close: TUI 三视图 view-model（permission/plan/question 薄装配 + consent 门）。 }
procedure TestK4PermView;
var
  M: TPermViewModel;
begin
  M := MakePermViewModel('Exec', 'rm -rf /tmp', True, True, True);
  CheckEqual('确认 · Exec', PermViewTitle(M), 'perm title');
  CheckTrue(PermViewLegible(M), 'perm legible');
  CheckTrue(PermViewCanAccept(M), 'perm accepts when all true');
  M.LegiblePainted := False;
  CheckFalse(PermViewCanAccept(M), 'perm illegible never accepts');
  M := MakePermViewModel('Exec', '', True, True, True);
  CheckFalse(PermViewLegible(M), 'empty reason illegible');
end;

procedure TestK4PlanView;
var
  M: TPlanViewModel;
begin
  M := MakePlanViewModel('plan', 'step1', True, True, True);
  CheckTrue(PlanViewLegible(M), 'plan legible');
  CheckTrue(PlanViewCanAccept(M), 'plan accepts');
  M.NeedConfirm := False;
  CheckFalse(PlanViewCanAccept(M), 'plan no-confirm needs no accept');
end;

procedure TestK4QuestionView;
var
  M: TQuestionViewModel;
begin
  M := MakeQuestionViewModel('q', 'pick one', 2, 1, True, True, True);
  CheckTrue(QuestionViewSelectionOk(M), 'selection in range');
  CheckTrue(QuestionViewCanAccept(M), 'question accepts');
  M.Selected := 5;
  CheckFalse(QuestionViewSelectionOk(M), 'selection out of range');
  CheckFalse(QuestionViewCanAccept(M), 'bad selection never accepts');
end;

{ T10：沙箱档位面——三档名/描述非空互异 + CanAccept 档位门控差异
  （合法模型三档全接受；LegiblePainted 挂空旗模型仅 Full 拒收 = 加严实质）。 }
procedure TestT10TierSwitch;
var
  M, Legal, Spoof: TApprovalViewModel;
begin
  CheckEqual('read-only', ApprovalTierName(atReadOnly), 'tier name ro');
  CheckEqual('workbench', ApprovalTierName(atWorkbench), 'tier name wb');
  CheckEqual('full', ApprovalTierName(atFull), 'tier name full');
  CheckTrue(ApprovalTierDesc(atReadOnly) <> '', 'tier desc ro non-empty');
  CheckTrue(ApprovalTierDesc(atWorkbench) <> '', 'tier desc wb non-empty');
  CheckTrue(ApprovalTierDesc(atFull) <> '', 'tier desc full non-empty');
  CheckTrue(ApprovalTierDesc(atReadOnly) <> ApprovalTierDesc(atWorkbench),
    'tier desc ro/wb differ');
  CheckTrue(ApprovalTierDesc(atWorkbench) <> ApprovalTierDesc(atFull),
    'tier desc wb/full differ');
  { 旧构造默认 atReadOnly（零行为变更）。 }
  M := MakeApprovalViewModel(apPermission, 't', 'b', 0, -1, True, True, True);
  CheckTrue(M.Tier = atReadOnly, 'make defaults to read-only');
  { 合法模型：三档全接受。 }
  Legal := MakeApprovalViewModel(apPermission, 't', 'b', 0, -1,
    True, True, True);
  CheckTrue(ApprovalCanAccept(Legal), 'legal read-only accepts');
  CheckTrue(ApprovalCanAccept(ApprovalWithTier(Legal, atWorkbench)),
    'legal workbench accepts');
  CheckTrue(ApprovalCanAccept(ApprovalWithTier(Legal, atFull)),
    'legal full accepts');
  { 空旗模型（Body='' 实不可读，旗仍 True）：低档信旗接受，Full 重算拒收。 }
  Spoof := MakeApprovalViewModel(apPermission, 't', '', 0, -1,
    True, True, True);
  CheckTrue(ApprovalCanAccept(Spoof), 'spoofed read-only trusts flag');
  CheckTrue(ApprovalCanAccept(ApprovalWithTier(Spoof, atWorkbench)),
    'spoofed workbench trusts flag');
  CheckFalse(ApprovalCanAccept(ApprovalWithTier(Spoof, atFull)),
    'spoofed full re-verifies legibility');
end;

{ T10：hunk 策略键——稳定（同输入同键）+ 区分（Path/Accepted 任一不同即异键）。 }
procedure TestT10HunkPolicyKey;
var
  A, B: TApprovalHunkPolicy;
  K1, K2: string;
begin
  A.Path := 'src/a.pas';
  A.Accepted := True;
  K1 := ApprovalHunkPolicyKey(A);
  K2 := ApprovalHunkPolicyKey(A);
  CheckTrue(K1 <> '', 'hunk key non-empty');
  CheckEqual(K1, K2, 'hunk key stable');
  CheckTrue(Pos('src/a.pas', K1) > 0, 'hunk key carries path');
  B.Path := 'src/a.pas';
  B.Accepted := False;
  CheckTrue(ApprovalHunkPolicyKey(B) <> K1, 'hunk key differs by accepted');
  B.Path := 'src/b.pas';
  B.Accepted := True;
  CheckTrue(ApprovalHunkPolicyKey(B) <> K1, 'hunk key differs by path');
end;

{ T10：fail-closed 探针——非法组合全 True（必落 read-only 展示），合法 False。 }
{ T4 补刀：复制出口决策三分支纯函数直测（无 IO；TClipOpCtl.Copy 的判据单源）。
  reject = 不合格（超限/空/cmNone）附取消 hint；sink = 合格且有钩子附送达 hint；
  core = 合格无钩子，hint 空待真发射回填。 }
procedure TestCopyDecideBranches;
var
  LHint: string;
  LBig: string;
begin
  CheckTrue(code888.tui.session.clipboard.TuiCopyDecide(cmOSC52, 'x', False, LHint) = ckeCore, 'eligible no sink goes core');
  CheckEqual('', LHint, 'core branch defers hint');
  CheckTrue(code888.tui.session.clipboard.TuiCopyDecide(cmOSC52, 'x', True, LHint) = ckeSink, 'eligible with sink');
  CheckTrue(LHint <> '', 'sink branch carries delivered hint');
  SetLength(LBig, CODE888_TUI_OSC52_MAX_BYTES + 1);
  FillChar(LBig[1], System.Length(LBig), 'x');
  CheckTrue(code888.tui.session.clipboard.TuiCopyDecide(cmOSC52, LBig, True, LHint) = ckeReject, 'over cap rejected even with sink');
  CheckTrue(LHint <> '', 'reject branch carries cancel hint');
  CheckTrue(code888.tui.session.clipboard.TuiCopyDecide(cmNone, 'x', True, LHint) = ckeReject, 'cmNone rejected');
  CheckTrue(code888.tui.session.clipboard.TuiCopyDecide(cmOSC52, '', True, LHint) = ckeReject, 'empty rejected');
end;

procedure TestT10FailClosed;
var
  M: TApprovalViewModel;
begin
  M := MakeApprovalViewModel(apPermission, 't', 'b', 0, -1, False, True, True);
  CheckTrue(ApprovalFailClosed(M), 'denied allowed is refused');
  M := MakeApprovalViewModel(apPermission, 't', 'b', 0, -1, True, True, False);
  CheckTrue(ApprovalFailClosed(M), 'illegible flag is refused');
  M := MakeApprovalViewModel(apPermission, 't', 'b', 0, -1,
    False, False, False);
  CheckTrue(ApprovalFailClosed(M), 'all illegal is refused');
  M := MakeApprovalViewModel(apPermission, 't', 'b', 0, -1, True, True, True);
  CheckFalse(ApprovalFailClosed(M), 'legal is not refused');
  { 探针只看 Allowed/LegiblePainted：NeedConfirm=False 不触发（既有语义保持）。 }
  M := MakeApprovalViewModel(apPermission, 't', 'b', 0, -1, True, False, True);
  CheckFalse(ApprovalFailClosed(M), 'need-confirm alone is not refused');
end;

{ T9：全局搜索回退面——Fallback 子串命中/空 query 空 hits/上限截断 }
procedure TestGlobalSearchRecallFallback;
var
  Msgs: array of string;
  Hits: TGlobalSearchHits;
  I: Integer;
begin
  System.SetLength(Msgs, 4);
  Msgs[0] := 'fix build error';
  Msgs[1] := 'BUILD passed';
  Msgs[2] := 'unrelated note';
  Msgs[3] := 'rebuild cache';
  Hits := GlobalSearchFallback(Msgs, 'build');
  CheckEqual(3, System.Length(Hits), 'fallback hits 3 lines');
  CheckEqual(0, Hits[0], 'hit line 0');
  CheckEqual(1, Hits[1], 'hit line 1 case-insensitive');
  CheckEqual(3, Hits[2], 'hit line 3 substring');
  Hits := GlobalSearchFallback(Msgs, '');
  CheckEqual(0, System.Length(Hits), 'empty query empty hits');
  Hits := GlobalSearchFallback(Msgs, '   ');
  CheckEqual(0, System.Length(Hits), 'blank query empty hits');
  { 上限截断：60 行全命中 → FtsCapHits 截断到 kFtsRecallMax }
  System.SetLength(Msgs, 60);
  for I := 0 to 59 do
    Msgs[I] := 'needle ' + IntToStr(I);
  Hits := GlobalSearchFallback(Msgs, 'needle');
  CheckEqual(kFtsRecallMax, System.Length(Hits), 'fallback capped at recall max');
  CheckEqual(0, Hits[0], 'capped first');
  CheckEqual(kFtsRecallMax - 1, Hits[kFtsRecallMax - 1], 'capped last');
end;

{ T9：全局搜索状态机——SetQuery→Done/Fail/SelMove 钳界/Visible 切片 }
procedure TestGlobalSearchStateMachine;
var
  S: TGlobalSearchState;
  Ids: array of Integer;
  Vis: TGlobalSearchHits;
  I: Integer;
begin
  S := GlobalSearchInit;
  CheckTrue(S.Phase = gsEmpty, 'init empty');
  GlobalSearchSetQuery(S, '');
  CheckTrue(S.Phase = gsEmpty, 'empty query stays empty');
  CheckEqual(0, System.Length(S.Hits), 'empty query zero hits');
  GlobalSearchSetQuery(S, 'build');
  CheckTrue(S.Phase = gsLoading, 'query enters loading');
  CheckEqual('build', S.Query, 'query kept');
  { Done 落 hits；空 hits 仍 gsDone（展示面画空态） }
  System.SetLength(Ids, 8);
  for I := 0 to 7 do
    Ids[I] := I * 10;
  GlobalSearchDone(S, Ids);
  CheckTrue(S.Phase = gsDone, 'done after fetch');
  CheckEqual(8, System.Length(S.Hits), 'done keeps hits');
  CheckEqual(30, S.Hits[3], 'hits passthrough');
  CheckEqual(0, S.Sel, 'done resets sel');
  GlobalSearchSelMove(S, 99);
  CheckEqual(7, S.Sel, 'sel clamps at tail');
  GlobalSearchSelMove(S, -99);
  CheckEqual(0, S.Sel, 'sel clamps at head');
  GlobalSearchSelMove(S, 3);
  CheckEqual(3, S.Sel, 'sel moves inside');
  { 可视切片：8 hits 选尾，上限 6 → 末 6 行（picker 6 行口径） }
  GlobalSearchSelMove(S, 99);
  Vis := GlobalSearchVisible(S, 6);
  CheckEqual(6, System.Length(Vis), 'visible capped at 6');
  CheckEqual(20, Vis[0], 'visible window ends at sel');
  CheckEqual(70, Vis[5], 'visible tail');
  GlobalSearchSelMove(S, -99);
  Vis := GlobalSearchVisible(S, 6);
  CheckEqual(0, Vis[0], 'visible head at sel 0');
  CheckEqual(50, Vis[5], 'visible first page tail');
  { 空 Done 仍 gsDone；非 Done 态 SelMove/Visible 惰性 }
  System.SetLength(Ids, 0);
  GlobalSearchDone(S, Ids);
  CheckTrue(S.Phase = gsDone, 'empty done still done');
  CheckEqual(0, System.Length(S.Hits), 'empty done zero hits');
  GlobalSearchSelMove(S, 1);
  CheckEqual(0, S.Sel, 'sel inert on empty done');
  GlobalSearchSetQuery(S, 'x');
  GlobalSearchSelMove(S, 1);
  CheckEqual(0, S.Sel, 'sel inert while loading');
  Vis := GlobalSearchVisible(S, 6);
  CheckEqual(0, System.Length(Vis), 'visible empty off done');
  GlobalSearchFail(S, 'io');
  CheckTrue(S.Phase = gsError, 'fail phase');
  CheckEqual('io', S.ErrMsg, 'fail keeps errmsg');
  CheckEqual(0, System.Length(S.Hits), 'fail clears hits');
  GlobalSearchSelMove(S, 1);
  CheckEqual(0, S.Sel, 'sel inert on error');
end;

{ L4 视口驱动行数：缺省 6，高屏放大、矮屏收缩（同一 (len,sel,area) 推导的行数面） }
procedure TestGlobalSearchVisibleRows;
begin
  CheckEqual(6, GlobalSearchVisibleRows(0), 'non-positive area keeps default');
  CheckEqual(6, GlobalSearchVisibleRows(8), 'short area keeps default');
  CheckEqual(6, GlobalSearchVisibleRows(10), 'below 20 keeps default');
  CheckEqual(10, GlobalSearchVisibleRows(24), 'tall area grows to cap');
  CheckEqual(10, GlobalSearchVisibleRows(60), 'high area capped');
  CheckEqual(1, GlobalSearchVisibleRows(1, 1), 'min 1 row');
end;

{ L4 接线：RenderOverlay 的可视上限表达式（GlobalSearchVisible +
  GlobalSearchVisibleRows(Scrollback.Height)）走 shipped 组合——12 命中、
  选中末位时矮区只露 6、高区露 10（缺省 6 不变）。 }
procedure TestGlobalSearchRowsWired;
var
  S: TGlobalSearchState;
  Ids: array of Integer;
  I: Integer;
begin
  System.SetLength(Ids, 12);
  for I := 0 to 11 do
    Ids[I] := I;
  S := GlobalSearchInit;
  GlobalSearchSetQuery(S, 'build');
  GlobalSearchDone(S, Ids);
  S.Sel := 11;
  CheckEqual(6, System.Length(GlobalSearchVisible(S,
    GlobalSearchVisibleRows(10))), 'short area shows 6');
  CheckEqual(10, System.Length(GlobalSearchVisible(S,
    GlobalSearchVisibleRows(30))), 'tall area shows 10');
end;

{ L5 宽高分流（shipped Render 路径）：仅变高不重排（Generation 不变，
  偏移保持），变宽重算 wrap（Generation 递增）+ 重钉锚点。
  跳过机制注：Render 内无 rewrap 条件分支——每帧无条件调 SetWrapWidth，
  高变跳过靠 scrollback.model 同宽幂等早退（删早退即高变也 Inc Gen，本测试即红）。 }
procedure TestResizeSplit;
var
  Sess: TuiSession;
  B: TBuffer;
  G0, G1: Int64;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap(StringOfChar('x', 110)));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  G0 := Sess.Model.Generation;
  B.Free;
  { 仅变高：wrap 不变，不重排 }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 40), TCell(CELL_EMPTY));
  Sess.Render(B);
  G1 := Sess.Model.Generation;
  CheckEqual(G0, G1, 'height-only keeps wrap (no rewrap)');
  B.Free;
  { 变宽：wrap 100→120，重算 }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 40), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.Model.Generation > G1, 'width change rewraps');
  Sess.Free;
  B.Free;
end;

{ T9/F7：子代理面板三态——PhaseText 五分支文案断言 }
procedure TestSubagentTriState;
var
  S: TGlobalSearchState;
  Ids: array of Integer;
begin
  S := GlobalSearchInit;
  CheckEqual('搜索会话内容 · 输入关键字', GlobalSearchPhaseText(S), 'empty text');
  GlobalSearchSetQuery(S, 'build');
  CheckEqual('搜索中…', GlobalSearchPhaseText(S), 'loading text');
  GlobalSearchFail(S, 'timeout');
  CheckEqual('搜索失败：timeout', GlobalSearchPhaseText(S), 'error text');
  System.SetLength(Ids, 0);
  GlobalSearchDone(S, Ids);
  CheckEqual('无匹配 · 换个关键字', GlobalSearchPhaseText(S), 'done-empty text');
  System.SetLength(Ids, 2);
  Ids[0] := 1;
  Ids[1] := 3;
  GlobalSearchDone(S, Ids);
  CheckEqual('2 个匹配', GlobalSearchPhaseText(S), 'done-count text');
end;

{ U1：Run 取数装配——空 home 索引未命中，回退 Fallback 全量扫召回
  （Run 内首个 GlobalSearchFetchIds 调用点，空 home 即回退分支） }
procedure TestGlobalSearchRunFallback;
var
  S: TGlobalSearchState;
  Msgs: array of string;
  Ctl: TNodeModalCtl;
  St: TGlobalSearchState;
begin
  System.SetLength(Msgs, 4);
  Msgs[0] := 'fix build error';
  Msgs[1] := 'BUILD passed';
  Msgs[2] := 'unrelated note';
  Msgs[3] := 'rebuild cache';
  S := GlobalSearchInit;
  GlobalSearchSetQuery(S, 'build');
  CheckTrue(S.Phase = gsLoading, 'run precondition loading');
  GlobalSearchRun(S, '', '', Msgs);
  CheckTrue(S.Phase = gsDone, 'run lands done');
  CheckEqual('build', S.Query, 'run keeps query');
  CheckEqual(3, System.Length(S.Hits), 'run fallback hits 3');
  CheckEqual(0, S.Hits[0], 'run hit 0');
  CheckEqual(1, S.Hits[1], 'run hit 1 case-insensitive');
  CheckEqual(3, S.Hits[2], 'run hit 3 substring');
  { 薄包装同路：ctl RunQuery 空 home 亦回退召回 }
  Ctl := TNodeModalCtl.Create(nil, nil, nil, nil,
    TuiThemeBuild(ttGrokNight), nil, nil, nil, nil, nil, nil, nil, nil, nil);
  try
    Ctl.GlobalSearchOpen('build');
    Ctl.GlobalSearchRunQuery('', '', Msgs);
    St := Ctl.GlobalSearchState;
    CheckTrue(St.Phase = gsDone, 'ctl run lands done');
    CheckEqual(3, System.Length(St.Hits), 'ctl run fallback hits 3');
  finally
    Ctl.Free;
  end;
end;

{ U1：Run 空/白查询 no-op（保持 gsEmpty，不进取数） }
procedure TestGlobalSearchRunEmptyNoop;
var
  S: TGlobalSearchState;
  Msgs: array of string;
begin
  System.SetLength(Msgs, 1);
  Msgs[0] := 'hello';
  S := GlobalSearchInit;
  GlobalSearchSetQuery(S, '');
  GlobalSearchRun(S, '', '', Msgs);
  CheckTrue(S.Phase = gsEmpty, 'empty run stays empty');
  CheckEqual(0, System.Length(S.Hits), 'empty run zero hits');
  S := GlobalSearchInit;
  GlobalSearchSetQuery(S, '   ');
  GlobalSearchRun(S, '', '', Msgs);
  CheckTrue(S.Phase = gsEmpty, 'blank run stays empty');
  CheckEqual(0, System.Length(S.Hits), 'blank run zero hits');
end;

{ U1：JumpToSel 越界/空态 no-op（零 effect，不崩；会话→树映射未立前
  树外命中诚实 no-op，见 U1-search.md） }
procedure TestGlobalSearchJumpNoop;
var
  Ctl: TNodeModalCtl;
  Fx: array[0..3] of TTuiEffect;
  Ids: array of Integer;
begin
  Ctl := TNodeModalCtl.Create(nil, nil, nil, nil,
    TuiThemeBuild(ttGrokNight), nil, nil, nil, nil, nil, nil, nil, nil, nil);
  try
    Fx[0].Kind := efNone;
    Ctl.GlobalSearchJumpToSel(Fx);
    CheckTrue(Fx[0].Kind = efNone, 'empty jumps no-op');
    Ctl.GlobalSearchOpen('build');
    Fx[0].Kind := efNone;
    Ctl.GlobalSearchJumpToSel(Fx);
    CheckTrue(Fx[0].Kind = efNone, 'loading jumps no-op');
    System.SetLength(Ids, 0);
    Ctl.GlobalSearchFinish(Ids);
    Fx[0].Kind := efNone;
    Ctl.GlobalSearchJumpToSel(Fx);
    CheckTrue(Fx[0].Kind = efNone, 'done-empty jumps no-op');
    System.SetLength(Ids, 1);
    Ids[0] := 9999;
    Ctl.GlobalSearchFinish(Ids);
    Fx[0].Kind := efNone;
    Ctl.GlobalSearchJumpToSel(Fx);
    CheckTrue(Fx[0].Kind = efNone, 'out-of-node jumps no-op');
  finally
    Ctl.Free;
  end;
end;

{ G17：hits→树节点映射纯函数——范围过滤保序，nil/空/越界/负数/零计数即空 }
procedure TestGlobalSearchMapToNodes;
var
  Hits, Mapped: TGlobalSearchHits;
begin
  System.SetLength(Hits, 5);
  Hits[0] := 0; Hits[1] := 2; Hits[2] := 9999; Hits[3] := -1; Hits[4] := 4;
  Mapped := GlobalSearchMapToNodes(Hits, 5);
  CheckEqual(3, System.Length(Mapped), 'mapped keeps 3 in-range');
  CheckEqual(0, Mapped[0], 'mapped[0]');
  CheckEqual(2, Mapped[1], 'mapped[1]');
  CheckEqual(4, Mapped[2], 'mapped[2]');
  Hits := nil;
  Mapped := GlobalSearchMapToNodes(Hits, 5);
  CheckEqual(0, System.Length(Mapped), 'nil maps empty');
  System.SetLength(Hits, 2);
  Hits[0] := 0; Hits[1] := 1;
  Mapped := GlobalSearchMapToNodes(Hits, 0);
  CheckEqual(0, System.Length(Mapped), 'zero nodes maps empty');
  Mapped := GlobalSearchMapToNodes(Hits, -3);
  CheckEqual(0, System.Length(Mapped), 'negative count maps empty');
end;

{ G17：范围外显式无结果态——映射空时 PhaseTextMapped 显式（非静默），Jump 仍零 effect 不滚动 }
procedure TestGlobalSearchMappedNoResult;
var
  S: TGlobalSearchState;
  Ids: array of Integer;
  T: string;
  Ctl: TNodeModalCtl;
  Fx: array[0..3] of TTuiEffect;
begin
  S := GlobalSearchInit;
  GlobalSearchSetQuery(S, 'build');
  System.SetLength(Ids, 2);
  Ids[0] := 9999; Ids[1] := 10000;
  GlobalSearchDone(S, Ids);
  T := GlobalSearchPhaseTextMapped(S, 5);
  CheckTrue(Pos('视图外', T) > 0, 'out-of-range shows explicit');
  CheckTrue(Pos('2 个匹配', T) > 0, 'explicit keeps count');
  System.SetLength(Ids, 2);
  Ids[0] := 1; Ids[1] := 3;
  GlobalSearchDone(S, Ids);
  T := GlobalSearchPhaseTextMapped(S, 5);
  CheckEqual('2 个匹配', T, 'in-range delegates to count');
  { Jump 侧：树外命中仍零 effect（非静默由展示面承担，见上） }
  Ctl := TNodeModalCtl.Create(nil, nil, nil, nil,
    TuiThemeBuild(ttGrokNight), nil, nil, nil, nil, nil, nil, nil, nil, nil);
  try
    System.SetLength(Ids, 1);
    Ids[0] := 9999;
    Ctl.GlobalSearchFinish(Ids);
    Fx[0].Kind := efNone;
    Ctl.GlobalSearchJumpToSel(Fx);
    CheckTrue(Fx[0].Kind = efNone, 'out-of-range jumps no scroll');
    CheckTrue(Pos('视图外', GlobalSearchPhaseTextMapped(Ctl.GlobalSearchState, 5)) > 0,
      'ctl out-of-range explicit');
  finally
    Ctl.Free;
  end;
end;

{ G17：命中跳转经映射+ModalJumpRow 同源——回退域内命中仍滚动（纯状态零 effect 断 View） }
procedure TestGlobalSearchMappedJump;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('h'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('g'), [kmCtrl]).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  Sess.AdvanceScrollStream(1.0);
  CheckTrue(Sess.State.View.Mode = smFixed, 'mapped jump leaves follow');
  Sess.Free;
  B.Free;
end;

{ 补刀 B-D1：部分命中落视图外时 Enter 目标 == 高亮项（所见即所跳；
  高亮项越界即 -1 不跳，绝不钳到其他节点）。纯函数级，直接驱动
  GlobalSearchJumpNode（JumpToSel 同源调用）。 }
procedure TestGlobalSearchJumpPartialOut;
var
  Hits: TGlobalSearchHits;
begin
  System.SetLength(Hits, 2);
  Hits[0] := 1; Hits[1] := 9999;
  CheckEqual(1, GlobalSearchJumpNode(Hits, 0, 5), 'highlight in-range jumps itself');
  CheckEqual(-1, GlobalSearchJumpNode(Hits, 1, 5), 'highlight out-of-range no jump');
  CheckEqual(-1, GlobalSearchJumpNode(Hits, 2, 5), 'sel past end no jump');
  CheckEqual(-1, GlobalSearchJumpNode(Hits, -1, 5), 'negative sel no jump');
  CheckEqual(-1, GlobalSearchJumpNode(Hits, 0, 0), 'zero nodes no jump');
  CheckEqual(-1, GlobalSearchJumpNode(nil, 0, 5), 'nil hits no jump');
end;

{ U1 生产闭环 a：session.ApplyEvent 送 Ctrl+G → Open+即时 Run（树派生回退召回）。 }
procedure TestGlobalSearchKeyRouteCtrlG;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('h'), []).Key, Fx);
  CheckEqual('bash', Sess.EditorContent, 'query in composer before ctrl+g');
  N := Sess.ApplyEvent(KeyCharEvent(Ord('g'), [kmCtrl]).Key, Fx);
  CheckEqual(0, N, 'ctrl+g run is pure state zero effect');
  CheckEqual('bash', Sess.EditorContent, 'run keeps composer text');
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opens after run');
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('个匹配', AllText(B)) > 0, 'run lands done with fallback hits');
  Sess.Free;
  B.Free;
end;

{ U1 生产闭环 b：Ctrl+G 后 ↓ 移选 + Enter 经 JumpToSel 跳树内命中（纯状态滚动）。 }
procedure TestGlobalSearchKeyRouteMoveJump;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  S: TSessionSnapshot;
  A: array of TMessage;
begin
  System.SetLength(A, 3);
  A[0].Id := 'u1'; A[0].Role := mrUser;
  System.SetLength(A[0].Parts, 1); A[0].Parts[0] := MakeTextPart('hello alpha');
  A[1].Id := 'u2'; A[1].Role := mrUser;
  System.SetLength(A[1].Parts, 1); A[1].Parts[0] := MakeTextPart('hello beta');
  A[2].Id := 'u3'; A[2].Role := mrUser;
  System.SetLength(A[2].Parts, 1); A[2].Parts[0] := MakeTextPart('done');
  S := Default(TSessionSnapshot);
  S.Messages := A;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyEvent(KeyCharEvent(Ord('h'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('e'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('l'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('l'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('o'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('g'), [kmCtrl]).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckEqual('hello', Sess.EditorContent, 'move keeps composer text');
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  Sess.AdvanceScrollStream(1.0);
  CheckTrue(Sess.State.View.Mode = smFixed, 'jump leaves follow');
  CheckEqual(1, Sess.State.View.Offset, 'move down selects second hit row 1');
  Sess.Free;
  B.Free;
end;

{ U1 生产闭环 c：RenderOverlay 搜索态含 PhaseText；窄窗截断不越界。 }
procedure TestGlobalSearchKeyRouteRender;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('h'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('g'), [kmCtrl]).Key, Fx);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opens for overlay');
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 20), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('个匹配', AllText(B)) > 0, 'narrow overlay keeps phase text');
  CheckTrue(Pos('#2', AllText(B)) > 0, 'first visible hit suffix shown');
  Sess.Free;
  B.Free;
end;

{ U1 生产闭环 d：Esc 关搜索（空 composer 直达）+ 空查询 Ctrl+G 保持空态。 }
procedure TestGlobalSearchKeyRouteEscClose;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('h'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('g'), [kmCtrl]).Key, Fx);
  Sess.ClearComposer;
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opens after close');
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('个匹配', AllText(B)) = 0, 'esc closes search overlay');
  CheckTrue(Pos('搜索中', AllText(B)) = 0, 'closed shows no loading text');
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual('', Sess.State.Modal.Root, 'esc closes modal');
  Sess.ApplyEvent(KeyCharEvent(Ord('g'), [kmCtrl]).Key, Fx);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal reopens on empty query');
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('个匹配', AllText(B)) = 0, 'empty query stays empty');
  Sess.Free;
  B.Free;
end;

{ F-series Wave 3a: 防抖两态——NoteKey 只在搜索态标记 pending，
  ShouldFetch 按 50ms 防抖判据，PollFetch 到时重跑（query 取新 composer 文本）。 }
procedure TestFSearchDebounceLive;
var
  S: TGlobalSearchState;
  Msgs: array of string;
begin
  System.SetLength(Msgs, 3);
  Msgs[0] := 'alpha one';
  Msgs[1] := 'alpha two';
  Msgs[2] := 'unrelated';
  { gsEmpty 下 NoteKey no-op }
  S := GlobalSearchInit;
  GlobalSearchNoteKey(S, 1000);
  CheckTrue(not GlobalSearchShouldFetch(S, 2000), 'empty never fetches');
  { 搜索态标记 pending；50ms 内不取 }
  GlobalSearchSetQuery(S, 'alpha');
  GlobalSearchNoteKey(S, 1000);
  CheckTrue(not GlobalSearchShouldFetch(S, 1049), 'debounce holds under 50ms');
  CheckTrue(GlobalSearchShouldFetch(S, 1050), 'debounce fires at 50ms');
  { Run 同路径召回 }
  GlobalSearchRun(S, '', '', Msgs);
  CheckTrue(S.Phase = gsDone, 'fetch lands done');
  CheckEqual(2, System.Length(S.Hits), 'fetch recalls 2');
  CheckEqual(Int64(Ord(gsSrcNodes)), Int64(Ord(S.Source)), 'fallback source nodes');
  { 实时重跑：新 query 文本替换召回 }
  GlobalSearchSetQuery(S, 'two');
  GlobalSearchRun(S, '', '', Msgs);
  CheckEqual(1, System.Length(S.Hits), 'requery recalls 1');
  CheckEqual(1, S.Hits[0], 'requery hits second row');
end;

{ F-series Wave 3b: 双语义拆分——会话源 Done 记 ids，跳转经会话口；
  节点源 Done 记下标，跳转走树守卫；旧转发到此终结。 }
procedure TestFSearchSplitTypes;
var
  SessIds: array of string;
  NodeIds: array of Integer;
  S: TGlobalSearchState;
  Ctl: TNodeModalCtl;
  Fx: array[0..3] of TTuiEffect;
begin
  System.SetLength(SessIds, 2);
  SessIds[0] := 's-alpha';
  SessIds[1] := 's-beta';
  S := GlobalSearchInit;
  GlobalSearchSetQuery(S, 'alpha');
  GlobalSearchDoneSessions(S, SessIds);
  CheckEqual(Int64(Ord(gsSrcSessions)), Int64(Ord(S.Source)), 'sessions source');
  CheckEqual('s-alpha', GlobalSearchSessionId(S, 0), 'session id 0');
  CheckEqual('s-beta', GlobalSearchSessionId(S, 1), 'session id 1');
  CheckEqual('', GlobalSearchSessionId(S, 2), 'session id out of range empty');
  Ctl := TNodeModalCtl.Create(nil, nil, nil, nil,
    TuiThemeBuild(ttGrokNight), nil, nil, nil, nil, nil, nil, nil, nil, nil);
  try
    Ctl.GlobalSearchOpen('alpha');
    Ctl.GlobalSearchFinishSessions(SessIds);
    Fx[0].Kind := efNone;
    Fx[0].Payload := '';
    Ctl.GlobalSearchJumpToSel(Fx);
    CheckEqual(Int64(Ord(efResumeSession)), Int64(Ord(Fx[0].Kind)), 'sessions jump resumes');
    CheckEqual('s-alpha', Fx[0].Payload, 'sessions jump payload');
    { 节点源：下标 1 落 5 节点范围内走树守卫（树空则 no-op，不走 resume） }
    System.SetLength(NodeIds, 1);
    NodeIds[0] := 1;
    Ctl.GlobalSearchOpen('alpha');
    Ctl.GlobalSearchFinish(NodeIds);
    Fx[0].Kind := efNone;
    Fx[0].Payload := '';
    Ctl.GlobalSearchJumpToSel(Fx);
    CheckTrue(Fx[0].Kind = efNone, 'nodes jump with nil tree no-op');
  finally
    Ctl.Free;
  end;
end;

{ F-series Wave 3c: 跨会话跳转——选中自身空转；选中他会话发 resume；
  后缀取选中项（会话 id / 节点号，所见即所跳）。 }
procedure TestFSearchCrossJumpSuffix;
var
  Ctl: TNodeModalCtl;
  Fx: array[0..3] of TTuiEffect;
  SessIds: array of string;
  NodeIds: array of Integer;
  S: TGlobalSearchState;
begin
  Ctl := TNodeModalCtl.Create(nil, nil, nil, nil,
    TuiThemeBuild(ttGrokNight), nil, nil, nil, nil, nil, nil, nil, nil, nil);
  try
    System.SetLength(SessIds, 2);
    SessIds[0] := 's-self';
    SessIds[1] := 's-other';
    Ctl.SetCurrentSessionId('s-self');
    Ctl.GlobalSearchOpen('s-');
    Ctl.GlobalSearchFinishSessions(SessIds);
    Fx[0].Kind := efNone;
    Fx[0].Payload := '';
    Ctl.GlobalSearchJumpToSel(Fx);
    CheckTrue(Fx[0].Kind = efNone, 'self session no-op');
    Ctl.GlobalSearchMove(1);
    Fx[0].Kind := efNone;
    Fx[0].Payload := '';
    Ctl.GlobalSearchJumpToSel(Fx);
    CheckEqual(Int64(Ord(efResumeSession)), Int64(Ord(Fx[0].Kind)), 'other session resumes');
    CheckEqual('s-other', Fx[0].Payload, 'other session payload');
    CheckEqual(' · s-other', GlobalSearchSelectedSuffix(Ctl.GlobalSearchState, 0),
      'suffix shows selected session');
    { 节点源后缀取高亮节点号 }
    S := GlobalSearchInit;
    GlobalSearchSetQuery(S, 'x');
    System.SetLength(NodeIds, 2);
    NodeIds[0] := 5;
    NodeIds[1] := 2;
    GlobalSearchDone(S, NodeIds);
    GlobalSearchSelMove(S, 1);
    CheckEqual(' · #2', GlobalSearchSelectedSuffix(S, 9), 'node suffix shows sel node');
    S.Sel := 0;
    CheckEqual(' · #5', GlobalSearchSelectedSuffix(S, 9), 'node suffix first');
    S.Sel := 7;
    CheckEqual('', GlobalSearchSelectedSuffix(S, 9), 'node suffix out of range empty');
  finally
    Ctl.Free;
  end;
end;

{ F-series Wave 3e: 错误收敛——取数异常落 gsError（字面经 PhaseText），
  不抛穿键路；空结果仍 Done 空态。 }
procedure TestFSearchErrorState;
var
  S: TGlobalSearchState;
  Msgs: array of string;
begin
  System.SetLength(Msgs, 1);
  Msgs[0] := 'hello';
  S := GlobalSearchInit;
  GlobalSearchSetQuery(S, 'hello');
  GlobalSearchFail(S, '取数异常');
  CheckTrue(S.Phase = gsError, 'fail lands error');
  CheckEqual('搜索失败：取数异常', GlobalSearchPhaseText(S), 'error text');
  CheckTrue(not GlobalSearchShouldFetch(S, 99999), 'error never refetches');
  S := GlobalSearchInit;
  GlobalSearchSetQuery(S, 'zzz');
  GlobalSearchRun(S, '', '', Msgs);
  CheckTrue(S.Phase = gsDone, 'no match still done');
  CheckEqual('无匹配 · 换个关键字', GlobalSearchPhaseText(S), 'empty text');
end;

{ F-series Wave 3f: 工作区键编码——SetWorkRoot 存编码键（与 memo 同源），
  空根即空键（回退全量扫语义保持）。 }
procedure TestFSearchWorkspaceKeyEncoded;
var
  Sess: TuiSession;
begin
  Sess := MakeTreeSession;
  Sess.SetWorkRoot('/tmp/gs-ws-enc');
  CheckEqual(EncodeWorkspaceKey('/tmp/gs-ws-enc'), Sess.WorkspaceKeyForTest,
    'workroot stores encoded key');
  Sess.SetWorkRoot('');
  CheckEqual('', Sess.WorkspaceKeyForTest, 'empty root clears key');
  Sess.Free;
end;

{ F-series Wave 3d: 独立搜索行——模态关时仍画搜索行（gsEmpty 不画）。 }
procedure TestFSearchStandaloneRow;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
begin
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('h'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('g'), [kmCtrl]).Key, Fx);
  { 先关模态：搜索态保持（gsDone），独立行仍可见 }
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual('', Sess.State.Modal.Root, 'modal closed');
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('个匹配', AllText(B)) > 0, 'standalone row visible without modal');
  Sess.Free;
  B.Free;
end;

{ F-series Wave 4a: fork picker——候选倒序最新在前 + 执行跳新会话 + 失败留原。
  （真 fork 路径：门测家目录真会话，经门面 ForkSessionEx。) }
procedure TestFForkPickerFlow;
var
  Home, WKey: string;
  Src: TSession;
  Snap: TSessionSnapshot;
  CtlTree: TResponseTree;
  Ctl: TNodeModalCtl;
  Fx: array[0..3] of TTuiEffect;
  Buf: array[0..7] of string;
  N: Integer;
  NewId: string;
begin
  Home := TempDir('', 'code888-ffpicker-');
  WKey := EncodeWorkspaceKey('/ws/ffpicker');
  Src := CreatePersistedSession(Home, '/ws/ffpicker', 'ffp');
  Src.RecordMessage(MakeTextMessage('m1', mrUser, 'first'), 'test');
  Src.RecordMessage(MakeTextMessage('m2', mrUser, 'second'), 'test');
  Src.RecordMessage(MakeTextMessage('m3', mrUser, 'third'), 'test');
  Src.SaveMeta;
  Src.Free;
  Src := LoadSessionById(Home, 'ffp');
  try
    Snap := Src.SnapshotOf('Idle');
  finally
    Src.Free;
  end;
  CtlTree := TuiBuildTree(Snap);
  Ctl := TNodeModalCtl.Create(nil, @CtlTree, nil, nil,
    TuiThemeBuild(ttGrokNight), nil, nil, nil, nil, nil, nil, nil, nil, nil);
  try
    Ctl.SetCurrentSessionId('ffp');
    Ctl.RebuildForkCands;
    CheckEqual(3, Ctl.ForkCandidateCount, 'three user roots');
    N := Ctl.ForkCandidates(Buf);
    CheckEqual(3, N, 'candidates copied');
    CheckEqual('m3', Buf[0], 'newest first');
    CheckEqual('m1', Buf[2], 'oldest last');
    Fx[0].Kind := efNone;
    Fx[0].Payload := '';
    CheckTrue(Ctl.ForkRun(Home, WKey, 0, '', Fx), 'fork run ok');
    CheckEqual(Int64(Ord(efResumeSession)), Int64(Ord(Fx[0].Kind)), 'fork resumes');
    NewId := Fx[0].Payload;
    CheckTrue(NewId <> '', 'fork new id');
    CheckTrue(NewId <> 'ffp', 'fork id differs');
    Src := LoadSessionById(Home, NewId);
    try
      CheckEqual('ffp', Src.ParentSessionId, 'fork parent linked');
      CheckEqual(Int64(3), Int64(Src.MessageCount), 'fork at m3 keeps all');
    finally
      Src.Free;
    end;
    { 失败：非法下标留原会话 }
    Fx[0].Kind := efNone;
    Fx[0].Payload := '';
    CheckTrue(not Ctl.ForkRun(Home, WKey, 99, '', Fx), 'bad index fails');
    CheckTrue(Fx[0].Kind = efNone, 'failure leaves session');
    { 失败：未知源留原会话 }
    Ctl.SetCurrentSessionId('no-such');
    Fx[0].Kind := efNone;
    CheckTrue(not Ctl.ForkRun(Home, WKey, 0, '', Fx), 'unknown source fails');
    CheckTrue(Fx[0].Kind = efNone, 'unknown source leaves session');
  finally
    Ctl.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ F-series Wave 4b: 左树分支徽标——子拼⑂、孙拼⑂⑂、根无徽标；深度封顶 2。 }
{ FH-D: fork 失败显式化——三失败腿 + AEffects 空数组腿各一断言 Err 非空 + 会话未切换；
  空数组腿 D-T3 起不落盘（先验槽长再 ForkSessionEx，无副作用）。 }
procedure TestFForkErrorSurfaced;
var
  Home, WKey, EvPath, Good: string;
  Src: TSession;
  Snap: TSessionSnapshot;
  CtlTree: TResponseTree;
  Ctl: TNodeModalCtl;
  Fx: array[0..0] of TTuiEffect;
  EmptyFx: array of TTuiEffect;
  Before, After: Integer;
begin
  Home := TempDir('', 'code888-fferr-');
  WKey := EncodeWorkspaceKey('/ws/fferr');
  Src := CreatePersistedSession(Home, '/ws/fferr', 'ffe');
  Src.RecordMessage(MakeTextMessage('m1', mrUser, 'first'), 'test');
  Src.RecordMessage(MakeTextMessage('m2', mrUser, 'second'), 'test');
  Src.SaveMeta;
  Src.Free;
  Src := LoadSessionById(Home, 'ffe');
  try
    Snap := Src.SnapshotOf('Idle');
  finally
    Src.Free;
  end;
  CtlTree := TuiBuildTree(Snap);
  Ctl := TNodeModalCtl.Create(nil, @CtlTree, nil, nil,
    TuiThemeBuild(ttGrokNight), nil, nil, nil, nil, nil, nil, nil, nil, nil);
  try
    Ctl.SetCurrentSessionId('ffe');
    Ctl.RebuildForkCands;
    CheckEqual(2, Ctl.ForkCandidateCount, 'two user roots');
    { 腿 1：AEffects 空数组——D-T3 起不落盘 False + Err 指调用方 }
    SetLength(EmptyFx, 0);
    Before := Length(ListSessions(Home, WKey, True));
    CheckTrue(not Ctl.ForkRun(Home, WKey, 0, '', EmptyFx), 'empty effects fails');
    After := Length(ListSessions(Home, WKey, True));
    CheckEqual(Int64(Before), Int64(After), 'fork not created on empty effects');
    CheckTrue(Pos('AEffects', Ctl.ForkLastError) > 0, 'empty effects error names slot');
    { 腿 2：非法下标 }
    Fx[0].Kind := efNone;
    CheckTrue(not Ctl.ForkRun(Home, WKey, 99, '', Fx), 'bad index fails');
    CheckTrue(Fx[0].Kind = efNone, 'bad index leaves session');
    CheckTrue(Ctl.ForkLastError <> '', 'bad index error surfaced');
    { 腿 3：未知源（预览失败透出 P.Err） }
    Ctl.SetCurrentSessionId('no-such');
    Fx[0].Kind := efNone;
    CheckTrue(not Ctl.ForkRun(Home, WKey, 0, '', Fx), 'unknown source fails');
    CheckTrue(Fx[0].Kind = efNone, 'unknown source leaves session');
    CheckTrue(Pos('not found', Ctl.ForkLastError) > 0, 'unknown source error names cause');
    { 腿 4：坏 kind（尾部 future 事件，白名单拒绝） }
    Ctl.SetCurrentSessionId('ffe');
    Src := LoadSessionById(Home, 'ffe');
    try
      EvPath := PathJoin2(Src.PersistDir, 'events.jsonl');
      Good := ReadFileText(EvPath);
    finally
      Src.Free;
    end;
    WriteFileText(EvPath, Good + '{"id":"e-future","kind":"future_kind_xyz"}' + #10);
    Fx[0].Kind := efNone;
    CheckTrue(not Ctl.ForkRun(Home, WKey, 0, '', Fx), 'bad kind fails');
    CheckTrue(Fx[0].Kind = efNone, 'bad kind leaves session');
    CheckTrue(Pos('rejects kind', Ctl.ForkLastError) > 0, 'bad kind error names cause');
  finally
    Ctl.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ FH-E + T-T4: 回退折叠口径——UTF8ToLower + 逐行子串（与树内同判据；
  session CONTRACT；CJK 逐字节子串可命中，ß 不折 ss 与树内一致）；上限走 FtsCapHits。 }
procedure TestFSearchFallbackFold;
var
  Msgs: array of string;
  V: TGlobalSearchHits;
begin
  System.SetLength(Msgs, 5);
  Msgs[0] := 'BASH script';
  Msgs[1] := '修复构建';
  Msgs[2] := 'STRASSE note';
  Msgs[3] := 'unrelated';
  Msgs[4] := 'strasse lower';
  V := GlobalSearchFallback(Msgs, 'bash');
  CheckEqual(Int64(1), Int64(Length(V)), 'ascii fold 1 hit');
  CheckEqual(Int64(0), Int64(V[0]), 'fold hit line 0');
  V := GlobalSearchFallback(Msgs, '修复');
  CheckEqual(Int64(1), Int64(Length(V)), 'cjk substring 1 hit');
  V := GlobalSearchFallback(Msgs, 'STRASSE');
  CheckEqual(Int64(2), Int64(Length(V)), 'upper query folds to 2 hits');
  V := GlobalSearchFallback(Msgs, '');
  CheckEqual(Int64(0), Int64(Length(V)), 'empty query empty');
  V := GlobalSearchFallback(Msgs, '   ');
  CheckEqual(Int64(0), Int64(Length(V)), 'blank query empty');
end;

{ T-T4: 回退大小写统一 UTF8ToLower（ASCII 行为等值 + 非 ASCII 逐码位折叠；
  无归一化：'naive' 不命中 'naïve'）。 }
procedure TestFSearchFallbackUnicodeFold;
var
  Msgs: array of string;
  V: TGlobalSearchHits;
begin
  System.SetLength(Msgs, 4);
  Msgs[0] := 'CAFÉ au lait';
  Msgs[1] := 'naïve approach';
  Msgs[2] := 'STRASSE note';
  Msgs[3] := 'unrelated';
  V := GlobalSearchFallback(Msgs, 'café');
  CheckEqual(Int64(1), Int64(Length(V)), 'accent fold 1 hit');
  CheckEqual(Int64(0), Int64(V[0]), 'accent hit line 0');
  V := GlobalSearchFallback(Msgs, 'CAFÉ');
  CheckEqual(Int64(1), Int64(Length(V)), 'upper accent folds');
  V := GlobalSearchFallback(Msgs, 'naive');
  CheckEqual(Int64(0), Int64(Length(V)), 'no normalization');
  V := GlobalSearchFallback(Msgs, 'naïve');
  CheckEqual(Int64(1), Int64(Length(V)), 'exact accent hits');
  V := GlobalSearchFallback(Msgs, 'strasse');
  CheckEqual(Int64(1), Int64(Length(V)), 'ascii fold still 1 hit');
end;

{ FH-E: 阈值下 Run 走回退即节点源（回退一致性：源=节点 + hits=逐行 Fallback 同值）。 }
procedure TestFSearchRunBelowThresholdSource;
var
  S: TGlobalSearchState;
  Msgs: array of string;
  Back: TGlobalSearchHits;
  I: Integer;
begin
  System.SetLength(Msgs, 3);
  Msgs[0] := 'alpha one';
  Msgs[1] := 'nothing here';
  Msgs[2] := 'ALPHA two';
  S := GlobalSearchInit;
  GlobalSearchSetQuery(S, 'alpha');
  GlobalSearchRun(S, '', '', Msgs);
  CheckTrue(S.Phase = gsDone, 'run lands done');
  CheckTrue(S.Source = gsSrcNodes, 'below threshold node source');
  Back := GlobalSearchFallback(Msgs, 'alpha');
  CheckEqual(Int64(Length(Back)), Int64(Length(S.Hits)), 'run hits equal fallback');
  for I := 0 to High(Back) do
    CheckEqual(Int64(Back[I]), Int64(S.Hits[I]), 'hit agreement');
end;

{ FH-E: 计数文案诚实锁定（docs-only 结论：计数行不区分会话/节点源；
  阈值下“全局搜索”实为本会话搜索，见 session CONTRACT；改文案另立项）。 }
procedure TestFSearchPhaseTextHonest;
var
  S: TGlobalSearchState;
begin
  S := GlobalSearchInit;
  CheckEqual('搜索会话内容 · 输入关键字', GlobalSearchPhaseText(S), 'empty text');
  GlobalSearchSetQuery(S, 'q');
  GlobalSearchDone(S, [7]);
  CheckEqual('1 个匹配', GlobalSearchPhaseText(S), 'done-count text Honest single');
  GlobalSearchFail(S, 'timeout');
  CheckEqual('搜索失败：timeout', GlobalSearchPhaseText(S), 'error text');
end;

procedure TestFTreeForkBadge;
var
  Sources: array of TTreeSessionSource;
  Out: TTreeSessionArray;
  Map: TParentMap;
begin
  CheckEqual('', TreeForkBadge(0), 'depth 0 empty');
  CheckEqual('⑂', TreeForkBadge(1), 'depth 1 single');
  CheckEqual('⑂⑂', TreeForkBadge(2), 'depth 2 double');
  CheckEqual('⑂⑂', TreeForkBadge(9), 'depth capped');
  System.SetLength(Sources, 3);
  Sources[0].Meta.Id := 'p';
  Sources[0].Meta.ParentSessionId := '';
  Sources[0].Meta.Title := 'parent';
  Sources[0].Meta.MessageCount := 1;
  Sources[0].Meta.WorkspaceKey := 'w';
  Sources[0].FirstUser := '';
  Sources[0].LastUser := '';
  Sources[0].DisplayTime := '';
  Sources[0].Rounds := 1;
  Sources[0].ToolState := '';
  Sources[0].Loaded := False;
  Sources[1].Meta.Id := 'c';
  Sources[1].Meta.ParentSessionId := 'p';
  Sources[1].Meta.Title := 'child';
  Sources[1].Meta.MessageCount := 1;
  Sources[1].Meta.WorkspaceKey := 'w';
  Sources[1].FirstUser := '';
  Sources[1].LastUser := '';
  Sources[1].DisplayTime := '';
  Sources[1].Rounds := 1;
  Sources[1].ToolState := '';
  Sources[1].Loaded := False;
  Sources[2].Meta.Id := 'g';
  Sources[2].Meta.ParentSessionId := 'c';
  Sources[2].Meta.Title := 'grand';
  Sources[2].Meta.MessageCount := 1;
  Sources[2].Meta.WorkspaceKey := 'w';
  Sources[2].FirstUser := '';
  Sources[2].LastUser := '';
  Sources[2].DisplayTime := '';
  Sources[2].Rounds := 1;
  Sources[2].ToolState := '';
  Sources[2].Loaded := False;
  Out := TreeBuildSessions('', rsDone, Sources);
  CheckEqual(3, System.Length(Out), 'three rows');
  CheckEqual('parent', Out[0].Title, 'root no badge');
  CheckTrue(not Out[0].IsFork, 'root not fork');
  CheckTrue(Out[1].IsFork, 'child is fork');
  CheckEqual(1, Out[1].ForkDepth, 'child depth 1');
  CheckTrue(Pos('⑂', Out[2].Title) > 0, 'grandchild badged');
  CheckEqual(2, Out[2].ForkDepth, 'grandchild depth 2');
  System.SetLength(Map, 2);
  Map[0].Id := 'c';
  Map[0].Parent := 'p';
  Map[1].Id := 'p';
  Map[1].Parent := '';
  CheckEqual(1, TreeForkDepthOf(Map, 'c'), 'map depth 1');
  CheckEqual(0, TreeForkDepthOf(Map, 'p'), 'map root 0');
  CheckEqual(0, TreeForkDepthOf(Map, 'zzz'), 'map unknown 0');
end;

{ FH-F: 徽标环/断链/深链——环封顶 2、断链按根（parent 指不存在即深度 1 落账，
  与实现 TreeForkDepthOfSources 同口径）、4 代仍封顶 ⑂⑂。 }
procedure TestFTreeForkBadgeRingBroken;
var
  Map: TParentMap;
begin
  { 环 A↔B：任一端封顶 2 }
  System.SetLength(Map, 2);
  Map[0].Id := 'a';
  Map[0].Parent := 'b';
  Map[1].Id := 'b';
  Map[1].Parent := 'a';
  CheckEqual(2, TreeForkDepthOf(Map, 'a'), 'ring capped 2');
  CheckEqual(2, TreeForkDepthOf(Map, 'b'), 'ring other capped 2');
  { 断链：parent 指不存在 id }
  System.SetLength(Map, 1);
  Map[0].Id := 'c';
  Map[0].Parent := 'ghost';
  CheckEqual(1, TreeForkDepthOf(Map, 'c'), 'broken chain depth 1');
  { 深链 4 代封顶 }
  System.SetLength(Map, 4);
  Map[0].Id := 'g3';
  Map[0].Parent := 'g2';
  Map[1].Id := 'g2';
  Map[1].Parent := 'g1';
  Map[2].Id := 'g1';
  Map[2].Parent := 'g0';
  Map[3].Id := 'g0';
  Map[3].Parent := '';
  CheckEqual(2, TreeForkDepthOf(Map, 'g3'), 'deep chain capped 2');
  CheckEqual('⑂⑂', TreeForkBadge(TreeForkDepthOf(Map, 'g3')), 'deep badge capped');
end;

{ F-series Wave 4c: 跨会话 diff——另一会话 picker→result 双面 + 空态 + 失败空结果。 }
procedure TestFCrossDiffFlow;
var
  Home: string;
  A, B: TSession;
  SnapA: TSessionSnapshot;
  CtlTree: TResponseTree;
  Ctl: TNodeModalCtl;
  Rows: array[0..15] of string;
  N: Integer;
  Stats: TSessionDiffStats;
  Items: array of TuiDiffItem;
begin
  Home := TempDir('', 'code888-fcross-');
  A := CreatePersistedSession(Home, '/ws/fcross', 'fxa');
  A.RecordMessage(MakeTextMessage('m1', mrUser, 'same line'), 'test');
  A.RecordMessage(MakeTextMessage('m2', mrUser, 'only a'), 'test');
  A.SaveMeta;
  A.Free;
  B := CreatePersistedSession(Home, '/ws/fcross', 'fxb');
  B.RecordMessage(MakeTextMessage('m1', mrUser, 'same line'), 'test');
  B.RecordMessage(MakeTextMessage('m2', mrUser, 'only b'), 'test');
  B.SaveMeta;
  B.Free;
  A := LoadSessionById(Home, 'fxa');
  try
    SnapA := A.SnapshotOf('Idle');
  finally
    A.Free;
  end;
  CtlTree := TuiBuildTree(SnapA);
  Ctl := TNodeModalCtl.Create(nil, @CtlTree, nil, nil,
    TuiThemeBuild(ttGrokNight), nil, nil, nil, nil, nil, nil, nil, nil, nil);
  try
    Ctl.RebuildCrossDiff(Home, EncodeWorkspaceKey('/ws/fcross'), 'fxb');
    CheckTrue(Ctl.CrossDiffItemCount > 0, 'cross items produced');
    N := Ctl.CrossDiffRows(Rows);
    CheckTrue(N > 0, 'cross rows produced');
    CheckEqual('fxb', Ctl.CrossDiffOther, 'cross other kept');
    Stats := Ctl.CrossDiffStats;
    CheckTrue(Stats.Kept >= 1, 'cross kept');
    CheckTrue(Stats.Added + Stats.Dropped >= 1, 'cross changed');
    { 失败：空 id / 未知会话即空结果 }
    Ctl.RebuildCrossDiff(Home, EncodeWorkspaceKey('/ws/fcross'), '');
    CheckEqual(0, Ctl.CrossDiffItemCount, 'empty other empty');
    Ctl.RebuildCrossDiff(Home, EncodeWorkspaceKey('/ws/fcross'), 'missing');
    CheckEqual(0, Ctl.CrossDiffItemCount, 'unknown other empty');
  finally
    Ctl.Free;
  end;
  { TuiDiffSessionsText 纯面向量：空/相同/替换/前后缀（调用方预分配 V，与 TuiDiffSubtree 同契约） }
  Items := nil;
  Stats := TuiDiffSessionsText([], [], Items);
  CheckEqual(0, Stats.Total, 'text empty total');
  System.SetLength(Items, 4);
  Stats := TuiDiffSessionsText(['a'], ['a'], Items);
  CheckEqual(1, Stats.Kept, 'text same kept');
  CheckEqual(-1, Items[0].Node, 'text node minus one');
  System.SetLength(Items, 8);
  Stats := TuiDiffSessionsText(['a', 'x', 'b'], ['a', 'y', 'b'], Items);
  CheckEqual(2, Stats.Kept, 'text affix kept');
  CheckEqual('a', Items[0].ToolName, 'text order head');
  try
    RemoveAll(Home);
  except
  end;
end;

{ FH-F: 跨 diff 自比/空会话——自比全零（Total=0, items=0）+ 空对非空方向性
  （空文本面全增，调用方按文本面追加方向）；与结构面无关（结构只计数）。 }
procedure TestFCrossDiffSelfEmpty;
var
  Home: string;
  A, E: TSession;
  SnapA: TSessionSnapshot;
  CtlTree: TResponseTree;
  Ctl: TNodeModalCtl;
  Stats: TSessionCompareStats;
  ToolStats, TextStats: TSessionCompareStats;
  Items: TSessionCompareItems;
  ToolItems, TextItems: TSessionCompareItems;
  Err: string;
begin
  Home := TempDir('', 'code888-fcself-');
  A := CreatePersistedSession(Home, '/ws/fcself', 'fsa');
  A.RecordMessage(MakeTextMessage('m1', mrUser, 'same line'), 'test');
  A.RecordMessage(MakeTextMessage('m2', mrUser, 'only here'), 'test');
  A.SaveMeta;
  A.Free;
  { 会话域自比：工具面全零（无工具调用）；文本面 2 keep（两条 user 全同）。
    自比零 diff 的语义=工具面全零（结构面），文本面按序列相等 keep。 }
  CheckTrue(SessionCompareSessions(Home, 'fsa', 'fsa',
    ToolStats, TextStats, ToolItems, TextItems, Err), 'self compare ok');
  CheckEqual(Int64(0), Int64(ToolStats.Total), 'self tool total zero');
  CheckEqual(Int64(0), Int64(Length(ToolItems)), 'self tool items empty');
  CheckEqual(Int64(2), Int64(TextStats.Kept), 'self text kept 2');
  CheckEqual(Int64(0), Int64(TextStats.Dropped + TextStats.Added), 'self text no changes');
  { 空会话对非空：消息轨空面全增（方向=对端新增） }
  E := CreatePersistedSession(Home, '/ws/fcself', 'fse');
  E.SaveMeta;
  E.Free;
  CheckTrue(SessionCompareSessions(Home, 'fse', 'fsa',
    ToolStats, TextStats, ToolItems, TextItems, Err), 'empty vs nonempty ok');
  CheckTrue(TextStats.Added >= 1, 'empty side all added');
  CheckEqual(Int64(0), Int64(TextStats.Dropped), 'empty side no drops');
  CheckTrue(SessionCompareSessions(Home, 'fsa', 'fse',
    ToolStats, TextStats, ToolItems, TextItems, Err), 'nonempty vs empty ok');
  CheckTrue(TextStats.Dropped >= 1, 'nonempty side drops');
  CheckEqual(Int64(0), Int64(TextStats.Added), 'nonempty side no adds');
  { TUI 自比：本树文本 vs 自身文本全同 → items>0 全 keep（文本面），
    与会话域自比文本面同口径（TUI 用文本面，不用工具面）。 }
  A := LoadSessionById(Home, 'fsa');
  try
    SnapA := A.SnapshotOf('Idle');
  finally
    A.Free;
  end;
  CtlTree := TuiBuildTree(SnapA);
  Ctl := TNodeModalCtl.Create(nil, @CtlTree, nil, nil,
    TuiThemeBuild(ttGrokNight), nil, nil, nil, nil, nil, nil, nil, nil, nil);
  try
    Ctl.RebuildCrossDiff(Home, EncodeWorkspaceKey('/ws/fcself'), 'fsa');
    CheckTrue(Ctl.CrossDiffItemCount > 0, 'tui self items kept');
    CheckEqual(Int64(0), Int64(Ctl.CrossDiffStats.Dropped + Ctl.CrossDiffStats.Added), 'tui self no changes');
  finally
    Ctl.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ FH-F: LCS 双实现一致性（同输入同统计；[a,x,b]/[a,y,b]→2 keep + 首尾序）+ 大向量
  （200 行错位 1，与 bench 夹具同形；2004 行级只留 bench，不进门测）。 }
procedure TestFLcsConsistencyLarge;
var
  LA, LB: array of string;
  I: Integer;
  SStats: TSessionCompareStats;
  SItems: TSessionCompareItems;
  TStats: TSessionDiffStats;
  TItems: array of TuiDiffItem;
  TTree: TResponseTree;
begin
  System.SetLength(LA, 3);
  System.SetLength(LB, 3);
  LA[0] := 'a';
  LA[1] := 'x';
  LA[2] := 'b';
  LB[0] := 'a';
  LB[1] := 'y';
  LB[2] := 'b';
  SItems := SessionDiffStrings(LA, LB, SStats);
  CheckEqual(Int64(2), Int64(SStats.Kept), 'session affix kept');
  CheckEqual('a', SItems[0].Text, 'session order head');
  CheckEqual('b', SItems[High(SItems)].Text, 'session order tail');
  TStats := TuiDiffSessionsText(LA, LB, TItems);
  CheckEqual(Int64(2), Int64(TStats.Kept), 'tui text affix kept');
  CheckEqual(Int64(SStats.Kept), Int64(TStats.Kept), 'dual impl kept agree');
  CheckEqual(Int64(SStats.Total), Int64(TStats.Total), 'dual impl total agree');
  { 大向量精确小例：200 行错位 1 }
  System.SetLength(LA, 200);
  System.SetLength(LB, 200);
  for I := 0 to 199 do
  begin
    LA[I] := 'session line ' + IntToStr(I);
    LB[I] := 'session line ' + IntToStr(I + 1);
  end;
  SItems := SessionDiffStrings(LA, LB, SStats);
  CheckTrue(SStats.Kept >= 199, 'large kept floor');
  CheckEqual(Int64(SStats.Total), Int64(Length(SItems)), 'large total equals items');
end;

{ FH-D2-① fork 键路（真 `TuiSession` 路径，不直调 Ctl）：
  落盘三消息会话 → SetSessionHome/SetSnapshot → 开模态 →
  ↓×6 选 fork(6) → Enter 进 picker（候选 3 倒序）→ Enter 跳新会话
  （首 effect = efResumeSession 载新 id，且 parent 链正确）。
  渲染腿：fork picker 标题可达。 }
procedure TestFForkKeyRoute;
var
  Home, WKey: string;
  Src: TSession;
  Snap: TSessionSnapshot;
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  N, I: Integer;
  NewId: string;
begin
  Home := TempDir('', 'code888-ffkey-');
  WKey := '/ws/ffkey';
  Src := CreatePersistedSession(Home, '/ws/ffkey', 'ffk');
  Src.RecordMessage(MakeTextMessage('m1', mrUser, 'first fork key'), 'test');
  Src.RecordMessage(MakeTextMessage('m2', mrUser, 'second fork key'), 'test');
  Src.RecordMessage(MakeTextMessage('m3', mrUser, 'third fork key'), 'test');
  Src.SaveMeta;
  Src.Free;
  Src := LoadSessionById(Home, 'ffk');
  try
    Snap := Src.SnapshotOf('Idle');
  finally
    Src.Free;
  end;
  Snap.Id := 'ffk';
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  try
    Sess.SetSessionHome(Home);
    Sess.SetWorkRoot(WKey);
    Sess.SetSnapshot(Snap);
    Sess.Render(B);
    CheckTrue(Sess.ModalOpenRoot('m1'), 'modal opens on user root');
    { ↓×6 → fork(6)（P3-bptui breakpoint@4 后移一位） }
    for I := 1 to 6 do
      Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
    CheckEqual(6, Sess.ModalSel, 'down x6 selects fork');
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckTrue(Sess.State.Modal.ForkOpen, 'fork picker opens');
    CheckEqual(3, Sess.ModalForkCandidateCountForTest, 'fork three candidates');
    Sess.Render(B);
    CheckTrue(Pos('选择分叉点', AllText(B)) > 0, 'fork picker title renders');
    { Enter → 首候选 fork → efResumeSession }
    for I := 0 to 3 do
    begin
      Fx[I].Kind := efNone;
      Fx[I].Payload := '';
    end;
    N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckTrue(N >= 1, 'fork emits effect');
    CheckEqual(Int64(Ord(efResumeSession)), Int64(Ord(Fx[0].Kind)), 'fork resumes new session');
    NewId := Fx[0].Payload;
    CheckTrue((NewId <> '') and (NewId <> 'ffk'), 'fork new id differs');
    CheckTrue(not Sess.State.Modal.ForkOpen, 'fork closes picker');
    Src := LoadSessionById(Home, NewId);
    try
      CheckEqual('ffk', Src.ParentSessionId, 'fork parent linked via key path');
    finally
      Src.Free;
    end;
  finally
    Sess.Free;
    B.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ FH-D2-① fork 失败键路：未知源失败 → 留 picker + efStatusNote 载 ForkLastError
  （FH-D 通道用户可见）；空 picker Enter 静默 no-op（与 S44 'no targets' 同形）。 }
procedure TestFForkKeyRouteFailure;
var
  Home, WKey: string;
  Src: TSession;
  Snap: TSessionSnapshot;
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
begin
  Home := TempDir('', 'code888-ffkeyf-');
  WKey := '/ws/ffkeyf';
  Src := CreatePersistedSession(Home, '/ws/ffkeyf', 'ffkf');
  Src.RecordMessage(MakeTextMessage('m1', mrUser, 'only'), 'test');
  Src.SaveMeta;
  Src.Free;
  Src := LoadSessionById(Home, 'ffkf');
  try
    Snap := Src.SnapshotOf('Idle');
  finally
    Src.Free;
  end;
  { 未知源：快照 id 指向不存在会话（树仍有根，picker 能开；落盘预览必败） }
  Snap.Id := 'no-such-session';
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  try
    Sess.SetSessionHome(Home);
    Sess.SetWorkRoot(WKey);
    Sess.SetSnapshot(Snap);
    Sess.Render(B);
    CheckTrue(Sess.ModalOpenRoot('m1'), 'modal opens');
    Sess.ApplyMsg(TuiMsgModalAction(kModalActFork), Fx);
    CheckTrue(Sess.State.Modal.ForkOpen, 'fork opens via action');
    { Enter → 预览失败 → efStatusNote 载因，留 picker }
    Fx[0].Kind := efNone;
    Fx[0].Payload := '';
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckTrue(Sess.State.Modal.ForkOpen, 'failure keeps picker');
    CheckEqual(Int64(Ord(efStatusNote)), Int64(Ord(Fx[0].Kind)), 'failure surfaces note');
    CheckTrue(Fx[0].Payload <> '', 'note carries ForkLastError');
    { Esc 回动作栏选中落 fork }
    Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    CheckTrue(not Sess.State.Modal.ForkOpen, 'esc closes fork');
    CheckEqual(6, Sess.ModalSel, 'esc sel lands fork');
  finally
    Sess.Free;
    B.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ FH-D2-① cross 键路（真 `TuiSession` 路径）：双会话落盘 →
  picker（候选=异会话）→ Enter 出结果行（统计 + =/-/+ 行可达）。
  空态腿：单会话家 → picker 'no targets'。 }
procedure TestFCrossKeyRoute;
var
  Home: string;
  S1, S2: TSession;
  Snap: TSessionSnapshot;
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  I: Integer;
begin
  Home := TempDir('', 'code888-fxkey-');
  S1 := CreatePersistedSession(Home, '/ws/fxkey', 'fxa');
  S1.Title := 'alpha session';
  S1.RecordMessage(MakeTextMessage('m1', mrUser, 'alpha one'), 'test');
  S1.SaveMeta;
  S1.Free;
  S2 := CreatePersistedSession(Home, '/ws/fxkey', 'fxb');
  S2.Title := 'beta session';
  S2.RecordMessage(MakeTextMessage('n1', mrUser, 'beta one'), 'test');
  S2.RecordMessage(MakeTextMessage('n2', mrUser, 'beta two'), 'test');
  S2.SaveMeta;
  S2.Free;
  S1 := LoadSessionById(Home, 'fxa');
  try
    Snap := S1.SnapshotOf('Idle');
  finally
    S1.Free;
  end;
  Snap.Id := 'fxa';
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  try
    Sess.SetSessionHome(Home);
    Sess.SetWorkRoot('/ws/fxkey');
    Sess.SetSnapshot(Snap);
    Sess.Render(B);
    CheckTrue(Sess.ModalOpenRoot('m1'), 'modal opens');
    { ↓×7 → xdiff(7)（P3-bptui breakpoint@4 后移一位） }
    for I := 1 to 7 do
      Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
    CheckEqual(7, Sess.ModalSel, 'down x7 selects xdiff');
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckTrue(Sess.State.Modal.XOpen, 'cross picker opens');
    CheckEqual(1, Sess.ModalCrossCandidateCountForTest, 'one other session');
    Sess.Render(B);
    CheckTrue(Pos('选择会话', AllText(B)) > 0, 'cross picker title renders');
    CheckTrue(Pos('beta session', AllAsString(B)) > 0, 'cross candidate row renders');
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckTrue(Sess.State.Modal.XResult, 'enter builds cross result');
    CheckTrue(Sess.ModalCrossItemCountForTest > 0, 'cross rows built');
    Sess.Render(B);
    CheckTrue(Pos('xdiff', AllAsString(B)) > 0, 'cross result title renders');
    { Esc 两段：结果→picker→动作栏（选中落 xdiff） }
    Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    CheckTrue(not Sess.State.Modal.XResult, 'esc1 back to picker');
    Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    CheckTrue(not Sess.State.Modal.XOpen, 'esc2 closes cross');
    CheckEqual(7, Sess.ModalSel, 'esc2 sel lands xdiff');
  finally
    Sess.Free;
    B.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ 补刀：cross 失败键路（候选会话落盘后被删 → Enter 经 efStatusNote 载 CrossLastError，
  与 TestFForkKeyRouteFailure 同形）。 }
procedure TestFCrossKeyRouteNote;
var
  Home: string;
  S1, S2: TSession;
  Snap: TSessionSnapshot;
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  I: Integer;
begin
  Home := TempDir('', 'code888-fxnote-');
  S1 := CreatePersistedSession(Home, '/ws/fxkey', 'fxa');
  S1.Title := 'alpha session';
  S1.RecordMessage(MakeTextMessage('m1', mrUser, 'alpha one'), 'test');
  S1.SaveMeta;
  S1.Free;
  S2 := CreatePersistedSession(Home, '/ws/fxkey', 'fxb');
  S2.Title := 'beta session';
  S2.RecordMessage(MakeTextMessage('n1', mrUser, 'beta one'), 'test');
  S2.SaveMeta;
  S2.Free;
  S1 := LoadSessionById(Home, 'fxa');
  try
    Snap := S1.SnapshotOf('Idle');
  finally
    S1.Free;
  end;
  Snap.Id := 'fxa';
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  try
    Sess.SetSessionHome(Home);
    Sess.SetWorkRoot('/ws/fxkey');
    Sess.SetSnapshot(Snap);
    Sess.Render(B);
    CheckTrue(Sess.ModalOpenRoot('m1'), 'modal opens');
    for I := 1 to 7 do
      Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckTrue(Sess.State.Modal.XOpen, 'cross picker opens');
    CheckEqual(1, Sess.ModalCrossCandidateCountForTest, 'one other session');
    { 候选落盘后删除 → Enter 重建失败 → efStatusNote 载因
      （工作区键落盘态为编码形，删错键删不掉，见 TestDCrossLastError） }
    RemoveAll(SessionPersistPath(Home, EncodeWorkspaceKey('/ws/fxkey'), 'fxb'));
    Fx[0].Kind := efNone;
    Fx[0].Payload := '';
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckEqual(Int64(Ord(efStatusNote)), Int64(Ord(Fx[0].Kind)), 'cross failure surfaces note');
    CheckTrue(Fx[0].Payload <> '', 'note carries CrossLastError');
  finally
    Sess.Free;
    B.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ D-T3/D-T5 picker复位：Fork/X/Diff选中开关后复零（state.pas:871-941纯面）。 }
procedure TestDCrossPickerReset;
var
  M: TTuiModalState;
begin
  M := Default(TTuiModalState);
  M.ForkSel := 3;
  SessionModalForkClose(M);
  CheckEqual(0, M.ForkSel, 'fork close resets sel');
  M.XSel := 2;
  M.XResSel := 5;
  SessionModalXClose(M);
  CheckEqual(0, M.XSel, 'x close resets sel');
  CheckEqual(0, M.XResSel, 'x close resets ressel');
  M.XResSel := 4;
  SessionModalXBackToPicker(M);
  CheckEqual(0, M.XResSel, 'x back resets ressel');
  M.DiffSel := 4;
  M.DiffResSel := 6;
  SessionModalDiffClose(M);
  CheckEqual(0, M.DiffSel, 'diff close resets sel');
  CheckEqual(0, M.DiffResSel, 'diff close resets ressel');
end;

{ D-T5 口径钉住：RebuildCrossDiff后LeftTools=工具总数且RightTools=0
  （文本面借统计字段；dcb含1 tool_use）。 }
procedure TestDCrossStatsCaliber;
var
  Home, WKey: string;
  A, B: TSession;
  Msg: TMessage;
  SnapA: TSessionSnapshot;
  CtlTree: TResponseTree;
  Ctl: TNodeModalCtl;
begin
  Home := TempDir('', 'code888-dcal-');
  WKey := EncodeWorkspaceKey('/ws/dcal');
  A := CreatePersistedSession(Home, '/ws/dcal', 'dca');
  A.RecordMessage(MakeTextMessage('m1', mrUser, 'same line'), 'test');
  A.SaveMeta;
  A.Free;
  B := CreatePersistedSession(Home, '/ws/dcal', 'dcb');
  B.RecordMessage(MakeTextMessage('m1', mrUser, 'same line'), 'test');
  Msg := Default(TMessage);
  Msg.Id := 'a1';
  Msg.Role := mrAssistant;
  SetLength(Msg.Parts, 1);
  Msg.Parts[0].Kind := pkToolUse;
  Msg.Parts[0].ToolUse := MakeToolCall('c1', 'bash', '{}', tsPending);
  B.RecordMessage(Msg, 'test');
  B.SaveMeta;
  B.Free;
  A := LoadSessionById(Home, 'dca');
  try
    SnapA := A.SnapshotOf('Idle');
  finally
    A.Free;
  end;
  CtlTree := TuiBuildTree(SnapA);
  Ctl := TNodeModalCtl.Create(nil, @CtlTree, nil, nil,
    TuiThemeBuild(ttGrokNight), nil, nil, nil, nil, nil, nil, nil, nil, nil);
  try
    Ctl.SetCurrentSessionId('dca');
    Ctl.RebuildCrossDiff(Home, WKey, 'dcb');
    CheckEqual(Int64(1), Int64(Ctl.CrossDiffStats.LeftTools), 'left tools equals tool total');
    CheckEqual(Int64(0), Int64(Ctl.CrossDiffStats.RightTools), 'right tools zero');
  finally
    Ctl.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ D-T5 CrossLastError：空目标/树未绑定/比较失败三路记因，成功留空。 }
procedure TestDCrossLastError;
var
  Home, WKey: string;
  A: TSession;
  SnapA: TSessionSnapshot;
  CtlTree: TResponseTree;
  Ctl, CtlNil: TNodeModalCtl;
begin
  Home := TempDir('', 'code888-dcerr-');
  WKey := EncodeWorkspaceKey('/ws/dcerr');
  A := CreatePersistedSession(Home, '/ws/dcerr', 'dea');
  A.RecordMessage(MakeTextMessage('m1', mrUser, 'hello'), 'test');
  A.SaveMeta;
  A.Free;
  A := CreatePersistedSession(Home, '/ws/dcerr', 'deb');
  A.RecordMessage(MakeTextMessage('m1', mrUser, 'hello'), 'test');
  A.SaveMeta;
  A.Free;
  A := LoadSessionById(Home, 'dea');
  try
    SnapA := A.SnapshotOf('Idle');
  finally
    A.Free;
  end;
  CtlTree := TuiBuildTree(SnapA);
  Ctl := TNodeModalCtl.Create(nil, @CtlTree, nil, nil,
    TuiThemeBuild(ttGrokNight), nil, nil, nil, nil, nil, nil, nil, nil, nil);
  CtlNil := TNodeModalCtl.Create(nil, nil, nil, nil,
    TuiThemeBuild(ttGrokNight), nil, nil, nil, nil, nil, nil, nil, nil, nil);
  try
    Ctl.SetCurrentSessionId('dea');
    Ctl.RebuildCrossDiff(Home, WKey, '');
    CheckTrue(Ctl.CrossLastError <> '', 'empty target errors');
    Ctl.RebuildCrossDiff(Home, WKey, 'missing');
    CheckTrue(Ctl.CrossLastError <> '', 'unknown other errors');
    CtlNil.RebuildCrossDiff(Home, WKey, 'deb');
    CheckTrue(CtlNil.CrossLastError <> '', 'unbound tree errors');
    Ctl.RebuildCrossDiff(Home, WKey, 'deb');
    CheckEqual('', Ctl.CrossLastError, 'success leaves empty');
  finally
    Ctl.Free;
    CtlNil.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ D-T5 行文复用：CrossDiffRows前缀'= ▸ '/'- ▸ '/'+ ▸ '且无'✗/tok'后缀。 }
procedure TestDCrossRowText;
var
  Home, WKey: string;
  A, B: TSession;
  SnapA: TSessionSnapshot;
  CtlTree: TResponseTree;
  Ctl: TNodeModalCtl;
  Rows: array[0..15] of string;
  N, I: Integer;
begin
  Home := TempDir('', 'code888-dcrow-');
  WKey := EncodeWorkspaceKey('/ws/dcrow');
  A := CreatePersistedSession(Home, '/ws/dcrow', 'dra');
  A.RecordMessage(MakeTextMessage('m1', mrUser, 'same line'), 'test');
  A.RecordMessage(MakeTextMessage('m2', mrUser, 'only a'), 'test');
  A.SaveMeta;
  A.Free;
  B := CreatePersistedSession(Home, '/ws/dcrow', 'drb');
  B.RecordMessage(MakeTextMessage('m1', mrUser, 'same line'), 'test');
  B.RecordMessage(MakeTextMessage('m2', mrUser, 'only b'), 'test');
  B.SaveMeta;
  B.Free;
  A := LoadSessionById(Home, 'dra');
  try
    SnapA := A.SnapshotOf('Idle');
  finally
    A.Free;
  end;
  CtlTree := TuiBuildTree(SnapA);
  Ctl := TNodeModalCtl.Create(nil, @CtlTree, nil, nil,
    TuiThemeBuild(ttGrokNight), nil, nil, nil, nil, nil, nil, nil, nil, nil);
  try
    Ctl.SetCurrentSessionId('dra');
    Ctl.RebuildCrossDiff(Home, WKey, 'drb');
    N := Ctl.CrossDiffRows(Rows);
    CheckTrue(N > 0, 'cross rows produced');
    for I := 0 to N - 1 do
    begin
      CheckTrue((Pos('= ▸ ', Rows[I]) = 1) or (Pos('- ▸ ', Rows[I]) = 1) or
        (Pos('+ ▸ ', Rows[I]) = 1), 'row prefix');
      CheckTrue(Pos('✗', Rows[I]) = 0, 'no fail suffix');
      CheckTrue(Pos('tok', Rows[I]) = 0, 'no tok suffix');
    end;
  finally
    Ctl.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ D-T5 阈值四处同值：符号单源pin（tree.pas两处+export.pas一处直读符号）。 }
procedure TestDDegradeThresholdPin;
begin
  CheckEqual(Int64(1000000), Int64(CODE888_DIFF_DEGRADE_PROD), 'degrade threshold pin');
end;

{ D-T3 空槽键路级：真TuiSession空AEffects→零effect（Ctl级已钉False+AEffects判据，此处不断言落盘计数）。 }
procedure TestDForkEmptySlotKeyRoute;
var
  Home: string;
  Src: TSession;
  Snap: TSessionSnapshot;
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  EmptyFx: array of TTuiEffect;
  N: Integer;
begin
  Home := TempDir('', 'code888-dfslot-');
  Src := CreatePersistedSession(Home, '/ws/dfslot', 'dfs');
  Src.RecordMessage(MakeTextMessage('m1', mrUser, 'only'), 'test');
  Src.SaveMeta;
  Src.Free;
  Src := LoadSessionById(Home, 'dfs');
  try
    Snap := Src.SnapshotOf('Idle');
  finally
    Src.Free;
  end;
  Snap.Id := 'no-such-session';
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  try
    Sess.SetSessionHome(Home);
    Sess.SetWorkRoot('/ws/dfslot');
    Sess.SetSnapshot(Snap);
    Sess.Render(B);
    CheckTrue(Sess.ModalOpenRoot('m1'), 'modal opens');
    Sess.ApplyMsg(TuiMsgModalAction(kModalActFork), Fx);
    CheckTrue(Sess.State.Modal.ForkOpen, 'fork opens via action');
    SetLength(EmptyFx, 0);
    N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, EmptyFx);
    CheckEqual(0, N, 'empty slot emits no effect');
    CheckTrue(Sess.State.Modal.ForkOpen, 'failure keeps picker');
  finally
    Sess.Free;
    B.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ U1 生产闭环 e：工作区键透传——SetWorkRoot 注入 keyroute 后 Ctrl+G 仍闭环
  （索引缺席回退召回；非空键直达 FetchIds，空索引回退，不断言索引命中）。 }
procedure TestGlobalSearchKeyRouteWorkspaceKey;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
begin
  Sess := MakeTreeSession;
  Sess.SetSessionHome('/tmp/gs-home-probe-absent');
  Sess.SetWorkRoot('/tmp/gs-ws-probe-absent');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('h'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('g'), [kmCtrl]).Key, Fx);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opens with workspace key set');
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('个匹配', AllText(B)) > 0, 'workspace key still lands done via fallback');
  Sess.Free;
  B.Free;
end;

{ settings modal 装配（HelpRows 真实消费）：Ctrl+, 开后渲染含外观行；
  Esc 关后行消失；与搜索态正交共存。 }
procedure TestSettingsModalOpenRender;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  { launch 播种同源：生产由 LaunchTui 调 EnsureDefaultSettings，门测显式播种。
    T-34：生效值同源——launch 用同一套 SettingsSetGlobalEffective 上屏。 }
  EnsureDefaultSettings;
  SettingsSetGlobalEffective('tui.theme', 'tokyo-night');
  SettingsSetGlobalEffective('tui.animations', 'off');
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  N := Sess.ApplyEvent(KeyCharEvent(Ord(','), [kmCtrl]).Key, Fx);
  CheckEqual(0, N, 'ctrl+, toggle emits no effect');
  { U1 同路：先开展示态后开模态，行只在 RenderOverlay 被调时可见 }
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opens for settings overlay');
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('[外观]', AllText(B)) > 0, 'settings open renders category row');
  CheckTrue(Pos('tui.theme', AllText(B)) > 0, 'settings open renders key row');
  CheckTrue(Pos('tui.theme=tokyo-night', AllText(B)) > 0,
    'settings row shows effective config value');
  CheckTrue(Pos('tui.editor.vim', AllText(B)) = 0,
    'removed fake setting absent from panel');
  Sess.Free;
  B.Free;
end;

procedure TestSettingsModalEscClose;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
begin
  EnsureDefaultSettings;
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyEvent(KeyCharEvent(Ord(','), [kmCtrl]).Key, Fx);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opens for esc close');
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('tui.theme', AllText(B)) > 0, 'settings rows visible before esc');
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('tui.theme', AllText(B)) = 0, 'esc closes settings rows');
  CheckTrue(Pos('[外观]', AllText(B)) = 0, 'esc closes category rows');
  { 首按 Esc 关模态（上游 KeyNodeModal 内层优先），再按关 settings 态；
    重开模态验 settings 态已关而非仅随模态隐藏 }
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal reopens after double esc');
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('tui.theme', AllText(B)) = 0, 'settings state closed not hidden');
  Sess.Free;
  B.Free;
end;

procedure TestSettingsModalOrthogonalSearch;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
begin
  EnsureDefaultSettings;
  Sess := MakeTreeSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('h'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('g'), [kmCtrl]).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord(','), [kmCtrl]).Key, Fx);
  CheckTrue(Sess.ModalOpenRoot('u1'), 'modal opens with both overlays');
  B.Free;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('个匹配', AllText(B)) > 0, 'search row coexists');
  CheckTrue(Pos('tui.theme', AllText(B)) > 0, 'settings rows coexist');
  Sess.Free;
  B.Free;
end;

{ FM-H change-groups-counts：行语言 + 工作区/暂存计数 + 未知收敛 }
procedure TestChangeGroupsCounts;
var
  Paths: array of string;
  Status: array of Char;
  Add, Del: array of Integer;
  S: TChangeGroupSummary;
begin
  SetLength(Paths, 4);
  Paths[0] := 'src/a.pas'; Paths[1] := 'src/b.pas';
  Paths[2] := 'docs/c.md'; Paths[3] := 'old/d.pas';
  SetLength(Status, 4);
  Status[0] := 'M'; Status[1] := 'A'; Status[2] := 'D'; Status[3] := 'X';
  SetLength(Add, 4);
  Add[0] := 14; Add[1] := 3; Add[2] := 0; Add[3] := -2;
  SetLength(Del, 4);
  Del[0] := 2; Del[1] := 0; Del[2] := 7; Del[3] := 1;

  S := TuiChangeGroups(Paths, Status, Add, Del);
  CheckTrue(System.Length(S.Lines) = 4, 'four rows');
  CheckEqual('M src/a.pas +14 -2', S.Lines[0], 'modified row');
  CheckEqual('A src/b.pas +3 -0', S.Lines[1], 'added row');
  CheckEqual('D docs/c.md +0 -7', S.Lines[2], 'deleted row');
  CheckEqual('? old/d.pas +0 -1', S.Lines[3], 'unknown converges to ?');
  CheckEqual(3, S.WorkCount, 'work count M/D/?');
  CheckEqual(1, S.StagedCount, 'staged count A');

  Paths := nil;

  S := TuiChangeGroups(Paths, Status, Add, Del);
  CheckTrue(System.Length(S.Lines) = 0, 'empty paths empty');
  CheckTrue((S.WorkCount = 0) and (S.StagedCount = 0), 'empty counts zero');
end;

{ FM-H change-hunks-aggregate：DiffQuery hunks → 分组行（A/M/D 判定 +
  +/- 扫行跳文件头 + 同文件累加 + 空名跳过 + 失败形收敛） }
procedure TestChangeHunksAggregate;
var
  H: TWorkspaceDiffHunkArray;
  S: TChangeGroupSummary;
  Sess: TuiSession;
  F: TFakeRuntimePort;
  RI: IWorkspaceRead;
begin
  SetLength(H, 4);
  H[0].FileOld := '';
  H[0].FileNew := 'new/b.pas';
  SetLength(H[0].Lines, 3);
  H[0].Lines[0] := '+++ b/new/b.pas';
  H[0].Lines[1] := '+a';
  H[0].Lines[2] := '+b';
  H[1].FileOld := 'src/a.pas';
  H[1].FileNew := 'src/a.pas';
  SetLength(H[1].Lines, 4);
  H[1].Lines[0] := '--- a/src/a.pas';
  H[1].Lines[1] := '-x';
  H[1].Lines[2] := '+y';
  H[1].Lines[3] := ' ctx';
  H[2].FileOld := 'src/a.pas';
  H[2].FileNew := 'src/a.pas';
  SetLength(H[2].Lines, 1);
  H[2].Lines[0] := '+z';
  H[3].FileOld := 'old/d.pas';
  H[3].FileNew := '';
  SetLength(H[3].Lines, 1);
  H[3].Lines[0] := '-q';
  S := TuiChangeSummaryFromHunks(H);
  CheckTrue(System.Length(S.Lines) = 3, 'three files grouped');
  CheckEqual('A new/b.pas +2 -0', S.Lines[0], 'added skips header');
  CheckEqual('M src/a.pas +2 -1', S.Lines[1], 'same file accumulates');
  CheckEqual('D old/d.pas +0 -1', S.Lines[2], 'deleted row');
  CheckEqual(2, S.WorkCount, 'work M/D');
  CheckEqual(1, S.StagedCount, 'staged A');
  H := nil;
  S := TuiChangeSummaryFromHunks(H);
  CheckTrue(System.Length(S.Lines) = 0, 'empty hunks empty');

  { 桥真路：nil 桥 → 空；失败桥 → 空；成功桥 → 行。 }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  F := TFakeRuntimePort.Create;
  try
    Sess.SetSnapshot(MakeSnap('changes'));
    Sess.SetWorkspaceRead(nil);
    Sess.RefreshChanges;
    F.FakeDiffOk := False;
    RI := F as IWorkspaceRead;
    Sess.SetWorkspaceRead(RI);
    Sess.RefreshChanges;
    F.FakeDiffOk := True;
    F.FakeDiffHunks := H;
    Sess.RefreshChanges;
  finally
    Sess.Free;
    RI := nil;
  end;
end;

{ FM-A side-tab-titles：页签默认 tabFiles + 头文本含四页 + 计数进头 + 窄宽截断 }
procedure TestSideTabTitles;
var
  H: string;
begin
  CheckTrue(SideTabDefault = tabFiles, 'default tab is files');
  CheckEqual('文件', SideTabTitle(tabFiles), 'files title');
  CheckEqual('变更', SideTabTitle(tabChanges), 'changes title');
  CheckEqual('待办', SideTabTitle(tabTodos), 'todos title');
  CheckEqual('信息', SideTabTitle(tabContext), 'context title');
  H := SessionViewSideTabHeader(tabFiles, 12, 3, 2, 5, 60);
  CheckTrue(Pos('文件', H) > 0, 'header has files');
  CheckTrue(Pos('变更 3', H) > 0, 'header has change count');
  CheckTrue(Pos('待办 2/5', H) > 0, 'header has todo count');
  CheckTrue(Pos('信息', H) > 0, 'header has context');
  H := SessionViewSideTabHeader(tabChanges, 12, 3, 2, 5, 60);
  CheckTrue(Pos('[变更 3]', H) > 0, 'active tab bracketed');
  H := SessionViewSideTabHeader(tabFiles, 12, 3, 2, 5, 10);
  CheckTrue(System.Length(H) <= 10, 'narrow width truncated');
end;

{ FM-A side-tab-pages：四页只读渲染（文件/变更/待办/Context 保底）经真渲染路 }
procedure TestSideTabPages;
var
  B: TBuffer;
  Th: TTuiTheme;
  R: Integer;
  Names: array of string;
  IsDir: array of Boolean;
  Sum: TChangeGroupSummary;
  Paths: array of string;
  St: array of Char;
  Add, Del: array of Integer;
  Todos: TTodoItemArray;
  EmptyNames: array of string;
  EmptyBools: array of Boolean;
  EmptyTools: array of string;
  EmptySubs: TSubagentInfoArray;
  EmptyBpRows: TBreakpointPanelRowArray;
  NoCollapse: array of string;
  FtState: TFileTreeState;
begin
  Th := TuiThemeBuild(ttGrokNight);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 20), TCell(CELL_EMPTY));
  SetLength(Names, 3);
  Names[0] := 'src'; Names[1] := 'a.pas'; Names[2] := 'b.pas';
  SetLength(IsDir, 3);
  IsDir[0] := True; IsDir[1] := False; IsDir[2] := False;
  { 文件页经 core IFileTree 装配渲染（目录在前 + 尾 '/' + 当前 ' ●'）。 }
  FilePaneFileTreeState('', Names, IsDir, NoCollapse, 1, FtState);
  R := SessionViewSideFilesPage(B, 0, 0, 20, 40, FtState, Th);
  CheckTrue(R = 3, 'three file rows');
  CheckTrue(Pos('src/', RowAsString(B, 0)) > 0, 'dir row has slash');
  CheckTrue(Pos('●', RowAsString(B, 1)) > 0, 'selected row has dot');
  FtState := TFileTreeState.Empty;
  R := SessionViewSideFilesPage(B, 0, 0, 20, 40, FtState, Th);
  CheckTrue(Pos(FileEmptyPlaceholder, RowAsString(B, 0)) > 0, 'empty placeholder');
  FtState := TFileTreeState.Empty;
  R := SessionViewSideFilesPage(B, 0, 0, 20, 40, FtState, Th, True);
  CheckTrue(Pos(FileErrorPlaceholder, RowAsString(B, 0)) > 0, 'error placeholder');
  SetLength(Paths, 2);
  Paths[0] := 'src/a.pas'; Paths[1] := 'new/b.pas';
  SetLength(St, 2);
  St[0] := 'M'; St[1] := 'A';
  SetLength(Add, 2);
  Add[0] := 14; Add[1] := 3;
  SetLength(Del, 2);
  Del[0] := 2; Del[1] := 0;
  Sum := TuiChangeGroups(Paths, St, Add, Del);
  R := SessionViewSideChangesPage(B, 0, 0, 20, 40, Sum, Th);
  CheckTrue(R = 2, 'two change rows');
  CheckTrue(Pos('M src/a.pas', RowAsString(B, 0)) > 0, 'modified row');
  R := SessionViewSideChangesPage(B, 0, 0, 20, 40, Sum, Th, True);
  CheckTrue(Pos(FileErrorPlaceholder, RowAsString(B, 0)) > 0,
    'changes fail placeholder');
  SetLength(Todos, 2);
  Todos[0].Status := 'in_progress'; Todos[0].Content := '接线';
  Todos[1].Status := 'completed'; Todos[1].Content := '已做';
  R := SessionViewSideTodosPage(B, 0, 0, 20, 40, Todos, Th);
  CheckTrue(R = 2, 'two todo rows');
  CheckTrue(Pos('●', RowAsString(B, 0)) > 0, 'running dot');
  CheckTrue(Pos('✓', RowAsString(B, 1)) > 0, 'done check');
  R := SessionViewSideContextPage(B, 0, 0, 20, 40, 50, 'm', 's', EmptyTools, EmptySubs, EmptyBpRows, False, Th, 0);
  CheckTrue(R >= 0, 'context page renders legacy panels');
  B.Free;
end;

{ P3-panel row5 门测：断点面板纯渲染（行文/占位/灰显三件经真 view.panel 面；
  不重实现行文逻辑；capped 全块 Dim 灰显但行文不变）。 }
procedure TestBreakpointPanelRender;
var
  B: TBuffer;
  Th: TTuiTheme;
  Rows, EmptyBpRows: TBreakpointPanelRowArray;
  R: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 20), TCell(CELL_EMPTY));
  { 空表：标题 + 空表词占位（与 ListNote 空表同词，P2-68 单源） }
  R := SessionViewSideBreakpointsRender(B, 0, 0, 20, 40, EmptyBpRows, False, Th);
  CheckTrue(R = 2, 'empty panel title+placeholder');
  CheckTrue(Pos('Breakpoints', RowAsString(B, 0)) > 0, 'panel title renders');
  CheckTrue(Pos(BreakpointEmptyNoteText, RowAsString(B, 1)) > 0, 'empty placeholder');
  { 两行：'bash on' + 'read off'（行文与 ListNote 同形） }
  SetLength(Rows, 2);
  Rows[0].Id := 'bash'; Rows[0].Enabled := True;
  Rows[1].Id := 'read'; Rows[1].Enabled := False;
  R := SessionViewSideBreakpointsRender(B, 0, 0, 20, 40, Rows, False, Th);
  CheckTrue(R = 3, 'two rows panel title+2');
  CheckTrue(Pos('bash on', RowAsString(B, 1)) > 0, 'enabled row on');
  CheckTrue(Pos('read off', RowAsString(B, 2)) > 0, 'disabled row off');
  { 灰显：行文不变（cap=False 全块 Dim，字同形） }
  R := SessionViewSideBreakpointsRender(B, 0, 0, 20, 40, Rows, True, Th);
  CheckTrue(R = 3, 'capped panel same rows');
  CheckTrue(Pos('bash on', RowAsString(B, 1)) > 0, 'capped keeps text');
  CheckTrue(Pos('read off', RowAsString(B, 2)) > 0, 'capped keeps text');
  B.Free;
end;

{ P3-panel row5 门测：行文解析纯面（桥 ANote 反向解析；'no breakpoints'
  即空；坏段跳过；cap 封顶；与 BreakpointListNote 往返一致；
  P2-60 解析词单源钉住：认可词即单源词，改词即本腿红）。 }
procedure TestBreakpointPanelRowsParse;
var
  Rows: TBreakpointPanelRowArray;
begin
  CheckEqual('on', BreakpointEnabledStateText(True), 'parse word on single-source');
  CheckEqual('off', BreakpointEnabledStateText(False), 'parse word off single-source');
  CheckEqual(BreakpointEmptyNoteText, 'no breakpoints', 'empty word literal');
  Rows := TuiBreakpointPanelRowsFromNote(BreakpointEmptyNoteText, 64);
  CheckEqual(0, System.Length(Rows), 'empty note parses empty');
  Rows := TuiBreakpointPanelRowsFromNote('', 64);
  CheckEqual(0, System.Length(Rows), 'blank note parses empty');
  Rows := TuiBreakpointPanelRowsFromNote('bash on, read off', 64);
  CheckEqual(2, System.Length(Rows), 'two segs parse');
  CheckEqual('bash', Rows[0].Id, 'first id');
  CheckTrue(Rows[0].Enabled, 'first enabled');
  CheckEqual('read', Rows[1].Id, 'second id');
  CheckTrue(not Rows[1].Enabled, 'second disabled');
  Rows := TuiBreakpointPanelRowsFromNote('bash on, bogus, read maybe', 64);
  CheckEqual(1, System.Length(Rows), 'bad segs skipped');
  CheckEqual('bash', Rows[0].Id, 'good seg kept');
  Rows := TuiBreakpointPanelRowsFromNote('bash on, read off', 1);
  CheckEqual(1, System.Length(Rows), 'cap truncates');
end;

{ P3-panel row5 门测：泵缝经真 loop 落 Fake 窄口（set→面板行回填；
  clear→行摘除；capped 预置→灰显开关；与 Side 同 tick 同分支）。
  Fake 即快照窄口真源（PreloadedSnap 供 PumpSnapshot；Bp 表供面板行文）。 }
{ P3-panel pump 缝见 test_loop（同 Fake 真源；test_session 只覆纯面，避免跨单元泵重复）。 }


{ FM-A tab-cycle dispatch：taFilePaneNext/Prev 经 ApplyMsg 真路循环切页 }
procedure TestFilePaneTabCycle;
var
  Sess: TuiSession;
  Fx: array of TTuiEffect;
  M: TTuiMsg;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    Sess.SetSnapshot(MakeSnap('hello'));
    CheckTrue(Sess.FilePaneTab = 0, 'default tab files (ord 0)');
    M := TuiMsgFilePaneNext;
    Sess.ApplyMsg(M, Fx);
    CheckTrue(Sess.FilePaneTab = 1, 'next -> changes');
    Sess.ApplyMsg(M, Fx);
    CheckTrue(Sess.FilePaneTab = 2, 'next -> todos');
    Sess.ApplyMsg(M, Fx);
    CheckTrue(Sess.FilePaneTab = 3, 'next -> context');
    Sess.ApplyMsg(M, Fx);
    CheckTrue(Sess.FilePaneTab = 0, 'next wraps to files');
    M := TuiMsgFilePanePrev;
    Sess.ApplyMsg(M, Fx);
    CheckTrue(Sess.FilePaneTab = 3, 'prev wraps to context');
  finally
    Sess.Free;
  end;
end;
{ FM-J file-empty-error-placeholder：空目录/整页失败/单行失败行尾 }
procedure TestFileEmptyErrorPlaceholder;
var
  Sess: TuiSession;
  Dirs: TSessionCompleteDirArray;
begin
  CheckEqual('empty directory', FileEmptyPlaceholder, 'empty dir text');
  CheckEqual('listing unavailable', FileErrorPlaceholder, 'error page text');
  CheckEqual('src/a.pas ?', FileFailedSuffix('src/a.pas'), 'failed suffix');
  CheckEqual(' ?', FileFailedSuffix(''), 'empty row suffix');
  { 失败注入经真路：SetCompletionDirs 失败旗 → 失败占位语义（不留旧行）。 }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    SetLength(Dirs, 1);
    Dirs[0].Name := 'old.pas';
    Dirs[0].IsDir := False;
    Sess.SetCompletionDirs('./', Dirs);
    CheckTrue(Sess.FilePaneEntryCount = 1, 'one entry before fail');
    Sess.SetCompletionDirs('./', nil, True);
    CheckTrue(Sess.FilePaneEntryCount = 0, 'failed clears rows');
  finally
    Sess.Free;
  end;
end;

{ FM-H file-changes-failed-placeholder：查询失败走失败占位（与无变更区分） }
procedure TestFileChangesFailedPlaceholder;
var
  Sess: TuiSession;
  B: TBuffer;
  F: TFakeRuntimePort;
  RI: IWorkspaceRead;
  H: TWorkspaceDiffHunkArray;
  Fx: array of TTuiEffect;
  Dirs: TSessionCompleteDirArray;
  LJoined: string;
  I: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  F := TFakeRuntimePort.Create;
  try
    Sess.SetSnapshot(MakeSnap('changes-fail'));
    SetLength(Dirs, 1);
    Dirs[0].Name := 'old.pas';
    Dirs[0].IsDir := False;
    Sess.SetCompletionDirs('./', Dirs);
    F.FakeDiffOk := False;
    RI := F as IWorkspaceRead;
    Sess.SetWorkspaceRead(RI);
    Sess.RefreshChanges;
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 60), TCell(CELL_EMPTY));
    Sess.Render(B);
    LJoined := '';
    for I := 0 to 12 do
      LJoined := LJoined + RowAsString(B, I);
    CheckTrue(Pos('listing unavailable', LJoined) = 0, 'changes fail not file text');
    Sess.ApplyMsg(TuiMsgFilePaneNext, Fx);
    Sess.Render(B);
    LJoined := '';
    for I := 0 to 20 do
      LJoined := LJoined + RowAsString(B, I);
    CheckTrue(Pos(FileErrorPlaceholder, LJoined) > 0, 'changes fail placeholder');
    F.FakeDiffOk := True;
    H := nil;
    F.FakeDiffHunks := H;
    Sess.RefreshChanges;
    Sess.Render(B);
    LJoined := '';
    for I := 0 to 20 do
      LJoined := LJoined + RowAsString(B, I);
    CheckTrue(Pos(FileErrorPlaceholder, LJoined) = 0, 'recovered clears fail');
    B.Free;
  finally
    Sess.Free;
    RI := nil;
  end;
end;

{ FM-I file-pane-session-wire：键/鼠标/切页/过滤真路（经 ApplyEvent +
  ApplyMouseEffect + SetCompletionDirs + Render 落 rect；Ctrl+F 穿透左树） }
procedure TestFilePaneSessionWire;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array of TTuiEffect;
  Dirs: TSessionCompleteDirArray;
  LJoined: string;
  I: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    Sess.SetSnapshot(MakeSnap('hello'));
    SetLength(Dirs, 4);
    Dirs[0].Name := 'src';
    Dirs[0].IsDir := True;
    Dirs[1].Name := 'b.pas';
    Dirs[1].IsDir := False;
    Dirs[2].Name := 'a.pas';
    Dirs[2].IsDir := False;
    Dirs[3].Name := '';
    Dirs[3].IsDir := False;
    Sess.SetCompletionDirs('./', Dirs);
    { 未聚焦：方向键穿透（选中不动，编辑器/树零回归）。 }
    Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
    CheckTrue(Sess.FilePaneSel = 0, 'unfocused down passes');
    CheckFalse(Sess.FilePaneFocused, 'starts unfocused');
    { 宽屏渲染落 rect（挂载后 Files 页渲染：页签头 + 真行）。 }
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 60), TCell(CELL_EMPTY));
    Sess.Render(B);
    CheckTrue(Sess.FilePaneSideRect.Width > 0, 'side rect landed');
    LJoined := '';
    for I := 0 to 12 do
      LJoined := LJoined + RowAsString(B, I);
    { CJK 宽字符续格打断相邻汉字（RowAsString 逐格拼接）→ 单字断言。 }
    CheckTrue((Pos('文', LJoined) > 0) and (Pos('件', LJoined) > 0),
      'tab header rendered');
    CheckTrue(Pos('src/', LJoined) > 0, 'core row rendered');
    CheckTrue(Pos(' ?', LJoined) > 0, 'failed row rendered');
    { 单击聚焦 + 选中跟随（栏内第一可视行）。 }
    Sess.ApplyMouseEffect(mkDown, mbLeft,
      Sess.FilePaneSideRect.X + 1, Sess.FilePaneSideRect.Y + 1, 0, Fx);
    CheckTrue(Sess.FilePaneFocused, 'click focuses');
    { 聚焦后导航：下移选中；Alt+PgDn 切页并保持聚焦。 }
    Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
    CheckTrue(Sess.FilePaneSel = 1, 'focused down moves');
    Sess.ApplyEvent(KeyCodeEvent(kcPageDown, [kmAlt]).Key, Fx);
    CheckTrue(Sess.FilePaneTab = 1, 'alt+pgdn next tab');
    CheckTrue(Sess.FilePaneFocused, 'tab cycle keeps focus');
    { 过滤键：切回 Files 后 '/' 进模式 + 'a' 收窄 + Esc 退模式再 Esc 失焦。 }
    Sess.ApplyMsg(TuiMsgFilePanePrev, Fx);
    CheckTrue(Sess.FilePaneTab = 0, 'back to files');
    Sess.ApplyEvent(KeyCharEvent(Ord('/'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('.'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('p'), []).Key, Fx);
    CheckEqual('a.p', Sess.FilePaneFilterText, 'filter accumulates');
    CheckTrue(Sess.FilePaneEntryCount = 1, 'filter narrows to a.pas');
    Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    CheckFalse(Sess.FilePaneFocused, 'double esc blurs');
    { Ctrl+F 穿透：失焦 + 树可视时不被文件窗吞。 }
    Sess.ApplyEvent(KeyCharEvent(Ord('f'), [kmCtrl]).Key, Fx);
    CheckFalse(Sess.FilePaneFocused, 'ctrl+f not grabbed');
    B.Free;
  finally
    Sess.Free;
  end;
end;

{ FM-C file-hidden-switch：默认藏点文件，显式开才重走（真路经控制器） }
procedure TestFilePaneShowHidden;
var
  Sess: TuiSession;
  Dirs: TSessionCompleteDirArray;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    Sess.SetSnapshot(MakeSnap('hidden'));
    SetLength(Dirs, 3);
    Dirs[0].Name := 'src';
    Dirs[0].IsDir := True;
    Dirs[1].Name := '.env';
    Dirs[1].IsDir := False;
    Dirs[2].Name := 'a.pas';
    Dirs[2].IsDir := False;
    Sess.SetCompletionDirs('./', Dirs);
    CheckTrue(Sess.FilePaneEntryCount = 2, 'hidden by default');
    Sess.FilePaneSetShowHidden(True);
    CheckTrue(Sess.FilePaneEntryCount = 3, 'explicit show walks hidden');
    Sess.FilePaneSetShowHidden(False);
    CheckTrue(Sess.FilePaneEntryCount = 2, 'hide again');
  finally
    Sess.Free;
  end;
end;

{ FM-F file-pane-fingerprint-skip：同帧二次渲染零重建；
  选中/折叠/过滤/切页/滚轮/新注入逐项失效重建 }
procedure TestFilePaneFingerprintSkip;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array of TTuiEffect;
  Dirs: TSessionCompleteDirArray;
  C0: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    Sess.SetSnapshot(MakeSnap('fp'));
    SetLength(Dirs, 4);
    Dirs[0].Name := 'src';
    Dirs[0].IsDir := True;
    Dirs[1].Name := 'b.pas';
    Dirs[1].IsDir := False;
    Dirs[2].Name := 'a.pas';
    Dirs[2].IsDir := False;
    Dirs[3].Name := 'docs';
    Dirs[3].IsDir := True;
    Sess.SetCompletionDirs('./', Dirs);
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 60), TCell(CELL_EMPTY));
    Sess.Render(B);
    C0 := Sess.FilePaneStateBuildCount;
    CheckTrue(C0 = 1, 'first files render builds once');
    Sess.Render(B);
    CheckTrue(Sess.FilePaneStateBuildCount = C0, 'same frame state reuses');
    Sess.ApplyMouseEffect(mkDown, mbLeft,
      Sess.FilePaneSideRect.X + 1, Sess.FilePaneSideRect.Y + 1, 0, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
    Sess.Render(B);
    CheckTrue(Sess.FilePaneStateBuildCount = C0 + 1, 'sel move rebuilds');
    Sess.Render(B);
    CheckTrue(Sess.FilePaneStateBuildCount = C0 + 1, 'steady reuses again');
    Sess.ApplyMouseEffect(mkDown, mbLeft,
      Sess.FilePaneSideRect.X + 1, Sess.FilePaneSideRect.Y + 1, 0, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcLeft, []).Key, Fx);
    Sess.Render(B);
    CheckTrue(Sess.FilePaneStateBuildCount = C0 + 2, 'fold toggle rebuilds');
    Sess.ApplyEvent(KeyCharEvent(Ord('/'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('.'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('p'), []).Key, Fx);
    Sess.Render(B);
    CheckTrue(Sess.FilePaneStateBuildCount = C0 + 3, 'filter rebuilds');
    Sess.ApplyEvent(KeyCodeEvent(kcPageDown, [kmAlt]).Key, Fx);
    Sess.Render(B);
    CheckTrue(Sess.FilePaneStateBuildCount = C0 + 3, 'other tab no build');
    Sess.ApplyMsg(TuiMsgFilePanePrev, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    Sess.ApplyMouseEffect(mkDown, mbLeft,
      Sess.FilePaneSideRect.X + 1, Sess.FilePaneSideRect.Y + 1, 0, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
    Sess.Render(B);
    CheckTrue(Sess.FilePaneStateBuildCount = C0 + 4, 'end key rebuilds');
    Sess.SetCompletionDirs('./', Dirs);
    Sess.Render(B);
    CheckTrue(Sess.FilePaneStateBuildCount = C0 + 5, 'new injection rebuilds');
    B.Free;
  finally
    Sess.Free;
  end;
end;

{ FM-F file-pane-sort-once：过滤前目录优先排一次（渲染零复排） }
procedure TestFilePaneSortOnce;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array of TTuiEffect;
  Dirs: TSessionCompleteDirArray;
  R: string;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    Sess.SetSnapshot(MakeSnap('sort'));
    SetLength(Dirs, 4);
    Dirs[0].Name := 'z.pas';
    Dirs[0].IsDir := False;
    Dirs[1].Name := 'docs';
    Dirs[1].IsDir := True;
    Dirs[2].Name := 'a.pas';
    Dirs[2].IsDir := False;
    Dirs[3].Name := 'src';
    Dirs[3].IsDir := True;
    Sess.SetCompletionDirs('./', Dirs);
    Sess.ApplyMouseEffect(mkDown, mbLeft, 199, 59, 0, Fx);
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 60), TCell(CELL_EMPTY));
    Sess.Render(B);
    Sess.ApplyMouseEffect(mkDown, mbLeft,
      Sess.FilePaneSideRect.X + 1, Sess.FilePaneSideRect.Y + 1, 0, Fx);
    R := RowAsString(B, Sess.FilePaneSideRect.Y + 1);
    CheckTrue(Pos('docs/', R) > 0, 'dirs first after single sort');
    B.Free;
  finally
    Sess.Free;
  end;
end;

{ D2 子代理行 CJK 安全截断：ASCII 与旧字节截断逐字节一致；
  CJK 按显示列截断不断半（旧 Copy 6 字节得 '甲乙'，现 6 列得 '甲乙丙'）。 }
procedure TestD2SubagentCjk;
begin
  CheckEqual('abcdef', SessionViewSubagentRowText('abcdef', 8),
    'ascii unchanged');
  CheckEqual('甲乙丙', SessionViewSubagentRowText('甲乙丙丁戊', 8),
    'cjk clipped by display columns not bytes');
  CheckEqual('', SessionViewSubagentRowText('甲乙', 0),
    'zero width empty');
end;

{ D2 主空态占位纯函数（TC-EDGE-001 文案层）。 }
procedure TestD2EmptyMainText;
begin
  CheckEqual('', SessionViewEmptyMainText(0), 'zero width empty');
  CheckEqual('空会话 · 输入消息开始，或输入 /help 查看命令',
    SessionViewEmptyMainText(200), 'full text');
  CheckEqual('空会话', SessionViewEmptyMainText(6), 'narrow clips by columns');
end;

{ D2 主空态渲染：零消息帧主列首部见占位（非空帧零扰动由既有测试覆盖）。 }
procedure TestD2EmptyMainRender;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  SInfo: TTuiStatusInfo;
  S: TSessionSnapshot;
  RI: Integer;
  Found: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  S := Default(TSessionSnapshot);
  Sess.SetSnapshot(S);
  SInfo := Default(TTuiStatusInfo);
  Sess.UpdateStatus(SInfo);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Found := False;
  for RI := 0 to 12 do
    if Pos('空会话', RowText(B, RI)) > 0 then
    begin
      Found := True;
      Break;
    end;
  CheckTrue(Found, 'empty session shows placeholder');
  Sess.Free;
  B.Free;
end;

{ D2 双端跟随一致性纯文案面（server §9.4 呈现侧；无信号一律 '' 零扰动）。 }
procedure TestD2FollowTexts;
begin
  CheckEqual('', SessionViewFollowQueueText(0, 5000, 80),
    'no queue zero disturbance');
  CheckEqual('', SessionViewFollowQueueText(2, 5000, 0),
    'zero width empty');
  CheckTrue(Pos('排队 #2', SessionViewFollowQueueText(2, 5000, 80)) > 0,
    'queue pos');
  CheckTrue(Pos('~5s', SessionViewFollowQueueText(2, 5000, 80)) > 0,
    'queue wait');
  CheckTrue(Pos('stale', SessionViewFollowStaleText(80)) > 0, 'stale');
  CheckTrue(Pos('同意', SessionViewApprovalSupersededText(True, 80)) > 0,
    'superseded agree');
  CheckTrue(Pos('拒绝', SessionViewApprovalSupersededText(False, 80)) > 0,
    'superseded reject');
  CheckTrue(Pos('approval-superseded',
    SessionViewApprovalSupersededText(True, 80)) > 0, 'superseded code');
  CheckTrue(Pos('对端', SessionViewCancelAttributionText(True, 80)) > 0,
    'cancel peer');
  CheckTrue(Pos('本端', SessionViewCancelAttributionText(False, 80)) > 0,
    'cancel self');
  CheckTrue(Pos('local-d37', SessionViewShedRetryText(80)) > 0,
    'shed source');
  CheckTrue(Pos('旧帧', SessionViewSnapshotErrorText(80)) > 0,
    'snapshot error');
end;

{ D2 跟随接线：setters → StatusLinePreview 尾缀 → clear 归零
  （默认零扰动；daemon 事件到达后经同 setters 注入）。 }
procedure TestD2FollowSeam;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  SInfo: TTuiStatusInfo;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  SInfo := Default(TTuiStatusInfo);
  Sess.UpdateStatus(SInfo);
  CheckTrue(Pos('排队', Sess.StatusLinePreview) = 0,
    'default zero disturbance');
  Sess.SetFollowQueue(2, 5000);
  CheckTrue(Pos('排队 #2', Sess.StatusLinePreview) > 0, 'queue suffix');
  Sess.SetFollowStale(True);
  CheckTrue(Pos('stale', Sess.StatusLinePreview) > 0, 'stale suffix');
  Sess.ClearFollow;
  CheckTrue(Pos('排队', Sess.StatusLinePreview) = 0, 'clear removes queue');
  CheckTrue(Pos('stale', Sess.StatusLinePreview) = 0, 'clear removes stale');
  Sess.NoteLocalCancel;
  CheckTrue(Pos('本端', Sess.StatusLinePreview) > 0, 'cancel note');
  Sess.ClearCancelNote;
  CheckTrue(Pos('本端', Sess.StatusLinePreview) = 0, 'cancel cleared');
  Sess.Free;
end;

{ D-UDS-L1 UDS 错行映射：置错行进状态条尾缀 → 清错行归零（纯面 + 接线；
  明细 retained 在 UdsError 只读出口，状态条只渲染静态错行）。 }
procedure TestDUDSSnapshotErrorMap;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  SInfo: TTuiStatusInfo;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  SInfo := Default(TTuiStatusInfo);
  Sess.UpdateStatus(SInfo);
  CheckEqual('', Sess.UdsError, 'default no error');
  CheckTrue(Pos('旧帧', Sess.StatusLinePreview) = 0,
    'default zero disturbance');
  Sess.SetUdsError('uds: daemon: boom (code -32602)');
  CheckTrue(Pos('旧帧', Sess.StatusLinePreview) > 0, 'error line shows');
  CheckEqual('uds: daemon: boom (code -32602)', Sess.UdsError,
    'detail retained');
  Sess.ClearUdsError;
  CheckEqual('', Sess.UdsError, 'cleared empty');
  CheckTrue(Pos('旧帧', Sess.StatusLinePreview) = 0,
    'cleared zero disturbance');
  Sess.Free;
end;

{ W1 P2-165：picker 键路——↑↓/Home/End 预览、字符吞、Enter 提交、
  Esc 还原快照（effect 由 runtime 应用，会话不自行改当前主题）。 }
{ T4.5：命令面板 / 帮助 overlay 装配——键位→reducer→keyroute→渲染单源。
  覆盖 Ctrl+Shift+P 开面板/过滤/Enter 走既有 SlashPush/Esc 关/同键关、
  Ctrl+K 帮助/滚动/同键关、编辑器聚焦时 chrome 键仍可达且正文零变。 }
procedure TestCommandOverlayT45;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
  LWasPanels: Boolean;
  LText: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MkTreeSnap('s0'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 30), TCell(CELL_EMPTY));
  try
    { ① Ctrl+Shift+P 开面板：零 effect、查询/选中复位 }
    CheckFalse(Sess.State.Command.Open, 'palette starts closed');
    N := Sess.ApplyEvent(KeyCharEvent(Ord('p'), [kmCtrl, kmShift]).Key, Fx);
    CheckEqual(0, N, 'palette open is state-only');
    CheckTrue(Sess.State.Command.Open, 'ctrl+shift+p opens palette');
    CheckEqual('', Sess.State.Command.Filter, 'palette filter empty');
    CheckEqual(0, Sess.State.Command.Sel, 'palette sel first');

    { ② 查询：字符逐字入串（退格删尾），渲染行含命中命令与页脚 }
    Sess.ApplyEvent(KeyCharEvent(Ord('p'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
    CheckEqual('pa', Sess.State.Command.Filter, 'chars append to filter');
    Sess.ApplyEvent(KeyCodeEvent(kcBackspace, []).Key, Fx);
    CheckEqual('p', Sess.State.Command.Filter, 'backspace trims filter');
    Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('n'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('e'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('l'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('s'), []).Key, Fx);
    CheckEqual('panels', Sess.State.Command.Filter, 'full query typed');
    Sess.Render(B);
    LText := AllText(B);
    CheckTrue(Pos('命令', LText) > 0, 'palette box painted');
    CheckTrue(Pos('panels', LText) > 0, 'palette row shows matched command');
    CheckTrue(Pos('Esc=关闭', LText) > 0, 'palette footer hint painted');

    { ③ Enter：走既有 SlashPush（/panels 切换状态），面板关闭、零 effect }
    LWasPanels := Sess.State.PanelsVisible;
    N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckEqual(0, N, 'enter dispatches state-only command');
    CheckTrue(Sess.State.PanelsVisible <> LWasPanels,
      'enter executed /panels through existing SlashPush');
    CheckFalse(Sess.State.Command.Open, 'enter closes palette');
    CheckEqual('', Sess.State.Command.Filter, 'enter clears filter');

    { ④ 无匹配：Enter 零动作且不关面板；同键再按关闭（toggle） }
    Sess.ApplyEvent(KeyCharEvent(Ord('p'), [kmCtrl, kmShift]).Key, Fx);
    CheckTrue(Sess.State.Command.Open, 'reopen palette');
    Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
    CheckTrue(Sess.State.Command.Open, 'enter with no match keeps palette');
    N := Sess.ApplyEvent(KeyCharEvent(Ord('p'), [kmCtrl, kmShift]).Key, Fx);
    CheckEqual(0, N, 'same key toggles palette off');
    CheckFalse(Sess.State.Command.Open, 'same key closes palette');

    { ⑤ Ctrl+K 帮助：内容 = 同一命令目录 + 当前键位表 }
    N := Sess.ApplyEvent(KeyCharEvent(Ord('k'), [kmCtrl]).Key, Fx);
    CheckEqual(0, N, 'help open is state-only');
    CheckTrue(Sess.State.Command.HelpOpen, 'ctrl+k opens help');
    CheckEqual(0, Sess.State.Command.HelpTop, 'help starts at top');
    Sess.Render(B);
    LText := AllText(B);
    CheckTrue(Pos('帮助', LText) > 0, 'help box painted');
    CheckTrue(Pos('command_palette', LText) > 0, 'help lists keybind action');
    CheckTrue(Pos('ctrl+shift+p', LText) > 0, 'help derives palette key');
    CheckTrue(Pos('/resume', LText) > 0, 'help lists command catalogue');
    { 残影回归（R942 实测修复）：同一 buffer 上先画面板再画帮助，帮助盒内
      不得残留面板标题/页脚（ModalRenderBox 内容 interior 归调用方，
      view.commands 已整盒铺 Popup 底）。注意帮助内容合法含「命令·」
      （命令段行文），故只断言面板独有的 '命令·panels' 与 'Enter=执行'。 }
    CheckTrue(Pos('命令·panels', LText) = 0,
      'no palette title residue inside help overlay');
    CheckTrue(Pos('Enter=执行', LText) = 0,
      'no palette footer residue inside help overlay');

    { ⑥ 帮助滚动：Down/PageDown/Home/End 改 HelpTop；渲染不越界 }
    Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
    CheckEqual(1, Sess.State.Command.HelpTop, 'help down scrolls one');
    Sess.ApplyEvent(KeyCodeEvent(kcPageDown, []).Key, Fx);
    CheckEqual(11, Sess.State.Command.HelpTop, 'help pagedown +10');
    Sess.ApplyEvent(KeyCodeEvent(kcHome, []).Key, Fx);
    CheckEqual(0, Sess.State.Command.HelpTop, 'help home');
    Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
    CheckTrue(Sess.State.Command.HelpTop > 0, 'help end moves to last');
    Sess.Render(B);
    CheckTrue(Pos('帮助', AllText(B)) > 0, 'help still painted after scroll');
    N := Sess.ApplyEvent(KeyCharEvent(Ord('k'), [kmCtrl]).Key, Fx);
    CheckEqual(0, N, 'same key toggles help off');
    CheckFalse(Sess.State.Command.HelpOpen, 'same key closes help');
    { 关后下一帧不得残留帮助盒：视口按文本缓存跳过重画，旧盒必须由
      会话侧显式擦除（drawer 同形）。 }
    Sess.Render(B);
    CheckTrue(Pos('帮助·键位与命令', AllText(B)) = 0,
      'help chrome erased on the frame after close');

    { ⑦ 编辑器聚焦：chrome 键仍可达（先于编辑页），正文零变；关后编辑恢复 }
    CheckTrue(Sess.EditorOpen('help.txt', 'abc', tfrOk, 3, False, True, ''),
      'editor page opens for chrome precedence');
    CheckTrue(Sess.EditorActive, 'editor page active');
    Sess.ApplyEvent(KeyCharEvent(Ord('k'), [kmCtrl]).Key, Fx);
    CheckTrue(Sess.State.Command.HelpOpen,
      'ctrl+k reaches help even when editor page focused');
    CheckEqual('abc', Sess.EditorContentText, 'help key does not edit body');
    Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    CheckFalse(Sess.State.Command.HelpOpen, 'esc closes help on editor page');
    Sess.ApplyEvent(KeyCharEvent(Ord('p'), [kmCtrl, kmShift]).Key, Fx);
    CheckTrue(Sess.State.Command.Open,
      'ctrl+shift+p reaches palette even when editor page focused');
    Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
    CheckEqual('x', Sess.State.Command.Filter, 'palette owns chars while open');
    CheckEqual('abc', Sess.EditorContentText, 'palette chars do not edit body');
    Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    CheckFalse(Sess.State.Command.Open, 'esc closes palette on editor page');
    Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
    CheckEqual('xabc', Sess.EditorContentText, 'editor typing resumes after close');

    { ⑧ 面板独占方向键：空过滤下 ↓ 只移动面板选中 }
    Sess.ApplyEvent(KeyCharEvent(Ord('p'), [kmCtrl, kmShift]).Key, Fx);
    Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
    CheckEqual(1, Sess.State.Command.Sel, 'palette owns arrow keys');
    Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    CheckFalse(Sess.State.Command.Open, 'final esc closes palette');
  finally
    B.Free;
    Sess.Free;
  end;
end;

procedure TestThemePickerKeys;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MkTreeSnap('s0'));

  N := Sess.ApplyMsg(TuiMsgSlashCommand('/theme'), Fx);
  CheckEqual(0, N, 'slash opens picker with zero effect');
  CheckTrue(Sess.State.Theme.PickerOpen, 'picker open');
  CheckEqual('grok-night', Sess.State.Theme.Original, 'original snapshot');
  CheckEqual(0, Sess.State.Theme.PickerSel, 'sel starts at current');

  N := Sess.ApplyEvent(KeyCodeEvent(kcUp, []).Key, Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efThemePreview), 'up previews');
  CheckEqual('tokyo-night', Fx[0].Payload, 'up wraps to last');
  CheckEqual(4, Sess.State.Theme.PickerSel, 'up wraps sel');

  N := Sess.ApplyEvent(KeyCodeEvent(kcHome, []).Key, Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efThemePreview) and
    (Fx[0].Payload = 'grok-night'), 'home previews first');
  N := Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
  CheckTrue((N = 1) and (Fx[0].Payload = 'obsidian'), 'down previews next');
  CheckEqual(1, Sess.State.Theme.PickerSel, 'sel follows');

  N := Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
  CheckEqual(0, N, 'char swallowed while picker open');
  CheckTrue(Sess.State.Theme.PickerOpen, 'picker stays open on char');

  N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efThemePreview), 'esc previews');
  CheckEqual('grok-night', Fx[0].Payload, 'esc restores original');
  CheckFalse(Sess.State.Theme.PickerOpen, 'esc closes picker');

  N := Sess.ApplyMsg(TuiMsgSlashCommand('/theme'), Fx);
  CheckEqual(0, N, 'reopen picker');
  Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efThemeCommit), 'enter commits');
  CheckEqual('tokyo-night', Fx[0].Payload, 'enter payload last');
  CheckTrue(Sess.State.Theme.PickerOpen = False, 'enter closes picker');
  Sess.Free;
end;

{ W1 P2-165：热切换等价冷启动——同一文档/会话态下，热切后的整帧与
  直接以新主题创建的会话逐格一致（防控件残留旧主题缓存）。 }
procedure TestThemeHotSwitchMatchesColdStart;
var
  Hot, Cold: TuiSession;
  BHot, BCold: TBuffer;
  Y, X, LBad: Integer;
begin
  Hot := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Hot.SetSnapshot(MkTreeSnap('s0'));
  Hot.SetTreeSessions(MkTreeMetas(3));
  Hot.SetTheme(TuiThemeBuild(ttObsidian), 'obsidian');

  Cold := TuiSession.Create(TuiThemeBuild(ttObsidian));
  Cold.SetSnapshot(MkTreeSnap('s0'));
  Cold.SetTreeSessions(MkTreeMetas(3));

  BHot := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 40), TCell(CELL_EMPTY));
  BCold := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 40), TCell(CELL_EMPTY));
  Hot.Render(BHot);
  Cold.Render(BCold);
  LBad := 0;
  for Y := 0 to 39 do
    for X := 0 to 119 do
      if not CellEquals(BHot.CellAt(X, Y)^, BCold.CellAt(X, Y)^) then
        Inc(LBad);
  CheckEqual(0, LBad, 'hot-switched frame equals cold start');
  Hot.Free;
  Cold.Free;
  BHot.Free;
  BCold.Free;
end;

procedure TestLastAssistantTextT71;
var
  Snap: TSessionSnapshot;
  Sess: TuiSession;
begin
  { T7.1 L3：loop 补丁审阅的自动来源——倒序取最后一条含文本的
    assistant 消息（复用 MessageTextContent 单源，不造第二套拼装）。 }
  Snap := Default(TSessionSnapshot);
  System.SetLength(Snap.Messages, 3);
  Snap.Messages[0].Role := mrUser;
  System.SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkText;
  Snap.Messages[0].Parts[0].Text := 'question';
  Snap.Messages[1].Role := mrAssistant;
  System.SetLength(Snap.Messages[1].Parts, 1);
  Snap.Messages[1].Parts[0].Kind := pkText;
  Snap.Messages[1].Parts[0].Text := 'first answer';
  Snap.Messages[2].Role := mrAssistant;
  System.SetLength(Snap.Messages[2].Parts, 2);
  Snap.Messages[2].Parts[0].Kind := pkText;
  Snap.Messages[2].Parts[0].Text := '```diff';
  Snap.Messages[2].Parts[1].Kind := pkText;
  Snap.Messages[2].Parts[1].Text := '-a'#10'+b'#10'```';
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    Sess.SetSnapshot(Snap);
    CheckEqual('```diff'#10'-a'#10'+b'#10'```', Sess.LastAssistantText,
      'last assistant text joins pkText parts with LF');
  finally
    Sess.Free;
  end;

  { 无 assistant = ''（fail-soft，不把 user 消息当回复） }
  System.SetLength(Snap.Messages, 1);
  Snap.Messages[0].Role := mrUser;
  System.SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkText;
  Snap.Messages[0].Parts[0].Text := 'only user';
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    Sess.SetSnapshot(Snap);
    CheckEqual('', Sess.LastAssistantText, 'no assistant yields empty');
  finally
    Sess.Free;
  end;
end;

procedure TestEditorSelectedProblemT73;
const
  kUri = 'file:///w/a.pas';
  kPublish = '{"uri":"' + kUri + '","diagnostics":[' +
    '{"range":{"start":{"line":1,"character":2},' +
    '"end":{"line":1,"character":5}},"severity":1,' +
    '"message":"Identifier not found: foo","source":"fpc","code":"E2003"}]}';
var
  Sess: TuiSession;
  LPath, LSev, LSource, LCode, LMsg, LLineText: string;
  LLine, LChar: Integer;
  LCtx: TEditorAiDiagContext;
  LPrompt: string;
begin
  { T7.3 装配级：真问题面板 → EditorSelectedProblem → 诊断上下文 →
    agent 修复请求（含 diff 指令）。loop.EditorAiDiag 的核心链路。 }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  try
    CheckTrue(Sess.EditorOpen('a.pas', 'aaa'#10'x := foo + 1;'#10'ccc',
      tfrOk, 100, False, True, ''), 'editor opens');
    Sess.EditorSetDiagnosticUri(kUri);
    CheckTrue(Sess.EditorApplyDiagnosticPublish(kPublish), 'publish applied');
    CheckTrue(Sess.EditorSelectedProblem(LPath, LSev, LSource, LCode,
      LMsg, LLineText, LLine, LChar), 'selected problem readable');
    CheckEqual('error', LSev, 'severity name');
    CheckEqual('fpc', LSource, 'source');
    CheckEqual('E2003', LCode, 'code');
    CheckEqual('Identifier not found: foo', LMsg, 'message');
    CheckEqual(1, LLine, '0-based line');
    CheckEqual(2, LChar, '0-based character');
    CheckEqual('x := foo + 1;', LLineText, 'related source line from real buffer');
    LCtx.Path := LPath;
    LCtx.Lang := 'Pascal';
    LCtx.Line := LLine;
    LCtx.Character := LChar;
    LCtx.Severity := LSev;
    LCtx.Source := LSource;
    LCtx.Code := LCode;
    LCtx.Message := LMsg;
    LCtx.LineText := LLineText;
    LCtx.Fix := True;
    CheckTrue(EditorAiBuildDiagContext(LCtx, LPrompt), 'fix prompt built');
    CheckTrue(Pos('unified patch', LPrompt) > 0, 'fix asks for patch');
    CheckTrue(Pos('x := foo + 1;', LPrompt) > 0, 'related line in prompt');
  finally
    Sess.Free;
  end;
end;

{ R-B7 长期机制第 2 轮：失败信号状态栏常驻（无 TTL、不随视口滚走）。
  真 tmux 复现（R-B6）：后续 turn 长文本把视口占满后，旧失败组头/块内动作
  全部滚出当前屏，真人连「曾经失败过」都看不见。判据 = 状态栏 banner
  不依赖视口、不因 NowSec 长大而消失；且无失败时零扰动。
  失败优先：FailureNote 字段/前插实现前编译红 → 实现后转绿。 }
procedure TestFailureNotePersists;
var
  V: TSessionStatusPreview;
  S: string;
begin
  V := Default(TSessionStatusPreview);
  V.Status := Default(TTuiStatusInfo);
  V.Items := nil;
  V.NowSec := 100.0;
  V.FailureNote := '✖ 1 工具失败 · action: set permission.profile=full-access in config and restart TUI';
  S := SessionStatusPreviewText(slmBuiltin, V);
  CheckTrue(Pos('action:', S) > 0, 'failure note in status line: ' + S);
  CheckTrue(Pos('✖', S) > 0, 'failed glyph in status line');
  { 无 TTL：时间再大仍常驻（与 CopyHint 的 NowSec<Until 过期语义正交） }
  V.NowSec := 999999.0;
  S := SessionStatusPreviewText(slmBuiltin, V);
  CheckTrue(Pos('action:', S) > 0, 'no TTL: still present far later');
  { 负控：无失败时零扰动（不凭空出现 action） }
  V.FailureNote := '';
  S := SessionStatusPreviewText(slmBuiltin, V);
  CheckTrue(Pos('action:', S) = 0, 'no failure -> no banner');
  { slmOff 恒空 }
  V.FailureNote := 'x';
  CheckEqual('', SessionStatusPreviewText(slmOff, V), 'off mode stays empty');
end;

{ 长期机制第 5 轮：banner 的「下一步动作」必须按失败原因分类
  （复用 ToolFailureActionText 语义），不能单一硬编码 /profile。
  真 tmux 证据：step limit 失败屏上却显示「/profile 授权」= 给错动作。 }
procedure TestFailureBannerActionClassified;
var
  S: string;
begin
  { 权限拒 → 授权动作 }
  S := TuiFailureBannerText(MakeFailSnap(
    '[Authorizing] PermissionDenied tool=WriteFile class=Write: not trusted'));
  CheckTrue(Pos('permission.profile', S) > 0, 'authorizing -> profile: ' + S);
  { 轮次上限 → 通用查看动作，绝不可能是授权 }
  S := TuiFailureBannerText(MakeFailSnap(
    '[Executing] step limit reached: 10 rounds'));
  CheckTrue(Pos('inspect error', S) > 0, 'step limit -> inspect: ' + S);
  CheckTrue(Pos('permission.profile', S) = 0, 'step limit NOT profile');
  { 越根 → 路径动作 }
  S := TuiFailureBannerText(MakeFailSnap(
    '[Executing] PermissionDenied tool=WriteFile: path outside logical_root: ../o'));
  CheckTrue(Pos('inside the workspace root', S) > 0,
    'outside root -> path: ' + S);
  { 无失败 → 空 }
  CheckEqual('', TuiFailureBannerText(Default(TSessionSnapshot)),
    'no failure -> empty banner');
end;

{ 长期机制第 6 轮（R-B13）：状态行截断必须按【显示列】整字素裁剪 +
  明确省略标记，不能按字节撕 UTF-8 / 砍出半截 label。
  真 tmux 证据 realuse-r6-screen.txt：model=mock 被砍成 "mode"。 }
procedure TestStatusLineClipByDisplayColumns;
var
  S: string;
begin
  { 1) 中文窄宽：改前 Copy(1, AAvail-7) 按字节必撕开汉字 → UTF8 非法。 }
  S := SessionViewStatusTruncated('✖ 1 工具失败 · action: inspect error above', 20);
  if S <> '' then
    CheckTrue(UTF8IsValid(PByte(@S[1]), System.Length(S)),
      'CJK narrow clip stays valid UTF-8: ' + S);
  { 2) 超宽必须有明确省略标记（半截 label 治理；改前无 … ）。 }
  CheckTrue(Pos('…', S) > 0, 'CJK narrow clip marks truncation: ' + S);
  S := SessionViewStatusTruncated('0123456789abcdef', 10);
  CheckTrue(Pos('…', S) > 0, 'ASCII overlong clip marks truncation: ' + S);
  CheckTrue(Pos('012', S) = 0, 'no raw half-cut label: ' + S);
  { 3) 负控：不超宽时逐字节零扰动（ASCII 短串原样返回）。 }
  CheckEqual('hello', SessionViewStatusTruncated('hello', 40),
    'short text passes through unchanged');
  { 4) 负控：中文不超宽时同样原样（改前字节数>列预算会被过度裁）。 }
  CheckEqual('✖ 1 工具失败', SessionViewStatusTruncated('✖ 1 工具失败', 40),
    'short CJK passes through unchanged');
end;

{ R-B24：slash 菜单（/help 帮助中心）选中项必须滚动进可视区——旧实现只按
  AHintRow 截断，选中第 10+ 项时屏上看不到。 }
procedure TestSlashMenuScrollsSelection;
var
  B: TBuffer;
  Cmds: TuiCommandMetaArray;
  Groups: TuiSlashGroupArray;
  Th: TTuiTheme;
  I, K: Integer;
  S, SelName: string;
begin
  Cmds := TuiSlashCommands;
  SetLength(Groups, 0);
  for I := 0 to System.High(Cmds) do
  begin
    K := 0;
    while (K < System.Length(Groups)) and (Groups[K] <> Cmds[I].Group) do
      Inc(K);
    if K = System.Length(Groups) then
    begin
      System.SetLength(Groups, K + 1);
      Groups[K] := Cmds[I].Group;
    end;
  end;
  Th := TuiThemeBuild(ttGrokNight);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 20), TCell(CELL_EMPTY));
  SelName := Cmds[20].Name;
  SessionViewSlashGroupRows(B, Cmds, Groups, 20, '', 120, 0, 0, 12, Th);
  S := '';
  for I := 0 to 19 do
    S := S + RowAsString(B, I);
  CheckTrue(Pos(SelName, S) > 0,
    'selected slash row scrolled into view: ' + SelName);
end;

{ R-B26：/help（帮助中心）用 12 行 overlay 一次浏览更多命令；普通 `/` 输入
  仍走 S20 的 4 行 subview（既有行号契约零改）。 }
procedure TestSlashExpandedHelp;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  I: Integer;
  S: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  { 真实路径：输入 /help 并 Enter（tcHelp 打开 expanded 帮助中心）。 }
  Sess.ApplyMsg(TuiMsgTypeChar('/'), Fx);
  Sess.ApplyMsg(TuiMsgTypeChar('h'), Fx);
  Sess.ApplyMsg(TuiMsgTypeChar('e'), Fx);
  Sess.ApplyMsg(TuiMsgTypeChar('l'), Fx);
  Sess.ApplyMsg(TuiMsgTypeChar('p'), Fx);
  Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  Sess.Render(B);
  CheckTrue(Sess.State.Slash.Expanded, 'help sets expanded menu');
  S := '';
  for I := 0 to 29 do
    S := S + RowAsString(B, I);
  CheckTrue(Pos('resume', S) > 0, 'expanded keeps first command');
  CheckTrue(Pos('sessions', S) > 0, 'expanded lists more commands');
  CheckTrue(Pos('continue', S) > 0, 'expanded lists run group');
end;

{ R-B27：工作台边框必须四边闭合。旧实现三处叠加：① 顶/底边按字节补 `─`
  （120 列只画 ~52/41 列）；② TRect.Right 是不含右边界，右竖边/右上角写到
  宽度外被裁；③ 输入区/子视图从 X=0 铺满清屏，抹掉左右边框列。 }
function RB27TrimRight(const S: string): string;
var
  I: Integer;
begin
  I := System.Length(S);
  while (I > 0) and (S[I] = ' ') do
    Dec(I);
  Result := System.Copy(S, 1, I);
end;

function RB27LastGlyph(const S: string): string;
begin
  if System.Length(S) < 3 then
    Exit('');
  Result := System.Copy(S, System.Length(S) - 2, 3);
end;

procedure RB27CheckBox(B: TBuffer; ATag: string);
var
  I, LTop, LBottom: Integer;
  LLeft, LRight, LGlyph: string;
begin
  LTop := -1;
  for I := 0 to B.Height - 1 do
    if (CellGlyphAsString(B.CellAt(0, I)^) = '╭') and
       (Pos('composer', RowAsString(B, I)) > 0) then
      LTop := I;
  CheckTrue(LTop >= 0, ATag + ': workbench top found');
  if LTop < 0 then
    Exit;
  LBottom := B.Height - 1;
  { 顶边：右角在最后一列，且倒数第二列仍是横线（证明铺满而不是半截） }
  CheckEqual('╮', CellGlyphAsString(B.CellAt(B.Width - 1, LTop)^),
    ATag + ': top-right corner');
  CheckEqual('─', CellGlyphAsString(B.CellAt(B.Width - 2, LTop)^),
    ATag + ': top border reaches corner');
  { 底边：左右角 + 两段横线 }
  CheckEqual('╰', CellGlyphAsString(B.CellAt(0, LBottom)^),
    ATag + ': bottom-left corner');
  CheckEqual('╯', CellGlyphAsString(B.CellAt(B.Width - 1, LBottom)^),
    ATag + ': bottom-right corner');
  CheckEqual('─', CellGlyphAsString(B.CellAt(1, LBottom)^),
    ATag + ': bottom border starts at corner');
  CheckEqual('─', CellGlyphAsString(B.CellAt(B.Width - 2, LBottom)^),
    ATag + ': bottom border reaches corner');
  { 中间每一行（输入/状态/切换条/子视图）左右 chrome 列必须非空 }
  for I := LTop + 1 to LBottom - 1 do
  begin
    LLeft := CellGlyphAsString(B.CellAt(0, I)^);
    CheckTrue((LLeft = '│') or (LLeft = '├'),
      ATag + ': left rail row ' + IntToStr(I) + ' got ' + LLeft);
    LRight := CellGlyphAsString(B.CellAt(B.Width - 1, I)^);
    CheckTrue((LRight = '│') or (LRight = '┤'),
      ATag + ': right rail row ' + IntToStr(I) + ' got ' + LRight);
    { 右侧内一列不能是内容溢出（应为空格或内容，但 chrome 已独立校验） }
    LGlyph := CellGlyphAsString(B.CellAt(B.Width - 2, I)^);
    CheckTrue(LGlyph <> '', ATag + ': inner right row ' + IntToStr(I));
  end;
end;

procedure TestWorkbenchBordersContinuous;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  { BOOT：composer subview 空区、状态行、切换条全部有左右边框 }
  Sess.Render(B);
  RB27CheckBox(B, 'boot');
  { 普通 `/`：slash 子视图内嵌菜单也必须留出左右边框列 }
  Sess.ApplyMsg(TuiMsgTypeChar('/'), Fx);
  Sess.Render(B);
  RB27CheckBox(B, 'slash');
  { 宽屏再验一次：顶/底边按显示列铺满（字节口径会短 60+ 列） }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 40), TCell(CELL_EMPTY));
  Sess.Render(B);
  RB27CheckBox(B, 'wide');
end;

{ R-B28：工作台子视图区 0..M 行。composer 态 5 行、slash 态 9 行；
  Esc 关闭后回到 5 行，旧子视图 4 行变回 scrollback 且无菜单残影。 }
procedure TestWorkbenchCompactHeight;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  Lay: TTuiLayout;
  I: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Lay := TuiLayout(100, 30, False, 1, False);
  CheckEqual(5, Lay.Workbench.Height, 'composer workbench 5 rows');
  CheckEqual(0, Lay.Subview.Height, 'composer subview 0 rows');
  CheckEqual(24, Lay.Scrollback.Height, 'composer scrollback 24 rows');
  CheckEqual('╭', CellGlyphAsString(B.CellAt(0, Lay.Workbench.Y)^),
    'composer top border row');
  CheckEqual('╰', CellGlyphAsString(B.CellAt(0, Lay.Workbench.Bottom - 1)^),
    'composer bottom border row');
  { 打开 slash：子视图 4 行回归，菜单仍可浏览 }
  Sess.ApplyMsg(TuiMsgTypeChar('/'), Fx);
  Sess.Render(B);
  Lay := TuiLayout(100, 30, False, 1, True);
  CheckEqual(9, Lay.Workbench.Height, 'slash workbench 9 rows');
  CheckEqual(4, Lay.Subview.Height, 'slash subview 4 rows');
  CheckTrue(Pos('resume', RowAsString(B, Lay.Subview.Top + 2)) > 0,
    'slash menu visible in subview');
  { Esc 关闭 → 5 行；旧子视图区回到 scrollback，不残留菜单文字 }
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  Sess.Render(B);
  Lay := TuiLayout(100, 30, False, 1, False);
  CheckEqual(5, Lay.Workbench.Height, 'esc back to 5 rows');
  CheckEqual(24, Lay.Scrollback.Height, 'esc restores scrollback height');
  for I := Lay.Scrollback.Bottom - 4 to Lay.Scrollback.Bottom - 1 do
    CheckTrue(Pos('resume', RowAsString(B, I)) = 0,
      'no slash leftover row ' + IntToStr(I));
  CheckEqual('╰', CellGlyphAsString(B.CellAt(0, 29)^),
    'bottom border still closed');
end;

{ R-B29：真 LLM 会话里 thinking 首行带 '··· ' 前缀，换行时首段末尾
  4 字符会被前缀挤出可见区（实测 'Do only' → 续行 'ly'）。96+XYZ 构造：
  宽度 100 的首段只能放 96 个字符，XYZ 必须出现在续行。 }
procedure TestThinkWrapKeepsChars;
var
  Sess: TuiSession;
  B: TBuffer;
  S: TSessionSnapshot;
  Line: string;
begin
  Line := StringOfChar('a', 96) + 'XYZ' + StringOfChar('b', 40);
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 1);
  S.Messages[0].Id := 'th1';
  S.Messages[0].Role := mrAssistant;
  SetLength(S.Messages[0].Parts, 1);
  S.Messages[0].Parts[0].Kind := pkThinking;
  S.Messages[0].Parts[0].Text := Line;
  S.Messages[0].Parts[0].DurationMs := 500;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(S);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('XYZ', AllAsString(B)) > 0,
    'thinking first-line wrap keeps the 4 boundary chars');
  Sess.Free;
  B.Free;
end;

{ R-B30：确认盒快捷键提示只由 footer 画一次。旧实现内容区又画
  'Enter=批准 Esc=拒绝'，真 tmux 里同一提示出现两遍；断点场景内容区
  还会显示错误的批准/拒绝词义。 }
procedure TestConfirmBoxSingleFooter;
var
  Sess: TuiSession;
  B: TBuffer;
  L: string;
  I: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap('hello'));
  Sess.SetConfirmPending('bash', 'permission policy requires confirmation');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { CJK 宽字在 RowAsString 中带 Skip 空格；用去空格 RowText 拼屏。 }
  L := '';
  for I := 0 to B.Height - 1 do
    L := L + RowText(B, I) + #10;
  CheckTrue(Pos('确认·bash', L) > 0, 'confirm title');
  CheckTrue(Pos('允许一次', L) > 0, 'action row');
  CheckEqual(1, RB30Count(L, '允许一次'), 'one allow-once button');
  CheckEqual(0, RB30Count(L, 'Enter=批准'), 'no old key footer');
  CheckEqual(0, RB30Count(L, 'Esc=拒绝'), 'no old esc footer');
  Sess.Free;
  B.Free;
end;

{ R-B33：权限操作台——docked 在 workbench 上方、三按钮、风险 chip、
  always 二次确认、拒绝输入、正文滚动。 }
procedure TestConfirmConsole;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  L: string;
  I, LTitleRow, LWorkbenchRow, N: Integer;
  LBody: string;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeToolSnap('Exec',
    '{"command":"git config user.name tester"}'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.SetConfirmPending('Exec',
    'git command requires confirmation (D-Deep8): git config user.name tester');
  Sess.Render(B);
  L := AllText(B);
  CheckTrue(Pos('确认·Exec', L) > 0, 'confirm title');
  CheckTrue(Pos('$gitconfiguser.nametester', L) > 0, 'command detail');
  CheckTrue(Pos('拒绝', L) > 0, 'reject button');
  CheckTrue(Pos('允许一次', L) > 0, 'once button');
  CheckTrue(Pos('始终允许', L) > 0, 'always button');
  CheckTrue(Pos('敏感', L) > 0, 'sensitive chip');
  LTitleRow := FindRow(B, '确认·Exec');
  LWorkbenchRow := FindRow(B, '工作台·composer');
  CheckTrue((LTitleRow >= 0) and (LWorkbenchRow > LTitleRow),
    'console docked above workbench');

  { always 二次确认：a → 始终允许 · 本会话 + 保存；Enter → approve-always }
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.Render(B);
  L := AllText(B);
  CheckTrue(Pos('始终允许·本会话', L) > 0, 'always stage title');
  CheckTrue(Pos('本会话·git', L) > 0, 'scope preview: ' + L);
  CheckTrue(Pos('保存', L) > 0, 'save button');
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(1, N, 'always save answers');
  CheckEqual('approve-always', Fx[0].Payload, 'always payload');

  { R-B36：无 input 时没有稳定 scope，不提供 always；a 不进入 always 阶段。 }
  Sess.SetSnapshot(MakeSnap('empty'));
  Sess.SetConfirmPending('Exec', 'permission policy requires confirmation');
  Sess.Render(B);
  CheckTrue(Pos('始终允许', AllText(B)) = 0, 'no input hides always');
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.Render(B);
  CheckTrue(Pos('始终允许·本会话', AllText(B)) = 0,
    'a is inert without always scope');

  { R-B36：WriteFile 的 always 用路径 scope，并进入二次确认。 }
  Sess.SetSnapshot(MakeToolSnap('WriteFile',
    '{"path":"notes.txt","content":"x"}'));
  Sess.SetConfirmPending('WriteFile',
    'permission policy requires confirmation');
  Sess.Render(B);
  CheckTrue(Pos('始终允许', AllText(B)) > 0, 'write always button');
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.Render(B);
  CheckTrue(Pos('始终允许·本会话', AllText(B)) > 0,
    'write always stage');
  CheckTrue(Pos('本会话·notes.txt', AllText(B)) > 0, 'write scope path');

  { R-B36：plan 没有可沉淀 scope，不提供 always。 }
  Sess.SetSnapshot(MakeToolSnap('plan', '{}'));
  Sess.SetConfirmPending('plan', 'plan approval');
  Sess.Render(B);
  CheckTrue(Pos('始终允许', AllText(B)) = 0, 'plan hides always');

  { 危险级：默认拒绝、隐藏 always }
  Sess.SetSnapshot(MakeToolSnap('Exec', '{"command":"rm -rf build"}'));
  Sess.SetConfirmPending('Exec',
    'git command requires confirmation (D-Deep8): rm -rf build');
  Sess.Render(B);
  L := AllText(B);
  CheckTrue(Pos('危险', L) > 0, 'danger chip');
  CheckTrue(Pos('始终允许', L) = 0, 'danger hides always');

  { 拒绝输入：n → 拒绝 · Exec + 输入行；输入后 Enter 发送 deny 理由 }
  Sess.SetSnapshot(MakeToolSnap('Exec',
    '{"command":"git config user.name tester"}'));
  Sess.SetConfirmPending('Exec', 'git command requires confirmation');
  Sess.ApplyEvent(KeyCharEvent(Ord('n'), []).Key, Fx);
  Sess.Render(B);
  L := AllText(B);
  CheckTrue(Pos('拒绝·Exec', L) > 0, 'reject stage title');
  CheckTrue(Pos('拒绝并发送', L) > 0, 'send deny button');
  Sess.ApplyEvent(KeyCharEvent(Ord('n'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('o'), []).Key, Fx);
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(1, N, 'reject sends');
  CheckEqual('deny' + #10 + 'no', Fx[0].Payload, 'reject feedback payload');

  { 正文滚动：20 行 WriteFile，正文 8 行 + 滚动条；PgDn 后看到尾部 }
  LBody := '';
  for I := 1 to 20 do
    LBody := LBody + 'L' + IntToStr(I) + '\n';
  Sess.SetSnapshot(MakeToolSnap('WriteFile',
    '{"path":"big.txt","content":"' + LBody + '"}'));
  Sess.SetConfirmPending('WriteFile', 'permission policy requires confirmation');
  Sess.Render(B);
  L := AllText(B);
  CheckTrue(Pos('L1', L) > 0, 'first body line');
  CheckTrue(Pos('█', L) > 0, 'scrollbar thumb');
  for I := 1 to 10 do
    Sess.ApplyEvent(KeyCodeEvent(kcPageDown, []).Key, Fx);
  Sess.Render(B);
  L := AllText(B);
  CheckTrue(Pos('L20', L) > 0, 'scrolled to tail');
  Sess.Free;
  B.Free;
end;

{ R-B37：/permissions 行文与参数解析（纯面；序号 1 起，clear all/n）。 }
procedure TestPermissionsNoteAndArgs;
var
  Op: code888.tui.port.TTuiPermissionsOp;
  Idx: Integer;
  Keys: array[0..1] of string;
  LK: TStringArray;
  LN: Integer;
begin
  CheckEqual('no session always grants',
    code888.tui.port.TuiPermissionsNote([]), 'empty note');
  Keys[0] := 'exec:git';
  Keys[1] := 'always:writefile:a.txt';
  { R-B40：列表用人类可读条目，不吐原始键。 }
  CheckEqual('Exec · git', code888.tui.port.TuiPermissionEntryText('exec:git'),
    'exec entry');
  CheckEqual('WriteFile · a.txt',
    code888.tui.port.TuiPermissionEntryText('always:writefile:a.txt'),
    'always entry');
  CheckEqual('FetchUrl · example.com',
    code888.tui.port.TuiPermissionEntryText('always:fetchurl:example.com'),
    'net entry');
  CheckEqual('mcp__demo · mcp__demo',
    code888.tui.port.TuiPermissionEntryText('always:mcp__demo:mcp__demo'),
    'unknown tool kept');
  CheckEqual('', code888.tui.port.TuiPermissionEntryText(''), 'empty key');
  CheckEqual('weird', code888.tui.port.TuiPermissionEntryText('weird'),
    'unknown shape kept');
  CheckTrue(Pos('[1] Exec · git',
    code888.tui.port.TuiPermissionsNote(Keys)) > 0, 'numbered row 1');
  CheckTrue(Pos('[2] WriteFile · a.txt',
    code888.tui.port.TuiPermissionsNote(Keys)) > 0, 'numbered row 2');
  CheckTrue(Pos('exec:git', code888.tui.port.TuiPermissionsNote(Keys)) = 0,
    'raw key not leaked');
  { R-B41：来源前缀——远端腿必须可判别，否则“走了远端”不可证伪。 }
  CheckEqual('no session always grants',
    code888.tui.port.TuiPermissionsNoteFrom([], ''), 'local empty no prefix');
  CheckEqual('daemon · no session always grants',
    code888.tui.port.TuiPermissionsNoteFrom([], 'daemon ·'),
    'remote empty carries prefix');
  CheckTrue(Pos('daemon · [1] Exec · git',
    code888.tui.port.TuiPermissionsNoteFrom(Keys, 'daemon ·')) > 0,
    'remote rows carry prefix');
  CheckTrue(Pos('/permissions clear', code888.tui.port.TuiPermissionsNote(Keys)) > 0,
    'note advertises clear');

  CheckTrue(code888.tui.port.TuiPermissionsArgsParse('', Op, Idx), 'bare list');
  CheckTrue(Op = code888.tui.port.plList, 'bare is list');
  CheckTrue(code888.tui.port.TuiPermissionsArgsParse('list', Op, Idx),
    'explicit list');
  CheckTrue(code888.tui.port.TuiPermissionsArgsParse('clear 3', Op, Idx),
    'clear n');
  CheckTrue(Op = code888.tui.port.plClear, 'clear op');
  CheckEqual(3, Idx, 'clear index');
  CheckTrue(code888.tui.port.TuiPermissionsArgsParse('clear all', Op, Idx),
    'clear all');
  CheckEqual(0, Idx, 'clear all index 0');
  CheckFalse(code888.tui.port.TuiPermissionsArgsParse('clear', Op, Idx),
    'clear without target rejected');
  CheckFalse(code888.tui.port.TuiPermissionsArgsParse('clear 0', Op, Idx),
    'zero index rejected');
  CheckFalse(code888.tui.port.TuiPermissionsArgsParse('clear -1', Op, Idx),
    'negative rejected');
  CheckFalse(code888.tui.port.TuiPermissionsArgsParse('clear 1 2', Op, Idx),
    'extra token rejected');
  CheckFalse(code888.tui.port.TuiPermissionsArgsParse('bogus', Op, Idx),
    'unknown sub rejected');

  { R-B51/R-B52：accept 与 revoke 子式（列出 / all / n；越界与多余段拒）。 }
  CheckTrue(code888.tui.port.TuiPermissionsArgsParse('accept', Op, Idx),
    'bare accept ok');
  CheckTrue(Op = code888.tui.port.plAccept, 'accept op');
  CheckTrue(code888.tui.port.TuiPermissionsArgsParse('accept 2', Op, Idx),
    'accept n');
  CheckTrue(Op = code888.tui.port.plAccept, 'accept n op');
  CheckEqual(2, Idx, 'accept n index');
  CheckTrue(code888.tui.port.TuiPermissionsArgsParse('accept all', Op, Idx),
    'accept all');
  CheckFalse(code888.tui.port.TuiPermissionsArgsParse('accept 0', Op, Idx),
    'accept zero rejected');
  CheckFalse(code888.tui.port.TuiPermissionsArgsParse('accept 1 2', Op, Idx),
    'accept extra token rejected');
  CheckTrue(code888.tui.port.TuiPermissionsArgsParse('revoke', Op, Idx),
    'bare revoke ok');
  CheckTrue(Op = code888.tui.port.plRevoke, 'revoke op');
  CheckTrue(code888.tui.port.TuiPermissionsArgsParse('revoke 1', Op, Idx),
    'revoke n');
  CheckTrue(Op = code888.tui.port.plRevoke, 'revoke n op');
  CheckEqual(1, Idx, 'revoke n index');
  CheckTrue(code888.tui.port.TuiPermissionsArgsParse('revoke all', Op, Idx),
    'revoke all');
  CheckFalse(code888.tui.port.TuiPermissionsArgsParse('revoke 0', Op, Idx),
    'revoke zero rejected');
  CheckFalse(code888.tui.port.TuiPermissionsArgsParse('revoke -1', Op, Idx),
    'revoke negative rejected');

  { R-B52：启动提示文案（0 = 不打扰；>0 带条数与入口）。 }
  CheckEqual('', code888.tui.port.TuiProjectRulesPendingText(0),
    'zero pending stays silent');
  CheckEqual('', code888.tui.port.TuiProjectRulesPendingText(-3),
    'negative pending stays silent');
  CheckTrue(Pos('2', code888.tui.port.TuiProjectRulesPendingText(2)) > 0,
    'pending text carries count');
  CheckTrue(Pos('/permissions accept',
    code888.tui.port.TuiProjectRulesPendingText(2)) > 0,
    'pending text names the command');

  { R-B41：daemon 载荷解析（list grants / clear removed）。 }
  begin
    CheckTrue(code888.tui.port.TuiPermissionsGrantsOf(
      '{"grants":["exec:git","always:writefile:a.txt"]}', LK),
      'grants parsed');
    CheckEqual(2, Length(LK), 'two grants');
    CheckEqual('exec:git', LK[0], 'grant order kept');
    CheckTrue(code888.tui.port.TuiPermissionsGrantsOf('{"grants":[]}', LK),
      'empty grants ok');
    CheckEqual(0, Length(LK), 'empty grants');
    CheckFalse(code888.tui.port.TuiPermissionsGrantsOf('{"grants":[1]}', LK),
      'non-string grant rejected');
    CheckFalse(code888.tui.port.TuiPermissionsGrantsOf('{"nope":[]}', LK),
      'missing grants rejected');
    CheckFalse(code888.tui.port.TuiPermissionsGrantsOf('not json', LK),
      'bad json rejected');

    CheckTrue(code888.tui.port.TuiPermissionsRemovedOf('{"removed":2}', LN),
      'removed parsed');
    CheckEqual(2, LN, 'removed count');
    CheckFalse(code888.tui.port.TuiPermissionsRemovedOf('{"removed":"2"}', LN),
      'non-int removed rejected');
    CheckFalse(code888.tui.port.TuiPermissionsRemovedOf('{}', LN),
      'missing removed rejected');
  end;
end;

begin
  T := TTestSuite.Create('code888 tui session (M13 S10)');
  T.Test('editor msg dispatch (S45n)', @TestEditorMsgDispatch);
  T.Test('tree fold render (S22)', @TestTreeFoldRender);
  T.Test('tree modal open (S22)', @TestTreeModalOpen);
  T.Test('R-B64 failed root modal shows full reason',
    @TestFailedRootModalShowsFullReason);
  T.Test('R-B64b reason lines lossless', @TestReasonLinesLossless);
  T.Test('R-B65 keyboard opens root modal', @TestKeyboardOpensRootModal);
  T.Test('R-B66 long subtree modal scrolls', @TestModalScrollLongSubtree);
  T.Test('R-B67 modal wheel scrolls modal', @TestModalWheelScrollsModal);
  T.Test('R-B68 modal swallows inside clicks', @TestModalSwallowsAndRoutesClicks);
  T.Test('R-B69 sub-modal swallows inside clicks', @TestSubModalSwallowsClicks);
  T.Test('R-B71 sub-modal footer buttons', @TestSubModalFooterButtons);
  T.Test('R-B72 modal action visibility mask', @TestModalActionMask);
  T.Test('R-B73 sub-modal jump paths', @TestSubModalJumpPaths);
  T.Test('R-B74 diff sub-modal buttons', @TestDiffSubModalButtons);
  T.Test('R-B75 palette slash entry', @TestPaletteSlashEntry);
  T.Test('R-B80 resize leaves no stale frame', @TestResizeLeavesNoStaleFrame);
  T.Test('R-B81 cancelled turn leaves trace', @TestCancelledTurnLeavesTrace);
  T.Test('R-B82 cancelled marker from message',
    @TestCancelledMarkerFromMessage);
  T.Test('modal click second root (S45f)', @TestModalClickSecondRoot);
  T.Test('tree modal keys (S22)', @TestTreeModalKeys);
  T.Test('tree modal fold action (S22)', @TestTreeModalFold);
  T.Test('tree modal payload (S22)', @TestTreeModalPayload);
  T.Test('modal export fence language (B6)', @TestModalExportFenceLanguage);
  T.Test('alt root nav (S39)', @TestAltRootNav);
  T.Test('modal jump fail (S39)', @TestModalJumpFail);
  T.Test('session render three band', @TestSessionRender);
  T.Test('side panels (M13 S11)', @TestSidePanels);
  T.Test('fold render (M13 S12)', @TestFoldRender);
  T.Test('slash overlay (M13 S10)', @TestSlashOverlay);
  T.Test('narrow+short bands (M13 S10)', @TestNarrowShort);
  T.Test('follow tail', @TestFollowTail);
  T.Test('follow tall converge (S46 P0-1)', @TestFollowTallConverge);
  T.Test('follow invalidate keeps chrome+gen (L5)', @TestFollowInvalidateKeepsChromeAndGen);
  T.Test('follow two roots (S46 P0-1)', @TestFollowTwoRoots);
  T.Test('chrome bottom click (S46)', @TestChromeBottomClick);
  T.Test('fold stale falls back (S46 P1-1)', @TestFoldStaleFallsBack);
  T.Test('nav ring visible (D3)', @TestNavRingVisible);
  T.Test('R-B70 nav ring geometry convention', @TestNavRingGeometryConvention);
  T.Test('nav jump click (D3)', @TestNavJumpClick);
  T.Test('nav alt home end (D3)', @TestNavAltHomeEnd);
  T.Test('nav hidden single root (D3)', @TestNavHiddenSingleRoot);
  T.Test('nav hover (D3)', @TestNavHover);
  T.Test('chrome dim session (D2)', @TestChromeDimSession);
  T.Test('workbench multiline (S19)', @TestWorkbenchMultiline);
  T.Test('workbench undo/select (S19)', @TestWorkbenchUndoSelect);
  T.Test('workbench dynamic height (S19)', @TestWorkbenchDynamicHeight);
  T.Test('apply event enter', @TestApplyEventEnter);
  T.Test('apply event pageup', @TestApplyEventPageUp);
  T.Test('apply event end', @TestApplyEventEnd);
  T.Test('apply event esc slash', @TestApplyEventEscSlash);
  T.Test('apply event arrow scroll (S38)', @TestApplyEventArrowScroll);
  T.Test('multiline composer up/down (S40)', @TestMultilineComposerUpDown);
  T.Test('fold ids copy (S41)', @TestFoldTreeIdsCopy);
  T.Test('restore fold ids (S41)', @TestRestoreFoldIds);
  T.Test('toggle fold at row0 hits row0 block (S45h)', @TestToggleFoldRow0Block);
  T.Test('slash menu arrow/enter (S38)', @TestSlashMenuArrowEnter);
  T.Test('RB24 slash menu scrolls selection', @TestSlashMenuScrollsSelection);
  T.Test('RB26 help expanded menu', @TestSlashExpandedHelp);
  T.Test('RB27 workbench borders continuous', @TestWorkbenchBordersContinuous);
  T.Test('RB28 compact workbench height', @TestWorkbenchCompactHeight);
  T.Test('RB29 think wrap keeps chars', @TestThinkWrapKeepsChars);
  T.Test('RB30 confirm box single footer', @TestConfirmBoxSingleFooter);
  T.Test('RB33 confirm console', @TestConfirmConsole);
  T.Test('RB37 permissions console', @TestPermissionsNoteAndArgs);
  T.Test('narrow wrap', @TestNarrowWrap);
  T.Test('subagents panel (M13 S15)', @TestSubagentsPanel);
  T.Test('session tree frame (SESSION-TREE)', @TestSessionTreeFrame);
  T.Test('session tree narrow (SESSION-TREE)', @TestSessionTreeNarrow);
  T.Test('session tree mouse (SESSION-TREE)', @TestSessionTreeMouse);
  T.Test('session tree search (SESSION-TREE)', @TestSessionTreeSearch);
  T.Test('session tree main column (SESSION-TREE)', @TestSessionTreeMainColumn);
  T.Test('drawer open narrow (L4)', @TestDrawerOpenNarrow);
  T.Test('drawer esc close (L4)', @TestDrawerEscClose);
  T.Test('drawer tab swallowed (L4)', @TestDrawerTabSwallowed);
  T.Test('drawer never squeeze (L4)', @TestDrawerNeverSqueeze);
  T.Test('drawer wide inline unchanged (L4)', @TestDrawerWideInlineUnchanged);
  T.Test('session tree fold persist (SESSION-TREE)', @TestSessionTreeFoldPersist);
  T.Test('status animation (M13 S16b)', @TestStatusAnimation);
  T.Test('subview tab cycle (S20)', @TestSubviewTab);
  T.Test('subview todo empty state (S20)', @TestSubviewTodo);
  T.Test('subview subagents empty state (S20)', @TestSubviewSubagents);
  T.Test('subview plan (k22)', @TestSubviewPlan);
  T.Test('slash embedded not covering (S20)', @TestSlashEmbedded);
  T.Test('d2 subagent cjk truncation', @TestD2SubagentCjk);
  T.Test('d2 empty main text', @TestD2EmptyMainText);
  T.Test('d2 empty main render', @TestD2EmptyMainRender);
  T.Test('d2 follow texts', @TestD2FollowTexts);
  T.Test('d2 follow seam', @TestD2FollowSeam);
  T.Test('uds snapshot error map', @TestDUDSSnapshotErrorMap);
  T.Test('scroll wheel (S21)', @TestScrollWheel);
  T.Test('scroll track click/drag (S21)', @TestScrollTrack);
  T.Test('scrollbar auto hide (S21)', @TestScrollbarAutoHide);
  T.Test('scroll stream basic (k20)', @TestScrollStreamBasic);
  T.Test('scroll stream merge (k20)', @TestScrollStreamMerge);
  T.Test('scroll stream reverse (k20)', @TestScrollStreamReverse);
  T.Test('scroll stream gap (k20)', @TestScrollStreamGap);
  T.Test('scroll stream cap (k20)', @TestScrollStreamCap);
  T.Test('scroll stream disabled (k20)', @TestScrollStreamDisabled);
  T.Test('scroll stream to row (k20)', @TestScrollStreamToRow);
  T.Test('scroll stream to-row burst replaces target (B2)', @TestScrollStreamToRowBurst);
  T.Test('scroll stream instant break (k20)', @TestScrollStreamInstantBreak);
  T.Test('recent picker (S24)', @TestRecentPicker);
  T.Test('roster picker (W2)', @TestRosterPicker);
  T.Test('completion path (S33)', @TestCompletionPath);
  T.Test('esc clears composer editor (t13o, t13w double-press)', @TestEscClearsComposerEditor);
  T.Test('esc arm+fire (t13w)', @TestEscArmFire);
  T.Test('esc arm expiry (t13w)', @TestEscArmExpiry);
  T.Test('esc arm disarmed by other key (t13w)', @TestEscArmDisarmedByOtherKey);
  T.Test('stash toggle ctrl+s (t13w)', @TestStashToggle);
  T.Test('esc arm merged row narrow (t13x)', @TestEscArmMergedRowNarrow);
  T.Test('esc arm merged row short (t13x)', @TestEscArmMergedRowShort);
  T.Test('esc arm predicate (t13w)', @TestEscArmPredicate);
  T.Test('sel esc op predicate (t13v)', @TestSelEscOpPredicate);
  T.Test('esc clears selection first (t13v)', @TestEscClearsComposerSelection);
  T.Test('esc composer wins over scrollback (t13v)', @TestEscComposerWinsOverScrollback);
  T.Test('ctrl+c scrollback selection grabs (R882 T0.1)', @TestCtrlCQuitScrollbackSelection);
  T.Test('set image protocol (K23)', @TestSetImageProtocol);
  T.Test('completion command/session (S33)', @TestCompletionCommandSession);
  T.Test('optimize backfill (S33b)', @TestOptimizeBackfill);
  T.Test('paste to terminal: composer route (S38+)', @TestPasteTerminalText);
  T.Test('paste to terminal: editor page route (R27)', @TestPasteEditorPageRouting);
  T.Test('editor overlay priority (R882 T0.2)', @TestEditorOverlayPriority);
  T.Test('paste image path placeholder (k57)', @TestPasteImagePath);
  T.Test('clipboard image paste (k58)', @TestClipboardImagePaste);
  T.Test('composer clipboard both ways (t13q)', @TestComposerClipboard);
  T.Test('streaming tail (K66)', @TestStreamingTail);
  T.Test('tick incremental (t16)', @TestTickIncremental);
  T.Test('editor home/end word-move (S38+3)', @TestEditorHomeEndWordMove);
  T.Test('editor word delete keys', @TestEditorWordDeleteKeys);
  T.Test('side from snapshot (S26)', @TestSideFromSnapshot);
  T.Test('side cap keeps subagents (b1)', @TestSideRecentToolsCapKeepsSubagents);
  T.Test('review session-accept ordering (b4)', @TestReviewSessionAcceptOrderingInvariant);
  T.Test('session medium batch A (m)', @TestSessionMediumBatchA);
  T.Test('tree and prompt invariants (m)', @TestTreeAndPromptInvariants);
  T.Test('session medium batch D invariants (m)', @TestSessionMediumBatchDInvariants);
  T.Test('session medium batch E invariants (m)', @TestSessionMediumBatchEInvariants);
  T.Test('session medium batch F invariants (m)', @TestSessionMediumBatchFInvariants);
  T.Test('slash filter row clipped (m)', @TestSlashFilterRowClipped);
  T.Test('confirm wrap body count stable (b1)', @TestConfirmWrapBodyCountStable);
  T.Test('pointer drag hit reset invariant (b2)', @TestPointerDragHitResetInvariant);
  T.Test('overlay aggregates all panels (b2)', @TestOverlayActiveAggregatesAllExclusivePanels);
  T.Test('todo from snapshot (S27)', @TestTodoFromSnapshot);
  T.Test('todo explicit snapshot (k22)', @TestTodoExplicitSnapshot);
  T.Test('todo priority snapshot (b2)', @TestTodoPrioritySnapshot);
  T.Test('plan from snapshot (k22)', @TestPlanFromSnapshot);
  T.Test('plan denied fallback (B3b)', @TestPlanFromSnapshotDenied);
  T.Test('subagents from snapshot (S32)', @TestSubagentsFromSnapshot);
  T.Test('subagents merge jobs (P2-7)', @TestSubagentsMergeJobs);
  T.Test('key stream matrix bytes->keys', @TestKeyStreamMatrix);
  T.Test('mermaid affordance copy (K37)', @TestMermaidAffordanceCopy);
  T.Test('mermaid setting slash (K38)', @TestMermaidSettingSlash);
  T.Test('mermaid node click (K47)', @TestMermaidNodeClick);
  T.Test('clipboard emission (K48)', @TestClipboardEmission);
  T.Test('modal enter defaults to copy (B6)', @TestModalEnterDefaultsToCopy);
  T.Test('clipboard eligible (K48)', @TestClipboardEligible);
  T.Test('copy decide branches (T4补刀)', @TestCopyDecideBranches);
  T.Test('clipboard dcs passthrough (K53)', @TestClipboardDcsPassthrough);
  T.Test('mermaid adjacent selection copy (K49)', @TestMermaidAdjacentSelectionCopy);
  T.Test('unmapped rows no ghost selection (K49)', @TestUnmappedRowsNoGhostSelection);
  T.Test('copy hint selection emit (K50)', @TestCopyHintSelectionEmit);
  T.Test('Project pending note render (R-B52)', @TestProjectPendingNoteRender);
  T.Test('retry note status line (K83)', @TestK83RetryNoteStatusLine);
  T.Test('preview countdown (K88)', @TestK88PreviewCountdown);
  T.Test('decay delegates single source (K2.4b)', @TestK24bDecayDelegatesSingleSource);
  T.Test('turn progress text (G23)', @TestG23TurnProgress);
  T.Test('picker rename modal (K84)', @TestK84PickerRename);
  T.Test('picker move modal (K93)', @TestK93PickerMoveModal);
  T.Test('copy hint cap exceeded (K50)', @TestCopyHintCapExceeded);
  T.Test('copy hint silent cases (K50)', @TestCopyHintSilentCases);
  T.Test('mermaid fold toggle (K47)', @TestMermaidFoldToggle);
  T.Test('status slash toggle (K102)', @TestStatusSlashToggle);
  T.Test('status command slash+render+off gate (K103)', @TestStatusCommand);
  T.Test('viewport passthrough (K104-3)', @TestUpdateViewportPassthrough);
  T.Test('status padding clamp+render (K108)', @TestStatusPaddingRender);
  T.Test('status line apply (K40)', @TestStatusLineApply);
  T.Test('key stream session end-to-end', @TestKeyStreamSession);
  T.Test('prompt completion flow (S34)', @TestPromptCompletionFlow);
  T.Test('modal stats footer (S42)', @TestModalStatsFooter);
  T.Test('tree fold summary budget (S42)', @TestTreeFoldSummaryBudget);
  T.Test('modal search jump (S43)', @TestModalSearchJump);
  T.Test('modal search boundary (S43)', @TestModalSearchBoundary);
  T.Test('modal search box height (S43)', @TestModalSearchBoxHeight);
  T.Test('modal act count domain (S44)', @TestModalActCountDomain);
  T.Test('modal diff flow (S44)', @TestModalDiffFlow);
  T.Test('modal diff render (S44)', @TestModalDiffRender);
  T.Test('modal diff boundary (S44)', @TestModalDiffBoundary);
  T.Test('picker time groups (K62)', @TestPickerGroups);
  T.Test('picker row title+meta (K62)', @TestPickerRowMeta);
  T.Test('picker scroll home/end (K62)', @TestPickerScrollJump);
  T.Test('picker delete two-stage (K62)', @TestPickerDeleteTwoStage);
  T.Test('picker empty state (K62)', @TestPickerEmptyState);
  T.Test('confirm modal keys (B3a)', @TestConfirmModalKeys);
  T.Test('confirm modal render (B3a)', @TestConfirmModalRender);
  T.Test('confirm feedback render (B69)', @TestConfirmFeedbackRender);
  T.Test('confirm feedback parse contract (B78)', @TestConfirmFeedbackParse);
  T.Test('confirm deny submit normalize (B82)', @TestConfirmDenySubmitNormalize);
  T.Test('breakpoint confirm render (P3-bptui)', @TestBreakpointConfirmRender);
  T.Test('breakpoint picker flow (P3-bptui)', @TestBreakpointPickerFlow);
  T.Test('breakpoint panel render (P3-panel)', @TestBreakpointPanelRender);
  T.Test('breakpoint panel rows parse (P3-panel)', @TestBreakpointPanelRowsParse);
  T.Test('effect count integrity (B3a)', @TestEffectCountIntegrity);
  T.Test('todo subview nav (B4)', @TestTodoSubviewNav);
  T.Test('review diff via bridge (t15)', @TestReviewDiffViaBridge);
  T.Test('review cursor mark/highlight align (t13g)', @TestReviewCursorRowAlign);
  T.Test('review diff errors (t15)', @TestReviewDiffErrors);
  T.Test('review diff throw (t15)', @TestReviewDiffThrow);
  T.Test('review restore ok (t15)', @TestReviewRestoreOk);
  T.Test('review restore fail (t15)', @TestReviewRestoreFail);
  T.Test('review session accept memory (t15)', @TestReviewSessionAccept);
  T.Test('K4 perm view', @TestK4PermView);
  T.Test('K4 plan view', @TestK4PlanView);
  T.Test('K4 question view', @TestK4QuestionView);
  T.Test('tier-switch (T10)', @TestT10TierSwitch);
  T.Test('hunk-policy-key (T10)', @TestT10HunkPolicyKey);
  T.Test('fail-closed (T10)', @TestT10FailClosed);
  T.Test('global-search-recall-fallback (T9)', @TestGlobalSearchRecallFallback);
  T.Test('global-search-statemachine (T9)', @TestGlobalSearchStateMachine);
  T.Test('global-search-visible-rows (L4)', @TestGlobalSearchVisibleRows);
  T.Test('global-search-rows-wired (L4)', @TestGlobalSearchRowsWired);
  T.Test('resize width-height split (L5)', @TestResizeSplit);
  T.Test('subagent-tri-state (T9/F7)', @TestSubagentTriState);
  T.Test('global-search-run-fallback (U1)', @TestGlobalSearchRunFallback);
  T.Test('global-search-run-empty-noop (U1)', @TestGlobalSearchRunEmptyNoop);
  T.Test('global-search-jump-noop (U1)', @TestGlobalSearchJumpNoop);
  T.Test('global-search-map-to-nodes (G17)', @TestGlobalSearchMapToNodes);
  T.Test('global-search-mapped-no-result (G17)', @TestGlobalSearchMappedNoResult);
  T.Test('global-search-mapped-jump (G17)', @TestGlobalSearchMappedJump);
  T.Test('global-search-jump-partial-out (B-D1)', @TestGlobalSearchJumpPartialOut);
  T.Test('global-search-keyroute-ctrlg (U1)', @TestGlobalSearchKeyRouteCtrlG);
  T.Test('global-search-keyroute-move-jump (U1)', @TestGlobalSearchKeyRouteMoveJump);
  T.Test('global-search-keyroute-render (U1)', @TestGlobalSearchKeyRouteRender);
  T.Test('global-search-keyroute-esc-close (U1)', @TestGlobalSearchKeyRouteEscClose);
  T.Test('global-search-keyroute-workspace-key (U1)', @TestGlobalSearchKeyRouteWorkspaceKey);
  T.Test('f-search-debounce-live (F3a)', @TestFSearchDebounceLive);
  T.Test('f-search-split-types (F3b)', @TestFSearchSplitTypes);
  T.Test('f-search-cross-jump-suffix (F3c)', @TestFSearchCrossJumpSuffix);
  T.Test('f-search-error-state (F3e)', @TestFSearchErrorState);
  T.Test('f-search-workspace-key-encoded (F3f)', @TestFSearchWorkspaceKeyEncoded);
  T.Test('f-search-standalone-row (F3d)', @TestFSearchStandaloneRow);
  T.Test('f-search-fallback-fold (FH-E)', @TestFSearchFallbackFold);
  T.Test('f-search-fallback-unicode-fold (T-T4)', @TestFSearchFallbackUnicodeFold);
  T.Test('f-search-run-below-threshold-source (FH-E)', @TestFSearchRunBelowThresholdSource);
  T.Test('f-search-phase-text-honest (FH-E)', @TestFSearchPhaseTextHonest);
  T.Test('f-fork-picker-flow (F4a)', @TestFForkPickerFlow);
  T.Test('f-fork-error-surfaced (FH-D)', @TestFForkErrorSurfaced);
  T.Test('f-fork-keyroute (FH-D2-①)', @TestFForkKeyRoute);
  T.Test('f-fork-keyroute-failure (FH-D2-①)', @TestFForkKeyRouteFailure);
  T.Test('f-cross-keyroute (FH-D2-①)', @TestFCrossKeyRoute);
  T.Test('f-cross-keyroute-note (补刀)', @TestFCrossKeyRouteNote);
  T.Test('f-tree-fork-badge (F4b)', @TestFTreeForkBadge);
  T.Test('f-tree-fork-badge-ring-broken (FH-F)', @TestFTreeForkBadgeRingBroken);
  T.Test('f-cross-diff-flow (F4c)', @TestFCrossDiffFlow);
  T.Test('f-cross-diff-self-empty (FH-F)', @TestFCrossDiffSelfEmpty);
  T.Test('f-lcs-consistency-large (FH-F)', @TestFLcsConsistencyLarge);
  T.Test('d-cross-picker-reset (D-T3/D-T5)', @TestDCrossPickerReset);
  T.Test('d-cross-stats-caliber (D-T5)', @TestDCrossStatsCaliber);
  T.Test('d-cross-lasterror (D-T5)', @TestDCrossLastError);
  T.Test('d-cross-rowtext (D-T5)', @TestDCrossRowText);
  T.Test('d-degrade-threshold-pin (D-T5)', @TestDDegradeThresholdPin);
  T.Test('d-fork-emptyslot-keyroute (D-T3)', @TestDForkEmptySlotKeyRoute);
  T.Test('settings-modal-open-render', @TestSettingsModalOpenRender);
  T.Test('settings-modal-esc-close', @TestSettingsModalEscClose);
  T.Test('settings-modal-orthogonal-search', @TestSettingsModalOrthogonalSearch);

  T.Test('theme picker keys (W1)', @TestThemePickerKeys);
  T.Test('command palette/help overlay (T4.5)', @TestCommandOverlayT45);
  T.Test('theme hot switch equals cold start (W1)', @TestThemeHotSwitchMatchesColdStart);
  T.Test('file-pane-tab-cycle (FM-A)', @TestFilePaneTabCycle);
  T.Test('side-tab-titles (FM-A)', @TestSideTabTitles);
  T.Test('side-tab-pages (FM-A)', @TestSideTabPages);
  T.Test('change-groups-counts (FM-H)', @TestChangeGroupsCounts);
  T.Test('change-hunks-aggregate (FM-H)', @TestChangeHunksAggregate);
  T.Test('file-empty-error-placeholder (FM-J)', @TestFileEmptyErrorPlaceholder);
  T.Test('file-changes-failed-placeholder (FM-H)', @TestFileChangesFailedPlaceholder);
  T.Test('file-hidden-switch (FM-C)', @TestFilePaneShowHidden);
  T.Test('file-pane-session-wire (FM-I)', @TestFilePaneSessionWire);
  T.Test('file-pane-fingerprint-skip (FM-F)', @TestFilePaneFingerprintSkip);
  T.Test('file-pane-sort-once (FM-F)', @TestFilePaneSortOnce);
  T.Test('last assistant text (T7.1 L3)', @TestLastAssistantTextT71);
  T.Test('editor selected problem (T7.3)', @TestEditorSelectedProblemT73);
  { 长期机制第 2 轮（R-B7）：失败信号状态栏常驻（无 TTL、不随视口滚走）。
    失败优先：FailureNote 字段/前插实现前编译红 → 实现后转绿。 }
  T.Test('RB7 failure note persists in status line', @TestFailureNotePersists);
  T.Test('RB12 failure banner action classified', @TestFailureBannerActionClassified);
  T.Test('RB13 status line clips by display columns', @TestStatusLineClipByDisplayColumns);

  if not T.Run then
    Halt(1);
end.
