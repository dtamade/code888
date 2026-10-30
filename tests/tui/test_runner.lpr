program test_runner;
{$mode objfpc}{$H+}
uses
  nextpas.core.thread.init,
  nextpas.core.test,
  nextpas.core.test.check,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.fs,
  code888.hooks.runner;

{ t18b 聚合清单（Plan §9：27 lpr + test_modal + test_sessiontree + test_memo + test_editor = 31 lpr + 3 编译单元 = 34；声明前置，过程区仅复用）。 }
const
  kTuiGateLprs: array[0..30] of string = (
    'test_app.lpr', 'test_blockrender.lpr', 'test_complete.lpr',
    'test_dirty.lpr', 'test_editor.lpr', 'test_foldpersist.lpr', 'test_img.lpr',
    'test_input.lpr', 'test_layout.lpr', 'test_link.lpr',
    'test_loop.lpr', 'test_memo.lpr', 'test_mermaid.lpr',
    'test_modal.lpr', 'test_motion.lpr',
    'test_promptlib.lpr', 'test_render.lpr', 'test_review.lpr',
    'test_runner.lpr', 'test_scroll.lpr', 'test_scrollback.lpr',
    'test_sel_session.lpr', 'test_selection.lpr', 'test_session.lpr',
    'test_sessiontree.lpr',
    'test_slash.lpr', 'test_statusproc.lpr', 'test_syntax.lpr',
    'test_terminal.lpr', 'test_tree.lpr', 'test_tui_theme.lpr');
  kTuiGateHelpers: array[0..2] of string = (
    'tuitest.fakeport.pas', 'tuitest.rowasstring.pas', 'tuitest.pngheader.pas');

type
  TFake = class
    Cnt: Integer;
    procedure Exec(const S: string);
  end;

procedure TFake.Exec(const S: string);
begin
  Inc(Cnt);
end;

type
  TFakeSleep = class
    Cnt: Integer;
    procedure Exec(const S: string);
  end;

procedure TFakeSleep.Exec(const S: string);
begin
  Inc(Cnt);
  TSleep.ForDuration(TDuration.FromMilliseconds(15));
end;

var
  T: TTestSuite;
  F: TFake;
  R: specialize TSingleSlotRunner<string>;

procedure TestDirtyMerge;
begin
  F := TFake.Create;
  R := specialize TSingleSlotRunner<string>.Create(@F.Exec);
  try
    R.Configure(10);
    R.RequestRefresh;
    R.RequestRefresh;
    R.Pump(0, True);
    // async runner: need to wait for worker
    // poll for up to 100ms
    if F.Cnt = 0 then
      TSleep.ForDuration(TDuration.FromMilliseconds(50));
    CheckEqual(Int64(1), Int64(F.Cnt), 'dirty merges to one launch');
  finally
    R.Free;
    F.Free;
  end;
end;

procedure TestPumpZeroBlocking;
var
  FS: TFakeSleep;
  RS: specialize TSingleSlotRunner<string>;
  t0, t1: UInt64;
  i: Integer;
begin
  FS := TFakeSleep.Create;
  RS := specialize TSingleSlotRunner<string>.Create(@FS.Exec);
  try
    RS.Configure(10);
    t0 := GetTickCount64;
    for i := 1 to 100 do
      RS.Pump(i * 0.016, True);
    t1 := GetTickCount64;
    CheckTrue((t1 - t0) < 5, '100 pumps <5ms');
    // ensure at least one exec eventually happened (async)
    TSleep.ForDuration(TDuration.FromMilliseconds(50));
    CheckTrue(FS.Cnt >= 1, 'at least one exec after pumps');
  finally
    RS.Free;
    FS.Free;
  end;
end;

{ t08 facade 白名单门测：单缓冲单遍扫描，无全量二次拷贝。 }
function FacadeUsesAllowed(const AUnit: string): Boolean;
begin
  Result :=
    (AUnit = 'code888.config') or (Pos('code888.config.', AUnit) = 1) or
    (AUnit = 'code888.tui.launch') or (Pos('code888.tui.launch.', AUnit) = 1) or
    (AUnit = 'code888.tui.loop') or (Pos('code888.tui.loop.', AUnit) = 1) or
    (AUnit = 'code888.tui.app') or (Pos('code888.tui.app.', AUnit) = 1) or
    (AUnit = 'code888.tui.port') or (Pos('code888.tui.port.', AUnit) = 1) or
    (AUnit = 'code888.tui.theme') or (Pos('code888.tui.theme.', AUnit) = 1);
