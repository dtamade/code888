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
  code888.config,
  code888.tui.theme,
  code888.workspace.permission;

type
  { 信任档位确认的读行回调（门测注入便捷函数；nil=core StdInReadLine） }
  TReadLineCallback = function(const AMaxLen: SizeUInt): string;

{ M13 S23: TUI 装配入口；ACfg 可选（cli 移交；nil=无配置）。
  config 由 LaunchTui 消费（TRuntimeBridge 内 ApplyConfig），末尾释放。 }
function LaunchTui(const AThemeId: TTuiThemeId; const ACfg: TConfig = nil): Integer;

{ M7×D19 刀 8: 信任档位启动确认——workspace/full-access 需交互确认
  （防误配放开权限；D-Deep7 后置刀——cli 直跑无交互先打 warning）。
  确认(y/Y/yes) → 原档位；拒绝/EOF/空 → ppReadOnly（fail-closed 降级，
  对齐 ParsePermissionProfile 非法回落）；非信任档位 → 原样。 }
function ConfirmTrustedProfile(const AProfile: TPermissionProfile;
  const AReadLine: TReadLineCallback = nil): TPermissionProfile;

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
  code888.version,
  code888.runtime,
  code888.tui.app.status,
  code888.tui.port,
  code888.tui.keybinds,
  code888.tui.session,
  code888.session,
  code888.tui.runtimeport,
  code888.tui.loop,
  code888.tui.terminal;

{ 门测注入的回调类型签名（implementation 定义，interface 用别名声明） }
function ConfirmTrustedProfile(const AProfile: TPermissionProfile;
  const AReadLine: TReadLineCallback): TPermissionProfile;
var
  L: string;
begin
  if (AProfile <> ppWorkspace) and (AProfile <> ppFullAccess) then
    Exit(AProfile);
  if AReadLine = nil then
    L := StdInReadLine(64)
  else
    L := AReadLine(64);
  L := Trim(L);
  if (L = 'y') or (L = 'Y') or (L = 'yes') or (L = 'YES') then
    Exit(AProfile);
  Exit(ppReadOnly);   { 拒绝/EOF/空 → fail-closed 降级 }
end;

