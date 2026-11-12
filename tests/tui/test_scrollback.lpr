program test_scrollback;

{ t18a 单源：MessageBlockCount/StatusGlyph/StatusIsChanged/ProjectMessage 唯一来自
  code888.tui.scrollback.projection；Model 为薄编排；旧四垫片仅 compat 一版转发 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.encoding,
  nextpas.core.tui.style,
  nextpas.core.tui.ansi.parse,
  code888.protocol,
  code888.session,
  code888.tui.scrollback.model,
  code888.tui.scrollback.types,
  code888.tui.scrollback.projection,
  code888.tui.scrollback.viewport,
  code888.tui.selection,
  code888.tui.layout,
  tuitest.pngheader;

var
  T: TTestSuite;

procedure AddTextMsg(var ASnap: TSessionSnapshot; AId: string;
  ARole: TMessageRole; AText: string);
var
  LMsg: TMessage;
begin
  LMsg := Default(TMessage);
  LMsg.Id := AId;
  LMsg.Role := ARole;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkText;
  LMsg.Parts[0].Text := AText;
  SetLength(ASnap.Messages, Length(ASnap.Messages) + 1);
  ASnap.Messages[High(ASnap.Messages)] := LMsg;
end;

procedure AddToolMsg(var ASnap: TSessionSnapshot; AId: string;
  AOk: Boolean; AText, AErr: string);
var
  LMsg: TMessage;
begin
  LMsg := Default(TMessage);
  LMsg.Id := AId;
  LMsg.Role := mrTool;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkToolResult;
  LMsg.Parts[0].ToolResult.Id := 'tool-1';
  LMsg.Parts[0].ToolResult.Ok := AOk;
  LMsg.Parts[0].ToolResult.Text := AText;
  LMsg.Parts[0].ToolResult.Error := AErr;
  SetLength(ASnap.Messages, Length(ASnap.Messages) + 1);
  ASnap.Messages[High(ASnap.Messages)] := LMsg;
end;

{ D5：配对调用（Name + Input，供摘要/物化） }
procedure AddToolUse(var ASnap: TSessionSnapshot; const AId, AUseId,
  AName, AInput: string);
var
  LMsg: TMessage;
begin
  LMsg := Default(TMessage);
  LMsg.Id := AId;
  LMsg.Role := mrAssistant;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkToolUse;
  LMsg.Parts[0].ToolUse.Id := AUseId;
  LMsg.Parts[0].ToolUse.Name := AName;
  LMsg.Parts[0].ToolUse.Input := TOwnedJson(AInput);
  SetLength(ASnap.Messages, Length(ASnap.Messages) + 1);
  ASnap.Messages[High(ASnap.Messages)] := LMsg;
end;

{ D5：配对结果（Id 对应调用；BodyKind/Output/Text/Error 按需） }
procedure AddToolResult(var ASnap: TSessionSnapshot; const AId, AUseId: string;
  AOk: Boolean; ABody: TToolResultBodyKind;
  const AOutput, AText, AErr: string);
var
  LMsg: TMessage;
begin
  LMsg := Default(TMessage);
  LMsg.Id := AId;
  LMsg.Role := mrTool;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkToolResult;
  LMsg.Parts[0].ToolResult.Id := AUseId;
  LMsg.Parts[0].ToolResult.Ok := AOk;
  LMsg.Parts[0].ToolResult.BodyKind := ABody;
  LMsg.Parts[0].ToolResult.Output := TOwnedJson(AOutput);
  LMsg.Parts[0].ToolResult.Text := AText;
  LMsg.Parts[0].ToolResult.Error := AErr;
  SetLength(ASnap.Messages, Length(ASnap.Messages) + 1);
  ASnap.Messages[High(ASnap.Messages)] := LMsg;
end;

procedure AddImageMsg(var ASnap: TSessionSnapshot; AId: string;
  ARole: TMessageRole; const ARef: string);
var
  LMsg: TMessage;
begin
  LMsg := Default(TMessage);
  LMsg.Id := AId;
  LMsg.Role := ARole;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkImage;
  LMsg.Parts[0].ImageRef := ARef;
  SetLength(ASnap.Messages, Length(ASnap.Messages) + 1);
  ASnap.Messages[High(ASnap.Messages)] := LMsg;
end;

{ 刀 23 图片块投影：PNG data URI → sbImage 占位块（fit 40×20）；
  非法/非 PNG → 单行降级块（FitCols=0） }
procedure TestImageBlocks;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LURI: string;
begin
  { 1×1 PNG → fit(40, 20)：cell 宽高比 0.5，宽 1 高 1 时列宽比 2 }
  LURI := 'data:image/png;base64,' + Base64Encode(TestPngHeader(1, 1));
  AddImageMsg(Snap, 'i1', mrUser, LURI);
  M := TScrollbackModel.Create(Snap);
  CheckEqual(1, M.BlockCount, '1 block');
  CheckTrue(M.BlockAt(0).Kind = sbImage, 'image block kind');
  CheckTrue(M.BlockAt(0).Image.Meta.Valid, 'meta valid (PNG 可直传)');
  CheckEqual(24, M.BlockAt(0).Image.Meta.ByteLen, '解码字节数');
  CheckEqual(40, M.BlockAt(0).Image.FitCols, 'fit 宽 40 列');
  CheckEqual(20, M.BlockAt(0).Image.FitRows, 'fit 高 20 行');
  CheckEqual(20, System.Length(M.BlockAt(0).Lines), '占位行数 = FitRows');
  M.Free;

  { 非法 base64 → 单行降级块（不可直传） }
  Snap := Default(TSessionSnapshot);
  AddImageMsg(Snap, 'i2', mrUser, 'data:image/png;base64,***');
  M := TScrollbackModel.Create(Snap);
  CheckEqual(1, M.BlockCount, 'bad uri 1 block');
  CheckTrue(M.BlockAt(0).Kind = sbImage, 'bad uri image kind');
  CheckFalse(M.BlockAt(0).Image.Meta.Valid, 'bad uri invalid meta');
  CheckEqual(0, M.BlockAt(0).Image.FitCols, 'bad uri 不可直传');
  CheckEqual(1, M.BlockAt(0).Image.FitRows, 'bad uri 单行占位');
  CheckEqual(1, System.Length(M.BlockAt(0).Lines), 'bad uri 占位行数 1');
  M.Free;
end;

{ 基本投影：user→sbUser、system→sbSystem、tool ok→sbToolResult、tool fail→sbError }
procedure TestProjectionKinds;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddTextMsg(Snap, 'u1', mrUser, 'hello');
  AddTextMsg(Snap, 's1', mrSystem, 'system note');
  AddToolMsg(Snap, 't1', True, 'ok output', '');
  AddToolMsg(Snap, 't2', False, '', 'E-001 boom');
  M := TScrollbackModel.Create(Snap);
  CheckEqual(4, M.BlockCount, '4 blocks');
  CheckTrue(M.BlockAt(0).Kind = sbUser, 'user block');
  CheckTrue(M.BlockAt(1).Kind = sbSystem, 'system block');
  CheckTrue(M.BlockAt(2).Kind = sbToolResult, 'tool ok block');
  CheckTrue(M.BlockAt(3).Kind = sbError, 'tool fail block');
  M.Free;
end;

{ 助理消息内 ToolUse 拆独立块：agent(text)→toolcall→agent(text) }
procedure TestAssistantToolCallSplit;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LMsg: TMessage;
begin
  LMsg := Default(TMessage);
  LMsg.Id := 'a1';
  LMsg.Role := mrAssistant;
  SetLength(LMsg.Parts, 3);
  LMsg.Parts[0].Kind := pkText;
  LMsg.Parts[0].Text := 'before'#10'call';
  LMsg.Parts[1].Kind := pkToolUse;
  LMsg.Parts[1].ToolUse.Name := 'bash';
  LMsg.Parts[2].Kind := pkText;
  LMsg.Parts[2].Text := 'after';
  SetLength(Snap.Messages, 1);
  Snap.Messages[0] := LMsg;
  M := TScrollbackModel.Create(Snap);
  CheckEqual(3, M.BlockCount, '3 blocks');
  CheckTrue(M.BlockAt(0).Kind = sbAgent, 'text before');
  CheckEqual(2, M.BlockAt(0).RowCount, 'two lines before');
  CheckTrue(M.BlockAt(1).Kind = sbToolCall, 'toolcall block');
  CheckTrue(Pos('bash', M.BlockAt(1).Lines[0].Chars) > 0, 'toolcall title');
  CheckTrue(M.BlockAt(2).Kind = sbAgent, 'text after');
  M.Free;
end;

{ D5：配对 ReadFile → 工具名穿透 + 摘要恒首行 + 原文随后 }
procedure TestToolPairReadSummary;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddToolUse(Snap, 'a1', 'c-1', 'ReadFile', '{"path":"src/a.pas"}');
  AddToolResult(Snap, 't1', 'c-1', True, trbText, '', 'l1'#10'l2'#10'l3', '');
  M := TScrollbackModel.Create(Snap);
  CheckEqual(2, M.BlockCount, 'call + result blocks');
  CheckTrue(M.BlockAt(1).Kind = sbToolResult, 'result kind');
  CheckEqual('ReadFile', M.BlockAt(1).ToolName, 'paired tool name');
  CheckEqual(4, System.Length(M.BlockAt(1).Lines), 'summary + 3 lines');
  CheckEqual('Read src/a.pas · 3 lines', M.BlockAt(1).Lines[0].Chars,
    'read summary first');
  CheckEqual('l1', M.BlockAt(1).Lines[1].Chars, 'raw body follows');
  M.Free;
end;

{ D5：无配对调用 → 保底原文（工具名空，块仍在） }
procedure TestToolUnpairedFallback;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddToolResult(Snap, 't1', 'c-9', True, trbText, '', 'raw out', '');
  M := TScrollbackModel.Create(Snap);
  CheckEqual(1, M.BlockCount, 'one block');
  CheckEqual('', M.BlockAt(0).ToolName, 'no paired name');
  CheckEqual('Tool result', M.BlockAt(0).Lines[0].Chars, 'generic summary');
  CheckEqual('raw out', M.BlockAt(0).Lines[1].Chars, 'raw preserved');
  M.Free;
end;

{ D5：Exec 失败 → sbError 不变 + ✖ 摘要 + 错误原文 }
procedure TestToolExecFailSummary;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddToolUse(Snap, 'a1', 'c-1', 'Exec', '{"command":"make test"}');
  AddToolResult(Snap, 't1', 'c-1', False, trbError, '',
    '', '[Exec] failed (exit 2): boom');
  M := TScrollbackModel.Create(Snap);
  CheckTrue(M.BlockAt(1).Kind = sbError, 'fail kind preserved');
  CheckEqual('Exec', M.BlockAt(1).ToolName, 'fail keeps tool name');
  CheckTrue(Pos('✖ Exec', M.BlockAt(1).Lines[0].Chars) = 1, 'fail summary');
  CheckTrue(Pos('exit 2', M.BlockAt(1).Lines[0].Chars) > 0, 'exit in summary');
  CheckTrue(Pos('boom', M.BlockAt(1).Lines[1].Chars) > 0, 'error body kept');
  M.Free;
end;

{ 长期机制第 1 轮（R-B6）：工具失败摘要必须给「下一步动作」。
  真 tmux 复现（R-B5）：read-only 拒工具后真人盯屏只看到 thinking/错误，
  不知道怎么解。四家对照见 docs/plans/PLAN-realuse-longterm.md §2。
  失败优先：本腿在实现前必红（摘要只有 ✖ + 错误首行，无 action）。 }
procedure TestToolFailureHasAction;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  S: string;
begin
  { 1) 授权拒 → 动作须指向权限档位 }
  AddToolUse(Snap, 'a1', 'c-1', 'WriteFile', '{"path":"x"}');
  AddToolResult(Snap, 't1', 'c-1', False, trbError, '', '',
    '[Authorizing] PermissionDenied tool=WriteFile class=Write: not trusted');
  M := TScrollbackModel.Create(Snap);
  S := M.BlockAt(1).Lines[0].Chars;
  CheckTrue(Pos('action:', S) > 0, 'authorizing failure has action: ' + S);
  CheckTrue(Pos('permission.profile', S) > 0, 'action names profile: ' + S);
  M.Free;
  { 2) 越根 → 动作须指向 workspace root }
  AddToolUse(Snap, 'a2', 'c-2', 'WriteFile', '{"path":"../o"}');
  AddToolResult(Snap, 't2', 'c-2', False, trbError, '', '',
    '[Executing] PermissionDenied tool=WriteFile: path outside logical_root: ../o');
  M := TScrollbackModel.Create(Snap);
  S := M.BlockAt(3).Lines[0].Chars;
  CheckTrue(Pos('action:', S) > 0, 'root failure has action: ' + S);
  CheckTrue(Pos('root', S) > 0, 'action names root: ' + S);
  M.Free;
  { 3) 通用错 → 至少给通用动作 }
  AddToolUse(Snap, 'a3', 'c-3', 'Exec', '{"command":"make"}');
  AddToolResult(Snap, 't3', 'c-3', False, trbError, '', '',
    '[Exec] failed (exit 2): boom');
  M := TScrollbackModel.Create(Snap);
  S := M.BlockAt(5).Lines[0].Chars;
  CheckTrue(Pos('action:', S) > 0, 'generic failure has action: ' + S);
  M.Free;