end;

function ExtractFacadeUnit(const ALine: string): string;
var
  I: Integer;
begin
  Result := '';
  I := 1;
  while (I <= System.Length(ALine)) and (ALine[I] = ' ') do
    Inc(I);
  while (I <= System.Length(ALine)) and not (ALine[I] in [' ', #9, ',', ';']) do
  begin
    Result := Result + ALine[I];
    Inc(I);
  end;
end;

{ 剥注释单源（对齐 scripts/check-modules.sh：{ }/(* *)/ // 三式；串字面原样）。 }
function StripPascalComments(const AText: string): string;
var
  I, N: Integer;
begin
  Result := '';
  I := 1;
  N := System.Length(AText);
  while I <= N do
  begin
    if AText[I] = '''' then
    begin
      Result := Result + AText[I];
      Inc(I);
      while I <= N do
      begin
        Result := Result + AText[I];
        if AText[I] = '''' then
        begin
          if (I < N) and (AText[I + 1] = '''') then
          begin
            Inc(I);
            Result := Result + AText[I];
            Inc(I);
            Continue;
          end;
          Inc(I);
          Break;
        end;
        Inc(I);
      end;
    end
    else if (I < N) and (AText[I] = '/') and (AText[I + 1] = '/') then
    begin
      while (I <= N) and not (AText[I] in [#10, #13]) do
        Inc(I);
    end
    else if AText[I] = '{' then
    begin
      Inc(I);
      while (I <= N) and (AText[I] <> '}') do
        Inc(I);
      if I <= N then
        Inc(I);
    end
    else if (I < N) and (AText[I] = '(') and (AText[I + 1] = '*') then
    begin
      Inc(I, 2);
      while (I < N) and not ((AText[I] = '*') and (AText[I + 1] = ')')) do
        Inc(I);
      if I < N then
        Inc(I, 2);
    end
    else
    begin
      Result := Result + AText[I];
      Inc(I);
    end;
  end;
end;

function FindFacadeSource: string;
begin
  if Exists('src/code888.tui.facade.pas') then
    Exit('src/code888.tui.facade.pas');
  if Exists('../src/code888.tui.facade.pas') then
    Exit('../src/code888.tui.facade.pas');
  if Exists('../../src/code888.tui.facade.pas') then
    Exit('../../src/code888.tui.facade.pas');
  if Exists('../../../src/code888.tui.facade.pas') then
    Exit('../../../src/code888.tui.facade.pas');
  Result := '';
end;

function FindLaunchSource: string;
begin
  if Exists('src/code888.tui.launch.pas') then
    Exit('src/code888.tui.launch.pas');
  if Exists('../src/code888.tui.launch.pas') then
    Exit('../src/code888.tui.launch.pas');
  if Exists('../../src/code888.tui.launch.pas') then
    Exit('../../src/code888.tui.launch.pas');
  if Exists('../../../src/code888.tui.launch.pas') then
    Exit('../../../src/code888.tui.launch.pas');
  Result := '';
end;

function TryLoadFacade(out APath, AText: string): Boolean;
begin
  APath := FindFacadeSource;
  if APath = '' then
    Exit(False);
  try
    AText := ReadFileText(APath);
    Result := True;
  except
    AText := '';
    Result := False;
  end;
end;

function CountSubStr(const AText, ASub: string): Integer;
var
  I, LSub, LText: Integer;
  LC, UC: string;
begin
  Result := 0;
  LSub := System.Length(ASub);
  LText := System.Length(AText);
  if (LSub = 0) or (LText < LSub) then
    Exit;
  LC := LowerCase(AText);
  UC := LowerCase(ASub);
  if UC = 't.test(' then
  begin
    I := 1;
    while I <= LText - 4 do
    begin
      if (LC[I] = '.') and (LC[I + 1] = 't') and (LC[I + 2] = 'e') and
        (LC[I + 3] = 's') and (LC[I + 4] = 't') then
      begin
        Inc(Result);
        Inc(I, 5);
      end
      else
        Inc(I);
    end;
    Exit;
  end;
  I := 1;
  while I <= LText - LSub + 1 do
  begin
    if System.Copy(AText, I, LSub) = ASub then
    begin
      Inc(Result);
      Inc(I, LSub);
    end
    else
      Inc(I);
  end;
end;

{ t13r 装配点呈现配置注入缝的判据（剥注释后的源文本 → 布尔）。**门测必须能
  钉住「调用点没写死」**——纯函数门测钉不住：把三处注入换回
  `ApplyClipboard(csAuto)` / `ApplyStatusLine(slmBuiltin, nil, 0)` /
  `ConfigureStatusCommand('', …)`，ResolvePresentation 本身照样全绿，而用户
  写进 config.toml 的六个键又变回没人读的死键（这正是 t13r 修掉的原状）。
  判据认四件事：三个注入点都**存在**、都**不带写死缺省**，且装配点确实调了
  解析（存在性与「无字面量」都要——只查字面量的话，把整行删掉照样放行）。 }
function LaunchPresentationSeamOK(const AStripped: string): Boolean;
begin
  Result := (CountSubStr(AStripped, 'Sess.ApplyClipboard(') >= 1) and
    (CountSubStr(AStripped, 'Sess.ApplyStatusLine(') >= 1) and
    (CountSubStr(AStripped, 'Sess.ConfigureStatusCommand(') >= 1) and
    (CountSubStr(AStripped, 'ApplyClipboard(cs') = 0) and
    (CountSubStr(AStripped, 'ApplyStatusLine(slm') = 0) and
    (CountSubStr(AStripped, 'ConfigureStatusCommand(' + '''') = 0) and
    { T-34：装配点改为带缺省主题实参（`ResolvePresentation(ACfgObj,
      AThemeId)`）；判据认前缀，两种调用形态都覆盖，仍钉「调了解析」。 }
    (CountSubStr(AStripped, 'ResolvePresentation(ACfgObj') >= 1);
end;

{ t13t：装配点源文本上「键位表注入缝」判据。纯函数门测钉不住这一层：把
  `Sess.SetKeybinds(LPres.Keybinds)` 换回 `Sess.SetKeybinds(DefaultKeybinds)`，
  ResolveKeybind 本体照样全绿，而用户写进 config.toml 的四个键又变回没人读的
  死键（与 t13r 的 ApplyClipboard(csAuto) 同型）。判据认两件事：注入点存在且
  不带写死缺省——只查字面量的话，把整行删掉照样放行，所以存在性也要。 }
function LaunchKeybindSeamOK(const AStripped: string): Boolean;
begin
  Result := (CountSubStr(AStripped, 'Sess.SetKeybinds(') >= 1) and
    (CountSubStr(AStripped, 'Sess.SetKeybinds(LPres.Keybinds)') >= 1) and
    (CountSubStr(AStripped, 'Sess.SetKeybinds(DefaultKeybinds)') = 0);
end;

{ P2-170：装配点源文本上「reduced_motion 注入缝」判据。纯函数门测钉不住这一层：
  删掉 `SetReducedMotion(LPres.ReducedMotion)` 后 ResolvePresentation 照样绿，
  而 `tui.reduced_motion` 又变回没人读的死键（与 t13r 的 `ApplyClipboard(csAuto)`
  同型）。判据认两件事：注入点存在、且实参来自解析终值（写死 True/False 即拒）。 }
function LaunchReducedMotionSeamOK(const AStripped: string): Boolean;
begin
  Result := (CountSubStr(AStripped, 'SetReducedMotion(LPres.ReducedMotion)') >= 1) and
    (CountSubStr(AStripped, 'SetReducedMotion(True)') = 0) and
    (CountSubStr(AStripped, 'SetReducedMotion(False)') = 0);
end;

{ 门测自证：白名单逻辑本身能拦深单元（非空断言，防门测恒绿）。 }
procedure TestFacadeGateCatchesDeep;
begin
  CheckTrue(FacadeUsesAllowed('code888.config'), 'config allowed');
  CheckTrue(FacadeUsesAllowed('code888.tui.launch'), 'launch allowed');
  CheckTrue(FacadeUsesAllowed('code888.tui.loop'), 'loop allowed');
  CheckTrue(FacadeUsesAllowed('code888.tui.app'), 'app allowed');
  CheckTrue(FacadeUsesAllowed('code888.tui.port'), 'port allowed');
  CheckTrue(FacadeUsesAllowed('code888.tui.theme'), 'theme allowed');
  CheckTrue(FacadeUsesAllowed('code888.tui.launch.policy'), 'launch subunit prefix allowed');
  CheckTrue(FacadeUsesAllowed('code888.tui.app.view'), 'app subunit prefix allowed');
  CheckFalse(FacadeUsesAllowed('code888.tui.render'), 'render intercepted');
  CheckFalse(FacadeUsesAllowed('code888.tui.session'), 'session intercepted');
  CheckFalse(FacadeUsesAllowed('code888.tui.runtimeport'), 'runtimeport intercepted');
  CheckFalse(FacadeUsesAllowed('code888.tui.runtimeport.cells'), 'cells intercepted');
  CheckFalse(FacadeUsesAllowed('code888.tui.tree'), 'tree intercepted');
  CheckFalse(FacadeUsesAllowed('code888.tui.scrollback'), 'scrollback intercepted');
  CheckFalse(FacadeUsesAllowed('code888.tui.scrollback.projection'), 'projection intercepted');
  CheckFalse(FacadeUsesAllowed('code888.tui.blockrender'), 'blockrender intercepted');
  CheckFalse(FacadeUsesAllowed('code888.tui.complete'), 'complete intercepted');
  CheckFalse(FacadeUsesAllowed('code888.tui.dirty'), 'dirty intercepted');
  CheckFalse(FacadeUsesAllowed('code888.session'), 'session unit intercepted');
  CheckFalse(FacadeUsesAllowed('code888.workspace.git'), 'workspace intercepted');
  CheckFalse(FacadeUsesAllowed('code888.runtime'), 'runtime intercepted');
end;

{ 白名单 grep 等价：`grep -n "^  code888" facade` 每行必含六族其一。 }
procedure TestFacadeUsesWhitelist;
var
  LPath, LText, LStripped, LLine, LUnit, LMsg: string;
  LPos, LNext, LCount: Integer;
begin
  if not TryLoadFacade(LPath, LText) then
  begin
    CheckTrue(False, 't08: facade source found (tried src prefixes)');
    Exit;
  end;
  CheckTrue(System.Length(LText) > 0, 't08: facade source non-empty: ' + LPath);
  LStripped := StripPascalComments(LText);
  LCount := 0;
  LPos := 1;
  while LPos <= System.Length(LStripped) do
  begin
    LNext := LPos;
    while (LNext <= System.Length(LStripped)) and (LStripped[LNext] <> #10) do
      Inc(LNext);
    LLine := System.Copy(LStripped, LPos, LNext - LPos);
    if (System.Length(LLine) > 0) and (LLine[System.Length(LLine)] = #13) then
      System.Delete(LLine, System.Length(LLine), 1);
    if (System.Length(LLine) >= 9) and (System.Copy(LLine, 1, 9) = '  code888') then
    begin
      Inc(LCount);
      LUnit := ExtractFacadeUnit(LLine);
      if not FacadeUsesAllowed(LUnit) then
        LMsg := LMsg + '[' + LUnit + ']';
    end;
    LPos := LNext + 1;
  end;
  CheckTrue(LMsg = '', 't08 whitelist allows all, bad=' + LMsg + ' path=' + LPath);
  CheckTrue(LCount >= 3, 't08: facade keeps interface(2)+impl(1) code888 uses');
  CheckTrue(LCount <= 6, 't08: facade stays thin (<=6 code888 uses)');
end;

{ 深单元直调用拦截：剥注释后全限定深名前缀零检出。 }
procedure TestFacadeNoDeepDirect;
var
  LPath, LText, LStripped: string;
begin
  if not TryLoadFacade(LPath, LText) then
  begin
    CheckTrue(False, 't08: facade source found');
    Exit;
  end;
  LStripped := StripPascalComments(LText);
  CheckTrue(Pos('code888.tui.render', LStripped) = 0, 'no render direct');
  CheckTrue(Pos('code888.tui.session', LStripped) = 0, 'no session direct');
  CheckTrue(Pos('code888.session', LStripped) = 0, 'no session unit direct');
  CheckTrue(Pos('code888.tui.runtimeport', LStripped) = 0, 'no runtimeport direct');
  CheckTrue(Pos('code888.tui.tree', LStripped) = 0, 'no tree direct');
  CheckTrue(Pos('code888.tui.scrollback', LStripped) = 0, 'no scrollback direct');
  CheckTrue(Pos('code888.tui.blockrender', LStripped) = 0, 'no blockrender direct');
  CheckTrue(Pos('code888.tui.complete', LStripped) = 0, 'no complete direct');
  CheckTrue(Pos('code888.tui.dirty', LStripped) = 0, 'no dirty direct');
  CheckTrue(Pos('code888.workspace', LStripped) = 0, 'no workspace direct');
  CheckTrue(Pos('code888.runtime', LStripped) = 0, 'no runtime direct');
end;

{ 窄面：接口三例程 LaunchTui/LaunchTuiSock/LaunchTuiTcp + 主题窄类型，
  无深类型泄漏。P2-15：跟随链路覆盖入口与 LaunchTui 同装配（AUdsSock
  显式路径原文；旧 LaunchTui = 新入口 AUdsSock='' 薄转发，见 launch 实现）。
  P2-30：TCP 臂入口与 Sock 同装配（AAddr/APort 显式远端）。 }
procedure TestFacadeNarrowSurface;
var
  LPath, LText, LStripped, LIfText: string;
  LIfPos, LImplPos, LFuncCount: Integer;
begin
  if not TryLoadFacade(LPath, LText) then
  begin
    CheckTrue(False, 't08: facade source found');
    Exit;
  end;
  LStripped := StripPascalComments(LText);
  LIfPos := Pos('interface', LStripped);
  LImplPos := Pos('implementation', LStripped);
  CheckTrue((LIfPos > 0) and (LImplPos > LIfPos), 'facade has interface/implementation');
  if (LIfPos = 0) or (LImplPos <= LIfPos) then
    Exit;
  LIfText := System.Copy(LStripped, LIfPos, LImplPos - LIfPos);
  CheckTrue(Pos('function LaunchTui(', LIfText) > 0, 'narrow: exposes LaunchTui');
  CheckTrue(Pos('function LaunchTuiSock(', LIfText) > 0, 'narrow: exposes LaunchTuiSock');
  CheckTrue(Pos('function LaunchTuiTcp(', LIfText) > 0, 'narrow: exposes LaunchTuiTcp');
  CheckTrue(Pos('TTuiThemeId', LIfText) > 0, 'narrow: exposes theme id');
  LFuncCount := CountSubStr(LIfText, 'function ') + CountSubStr(LIfText, 'procedure ');
  CheckEqual(Int64(3), Int64(LFuncCount), 'facade exposes three routines LaunchTui/LaunchTuiSock/LaunchTuiTcp');
  CheckTrue(Pos('TuiSession', LIfText) = 0, 'no session type leak');
  CheckTrue(Pos('TuiAppLoop', LIfText) = 0, 'no loop type leak');
  CheckTrue(Pos('TRuntimeBridge', LIfText) = 0, 'no bridge leak');
  CheckTrue(Pos('TBuffer', LIfText) = 0, 'no buffer leak');
  CheckTrue(Pos('TScrollback', LIfText) = 0, 'no scrollback leak');
  CheckTrue(Pos('code888.tui.launch.LaunchTui', LStripped) > 0, 'thin forward to launch');
  CheckTrue(Pos('code888.tui.launch.LaunchTuiSock', LStripped) > 0, 'thin forward sock to launch');
  CheckTrue(Pos('code888.tui.launch.LaunchTuiTcp', LStripped) > 0, 'thin forward tcp to launch');
end;

{ t13r：装配点源文本上「呈现配置注入缝」判据自证（防门测恒绿）。三段分别是
  本刀真形状、写死缺省的旧形状（= t13r 修掉的原状）、以及什么都没调的形状。 }
procedure TestLaunchPresentationSeamCatchesLiteral;
begin
  CheckTrue(LaunchPresentationSeamOK('  LPres := ResolvePresentation(ACfgObj, AThemeId);' + #10 +
    '  Sess.ConfigureStatusCommand(LPres.LineCommand, GetCwd, LPres.LineRefreshSec);' + #10 +
    '  Sess.ApplyClipboard(LPres.Clipboard);' + #10 +
    '  Sess.ApplyStatusLine(LPres.LineMode, LPres.LineItems, LPres.LinePadding);'),
    'record-shaped seam accepted');
  CheckFalse(LaunchPresentationSeamOK('  Sess.ConfigureStatusCommand('''', GetCwd, 10);' + #10 +
    '  Sess.ApplyClipboard(csAuto);' + #10 +
    '  Sess.ApplyStatusLine(slmBuiltin, nil, 0);'),
    'hardcoded defaults intercepted');
  CheckFalse(LaunchPresentationSeamOK('  Sess.ApplyClipboard(LPres.Clipboard);'),
    'resolve never called -> rejected');
end;

{ t13r：真源文本上跑同一条判据（读不到源文件即红，不静默放行）。 }
procedure TestLaunchPresentationSeam;
var
  LPath, LText, LStripped: string;
begin
  LPath := FindLaunchSource;
  if LPath = '' then
  begin
    CheckTrue(False, 't13r: launch source found');
    Exit;
  end;
  try
    LText := ReadFileText(LPath);
  except
    CheckTrue(False, 't13r: launch source readable: ' + LPath);
    Exit;
  end;
  LStripped := StripPascalComments(LText);
  CheckTrue(LaunchPresentationSeamOK(LStripped),
    't13r: launch injects presentation cfg, not hardcoded defaults');
end;

{ t13t：装配点源文本上「键位表注入缝」判据自证（防门测恒绿）。本刀真形状、
  写死缺省的旧形状（= t13t 修掉的原状）、以及什么都没调的形状。 }
procedure TestLaunchKeybindSeamCatchesLiteral;
begin
  CheckTrue(LaunchKeybindSeamOK('  Sess.SetKeybinds(LPres.Keybinds);' + #10),
    'record-shaped seam accepted');
  CheckFalse(LaunchKeybindSeamOK('  Sess.SetKeybinds(DefaultKeybinds);' + #10),
    'hardcoded defaults intercepted');
  CheckFalse(LaunchKeybindSeamOK('  Sess.ApplyClipboard(LPres.Clipboard);' + #10),
    'no keybind injection at all -> rejected');
end;

{ t13t：真源文本上跑同一条判据（读不到源文件即红，不静默放行）。 }
procedure TestLaunchKeybindSeam;
var
  LPath, LText, LStripped: string;
begin
  LPath := FindLaunchSource;
  if LPath = '' then
  begin
    CheckTrue(False, 't13t: launch source found');
    Exit;
  end;
  try
    LText := ReadFileText(LPath);
  except
    CheckTrue(False, 't13t: launch source readable: ' + LPath);
    Exit;
  end;
  LStripped := StripPascalComments(LText);
  CheckTrue(LaunchKeybindSeamOK(LStripped),
    't13t: launch injects resolved keybinds, not hardcoded defaults');
end;

{ P2-170：reduced-motion 注入缝判据自证（真形状 / 写死两态 / 整行缺失）。 }
procedure TestLaunchReducedMotionSeamCatchesLiteral;
begin
  CheckTrue(LaunchReducedMotionSeamOK(
    '  SetReducedMotion(LPres.ReducedMotion);' + #10),
    'record-shaped seam accepted');
  CheckFalse(LaunchReducedMotionSeamOK('  SetReducedMotion(True);' + #10),
    'hardcoded true intercepted');
  CheckFalse(LaunchReducedMotionSeamOK('  SetReducedMotion(False);' + #10),
    'hardcoded false intercepted');
  CheckFalse(LaunchReducedMotionSeamOK(
    '  Sess.AnimationsEnabled := LPres.Animations;' + #10),
    'write point missing -> rejected');
end;

{ P2-170：真源文本上跑同一条判据（读不到源文件即红，不静默放行）。 }
procedure TestLaunchReducedMotionSeam;
var
  LPath, LText, LStripped: string;
begin
  LPath := FindLaunchSource;
  if LPath = '' then
  begin
    CheckTrue(False, 'p2-170: launch source found');
    Exit;
  end;
  try
    LText := ReadFileText(LPath);
  except
    CheckTrue(False, 'p2-170: launch source readable: ' + LPath);
    Exit;
  end;
  LStripped := StripPascalComments(LText);
  CheckTrue(LaunchReducedMotionSeamOK(LStripped),
    'p2-170: launch injects resolved reduced_motion, not a literal');
end;

{ t18b 聚合实现见上 const 清单；下为路径解析与门测（复用 Exists/ReadFileText/
  StripPascalComments/CountSubStr 单遍扫描零二次拷贝；失败即红）。 }

function FindTuiGatePath(const AName: string): string;
begin
  if Exists('tests/tui/' + AName) then
    Exit('tests/tui/' + AName);
  if Exists('../tests/tui/' + AName) then
    Exit('../tests/tui/' + AName);
  if Exists('../../tests/tui/' + AName) then
    Exit('../../tests/tui/' + AName);
  if Exists('../../../tests/tui/' + AName) then
    Exit('../../../tests/tui/' + AName);
  Result := '';
end;

function TryLoadGate(const AName: string; out APath, AText: string): Boolean;
begin
  APath := FindTuiGatePath(AName);
  if APath = '' then
    Exit(False);
  try
    AText := ReadFileText(APath);
    Result := True;
  except
    AText := '';
    Result := False;
  end;
end;

{ 31 lpr 全在 + 均为真门测（TTestSuite + ≥1 T.Test + Halt(1) 失败信号，经剥注释防注释充数）。 }
procedure TestTuiGates27Lpr;
var
  I: Integer;
  LPath, LText, LStripped: string;
  LFound: Integer;
begin
  LFound := 0;
  for I := Low(kTuiGateLprs) to High(kTuiGateLprs) do
  begin
    if not TryLoadGate(kTuiGateLprs[I], LPath, LText) then
    begin
      CheckTrue(False, 't18b: gate found: ' + kTuiGateLprs[I]);
      Continue;
    end;
    CheckTrue(System.Length(LText) > 0, 't18b: gate non-empty: ' + kTuiGateLprs[I]);
    LStripped := StripPascalComments(LText);
    CheckTrue(Pos('TTestSuite', LStripped) > 0, 't18b: has suite: ' + kTuiGateLprs[I]);
    CheckTrue(CountSubStr(LStripped, 'T.Test(') >= 1, 't18b: has case: ' + kTuiGateLprs[I]);
    CheckTrue(Pos('Halt(1)', LStripped) > 0, 't18b: fail signal: ' + kTuiGateLprs[I]);
    Inc(LFound);
  end;
  CheckEqual(Int64(31), Int64(LFound), 't18b: 31 lpr gates aggregated');
end;

{ 3 编译单元全在 + 可编译形状（unit + interface/implementation，经剥注释）。 }
procedure TestTuiGateHelpers3;
var
  I: Integer;
  LPath, LText, LStripped: string;
  LFound: Integer;
begin
  LFound := 0;
  for I := Low(kTuiGateHelpers) to High(kTuiGateHelpers) do
  begin
    if not TryLoadGate(kTuiGateHelpers[I], LPath, LText) then
    begin
      CheckTrue(False, 't18b: helper found: ' + kTuiGateHelpers[I]);
      Continue;
    end;
    CheckTrue(System.Length(LText) > 0, 't18b: helper non-empty: ' + kTuiGateHelpers[I]);
    LStripped := StripPascalComments(LText);
    CheckTrue(Pos('unit tuitest.', LStripped) > 0, 't18b: helper unit: ' + kTuiGateHelpers[I]);
    CheckTrue(Pos('interface', LStripped) > 0, 't18b: helper interface: ' + kTuiGateHelpers[I]);
    CheckTrue(Pos('implementation', LStripped) > 0, 't18b: helper impl: ' + kTuiGateHelpers[I]);
    Inc(LFound);
  end;
  CheckEqual(Int64(3), Int64(LFound), 't18b: 3 helper units aggregated');
end;

begin
  T := TTestSuite.Create('runner');
  T.Test('dirty merges', @TestDirtyMerge);
  T.Test('Pump zero blocking 100 pumps <5ms', @TestPumpZeroBlocking);
  T.Test('t08 facade gate catches deep', @TestFacadeGateCatchesDeep);
  T.Test('t08 facade uses whitelist', @TestFacadeUsesWhitelist);
  T.Test('t08 facade no deep direct', @TestFacadeNoDeepDirect);
  T.Test('t08 facade narrow surface', @TestFacadeNarrowSurface);
  T.Test('t13r launch presentation seam catches literal', @TestLaunchPresentationSeamCatchesLiteral);
  T.Test('t13r launch presentation seam wired', @TestLaunchPresentationSeam);
  T.Test('t13t launch keybind seam catches literal', @TestLaunchKeybindSeamCatchesLiteral);
  T.Test('t13t launch keybind seam wired', @TestLaunchKeybindSeam);
  T.Test('p2-170 launch reduced-motion seam catches literal', @TestLaunchReducedMotionSeamCatchesLiteral);
  T.Test('p2-170 launch reduced-motion seam wired', @TestLaunchReducedMotionSeam);
  T.Test('t18b 31 lpr gates aggregated', @TestTuiGates27Lpr);
  T.Test('t18b 3 helper units aggregated', @TestTuiGateHelpers3);
  if not T.Run then
    Halt(1);
end.
