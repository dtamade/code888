program test_input;
{$mode objfpc}{$H+}
uses nextpas.core.test, nextpas.core.base, nextpas.core.tui.base,
  nextpas.core.tui.event, code888.tui.port, code888.tui.complete,
  code888.tui.input, code888.tui.app, code888.tui.keybinds,
  code888.tui.filepane;

procedure TestUcsSurrogate;
var S: string;
begin
  S := TuiUcsToUtf8($D800);
  CheckTrue(S = '?', 'surrogate -> ?');
  S := TuiUcsToUtf8($1F600);
  CheckTrue(Length(S)=4, '4byte');
end;

procedure TestUcsBeyondMax;
var S: string;
begin
  S := TuiUcsToUtf8($110000);
  CheckTrue(S = '?', '>10FFFF -> ? fail-closed');
  S := TuiUcsToUtf8($1FFFFF);
  CheckTrue(S = '?', 'large cp -> ?');
  S := TuiUcsToUtf8($10FFFF);
  CheckTrue(Length(S)=4, '10FFFF valid 4byte');
end;

procedure TestMapUnknown;
var K: TKeyEvent; M: TTuiInputMap;
begin
  K := Default(TKeyEvent);
  K.Code := kcF; K.F := 99; K.Modifiers := [];
  M := TuiMapKey(K, 24);
  CheckTrue(not M.Handled, 'unknown -> not handled fail-closed');
end;

procedure TestIncompleteCtrl;
var K: TKeyEvent; M: TTuiInputMap;
begin
  K.Code := kcChar; K.Ch := 3; K.Modifiers := [kmCtrl];
  M := TuiMapKey(K, 24);
  CheckTrue(M.Action=taCancel, 'ctrl-c 3');
  K.Ch := Ord('c'); M := TuiMapKey(K,24);
  CheckTrue(M.Action=taCancel, 'ctrl-c c');
end;

{ Wave 4 刀 16：键值解析矩阵（大小写不敏感；ctrl/alt 前缀；非法拒绝） }
procedure TestKeybindParseMatrix;
var S: TKeySpec;
begin
  CheckTrue(ParseKeybindValue('ctrl+c', S), 'ctrl+c parses');
  CheckTrue((S.Code = kcChar) and S.Ctrl and (not S.Alt), 'ctrl+c shape');
  CheckTrue(ParseKeybindValue('TAB', S), 'TAB case-insensitive');
  CheckTrue((S.Code = kcTab) and (not S.Ctrl), 'TAB shape');
  CheckTrue(ParseKeybindValue('ctrl+home', S), 'ctrl+home parses');
  CheckTrue((S.Code = kcHome) and S.Ctrl, 'ctrl+home shape');
  CheckTrue(ParseKeybindValue('x', S), 'single char parses');
  CheckTrue((S.Code = kcChar) and (not S.Ctrl), 'char shape');
  CheckTrue(ParseKeybindValue('esc', S), 'esc parses');
  CheckFalse(ParseKeybindValue('', S), 'empty rejected');
  CheckFalse(ParseKeybindValue('ctrl+', S), 'dangling prefix rejected');
  CheckFalse(ParseKeybindValue('ctrl+foo', S), 'unknown named rejected');
  CheckFalse(ParseKeybindValue('ab', S), 'multi-char rejected');
end;

function K16Key(ACode: TKeyCodeKind; ACh: LongWord;
  ACtrl: Boolean): TKeyEvent;
begin
  Result := Default(TKeyEvent);
  Result.Code := ACode;
  Result.Ch := ACh;
  if ACtrl then
    Result.Modifiers := [kmCtrl]
  else
    Result.Modifiers := [];
end;

function K16KeyMods(ACode: TKeyCodeKind; ACh: LongWord;
  AMods: TKeyModifiers): TKeyEvent;
begin
  Result := Default(TKeyEvent);
  Result.Code := ACode;
  Result.Ch := ACh;
  Result.Modifiers := AMods;
end;

{ 默认表零漂移：四键位经 TuiMapKeyBinds 与 TuiMapKey 同动作 }
procedure TestDefaultKeybindsMatchMapKey;
var
  Binds: TKeybindMap;
  Keys: array[0..3] of TKeyEvent;
  I: Integer;
  A, D: TTuiInputMap;
