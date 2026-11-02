unit code888.tui.terminal.fix;

{**
 * tui.terminal.fix — P2-163 终端 doctor 修复执行面（dry-run → 显式确认 → 持久文件）。
 *
 * 边界：
 *  - 纯面：路径优先级、缺行判定、合并文本、预览行、回执文案（零 IO）。
 *  - IO 面：只写 tmux **持久配置文件**（不改 live server、不代跑 source-file）。
 *  - 拒绝写（AConfirm=False）在任何 IO 之前返回，保证零副作用。
 *
 * 对照（三仓）：
 *  - grok `terminal/tmux_probe.rs`：只读探测 tmux 选项能力，不改运行态；
 *    持久配置走用户配置文件。→ 借「只改持久文件」。
 *  - codex `cli/doctor.rs`：报告式诊断，默认不改系统。→ 借「默认只读」。
 *  - opencode：无终端 doctor 面。→ 无可借。
 *
 * 与 `code888.tui.terminal` 的分工：诊断/分级/命令文本仍是 terminal 单源；
 * 本单元只做「把命令落进 tmux 持久配置」的决策与写入，不复制任何诊断判据。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.fs.base,
  nextpas.core.text.conv,
  code888.tui.terminal;

type
  { 写入结果（Kind 决定回执；Added = 本次实际追加的配置行数）。 }
  TDoctorApplyKind = (dakRefused, dakNoop, dakAlready, dakWritten, dakFailed);
  TDoctorApplyResult = record
    Kind: TDoctorApplyKind;
    Added: Integer;
    Path: string;
  end;

{ 纯路径优先级（tmux 读取顺序：~/.tmux.conf 优先，其后 XDG；均不存在则建
  ~/.tmux.conf）。AXdg 非绝对路径按 XDG 规范忽略。AHome 空 → 空串（不可写）。 }
function TuiDoctorPickConfigPath(const AHome, AXdg: string;
  AHasHomeConf, AHasXdgConf, AHasXdgDefault: Boolean): string;

{ 解析实际可写路径（stat 三项存在性后转纯优先级；零写）。 }
function TuiDoctorResolveConfigPath(const AHome, AXdg: string): string;

{ 缺行判定（按 trim 后精确等值；返回 ALine 中尚未出现的行，保序去重）。 }
function TuiDoctorMissingLines(const AExisting, ALines: TStringArray):
  TStringArray;

{ 合并文本：保留原内容，必要时补行尾换行，再追加注释头与缺行。
  不做任何 IO；AExisting 空 = 新文件。 }
function TuiDoctorMergeText(const AExisting: string;
  const ALines: TStringArray): string;

{ dry-run 预览行（issue 分级 + 命令 + 目标路径；顺序 = 诊断优先级）。 }
function TuiDoctorRows(const AIssues: TuiTermDoctorIssueSet;
  const APath: string): TStringArray;

{ 执行：AConfirm=False 直接 dakRefused（零 IO）；issues 空 = dakNoop；
  全部已存在 = dakAlready（不写、不动 mtime）；否则原子写持久文件。 }
function TuiDoctorApply(const APath: string;
  const AIssues: TuiTermDoctorIssueSet; AConfirm: Boolean):
  TDoctorApplyResult;

{ 回执文案（单源；UI 只消费）。 }
function TuiDoctorApplyNote(const AResult: TDoctorApplyResult): string;

{ 产品面提示过滤：返回「修复命令尚未全部落盘」的 issue（启动行用）。
  路径空/文件不存在/读失败 = 原样返回（不能确认已配置，宁可提示）；
  读取上限与写入面同源（>1MiB 不读，按未确认处理）。 }
function TuiDoctorPendingIssues(const AIssues: TuiTermDoctorIssueSet;
  const APath: string): TuiTermDoctorIssueSet;

implementation

const
  { doctor 写入段注释头（幂等：全部行已在则整段不写）。 }
  kDoctorSection = '# code888 doctor: terminal capability fixes';
  { 读入上限：tmux.conf 正常远小于此；超帽按失败处理，绝不截断用户配置。 }
  kDoctorReadCap = 1024 * 1024;

function TuiDoctorPickConfigPath(const AHome, AXdg: string;
  AHasHomeConf, AHasXdgConf, AHasXdgDefault: Boolean): string;
begin
  Result := '';
  if AHome = '' then
    Exit;
  if AHasHomeConf then
    Exit(PathJoin2(AHome, '.tmux.conf'));
  if (AXdg <> '') and (AXdg[1] = '/') and AHasXdgConf then
    Exit(PathJoin2(AXdg, 'tmux/tmux.conf'));
  if AHasXdgDefault then
    Exit(PathJoin2(AHome, '.config/tmux/tmux.conf'));
  { 三项皆无：建传统主文件（tmux 文档 FILES 首项，最不易被忽略）。 }
  Result := PathJoin2(AHome, '.tmux.conf');
end;

function TuiDoctorResolveConfigPath(const AHome, AXdg: string): string;
begin
  Result := '';
  if AHome = '' then
    Exit;
  Result := TuiDoctorPickConfigPath(AHome, AXdg,
    Exists(PathJoin2(AHome, '.tmux.conf')),
    (AXdg <> '') and (AXdg[1] = '/') and Exists(PathJoin2(AXdg, 'tmux/tmux.conf')),
    Exists(PathJoin2(AHome, '.config/tmux/tmux.conf')));
end;

function TrimLine(const S: string): string;
var
  L, R: Integer;
begin
  L := 1;
  R := Length(S);
  while (L <= R) and ((S[L] = ' ') or (S[L] = #9) or (S[L] = #13)) do
    Inc(L);
  while (R >= L) and ((S[R] = ' ') or (S[R] = #9) or (S[R] = #13)) do
    Dec(R);
  Result := Copy(S, L, R - L + 1);
end;

function TuiDoctorMissingLines(const AExisting, ALines: TStringArray):
  TStringArray;
var
  I, J, N: Integer;
  LLine: string;
  LFound: Boolean;
begin
  Result := nil;
  N := 0;
  for I := 0 to System.Length(ALines) - 1 do
  begin
    LLine := TrimLine(ALines[I]);
    if LLine = '' then
      Continue;
    LFound := False;
    for J := 0 to System.Length(AExisting) - 1 do
      if TrimLine(AExisting[J]) = LLine then
      begin
        LFound := True;
        Break;
      end;
    if LFound then
      Continue;
    LFound := False;
    for J := 0 to N - 1 do
      if TrimLine(Result[J]) = LLine then
      begin
        LFound := True;
        Break;
      end;
    if LFound then
      Continue;
    System.SetLength(Result, N + 1);
    Result[N] := LLine;
    Inc(N);
  end;
end;

function TuiDoctorMergeText(const AExisting: string;
  const ALines: TStringArray): string;
var
  I: Integer;
  LNeedLf: Boolean;
begin
  Result := AExisting;
  if System.Length(ALines) = 0 then
    Exit;
  LNeedLf := (Result <> '') and (Result[Length(Result)] <> #10);
  if LNeedLf then
    Result := Result + #10;
  if Result <> '' then
    Result := Result + #10;
  Result := Result + kDoctorSection + #10;
  for I := 0 to System.Length(ALines) - 1 do
    Result := Result + ALines[I] + #10;
end;

function TuiDoctorRows(const AIssues: TuiTermDoctorIssueSet;
  const APath: string): TStringArray;
var
  I, J, N: Integer;
  LIssue: TuiTermDoctorIssue;
  LCmds: TStringArray;
  LTag: string;
begin
  Result := nil;
  N := 0;
  for I := 0 to Ord(High(TuiTermDoctorIssue)) do
  begin
    LIssue := TuiTermDoctorIssue(I);
    if (LIssue = tdiNone) or (not (LIssue in AIssues)) then
      Continue;
    case TuiTermDoctorSeverity(LIssue) of
      1: LTag := 'warn: ';
      else LTag := 'fail: ';
    end;
    System.SetLength(Result, N + 1);
    Result[N] := LTag + TuiTermDoctorIssueName(LIssue) + ' — ' +
      TuiTermDoctorTmuxHint(LIssue);
    Inc(N);
    LCmds := TuiTermDoctorFixCommands(LIssue);
    for J := 0 to System.Length(LCmds) - 1 do
    begin
      System.SetLength(Result, N + 1);
      Result[N] := '    + ' + LCmds[J];
      Inc(N);
    end;
  end;
  System.SetLength(Result, N + 1);
  if APath = '' then
    Result[N] := 'target: (unresolved: HOME is empty)'
  else
    Result[N] := 'target: ' + APath;
end;

function CollectCommands(const AIssues: TuiTermDoctorIssueSet): TStringArray;
var
  I, J, K, N: Integer;
  LIssue: TuiTermDoctorIssue;
  LCmds: TStringArray;
  LFound: Boolean;
begin
  Result := nil;
  N := 0;
  for I := 0 to Ord(High(TuiTermDoctorIssue)) do
  begin
    LIssue := TuiTermDoctorIssue(I);
    if (LIssue = tdiNone) or (not (LIssue in AIssues)) then
      Continue;
    LCmds := TuiTermDoctorFixCommands(LIssue);
    for J := 0 to System.Length(LCmds) - 1 do
    begin
      LFound := False;
      for K := 0 to N - 1 do
        if Result[K] = LCmds[J] then
        begin
          LFound := True;
          Break;
        end;
      if LFound then
        Continue;
      System.SetLength(Result, N + 1);
      Result[N] := LCmds[J];
      Inc(N);
    end;
  end;
end;

function SplitTextLines(const S: string): TStringArray;
var
  I, N, L: Integer;
begin
  Result := nil;
  N := 0;
  L := 1;
  for I := 1 to Length(S) do
    if S[I] = #10 then
    begin
      System.SetLength(Result, N + 1);
      Result[N] := Copy(S, L, I - L);
      Inc(N);
      L := I + 1;
    end;
  if L <= Length(S) then
  begin
    System.SetLength(Result, N + 1);
    Result[N] := Copy(S, L, Length(S) - L + 1);
  end;
end;

function TuiDoctorApply(const APath: string;
  const AIssues: TuiTermDoctorIssueSet; AConfirm: Boolean):
  TDoctorApplyResult;
var
  LCmds, LExistingLines, LMissing: TStringArray;
  LExisting, LMerged, LReal, LNext: string;
  LPerm: TFilePermission;
  LInfo: TFileInfo;
  LBuf: TBytes;
  I, LDepth: Integer;
begin
  Result := Default(TDoctorApplyResult);
  Result.Kind := dakFailed;
  Result.Added := 0;
  Result.Path := APath;
  { 拒绝写：任何 IO 之前返回（门测钉住零副作用）。 }
  if not AConfirm then
  begin
    Result.Kind := dakRefused;
    Exit;
  end;
  LCmds := CollectCommands(AIssues);
  if System.Length(LCmds) = 0 then
  begin
    Result.Kind := dakNoop;
    Exit;
  end;
  if APath = '' then
    Exit;
  try
    LExisting := '';
    LPerm := PermDefault;
    { 符号链接保留：原子写会换 inode，先逐级解析到最终目标再写。
      悬空链接同样保留（写穿到目标路径），不把链接替换成普通文件。 }
    LReal := APath;
    LDepth := 0;
    while IsSymlink(LReal) and (LDepth < 8) do
    begin
      LNext := Readlink(LReal);
      if LNext = '' then
        Exit;
      if LNext[1] <> '/' then
        LNext := PathJoin2(PathDir(LReal), LNext);
      LReal := LNext;
      Inc(LDepth);
    end;
    if IsSymlink(LReal) then
      Exit;
    if Exists(LReal) then
    begin
      LInfo := Stat(LReal);
      LPerm := LInfo.Permission;
      if not TryReadFileText(LReal, LExisting, kDoctorReadCap) then
        Exit;
    end;
    LExistingLines := SplitTextLines(LExisting);
    LMissing := TuiDoctorMissingLines(LExistingLines, LCmds);
    if System.Length(LMissing) = 0 then
    begin
      Result.Kind := dakAlready;
      Exit;
    end;
    LMerged := TuiDoctorMergeText(LExisting, LMissing);
    ForceDirectories(PathDir(LReal));
    System.SetLength(LBuf, Length(LMerged));
    for I := 1 to Length(LMerged) do
      LBuf[I - 1] := Byte(LMerged[I]);
    WriteAtomic(LReal, LBuf, LPerm);
    Result.Kind := dakWritten;
    Result.Added := System.Length(LMissing);
  except
    on E: Exception do
    begin
      Result.Kind := dakFailed;
      Result.Added := 0;
    end;
    on E: TObject do
    begin
      Result.Kind := dakFailed;
      Result.Added := 0;
    end;
  end;
end;

function TuiDoctorPendingIssues(const AIssues: TuiTermDoctorIssueSet;
  const APath: string): TuiTermDoctorIssueSet;
var
  I: Integer;
  LIssue: TuiTermDoctorIssue;
  LCmds, LLines, LMissing: TStringArray;
  LText, LReal: string;
begin
  Result := AIssues;
  if (APath = '') or (not Exists(APath)) then
    Exit;
  try
    LReal := APath;
    if IsSymlink(LReal) then
      LReal := PathRealPath(LReal);
    if not TryReadFileText(LReal, LText, kDoctorReadCap) then
      Exit;
    LLines := SplitTextLines(LText);
  except
    Exit;
  end;
  Result := [];
  for I := 0 to Ord(High(TuiTermDoctorIssue)) do
  begin
    LIssue := TuiTermDoctorIssue(I);
    if (LIssue = tdiNone) or (not (LIssue in AIssues)) then
      Continue;
    LCmds := TuiTermDoctorFixCommands(LIssue);
    LMissing := TuiDoctorMissingLines(LLines, LCmds);
    if System.Length(LMissing) > 0 then
      Include(Result, LIssue);
  end;
end;

function TuiDoctorApplyNote(const AResult: TDoctorApplyResult): string;
begin
  case AResult.Kind of
    dakRefused: Result := 'doctor: cancelled — no file written';
    dakNoop: Result := 'doctor: no fixable issue';
    dakAlready:
      Result := 'doctor: already configured — ' + AResult.Path + ' unchanged';
    dakWritten:
      Result := 'doctor: wrote ' + IntToStr(AResult.Added) + ' line(s) → ' +
        AResult.Path + ' (reload: tmux source-file ' + AResult.Path + ')';
    else
      if AResult.Path = '' then
        Result := 'doctor: write failed — HOME is empty (no target)'
      else
        Result := 'doctor: write failed — ' + AResult.Path;
  end;
end;

end.