end;

{ D5：ListDir JSON 物化（今日空块不可见 → 摘要 + 条目行） }
procedure TestToolListDirJson;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddToolUse(Snap, 'a1', 'c-1', 'ListDir', '{"path":"src"}');
  AddToolResult(Snap, 't1', 'c-1', True, trbJson, '["a.pas","b/"]', '', '');
  M := TScrollbackModel.Create(Snap);
  CheckEqual('List src · 2 entries', M.BlockAt(1).Lines[0].Chars,
    'list summary');
  CheckEqual(3, System.Length(M.BlockAt(1).Lines), 'summary + 2 entries');
  CheckEqual('b/', M.BlockAt(1).Lines[2].Chars, 'dir suffix kept');
  M.Free;
end;

{ D5：空 JSON → 仅摘要行（块存在，对齐 MessageBlockCount） }
procedure TestToolEmptyJsonSummaryOnly;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddToolUse(Snap, 'a1', 'c-1', 'ListDir', '{"path":"empty"}');
  AddToolResult(Snap, 't1', 'c-1', True, trbJson, '[]', '', '');
  M := TScrollbackModel.Create(Snap);
  CheckEqual(2, M.BlockCount, 'empty result still one block');
  CheckEqual('List empty · 0 entries', M.BlockAt(1).Lines[0].Chars,
    'empty summary');
  CheckEqual(1, System.Length(M.BlockAt(1).Lines), 'summary only');
  M.Free;
end;

{ D5：GitStatus 计数 + XY 行 }
procedure TestToolGitStatusJson;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddToolUse(Snap, 'a1', 'c-1', 'GitStatus', '{}');
  AddToolResult(Snap, 't1', 'c-1', True, trbJson,
    '[{"path":"a.pas","index":"modified","workdir":"modified"},' +
    '{"path":"b.pas","index":"none","workdir":"new"}]', '', '');
  M := TScrollbackModel.Create(Snap);
  CheckEqual('Git status · 1 modified · 1 untracked',
    M.BlockAt(1).Lines[0].Chars, 'status summary');
  CheckEqual('MM a.pas', M.BlockAt(1).Lines[1].Chars, 'modified row');
  CheckEqual(' ? b.pas', M.BlockAt(1).Lines[2].Chars, 'untracked row');
  M.Free;
end;

{ D5：GitDiff hunks + 加减计数（@@ 触发 diff 染色见分发门测） }
procedure TestToolGitDiffJson;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddToolUse(Snap, 'a1', 'c-1', 'GitDiff', '{"ref":"HEAD"}');
  AddToolResult(Snap, 't1', 'c-1', True, trbJson,
    '[{"old_start":1,"old_count":2,"new_start":1,"new_count":3,' +
    '"header":"","lines":[" ctx","-old","+new1","+new2"]}]', '', '');
  M := TScrollbackModel.Create(Snap);
  CheckEqual('Diff HEAD · 1 hunks · +2/-1', M.BlockAt(1).Lines[0].Chars,
    'diff summary');
  CheckTrue(Pos('@@', M.BlockAt(1).Lines[1].Chars) = 1, 'hunk header');
  CheckEqual('+new2', M.BlockAt(1).Lines[5].Chars, 'diff body kept');
  M.Free;
end;

{ D5：todo 清单（Input items 为准 + 原生 blob 垫底） }
procedure TestToolTodoChecklist;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddToolUse(Snap, 'a1', 'c-1', 'todo',
    '{"items":[{"content":"a","status":"completed","priority":"high"},' +
    '{"content":"b","status":"pending","priority":"medium"}]}');
  AddToolResult(Snap, 't1', 'c-1', True, trbText, '',
    '{"status":"ok","count":2,"completed":1}', '');
  M := TScrollbackModel.Create(Snap);
  CheckEqual('Todo 1/2', M.BlockAt(1).Lines[0].Chars, 'todo summary');
  CheckEqual('☑ a', M.BlockAt(1).Lines[1].Chars, 'done item');
  CheckEqual('☐ b', M.BlockAt(1).Lines[2].Chars, 'open item');
  CheckTrue(Pos('completed', M.BlockAt(1).Lines[3].Chars) > 0, 'raw tail kept');
  M.Free;
end;

{ D5：未知工具名 → 名作摘要 + 原文（fallthrough） }
procedure TestToolUnknownName;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddToolUse(Snap, 'a1', 'c-1', 'frobnicate', '{}');
  AddToolResult(Snap, 't1', 'c-1', True, trbText, '', 'weird out', '');
  M := TScrollbackModel.Create(Snap);
  CheckEqual('frobnicate', M.BlockAt(1).ToolName, 'unknown name kept');
  CheckEqual('frobnicate', M.BlockAt(1).Lines[0].Chars, 'name as summary');
  CheckEqual('weird out', M.BlockAt(1).Lines[1].Chars, 'raw kept');
  M.Free;
end;

{ wrap 行数：宽度 10 的宽行在窄视口拆多行；空行占 1 行 }
procedure TestWrapRowCount;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddTextMsg(Snap, 'u1', mrUser, '一二三四五六七八九十一二三四五六七八九十');
  M := TScrollbackModel.Create(Snap);
  CheckEqual(1, M.BlockCount, '1 block');
  CheckEqual(1, M.BlockAt(0).RowCount, '20 wide chars @ width100 = 1 row');
  M.SetWrapWidth(10);
  CheckEqual(4, M.BlockAt(0).RowCount, '20 wide chars @ width10 = 4 rows');
  CheckEqual(4, M.TotalRows, 'total = 4');
  M.SetWrapWidth(20);
  CheckEqual(2, M.TotalRows, 'recompute on resize');
  M.Free;
end;

{ 空消息行占 1 渲染行；空历史 0 块 }
procedure TestEmptyCases;
var
  Snap, Empty: TSessionSnapshot;
  M: TScrollbackModel;
begin
  Empty := Default(TSessionSnapshot);
  AddTextMsg(Snap, 'u1', mrUser, '');
  M := TScrollbackModel.Create(Snap);
  CheckEqual(1, M.BlockCount, 'empty text still 1 block');
  CheckEqual(1, M.TotalRows, 'empty line = 1 row');
  M.Free;
  M := TScrollbackModel.Create(Empty);
  CheckEqual(0, M.BlockCount, 'no messages');
  CheckEqual(0, M.TotalRows, '0 rows');
  M.Free;
end;

{ 10 万行虚拟化：视口渲染行数与历史总量无关 }
procedure TestViewportHuge;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LRow: array of TScrollbackViewLine;
  LCount, I: Integer;
  LSeg, LFull: string;
begin
  SetLength(Snap.Messages, 1);
  Snap.Messages[0].Id := 'big';
  Snap.Messages[0].Role := mrUser;
  SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkText;
  { 1000 行段 × 100 次 = 10 万行（避免 10 万次字符串拼接的 O(n²)） }
  LSeg := '';
  for I := 1 to 1000 do
    LSeg := LSeg + 'row ' + IntToStr(I) + #10;
  LFull := '';
  for I := 1 to 100 do
    LFull := LFull + LSeg;
  Snap.Messages[0].Parts[0].Text := LFull;
  M := TScrollbackModel.Create(Snap);
  CheckEqual(100000, M.TotalRows, '100k rows');
  SetLength(LRow, 40);
  LCount := M.ViewportLines(0, 40, LRow);
  CheckEqual(40, LCount, 'viewport head 40');
  CheckEqual('row 1', LRow[0].Text, 'first row text');
  LCount := M.ViewportLines(M.TotalRows - 20, 40, LRow);
  CheckEqual(20, LCount, 'viewport tail clamps');
  LCount := M.ViewportLines(0, 0, LRow);
  CheckEqual(0, LCount, 'zero height');
  M.Free;
end;