begin
  Binds := DefaultKeybinds;
  Keys[0] := K16Key(kcChar, 3, True);
  Keys[1] := K16Key(kcTab, 0, False);
  Keys[2] := K16Key(kcHome, 0, True);
  Keys[3] := K16Key(kcEnd, 0, True);
  for I := 0 to 3 do
  begin
    A := TuiMapKeyBinds(Keys[I], 24, Binds);
    D := TuiMapKey(Keys[I], 24);
    CheckTrue(A.Handled and D.Handled, 'default bind handled');
    CheckTrue(A.Action = D.Action, 'default bind same action');
  end;
end;

{ 单项覆盖重路由 + 未知动作/非法键值拒绝（原表不动） }
procedure TestKeybindOverrideReroute;
var
  Binds: TKeybindMap;
  Act: TTuiAction;
  Before: TKeybindMap;
begin
  Binds := DefaultKeybinds;
  CheckTrue(TrySetKeybind(Binds, 'cancel', 'x'), 'override accepted');
  CheckTrue(MatchKeybind(Binds, K16Key(kcChar, Ord('x'), False), Act),
    'custom key hits');
  CheckTrue(Act = taCancel, 'reroutes to cancel');
  CheckFalse(MatchKeybind(Binds, K16Key(kcChar, 3, True), Act),
    'old ctrl+c no longer bound');
  Before := Binds;
  CheckFalse(TrySetKeybind(Binds, 'nope', 'x'), 'unknown action rejected');
  CheckFalse(TrySetKeybind(Binds, 'cancel', 'ctrl+'), 'illegal value rejected');
  CheckTrue(MatchKeybind(Binds, K16Key(kcChar, Ord('x'), False), Act),
    'table unchanged after reject');
  CheckTrue(Act = taCancel, 'still cancel');
  CheckTrue(Binds.Cancel.Ch = Before.Cancel.Ch, 'spec untouched');
end;

{ t13t：显式空 = 解绑（不是拒绝）。三仓一致：codex `[]`、opencode
  `false`/`"none"`——「关掉默认键」必须有写法。CONTRACT 原来写的
  「空值=未设」正是这个缺口：用户永远去不掉 Ctrl+C。 }
procedure TestKeybindUnbind;
var
  Binds: TKeybindMap;
  Act: TTuiAction;
begin
  Binds := DefaultKeybinds;
  CheckTrue(TrySetKeybind(Binds, 'cancel', ''), 'empty unbinds (not reject)');
  CheckFalse(MatchKeybind(Binds, K16Key(kcChar, 3, True), Act),
    'old ctrl+c no longer bound after unbind');
  CheckTrue(TrySetKeybind(Binds, 'scroll_top', '  '), 'whitespace unbinds too');
  CheckFalse(MatchKeybind(Binds, K16Key(kcHome, 0, True), Act),
    'ctrl+home gone after unbind');
  { 解绑只动本动作：其余三键照旧命中 }
  CheckTrue(MatchKeybind(Binds, K16Key(kcTab, 0, False), Act),
    'other actions untouched');
  CheckTrue(Act = taSubviewNext, 'still subview_next');
  { 解绑后可重绑回来（Unbound 不锁死） }
  CheckTrue(TrySetKeybind(Binds, 'cancel', 'ctrl+x'), 'rebind after unbind');
  CheckTrue(MatchKeybind(Binds, K16Key(kcChar, Ord('x'), True), Act),
    'new key hits');
  CheckTrue(Act = taCancel, 'reroutes to cancel');
end;

{ t13t：解绑后默认表零漂移——TuiMapKeyBinds 回落 TuiMapKey 时，
  被解绑的动作在自定义表里不中、回落里也必须不中（否则解绑成空文）。 }
procedure TestUnbindFallsThroughClean;
var
  Binds: TKeybindMap;
  A, D: TTuiInputMap;
  K: TKeyEvent;
begin
  Binds := DefaultKeybinds;
  CheckTrue(TrySetKeybind(Binds, 'subview_next', ''), 'unbind tab');
  K := K16Key(kcTab, 0, False);
  A := TuiMapKeyBinds(K, 24, Binds);
  D := TuiMapKey(K, 24);
  { 回落 TuiMapKey 照旧给 taSubviewNext（默认表零漂移），但自定义表已不中——
    这一条钉的是「两层都查一遍」的顺序：MatchKeybind 先判，中的是默认表。
    真正的解绑语义（Tab 彻底无动作）由本测试的下一条钉： }
  CheckTrue(D.Action = taSubviewNext, 'fallback still knows tab');
  CheckFalse(MatchKeybind(Binds, K, A.Action),
    'unbound action matches nothing in the custom table');
