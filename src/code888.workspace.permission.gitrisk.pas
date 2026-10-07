unit code888.workspace.permission.gitrisk;

{**
 * workspace/permission.gitrisk — git 调用风险纯分类（D-Deep8）。
 * 单职责：21 只读动词表 + 危险选项表 + -C 词法链 + 配置条目谓词；
 * 无 IO（纯字符串判定；仓库扫描由 runtime 有 IO 层填充状态后查表）。
 * 目标拆分：原 workspace.permission 内 git 风险门下沉至此（ws-base 叶）；
 * permission 仅类型别名 + inline 薄转发；StrategyExec 语义不动。
 * 纯依赖：nextpas.core.*；永不 uses workspace.permission（防循环）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.path,
  nextpas.core.text,
  nextpas.core.text.compare;

type
  { D-Deep8: git 调用风险分级（纯函数 GitCommandRisk/GitCommandInfo 输出）。
    grNotGit：非 git 主名——风险门不适用。
    grReadOnly：git 只读子命令（21 表精确命中）+ 无危险选项 + 无全局参数重定向
      ——锚 grok exec_risk.rs SAFE_GIT_SUBCOMMANDS/GIT_QUERY_UNSAFE_OPTIONS。
    grUnsafe：其余一切（写/管理子命令、config 注入 -c/--config-env、仓库重定向
      --git-dir/--work-tree、-C 目标无法静态解析、path-qualified/大小写变体、
      选项缩写）——fail-closed。锚 codex #39524「仓库配置能让只读 git 命令执行
      helper，git 参数不足以建立信任」。-C 本身建模良性（刀 43）：目标由上层
      按命令填充扫描（GitTargetStatuses），解析失败才回落 grUnsafe。 }
  TGitCommandRisk = (grNotGit, grReadOnly, grUnsafe);

  { D-Deep8（刀 43）: git 命令解析结果——风险分级 + -C 目标词法链（顺序 chdir
    语义：绝对操作数重置、相对操作数 '/' 拼接；'' = 无 -C）。CTarget 供上层
    （有 IO 的 runtime）按自己的根解析到绝对路径后扫描目标仓库配置。 }
  TGitCommandInfo = record
    Risk: TGitCommandRisk;
    CTarget: string;
  end;

  { D-Deep8: 环境仓库配置执行风险（上层在**有 IO** 的上下文扫描后填充；
    permission 自己不调 IO——不变量 §5 不变，模式同 D-Deep6 canonical_root）。
    gcsUnknown（0 值）：未扫描——按有风险对待（fail-closed）；
    gcsClean：扫描过且无执行风险（fsmonitor/diff 驱动/alias=!/include 等）；
    gcsRisky：扫描发现执行风险。 }
  TGitConfigStatus = (gcsUnknown, gcsClean, gcsRisky);

  { D-Deep8（刀 43）: -C 目标 → 仓库配置状态（词法 CTarget 为键；上层有 IO
    按命令填充。键与 GitCommandInfo.CTarget 一致——permission 纯查表不解析 IO）。 }
  TGitTargetStatus = record
    Target: string;
    Status: TGitConfigStatus;
  end;
  TGitTargetStatusArray = array of TGitTargetStatus;

{ 从 Exec 输入提取命令主名：首 token；含路径时取 base。空输入 → '' }
function ExecCommandPrincipal(const Input: string): string;
{ F-F：同引号感知分词取前两段（principal + 次 token；未闭合引号 → 空数组，
  与 Principal 的 fail-closed 同语义；路径段取 base，与 Principal 一致）。 }
function ExecCommandTokens(const Input: string): TStringArray;

{ D-Deep8（刀 43）: git 命令解析（纯函数，无 IO）——风险分级 + -C 目标词法链。
  与 GitCommandRisk 同分类逻辑；额外产出 CTarget：所有子命令前 -C 操作数按
  顺序 chdir 语义拼接（绝对操作数重置、相对操作数 '/' 拼接），供上层有 IO
  的层解析到绝对根后扫描目标仓库配置（GitTargetStatuses）。-C 裸 token 缺值 /
  操作数非静态（含 $/` 展开、'-' 开头）→ grUnsafe（fail-closed，目标无法确定）。
  锚 grok exec_risk.rs git_effective_cwd + is_static_path_operand。 }
function GitCommandInfo(const ACommand: string): TGitCommandInfo;

{ D-Deep8: git 调用风险分级（纯函数，无 IO）。薄包装 GitCommandInfo.Risk。
  grNotGit：命令主名非 git；grReadOnly：git 只读子命令精确命中 21 表
    + 无 GIT_QUERY_UNSAFE_OPTIONS 危险选项（含唯一缩写前缀 fail-closed）
    + 无任何全局参数重定向（-c/--config-env/--git-dir/--work-tree/-C 解析失败/
    未建模选项）；
  grUnsafe：其余全部（fail-closed）。
  锚 grok exec_risk.rs（SAFE_GIT_SUBCOMMANDS 21 动词 + GIT_QUERY_UNSAFE_OPTIONS
  + git_safe_query_verb_index 全局扫描）+ codex #39524。 }
function GitCommandRisk(const ACommand: string): TGitCommandRisk;

{ D-Deep8: 单条 git 配置条目是否携带执行风险（纯字符串判定，无 IO——供上层
  有 IO 的扫描器逐条调用，锚 grok local_git_config_entry_is_exec）：
  - core.fsmonitor：值非布尔字面量（true/yes/on/1/false/no/off/0）→ 命令路径 → 风险
  - diff.external / diff.<x>.command|textconv|external → 风险
  - alias.<只读动词> 且值以 '!' 开头 → 风险（把只读动词遮蔽成 shell 命令）
  条目名大小写不敏感（git 语义），判定前小写化。 }
function GitConfigEntryIsExecRisk(const AName, AValue: string): Boolean;

implementation

function ExecCommandPrincipal(const Input: string): string;
var
  S: string;
  I: Integer;
  InS, InD, SawSpace: Boolean;
  Cur: string;
begin
  { B26：与 ToolExec 的 TokenizeCommandLine 同语义取首 token（引号感知）——
    旧实现按空白硬切，`"git" status` 得主名 `"git"`（执行侧 argv[0] 却是 git），
    裁决与执行分叉（allowlist 误拒合法引用命令）。未闭合引号 → ''（执行侧
    整行非法，两侧一致 fail-closed；须整行扫描——首空格即 Break 会漏看
    后续未闭合引号，`echo "unclosed` 即误判主名 echo）。 }
  S := Trim(Input);
  if S = '' then
    Exit('');
  InS := False;
  InD := False;
  SawSpace := False;
  Cur := '';
  for I := 1 to Length(S) do
  begin
    if InS then
    begin
      if S[I] = '''' then
        InS := False
      else if not SawSpace then
        Cur := Cur + S[I];
    end
    else if InD then
    begin
      if S[I] = '"' then
        InD := False
      else if not SawSpace then
        Cur := Cur + S[I];
    end
    else if S[I] = '''' then
      InS := True
    else if S[I] = '"' then
      InD := True
    else if S[I] in [' ', #9, #10, #13] then
      SawSpace := True
    else if not SawSpace then
      Cur := Cur + S[I];
  end;
  if InS or InD then
    Exit('');
  { 含路径时取 base（/usr/bin/ls → ls；"..." 已在扫描期剥除） }
  if (Pos('/', Cur) > 0) or (Pos('\', Cur) > 0) then
    Result := PathBase(Cur)
  else
    Result := Cur;
end;

{ F-F：与 Principal 同分词器取前两段（次段同样剥引号/取 base；链式符号
  不在此判定——调用方先 HasCommandChain fail-closed）。 }
function ExecCommandTokens(const Input: string): TStringArray;
var
  S, Cur, Tok: string;
  I: Integer;
  InS, InD: Boolean;
  Toks: TStringArray;

  procedure Flush;
  begin
    if Cur = '' then
      Exit;
    Tok := Cur;
    Cur := '';
    if (Pos('/', Tok) > 0) or (Pos('\', Tok) > 0) then
      Tok := PathBase(Tok);
    SetLength(Toks, Length(Toks) + 1);
    Toks[High(Toks)] := Tok;
  end;
begin
  Result := nil;
  Toks := nil;
  S := Trim(Input);
  if S = '' then
    Exit;
  InS := False;
  InD := False;
  Cur := '';
  for I := 1 to Length(S) do
  begin
    if InS then
    begin
      if S[I] = '''' then
        InS := False
      else
        Cur := Cur + S[I];
    end
    else if InD then
    begin
      if S[I] = '"' then
        InD := False
      else
        Cur := Cur + S[I];
    end
    else if S[I] = '''' then
      InS := True
    else if S[I] = '"' then
      InD := True
    else if S[I] in [' ', #9, #10, #13] then
      Flush
    else
      Cur := Cur + S[I];
  end;
  if InS or InD then
    Exit(nil);
  Flush;
  if Length(Toks) > 2 then
    SetLength(Toks, 2);
  Result := Toks;
end;

{ grok SAFE_GIT_SUBCOMMANDS 21 个只读查询动词（单一真源；新增只读动词在此登记）：
  status/branch/log/diff/ls-files/show/rev-parse/blame/grep/describe/merge-base/
  check-ignore/check-attr/cat-file/ls-tree/show-ref/for-each-ref/rev-list/name-rev/
  count-objects/shortlog }
const
  kGitSafeSubcommands: array[0..20] of string = (
    'status', 'branch', 'log', 'diff', 'ls-files', 'show', 'rev-parse', 'blame',
    'grep', 'describe', 'merge-base', 'check-ignore', 'check-attr', 'cat-file',
    'ls-tree', 'show-ref', 'for-each-ref', 'rev-list', 'name-rev',
    'count-objects', 'shortlog');

{ grok GIT_QUERY_UNSAFE_OPTIONS：让只读动词执行仓库配置内容驱动/写任意路径的选项。
  --filters/--textconv 跑 filter.*.smudge / diff.*.textconv（smudge 在环境扫描范围外）、
  --ext-diff 跑外部 diff 驱动、--output 写任意文件、--open-files-in-pager 执行 pager。
  每个 SAFE_GIT_SUBCOMMANDS 动词统一适用；git grep 短附加 -O<cmd> 另特判。 }
  kGitQueryUnsafeOptions: array[0..4] of string = (
    '--filters', '--textconv', '--output', '--ext-diff', '--open-files-in-pager');

{ grok git_query_option_is_unsafe：git 接受唯一缩写长选项，任何 `--` 词（`=` 前、
  ≥3 字符）命中表项前缀即 fail-closed——`git grep --text` 与 --textconv 冲突也提示。 }
function GitQueryOptionUnsafe(const W: string): Boolean;
var
  Flag: string;
  EqPos: Integer;
  I: Integer;
begin
  EqPos := Pos('=', W);
  if EqPos > 0 then
    Flag := Copy(W, 1, EqPos - 1)
  else
    Flag := W;
  if Length(Flag) <= 2 then
    Exit(False);
  for I := Low(kGitQueryUnsafeOptions) to High(kGitQueryUnsafeOptions) do
    if Copy(kGitQueryUnsafeOptions[I], 1, Length(Flag)) = Flag then
      Exit(True);
  Result := False;
end;

{ 按空白切分整行 token（无 shell 解析——保守 fail-closed，不建模引号）。 }
procedure SplitWords(const S: string; var Words: TStringArray);
var
  I, N: Integer;
begin
  N := 0;
  I := 1;
  while I <= Length(S) do
  begin
    while (I <= Length(S)) and (S[I] in [' ', #9, #10, #13]) do
      Inc(I);
    if I > Length(S) then
      Break;
    SetLength(Words, N + 1);
    Words[N] := '';
    while (I <= Length(S)) and not (S[I] in [' ', #9, #10, #13]) do
    begin
      Words[N] := Words[N] + S[I];
      Inc(I);
    end;
    Inc(N);
  end;
end;

{ -C 操作数静态性（锚 grok is_static_path_operand）：非空、非 '-'、非 '-' 开头、
  无 $/` 展开——否则目标无法静态确定（fail-closed） }
function GitStaticPathOperand(const P: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if P = '' then
    Exit;
  if (P = '-') or (P[1] = '-') then
    Exit;
  for I := 1 to Length(P) do
    if (P[I] = '$') or (P[I] = '`') then
      Exit;
  Result := True;
end;

{ -C 目标词法链拼接（锚 grok join_cwd：PathBuf::join 遇绝对路径重置） }
function JoinCTarget(const ABase, AOperand: string): string;
begin
  if (Length(AOperand) > 0) and (AOperand[1] = '/') then
    Result := AOperand
  else if ABase = '' then
    Result := AOperand
  else
    Result := ABase + '/' + AOperand;
end;

function GitCommandInfo(const ACommand: string): TGitCommandInfo;
var
  Words: array of string;
  First, Verb, Attached: string;
  I: Integer;
begin
  Result.Risk := grNotGit;
  Result.CTarget := '';
  SplitWords(Trim(ACommand), Words);
  if Length(Words) = 0 then
    Exit;
  First := Words[0];
  { 命令首 token 必须字面 'git'：path-qualified（/usr/bin/git）→ grUnsafe
    ——锚 grok「path-qualified or case-variant 'git' binaries fail closed——
    a different binary of the same basename must not ride the allowlist」。 }
  if First <> 'git' then
  begin
    if ExecCommandPrincipal(ACommand) = 'git' then
      Result.Risk := grUnsafe;
    Exit;
  end;
  { 全局参数扫描（子命令之前）：-C 建模良性（刀 43：目标提取给上层扫描，
    目标无法静态确定才 fail-closed）；--no-pager/-P 良性；其余选项
    （-c/--config-env/--git-dir/--work-tree/未建模）→ grUnsafe。 }
  I := 1;
  Verb := '';
  while I < Length(Words) do
  begin
    if (Words[I] = '-') or (Words[I] = '--') or
      ((Length(Words[I]) > 0) and (Words[I][1] = '-')) then
    begin
      if (Words[I] = '--no-pager') or (Words[I] = '-P') then
      begin
        Inc(I);
        Continue;
      end;
      if Words[I] = '-C' then
      begin
        { -C <dir>：下一词为目标；缺值/非静态 → fail-closed }
        if I + 1 >= Length(Words) then
        begin
          Result.Risk := grUnsafe;
          Exit;
        end;
        if not GitStaticPathOperand(Words[I + 1]) then
        begin
          Result.Risk := grUnsafe;
          Exit;
        end;
        Result.CTarget := JoinCTarget(Result.CTarget, Words[I + 1]);
        Inc(I, 2);
        Continue;
      end;
      if Copy(Words[I], 1, 2) = '-C' then
      begin
        { -C<dir> 附加形式；非静态 → fail-closed }
        Attached := Copy(Words[I], 3, Length(Words[I]) - 2);
        if not GitStaticPathOperand(Attached) then
        begin
          Result.Risk := grUnsafe;
          Exit;
        end;
        Result.CTarget := JoinCTarget(Result.CTarget, Attached);
        Inc(I);
        Continue;
      end;
      Result.Risk := grUnsafe;
      Exit;
    end;
    Verb := Words[I];
    Break;
  end;
  if Verb = '' then
  begin
    { 无子命令（git 裸跑 / git --version）→ fail-closed }
    Result.Risk := grUnsafe;
    Exit;
  end;
  { 子命令必须精确命中 21 表（git 接受唯一缩写，缩写不在表 → grUnsafe）。 }
  Result.Risk := grUnsafe;
  for I := Low(kGitSafeSubcommands) to High(kGitSafeSubcommands) do
    if Verb = kGitSafeSubcommands[I] then
    begin
      Result.Risk := grReadOnly;
      Break;
    end;
  if Result.Risk <> grReadOnly then
    Exit;
  { 危险选项全词扫描（含子命令后）：--filters/--textconv/--output/--ext-diff/
    --open-files-in-pager + 唯一缩写前缀；git grep 短附加 -O<cmd> 特判。 }
  for I := 1 to High(Words) do
  begin
    if GitQueryOptionUnsafe(Words[I]) then
    begin
      Result.Risk := grUnsafe;
      Exit;
    end;
    if (Verb = 'grep') and (Copy(Words[I], 1, 2) = '-O') then
    begin
      Result.Risk := grUnsafe;
      Exit;
    end;
  end;
end;

function GitCommandRisk(const ACommand: string): TGitCommandRisk;
begin
  Result := GitCommandInfo(ACommand).Risk;
end;

{ git 布尔字面量（git_config parse_bool 同集）：true/yes/on/1/false/no/off/0 }
function GitBoolLiteral(const V: string): Boolean;
begin
  Result := (V = 'true') or (V = 'yes') or (V = 'on') or (V = '1') or
    (V = 'false') or (V = 'no') or (V = 'off') or (V = '0');
end;

function GitVerbIsSafe(const AVerb: string): Boolean;
var
  I: Integer;
begin
  for I := Low(kGitSafeSubcommands) to High(kGitSafeSubcommands) do
    if AVerb = kGitSafeSubcommands[I] then
      Exit(True);
  Result := False;
end;

function GitConfigEntryIsExecRisk(const AName, AValue: string): Boolean;
var
  LName, LRest, V: string;
begin
  Result := False;
  LName := LowerCase(Trim(AName));
  V := Trim(AValue);
  if V = '' then
    Exit;
  if LName = 'core.fsmonitor' then
  begin
    { 布尔字面量 = 内置开启（无风险）；其他非空值 = 命令路径 }
    Result := not GitBoolLiteral(LowerCase(V));
    Exit;
  end;
  if LName = 'diff.external' then
    Exit(True);
  if Copy(LName, 1, 5) = 'diff.' then
  begin
    LRest := Copy(LName, 6, Length(LName) - 5);
    if TextEndsWith(LRest, '.command') or TextEndsWith(LRest, '.textconv') or
      TextEndsWith(LRest, '.external') then
      Exit(True);
  end;
  if Copy(LName, 1, 6) = 'alias.' then
  begin
    LRest := Copy(LName, 7, Length(LName) - 6);
    { 只遮蔽只读动词的 alias=!cmd 才是风险（grok：alias.<safe verb> + ! 前缀）}
    if (Copy(V, 1, 1) = '!') and GitVerbIsSafe(LRest) then
      Exit(True);
  end;
end;

end.
