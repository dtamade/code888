unit code888.tui.scrollback.projection;

{**
 * Scrollback 投影门面（物理拆分 §5）：快照→块纯投影 + 增量指纹缓存 + 流尾 + 逻辑行映射。
 * 单一职责：消息投影与快照装配；行度量委托 layout，行渲染在 viewport，本单元不做渲染
 * （解增量投影与渲染耦合；Model 仅做编排委托）。
 * 零拷贝：块/行前缀复用（串引用计数+1），单次 SetLength 批量预分配；ToolUse 索引二分复用。
 * 资源：托管数组异常自动终结；缓存仅成功后更新，失败滞旧下次重走全量（路径完整）。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.ansi.parse,
  code888.protocol,
  code888.session,
  code888.tui.scrollback.types,
  code888.tui.scrollback.layout,
  code888.tui.scrollback.mermaid,
  code888.tui.mermaid.worker;

procedure SplitIntoLines(const AText: string; var ALines: TAnsiLineArray);
function MessageBlockCount(const AMsg: TMessage): Integer;
function StatusGlyph(const AKind: string): Char;
function StatusIsChanged(const AKind: string): Boolean;
{ R-B6/R-B12：工具失败摘要的「下一步动作」。分类表单源已下沉
  code888.tui.session.state.TuiToolFailureActionOf（R-B12：状态栏 banner
  与 sbError 摘要共用同一分类，消除双份）。本函数薄转发，纯函数、零 IO，
  常驻于 sbError 摘要，不被 reasoning 冲走。 }
function ToolFailureActionText(const AError: string): string;
procedure ProjectMessage(const ASnap: TSessionSnapshot; AIndex: Integer;
  AWrapWidth: Integer;
  var ABlocks: TScrollbackBlockArray; var ACount: Integer;
  AShowAfford: Boolean;
  const AFoldKeys: array of string;
  AWorker: TMermaidWorker = nil);

type
  { 增量投影缓存：已投影消息 Id 前缀 + 内容指纹 + 每消息块数 + 配置指纹。
    前缀命中（Id 与指纹双等）则后缀增量复用；同 id 内容变更即失配回退全量。
    字符串赋值仅引用计数+1（零字符拷贝）；单次 SetLength 前缀保留。 }
  TScrollbackProjCache = record
  private
    FIds: array of string;
    FHash: array of QWord;
    FMsgBlocks: array of Integer;
    { P2-169：每条消息的 fade 出生毫秒（-1 = 无）。全量重建按 Id 保留，
      新消息只在本轮盖章；首投影/换会话不淡入历史。 }
    FBorn: array of Int64;
    FWrap: Integer;
    FAfford: Boolean;
    FFoldKeys: array of string;
  public
    function HasCache: Boolean;
    function Count: Integer;
    function IsCfgDirty(AWrap: Integer; AShowAfford: Boolean;
      const AFoldKeys: array of string): Boolean;
    function KeepPrefix(const ASnap: TSessionSnapshot): Integer;
    function KeepBlockCount(AKeep: Integer): Integer;
    function BirthAt(AIndex: Integer): Int64;
    procedure RememberFull(const ASnap: TSessionSnapshot; AWrap: Integer;
      AShowAfford: Boolean; const AFoldKeys: array of string;
      ANowMs: Int64);
    procedure ExtendSuffix(const ASnap: TSessionSnapshot; AKeep: Integer;
      const ANewCnt: array of Integer; ANowMs: Int64);
    procedure SetBlockCount(AIndex, AValue: Integer);
    procedure Clear;
  end;

function ScrollbackMessageHash(const AMsg: TMessage): QWord;

{ 快照装配：脏检查 + messageId 前缀增量复用 + 流尾单块重建。
  投影经 ProjectMessageIndexed（快照级 ToolUse 索引批内复用）；
  行度量经 ALayout（单次 WrappedRowCount）；行渲染在 viewport，本单元不做。 }
procedure ScrollbackBuildSnapshot(const ASnap: TSessionSnapshot;
  var ABlocks: TScrollbackBlockArray; var ALayout: TScrollbackLayout;
  var AMermaid: TScrollbackMermaidFacade; var AProj: TScrollbackProjCache;
  const AThink, ATail: string; var AGen: Int64; ANowMs: Int64);

{ 逻辑行映射（低频显式跳转：拷贝/命中）：视口定位走 layout 二分 O(log n)，
  此处仅逻辑行↔块单遍 O(n)；零拷贝（索引运算，无行复制）。 }
function ScrollbackLogicalBase(const ABlocks: array of TScrollbackBlock;
  ABlock: Integer): Int64;
function ScrollbackBlockForLogical(const ABlocks: array of TScrollbackBlock;
  AGlobalLogicalRow: Int64): Integer;
function ScrollbackLogicalText(const ABlocks: array of TScrollbackBlock;
  ALogicalLine: Integer): string;
function ScrollbackLogicalCount(const ABlocks: array of TScrollbackBlock): Integer;
function ScrollbackViewToLogical(const ABlocks: array of TScrollbackBlock;
  var ALayout: TScrollbackLayout; AViewRow0: Int64; ARow, AX: Integer;
  out ALogicalLine, ACol: Integer): Boolean;

{ U7a checkpoint：冻结稳定前缀，只重渲 tail（越界钳制，纯函数） }
procedure ScrollbackCheckpointTail(AStableCount, ATotal: Integer;
  out TailFirst, TailCount: Integer);
{ U7a 冻结判据：世代一致且稳定边界合法（与 ScrollbackBuildSnapshot 世代守卫同源） }
function ScrollbackCheckpointIsFrozen(AStableCount, ATotal: Integer;
  AKnownGen, ACurrentGen: Int64): Boolean;

implementation

uses
  nextpas.core.checksum.fnv64,
  nextpas.core.tui.style,
  nextpas.core.text.width,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.shared.textfit,
  code888.version,
  code888.tui.img;

procedure SplitIntoLines(const AText: string; var ALines: TAnsiLineArray);
var
  P, Q: Integer;
  LSeg: string;
  LCount, LCap: Integer;
begin
  LCount := System.Length(ALines);
  LCap := LCount;
  P := 1;
  while P <= System.Length(AText) do
  begin
    Q := P;
    while (Q <= System.Length(AText)) and (AText[Q] <> #10) do
      Inc(Q);
    LSeg := System.Copy(AText, P, Q - P);
    if (System.Length(LSeg) > 0) and (LSeg[System.Length(LSeg)] = #13) then
      System.Delete(LSeg, System.Length(LSeg), 1);
    if LCount >= LCap then
    begin
      LCap := LCap * 2 + 16;
      System.SetLength(ALines, LCap);
    end;
    ALines[LCount].Chars := LSeg;
    Inc(LCount);
    P := Q + 1;
  end;
  if LCount = 0 then
  begin
    System.SetLength(ALines, 1);
    ALines[0].Chars := '';
  end
  else
    System.SetLength(ALines, LCount);
end;

function MessageBlockCount(const AMsg: TMessage): Integer;
var
  I: Integer;
  LSegLines: Integer;
  LHaveRun: Boolean;
  LRunThink: Boolean;
begin
  case AMsg.Role of
    mrAssistant:
      begin
        Result := 0;
        LSegLines := 0;
        LHaveRun := False;
        LRunThink := False;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
          case AMsg.Parts[I].Kind of
            pkToolUse:
              begin
                if LSegLines > 0 then
                  Inc(Result);
                LSegLines := 0;
                LHaveRun := False;
                Inc(Result);
              end;
            pkText, pkThinking:
              begin
                if LHaveRun and
                  ((AMsg.Parts[I].Kind = pkThinking) <> LRunThink) then
                begin
                  if LSegLines > 0 then
                    Inc(Result);
                  LSegLines := 0;
                end;
                LHaveRun := True;
                LRunThink := AMsg.Parts[I].Kind = pkThinking;
                if AMsg.Parts[I].Text <> '' then
                  Inc(LSegLines);
              end;
            pkImage:
              begin
                if LSegLines > 0 then
                  Inc(Result);
                LSegLines := 0;
                LHaveRun := False;
                Inc(Result);
              end;
            else
              ;
          end;
        if LSegLines > 0 then
          Inc(Result);
      end;
    else
      begin
        Result := 0;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
          case AMsg.Parts[I].Kind of
            pkText, pkThinking:
              if AMsg.Parts[I].Text <> '' then
                Result := 1;
            pkImage:
              Result := 1;
            pkToolResult:
              Result := 1;
            else
              ;
          end;
      end;
  end;
end;

{ D5 类型化工具结果：Id 配对 + 摘要前插 + JSON 物化。
  摘要恒首行 → 既有折叠预算天然保留摘要 + 头部原文。
  工具名字面量对照 code888.tools.base 注册表（tui 不依赖 tools 模块）。 }

const
  kToolSummaryWidth = 120;
  kToolPreviewMaxLines = 2000;

type
  TToolUseEntry = record
    Id: string;
    Name: string;
    Input: TOwnedJson;
  end;
  TToolUseIndex = array of TToolUseEntry;

{ 快照级 ToolUse Id 索引：单次扫描常驻批量复用。
  字符串赋值仅引用计数+1（零字符拷贝）；排序交换引用，二分零拷贝；
  托管数组异常自动终结（路径完整）。 }
procedure SortToolUseIndex(var AIndex: TToolUseIndex);
  procedure QuickSort(L, R: Integer);
  var
    I, J: Integer;
    P: string;
    T: TToolUseEntry;
  begin
    I := L; J := R; P := AIndex[(L + R) div 2].Id;
    repeat
      while AIndex[I].Id < P do Inc(I);
      while AIndex[J].Id > P do Dec(J);
      if I <= J then
      begin
        T := AIndex[I]; AIndex[I] := AIndex[J]; AIndex[J] := T;
        Inc(I); Dec(J);
      end;
    until I > J;
    if L < J then QuickSort(L, J);
    if I < R then QuickSort(I, R);
  end;
begin
  if System.Length(AIndex) > 1 then
    QuickSort(0, System.Length(AIndex) - 1);
end;

procedure BuildToolUseIndex(const ASnap: TSessionSnapshot;
  out AIndex: TToolUseIndex);
var
  I, J, C, Cap: Integer;
begin
  AIndex := nil;
  C := 0; Cap := 0;
  for I := 0 to System.Length(ASnap.Messages) - 1 do
    for J := 0 to System.Length(ASnap.Messages[I].Parts) - 1 do
      if ASnap.Messages[I].Parts[J].Kind = pkToolUse then
      begin
        if ASnap.Messages[I].Parts[J].ToolUse.Id = '' then
          Continue;
        if C >= Cap then
        begin
          if Cap = 0 then Cap := 16 else Cap := Cap * 2;
          System.SetLength(AIndex, Cap);
        end;
        AIndex[C].Id := ASnap.Messages[I].Parts[J].ToolUse.Id;
        AIndex[C].Name := ASnap.Messages[I].Parts[J].ToolUse.Name;
        AIndex[C].Input := ASnap.Messages[I].Parts[J].ToolUse.Input;
        Inc(C);
      end;
  System.SetLength(AIndex, C);
  SortToolUseIndex(AIndex);
end;

function FindInToolUseIndex(const AIndex: TToolUseIndex;
  const AResultId: string; out AName: string;
  out AInput: TOwnedJson): Boolean;
var
  L, R, M: Integer;
begin
  Result := False;
  AName := '';
  AInput := '';
  if AResultId = '' then
    Exit;
  L := 0; R := System.Length(AIndex) - 1;
  while L <= R do
  begin
    M := (L + R) div 2;
    if AIndex[M].Id = AResultId then
    begin
      AName := AIndex[M].Name;
      AInput := AIndex[M].Input;
      Exit(True);
    end
    else if AIndex[M].Id < AResultId then
      L := M + 1
    else
      R := M - 1;
  end;
end;

function SnapMsgHasToolResult(const AMsg: TMessage): Boolean;
var
  K: Integer;
begin
  for K := 0 to System.Length(AMsg.Parts) - 1 do
    if AMsg.Parts[K].Kind = pkToolResult then
      Exit(True);
  Result := False;
end;

function ToolInputStr(const AInput: TOwnedJson; const AKey: string): string;
var
  LDoc: IJsonDocument;
  LRoot: TJsonValue;
begin
  Result := '';
  if AInput = '' then
    Exit;
  LDoc := nil;
  if not TryJsonParse(string(AInput), LDoc) then
    Exit;
  if (LDoc = nil) or LDoc.HasError then
    Exit;
  LRoot := LDoc.Root;
  if not LRoot.IsObject then
    Exit;
  Result := JsonStrField(LRoot, AKey, '');
end;

function CapSummary(const S: string): string;
var
  LCut: Integer;
begin
  Result := S;
  LCut := System.Pos(#10, Result);
  if LCut > 0 then
    Result := System.Copy(Result, 1, LCut - 1);
  LCut := System.Pos('。', Result);
  if LCut > 0 then
    Result := System.Copy(Result, 1, LCut - 1);
  { T3.8：截断单源（旧实现宽 = 上限+1，此处修正为 ≤ 上限）。 }
  Result := TuiEllipsize(Result, kToolSummaryWidth);
end;

{ R-B6：工具失败「下一步动作」单源。按错误阶段/文案分类，给真人能照做的
  具体动作；任选一条命中即返回，缺省给通用动作。绝不静默（任何失败都有动作）。
  四家对照：opencode 只有「Permission needs input」提示（会消失、无动作），
  本仓把它做成 sbError 摘要里常驻、可门证的一条。 }
function ToolFailureActionText(const AError: string): string;
begin
  Result := TuiToolFailureActionOf(AError);
end;

type
  TStatusGlyphMap = record
    Kind: string;
    Glyph: Char;
    Changed: Boolean;
  end;

const
  StatusGlyphMap: array[0..7] of TStatusGlyphMap = (
    (Kind: 'none'; Glyph: ' '; Changed: False),
    (Kind: 'new'; Glyph: '?'; Changed: False),
    (Kind: 'modified'; Glyph: 'M'; Changed: True),
    (Kind: 'deleted'; Glyph: 'D'; Changed: True),
    (Kind: 'renamed'; Glyph: 'R'; Changed: True),
    (Kind: 'typechange'; Glyph: 'T'; Changed: True),
    (Kind: 'conflicted'; Glyph: 'U'; Changed: True),
    (Kind: 'ignored'; Glyph: '!'; Changed: False)
  );

function StatusGlyph(const AKind: string): Char;
var
  I: Integer;
begin
  for I := 0 to High(StatusGlyphMap) do
    if StatusGlyphMap[I].Kind = AKind then
      Exit(StatusGlyphMap[I].Glyph);
  Result := '?';
end;

function StatusIsChanged(const AKind: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(StatusGlyphMap) do
    if StatusGlyphMap[I].Kind = AKind then
      Exit(StatusGlyphMap[I].Changed);
  Result := False;
end;

{ R-B31：行数摘要单复数（`1 line` / `N lines`）——真 tmux 里
  `Read seed.txt · 1 lines` / `✎ Write hello.txt · 1 lines` 肉眼可见。 }
function LineCountText(ACount: Integer): string;
begin
  if ACount = 1 then
    Result := '1 line'
  else
    Result := IntToStr(ACount) + ' lines';
end;

procedure BuildToolResultBody(const ARes: TToolResult; const AUseName: string;
  const AUseInput: TOwnedJson; out ASummary: string;
  var ABody: TAnsiLineArray);

  procedure AppendText(const S: string);
  var
    LTmp: TAnsiLineArray;
    I, LBase: Integer;
  begin
    LTmp := nil;
    SplitIntoLines(S, LTmp);
    if System.Length(LTmp) = 0 then
      Exit;
    LBase := System.Length(ABody);
    System.SetLength(ABody, LBase + System.Length(LTmp));
    for I := 0 to System.Length(LTmp) - 1 do
      ABody[LBase + I].Chars := LTmp[I].Chars;
  end;

  procedure AppendParsed(const S: string);
  var
    LParsed: TAnsiLineArray;
    I, LBase: Integer;
  begin
    if S = '' then
      Exit;
    LParsed := ParseAnsiLines(S, TStyle.Default, TAnsiParseOptions.Create);
    if System.Length(LParsed) = 0 then
      Exit;
    LBase := System.Length(ABody);
    System.SetLength(ABody, LBase + System.Length(LParsed));
    for I := 0 to System.Length(LParsed) - 1 do
      ABody[LBase + I] := LParsed[I];
  end;

  function InputStr(const AKey: string): string;
  begin
    Result := ToolInputStr(AUseInput, AKey);
  end;

  function JsonRoot(out ADoc: IJsonDocument): TJsonValue;
  begin
    Result := Default(TJsonValue);
    ADoc := nil;
    if ARes.Output = '' then
      Exit;
    if not TryJsonParse(string(ARes.Output), ADoc) then
    begin
      ADoc := nil;
      Exit;
    end;
    if (ADoc = nil) or ADoc.HasError then
    begin
      ADoc := nil;
      Exit;
    end;
    Result := ADoc.Root;
  end;

  procedure BuildListDir(const APath: string);
  var
    LDoc: IJsonDocument;
    LRoot, LItem: TJsonValue;
    I, N, LBase, LCount: Integer;
    LS: string;
  begin
    LRoot := JsonRoot(LDoc);
    N := 0;
    if LRoot.IsArray then
    begin
      N := Integer(LRoot.ArrayLen);
      if N > 0 then
      begin
        LBase := System.Length(ABody);
        System.SetLength(ABody, LBase + N);
        LCount := 0;
        for I := 0 to N - 1 do
        begin
          LItem := LRoot.ArrayGet(I);
          LS := LItem.AsStr.ToString;
          if LS <> '' then
          begin
            ABody[LBase + LCount].Chars := LS;
            Inc(LCount);
          end;
        end;
        if LCount <> N then
          System.SetLength(ABody, LBase + LCount);
      end;
    end;
    if APath = '' then
      ASummary := 'List · ' + IntToStr(N) + ' entries'
    else
      ASummary := 'List ' + APath + ' · ' + IntToStr(N) + ' entries';
  end;

  procedure BuildGitStatus;
  var
    LDoc: IJsonDocument;
    LRoot, LEntry: TJsonValue;
    I, N, LMod, LNew, LBase: Integer;
    LPath, LIdx, LWd: string;
  begin
    LRoot := JsonRoot(LDoc);
    N := 0;
    LMod := 0;
    LNew := 0;
    if LRoot.IsArray then
    begin
      N := Integer(LRoot.ArrayLen);
      if N > 0 then
      begin
        LBase := System.Length(ABody);
        System.SetLength(ABody, LBase + N);
        for I := 0 to N - 1 do
        begin
          LEntry := LRoot.ArrayGet(I);
          LPath := JsonStrField(LEntry, 'path', '');
          LIdx := JsonStrField(LEntry, 'index', 'none');
          LWd := JsonStrField(LEntry, 'workdir', 'none');
          if StatusIsChanged(LIdx) or StatusIsChanged(LWd) then
            Inc(LMod);
          if (LIdx = 'new') or (LWd = 'new') then
            Inc(LNew);
          ABody[LBase + I].Chars :=
            StatusGlyph(LIdx) + StatusGlyph(LWd) + ' ' + LPath;
        end;
      end;
    end;
    ASummary := 'Git status · ' + IntToStr(LMod) + ' modified · ' +
      IntToStr(LNew) + ' untracked';
  end;

  procedure BuildGitDiff(const ARef: string);
  var
    LDoc: IJsonDocument;
    LRoot, LHunk, LLine: TJsonValue;
    I, J, H, LAdd, LDel, LBase, LNeed, LAt: Integer;
    LS: string;
  begin
    LRoot := JsonRoot(LDoc);
    H := 0;
    LAdd := 0;
    LDel := 0;
    if LRoot.IsArray then
    begin
      H := Integer(LRoot.ArrayLen);
      for I := 0 to H - 1 do
      begin
        LHunk := LRoot.ArrayGet(I);
        LS := JsonStrField(LHunk, 'header', '');
        if LS = '' then
          LS := '@@ -' + IntToStr(JsonIntField(LHunk, 'old_start', 0)) +
            ',' + IntToStr(JsonIntField(LHunk, 'old_count', 0)) + ' +' +
            IntToStr(JsonIntField(LHunk, 'new_start', 0)) + ',' +
            IntToStr(JsonIntField(LHunk, 'new_count', 0)) + ' @@';
        LLine := LHunk.ObjectGet('lines');
        if LLine.IsArray then
          LNeed := 1 + Integer(LLine.ArrayLen)
        else
          LNeed := 1;
        LBase := System.Length(ABody);
        System.SetLength(ABody, LBase + LNeed);
        ABody[LBase].Chars := LS;
        LAt := 1;
        if LLine.IsArray then
          for J := 0 to Integer(LLine.ArrayLen) - 1 do
          begin
            LS := LLine.ArrayGet(J).AsStr.ToString;
            if (System.Copy(LS, 1, 1) = '+') and
              (System.Copy(LS, 1, 3) <> '+++') then
              Inc(LAdd)
            else if (System.Copy(LS, 1, 1) = '-') and
              (System.Copy(LS, 1, 3) <> '---') then
              Inc(LDel);
            ABody[LBase + LAt].Chars := LS;
            Inc(LAt);
          end;
      end;
    end;
    if ARef = '' then
      ASummary := 'Diff · ' + IntToStr(H) + ' hunks · +' +
        IntToStr(LAdd) + '/-' + IntToStr(LDel)
    else
      ASummary := 'Diff ' + ARef + ' · ' + IntToStr(H) + ' hunks · +' +
        IntToStr(LAdd) + '/-' + IntToStr(LDel);
  end;

  procedure BuildTodo(const AInput: TOwnedJson; const ARaw: string);
  var
    LDoc: IJsonDocument;
    LRoot, LItems, LItem: TJsonValue;
    I, N, LDONE, LBase: Integer;
    LContent, LStatus: string;
  begin
    LDONE := 0;
    N := 0;
    LDoc := nil;
    if (AInput <> '') and TryJsonParse(string(AInput), LDoc) and
      (LDoc <> nil) and (not LDoc.HasError) then
    begin
      LRoot := LDoc.Root;
      if LRoot.IsObject then
      begin
        LItems := LRoot.ObjectGet('items');
        if LItems.IsArray then
        begin
          N := Integer(LItems.ArrayLen);
          if N > 0 then
          begin
            LBase := System.Length(ABody);
            System.SetLength(ABody, LBase + N);
            for I := 0 to N - 1 do
            begin
              LItem := LItems.ArrayGet(I);
              LContent := JsonStrField(LItem, 'content', '');
              LStatus := JsonStrField(LItem, 'status', '');
              if LStatus = 'completed' then
              begin
                Inc(LDONE);
                ABody[LBase + I].Chars := '☑ ' + LContent;
              end
              else
                ABody[LBase + I].Chars := '☐ ' + LContent;
            end;
          end;
        end;
      end;
    end;
    ASummary := 'Todo ' + IntToStr(LDONE) + '/' + IntToStr(N);
    if ARaw <> '' then
      AppendText(ARaw);
  end;

  procedure BuildPlan(const AInput: TOwnedJson; const ARaw: string);
  var
    LContent: string;
  begin
    LContent := ToolInputStr(AInput, 'content');
    ASummary := 'Plan · ' + IntToStr(System.Length(LContent)) + ' bytes';
    if LContent <> '' then
      AppendText(LContent);
    if ARaw <> '' then
      AppendText(ARaw);
  end;

var
  LCmd, LPath, LFirst, LContent: string;
  LTotal, LCut, LLineCount: Integer;
begin
  ABody := nil;
  if AUseName = '' then
  begin
    if not ARes.Ok then
    begin
      ASummary := '✖ Tool result · ' + ToolFailureActionText(ARes.Error);
      AppendParsed(ARes.Error);
    end
    else
    begin
      ASummary := 'Tool result';
      if ARes.Text <> '' then
        AppendParsed(ARes.Text);
    end;
    Exit;
  end;
  if not ARes.Ok then
  begin
    { R-B6：动作并入摘要行（不新增 body 行，避免改变窗口布局回归
      TestFollowTwoRoots）。错误原文 body 首行行序零变（D5 既有契约）。 }
    LFirst := ARes.Error;
    LCut := System.Pos(#10, LFirst);
    if LCut > 0 then
      LFirst := System.Copy(LFirst, 1, LCut - 1);
    if LFirst = '' then
      ASummary := '✖ ' + AUseName + ' · ' + ToolFailureActionText(ARes.Error)
    else
      ASummary := '✖ ' + AUseName + ' · ' + LFirst + ' · ' +
        ToolFailureActionText(ARes.Error);
    AppendParsed(ARes.Error);
    Exit;
  end;
  if AUseName = 'ReadFile' then
  begin
    AppendParsed(ARes.Text);
    LPath := InputStr('path');
    if LPath = '' then
      ASummary := 'Read · ' + LineCountText(System.Length(ABody))
    else
      ASummary := 'Read ' + LPath + ' · ' +
        LineCountText(System.Length(ABody));
  end
  else if AUseName = 'WriteFile' then
  begin
    { R-B14：真人要看到「写了什么」。工具结果文本只有 `written N bytes`
      摘要；写入内容在工具 input 的 content 里（ToolInputStr 已有能力）。
      用 content 作物化正文（受 kToolPreviewMaxLines 上限），摘要改行数，
      消除 summary/body 同句重复；content 缺失时回退工具输出。 }
    LPath := InputStr('path');
    LContent := InputStr('content');
    if LContent <> '' then
    begin
      AppendParsed(LContent);
      LLineCount := System.Length(ABody);
      if LPath = '' then
        ASummary := '✎ Write · ' + LineCountText(LLineCount)
      else
        ASummary := '✎ Write ' + LPath + ' · ' +
          LineCountText(LLineCount);
    end
    else
    begin
      AppendParsed(ARes.Text);
      if ARes.Text = '' then
        ASummary := '✎ Write ' + LPath
      else
        ASummary := '✎ Write ' + LPath + ' · ' + CapSummary(ARes.Text);
    end;
  end
  else if AUseName = 'Exec' then
  begin
    AppendParsed(ARes.Text);
    LCmd := InputStr('command');
    if LCmd = '' then
      LCmd := InputStr('cmd');
    if System.Length(ABody) = 0 then
      ASummary := '$ ' + LCmd
    else
      ASummary := '$ ' + LCmd + ' · ' +
        LineCountText(System.Length(ABody));
    ASummary := CapSummary(ASummary);
  end
  else if AUseName = 'ListDir' then
    BuildListDir(InputStr('path'))
  else if AUseName = 'GitStatus' then
    BuildGitStatus
  else if AUseName = 'GitDiff' then
    BuildGitDiff(InputStr('ref'))
  else if AUseName = 'todo' then
    BuildTodo(AUseInput, ARes.Text)
  else if AUseName = 'plan' then
    BuildPlan(AUseInput, ARes.Text)
  else if AUseName = 'run_agent' then
  begin
    AppendParsed(ARes.Text);
    LFirst := ARes.Text;
    LCut := System.Pos(#10, LFirst);
    if LCut > 0 then
      LFirst := System.Copy(LFirst, 1, LCut - 1);
    if LFirst = '' then
      ASummary := 'Subagent'
    else
      ASummary := CapSummary('Subagent · ' + LFirst);
  end
  else
  begin
    AppendParsed(ARes.Text);
    ASummary := AUseName;
  end;
  LTotal := System.Length(ABody);
  if LTotal > kToolPreviewMaxLines then
  begin
    System.SetLength(ABody, kToolPreviewMaxLines + 1);
    ABody[kToolPreviewMaxLines].Chars :=
      '… ' + IntToStr(LTotal - kToolPreviewMaxLines) + ' more lines';
  end;
end;

procedure ProjectMessageIndexed(const ASnap: TSessionSnapshot; AIndex: Integer;
  AWrapWidth: Integer;
  var ABlocks: TScrollbackBlockArray; var ACount: Integer;
  AShowAfford: Boolean;
  const AFoldKeys: array of string;
  const AToolIndex: TToolUseIndex;
  AWorker: TMermaidWorker = nil);
var
  I: Integer;
  LBlk: TScrollbackBlock;
  LMixed: Boolean;
  LRunThink: Boolean;
  AMsg: TMessage;
  LPairInput: TOwnedJson;
  LSummary: string;
  LBody: TAnsiLineArray;
  LI: Integer;

  procedure EnsureBlockCap(ANeed: Integer);
  begin
    if ANeed <= System.Length(ABlocks) then
      Exit;
    System.SetLength(ABlocks, ANeed + 8);
  end;

  procedure PushBlock;
  begin
    if System.Length(LBlk.Lines) = 0 then
      Exit;
    EnsureBlockCap(ACount + 1);
    ABlocks[ACount] := LBlk;
    Inc(ACount);
  end;

procedure PushImageBlock(const AImgRef: string; AKind: TScrollbackKind);
  var
    LImg: TScrollbackImage;
    LRow: Integer;
  begin
    PushBlock;
    LBlk := Default(TScrollbackBlock);
    LBlk.MessageId := AMsg.Id;
    LBlk.Kind := sbImage;
    LImg := Default(TScrollbackImage);
    LImg.Ref := AImgRef;
    if TuiImageFromDataUri(AImgRef, LImg.Meta.Mime, LImg.Bytes, LImg.Meta)
      and LImg.Meta.Valid then
    begin
      TuiFitImageToCells(LImg.Meta.Width, LImg.Meta.Height,
        kTuiImageMaxCols, kTuiImageMaxRows, LImg.FitCols, LImg.FitRows);
      System.SetLength(LBlk.Lines, LImg.FitRows);
      for LRow := 0 to LImg.FitRows - 1 do
        LBlk.Lines[LRow].Chars := '';
    end
    else
    begin
      LImg.FitCols := 0;
      LImg.FitRows := 1;
      System.SetLength(LBlk.Lines, 1);
      LBlk.Lines[0].Chars := '';
    end;
    LBlk.Image := LImg;
    PushBlock;
    LBlk := Default(TScrollbackBlock);
    LBlk.MessageId := AMsg.Id;
    LBlk.Kind := AKind;
  end;

begin
  AMsg := ASnap.Messages[AIndex];
  LBlk := Default(TScrollbackBlock);
  LBlk.MessageId := AMsg.Id;
  LMixed := False;
  LRunThink := False;
  case AMsg.Role of
    mrUser:
      begin
        LBlk.Kind := sbUser;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
          if AMsg.Parts[I].Kind = pkText then
            SplitIntoLines(AMsg.Parts[I].Text, LBlk.Lines)
          else if AMsg.Parts[I].Kind = pkImage then
            PushImageBlock(AMsg.Parts[I].ImageRef, sbUser);
      end;
    mrAssistant:
      begin
        LBlk.Kind := sbAgent;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
        begin
          if AMsg.Parts[I].Kind = pkToolUse then
          begin
            PushBlock;
            LBlk := Default(TScrollbackBlock);
            LBlk.MessageId := AMsg.Id;
            LMixed := False;
            LRunThink := False;
            LBlk.Kind := sbToolCall;
            LBlk.Title := AMsg.Parts[I].ToolUse.Name;
            System.SetLength(LBlk.Lines, 1);
            LBlk.Lines[0].Chars := '▶ ' + AMsg.Parts[I].ToolUse.Name;
            PushBlock;
            LBlk := Default(TScrollbackBlock);
            LBlk.MessageId := AMsg.Id;
            LMixed := False;
            LRunThink := False;
            LBlk.Kind := sbAgent;
          end
          else if AMsg.Parts[I].Kind in [pkText, pkThinking] then
          begin
            if ((AMsg.Parts[I].Kind = pkThinking) <> LRunThink) then
            begin
              PushBlock;
              LBlk := Default(TScrollbackBlock);
              LBlk.MessageId := AMsg.Id;
              LMixed := False;
              LBlk.Kind := sbAgent;
              LRunThink := AMsg.Parts[I].Kind = pkThinking;
            end;
            if AMsg.Parts[I].Kind = pkThinking then
            begin
              LBlk.Title := StreamThinkHeader(AMsg.Parts[I].Text);
              if LBlk.Title = '' then
                LBlk.Title := 'thinking';
              if not LMixed then
              begin
                LBlk.IsThink := True;
                LBlk.ThinkMs := AMsg.Parts[I].DurationMs;
              end;
            end
            else
            begin
              LMixed := True;
              LBlk.IsThink := False;
            end;
            SplitIntoLines(AMsg.Parts[I].Text, LBlk.Lines);
          end
          else if AMsg.Parts[I].Kind = pkImage then
            PushImageBlock(AMsg.Parts[I].ImageRef, sbAgent);
        end;
      end;
    mrSystem:
      begin
        LBlk.Kind := sbSystem;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
          if AMsg.Parts[I].Kind = pkText then
            SplitIntoLines(AMsg.Parts[I].Text, LBlk.Lines);
      end;
    mrTool:
      begin
        LBlk.Kind := sbToolResult;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
        begin
          if AMsg.Parts[I].Kind = pkToolResult then
          begin
            LBlk.Title := AMsg.Parts[I].ToolResult.Id;
            FindInToolUseIndex(AToolIndex, AMsg.Parts[I].ToolResult.Id,
              LBlk.ToolName, LPairInput);
            BuildToolResultBody(AMsg.Parts[I].ToolResult, LBlk.ToolName,
              LPairInput, LSummary, LBody);
            if not AMsg.Parts[I].ToolResult.Ok then
              LBlk.Kind := sbError;
            System.SetLength(LBlk.Lines, System.Length(LBody) + 1);
            LBlk.Lines[0].Chars := LSummary;
            for LI := 0 to System.Length(LBody) - 1 do
              LBlk.Lines[LI + 1] := LBody[LI];
          end
          else if AMsg.Parts[I].Kind = pkText then
            LBlk.Lines := ParseAnsiLines(AMsg.Parts[I].Text, TStyle.Default,
              TAnsiParseOptions.Create);
        end;
      end;
  end;
  ApplyMermaidFences(LBlk, AShowAfford, AFoldKeys, AWorker);
  PushBlock;
end;

procedure ProjectMessage(const ASnap: TSessionSnapshot; AIndex: Integer;
  AWrapWidth: Integer;
  var ABlocks: TScrollbackBlockArray; var ACount: Integer;
  AShowAfford: Boolean;
  const AFoldKeys: array of string;
  AWorker: TMermaidWorker);
var
  LIdx: TToolUseIndex;
begin
  LIdx := nil;
  if SnapMsgHasToolResult(ASnap.Messages[AIndex]) then
    BuildToolUseIndex(ASnap, LIdx);
  ProjectMessageIndexed(ASnap, AIndex, AWrapWidth, ABlocks, ACount,
    AShowAfford, AFoldKeys, LIdx, AWorker);
end;

function ScrollbackMessageHash(const AMsg: TMessage): QWord;
var
  J, LK, LN: Integer;
  LD: Int64;
begin
  Result := FNV1A64_OFFSET;
  LN := System.Length(AMsg.Parts);
  Result := Fnv1a64Update(Result, @LN, SizeOf(LN));
  for J := 0 to LN - 1 do
  begin
    LK := Ord(AMsg.Parts[J].Kind);
    Result := Fnv1a64Update(Result, @LK, SizeOf(LK));
    if AMsg.Parts[J].Text <> '' then
      Result := Fnv1a64Update(Result, @AMsg.Parts[J].Text[1],
        System.Length(AMsg.Parts[J].Text) * SizeOf(Char));
    LD := AMsg.Parts[J].DurationMs;
    Result := Fnv1a64Update(Result, @LD, SizeOf(LD));
  end;
end;

function TScrollbackProjCache.HasCache: Boolean;
begin
  Result := System.Length(FIds) > 0;
end;

function TScrollbackProjCache.Count: Integer;
begin
  Result := System.Length(FIds);
end;

function TScrollbackProjCache.IsCfgDirty(AWrap: Integer; AShowAfford: Boolean;
  const AFoldKeys: array of string): Boolean;
var
  I: Integer;
begin
  Result := True;
  if System.Length(FIds) = 0 then
    Exit;
  if FWrap <> AWrap then
    Exit;
  if FAfford <> AShowAfford then
    Exit;
  if System.Length(FFoldKeys) <> System.Length(AFoldKeys) then
    Exit;
  for I := 0 to System.Length(AFoldKeys) - 1 do
    if FFoldKeys[I] <> AFoldKeys[I] then
      Exit;
  Result := False;
end;

function TScrollbackProjCache.KeepPrefix(const ASnap: TSessionSnapshot): Integer;
var
  J, LTop: Integer;
begin
  LTop := System.Length(ASnap.Messages);
  if LTop > System.Length(FIds) then
    LTop := System.Length(FIds);
  for J := 0 to LTop - 1 do
    if (ASnap.Messages[J].Id <> FIds[J]) or
      (ScrollbackMessageHash(ASnap.Messages[J]) <> FHash[J]) then
      Exit(J);
  Result := LTop;
end;

function TScrollbackProjCache.KeepBlockCount(AKeep: Integer): Integer;
var
  J: Integer;
begin
  Result := 0;
  for J := 0 to AKeep - 1 do
    Inc(Result, FMsgBlocks[J]);
end;

function TScrollbackProjCache.BirthAt(AIndex: Integer): Int64;
begin
  if (AIndex >= 0) and (AIndex < System.Length(FBorn)) then
    Result := FBorn[AIndex]
  else
    Result := -1;
end;

procedure TScrollbackProjCache.RememberFull(const ASnap: TSessionSnapshot;
  AWrap: Integer; AShowAfford: Boolean; const AFoldKeys: array of string;
  ANowMs: Int64);
var
  J, K, LOldCount: Integer;
  LOldIds: array of string;
  LOldBorn: array of Int64;
  LWasCached: Boolean;
begin
  { 全量重建仍要保住既有消息的出生毫秒（换宽/折叠/配置脏都会走这里）；
    只有真正新出现的消息才盖章，否则 300ms 淡入会重播到整段历史。 }
  LWasCached := HasCache;
  LOldCount := 0;
  if LWasCached then
  begin
    LOldCount := System.Length(FIds);
    if LOldCount > 0 then
    begin
      LOldIds := System.Copy(FIds, 0, LOldCount);
      LOldBorn := System.Copy(FBorn, 0, LOldCount);
    end;
  end;
  System.SetLength(FIds, System.Length(ASnap.Messages));
  System.SetLength(FHash, System.Length(ASnap.Messages));
  System.SetLength(FMsgBlocks, System.Length(ASnap.Messages));
  System.SetLength(FBorn, System.Length(ASnap.Messages));
  for J := 0 to System.Length(ASnap.Messages) - 1 do
  begin
    FIds[J] := ASnap.Messages[J].Id;
    FHash[J] := ScrollbackMessageHash(ASnap.Messages[J]);
    FBorn[J] := -1;
    if LWasCached then
    begin
      if (J < LOldCount) and (LOldIds[J] = ASnap.Messages[J].Id) then
        FBorn[J] := LOldBorn[J]
      else
        for K := 0 to LOldCount - 1 do
          if LOldIds[K] = ASnap.Messages[J].Id then
          begin
            FBorn[J] := LOldBorn[K];
            Break;
          end;
      if (FBorn[J] < 0) and (ANowMs >= 0) then
        FBorn[J] := ANowMs;
    end;
  end;
  FWrap := AWrap;
  FAfford := AShowAfford;
  System.SetLength(FFoldKeys, System.Length(AFoldKeys));
  for J := 0 to System.Length(AFoldKeys) - 1 do
    FFoldKeys[J] := AFoldKeys[J];
end;

procedure TScrollbackProjCache.ExtendSuffix(const ASnap: TSessionSnapshot;
  AKeep: Integer; const ANewCnt: array of Integer; ANowMs: Int64);
var
  I: Integer;
begin
  if System.Length(ASnap.Messages) <= AKeep then
    Exit;
  System.SetLength(FIds, System.Length(ASnap.Messages));
  System.SetLength(FHash, System.Length(ASnap.Messages));
  System.SetLength(FMsgBlocks, System.Length(ASnap.Messages));
  System.SetLength(FBorn, System.Length(ASnap.Messages));
  for I := AKeep to System.Length(ASnap.Messages) - 1 do
  begin
    FIds[I] := ASnap.Messages[I].Id;
    FHash[I] := ScrollbackMessageHash(ASnap.Messages[I]);
    FMsgBlocks[I] := ANewCnt[I - AKeep];
    if ANowMs >= 0 then
      FBorn[I] := ANowMs
    else
      FBorn[I] := -1;
  end;
end;

procedure TScrollbackProjCache.SetBlockCount(AIndex, AValue: Integer);
begin
  FMsgBlocks[AIndex] := AValue;
end;

procedure TScrollbackProjCache.Clear;
begin
  FIds := nil;
  FHash := nil;
  FMsgBlocks := nil;
  FBorn := nil;
  FFoldKeys := nil;
  FWrap := 0;
  FAfford := False;
end;

procedure ScrollbackBuildSnapshot(const ASnap: TSessionSnapshot;
  var ABlocks: TScrollbackBlockArray; var ALayout: TScrollbackLayout;
  var AMermaid: TScrollbackMermaidFacade; var AProj: TScrollbackProjCache;
  const AThink, ATail: string; var AGen: Int64; ANowMs: Int64);
var
  I, LCount, LBefore, LKeep, LKeepBlocks, LFirstNew, LAddedRows, K, LB: Integer;
  LTailFirst, LTailCount: Integer;
  LStreamAll: string;
  LStreamBorn, LBlkBirth: Int64;
  LNewCnt: array of Integer;
  LToolIndex: TToolUseIndex;
  LToolBuilt: Boolean;

  procedure EnsureToolIndex;
  begin
    if LToolBuilt then
      Exit;
    BuildToolUseIndex(ASnap, LToolIndex);
    LToolBuilt := True;
  end;

  procedure BuildStreamOnly(var ABlk: TScrollbackBlock; ABornMs: Int64);
  begin
    ABlk := Default(TScrollbackBlock);
    ABlk.Kind := sbAgent;
    ABlk.MessageId := '__stream__';
    if ABornMs >= 0 then
      ABlk.BornMs := ABornMs
    else if ANowMs >= 0 then
      ABlk.BornMs := ANowMs
    else
      ABlk.BornMs := -1;
    if AThink <> '' then
    begin
      ABlk.Title := StreamThinkHeader(AThink);
      if ABlk.Title = '' then
        ABlk.Title := 'thinking';
    end;
    LStreamAll := AThink;
    if (AThink <> '') and (ATail <> '') then
      LStreamAll := LStreamAll + #10#10;
    SplitIntoLines(LStreamAll + ATail + '▌', ABlk.Lines);
  end;

begin
  LToolIndex := nil;
  LToolBuilt := False;
  if AProj.HasCache and
    (not AProj.IsCfgDirty(ALayout.WrapWidth, AMermaid.ShowAfford, AMermaid.FoldKeys)) and
    (System.Length(ASnap.Messages) >= AProj.Count) then
  begin
    LKeep := AProj.KeepPrefix(ASnap);
    { 稳定边界经 CheckpointTail 单源钳制，增量仅重建 tail 段 }
    ScrollbackCheckpointTail(LKeep, System.Length(ASnap.Messages), LTailFirst, LTailCount);
    if LTailFirst = AProj.Count then
    begin
      LStreamBorn := -1;
      if (System.Length(ABlocks) > 0) and
        (ABlocks[System.Length(ABlocks) - 1].MessageId = '__stream__') then
      begin
        LStreamBorn := ABlocks[System.Length(ABlocks) - 1].BornMs;
        ALayout.IncTotal(-Int64(ABlocks[System.Length(ABlocks) - 1].RowCount));
        ABlocks[System.Length(ABlocks) - 1] := Default(TScrollbackBlock);
        System.SetLength(ABlocks, System.Length(ABlocks) - 1);
      end;
      LKeepBlocks := AProj.KeepBlockCount(LTailFirst);
      if LKeepBlocks = System.Length(ABlocks) then
      begin
        LCount := System.Length(ABlocks);
        LFirstNew := LCount;
        LAddedRows := 0;
        K := LTailCount;
        System.SetLength(LNewCnt, K);
        for LB := 0 to K - 1 do
          LNewCnt[LB] := 0;
        for I := LTailFirst to System.Length(ASnap.Messages) - 1 do
        begin
          if LCount + 8 >= System.Length(ABlocks) then
            System.SetLength(ABlocks, LCount + 32);
          LBefore := LCount;
          if SnapMsgHasToolResult(ASnap.Messages[I]) then
            EnsureToolIndex;
          ProjectMessageIndexed(ASnap, I, ALayout.WrapWidth, ABlocks, LCount,
            AMermaid.ShowAfford, AMermaid.FoldKeys, LToolIndex, AMermaid.Worker);
          LNewCnt[I - LTailFirst] := LCount - LBefore;
          for LB := LBefore to LCount - 1 do
          begin
            ALayout.RecomputeBlockRow(ABlocks, LB);
            Inc(LAddedRows, Int64(ABlocks[LB].RowCount));
          end;
        end;
        if (ATail <> '') or (AThink <> '') then
        begin
          if LCount + 8 >= System.Length(ABlocks) then
            System.SetLength(ABlocks, LCount + 32);
          BuildStreamOnly(ABlocks[LCount], LStreamBorn);
          ALayout.RecomputeBlockRow(ABlocks, LCount);
          Inc(LAddedRows, Int64(ABlocks[LCount].RowCount));
          Inc(LCount);
        end;
        System.SetLength(ABlocks, LCount);
        ALayout.ShiftOffsets(LFirstNew, ABlocks);
        ALayout.IncTotal(LAddedRows);
        Inc(AGen);
        AProj.ExtendSuffix(ASnap, LTailFirst, LNewCnt, ANowMs);
        { 新后缀块按消息盖章；重建 tail 的既有消息沿用缓存出生毫秒。 }
        LB := LFirstNew;
        for I := LTailFirst to System.Length(ASnap.Messages) - 1 do
        begin
          LBlkBirth := AProj.BirthAt(I);
          for K := 0 to LNewCnt[I - LTailFirst] - 1 do
            ABlocks[LB + K].BornMs := LBlkBirth;
          Inc(LB, LNewCnt[I - LTailFirst]);
        end;
        Exit;
      end;
    end;
  end;
  LStreamBorn := -1;
  for I := 0 to System.Length(ABlocks) - 1 do
    if ABlocks[I].MessageId = '__stream__' then
      LStreamBorn := ABlocks[I].BornMs;
  ABlocks := nil;
  LCount := 0;
  AProj.RememberFull(ASnap, ALayout.WrapWidth, AMermaid.ShowAfford,
    AMermaid.FoldKeys, ANowMs);
  for I := 0 to System.Length(ASnap.Messages) - 1 do
  begin
    if LCount + 8 >= System.Length(ABlocks) then
      System.SetLength(ABlocks, LCount + 32);
    LBefore := LCount;
    if SnapMsgHasToolResult(ASnap.Messages[I]) then
      EnsureToolIndex;
    ProjectMessageIndexed(ASnap, I, ALayout.WrapWidth, ABlocks, LCount,
      AMermaid.ShowAfford, AMermaid.FoldKeys, LToolIndex, AMermaid.Worker);
    AProj.SetBlockCount(I, LCount - LBefore);
    LBlkBirth := AProj.BirthAt(I);
    for LB := LBefore to LCount - 1 do
      ABlocks[LB].BornMs := LBlkBirth;
  end;
  if (ATail <> '') or (AThink <> '') then
  begin
    if LCount + 8 >= System.Length(ABlocks) then
      System.SetLength(ABlocks, LCount + 32);
    BuildStreamOnly(ABlocks[LCount], LStreamBorn);
    Inc(LCount);
  end;
  System.SetLength(ABlocks, LCount);
  Inc(AGen);
  ALayout.RecomputeAll(ABlocks);
end;

function ScrollbackLogicalBase(const ABlocks: array of TScrollbackBlock;
  ABlock: Integer): Int64;
var
  I: Integer;
begin
  Result := 0;
  if ABlock < 0 then
    Exit(0);
  if ABlock > System.Length(ABlocks) then
    ABlock := System.Length(ABlocks);
  for I := 0 to ABlock - 1 do
    Inc(Result, System.Length(ABlocks[I].Lines));
end;

function ScrollbackBlockForLogical(const ABlocks: array of TScrollbackBlock;
  AGlobalLogicalRow: Int64): Integer;
var
  I: Integer;
  LAcc, LNext: Int64;
begin
  Result := -1;
  if (AGlobalLogicalRow < 0) or (System.Length(ABlocks) = 0) then
    Exit;
  LAcc := 0;
  for I := 0 to System.Length(ABlocks) - 1 do
  begin
    LNext := LAcc + System.Length(ABlocks[I].Lines);
    if AGlobalLogicalRow < LNext then
      Exit(I);
    LAcc := LNext;
  end;
end;

function ScrollbackLogicalText(const ABlocks: array of TScrollbackBlock;
  ALogicalLine: Integer): string;
var
  LAcc: Int64;
  I: Integer;
begin
  Result := '';
  if (ALogicalLine < 0) or (System.Length(ABlocks) = 0) then
    Exit;
  LAcc := 0;
  for I := 0 to System.Length(ABlocks) - 1 do
  begin
    if ALogicalLine < LAcc + System.Length(ABlocks[I].Lines) then
    begin
      Result := ABlocks[I].Lines[ALogicalLine - LAcc].Chars;
      Exit;
    end;
    Inc(LAcc, System.Length(ABlocks[I].Lines));
  end;
end;

function ScrollbackLogicalCount(const ABlocks: array of TScrollbackBlock): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to System.Length(ABlocks) - 1 do
    Inc(Result, System.Length(ABlocks[I].Lines));
end;

function ScrollbackViewToLogical(const ABlocks: array of TScrollbackBlock;
  var ALayout: TScrollbackLayout; AViewRow0: Int64; ARow, AX: Integer;
  out ALogicalLine, ACol: Integer): Boolean;
var
  LBlock, LWithin: Integer;
  LRowOff, LRow, LSeg: Integer;
begin
  Result := False;
  ALogicalLine := -1;
  ACol := 0;
  if ARow < 0 then
    Exit;
  if not ALayout.FindBlockForRow(AViewRow0 + ARow, ABlocks, LBlock, LWithin) then
    Exit;
  if LWithin >= ABlocks[LBlock].RowCount then
    Exit;
  LRowOff := 0;
  LRow := System.Length(ABlocks[LBlock].Lines) - 1;
  while LRowOff < LRow do
  begin
    LSeg := (LRowOff + LRow) div 2;
    if ABlocks[LBlock].RowOffsets[LSeg + 1] <= LWithin then
      LRowOff := LSeg + 1
    else
      LRow := LSeg;
  end;
  ALogicalLine := ScrollbackLogicalBase(ABlocks, LBlock) + LRowOff;
  ACol := (LWithin - ABlocks[LBlock].RowOffsets[LRowOff]) * ALayout.WrapWidth + AX;
  if ACol < 0 then
    ACol := 0;
  Result := True;
end;

{ U7a checkpoint 实现：稳定前缀冻结，只重渲 tail；越界钳制 fail-closed }
procedure ScrollbackCheckpointTail(AStableCount, ATotal: Integer;
  out TailFirst, TailCount: Integer);
begin
  if ATotal < 0 then
    ATotal := 0;
  if AStableCount < 0 then
    AStableCount := 0;
  if AStableCount > ATotal then
    AStableCount := ATotal;
  TailFirst := AStableCount;
  TailCount := ATotal - TailFirst;
end;

function ScrollbackCheckpointIsFrozen(AStableCount, ATotal: Integer;
  AKnownGen, ACurrentGen: Int64): Boolean;
begin
  Result := (AKnownGen = ACurrentGen) and (ATotal >= 0) and
    (AStableCount >= 0) and (AStableCount <= ATotal);
end;

end.