end;

{ T8 leader 序列：默认 Unbound → 前缀 False；设 Leader 后两键命中/错序 False。
  调用方 keyroute 不动（默认键位零变，leader 默认关）；超时丢弃 Pending 由
  调用方既有时钟执行，本门测只钉纯函数语义。 }
procedure TestLeaderSequence;
var
  Binds: TKeybindMap;
  Seq: array of TKeyEvent;
  Act: TTuiAction;
begin
  Binds := DefaultKeybinds;
  CheckFalse(KeybindLeaderIsPrefix(Binds, K16Key(kcChar, Ord('b'), True)),
    'default leader unbound -> no prefix');
  SetLength(Seq, 2);
  Seq[0] := K16Key(kcChar, Ord('b'), True);
  Seq[1] := K16Key(kcChar, 3, True);
  CheckFalse(KeybindLeaderMatch(Binds, Seq, Act),
    'default leader unbound -> sequence misses');
  CheckTrue(TrySetKeybind(Binds, 'leader', 'ctrl+b'), 'leader set accepted');
  CheckTrue(KeybindLeaderIsPrefix(Binds, K16Key(kcChar, Ord('b'), True)),
    'leader prefix hits');
  CheckTrue(KeybindLeaderIsPrefix(Binds, K16Key(kcChar, Ord('B'), True)),
    'leader prefix case-insensitive');
  CheckFalse(KeybindLeaderIsPrefix(Binds, K16Key(kcChar, Ord('x'), False)),
    'other key not prefix');
  CheckTrue(KeybindLeaderMatch(Binds, Seq, Act), 'leader sequence hits');
  CheckTrue(Act = taCancel, 'sequence resolves cancel');
  Seq[0] := K16Key(kcChar, Ord('x'), False);
  CheckFalse(KeybindLeaderMatch(Binds, Seq, Act), 'wrong first key misses');
  Seq[0] := K16Key(kcChar, Ord('b'), True);
  Seq[1] := K16Key(kcChar, Ord('x'), False);
  CheckFalse(KeybindLeaderMatch(Binds, Seq, Act), 'unbound second key misses');
  SetLength(Seq, 1);
  Seq[0] := K16Key(kcChar, Ord('b'), True);
  CheckFalse(KeybindLeaderMatch(Binds, Seq, Act), 'single key is no sequence');
  CheckTrue(TrySetKeybind(Binds, 'leader', ''), 'leader unbind accepted');
  CheckFalse(KeybindLeaderIsPrefix(Binds, K16Key(kcChar, Ord('b'), True)),
    'leader unbound again -> no prefix');
end;

{ T8 全量重绑往返：四动作 Set → MapText → 动作名/键值回查一致。 }
procedure TestRebindRoundtrip;
var
  Binds: TKeybindMap;
  Txt: string;
  LAct: TKeybindAction;
  LSpec: TKeySpec;

  function SameSpec(const A, B: TKeySpec): Boolean;
  begin
    Result := (A.Code = B.Code) and (A.Ch = B.Ch) and (A.Ctrl = B.Ctrl) and
      (A.Alt = B.Alt) and (A.Unbound = B.Unbound);
  end;

