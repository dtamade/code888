unit code888.tui.launch;

{**
 * M13 S23 — TUI 装配点（主程序 --tui 入口）。
 *
 * 只做装配，无业务逻辑：主题 → 会话 → 运行时桥 → 事件循环。
 * 事件循环/快照协议见 docs/tui/EVENTLOOP.md。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.theme,
  code888.tui.launch.policy;

type
  { 存量兼容别名（同类型；新代码直用 policy 单元，下一 Phase 移除） }
  TReadLineCallback = code888.tui.launch.policy.TReadLineCallback;
  TLaunchTrustedProfile = code888.tui.launch.policy.TLaunchTrustedProfile;

{ M13 S23: TUI 装配入口；ACfgObj 为不透明配置借用（cli 移交；nil=无配置）。
  经 runtime 不透明装配（TRuntimeBridge 内 ConfigureAssembly），末尾释放；TUI 不直连 config。 }
function LaunchTui(const AThemeId: TTuiThemeId; const ACfgObj: TObject = nil): Integer;

{ COMPAT 一版转发（存量门测过渡；新代码直用 policy 单元，下一 Phase 移除） }
function ConfirmTrustedProfile(const AProfile: TLaunchTrustedProfile;
  const AReadLine: TReadLineCallback = nil): TLaunchTrustedProfile;
  deprecated 'use code888.tui.launch.policy.ConfirmTrustedProfile';

implementation

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.git,
  nextpas.core.io,
  nextpas.core.platform.console,
  nextpas.core.text.conv,
  nextpas.core.tui.app,
  nextpas.core.tui.error,
  nextpas.core.tui.terminal,
  code888.config,
  code888.version,
  code888.tui.app.status,
  code888.tui.port,
  code888.tui.keybinds,
  code888.tui.session,
  code888.session,
  code888.tui.runtimeport,
  code888.tui.loop,
  code888.tui.terminal;

{ COMPAT 一版转发（存量门测过渡，下一 Phase 移除） }
function ConfirmTrustedProfile(const AProfile: TLaunchTrustedProfile;
  const AReadLine: TReadLineCallback): TLaunchTrustedProfile;
begin
  Result := code888.tui.launch.policy.ConfirmTrustedProfile(AProfile, AReadLine);
end;

function LaunchTui(const AThemeId: TTuiThemeId; const ACfgObj: TObject): Integer;
var
  Th: TTuiTheme;
  Sess: TuiSession;
  Br: TRuntimeBridge;
  BrPort: IRuntimePort;
  Lp: TuiAppLoop;
  LO: TTerminalOptions;
  LProfileOverride: string;
  GM: IGitManager;
  LRoots: TStringArray;
  LRootsCfg: TStringArray;
  LN, LI: Integer;
  LBinds: TKeybindMap;
  Guard: TTuiTerminalGuard;
  { B170: 后端进入失败记录（clean-tui 无可用终端等；窄捕 ETuiBackend，
    非常见 bug 仍抛 backtrace；正常收尾后统一判，不扰释放顺序） }
  LEnterFailed: Boolean;
  LEnterErr: string;

  { K93：候选根追加（去重交给 TProjectRegistry 构建期） }
  procedure AddRoot(const R: string);
  begin
    if R = '' then
      Exit;
    System.SetLength(LRoots, LN + 1);
    LRoots[LN] := R;
    Inc(LN);
  end;

begin
  { B170 fail-closed: stdout 非终端直接干净退出 2，不进装配（装配含会话
    落盘与 stdin 交互确认，无终端下全是副作用噪音）；ACfgObj 所有权随早退
    释放（Free nil-safe）。stdin 坏等残余进入失败由 Lp.Run 侧窄捕兜底。 }
  if not platform_console_is_terminal(STDOUT_FD) then
  begin
    WriteLn(StdErr, 'error: tui requires a terminal (stdout is not a TTY)');
    ACfgObj.Free;
    Exit(2);
  end;
  LEnterFailed := False;
  LEnterErr := '';
  Guard.Init;
  Guard.Enter;
  try
    try
      Th := TuiThemeBuild(AThemeId);
      Sess := TuiSession.Create(Th);
      try
  { 呈现设置取缺省（nil 等价）；运行时装配经不透明桥，不直读 config }
  Sess.ConfigureStatusCommand('', GetCwd, CODE888_INTERVAL_DEFAULT_SEC);
  Sess.UpdateViewport(Sess.State.View.Width, Sess.State.View.Height);
  Sess.ApplyClipboard(csAuto);
  LBinds := DefaultKeybinds;
  Sess.SetKeybinds(LBinds);
  { 信任档位确认下沉 policy（只读装配：生效串经 policy 解析确认后注入桥） }
  LProfileOverride := ResolveTrustedProfileOverride(TConfig(ACfgObj));
  Br := TRuntimeBridge.Create(Code888Home, GetCwd, ACfgObj, LProfileOverride);
  BrPort := Br;
  { K93：多根注册表装配——cwd + 其 git 项目身份根（K95 起 linked worktree
    经 common dir 归一：worktree 启动自动并入主仓根，双向互见；主仓场景
    行为不变）+ config `session.project_roots` 显式登记（policy 纯函数，
    R7 恢复：ea82c9b 去 config 重构误删此腿致 e2e-move-changes 恒红）。
    管理器初始化失败 → 不装配（move fail-closed，TUI 照常） }
  GM := NewGitManager;
  if GM.Initialize then
  begin
    LN := 0;
    SetLength(LRoots, 0);
    AddRoot(GetCwd);
    AddRoot(ResolveProjectKeys(GM, GetCwd).IdentityRoot);
    LRootsCfg := ResolveProjectRoots(TConfig(ACfgObj));
    for LI := 0 to System.Length(LRootsCfg) - 1 do
      AddRoot(LRootsCfg[LI]);
    Br.SetProjectRoots(GM, LRoots);
  end;
  Sess.OnPickerDelete := @Br.DeleteSessionById;   { 刀 62 两段式删除出口 }
  Sess.OnPickerRename := @Br.RenameSessionById;   { K84 重命名子模态出口 }
  Sess.OnPickerMove := @Br.MoveSessionById;       { K93 跨根迁移子模态出口 }
  try
    Lp := TuiAppLoop.Create(Sess, BrPort, Th);
    try
      { S38+：请求 DECSET 2004 bracketed paste——终端粘贴整包落地
        （core 默认 off；开启后粘贴不再逐字符触发快捷键） }
      LO := Lp.TerminalOptions;
      LO.BracketedPaste := True;
      Lp.TerminalOptions := LO;
      try
        Lp.Run;
      except
        { B170 兜底：stdout 是终端但进入仍失败（如 stdin 不可 raw 化）——
          干净退出 2，词面沿用 core 原文不臆造；释放顺序照常走完再判 }
        on E: ETuiBackend do
        begin
          LEnterFailed := True;
          LEnterErr := E.Message;
        end;
      end;
    finally
      Lp.Free;
    end;
  finally
    Br.Free;
    BrPort := nil;
  end;
      finally
        Sess.Free;
      end;
    finally
      { 不透明配置消费完毕（桥各 NewBound 已读）；cli 移交后不再持有 }
      ACfgObj.Free;
    end;
    if LEnterFailed then
    begin
      WriteLn(StdErr, 'error: tui: ', LEnterErr);
      Exit(2);
    end;
    Result := 0;
  finally
    Guard.Leave;
  end;
end;

end.