function LaunchTui(const AThemeId: TTuiThemeId; const ACfg: TConfig): Integer;
var
  Th: TTuiTheme;
  Sess: TuiSession;
  Br: TRuntimeBridge;
  BrPort: IRuntimePort;
  Lp: TuiAppLoop;
  LO: TTerminalOptions;
  OrigP, ProfileP: TPermissionProfile;
  GM: IGitManager;
  LRoots, LRootsCfg: TStringArray;
  LN, LI: Integer;
  LCmd: string;
  LRefresh: Int64;
  LBinds: TKeybindMap;
  LKbAct: TKeybindAction;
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
    落盘与 stdin 交互确认，无终端下全是副作用噪音）；ACfg 所有权随早退
    释放（Free nil-safe）。stdin 坏等残余进入失败由 Lp.Run 侧窄捕兜底。 }
  if not platform_console_is_terminal(STDOUT_FD) then
  begin
    WriteLn(StdErr, 'error: tui requires a terminal (stdout is not a TTY)');
    ACfg.Free;
    Exit(2);
  end;
  LEnterFailed := False;
  LEnterErr := '';
  Guard.Init;
  Guard.Enter;
  try
    Th := TuiThemeBuild(AThemeId);
    Sess := TuiSession.Create(Th);
  { 刀 38：config `render_mermaid`（auto/on/off）→ TUI 初始设置——
    须在首次快照投影（loop OnInit → PollSnapshot）前注入，启动即生效 }
  if ACfg <> nil then
    Sess.ApplyRenderMermaid(ACfg.GetStr('render_mermaid'));
  { 刀 40：config `status_line`（builtin/off）+ `status_line_items`（段清单，
    宽容解析：未知段跳过、空 → 默认全套）→ 状态行设置（渲染消费；
    锚 grok `[ui.status_line]`）
    K108：+ `status_line_padding` 0..16/侧（钳制，锚 grok MAX_PADDING_PER_SIDE） }
  if ACfg <> nil then
    Sess.ApplyStatusLine(ParseStatusLineMode(ACfg.GetStr('status_line')),
      ParseStatusLineItems(ACfg.GetStrArray('status_line_items')),
      ClampStatusPadding(ACfg.GetInt('status_line_padding', CODE888_STATUS_PADDING_DEFAULT)));
  { K103：config `status_line_command` + `status_line_refresh` → 外进程状态段
    （钳 1..86400 缺省 10s；空命令=不启用 command 段，发射受 slCommand 活性门控） }
  if ACfg <> nil then
  begin
    LCmd := ACfg.GetStr('status_line_command');
    LRefresh := ACfg.GetInt('status_line_refresh', CODE888_INTERVAL_DEFAULT_SEC);
    if LRefresh < CODE888_INTERVAL_MIN_SEC then LRefresh := CODE888_INTERVAL_MIN_SEC else if LRefresh > CODE888_INTERVAL_MAX_SEC then LRefresh := CODE888_INTERVAL_MAX_SEC;
    Sess.ConfigureStatusCommand(LCmd, GetCwd, Integer(LRefresh));
    Sess.UpdateViewport(Sess.State.View.Width, Sess.State.View.Height);
  end
  else
  begin
    Sess.ConfigureStatusCommand('', GetCwd, CODE888_INTERVAL_DEFAULT_SEC);
    Sess.UpdateViewport(Sess.State.View.Width, Sess.State.View.Height);
  end;
  { 刀 48：config `clipboard`（auto/osc52/external/off）→ 复制通道设置——
    须在任何复制事件前注入（装配点即完成）；nil → auto 探测（core
    TClipboard.Detect：TERM/tmux/screen → OSC52，否则 wl-copy/xclip/…） }
  if ACfg <> nil then
    Sess.ApplyClipboard(ParseClipboardSetting(ACfg.GetStr('clipboard')))
  else
    Sess.ApplyClipboard(csAuto);
  { Wave 4 刀 16：config `keybinds.<动作>`（cancel/subview_next/scroll_top/
    scroll_bottom；未知动作/非法键值静默跳过沿默认；nil=默认表） }
  LBinds := DefaultKeybinds;
  if ACfg <> nil then
    for LKbAct := Low(TKeybindAction) to High(TKeybindAction) do
      TrySetKeybind(LBinds, KeybindActionName(LKbAct),
        ACfg.GetStr('keybinds.' + KeybindActionName(LKbAct), ''));
  Sess.SetKeybinds(LBinds);
  { M7×D19 刀 8: 信任档位启动确认（进 TUI 前，终端正常模式）——
    workspace/full-access 需 y/N 确认；拒绝/EOF → 降级 read-only 注入 bridge }
  OrigP := PermissionProfileFromConfig(ACfg);
  if OrigP in [ppWorkspace, ppFullAccess] then
  begin
    WriteLn('permission.profile=', PermissionProfileToStr(OrigP),
      '（信任档位：write/meta 免确认）');
    ProfileP := ConfirmTrustedProfile(OrigP);
    if ProfileP = ppReadOnly then
      WriteLn('确认被拒绝，已降级为 read-only（fail-closed）');
  end
  else
    ProfileP := OrigP;
  Br := TRuntimeBridge.Create(Code888Home, GetCwd, ACfg, PermissionProfileToStr(ProfileP));
  BrPort := Br;
  { K93：多根注册表装配——cwd + 其 git 项目身份根（K95 起 linked worktree
    经 common dir 归一：worktree 启动自动并入主仓根，双向互见；主仓场景
    行为不变）+ config `session.project_roots` 显式登记（tools.exec_allowlist
    同款数组键通道）。管理器初始化失败 → 不装配（move fail-closed，TUI 照常） }
  GM := NewGitManager;
  if GM.Initialize then
  begin
    LN := 0;
    SetLength(LRoots, 0);
    AddRoot(GetCwd);
    AddRoot(ResolveProjectKeys(GM, GetCwd).IdentityRoot);
    if ACfg <> nil then
    begin
      LRootsCfg := ACfg.GetStrArray('session.project_roots');
      for LI := 0 to System.Length(LRootsCfg) - 1 do
        AddRoot(LRootsCfg[LI]);
    end;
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
      Sess.Free;
    end;
    { config 消费完毕（TRuntimeBridge 各 NewBound 已读）；cli 移交后不再持有 }
    ACfg.Free;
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