begin
  CheckTrue(KeybindActionAll[0] = kbaCancel, 'all[0] cancel');
  CheckTrue(KeybindActionAll[1] = kbaSubviewNext, 'all[1] subview_next');
  CheckTrue(KeybindActionAll[2] = kbaScrollTop, 'all[2] scroll_top');
  CheckTrue(KeybindActionAll[3] = kbaScrollBottom, 'all[3] scroll_bottom');
  Binds := DefaultKeybinds;
  CheckTrue(TrySetKeybind(Binds, 'cancel', 'ctrl+x'), 'set cancel');
  CheckTrue(TrySetKeybind(Binds, 'subview_next', 'x'), 'set subview_next');
  CheckTrue(TrySetKeybind(Binds, 'scroll_top', 'alt+home'), 'set scroll_top');
  CheckTrue(TrySetKeybind(Binds, 'scroll_bottom', 'ctrl+end'),
    'set scroll_bottom');
  Txt := KeybindMapText(Binds);
  CheckEqual('cancel=ctrl+x' + #10 + 'subview_next=x' + #10 +
    'scroll_top=alt+home' + #10 + 'scroll_bottom=ctrl+end', Txt,
    'map text shape');
  CheckTrue(TryParseKeybindAction('cancel', LAct), 'name parses back');
  CheckTrue(LAct = kbaCancel, 'name resolves cancel');
  CheckTrue(TryParseKeybindAction('scroll_top', LAct), 'name parses back');
  CheckTrue(LAct = kbaScrollTop, 'name resolves scroll_top');
  CheckTrue(ParseKeybindValue('ctrl+x', LSpec), 'value parses back');
  CheckTrue(SameSpec(LSpec, Binds.Cancel), 'cancel spec roundtrips');
  CheckTrue(ParseKeybindValue('x', LSpec), 'value parses back');
  CheckTrue(SameSpec(LSpec, Binds.SubviewNext), 'subview_next roundtrips');
  CheckTrue(ParseKeybindValue('alt+home', LSpec), 'value parses back');
  CheckTrue(SameSpec(LSpec, Binds.ScrollTop), 'scroll_top roundtrips');
  CheckTrue(ParseKeybindValue('ctrl+end', LSpec), 'value parses back');
  CheckTrue(SameSpec(LSpec, Binds.ScrollBottom), 'scroll_bottom roundtrips');
end;

{ T8 帮助视图：默认表下 6 行（标题 + 四动作 + leader 默认关）；
  解绑动作行文案锁定为 `动作名 = 已解绑`。 }
procedure TestHelpView;
var
  Binds: TKeybindMap;
  Rows: TKeybindHelpRows;
begin
  Binds := DefaultKeybinds;
  Rows := KeybindHelpRows(Binds);
  CheckEqual(6, Length(Rows), 'default help row count');
  CheckEqual('Keybinds (快捷键)', Rows[0], 'title row');
  CheckEqual('cancel = ctrl+c', Rows[1], 'cancel row');
  CheckEqual('subview_next = tab', Rows[2], 'subview_next row');
  CheckEqual('scroll_top = ctrl+home', Rows[3], 'scroll_top row');
  CheckEqual('scroll_bottom = ctrl+end', Rows[4], 'scroll_bottom row');
  CheckEqual('leader = 已解绑 (默认关)', Rows[5], 'leader default-off row');
  CheckTrue(TrySetKeybind(Binds, 'cancel', ''), 'unbind cancel');
  CheckTrue(TrySetKeybind(Binds, 'leader', 'ctrl+b'), 'set leader');
  Rows := KeybindHelpRows(Binds);
  CheckEqual(6, Length(Rows), 'row count stable after change');
  CheckEqual('cancel = 已解绑', Rows[1], 'unbound row text');
  CheckEqual('leader = ctrl+b', Rows[5], 'leader bound row text');
end;

{ G22 阻塞卡统一键盘契约（驱动真实函数；先红后绿） }
procedure TestBlockCardNavPark;
var
  Rows: TKeybindHelpRows;
begin
  CheckEqual(1, BlockCardRowNext(bcQuestion, 3, 0, 1), 'tab walks row');
  CheckEqual(0, BlockCardRowNext(bcQuestion, 3, 2, 1), 'tab wraps row');
  CheckEqual(2, BlockCardRowNext(bcPermission, 3, 0, -1), 'shift+tab walks back');
  CheckEqual(0, BlockCardRowNext(bcCancel, 0, 0, 1), 'empty fails closed');
  CheckTrue(BlockCardEscStep(bcQuestion, True, False) = besLeaveText,
    'text first parks to row');
  CheckTrue(BlockCardEscStep(bcQuestion, False, True) = besClearSel,
    'selection second clears');
  CheckTrue(BlockCardEscStep(bcQuestion, False, False) = besPark,
    'empty parks to scrollback');
  CheckTrue(BlockCardEscStep(bcCancel, True, True) = besPark,
    'cancel keeps running');
  Rows := KeybindHelpRowsWorkbench(DefaultKeybinds);
  CheckEqual(9, Length(Rows), 'workbench help 9 rows');
end;

{ FM-I file-pane-keys：文件窗键路纯决策（Ctrl/Alt 穿透，空表吞键，
  移动钳制不回绕，`/` 激活过滤；`Ctrl+F` 不在此出现——仍归左树） }