{ ANSI 集成：\r 进度条折叠 + SGR 不增加行数 }
procedure TestAnsiToolOutput;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddToolMsg(Snap, 't1', True,
    #27'[31mred'#27'[0m'#10'progress 10%'#13'progress 99%', '');
  M := TScrollbackModel.Create(Snap);
  { D5：无配对 → 通用摘要首行 + ANSI 正文（行号 +1） }
  CheckEqual(3, M.BlockAt(0).RowCount, 'summary + 2 rows');
  CheckEqual('Tool result', M.BlockAt(0).Lines[0].Chars, 'generic summary');
  CheckTrue(M.BlockAt(0).Lines[1].Chars = 'red', 'sgr stripped');
  CheckTrue(M.BlockAt(0).Lines[2].Chars = 'progress 99%', '\r overwrite');
  M.Free;
end;

{ S14b 行特征：thinking 前缀 / file_* 头行 / 折叠表（file_* 头 1 行、thinking 2 行） }
procedure TestFlowDecoration;
var
  M: TScrollbackModel;
  V: array[0..19] of TScrollbackViewLine;
  N: Integer;
  Snap: TSessionSnapshot;
  LMsg: TMessage;
begin
  Snap := Default(TSessionSnapshot);
  SetLength(Snap.Messages, 3);
  LMsg := Default(TMessage);
  LMsg.Id := 'a1';
  LMsg.Role := mrAssistant;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkThinking;
  LMsg.Parts[0].Text := 'deep'#10'reason'#10'third';
  Snap.Messages[0] := LMsg;
  LMsg := Default(TMessage);
  LMsg.Id := 'w1';
  LMsg.Role := mrAssistant;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkToolUse;
  LMsg.Parts[0].ToolUse.Name := 'write';
  Snap.Messages[1] := LMsg;
  LMsg := Default(TMessage);
  LMsg.Id := 'r1';
  LMsg.Role := mrTool;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkToolResult;
  LMsg.Parts[0].ToolResult.Id := 'w1';
  LMsg.Parts[0].ToolResult.Ok := True;
  LMsg.Parts[0].ToolResult.Text := 'ok';
  Snap.Messages[2] := LMsg;
  M := TScrollbackModel.Create(Snap);
  M.SetWrapWidth(60);
  N := M.ViewportLinesFold(0, 20, Default(TScrollbackFoldOptions), V,
    Default(TTextSelection));
  CheckEqual(6, N, 'thinking 3 + write head + result summary + body');
  { thinking 块折叠：前 2 行（··· deep / reason）+ K68 摘要
    （DurationMs 未测得 → '… Thought' 无时长回退） }
  CheckTrue(Pos('··· deep', V[0].Text) > 0, 'thinking head decorated');
  CheckTrue(V[0].LogicalLine = 0, 'thinking head logical 0');
  CheckEqual(1, V[1].LogicalLine, 'thinking second line kept');
  CheckEqual(-1, V[2].LogicalLine, 'thinking summary synthetic');
  CheckTrue(Pos('… Thought（Enter 展开）', V[2].Text) > 0,
    'thinking summary text');
  { file_write 块：头 '✎ write'（折叠 1 行）+ 结果行 }
  CheckEqual('✎ write', V[3].Text, 'file_write head decorated');
  CheckTrue(V[4].LogicalLine >= 0, 'tool result logical');
  M.Free;
end;

{ 流式 AppendLines：TotalRows 增量正确；同消息合并追加 }
procedure TestAppendLines;
var
  M: TScrollbackModel;
  Empty: TSessionSnapshot;
  L: TAnsiLineArray;
begin
  Empty := Default(TSessionSnapshot);
  M := TScrollbackModel.Create(Empty);
  SetLength(L, 2);
  L[0].Chars := 'first';
  L[1].Chars := 'second';
  M.AppendLines('m1', L);
  CheckEqual(2, M.TotalRows, 'appended 2');
  CheckEqual(1, M.BlockCount, 'one block');
  SetLength(L, 1);
  L[0].Chars := 'third';
  M.AppendLines('m1', L);
  CheckEqual(3, M.TotalRows, 'merged into same block');
  L[0].Chars := 'other';
  M.AppendLines('m2', L);
  CheckEqual(4, M.TotalRows, 'new block');
  CheckEqual(2, M.BlockCount, 'two blocks');
  M.Free;
end;

{ 折叠：>8 行 tool result 截断 + 摘要行；展开恢复（S12 §5.1） }
procedure TestFoldToolResult;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  F: TScrollbackFoldOptions;
  V: array of TScrollbackViewLine;
  N: Integer;
  LText: string;
begin
  AddToolMsg(Snap, 't1', True, 'line1'#10'line2'#10'line3'#10'line4'#10'line5'#10 +
    'line6'#10'line7'#10'line8'#10'line9'#10'line10', '');
  M := TScrollbackModel.Create(Snap);
  F := Default(TScrollbackFoldOptions);
  F.ToolResultRows := 8;
  SetLength(V, 40);
  N := M.ViewportLinesFold(0, 40, F, V, Default(TTextSelection));
  { D5：摘要首行计入预算（摘要 + 7 原文 + 折叠摘要 = 9 行） }
  CheckEqual(9, N, 'summary + 7 rows + summary');
  CheckTrue(Pos('Tool result', V[0].Text) > 0, 'summary survives fold');
  CheckTrue(Pos('more', V[8].Text) > 0, 'summary row');
  { 展开：摘要 + 全 10 行 }
  SetLength(F.Expanded, 1);
  F.Expanded[0] := 0;
  N := M.ViewportLinesFold(0, 40, F, V, Default(TTextSelection));
  CheckEqual(11, N, 'expanded summary + full rows');
  M.Free;
  { 阈值配置：0 = 禁用 }
  Snap := Default(TSessionSnapshot);
  AddToolMsg(Snap, 't2', True, 'line1'#10'line2'#10'line3'#10'line4'#10'line5'#10 +
    'line6'#10'line7'#10'line8'#10'line9'#10'line10', '');
  M := TScrollbackModel.Create(Snap);
  F := Default(TScrollbackFoldOptions);
  N := M.ViewportLinesFold(0, 40, F, V, Default(TTextSelection));
  CheckEqual(11, N, 'disabled by ToolResultRows=0');
  LText := V[10].Text;
  CheckTrue(LText = 'line10', 'full content when disabled');
  M.Free;
end;

{ 组级折叠：≥10 连续 tool result 块合并为 ▸ N more（S12 §5.1 GroupMax） }
procedure TestFoldGroup;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  F: TScrollbackFoldOptions;
  V: array of TScrollbackViewLine;
  N, I: Integer;
begin
  for I := 0 to 11 do
    AddToolMsg(Snap, 't' + IntToStr(I), True, 'r' + IntToStr(I), '');
  M := TScrollbackModel.Create(Snap);
  F := Default(TScrollbackFoldOptions);
  F.GroupMax := 10;
  SetLength(V, 40);
  N := M.ViewportLinesFold(0, 40, F, V, Default(TTextSelection));
  { D5：每块 = 摘要 + 1 原文（10 块 20 行 + 合并摘要） }
  CheckEqual(21, N, '10 blocks x2 + 1 merged summary');
  CheckTrue(Pos('more', V[20].Text) > 0, 'merged summary row');
  CheckTrue(Pos('2 more', V[20].Text) > 0, 'summary counts 2 remaining');
  M.Free;
end;

{ sticky 头（S12 §5.3）：滚动进 agent 中段 → 顶部钉最近 user 块首行 }
procedure TestSticky;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  S: TScrollbackViewLine;
begin
  AddTextMsg(Snap, 'u1', mrUser, 'user q');
  AddTextMsg(Snap, 'a1', mrAssistant, 'row1'#10'row2'#10'row3'#10'row4'#10'row5');
  M := TScrollbackModel.Create(Snap);
  { 视口从 user 块头开始：无 sticky }
  S := M.StickyHeader(0);
  CheckTrue(S.BlockIndex = -1, 'at user head: no sticky');
  { 视口从 agent 块开始：钉 user 首行 }
  S := M.StickyHeader(1);
  CheckTrue(S.BlockIndex = 0, 'sticky = user block');
  CheckTrue(Pos('user q', S.Text) > 0, 'sticky shows user first line');
  M.Free;
end;

{ G23 sticky 等价：双模型同快照同行 sticky 确定一致 + 文本即 user 首行
  （存量 StickyHeader 语义；fold 不参与；anchor_on_fold 见 notify-ruling）。 }
procedure TestG23StickyEquiv;
var
  Snap: TSessionSnapshot;
  M1, M2: TScrollbackModel;
  S1, S2: TScrollbackViewLine;
begin
  AddTextMsg(Snap, 'u1', mrUser, 'user q');
  AddTextMsg(Snap, 'a1', mrAssistant, 'row1'#10'row2');
  M1 := TScrollbackModel.Create(Snap);
  M2 := TScrollbackModel.Create(Snap);
  try
    S1 := M1.StickyHeader(2);
    S2 := M2.StickyHeader(2);
    CheckEqual(S1.BlockIndex, S2.BlockIndex, 'sticky deterministic');
    CheckEqual(S1.Text, S2.Text, 'sticky text deterministic');
    CheckTrue(S1.BlockIndex = 0, 'sticky = user block');
    CheckTrue(Pos('user q', S1.Text) > 0, 'sticky first line');
  finally
    M1.Free;
    M2.Free;
  end;
end;

{ G23 display 收敛：缺省 indicator=true/dim=0.5/buttons=false；可展标记纯面
  （dim/buttons 消费面 defer，见 notify-ruling）。
  R27：tab 展开移交渲染面单源（selection.RowDisplayStep + render.row），
  本单元不再设 TabWidth；tab 列口径门测在 test_selection/test_render。 }
procedure TestG23DisplayOpts;
var
  O: TScrollbackDisplayOptions;
begin
  O := ScrollbackDisplayDefaults;
  CheckTrue(O.ExpandableIndicator, 'indicator default');
  CheckTrue((O.DimAccent > 0.49) and (O.DimAccent < 0.51), 'dim default');
  CheckTrue(not O.SelectionButtons, 'buttons default off');
  CheckEqual('', ScrollbackExpandableMark(False, True, False, O),
    'not foldable');
  CheckTrue(ScrollbackExpandableMark(True, True, False, O) <> '',
    'collapsed marks');
end;

{ 刀 24 mermaid 围栏投影：闭合围栏 → art 行替换 + blhNoWrap（窄宽不折）；
  未闭合 → 原文保留；围栏外行不受影响。刀 37：art 末行后追加
  affordance 行（◇ mermaid + [Copy Source]）+ MermaidAffords 源码表。 }
procedure TestMermaidProjection;
var
  Snap, Snap2: TSessionSnapshot;
  M, M2: TScrollbackModel;
begin
  Snap := Default(TSessionSnapshot);
  AddTextMsg(Snap, 'a1', mrAssistant,
    '说明'#10 +
    '```mermaid'#10 +
    'graph TD'#10 +
    '  A --> B'#10 +
    '```'#10 +
    '收尾');
  M := TScrollbackModel.Create(Snap);
  CheckEqual(1, M.BlockCount, 'one agent block');
  { 2 行上下文 + 8 行 art（minimal 图）+ 1 行 affordance（刀 37） }
  CheckEqual(11, System.Length(M.BlockAt(0).Lines),
    'fence replaced by art rows');
  CheckTrue(System.Length(M.BlockAt(0).LineHints) = 11, 'hints synced');
  CheckTrue(M.BlockAt(0).LineHints[0] = blhNormal, 'ctx line wrap ok');
  CheckTrue(M.BlockAt(0).LineHints[1] = blhNoWrap, 'art line no-wrap');
  CheckEqual('┌', System.Copy(M.BlockAt(0).Lines[1].Chars, 1, 3),
    'art first line box');
  { 刀 37：affordance 行 = art 末行后（0 说明 + 8 art → 行 9），blhNoWrap，
    携带 clean 源码 }
  CheckEqual('◇ mermaid   [Copy Source]', M.BlockAt(0).Lines[9].Chars,
    'affordance row text');
  CheckTrue(M.BlockAt(0).LineHints[9] = blhNoWrap, 'affordance no-wrap');
  CheckEqual(1, System.Length(M.BlockAt(0).MermaidAffords),
    'one affordance entry');
  CheckEqual(9, M.BlockAt(0).MermaidAffords[0].Row, 'affordance row idx');
  CheckEqual('graph TD'#10'  A --> B'#10,
    M.BlockAt(0).MermaidAffords[0].Source, 'affordance clean source');
  { 窄宽：art 行（12 显示列）+ affordance 行 @8 列不折行 }
  M.SetWrapWidth(8);
  CheckEqual(11, M.BlockAt(0).RowCount, 'art rows not wrapped @8');
  CheckEqual(11, M.TotalRows, 'total rows unchanged (no wrap)');
  M.Free;
  { 未闭合围栏：保持原文 }
  Snap2 := Default(TSessionSnapshot);
  AddTextMsg(Snap2, 'a2', mrAssistant,
    '```mermaid'#10 + 'graph TD'#10 + '  A --> B');
  M2 := TScrollbackModel.Create(Snap2);
  CheckEqual(3, System.Length(M2.BlockAt(0).Lines), 'unclosed keeps source');
  CheckTrue(System.Length(M2.BlockAt(0).LineHints) = 3, 'unclosed hints sync');
  CheckEqual(0, System.Length(M2.BlockAt(0).MermaidAffords),
    'unclosed no affordance');
  M2.Free;
end;

{ 刀 37 affordance 命中：多图各自行/源码；[Copy Source] 按钮列区间命中、
  标签列/行外/越界不命中；无 mermaid 块恒 -1 }
procedure TestMermaidAffordanceHit;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LBlk: TScrollbackBlock;
begin
  Snap := Default(TSessionSnapshot);
  AddTextMsg(Snap, 'a1', mrAssistant,
    '```mermaid'#10 +
    'graph TD'#10 + '  A --> B'#10 +
    '```'#10 +
    '中间文本'#10 +
    '```mermaid'#10 +
    'flowchart LR'#10 + '  X --> Y'#10 +
    '```');
  M := TScrollbackModel.Create(Snap);
  LBlk := M.BlockAt(0);
  { 两图 → 两个 affordance 条目，行号/源码各异 }
  CheckEqual(2, System.Length(LBlk.MermaidAffords), 'two affordances');
  CheckTrue(LBlk.MermaidAffords[0].Row < LBlk.MermaidAffords[1].Row,
    'affordance rows ordered');
  CheckEqual('graph TD'#10'  A --> B'#10,
    LBlk.MermaidAffords[0].Source, 'first source');
  CheckEqual('flowchart LR'#10'  X --> Y'#10,
    LBlk.MermaidAffords[1].Source, 'second source');
  { [Copy Source] 显示列 12 起 13 字符（'◇ mermaid' 9 显示列 + gap 3；
    '◇' 3 字节显示 1 列——显示列语义，非字节 Pos） }
  CheckTrue(TuiMermaidAffordHit(LBlk,
    LBlk.MermaidAffords[0].Row, 12) = 0, 'hit button first char');
  CheckTrue(TuiMermaidAffordHit(LBlk,
    LBlk.MermaidAffords[0].Row, 24) = 0, 'hit button last char');
  CheckTrue(TuiMermaidAffordHit(LBlk,
    LBlk.MermaidAffords[1].Row, 12) = 1, 'hit second button');
  CheckTrue(TuiMermaidAffordHit(LBlk,
    LBlk.MermaidAffords[0].Row, 0) = -1, 'label not hit');
  CheckTrue(TuiMermaidAffordHit(LBlk,
    LBlk.MermaidAffords[0].Row, 11) = -1, 'gap not hit');
  CheckTrue(TuiMermaidAffordHit(LBlk,
    LBlk.MermaidAffords[0].Row, 25) = -1, 'beyond button not hit');
  CheckTrue(TuiMermaidAffordHit(LBlk, 0, 12) = -1, 'other row not hit');
  { 无 mermaid 块 }
  Snap := Default(TSessionSnapshot);
  AddTextMsg(Snap, 'a2', mrAssistant, '普通文本消息');
  M := TScrollbackModel.Create(Snap);
  CheckTrue(TuiMermaidAffordHit(M.BlockAt(0), 0, 0) = -1,
    'no-mermaid block -1');
  M.Free;
end;

{ 刀 38：render_mermaid 设置 API 矩阵——canonical 解析（对齐 grok
  from_canonical：未知/空/大小写 → None → 默认 auto）+ 往返 + 显隐判定 }
procedure TestMermaidSettingApi;
begin
  CheckTrue(ParseRenderMermaid('auto') = rmAuto, 'parse auto');
  CheckTrue(ParseRenderMermaid('on') = rmOn, 'parse on');
  CheckTrue(ParseRenderMermaid('off') = rmOff, 'parse off');
  { 未知/空/大小写 → 回退 auto（fail-safe 默认，不猜值） }
  CheckTrue(ParseRenderMermaid('yes') = rmAuto, 'unknown -> auto');
  CheckTrue(ParseRenderMermaid('') = rmAuto, 'empty -> auto');
  CheckTrue(ParseRenderMermaid('Auto') = rmAuto, 'case-sensitive -> auto');
  { canonical 往返 }
  CheckEqual('auto', RenderMermaidToStr(rmAuto), 'toStr auto');
  CheckEqual('on', RenderMermaidToStr(rmOn), 'toStr on');
  CheckEqual('off', RenderMermaidToStr(rmOff), 'toStr off');
  { 显隐：auto/on → 显示 affordance；off → 纯 art（grok mermaid_display） }
  CheckTrue(TuiShowMermaidAfford(rmAuto), 'auto shows affordances');
  CheckTrue(TuiShowMermaidAfford(rmOn), 'on shows affordances');
  CheckTrue(not TuiShowMermaidAfford(rmOff), 'off source-only');
end;

{ 刀 38：render_mermaid 设置投影——model 默认 auto（affordance 行在）；
  设置 off → 纯 art（行数减 1、MermaidAffords 清空、点击恒 miss）；
  auto/on → 恢复。重投影源 = RawLines（原始 fence 行）。 }
procedure TestMermaidSettingProjection;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LBlk: TScrollbackBlock;
begin
  Snap := Default(TSessionSnapshot);
  AddTextMsg(Snap, 'a1', mrAssistant,
    '```mermaid'#10 +
    'graph TD'#10 + '  A --> B'#10 +
    '```');
  M := TScrollbackModel.Create(Snap);
  { 默认 auto：8 art + 1 affordance（无上下文行）= 9 行 }
  CheckEqual(9, M.TotalRows, 'auto total rows');
  CheckEqual(1, System.Length(M.BlockAt(0).MermaidAffords), 'auto affords');
  CheckTrue(System.Length(M.BlockAt(0).RawLines) > 0, 'raw source kept');
  { off → 纯 art：行数 8，MermaidAffords 清空 }
  M.SetRenderMermaid(rmOff);
  CheckTrue(M.RenderMermaid = rmOff, 'mode off');
  CheckEqual(8, System.Length(M.BlockAt(0).Lines), 'off lines 8');
  CheckEqual(8, M.TotalRows, 'off total rows');
  CheckEqual(0, System.Length(M.BlockAt(0).MermaidAffords),
    'off clears affords');
  LBlk := M.BlockAt(0);
  CheckTrue(TuiMermaidAffordHit(LBlk, 7, 12) = -1,
    'off affordance click misses');
  CheckTrue(TuiMermaidAffordHit(LBlk, 7, 0) = -1, 'off any col misses');
  { 回到 auto → 9 行 + affordance 恢复（行下标 8 = art 末行后） }
  M.SetRenderMermaid(rmAuto);
  CheckEqual(9, M.TotalRows, 'auto restores rows');
  CheckEqual('◇ mermaid   [Copy Source]', M.BlockAt(0).Lines[8].Chars,
    'affordance row back');
  CheckEqual(1, System.Length(M.BlockAt(0).MermaidAffords), 'affords back');
  { on ≡ auto 显示同效 }
  M.SetRenderMermaid(rmOn);
  CheckEqual(9, M.TotalRows, 'on total rows');
  CheckEqual(1, System.Length(M.BlockAt(0).MermaidAffords), 'on affords');
  { 同值 no-op：auto 再设 auto 不重投影不破坏 }
  M.SetRenderMermaid(rmAuto);
  CheckEqual(9, M.TotalRows, 'no-op keeps rows');
  { 非 mermaid 块设置切换零影响 }
  Snap := Default(TSessionSnapshot);
  AddTextMsg(Snap, 'a2', mrAssistant, '普通文本');
  M.Free;
  M := TScrollbackModel.Create(Snap);
  M.SetRenderMermaid(rmOff);
  CheckEqual(1, M.TotalRows, 'plain block untouched');
  M.Free;
end;

{ 刀 47：整图折叠投影——折叠 key（内容指纹 = 图源）→ art 换 1 摘要行
  （◇ mermaid ▸ N 行）+ affordance 行保留 + NodeHits 清空；空 key 展开
  恢复 art + NodeHits 回来；折叠后 MermaidNodeHit 恒 miss。 }
procedure TestMermaidFoldProjection;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LSrc: string;
  LBlk: TScrollbackBlock;
  LArtRows: Integer;
begin
  LSrc := 'graph TD'#10'  A --> B'#10;
  Snap := Default(TSessionSnapshot);
  AddTextMsg(Snap, 'a1', mrAssistant,
    '```mermaid'#10 + LSrc + '```');
  M := TScrollbackModel.Create(Snap);
  LBlk := M.BlockAt(0);
  LArtRows := System.Length(LBlk.Lines) - 1;   { 减 affordance 行 = art 行数 }
  CheckTrue(LArtRows >= 6, 'art rows >= 6');
  CheckTrue(System.Length(LBlk.MermaidNodeHits) > 0, 'unfolded node hits');
  CheckTrue(TuiMermaidNodeHit(LBlk, 0, 2) >= 0, 'unfolded node hit inside A');
  CheckTrue(TuiMermaidNodeHit(LBlk, 4, 0) = -1, 'outside box (edge row) miss');
  { 折叠：key = 图源 → 1 摘要行 + affordance 行（2 行），NodeHits 清空 }
  M.SetMermaidFoldKeys([LSrc]);
  LBlk := M.BlockAt(0);
  CheckEqual(2, System.Length(LBlk.Lines), 'folded lines = summary + afford');
  CheckEqual('◇ mermaid   ▸ ' + IntToStr(LArtRows) + ' 行', LBlk.Lines[0].Chars,
    'fold summary exact');
  CheckEqual('◇ mermaid   [Copy Source]', LBlk.Lines[1].Chars,
    'folded affordance kept');
  CheckEqual(2, M.TotalRows, 'folded total rows');
  CheckEqual(0, System.Length(LBlk.MermaidNodeHits), 'folded node hits cleared');
  CheckTrue(TuiMermaidNodeHit(LBlk, 0, 2) = -1, 'folded node hit misses');
  { 折叠态单击路由：affordance 按钮仍命中（复制源码不受影响） }
  CheckTrue(TuiMermaidAffordHit(LBlk, 1, 12) >= 0, 'folded button still hit');
  CheckTrue(TuiMermaidAffordIndexOf(LBlk, 1) >= 0, 'folded afford index');
  { 展开：空 key → art 恢复 + NodeHits 回来 }
  M.SetMermaidFoldKeys([]);
  LBlk := M.BlockAt(0);
  CheckEqual(LArtRows + 1, System.Length(LBlk.Lines), 'unfolded rows restored');
  CheckTrue(System.Length(LBlk.MermaidNodeHits) > 0, 'unfolded node hits back');
  CheckTrue(TuiMermaidNodeHit(LBlk, 0, 2) >= 0, 'unfolded hit again');
  M.Free;
  { 非 mermaid 块 SetMermaidFoldKeys 零影响 }
  Snap := Default(TSessionSnapshot);
  AddTextMsg(Snap, 'a2', mrAssistant, '普通文本');
  M := TScrollbackModel.Create(Snap);
  M.SetMermaidFoldKeys([LSrc]);
  CheckEqual(1, M.TotalRows, 'plain block untouched by fold keys');
  M.Free;
end;

{ 刀 39：affordance 行判定矩阵——行 = MermaidAffords[].Row → True；
  art 行 / 越界 / 负行 / plain 块 / off 模式（affordance 清空）→ False。
  渲染层 lang 授予依据（lgMermaidQuiet → 标签弱化）。 }
procedure TestMermaidIsAffordRow;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LBlk: TScrollbackBlock;
begin
  Snap := Default(TSessionSnapshot);
  AddTextMsg(Snap, 'a1', mrAssistant,
    '```mermaid'#10 +
    'graph TD'#10 + '  A --> B'#10 +
    '```');
  M := TScrollbackModel.Create(Snap);
  LBlk := M.BlockAt(0);
  CheckEqual(1, System.Length(LBlk.MermaidAffords), 'one afford');
  CheckTrue(TuiIsMermaidAffordRow(LBlk, LBlk.MermaidAffords[0].Row),
    'affordance row true');
  CheckFalse(TuiIsMermaidAffordRow(LBlk, 0), 'art row false');
  CheckFalse(TuiIsMermaidAffordRow(LBlk, 7), 'art last row false');
  CheckFalse(TuiIsMermaidAffordRow(LBlk, 9), 'beyond block false');
  CheckFalse(TuiIsMermaidAffordRow(LBlk, -1), 'negative false');
  { off → affordance 行消失 → 全 False }
  M.SetRenderMermaid(rmOff);
  LBlk := M.BlockAt(0);
  CheckEqual(0, System.Length(LBlk.MermaidAffords), 'off clears affords');
  CheckFalse(TuiIsMermaidAffordRow(LBlk, 7), 'off row false');
  CheckFalse(TuiIsMermaidAffordRow(LBlk, 0), 'off art false');
  { plain 块 → False }
  Snap := Default(TSessionSnapshot);
  M.Free;
  AddTextMsg(Snap, 'a2', mrAssistant, '普通文本');
  M := TScrollbackModel.Create(Snap);
  LBlk := M.BlockAt(0);
  CheckFalse(TuiIsMermaidAffordRow(LBlk, 0), 'plain block false');
  M.Free;
end;

{ K67：thinking 块标题——首个闭合 **粗体** 段提取（codex extract_first_bold
  锚）；无粗体/未闭合/空 → ''（调用方回退 'thinking'）；超长截断 }
procedure TestThinkHeader;
begin
  CheckEqual('Plan', StreamThinkHeader('**Plan** the approach'));
  CheckEqual('a', StreamThinkHeader('**a** then **b**'));
  CheckEqual('', StreamThinkHeader('no bold here'));
  CheckEqual('', StreamThinkHeader('unclosed **bold here'));
  CheckEqual('', StreamThinkHeader(''));
  CheckTrue(System.Length(StreamThinkHeader(
    '**' + System.StringOfChar('x', 60) + '** tail')) <= 48,
    'long header capped');
end;

{ K67：定稿投影 pkThinking part 同一标题规则（与流式尾一致 → 收束无缝） }
procedure TestThinkTitleFinalized;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LMsg: TMessage;
begin
  LMsg := Default(TMessage);
  LMsg.Id := 'a1';
  LMsg.Role := mrAssistant;
  SetLength(LMsg.Parts, 2);
  LMsg.Parts[0].Kind := pkThinking;
  LMsg.Parts[0].Text := '**Plan** step one';
  LMsg.Parts[1].Kind := pkText;
  LMsg.Parts[1].Text := 'final answer';
  SetLength(Snap.Messages, 1);
  Snap.Messages[0] := LMsg;

  M := TScrollbackModel.Create(Snap);
  try
    { K73：think↔text 种类切换分块——标题规则仍落首块（纯思考块） }
    CheckEqual(2, M.BlockCount, 'split think/text blocks');
    CheckEqual('Plan', M.BlockAt(0).Title, 'header extracted as title');

    { 无粗体 → 回退 'thinking' }
    LMsg.Parts[0].Text := 'plain reasoning';
    Snap.Messages[0] := LMsg;
    M.ProjectSnapshot(Snap);
    CheckEqual('thinking', M.BlockAt(0).Title, 'fallback title');
  finally
    M.Free;
  end;
end;

{ K68：定稿思考折叠头行——pkThinking 块（含粗体头 Title）>2 行默认折叠，
  摘要行 grok 式 '… Thought for X.Xs（Enter 展开）'（时长 = part DurationMs；
  0=未知回退 '… Thought'）；展开集命中 → 全量恢复无摘要 }
procedure TestThinkFoldHeader;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LMsg: TMessage;
  F: TScrollbackFoldOptions;
  ALines: array of TScrollbackViewLine;
  I, N: Integer;
  Joined: string;
begin
  LMsg := Default(TMessage);
  LMsg.Id := 'a1';
  LMsg.Role := mrAssistant;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkThinking;
  LMsg.Parts[0].Text := '**Plan**'#10'l1'#10'l2'#10'l3'#10'l4';
  LMsg.Parts[0].DurationMs := 4200;
  SetLength(Snap.Messages, 1);
  Snap.Messages[0] := LMsg;

  M := TScrollbackModel.Create(Snap);
  try
    F := Default(TScrollbackFoldOptions);
    SetLength(ALines, 64);
    N := M.ViewportLinesFold(0, 60, F, ALines, Default(TTextSelection));
    CheckTrue(N > 0, 'viewport produced');
    Joined := '';
    for I := 0 to N - 1 do
      Joined := Joined + String(ALines[I].Text) + #10;
    { 粗体头 Title 不豁免折叠（K67 隐患回归锚）；时长入摘要行 }
    CheckTrue(Pos('Thought for 4.2s', Joined) > 0,
      'folded summary shows duration');

    { 展开恢复：全量行，无摘要行 }
    F := Default(TScrollbackFoldOptions);
    SetLength(F.Expanded, 1);
    F.Expanded[0] := 0;
    N := M.ViewportLinesFold(0, 60, F, ALines, Default(TTextSelection));
    Joined := '';
    for I := 0 to N - 1 do
      Joined := Joined + String(ALines[I].Text) + #10;
    CheckTrue(Pos('Thought for', Joined) = 0, 'expanded drops summary');
    CheckTrue(Pos('l4', Joined) > 0, 'expanded shows all lines');
  finally
    M.Free;
  end;
end;

{ K68：无时长回退——DurationMs=0（旧存档）→ 摘要行无时长；流式尾块 =
  直播区豁免折叠（光标/最新内容恒可见，折叠只作用于定稿历史） }
procedure TestThinkFoldNoDuration;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LMsg: TMessage;
  F: TScrollbackFoldOptions;
  ALines: array of TScrollbackViewLine;
  I, N: Integer;
  Joined: string;
begin
  LMsg := Default(TMessage);
  LMsg.Id := 'a1';
  LMsg.Role := mrAssistant;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkThinking;
  LMsg.Parts[0].Text := 'l1'#10'l2'#10'l3'#10'l4';
  SetLength(Snap.Messages, 1);
  Snap.Messages[0] := LMsg;

  M := TScrollbackModel.Create(Snap);
  try
    F := Default(TScrollbackFoldOptions);
    SetLength(ALines, 64);
    N := M.ViewportLinesFold(0, 60, F, ALines, Default(TTextSelection));
    Joined := '';
    for I := 0 to N - 1 do
      Joined := Joined + String(ALines[I].Text) + #10;
    CheckTrue(Pos('… Thought（Enter 展开）', Joined) > 0,
      'no-duration fallback summary');

    { 混合消息（think + text）：K73 起分块——思考块折叠、答案居恒展开
      文本块（不吞正文语义保留：正文全可见） }
    LMsg.Parts[0].DurationMs := 4200;
    SetLength(LMsg.Parts, 2);
    LMsg.Parts[1].Kind := pkText;
    LMsg.Parts[1].Text := 'answer line';
    Snap.Messages[0] := LMsg;
    M.ProjectSnapshot(Snap);
    F := Default(TScrollbackFoldOptions);
    N := M.ViewportLinesFold(0, 60, F, ALines, Default(TTextSelection));
    Joined := '';
    for I := 0 to N - 1 do
      Joined := Joined + String(ALines[I].Text) + #10;
    CheckTrue(Pos('Thought for 4.2s', Joined) > 0,
      'pure think block folds with duration');
    CheckTrue(Pos('answer line', Joined) > 0, 'answer visible');

    { 流式尾块（多行纯思考）同样豁免折叠——K73 起定稿思考块会折叠出摘要，
      尾块豁免改由内容行全可见直证（4 行超限，若折则 t3/t4 被摘要替换） }
    M.SetStreamTail('t1'#10't2'#10't3'#10't4', '');
    M.ProjectSnapshot(Snap);
    F := Default(TScrollbackFoldOptions);
    N := M.ViewportLinesFold(0, 60, F, ALines, Default(TTextSelection));
    Joined := '';
    for I := 0 to N - 1 do
      Joined := Joined + String(ALines[I].Text) + #10;
    CheckTrue(Pos('t3', Joined) > 0, 'live tail exempt from fold');
    CheckTrue(Pos('t4', Joined) > 0, 'tail content visible');
  finally
    M.Free;
  end;
end;

{ K73：交错 think/text 定稿消息逐段分裂——think↔text 种类切换即新块
  （三家锚：grok ThinkingBlock / codex ReasoningSummaryCell / opencode
  reasoning 均逐窗独立成块）；纯思考块各带 ThinkMs 可折叠出各自摘要，
  答案居恒展开文本块（K68 不吞正文语义保留）；计数与投影一致 }
procedure TestK73InterleavedThinkBlocks;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LMsg: TMessage;
  F: TScrollbackFoldOptions;
  ALines: array of TScrollbackViewLine;
  I, N: Integer;
  Joined: string;
begin
  LMsg := Default(TMessage);
  LMsg.Id := 'a1';
  LMsg.Role := mrAssistant;
  SetLength(LMsg.Parts, 4);
  LMsg.Parts[0].Kind := pkThinking;
  LMsg.Parts[0].Text := 'w1 line';
  LMsg.Parts[0].DurationMs := 1000;
  LMsg.Parts[1].Kind := pkText;
  LMsg.Parts[1].Text := 'answer one';
  LMsg.Parts[2].Kind := pkThinking;
  LMsg.Parts[2].Text := 'w2 line';
  LMsg.Parts[2].DurationMs := 2000;
  LMsg.Parts[3].Kind := pkText;
  LMsg.Parts[3].Text := 'answer two';
  SetLength(Snap.Messages, 1);
  Snap.Messages[0] := LMsg;

  M := TScrollbackModel.Create(Snap);
  try
    { 种类切换即分块：think|text|think|text → 4 块 }
    CheckEqual(4, M.BlockCount, 'split at kind switches');
    CheckTrue(M.BlockAt(0).IsThink, 'block0 pure think');
    CheckEqual(1000, M.BlockAt(0).ThinkMs, 'block0 window ms');
    CheckFalse(M.BlockAt(1).IsThink, 'block1 text expanded');
    CheckTrue(M.BlockAt(2).IsThink, 'block2 pure think');
    CheckEqual(2000, M.BlockAt(2).ThinkMs, 'block2 window ms');
    CheckFalse(M.BlockAt(3).IsThink, 'block3 text expanded');
    CheckEqual(4, MessageBlockCount(LMsg), 'count matches projection');

    { 折叠视图：两窗各出摘要（长文本超限才折；此处单行不折叠，
      用展开断言验证正文全可见 + 无合并压扁） }
    F := Default(TScrollbackFoldOptions);
    SetLength(ALines, 64);
    N := M.ViewportLinesFold(0, 60, F, ALines, Default(TTextSelection));
    Joined := '';
    for I := 0 to N - 1 do
      Joined := Joined + String(ALines[I].Text) + #10;
    CheckTrue(Pos('answer one', Joined) > 0, 'answer one visible');
    CheckTrue(Pos('answer two', Joined) > 0, 'answer two visible');

    { 长思考段超 2 行 → 各自折叠出时长摘要（多窗可辨） }
    LMsg.Parts[0].Text := 'h'#10'l1'#10'l2'#10'l3'#10'l4';
    LMsg.Parts[2].Text := 'h'#10'm1'#10'm2'#10'm3'#10'm4';
    Snap.Messages[0] := LMsg;
    M.ProjectSnapshot(Snap);
    F := Default(TScrollbackFoldOptions);
    N := M.ViewportLinesFold(0, 60, F, ALines, Default(TTextSelection));
    Joined := '';
    for I := 0 to N - 1 do
      Joined := Joined + String(ALines[I].Text) + #10;
    CheckTrue(Pos('Thought for 1.0s', Joined) > 0, 'window1 summary');
    CheckTrue(Pos('Thought for 2.0s', Joined) > 0, 'window2 summary');
    CheckTrue(Pos('answer one', Joined) > 0, 'folded answer one kept');
    CheckTrue(Pos('answer two', Joined) > 0, 'folded answer two kept');
  finally
    M.Free;
  end;
end;

{ K126：WrapWidth 0/负值 fail-closed → 回落默认宽度 100（稳定性：外层
  resize 0 列或异常宽度不污染模型；视图正确回落且 WrapWidth 读值
  不为 0）。驱动 shipped 纯逻辑 SetWrapWidth/WrapWidth/RowCount。 }
procedure TestWrapZeroFallback;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddTextMsg(Snap, 'u1', mrUser, '一二三四五六七八九十一二三四五六七八九十');
  M := TScrollbackModel.Create(Snap);
  try
    CheckEqual(100, M.WrapWidth, 'default 100');
    CheckEqual(1, M.BlockAt(0).RowCount, 'default 1 row');
    M.SetWrapWidth(0);
    CheckEqual(100, M.WrapWidth, '0 clamp to 100');
    CheckEqual(1, M.BlockAt(0).RowCount, '0 fallback still 1 row');
    M.SetWrapWidth(-5);
    CheckEqual(100, M.WrapWidth, 'negative clamp to 100');
    CheckEqual(1, M.BlockAt(0).RowCount, 'negative still 1 row');
    M.SetWrapWidth(10);
    CheckEqual(10, M.WrapWidth, 'normal 10 keeps');
    CheckEqual(4, M.BlockAt(0).RowCount, '10 -> 4 rows');
    M.SetWrapWidth(10);
    CheckEqual(10, M.WrapWidth, 'idempotent no recompute');
  finally
    M.Free;
  end;
end;

{ L5 宽高分流结构锁：仅变高 → TuiSizeClassChanged 判宽未变 → 调用方跳过
  SetWrapWidth → 行数不动（宽变才重排）。驱动 shipped 判据 + 模型行数。 }
procedure TestHeightOnlyKeepsWrap;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LW, LH: Boolean;
begin
  AddTextMsg(Snap, 'u1', mrUser, '一二三四五六七八九十一二三四五六七八九十');
  M := TScrollbackModel.Create(Snap);
  try
    M.SetWrapWidth(10);
    CheckEqual(4, M.BlockAt(0).RowCount, '10 -> 4 rows baseline');
    CheckTrue(TuiSizeClassChanged(80, 80, 24, 40, LW, LH), 'size changed');
    CheckTrue((not LW) and LH, 'height-only keeps wrap');
    CheckEqual(4, M.BlockAt(0).RowCount, 'no rewrap on height-only');
    CheckTrue(TuiSizeClassChanged(80, 120, 24, 24, LW, LH), 'size changed');
    CheckTrue(LW and (not LH), 'width change rewraps');
    M.SetWrapWidth(20);
    CheckEqual(2, M.BlockAt(0).RowCount, '20 -> 2 rows after width change');
  finally
    M.Free;
  end;
end;

{ K66 流式尾块：SetStreamTail(AThink, AText) 非空 → 重投影追加"进行中
  assistant 块"——thinking 段 Title='thinking' 行在前、空行分隔、答案行
  '▌' 光标缀尾；增长同块替换；清空 → 恢复基线 }
procedure TestStreamTailProjection;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LBlk: TScrollbackBlock;
const
  Cursor = #$E2#$96#$8C;   { ▌ }
begin
  AddTextMsg(Snap, 'u1', mrUser, 'hi');
  M := TScrollbackModel.Create(Snap);
  try
    CheckEqual(1, M.BlockCount, 'baseline one block');

    { 纯文本尾（K65 语义保持） }
    M.SetStreamTail('', 'Hel');
    M.ProjectSnapshot(Snap);
    CheckEqual(2, M.BlockCount, 'stream tail adds block');
    LBlk := M.BlockAt(1);
    CheckTrue(LBlk.Kind = sbAgent, 'tail block is agent kind');
    CheckEqual('__stream__', LBlk.MessageId, 'tail block sentinel id');
    CheckEqual(1, System.Length(LBlk.Lines), 'single line for short tail');
    CheckEqual('Hel' + Cursor, LBlk.Lines[0].Chars, 'cursor glyph appended');
    CheckEqual('', LBlk.Title, 'no thinking title for text-only tail');

    { 纯 thinking 尾：Title='thinking' + 光标缀思考段尾 }
    M.SetStreamTail('pondering', '');
    M.ProjectSnapshot(Snap);
    CheckEqual(2, M.BlockCount, 'thinking-only tail adds block');
    LBlk := M.BlockAt(1);
    CheckEqual('thinking', LBlk.Title, 'thinking title set');
    CheckEqual('pondering' + Cursor, LBlk.Lines[0].Chars,
      'cursor after thinking segment');

    { think+text 混合：think 行在前、空行分隔、答案行光标缀尾 }
    M.SetStreamTail('pondering', 'Answer');
    M.ProjectSnapshot(Snap);
    CheckEqual(2, M.BlockCount, 'still one tail block');
    LBlk := M.BlockAt(1);
    CheckEqual('thinking', LBlk.Title, 'title persists with answer present');
    CheckEqual('pondering', LBlk.Lines[0].Chars, 'think line first');
    CheckEqual('', LBlk.Lines[1].Chars, 'blank separator line');
    CheckEqual('Answer' + Cursor, LBlk.Lines[2].Chars,
      'answer line cursor-terminated');

    { K67：粗体头 → 尾块标题提取（与定稿同规则） }
    M.SetStreamTail('**Planning approach** pondering', 'Answer');
    M.ProjectSnapshot(Snap);
    CheckEqual('Planning approach', M.BlockAt(1).Title,
      'bold header extracted as tail title');

    { 追加增长（同块替换，不叠块） }
    M.SetStreamTail('', 'Hello world');
    M.ProjectSnapshot(Snap);
    CheckEqual(2, M.BlockCount, 'still one tail block');
    CheckEqual('Hello world' + Cursor, M.BlockAt(1).Lines[0].Chars,
      'tail updated');

    { 清空 → 恢复基线 }
    M.SetStreamTail('', '');
    M.ProjectSnapshot(Snap);
    CheckEqual(1, M.BlockCount, 'cleared restores baseline');
  finally
    M.Free;
  end;
end;

{ B18：状态字形全矩阵（unknown 回 '?' 沿用旧观感，见实现注释）；
  t18a 单源：经 projection.StatusGlyph/StatusIsChanged（compat 仅一版转发） }
procedure TestStatusGlyphMatrix;
begin
  CheckTrue(StatusGlyph('none') = ' ', 'none blank');
  CheckTrue(StatusGlyph('new') = '?', 'new ask');
  CheckTrue(StatusGlyph('modified') = 'M', 'modified');
  CheckTrue(StatusGlyph('deleted') = 'D', 'deleted');
  CheckTrue(StatusGlyph('renamed') = 'R', 'renamed');
  CheckTrue(StatusGlyph('typechange') = 'T', 'typechange');
  CheckTrue(StatusGlyph('conflicted') = 'U', 'conflicted');
  CheckTrue(StatusGlyph('ignored') = '!', 'ignored');
  CheckTrue(StatusGlyph('bogus') = '?', 'unknown fallback');
  CheckFalse(StatusIsChanged('none'), 'none calm');
  CheckFalse(StatusIsChanged('new'), 'new not changed');
  CheckFalse(StatusIsChanged('ignored'), 'ignored not changed');
  CheckFalse(StatusIsChanged('bogus'), 'unknown not changed');
  CheckTrue(StatusIsChanged('modified'), 'modified changed');
  CheckTrue(StatusIsChanged('deleted'), 'deleted changed');
  CheckTrue(StatusIsChanged('renamed'), 'renamed changed');
  CheckTrue(StatusIsChanged('typechange'), 'typechange changed');
  CheckTrue(StatusIsChanged('conflicted'), 'conflicted changed');
end;

{ U7 checkpoint：冻结稳定前缀只重渲 tail + 越界钳制 }
procedure TestCheckpointTail;
var
  First, Count: Integer;
begin
  ScrollbackCheckpointTail(70, 100, First, Count);
  CheckEqual(70, First, 'tail first at stable boundary');
  CheckEqual(30, Count, 'tail count remainder');
  ScrollbackCheckpointTail(200, 100, First, Count);
  CheckEqual(100, First, 'over-stable clamps to total');
  CheckEqual(0, Count, 'clamped tail empty');
  ScrollbackCheckpointTail(-5, 100, First, Count);
  CheckEqual(0, First, 'negative stable clamps 0');
  CheckEqual(100, Count, 'negative stable full tail');
  ScrollbackCheckpointTail(0, 0, First, Count);
  CheckEqual(0, First, 'empty total first 0');
  CheckEqual(0, Count, 'empty total count 0');
  CheckTrue(ScrollbackCheckpointIsFrozen(70, 100, 7, 7), 'same gen frozen');
  CheckFalse(ScrollbackCheckpointIsFrozen(70, 100, 7, 8), 'gen drift unfrozen');
  CheckFalse(ScrollbackCheckpointIsFrozen(200, 100, 7, 7), 'over-boundary unfrozen');
end;

{ M-P2S 留存窗（R-standalone M；默认不限零行为变化；>0 只留尾部 N 块；
  真源不动，窗外即忘，恢复走会话真源重建） }
procedure TestRetainWindowOffByDefault;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddTextMsg(Snap, 'u1', mrUser, 'a');
  AddTextMsg(Snap, 'a1', mrAssistant, 'b');
  M := TScrollbackModel.Create(Snap);
  try
    CheckFalse(M.IsRetaining, 'default off');
    CheckEqual(0, M.RetainBlocks, 'default zero');
    CheckEqual(Int64(0), M.RetainedDropped, 'nothing dropped');
    CheckEqual(2, M.BlockCount, 'both blocks kept');
  finally
    M.Free;
  end;
end;

procedure TestRetainWindowKeepsTail;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddTextMsg(Snap, 'u1', mrUser, 'a');
  AddTextMsg(Snap, 'a1', mrAssistant, 'b');
  AddTextMsg(Snap, 'u2', mrUser, 'c');
  AddTextMsg(Snap, 'a2', mrAssistant, 'd');
  M := TScrollbackModel.Create;
  try
    M.SetRetainBlocks(2);
    CheckTrue(M.IsRetaining, 'window armed');
    M.ProjectSnapshot(Snap);
    CheckEqual(2, M.BlockCount, 'tail two kept');
    CheckEqual(Int64(2), M.RetainedDropped, 'two dropped');
    CheckEqual('u2', M.BlockAt(0).MessageId, 'head is third');
    CheckEqual('a2', M.BlockAt(1).MessageId, 'tail is fourth');
  finally
    M.Free;
  end;
end;

procedure TestRetainWindowNegativeIsZero;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  AddTextMsg(Snap, 'u1', mrUser, 'a');
  M := TScrollbackModel.Create(Snap);
  try
    M.SetRetainBlocks(-5);
    CheckFalse(M.IsRetaining, 'negative is off');
    CheckEqual(1, M.BlockCount, 'kept');
  finally
    M.Free;
  end;
end;

procedure TestRetainWindowViewportClamped;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  V: array of TScrollbackViewLine;
  N: Integer;
begin
  AddTextMsg(Snap, 'u1', mrUser, 'l1'#10'l2');
  AddTextMsg(Snap, 'a1', mrAssistant, 'l3'#10'l4');
  AddTextMsg(Snap, 'u2', mrUser, 'l5');
  M := TScrollbackModel.Create;
  try
    M.SetRetainBlocks(1);
    M.ProjectSnapshot(Snap);
    CheckEqual(1, M.BlockCount, 'one block');
    SetLength(V, 40);
    N := M.ViewportLinesFold(0, 40,
      Default(TScrollbackFoldOptions), V, Default(TTextSelection));
    CheckTrue(N > 0, 'viewport renders retained tail');
    N := M.ViewportLinesFold(M.TotalRows + 100, 40,
      Default(TScrollbackFoldOptions), V, Default(TTextSelection));
    CheckEqual(0, N, 'out-of-range still clips');
  finally
    M.Free;
  end;
end;

{ B-wire 视口裁剪接入：完全越界 row0 → 0 行；checkpoint 接入点：
  增量 tail 重建后行数与全量一致 }
procedure TestViewportClipOutOfRange;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  V: array of TScrollbackViewLine;
  N: Integer;
begin
  AddTextMsg(Snap, 'u1', mrUser, 'l1'#10'l2'#10'l3');
  M := TScrollbackModel.Create(Snap);
  try
    SetLength(V, 40);
    N := M.ViewportLinesFold(M.TotalRows + 100, 40,
      Default(TScrollbackFoldOptions), V, Default(TTextSelection));
    CheckEqual(0, N, 'out-of-range row0 clips to zero rows');
  finally
    M.Free;
  end;
end;

procedure TestCheckpointIncrementalTail;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LFull: Int64;
begin
  AddTextMsg(Snap, 'u1', mrUser, 'l1');
  AddTextMsg(Snap, 'a1', mrAssistant, 'r1');
  M := TScrollbackModel.Create(Snap);
  try
    LFull := M.TotalRows;
    CheckTrue(LFull > 0, 'baseline rows');
    AddTextMsg(Snap, 'u2', mrUser, 'l2');
    M.ProjectSnapshot(Snap);
    CheckTrue(M.TotalRows > LFull, 'incremental tail grows rows');
    CheckEqual(3, M.BlockCount, 'tail blocks appended');
  finally
    M.Free;
  end;
end;

{ P2-169：块出生毫秒 → 300ms fade 口径 + 增量/全量重建保留 + 换会话不淡入 }
procedure TestBlockFade;
var
  Snap, Snap2: TSessionSnapshot;
  M: TScrollbackModel;
begin
  Snap.Id := 's1';
  AddTextMsg(Snap, 'u1', mrUser, 'hello');
  AddTextMsg(Snap, 'a1', mrAssistant, 'world');
  M := TScrollbackModel.Create;
  try
    M.SetNowMs(1000);
    M.ProjectSnapshot(Snap);
    { 首帧载入历史：整屏淡入是噪音，出生戳 -1 不淡入。 }
    CheckEqual(Int64(-1), M.BlockAt(0).BornMs, 'loaded history no birth');
    CheckEqual(Byte(0), M.BlockFade255(0), 'loaded history no fade');
    CheckFalse(M.HasFadingBlocks, 'no fading after load');
    CheckEqual(Int64(1000), M.NowMs, 'clock wired');

    { 新消息：出生 = 当前时钟；age 0 → 1，150ms → ≈128，300ms → 0。 }
    AddTextMsg(Snap, 'u2', mrUser, 'fresh');
    M.SetNowMs(1100);
    M.ProjectSnapshot(Snap);
    CheckEqual(Int64(-1), M.BlockAt(0).BornMs, 'old block keeps no birth');
    CheckEqual(Int64(1100), M.BlockAt(2).BornMs, 'new block stamped');
    CheckEqual(Byte(1), M.BlockFade255(2), 'age 0 = nearly transparent');
    CheckTrue(M.HasFadingBlocks, 'fade active');
    M.SetNowMs(1250);
    CheckEqual(Byte(128), M.BlockFade255(2), '150ms halfway');
    M.SetNowMs(1400);
    CheckEqual(Byte(0), M.BlockFade255(2), '300ms fully opaque');
    CheckFalse(M.HasFadingBlocks, 'fade window closed');

    { 全量重建（换宽触发）保留既有出生戳。 }
    M.SetNowMs(1200);
    AddTextMsg(Snap, 'a2', mrAssistant, 'more');
    M.ProjectSnapshot(Snap);
    M.SetWrapWidth(40);
    M.ProjectSnapshot(Snap);
    CheckEqual(Int64(1100), M.BlockAt(2).BornMs, 'wrap rebuild keeps birth');
    CheckEqual(Int64(1200), M.BlockAt(3).BornMs, 'later block stamped once');

    { 流尾块出生跨重建保留。 }
    M.SetStreamTail('think', 'tail');
    M.SetNowMs(1500);
    M.ProjectSnapshot(Snap);
    CheckEqual(Int64(1500), M.BlockAt(M.BlockCount - 1).BornMs,
      'stream block born once');
    M.SetNowMs(1600);
    M.ProjectSnapshot(Snap);
    CheckEqual(Int64(1500), M.BlockAt(M.BlockCount - 1).BornMs,
      'stream birth preserved');

    { 关闭动效：不淡入（模型门；流尾块 age 100ms 本应仍在窗内）。 }
    CheckTrue(M.BlockFade255(M.BlockCount - 1) > 0, 'stream fading pre-off');
    M.SetFadeEnabled(False);
    CheckEqual(Byte(0), M.BlockFade255(M.BlockCount - 1), 'fade disabled');
    CheckFalse(M.HasFadingBlocks, 'fade disabled no demand');
    M.SetFadeEnabled(True);

    { 换会话：历史整屏不淡入（出生戳不盖）。 }
    Snap2.Id := 's2';
    AddTextMsg(Snap2, 'x1', mrUser, 'other');
    M.SetNowMs(2000);
    M.ProjectSnapshot(Snap2);
    CheckEqual(Int64(-1), M.BlockAt(0).BornMs, 'session switch no birth');
    CheckEqual(Byte(0), M.BlockFade255(0), 'session switch no fade');
    CheckFalse(M.HasFadingBlocks, 'session switch no demand');
  finally
    M.Free;
  end;
end;

{ 长期机制第 7 轮（R-B14）：WriteFile 工具结果必须让真人看到「写了什么」。
  真 tmux realuse-r7-screen.txt：79 字节 Pascal 程序屏上零内容，只有
  `written 79 bytes`，且 summary 与 body 重复同一句。工具 input 已有
  content（ToolInputStr 可读），投影层却没渲染 = 缺口。 }
procedure TestWriteFileResultShowsContent;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  LJoined: string;
  I, K: Integer;
begin
  Snap := Default(TSessionSnapshot);
  AddToolUse(Snap, 'a1', 'c-1', 'WriteFile',
    '{"path":"hello.pas","content":"program hello;\nbegin\n  WriteLn(''hi'');\nend.\n"}');
  AddToolResult(Snap, 't1', 'c-1', True, trbText, '', 'written 79 bytes', '');
  M := TScrollbackModel.Create(Snap);
  try
    LJoined := '';
    for I := 0 to M.BlockCount - 1 do
      if M.BlockAt(I).Kind = sbToolResult then
        for K := 0 to System.Length(M.BlockAt(I).Lines) - 1 do
          LJoined := LJoined + M.BlockAt(I).Lines[K].Chars + #10;
    CheckTrue(Pos('program hello', LJoined) > 0,
      'write content visible in tool result: ' + LJoined);
    CheckTrue(Pos('WriteLn', LJoined) > 0, 'write content second line visible');
    CheckTrue(Pos('written 79 bytes', LJoined) = 0,
      'no duplicated byte summary in body');
    CheckTrue(Pos('hello.pas', M.BlockAt(1).Lines[0].Chars) > 0,
      'summary keeps path');
  finally
    M.Free;
  end;
  { R-B31：单行写的摘要必须是 `1 line`，不是 `1 lines`（真 tmux 实测）。 }
  Snap := Default(TSessionSnapshot);
  AddToolUse(Snap, 'a1', 'c-1', 'WriteFile',
    '{"path":"one.txt","content":"OK"}');
  AddToolResult(Snap, 't1', 'c-1', True, trbText, '', 'written 2 bytes', '');
  M := TScrollbackModel.Create(Snap);
  try
    CheckTrue(Pos('· 1 line', M.BlockAt(1).Lines[0].Chars) > 0,
      'singular line summary: ' + M.BlockAt(1).Lines[0].Chars);
    CheckTrue(Pos('1 lines', M.BlockAt(1).Lines[0].Chars) = 0,
      'no plural 1 lines');
  finally
    M.Free;
  end;
end;

{ 长期机制第 8 轮（R-B15）：Exec 失败动作必须按原因分类。
  真 tmux realuse-r8-screen.txt：full-access 已设，`echo x && pwd` 仍被
  `command chain not allowed` 拒，banner 却让「set permission.profile=
  full-access」= 让用户设已设的东西（死循环）。chain/allowlist/denylist
  各有可照做的解法，不能落到通用 PermissionDenied 分支。 }
procedure TestExecFailureActionByReason;
var
  S: string;
begin
  { 1) 命令链 → 拆成单条；绝不能指 profile（已设也无效）。 }
  S := TuiToolFailureActionOf(
    '[Authorizing] PermissionDenied tool=Exec class=Exec: ' +
    'command chain not allowed: echo x && pwd');
  CheckTrue(Pos('one command', S) > 0, 'chain -> one command: ' + S);
  CheckTrue(Pos('permission.profile', S) = 0, 'chain NOT profile: ' + S);
  { 2) 不在白名单 → 指向 tools.exec_allowlist（或 --allow exec）。 }
  S := TuiToolFailureActionOf(
    '[Authorizing] PermissionDenied tool=Exec class=Exec: ' +
    'command not in allowlist: make');
  CheckTrue(Pos('exec_allowlist', S) > 0, 'allowlist -> exec_allowlist: ' + S);
  CheckTrue(Pos('permission.profile', S) = 0, 'allowlist NOT profile: ' + S);
  { 3) denylist → 明确拒绝，不能让用户以为加白名单可解。 }
  S := TuiToolFailureActionOf(
    '[Authorizing] PermissionDenied tool=Exec class=Exec: ' +
    'command in denylist: rm');
  CheckTrue(Pos('denied', S) > 0, 'denylist -> denied: ' + S);
  CheckTrue(Pos('exec_allowlist', S) = 0, 'denylist NOT allowlist: ' + S);
  { 4) 负控：普通权限拒（Write not trusted）仍指 profile。 }
  S := TuiToolFailureActionOf(
    '[Authorizing] PermissionDenied tool=WriteFile class=Write: not trusted');
  CheckTrue(Pos('permission.profile', S) > 0,
    'plain denial still profile: ' + S);
  { 5) R-B31：用户在确认盒主动拒绝（full-access 下 git 风险门同样会问）
    → 指向重新运行并批准，不能指已设的 permission.profile。 }
  S := TuiToolFailureActionOf('[Authorizing] user denied: Exec');
  CheckTrue(Pos('confirmation', S) > 0, 'user denied -> confirmation: ' + S);
  CheckTrue(Pos('permission.profile', S) = 0,
    'user denied NOT profile: ' + S);
  { 6) R-B32：workspace 写白名单拒绝 → 指 tools.write_allowlist，
    不能让用户改用 full-access 绕过自己的收窄。 }
  S := TuiToolFailureActionOf(
    '[Authorizing] PermissionDenied tool=WriteFile class=Write: ' +
    'path outside write_allowlist: blocked/bad.txt');
  CheckTrue(Pos('write_allowlist', S) > 0, 'allowlist -> write_allowlist: ' + S);
  CheckTrue(Pos('permission.profile', S) = 0,
    'write allowlist NOT profile: ' + S);
end;

{ R-B29：thinking 预览首行 '··· ' 前缀（4 显示列）必须从首段换行预算
  扣掉；否则首段末尾 4 字符被前缀挤出可见区、续行又从 +4 处开始。 }
procedure TestThinkFirstLineWrapKeepsText;
var
  M: TScrollbackModel;
  Snap: TSessionSnapshot;
  LMsg: TMessage;
  Line, Joined: string;
  V: array[0..19] of TScrollbackViewLine;
  N, I: Integer;
  Fold: TScrollbackFoldOptions;
begin
  Line := StringOfChar('a', 200) + 'END-MARKER';
  Snap := Default(TSessionSnapshot);
  SetLength(Snap.Messages, 1);
  LMsg := Default(TMessage);
  LMsg.Id := 'th1';
  LMsg.Role := mrAssistant;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkThinking;
  LMsg.Parts[0].Text := Line;
  LMsg.Parts[0].DurationMs := 500;
  Snap.Messages[0] := LMsg;
  M := TScrollbackModel.Create(Snap);
  M.SetWrapWidth(120);
  Fold := Default(TScrollbackFoldOptions);
  SetLength(Fold.Expanded, 1);
  Fold.Expanded[0] := 0;
  N := M.ViewportLinesFold(0, 20, Fold, V, Default(TTextSelection));
  CheckTrue(N >= 2, 'long thinking wraps to 2+ rows');
  CheckEqual(116, System.Length(V[0].Text) - System.Length('··· '),
    'first segment takes 116 text columns');
  CheckEqual('··· ' + System.Copy(Line, 1, 116), V[0].Text,
    'first segment exact');
  CheckTrue(System.Length(V[1].Text) > 0, 'continuation exists');
  CheckEqual(System.Copy(Line, 117, System.Length(V[1].Text)), V[1].Text,
    'continuation starts at char 117 (no skipped chars)');
  Joined := System.Copy(V[0].Text, System.Length('··· ') + 1,
    System.Length(V[0].Text));
  for I := 1 to N - 1 do
    Joined := Joined + V[I].Text;
  CheckEqual(Line, Joined, 'all segments cover the line');
  M.Free;
end;

begin
  T := TTestSuite.Create('code888 tui scrollback (M13 S12)');
  T.Test('projection kinds (M13 S4)', @TestProjectionKinds);
  T.Test('image blocks (K23)', @TestImageBlocks);
  T.Test('assistant toolcall split (M13 S4)', @TestAssistantToolCallSplit);
  T.Test('tool pair read summary (D5)', @TestToolPairReadSummary);
  T.Test('tool unpaired fallback (D5)', @TestToolUnpairedFallback);
  T.Test('tool exec fail summary (D5)', @TestToolExecFailSummary);
  T.Test('tool listdir json (D5)', @TestToolListDirJson);
  T.Test('tool empty json summary only (D5)', @TestToolEmptyJsonSummaryOnly);
  T.Test('tool gitstatus json (D5)', @TestToolGitStatusJson);
  T.Test('tool gitdiff json (D5)', @TestToolGitDiffJson);
  T.Test('tool todo checklist (D5)', @TestToolTodoChecklist);
  T.Test('tool unknown name (D5)', @TestToolUnknownName);
  T.Test('wrap row count (M13 S4)', @TestWrapRowCount);
  T.Test('height-only keeps wrap (L5)', @TestHeightOnlyKeepsWrap);
  T.Test('empty cases (M13 S4)', @TestEmptyCases);
  T.Test('viewport huge 100k (M13 S4)', @TestViewportHuge);
  T.Test('ansi tool output (M13 S4)', @TestAnsiToolOutput);
  T.Test('append lines (M13 S4)', @TestAppendLines);
  T.Test('fold tool result (M13 S12)', @TestFoldToolResult);
  T.Test('fold group (M13 S12)', @TestFoldGroup);
  T.Test('sticky header (M13 S12)', @TestSticky);
  T.Test('sticky equiv deterministic (G23)', @TestG23StickyEquiv);
  T.Test('display opts defaults (G23)', @TestG23DisplayOpts);
  T.Test('flow decoration (M13 S14b)', @TestFlowDecoration);
  T.Test('mermaid projection (K24)', @TestMermaidProjection);
  T.Test('mermaid affordance hit (K37)', @TestMermaidAffordanceHit);
  T.Test('mermaid setting api (K38)', @TestMermaidSettingApi);
  T.Test('mermaid setting projection (K38)', @TestMermaidSettingProjection);
  T.Test('mermaid afford row (K39)', @TestMermaidIsAffordRow);
  T.Test('mermaid fold projection (K47)', @TestMermaidFoldProjection);
  T.Test('stream tail projection (K66)', @TestStreamTailProjection);
  T.Test('think header extraction (k67)', @TestThinkHeader);
  T.Test('think title finalized (k67)', @TestThinkTitleFinalized);
  T.Test('think fold header (k68)', @TestThinkFoldHeader);
  T.Test('think fold no duration (k68)', @TestThinkFoldNoDuration);
  T.Test('k73 interleaved think blocks', @TestK73InterleavedThinkBlocks);
  T.Test('wrap zero fallback (K126)', @TestWrapZeroFallback);
  T.Test('status glyph matrix (B18)', @TestStatusGlyphMatrix);
  T.Test('checkpoint tail/frozen (U7)', @TestCheckpointTail);
  T.Test('viewport clip out-of-range (B-wire)', @TestViewportClipOutOfRange);
  T.Test('retain window off by default (M-P2S)', @TestRetainWindowOffByDefault);
  T.Test('retain window keeps tail (M-P2S)', @TestRetainWindowKeepsTail);
  T.Test('retain window negative is zero (M-P2S)', @TestRetainWindowNegativeIsZero);
  T.Test('retain window viewport clamped (M-P2S)', @TestRetainWindowViewportClamped);
  T.Test('checkpoint incremental tail (B-wire)', @TestCheckpointIncrementalTail);
  T.Test('block fade 300ms + birth (P2-169)', @TestBlockFade);
  T.Test('RB6 tool failure has next action', @TestToolFailureHasAction);
  T.Test('RB29 think first-line wrap keeps text', @TestThinkFirstLineWrapKeepsText);
  T.Test('RB14 write result shows content', @TestWriteFileResultShowsContent);
  T.Test('RB15 exec failure action by reason', @TestExecFailureActionByReason);

  if not T.Run then
    Halt(1);
end.
