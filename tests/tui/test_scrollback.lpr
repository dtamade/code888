program test_scrollback;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.tui.style,
  nextpas.core.tui.ansi.parse,
  code888.protocol,
  code888.session,
  code888.tui.scrollback,
  code888.tui.selection;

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
  CheckEqual(2, M.BlockAt(0).RowCount, '\\r folded, no extra rows');
  CheckTrue(M.BlockAt(0).Lines[0].Chars = 'red', 'sgr stripped');
  CheckTrue(M.BlockAt(0).Lines[1].Chars = 'progress 99%', '\\r overwrite');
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
  { thinking 块折叠：前 2 行（··· deep / reason）+ 摘要 '… 1 more' }
  CheckTrue(Pos('··· deep', V[0].Text) > 0, 'thinking head decorated');
  CheckTrue(V[0].LogicalLine = 0, 'thinking head logical 0');
  CheckEqual(1, V[1].LogicalLine, 'thinking second line kept');
  CheckEqual(-1, V[2].LogicalLine, 'thinking summary synthetic');
  CheckTrue(Pos('1 more', V[2].Text) > 0, 'thinking summary text');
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
  CheckEqual(9, N, '8 rows + summary');
  CheckTrue(Pos('more', V[8].Text) > 0, 'summary row');
  { 展开：全 10 行 }
  SetLength(F.Expanded, 1);
  F.Expanded[0] := 0;
  N := M.ViewportLinesFold(0, 40, F, V, Default(TTextSelection));
  CheckEqual(10, N, 'expanded full rows');
  M.Free;
  { 阈值配置：0 = 禁用 }
  Snap := Default(TSessionSnapshot);
  AddToolMsg(Snap, 't2', True, 'line1'#10'line2'#10'line3'#10'line4'#10'line5'#10 +
    'line6'#10'line7'#10'line8'#10'line9'#10'line10', '');
  M := TScrollbackModel.Create(Snap);
  F := Default(TScrollbackFoldOptions);
  N := M.ViewportLinesFold(0, 40, F, V, Default(TTextSelection));
  CheckEqual(10, N, 'disabled by ToolResultRows=0');
  LText := V[9].Text;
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
  CheckEqual(11, N, '10 blocks + 1 merged summary');
  CheckTrue(Pos('more', V[10].Text) > 0, 'merged summary row');
  CheckTrue(Pos('2 more', V[10].Text) > 0, 'summary counts 2 remaining');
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

begin
  T := TTestSuite.Create('code888 tui scrollback (M13 S12)');
  T.Test('projection kinds (M13 S4)', @TestProjectionKinds);
  T.Test('assistant toolcall split (M13 S4)', @TestAssistantToolCallSplit);
  T.Test('wrap row count (M13 S4)', @TestWrapRowCount);
  T.Test('empty cases (M13 S4)', @TestEmptyCases);
  T.Test('viewport huge 100k (M13 S4)', @TestViewportHuge);
  T.Test('ansi tool output (M13 S4)', @TestAnsiToolOutput);
  T.Test('append lines (M13 S4)', @TestAppendLines);
  T.Test('fold tool result (M13 S12)', @TestFoldToolResult);
  T.Test('fold group (M13 S12)', @TestFoldGroup);
  T.Test('sticky header (M13 S12)', @TestSticky);
  T.Test('flow decoration (M13 S14b)', @TestFlowDecoration);

  if not T.Run then
    Halt(1);
end.