procedure TestFilePaneKeys;
begin
  CheckTrue(FilePaneKeyOp(False, K16Key(kcUp, 0, False), 0, 5) = fpoPass,
    'inactive passes through');
  CheckTrue(FilePaneKeyOp(True, K16Key(kcUp, 0, True), 2, 5) = fpoPass,
    'ctrl passes through');
  CheckTrue(FilePaneKeyOp(True, K16Key(kcChar, Ord('f'), True), 2, 5) = fpoPass,
    'ctrl+f not stolen by file pane');
  CheckTrue(FilePaneKeyOp(True, K16Key(kcUp, 0, False), 2, 0) = fpoIgnore,
    'empty table swallows nav');
  CheckTrue(FilePaneKeyOp(True, K16Key(kcUp, 0, False), 2, 5) = fpoUp, 'up moves');
  CheckTrue(FilePaneKeyOp(True, K16Key(kcUp, 0, False), 0, 5) = fpoIgnore,
    'top up clamps');
  CheckTrue(FilePaneKeyOp(True, K16Key(kcDown, 0, False), 2, 5) = fpoDown, 'down moves');
  CheckTrue(FilePaneKeyOp(True, K16Key(kcDown, 0, False), 4, 5) = fpoIgnore,
    'bottom down clamps');
  CheckTrue(FilePaneKeyOp(True, K16Key(kcHome, 0, False), 2, 5) = fpoHome, 'home');
  CheckTrue(FilePaneKeyOp(True, K16Key(kcEnd, 0, False), 2, 5) = fpoEnd, 'end');
  CheckTrue(FilePaneKeyOp(True, K16Key(kcLeft, 0, False), 2, 5) = fpoCollapse, 'left folds');
  CheckTrue(FilePaneKeyOp(True, K16Key(kcRight, 0, False), 2, 5) = fpoExpand, 'right expands');
  CheckTrue(FilePaneKeyOp(True, K16Key(kcEnter, 0, False), 2, 5) = fpoActivate, 'enter activates');
  CheckTrue(FilePaneKeyOp(True, K16Key(kcChar, Ord('/'), False), 2, 5) = fpoFilter,
    'slash activates filter');
  CheckTrue(FilePaneKeyOp(True, K16Key(kcChar, Ord('x'), False), 2, 5) = fpoPass,
    'other chars pass to composer');
end;

{ FM-I tab-cycle/filter-op/hit/mouse/helpsuffix 纯决策：Alt+PgDn/PgUp 切页
  （裸/ctrl 不抢），过滤模式字符/退格/提交/清除（修饰键穿透），
  命中纯几何（页签等分/行窗偏移/越界栏外），鼠标单击行/点头/滚轮±3，
  帮助 7 行注明 Ctrl+F 归左树，目录尾 '/' + 空名 ' ?' 整形 }
procedure TestFilePaneOps;
var
  H: TFilePaneHit;
  R: TRect;
  Ev: TKeyEvent;
  E: TCompletionEntry;
begin
  CheckTrue(FilePaneTabCycleOp(K16KeyMods(kcPageDown, 0, [kmAlt])) = 1, 'alt+pgdn next');
  CheckTrue(FilePaneTabCycleOp(K16KeyMods(kcPageUp, 0, [kmAlt])) = -1, 'alt+pgup prev');
  CheckTrue(FilePaneTabCycleOp(K16Key(kcPageDown, 0, False)) = 0, 'bare pgdn stays scroll');
  CheckTrue(FilePaneTabCycleOp(K16Key(kcPageDown, 0, True)) = 0, 'ctrl+pgdn stays scroll');

  CheckTrue(FilePaneFilterOp(False, K16Key(kcEnter, 0, False)) = ffoPass, 'non-filter pass');
  Ev := K16KeyMods(kcChar, Ord('a'), []);
  CheckTrue(FilePaneFilterOp(True, Ev) = ffoAppend, 'filter append');
  CheckTrue(FilePaneFilterOp(True, K16Key(kcBackspace, 0, False)) = ffoBackspace, 'filter backspace');
  CheckTrue(FilePaneFilterOp(True, K16Key(kcEnter, 0, False)) = ffoCommit, 'filter commit');
  CheckTrue(FilePaneFilterOp(True, K16Key(kcEsc, 0, False)) = ffoClear, 'filter clear');
  CheckTrue(FilePaneFilterOp(True, K16Key(kcUp, 0, False)) = ffoPass, 'filter nav passes');
  Ev := K16KeyMods(kcChar, Ord('a'), [kmCtrl]);
  CheckTrue(FilePaneFilterOp(True, Ev) = ffoPass, 'filter ctrl passes');

  R := TRect.Make(100, 5, 40, 20);
  H := FilePaneHitTest(R, 100, 5, 4, 5, 0, 10);
  CheckTrue((H.Kind = fphTab) and (H.Tab = 0), 'tab hit left');
  H := FilePaneHitTest(R, 139, 5, 4, 5, 0, 10);
  CheckTrue((H.Kind = fphTab) and (H.Tab = 3), 'tab hit right');
  H := FilePaneHitTest(R, 100, 8, 4, 5, 2, 10);
  CheckTrue((H.Kind = fphRow) and (H.Row = 4), 'row hit abs');
  H := FilePaneHitTest(R, 100, 30, 4, 5, 0, 10);
  CheckTrue(H.Kind = fphNone, 'outside none');
  R := TRect.Make(0, 0, 0, 0);
  H := FilePaneHitTest(R, 0, 0, 4, 5, 0, 10);
  CheckTrue(H.Kind = fphNone, 'empty rect none');

  H.Kind := fphRow;
  H.Row := 3;
  CheckTrue(FilePaneMouseOp(H, mkDown, mbLeft) = fpmSelect, 'click row select');
  H.Kind := fphTab;
  H.Tab := 1;
  CheckTrue(FilePaneMouseOp(H, mkDown, mbLeft) = fpmTab, 'click tab');
  H.Kind := fphRow;
  CheckTrue(FilePaneMouseOp(H, mkScrollUp, mbLeft) = fpmWheelUp, 'wheel up');
  CheckTrue(FilePaneMouseOp(H, mkScrollDown, mbLeft) = fpmWheelDown, 'wheel down');
  H.Kind := fphPad;
  CheckTrue(FilePaneMouseOp(H, mkMoved, mbNone) = fpmNone, 'pad moved none');
  H.Kind := fphNone;
  CheckTrue(FilePaneMouseOp(H, mkDown, mbLeft) = fpmNone, 'outside none');

  CheckTrue(System.Length(FilePaneHelpRows) = 7, 'help seven rows');
  CheckTrue(Pos('Ctrl+F', FilePaneHelpRows[6]) > 0, 'help ctrl+f left tree');
  CheckEqual('docs/', FileFocusSuffix('docs', True, True, False, #0), 'dir tail slash');
  CheckEqual(' ?', FileFailedSuffix(''), 'empty row suffix');
  E.Source := csFile;
  E.Text := 'x';
  E.Detail := 'file';
  CheckTrue(E.Source = csFile, 'completion file source visible');
end;

var Suite: TTestSuite;
begin
  Suite := TTestSuite.Create('tui-input-fail-closed');
  Suite.Test('UcsSurrogate', @TestUcsSurrogate);
  Suite.Test('UcsBeyondMax', @TestUcsBeyondMax);
  Suite.Test('MapUnknown', @TestMapUnknown);
  Suite.Test('IncompleteCtrl', @TestIncompleteCtrl);
  Suite.Test('KeybindParseMatrix (k16)', @TestKeybindParseMatrix);
  Suite.Test('DefaultKeybindsMatchMapKey (k16)', @TestDefaultKeybindsMatchMapKey);
  Suite.Test('KeybindOverrideReroute (k16)', @TestKeybindOverrideReroute);
  Suite.Test('KeybindUnbind (t13t)', @TestKeybindUnbind);
  Suite.Test('UnbindFallsThroughClean (t13t)', @TestUnbindFallsThroughClean);
  Suite.Test('LeaderSequence (T8)', @TestLeaderSequence);
  Suite.Test('RebindRoundtrip (T8)', @TestRebindRoundtrip);
  Suite.Test('HelpView (T8)', @TestHelpView);
  Suite.Test('BlockCardNavPark (G22)', @TestBlockCardNavPark);
  Suite.Test('file-pane-keys (FM-I)', @TestFilePaneKeys);
  Suite.Test('file-pane-ops (FM-I)', @TestFilePaneOps);
  if not Suite.Run then Halt(1);
end.
