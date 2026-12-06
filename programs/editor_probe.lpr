program editor_probe;

{ E-EDITOR E-T7 — headless shipped-code probe for PTY scenes.

  Drives the REAL shipped editor units on a REAL file (no mocks, no printf
  theater): open gate -> first-paint tokens -> doc upgrade tokens ->
  buffer edit + undo (core IInputEditor) -> editor page find/gutter/bar
  (E3-T2: Ctrl+F hits, hit overlay colours, F3 wrap, Ctrl+G clamp,
  Ctrl+H replace-all + single undo) -> wrap/hscroll visual-row stage
  (`--wrap`: E3-T6 soft-wrap breaks/segment bounds/byte->segment map and
  real segmented rendering: 200-col line on a 100x30 page = 96+96+8)
  -> typing stage (`--type`: E3-T4 20 keys x5 bursts, per-key KeyOp + full
  page Render; gates p50 <= 2ms and p99 <= 2*p50, PERFORMANCE §4.4)
  -> dirty machine -> save temp copy -> re-read verify.
  Prints one computed summary line; PTY scenes assert on its real values.

  Usage: editor_probe <pas-file> [--wrap|--type]
  Exit 0 + `probe=ok` iff every stage holds; else exit 1 with `probe=FAIL`. }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.fs,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.text.lineindex,
  nextpas.core.text.utf8,
  nextpas.core.time.base,
  nextpas.core.time,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.event,
  nextpas.core.tui.style,
  nextpas.core.tui.widget.syntax,
  nextpas.core.tui.widget.input_editor,
  code888.tui.app,
  code888.tui.layout,
  code888.tui.theme,
  code888.tui.port,
  code888.tui.selection,
  code888.tui.syntax,
  code888.tui.session,
  code888.tui.session.editor,
  code888.tui.editor.buffers,
  code888.tui.editor.doc,
  code888.tui.editor,
  nextpas.core.hash,              { T8.2/R997：WyHashStr 性能对照 }
  code888.tui.editor.highlight,
  code888.tui.editor.recovery;

const
  { E3-T4 typing stage：20 键 ×5 轮；阈值 = PERFORMANCE §4.4 行
    （p50 ≤ 2ms 与 bench `tui.Editor.type-latency` THR 2065µs 同量级；
     p99 ≤ 2×p50 = grok jank 判据形状）。 }
  kTypeBurstKeys = 20;
  kTypeBursts = 5;
  kTypeP50MaxUs = 2000;
  kTypeJankFactor = 2;
  kTypeKeys = 'abcdefghijklmnopqrst';

type
  { 行提供者：行文本存本类，按 TGetLineFunc 给高亮面逐行出指针（零拷贝） }
  TProbeLineSource = class
  private
    FLines: array of string;
  public
    constructor Create(const ALines: array of string);
    function LineCount: Integer;
    procedure GetLine(LineIndex: Integer; out P: PAnsiChar; out Len: Integer);
  end;

const
  kProbeUsage =
    'usage: editor_probe <file> [mode] [options]'#10 +
    '  modes: --open (default with --json) / --type / --undo / --redo /'#10 +
    '         --scroll N / --wrap / --find PAT [--word] [--regex] [--case] /'#10 +
    '         --replace FROM TO / --save PATH / --mem / --complete /'#10 +
    '         --theme-cycle N / --buffers PATH2 (T5.3 multi-buffer tabs)'#10 +
    '         --swap DIR / --recover DIR / --discard DIR  (T8.2 recovery)'#10 +
    '  options: --json --rounds N --keys N --regex --case --help'#10 +
    '  exit: 0 pass, 2 usage, 3 open rejected, 4 assertion fail';

type
  TProbeMode = (pmLegacy, pmOpen, pmType, pmUndo, pmRedo, pmScroll, pmWrap,
    pmFind, pmReplace, pmSave, pmMem, pmComplete, pmThemeCycle,
    pmBuffers, pmSwap, pmRecover, pmDiscard, pmRecoveryGateBench);

  TProbeOptions = record
    Mode: TProbeMode;
    Path: string;
    LegacyFlag: string;                  { '--wrap' / '--type'（旧调用形状） }
    Json: Boolean;
    Rounds: Integer;
    Keys: Integer;
    ScrollN: Integer;
    ThemeN: Integer;
    FindPat: string;
    ReplaceFrom: string;
    ReplaceTo: string;
    SavePath: string;
    BufferPath: string;                 { T5.3：--buffers 的第二个文件 }
    SwapDir: string;                    { T8.2：--swap/--recover/--discard 目录 }
    SwapHold: Boolean;                  { --hold：写完 swap 不退出，等 SIGKILL }
    WholeWord: Boolean;
    Regex: Boolean;                      { T4.1：--regex 走 core TRegex 路径 }
    ExplicitCase: Boolean;              { T4.1：--case 显式区分大小写 }
    Help: Boolean;
  end;

  TProbeResult = record
    Mode: string;
    FilePath: string;
    Bytes: Int64;
    Rounds: Integer;
    N: Integer;
    P50Us: Int64;
    P99Us: Int64;
    MaxUs: Int64;
    RssKb: Int64;
    Ok: Boolean;
    Detail: string;
  end;

var
  LPath, LText, LNew, LBack: string;
  LVerdict: TEditorOpenVerdict;
  LDoc: TFileDoc;
  LStarted: Boolean;
  LEd: IInputEditor;
  LH: TEditorHighlight;
  LLang: TLangId;
  LL0: TTuiTokenArray;
  LBuf: array[0..63] of TToken;
  LUpN, LPos, LLines, LDepth: Integer;
  LOutPath: string;
  LOk: Boolean;
  LLineArr: array of string;
  LStarts: TLineStarts;
  LSrc: TProbeLineSource;
  LI: Integer;
  LStart, LLen: SizeUInt;
  { E3-T2 find stage（页控 + 缓冲真渲染） }
  LPage: TEditorPageCtl;
  LScreen: TBuffer;
  LLay: TTuiLayout;
  LFailNote, LBarText, LContent0: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
  LFindHits, LReplaceN, LCurRow, LLastRow: Integer;
  LCurVis, LLastVis: Integer;
  LGutterOk, LHitOk, LGotoOk, LUndoOk, LBarOk: Boolean;
  LQuery, LVerdictLine: string;
  LMatBg: TColor;
  LCurStyle: TStyle;
  { E3-T6 wrap stage（--wrap 才跑；缺省场景摘要行逐字节不变） }
  LWrapMode, LBoundsOk, LMapOk, LRenderOk: Boolean;
  LWrapSegs, LFirstLen, LSegStart, LSegEnd: Integer;
  LBreaks, LColStarts: TTuiWrapBreaks;
  LWrapPage: TEditorPageCtl;
  LWrapBuf: TBuffer;
  LWrapLay: TTuiLayout;
  { E3-T4 typing stage（--type 才跑；逐键「KeyOp + 整帧 Render」计时） }
  LTypeMode, LTypeJankOk, LTypeP50Ok: Boolean;
  LTypePage: TEditorPageCtl;
  LTypeBuf: TBuffer;
  LTypeLay: TTuiLayout;
  LTypeSamples: array of Int64;
  LTypeN, LTypeP50, LTypeP99, LJ: Integer;
  LTypeText, LTypeContent: string;
  LTypeStart: TInstant;
  { R882 T1.2：CLI 解析 + 模式结果（legacy 路径不用 LProbeRes） }
  LOpts: TProbeOptions;
  LParseErr: string;
  LProbeRes: TProbeResult;

{ 格内 glyph（UTF-8）：探针只读一格，不引入测试侧整行夹具。 }
function ProbeGlyph(ABuf: TBuffer; AX, AY: Integer): string;
begin
  Result := CellGlyphAsString(ABuf.CellAt(AX, AY)^);
end;

{ 行片段（按格拼 glyph）：分段渲染比对用，避免引入测试侧 RowAsString。 }
function ProbeSlice(ABuf: TBuffer; AY, AX, AWidth: Integer): string;
var
  K: Integer;
begin
  Result := '';
  for K := 0 to AWidth - 1 do
    Result := Result + ProbeGlyph(ABuf, AX + K, AY);
end;

{ 分位（µs）：插入排序（样本 ≤100，O(n²) 可忽略）；APct ∈ 1..100，
  取 ceil(n×pct/100)-1 位（p99@100 = 第 99 位，不用极值，抗单次尖刺）。 }
function PercentileUs(const AValues: array of Int64; APct: Integer): Int64;
var
  LTmp: array of Int64;
  LCount, LI, LJ, LIdx: Integer;
  LSwap: Int64;
begin
  Result := 0;
  LCount := System.Length(AValues);
  if LCount = 0 then
    Exit;
  SetLength(LTmp, LCount);
  for LI := 0 to LCount - 1 do
    LTmp[LI] := AValues[LI];
  for LI := 1 to LCount - 1 do
  begin
    LSwap := LTmp[LI];
    LJ := LI - 1;
    while (LJ >= 0) and (LTmp[LJ] > LSwap) do
    begin
      LTmp[LJ + 1] := LTmp[LJ];
      Dec(LJ);
    end;
    LTmp[LJ + 1] := LSwap;
  end;
  LIdx := (LCount * APct + 99) div 100 - 1;
  if LIdx < 0 then
    LIdx := 0;
  if LIdx >= LCount then
    LIdx := LCount - 1;
  Result := LTmp[LIdx];
end;

{ 源码行 → 正文屏幕行（0-based）：wrap 视口映射单源（本探针页 100×30，
  正文 28 行）。软换行让源码行不再与屏幕行一一对应，命中装饰按视觉行取。 }
function ProbeVisualRow(APage: TEditorPageCtl; ASourceRow: Integer): Integer;
var
  LRows: array[0..63] of TEditorVisualRow;
  LCount, I: Integer;
begin
  Result := -1;
  LCount := APage.Ed.LayoutViewport(APage.Ed.WrapCols, 28, LRows);
  for I := 0 to LCount - 1 do
    if LRows[I].Row = ASourceRow then
      Exit(I);
end;

constructor TProbeLineSource.Create(const ALines: array of string);
var
  I: Integer;
begin
  inherited Create;
  SetLength(FLines, System.Length(ALines));
  for I := 0 to System.Length(ALines) - 1 do
    FLines[I] := ALines[I];
end;

function TProbeLineSource.LineCount: Integer;
begin
  Result := System.Length(FLines);
end;

{ 取行指针（行文本由本类持有；越界给 nil/0） }
procedure TProbeLineSource.GetLine(LineIndex: Integer; out P: PAnsiChar;
  out Len: Integer);
begin
  P := nil;
  Len := 0;
  if (LineIndex < 0) or (LineIndex >= System.Length(FLines)) then
    Exit;
  Len := System.Length(FLines[LineIndex]);
  if Len > 0 then
    P := @FLines[LineIndex][1];
end;

function VerdictText(V: TEditorOpenVerdict): string;
begin
  case V of
    eovOk: Result := 'ok';
    eovReadOnlyOverCap: Result := 'readonly';
    eovOverCap: Result := 'overcap';
    eovBinary: Result := 'binary';
    eovBadEncoding: Result := 'badenc';
  end;
end;


function ProbeDefaultOptions: TProbeOptions;
begin
  Result := Default(TProbeOptions);
  Result.Mode := pmLegacy;
  Result.Rounds := 3;
  Result.Keys := 20;
  Result.ScrollN := 100;
  Result.ThemeN := 10;
end;

function BoolStr(AB: Boolean): string; inline;
begin
  if AB then Result := '1' else Result := '0';
end;

function ParsePositiveInt(const AText: string; out AValue: Integer): Boolean;
var
  LCode: Integer;
begin
  AValue := 0;
  Val(AText, AValue, LCode);
  Result := (LCode = 0) and (AValue > 0);
end;

{ CLI 解析（T1.2 冻结面）：互斥模式 + 选项；未知/非法一律 fail-closed。
  T4.1 起 --regex/--case 接真路径（Alt+R / Alt+M 经 TEditorPageCtl 栏模型
  落到 editor.find 的 effRegex / effCaseSensitive）；--recover 仍随 T8.2
  （editor.recovery）落地——在此之前明确拒绝，不做静默空转。 }
function ParseProbeArgs(out O: TProbeOptions; out AErr: string): Boolean;
var
  LIndex, LValue: Integer;
  LArg: string;
  LModeSet: Boolean;

  procedure Fail(const AMsg: string);
  begin
    if AErr = '' then
      AErr := AMsg;
  end;

  procedure SetMode(AMode: TProbeMode; const AName: string);
  begin
    if LModeSet then
    begin
      Fail('conflicting mode: ' + AName);
      Exit;
    end;
    O.Mode := AMode;
    LModeSet := True;
  end;

begin
  O := ProbeDefaultOptions;
  AErr := '';
  Result := False;
  LModeSet := False;
  if ParamCount < 1 then
  begin
    Fail('missing <file>');
    Exit;
  end;
  if ParamStr(1) = '--help' then
  begin
    O.Help := True;
    Result := True;
    Exit;
  end;
  if (ParamStr(1) = '') or (ParamStr(1)[1] = '-') then
  begin
    Fail('missing <file> before options');
    Exit;
  end;
  O.Path := ParamStr(1);
  LIndex := 2;
  while LIndex <= ParamCount do
  begin
    LArg := ParamStr(LIndex);
    if LArg = '--json' then
      O.Json := True
    else if LArg = '--help' then
    begin
      O.Help := True;
      Result := True;
      Exit;
    end
    else if (LArg = '--wrap') or (LArg = '--type') then
    begin
      if LModeSet then
        Fail('conflicting mode: ' + LArg)
      else
      begin
        O.Mode := pmLegacy;
        O.LegacyFlag := LArg;
        LModeSet := True;
      end;
    end
    else if LArg = '--open' then SetMode(pmOpen, '--open')
    else if LArg = '--undo' then SetMode(pmUndo, '--undo')
    else if LArg = '--redo' then SetMode(pmRedo, '--redo')
    else if LArg = '--mem' then SetMode(pmMem, '--mem')
    else if LArg = '--complete' then SetMode(pmComplete, '--complete')
    else if LArg = '--scroll' then
    begin
      Inc(LIndex);
      if (LIndex > ParamCount) or
        (not ParsePositiveInt(ParamStr(LIndex), O.ScrollN)) then
        Fail('--scroll needs a positive integer')
      else
        SetMode(pmScroll, '--scroll');
    end
    else if LArg = '--theme-cycle' then
    begin
      Inc(LIndex);
      if (LIndex > ParamCount) or
        (not ParsePositiveInt(ParamStr(LIndex), O.ThemeN)) then
        Fail('--theme-cycle needs a positive integer')
      else
        SetMode(pmThemeCycle, '--theme-cycle');
    end
    else if LArg = '--buffers' then
    begin
      Inc(LIndex);
      if (LIndex > ParamCount) or (ParamStr(LIndex) = '') then
        Fail('--buffers needs a PATH2')
      else
      begin
        O.BufferPath := ParamStr(LIndex);
        SetMode(pmBuffers, '--buffers');
      end;
    end
    else if LArg = '--find' then
    begin
      Inc(LIndex);
      if (LIndex > ParamCount) or (ParamStr(LIndex) = '') then
        Fail('--find needs a non-empty PAT')
      else
      begin
        O.FindPat := ParamStr(LIndex);
        SetMode(pmFind, '--find');
      end;
    end
    else if LArg = '--replace' then
    begin
      Inc(LIndex);
      if LIndex + 1 > ParamCount then
        Fail('--replace needs FROM and TO')
      else
      begin
        O.ReplaceFrom := ParamStr(LIndex);
        Inc(LIndex);
        O.ReplaceTo := ParamStr(LIndex);
        if O.ReplaceFrom = '' then
          Fail('--replace FROM must be non-empty')
        else
          SetMode(pmReplace, '--replace');
      end;
    end
    else if LArg = '--save' then
    begin
      Inc(LIndex);
      if (LIndex > ParamCount) or (ParamStr(LIndex) = '') then
        Fail('--save needs a PATH')
      else
      begin
        O.SavePath := ParamStr(LIndex);
        SetMode(pmSave, '--save');
      end;
    end
    else if LArg = '--rounds' then
    begin
      Inc(LIndex);
      if (LIndex > ParamCount) or
        (not ParsePositiveInt(ParamStr(LIndex), O.Rounds)) then
        Fail('--rounds needs a positive integer');
    end
    else if LArg = '--keys' then
    begin
      Inc(LIndex);
      if (LIndex > ParamCount) or
        (not ParsePositiveInt(ParamStr(LIndex), O.Keys)) then
        Fail('--keys needs a positive integer');
    end
    else if LArg = '--word' then
      O.WholeWord := True
    else if LArg = '--regex' then
      O.Regex := True                    { T4.1：正则开关（Alt+R） }
    else if LArg = '--case' then
      O.ExplicitCase := True            { T4.1：显式大小写（Alt+M） }
    else if LArg = '--recovery-gate-bench' then
      SetMode(pmRecoveryGateBench, '--recovery-gate-bench')
    else if LArg = '--hold' then
      O.SwapHold := True
    else if (LArg = '--swap') or (LArg = '--recover') or
      (LArg = '--discard') then
    begin
      Inc(LIndex);
      if (LIndex > ParamCount) or (ParamStr(LIndex) = '') then
        Fail(LArg + ' needs a DIR');
      O.SwapDir := ParamStr(LIndex);
      if LArg = '--swap' then
        SetMode(pmSwap, '--swap')
      else if LArg = '--recover' then
        SetMode(pmRecover, '--recover')
      else
        SetMode(pmDiscard, '--discard');
    end
    else
      Fail('unknown option: ' + LArg);
    if AErr <> '' then
      Exit;
    Inc(LIndex);
  end;
  { --json 下 --type/--wrap 走新模式（旧调用形状无 --json，输出逐字节不变）。 }
  if (AErr = '') and O.Json then
  begin
    if O.LegacyFlag = '--type' then
      O.Mode := pmType
    else if O.LegacyFlag = '--wrap' then
      O.Mode := pmWrap;
  end;
  Result := AErr = '';
end;

function JsonEscape(const S: string): string;
var
  I: Integer;
  C: Char;
begin
  Result := '';
  for I := 1 to System.Length(S) do
  begin
    C := S[I];
    case C of
      '"': Result := Result + '\"';
      '\': Result := Result + '\\';
      #8: Result := Result + '\b';
      #9: Result := Result + '\t';
      #10: Result := Result + '\n';
      #12: Result := Result + '\f';
      #13: Result := Result + '\r';
    else
      if Ord(C) < 32 then
        Result := Result + '?'
      else
        Result := Result + C;
    end;
  end;
end;

{ 进程 RSS（Linux /proc）；不可读时 0（探针仍可用）。 }
function ProbeRssKb: Int64;
var
  LText: string;
  LP, LE, LCode: Integer;
  LVal: Int64;
begin
  Result := 0;
  try
    LText := ReadFileText('/proc/self/status');
  except
    Exit;
  end;
  LP := System.Pos('VmRSS:', LText);
  if LP = 0 then
    Exit;
  Inc(LP, 6);
  while (LP <= System.Length(LText)) and (LText[LP] in [' ', #9]) do
    Inc(LP);
  LE := LP;
  while (LE <= System.Length(LText)) and (LText[LE] >= '0') and
    (LText[LE] <= '9') do
    Inc(LE);
  if LE <= LP then
    Exit;
  Val(System.Copy(LText, LP, LE - LP), LVal, LCode);
  if LCode = 0 then
    Result := LVal;
end;

procedure ProbeInitResult(out R: TProbeResult; const AMode, APath: string;
  ABytes: Int64);
begin
  R := Default(TProbeResult);
  R.Mode := AMode;
  R.FilePath := APath;
  R.Bytes := ABytes;
  R.Rounds := 1;
  R.Ok := True;
end;

procedure ProbeStats(const AValues: array of Int64; out AP50, AP99, AMax: Int64;
  out AN: Integer);
var
  I: Integer;
begin
  AN := System.Length(AValues);
  AP50 := PercentileUs(AValues, 50);
  AP99 := PercentileUs(AValues, 99);
  AMax := 0;
  for I := 0 to AN - 1 do
    if AValues[I] > AMax then
      AMax := AValues[I];
end;

function ProbeOpenPage(const O: TProbeOptions; const AText: string;
  out APage: TEditorPageCtl; out ABuf: TBuffer; out ALay: TTuiLayout;
  out AFail: string): Boolean;
begin
  Result := False;
  AFail := '';
  ALay := Default(TTuiLayout);
  ALay.Side := TRect.Make(0, 0, 100, 30);
  APage := TEditorPageCtl.Create(TuiThemeBuild(ttGrokNight));
  ABuf := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  if not APage.Open(O.Path, AText, tfrOk, System.Length(AText),
    FileHasNul(AText), UTF8ValidString(AText), '', AFail) then
  begin
    ABuf.Free;
    APage.Free;
    ABuf := nil;
    APage := nil;
    Exit;
  end;
  APage.Render(ABuf, ALay);
  Result := True;
end;

procedure ProbeFreePage(var APage: TEditorPageCtl; var ABuf: TBuffer);
begin
  if ABuf <> nil then
    ABuf.Free;
  if APage <> nil then
    APage.Free;
  ABuf := nil;
  APage := nil;
end;

procedure ProbeSendText(APage: TEditorPageCtl; const AText: string);
var
  I: Integer;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  for I := 1 to System.Length(AText) do
    APage.KeyOp(KeyCharEvent(Ord(AText[I]), []).Key, LEffects, LHandled);
end;

function RunProbeOpen(const O: TProbeOptions; const AText: string): TProbeResult;
var
  LPage: TEditorPageCtl;
  LBuf: TBuffer;
  LLay: TTuiLayout;
  LFail: string;
  LSamples: array of Int64;
  I: Integer;
  LStart: TInstant;
  LLines: Integer;
begin
  ProbeInitResult(Result, 'open', O.Path, System.Length(AText));
  Result.Rounds := O.Rounds;
  SetLength(LSamples, O.Rounds);
  LLines := 0;
  for I := 0 to O.Rounds - 1 do
  begin
    LStart := TInstant.Now;
    if not ProbeOpenPage(O, AText, LPage, LBuf, LLay, LFail) then
    begin
      Result.Ok := False;
      Result.Detail := 'open failed: ' + LFail;
      Exit;
    end;
    LSamples[I] := TInstant.Now.DurationSince(LStart).AsMicroseconds;
    if I = 0 then
      LLines := LPage.Ed.LineCount;
    ProbeFreePage(LPage, LBuf);
  end;
  ProbeStats(LSamples, Result.P50Us, Result.P99Us, Result.MaxUs, Result.N);
  Result.RssKb := ProbeRssKb;
  if (Result.P50Us <= 0) or (LLines <= 0) then
    Result.Ok := False;
  Result.Detail := 'lines=' + IntToStr(LLines);
end;

function RunProbeType(const O: TProbeOptions; const AText: string): TProbeResult;
const
  kKeys = 'abcdefghijklmnopqrst';
var
  LPage: TEditorPageCtl;
  LBuf: TBuffer;
  LLay: TTuiLayout;
  LFail: string;
  LSamples: array of Int64;
  LI, LJ, LIdx: Integer;
  LStart: TInstant;
  LTyped, LContent: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  ProbeInitResult(Result, 'type', O.Path, System.Length(AText));
  Result.Rounds := O.Rounds;
  if not ProbeOpenPage(O, AText, LPage, LBuf, LLay, LFail) then
  begin
    Result.Ok := False;
    Result.Detail := 'open failed: ' + LFail;
    Exit;
  end;
  try
    { 预热 2 键：行缓存/高亮进稳态，不计样本。 }
    LPage.KeyOp(KeyCharEvent(Ord('x'), []).Key, LEffects, LHandled);
    LPage.Render(LBuf, LLay);
    LPage.KeyOp(KeyCharEvent(Ord('y'), []).Key, LEffects, LHandled);
    LPage.Render(LBuf, LLay);
    SetLength(LSamples, O.Rounds * O.Keys);
    LIdx := 0;
    for LI := 0 to O.Rounds - 1 do
      for LJ := 0 to O.Keys - 1 do
      begin
        LStart := TInstant.Now;
        LPage.KeyOp(KeyCharEvent(Ord(kKeys[LJ mod 20 + 1]), []).Key,
          LEffects, LHandled);
        LPage.Render(LBuf, LLay);
        LSamples[LIdx] := TInstant.Now.DurationSince(LStart).AsMicroseconds;
        Inc(LIdx);
      end;
    ProbeStats(LSamples, Result.P50Us, Result.P99Us, Result.MaxUs, Result.N);
    LTyped := 'xy';
    for LI := 1 to O.Rounds do
      for LJ := 0 to O.Keys - 1 do
        LTyped := LTyped + kKeys[LJ mod 20 + 1];
    LContent := LPage.Ed.Editor.Content;
    if System.Copy(LContent, 1, System.Length(LTyped)) <> LTyped then
      Result.Ok := False;
    Result.RssKb := ProbeRssKb;
    Result.Detail := 'typed=' + IntToStr(System.Length(LTyped));
  finally
    ProbeFreePage(LPage, LBuf);
  end;
end;

function RunProbeUndoRedo(const O: TProbeOptions; const AText: string;
  ADoRedo: Boolean): TProbeResult;
var
  LPage: TEditorPageCtl;
  LBuf: TBuffer;
  LLay: TTuiLayout;
  LFail: string;
  LSamples: array of Int64;
  LI: Integer;
  LStart: TInstant;
  LBase: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  if ADoRedo then
    ProbeInitResult(Result, 'redo', O.Path, System.Length(AText))
  else
    ProbeInitResult(Result, 'undo', O.Path, System.Length(AText));
  Result.Rounds := O.Rounds;
  if not ProbeOpenPage(O, AText, LPage, LBuf, LLay, LFail) then
  begin
    Result.Ok := False;
    Result.Detail := 'open failed: ' + LFail;
    Exit;
  end;
  try
    LBase := LPage.Ed.Editor.Content;
    SetLength(LSamples, O.Rounds);
    for LI := 0 to O.Rounds - 1 do
    begin
      { 准备态（不计时）：插一个字符 = 一个撤销步。 }
      LPage.KeyOp(KeyCharEvent(Ord('x'), []).Key, LEffects, LHandled);
      LPage.Render(LBuf, LLay);
      if ADoRedo then
      begin
        LPage.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key, LEffects, LHandled);
        LPage.Render(LBuf, LLay);
      end;
      LStart := TInstant.Now;
      if ADoRedo then
        LPage.KeyOp(KeyCharEvent(Ord('y'), [kmCtrl]).Key, LEffects, LHandled)
      else
        LPage.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key, LEffects, LHandled);
      LPage.Render(LBuf, LLay);
      LSamples[LI] := TInstant.Now.DurationSince(LStart).AsMicroseconds;
      if ADoRedo then
      begin
        if LPage.Ed.Editor.Content = LBase then
          Result.Ok := False;
        { 复位到基态，下一轮重新准备。 }
        LPage.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key, LEffects, LHandled);
        LPage.Render(LBuf, LLay);
      end
      else if LPage.Ed.Editor.Content <> LBase then
        Result.Ok := False;
    end;
    ProbeStats(LSamples, Result.P50Us, Result.P99Us, Result.MaxUs, Result.N);
    Result.RssKb := ProbeRssKb;
    Result.Detail := 'rounds=' + IntToStr(O.Rounds);
  finally
    ProbeFreePage(LPage, LBuf);
  end;
end;

function RunProbeScroll(const O: TProbeOptions; const AText: string): TProbeResult;
var
  LPage: TEditorPageCtl;
  LBuf: TBuffer;
  LLay: TTuiLayout;
  LFail: string;
  LSamples: array of Int64;
  LI, LFromRow, LToRow: Integer;
  LStart: TInstant;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  ProbeInitResult(Result, 'scroll', O.Path, System.Length(AText));
  Result.Rounds := 1;
  if not ProbeOpenPage(O, AText, LPage, LBuf, LLay, LFail) then
  begin
    Result.Ok := False;
    Result.Detail := 'open failed: ' + LFail;
    Exit;
  end;
  try
    LFromRow := LPage.Ed.Editor.CursorRow;
    SetLength(LSamples, O.ScrollN);
    for LI := 0 to O.ScrollN - 1 do
    begin
      LStart := TInstant.Now;
      LPage.KeyOp(KeyCodeEvent(kcPageDown, []).Key, LEffects, LHandled);
      LPage.Render(LBuf, LLay);
      LSamples[LI] := TInstant.Now.DurationSince(LStart).AsMicroseconds;
    end;
    LToRow := LPage.Ed.Editor.CursorRow;
    ProbeStats(LSamples, Result.P50Us, Result.P99Us, Result.MaxUs, Result.N);
    Result.RssKb := ProbeRssKb;
    if (Result.P50Us <= 0) or (LToRow <= LFromRow) then
      Result.Ok := False;
    Result.Detail := 'from_row=' + IntToStr(LFromRow) + ' to_row=' +
      IntToStr(LToRow);
  finally
    ProbeFreePage(LPage, LBuf);
  end;
end;

function RunProbeWrap(const O: TProbeOptions; const AText: string): TProbeResult;
var
  LPage: TEditorPageCtl;
  LBuf: TBuffer;
  LLay: TTuiLayout;
  LFail: string;
  LSamples: array of Int64;
  LI, LFirstLen, LSegs, LCols: Integer;
  LStart: TInstant;
  LBreaks: TTuiWrapBreaks;
  LColStarts: TTuiWrapBreaks;
begin
  ProbeInitResult(Result, 'wrap', O.Path, System.Length(AText));
  Result.Rounds := O.Rounds;
  SetLength(LSamples, O.Rounds);
  LSegs := 0;
  LCols := 0;
  for LI := 0 to O.Rounds - 1 do
  begin
    LStart := TInstant.Now;
    if not ProbeOpenPage(O, AText, LPage, LBuf, LLay, LFail) then
    begin
      Result.Ok := False;
      Result.Detail := 'open failed: ' + LFail;
      Exit;
    end;
    LSamples[LI] := TInstant.Now.DurationSince(LStart).AsMicroseconds;
    if LI = 0 then
    begin
      LFirstLen := System.Pos(#10, AText) - 1;
      if LFirstLen <= 0 then
        LFirstLen := System.Length(AText);
      LCols := LPage.Ed.WrapCols;
      LSegs := TuiWrapBreaksCols(PAnsiChar(AText), LFirstLen, LCols,
        LBreaks, LColStarts);
    end;
    ProbeFreePage(LPage, LBuf);
  end;
  ProbeStats(LSamples, Result.P50Us, Result.P99Us, Result.MaxUs, Result.N);
  Result.RssKb := ProbeRssKb;
  if (Result.P50Us <= 0) or (LCols <= 0) or (LSegs < 1) then
    Result.Ok := False;
  Result.Detail := 'cols=' + IntToStr(LCols) + ' wrap_segs=' + IntToStr(LSegs);
end;

function RunProbeFind(const O: TProbeOptions; const AText: string): TProbeResult;
var
  LPage: TEditorPageCtl;
  LBuf: TBuffer;
  LLay: TTuiLayout;
  LFail: string;
  LSamples: array of Int64;
  LI, LHits, LPrevHits: Integer;
  LStart: TInstant;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  ProbeInitResult(Result, 'find', O.Path, System.Length(AText));
  Result.Rounds := O.Rounds;
  SetLength(LSamples, O.Rounds);
  LHits := 0;
  for LI := 0 to O.Rounds - 1 do
  begin
    if not ProbeOpenPage(O, AText, LPage, LBuf, LLay, LFail) then
    begin
      Result.Ok := False;
      Result.Detail := 'open failed: ' + LFail;
      Exit;
    end;
    LStart := TInstant.Now;
    LPage.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    { T4.1：显式标志键先切，再送查询（与真用户键序一致，计时含开关） }
    if O.WholeWord then
      LPage.KeyOp(KeyCharEvent(Ord('w'), [kmAlt]).Key, LEffects, LHandled);
    if O.Regex then
      LPage.KeyOp(KeyCharEvent(Ord('r'), [kmAlt]).Key, LEffects, LHandled);
    if O.ExplicitCase then
      LPage.KeyOp(KeyCharEvent(Ord('m'), [kmAlt]).Key, LEffects, LHandled);
    ProbeSendText(LPage, O.FindPat);
    LPage.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    LSamples[LI] := TInstant.Now.DurationSince(LStart).AsMicroseconds;
    LPrevHits := LPage.Ed.FindHitCount;
    if (LPrevHits <= 0) or (not LPage.Ed.FindActive) then
      Result.Ok := False;
    if LI = 0 then
      LHits := LPrevHits;
    ProbeFreePage(LPage, LBuf);
  end;
  ProbeStats(LSamples, Result.P50Us, Result.P99Us, Result.MaxUs, Result.N);
  Result.RssKb := ProbeRssKb;
  if Result.P50Us <= 0 then
    Result.Ok := False;
  Result.Detail := 'pat=' + O.FindPat + ' hits=' + IntToStr(LHits) +
    ' regex=' + BoolStr(O.Regex) + ' case=' + BoolStr(O.ExplicitCase);
end;

function RunProbeReplace(const O: TProbeOptions;
  const AText: string): TProbeResult;
var
  LPage: TEditorPageCtl;
  LBuf: TBuffer;
  LLay: TTuiLayout;
  LFail: string;
  LSamples: array of Int64;
  LI, LHits: Integer;
  LStart: TInstant;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  ProbeInitResult(Result, 'replace', O.Path, System.Length(AText));
  Result.Rounds := O.Rounds;
  SetLength(LSamples, O.Rounds);
  LHits := 0;
  for LI := 0 to O.Rounds - 1 do
  begin
    if not ProbeOpenPage(O, AText, LPage, LBuf, LLay, LFail) then
    begin
      Result.Ok := False;
      Result.Detail := 'open failed: ' + LFail;
      Exit;
    end;
    LPage.KeyOp(KeyCharEvent(Ord('h'), [kmCtrl]).Key, LEffects, LHandled);
    ProbeSendText(LPage, O.ReplaceFrom);
    LHits := LPage.Ed.FindHitCount;
    LPage.KeyOp(KeyCodeEvent(kcTab, []).Key, LEffects, LHandled);
    ProbeSendText(LPage, O.ReplaceTo);
    LStart := TInstant.Now;
    LPage.KeyOp(KeyCodeEvent(kcEnter, [kmCtrl]).Key, LEffects, LHandled);
    LPage.Render(LBuf, LLay);
    LSamples[LI] := TInstant.Now.DurationSince(LStart).AsMicroseconds;
    if (LHits <= 0) or (LPage.Ed.FindHitCount <> 0) then
      Result.Ok := False;
    if System.Pos(O.ReplaceFrom, LPage.Ed.Editor.Content) <> 0 then
      Result.Ok := False;
    ProbeFreePage(LPage, LBuf);
  end;
  ProbeStats(LSamples, Result.P50Us, Result.P99Us, Result.MaxUs, Result.N);
  Result.RssKb := ProbeRssKb;
  if Result.P50Us <= 0 then
    Result.Ok := False;
  Result.Detail := 'from=' + O.ReplaceFrom + ' to=' + O.ReplaceTo +
    ' hits=' + IntToStr(LHits);
end;

{ T8.2：真编辑器崩溃恢复探针。
  pmSwap   = 打开真实文件 → 键入未保存编辑 → 写原子 swap → 不保存（模拟崩溃前）
  pmRecover= 从 swap 读回记录 → 断言未保存内容/路径/caret 与写入时一致
  pmDiscard= 删除 swap → 断言已无恢复记录
  外壳脚本负责在 pmSwap 之后 kill -9 再跑 pmRecover，验证「进程被杀也不丢」。 }
function RunProbeRecovery(const O: TProbeOptions;
  const AText: string): TProbeResult;
var
  LPage: TEditorPageCtl;
  LBuf: TBuffer;
  LLay: TTuiLayout;
  LFail: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
  LRec, LGot: TEditorRecoveryRecord;
  LNow: Int64;
begin
  ProbeInitResult(Result, 'recovery', O.Path, System.Length(AText));
  Result.Detail := O.SwapDir;
  if O.SwapDir = '' then
  begin
    Result.Ok := False;
    Result.Detail := 'missing swap dir';
    Exit;
  end;
  LNow := Int64(GetTickCount64) + 1000000000;  { 远大于 0 且不与 ts=0 冲突 }
  case O.Mode of
    pmSwap:
      begin
        if not ProbeOpenPage(O, AText, LPage, LBuf, LLay, LFail) then
        begin
          Result.Ok := False; Result.Detail := 'open failed: ' + LFail; Exit;
        end;
        { 真 KeyOp：产生未保存编辑（与 --save 同款脏面路径）。 }
        LPage.KeyOp(KeyCharEvent(Ord('Z'), []).Key, LEffects, LHandled);
        LPage.Render(LBuf, LLay);
        LRec.Path := O.Path;
        LRec.Content := LPage.Ed.EditorContent;
        LRec.CaretByte := LPage.CaretByteProbe;
        LRec.DocVersion := LPage.DocVersion;
        LRec.TimestampMs := LNow;
        Result.Ok := EditorRecoverySave(O.SwapDir, LRec);
        if not Result.Ok then
          Result.Detail := 'swap save failed'
        else
          Result.Detail := 'swap written: bytes=' +
            IntToStr(System.Length(LRec.Content));
        ProbeFreePage(LPage, LBuf);
        { --hold：写完 swap 后不返回，等外壳 SIGKILL，证明恢复只依赖
          磁盘上那一份原子快照，不依赖进程内状态或正常退出清理。 }
        if O.SwapHold then
        begin
          WriteLn('probe=hold swap ready');
          Flush(Output);
          while True do
            MsSleep(50);
        end;
      end;
    pmRecover:
      begin
        Result.Ok := EditorRecoveryLoad(O.SwapDir, O.Path, LNow, LGot);
        if not Result.Ok then
        begin
          Result.Detail := 'no valid recovery record';
          Exit;
        end;
        { 恢复的内容必须包含未保存键入的 'Z'，且不等于磁盘原文。 }
        if System.Pos('Z', LGot.Content) = 0 then
        begin
          Result.Ok := False; Result.Detail := 'recovered content lost edit';
          Exit;
        end;
        if LGot.Content = AText then
        begin
          Result.Ok := False;
          Result.Detail := 'recovered content equals on-disk (no unsaved edit)';
          Exit;
        end;
        Result.Detail := 'recovered: bytes=' +
          IntToStr(System.Length(LGot.Content)) +
          ' caret=' + IntToStr(LGot.CaretByte);
      end;
    pmDiscard:
      begin
        Result.Ok := EditorRecoveryDelete(O.SwapDir, O.Path) and
          (not EditorRecoveryLoad(O.SwapDir, O.Path, LNow, LGot));
        Result.Detail := 'swap discarded';
      end;
  else
    Result.Ok := False;
    Result.Detail := 'internal: bad recovery mode';
  end;
end;

{ R997：性能红线真进程基准。
  A = 修后路径：2s 节流窗内每拍只调 EditorRecoveryGateOpen（O(1)）；
  B = 旧路径：每拍整篇拷贝 + WyHashStr(1MiB)（实测 ≈615µs/次）。
  各 60 次，门判 A_total < B_total / 10，且打印两组真实 µs。 }
function RunProbeRecoveryGateBench(const O: TProbeOptions;
  const AText: string): TProbeResult;
var
  LBig, LCopy: string;
  LA, LB: TInstant;
  LI: Integer;
  LAUs, LBUs: Int64;
  LH: QWord;
  LSink: Int64;
begin
  ProbeInitResult(Result, 'recovery-gate', O.Path, System.Length(AText));
  System.SetLength(LBig, 1024 * 1024);
  for LI := 1 to System.Length(LBig) do
    LBig[LI] := AnsiChar(Ord('a') + (LI mod 26));
  { A：闸门关闭（上次写于 now，未到 2s），60 拍纯 O(1) 判据。
    LSink 累加并写进 Detail，防编译器把循环消掉。 }
  LSink := 0;
  LA := TInstant.Now;
  for LI := 1 to 60 do
    if EditorRecoveryGateOpen(1, 10000, 10000) then
      LSink := LSink + 1;            { 闸门关闭：恒不执行 }
  LAUs := TInstant.Now.DurationSince(LA).AsMicroseconds;
  { B：旧路径，60 拍每拍拷贝 + 1MiB 哈希（结果累加进 LSink）。 }
  LB := TInstant.Now;
  for LI := 1 to 60 do
  begin
    LCopy := LBig;
    LH := WyHashStr(LCopy, 0);
    LSink := LSink + Int64(LH and 1);
  end;
  LBUs := TInstant.Now.DurationSince(LB).AsMicroseconds;
  Result.Detail := 'gate_us=' + IntToStr(LAUs) + ' old_us=' +
    IntToStr(LBUs) + ' ratio=' + IntToStr(LBUs div (LAUs + 1)) +
    ' sink=' + IntToStr(LSink);
  { 硬判据：60 拍 O(1) 闸门必须 < 500µs；旧路径必须显著更慢（>10x）。
    负控里 A 组若每拍做 1MiB 哈希会到万 µs 级，立刻判红。 }
  Result.Ok := (LAUs < 500) and (LAUs * 10 < LBUs);
end;

function RunProbeSave(const O: TProbeOptions; const AText: string): TProbeResult;
var
  LPage: TEditorPageCtl;
  LBuf: TBuffer;
  LLay: TTuiLayout;
  LFail, LOutPath, LOutText, LBack: string;
  LSamples: array of Int64;
  LI: Integer;
  LStart: TInstant;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  ProbeInitResult(Result, 'save', O.Path, System.Length(AText));
  Result.Rounds := O.Rounds;
  SetLength(LSamples, O.Rounds);
  for LI := 0 to O.Rounds - 1 do
  begin
    if not ProbeOpenPage(O, AText, LPage, LBuf, LLay, LFail) then
    begin
      Result.Ok := False;
      Result.Detail := 'open failed: ' + LFail;
      Exit;
    end;
    { 脏面才起存（SaveBegin 仅 fdsDirty 起存）。 }
    LPage.KeyOp(KeyCharEvent(Ord('x'), []).Key, LEffects, LHandled);
    LPage.Render(LBuf, LLay);
    LOutPath := PathJoin2(GetTempDir, 'editor-probe-save-' + IntToStr(LI) +
      '.pas');
    LStart := TInstant.Now;
    if not LPage.SaveBegin(LOutText, LOutPath) then
    begin
      Result.Ok := False;
      Result.Detail := 'save begin refused';
      ProbeFreePage(LPage, LBuf);
      Exit;
    end;
    if O.SavePath <> '' then
      LOutPath := O.SavePath;
    WriteFileText(LOutPath, LOutText);
    LPage.SaveFinished(True, '');
    LSamples[LI] := TInstant.Now.DurationSince(LStart).AsMicroseconds;
    LBack := ReadFileText(LOutPath);
    if LBack <> LOutText then
      Result.Ok := False;
    try
      DeleteFile(LOutPath);
    except
    end;
    ProbeFreePage(LPage, LBuf);
  end;
  ProbeStats(LSamples, Result.P50Us, Result.P99Us, Result.MaxUs, Result.N);
  Result.RssKb := ProbeRssKb;
  if Result.P50Us <= 0 then
    Result.Ok := False;
  Result.Detail := 'path=' + O.SavePath;
end;

function RunProbeMem(const O: TProbeOptions; const AText: string): TProbeResult;
var
  LPage: TEditorPageCtl;
  LBuf: TBuffer;
  LLay: TTuiLayout;
  LFail: string;
  LI, LK: Integer;
  LMem, LPeak, LRssFirst, LRssLast: Int64;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  ProbeInitResult(Result, 'mem', O.Path, System.Length(AText));
  Result.Rounds := O.Rounds;
  Result.N := O.Rounds;
  LPeak := 0;
  LRssFirst := 0;
  LRssLast := 0;
  for LI := 0 to O.Rounds - 1 do
  begin
    if not ProbeOpenPage(O, AText, LPage, LBuf, LLay, LFail) then
    begin
      Result.Ok := False;
      Result.Detail := 'open failed: ' + LFail;
      Exit;
    end;
    try
      LMem := LPage.Ed.MemoryBytes;
      if LMem > LPeak then
        LPeak := LMem;
      { T1.4：标准负载 = 每轮 O.Keys 次编辑（探针 --keys；内存峰值随
        undo 快照增长取样）。 }
      for LK := 1 to O.Keys do
      begin
        LPage.KeyOp(KeyCharEvent(Ord('x'), []).Key, LEffects, LHandled);
        LMem := LPage.Ed.MemoryBytes;
        if LMem > LPeak then
          LPeak := LMem;
      end;
      LRssLast := ProbeRssKb;
      if LI = 0 then
        LRssFirst := LRssLast;
    finally
      ProbeFreePage(LPage, LBuf);
    end;
  end;
  Result.RssKb := LRssLast;
  Result.Detail := 'content_bytes=' + IntToStr(System.Length(AText)) +
    ' peak_bytes=' + IntToStr(LPeak) +
    ' rss_first_kb=' + IntToStr(LRssFirst) +
    ' rss_last_kb=' + IntToStr(LRssLast);
  { 不比较正文长度（编辑后必然变化）；内容自证在每轮 Open 已做。 }
end;

function RunProbeComplete(const O: TProbeOptions;
  const AText: string): TProbeResult;
var
  LPage: TEditorPageCtl;
  LBuf: TBuffer;
  LLay: TTuiLayout;
  LFail: string;
  LSamples: array of Int64;
  LI, LCount: Integer;
  LStart: TInstant;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  ProbeInitResult(Result, 'complete', O.Path, System.Length(AText));
  Result.Rounds := O.Rounds;
  SetLength(LSamples, O.Rounds);
  LCount := 0;
  for LI := 0 to O.Rounds - 1 do
  begin
    if not ProbeOpenPage(O, AText, LPage, LBuf, LLay, LFail) then
    begin
      Result.Ok := False;
      Result.Detail := 'open failed: ' + LFail;
      Exit;
    end;
    { 手动补全（Ctrl+Space）在文首空 token 上开面；计时 = 开面 + 整帧。 }
    ProbeSendText(LPage, 'pro');
    LStart := TInstant.Now;
    LPage.KeyOp(KeyCharEvent(32, [kmCtrl]).Key, LEffects, LHandled);
    LPage.Render(LBuf, LLay);
    LSamples[LI] := TInstant.Now.DurationSince(LStart).AsMicroseconds;
    LCount := LPage.CompletionCount;
    if LCount <= 0 then
      Result.Ok := False;
    ProbeFreePage(LPage, LBuf);
  end;
  ProbeStats(LSamples, Result.P50Us, Result.P99Us, Result.MaxUs, Result.N);
  Result.RssKb := ProbeRssKb;
  if Result.P50Us <= 0 then
    Result.Ok := False;
  Result.Detail := 'count=' + IntToStr(LCount);
end;

function RunProbeThemeCycle(const O: TProbeOptions;
  const AText: string): TProbeResult;
const
  kThemeIds: array[0..4] of TTuiThemeId = (ttGrokNight, ttObsidian,
    ttAtelier, ttCatppuccinMocha, ttTokyoNight);
var
  LPage: TEditorPageCtl;
  LBuf: TBuffer;
  LLay: TTuiLayout;
  LFail: string;
  LSamples: array of Int64;
  LI: Integer;
  LStart: TInstant;
  LTheme: TTuiTheme;
begin
  ProbeInitResult(Result, 'theme-cycle', O.Path, System.Length(AText));
  Result.Rounds := 1;
  if not ProbeOpenPage(O, AText, LPage, LBuf, LLay, LFail) then
  begin
    Result.Ok := False;
    Result.Detail := 'open failed: ' + LFail;
    Exit;
  end;
  try
    SetLength(LSamples, O.ThemeN);
    for LI := 0 to O.ThemeN - 1 do
    begin
      LStart := TInstant.Now;
      LTheme := TuiThemeBuild(kThemeIds[LI mod 5]);
      LPage.SetTheme(LTheme);
      LPage.Render(LBuf, LLay);
      LSamples[LI] := TInstant.Now.DurationSince(LStart).AsMicroseconds;
    end;
    ProbeStats(LSamples, Result.P50Us, Result.P99Us, Result.MaxUs, Result.N);
    Result.RssKb := ProbeRssKb;
    if Result.P50Us <= 0 then
      Result.Ok := False;
    Result.Detail := 'cycles=' + IntToStr(O.ThemeN);
  finally
    ProbeFreePage(LPage, LBuf);
  end;
end;

function RunProbeBuffers(const O: TProbeOptions;
  const AText: string): TProbeResult;
var
  LPage: TEditorPageCtl;
  LBuf: TBuffer;
  LLay: TTuiLayout;
  LFail, LTextB, LHead, LHead0, LContent: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
  LLabelA, LLabelB, LActiveOpen, LActiveNext, LActiveBack: string;
  LStateOk: Boolean;

  procedure SwitchNext;
  begin
    LPage.KeyOp(KeyCodeEvent(kcTab, [kmCtrl]).Key, LEffects, LHandled);
  end;

  procedure SwitchPrev;
  begin
    LPage.KeyOp(KeyCodeEvent(kcTab, [kmCtrl, kmShift]).Key,
      LEffects, LHandled);
  end;

begin
  ProbeInitResult(Result, 'buffers', EditorBufferLabel(O.Path),
    System.Length(AText));
  Result.Ok := False;
  LTextB := '';
  try
    LTextB := ReadFileTextVerbatim(O.BufferPath);
  except
    Result.Detail := 'second read failed: ' + O.BufferPath;
    Exit;
  end;
  if not ProbeOpenPage(O, AText, LPage, LBuf, LLay, LFail) then
  begin
    Result.Detail := 'open failed: ' + LFail;
    Exit;
  end;
  try
    if not LPage.Open(O.BufferPath, LTextB, tfrOk, System.Length(LTextB),
      FileHasNul(LTextB), UTF8ValidString(LTextB), '', LFail) then
    begin
      Result.Detail := 'second open failed: ' + LFail;
      Exit;
    end;
    LStateOk := True;
    LLabelA := EditorBufferLabel(O.Path);
    LLabelB := EditorBufferLabel(O.BufferPath);
    LActiveOpen := EditorBufferLabel(LPage.Ed.PathText);
    if (LPage.BufferCount <> 2) or (LActiveOpen <> LLabelB) then
      LStateOk := False;
    { B 先键入 BBB：内容隔离与 dirty 标记都要在可见 tab 面上成立。 }
    ProbeSendText(LPage, 'BBB');
    LPage.Render(LBuf, LLay);
    LHead0 := ProbeSlice(LBuf, 0, 0, 64);
    LHead := LHead0;
    if (System.Copy(LPage.Ed.Editor.Content, 1, 3) <> 'BBB') or
      (Pos(LLabelA, LHead) <= 0) or
      (Pos('[' + LLabelB + ' ●]', LHead) <= 0) then
      LStateOk := False;
    { Ctrl+Tab 切到 A：内容立刻换成 A 的，BBB 不泄漏。 }
    SwitchNext;
    LActiveNext := EditorBufferLabel(LPage.Ed.PathText);
    LContent := LPage.Ed.Editor.Content;
    if (LActiveNext <> LLabelA) or (System.Copy(LContent, 1, 3) = 'BBB') then
      LStateOk := False;
    ProbeSendText(LPage, 'AAA');
    { 再切回 B：B 自己的 BBB 仍在，A 的 AAA 未泄漏。 }
    SwitchNext;
    LContent := LPage.Ed.Editor.Content;
    if System.Copy(LContent, 1, 3) <> 'BBB' then
      LStateOk := False;
    SwitchPrev;
    LActiveBack := EditorBufferLabel(LPage.Ed.PathText);
    LContent := LPage.Ed.Editor.Content;
    if (LActiveBack <> LLabelA) or (System.Copy(LContent, 1, 3) <> 'AAA') then
      LStateOk := False;
    LPage.Render(LBuf, LLay);
    LHead := ProbeSlice(LBuf, 0, 0, 64);
    if Pos('[' + LLabelA + ' ●]', LHead) <= 0 then
      LStateOk := False;
    Result.N := LPage.BufferCount;
    Result.Ok := LStateOk and (Result.N = 2);
    Result.RssKb := ProbeRssKb;
    { PTY 断言面：逐行输出（每行 < 终端宽，避免长 detail 在 200 列处折断）；
      --json 仍只输出单行 JSON。 }
    if not O.Json then
    begin
      WriteLn('buffers tabs=', Result.N);
      WriteLn('buffers isolate=', BoolStr(LStateOk));
      WriteLn('buffers active0=', LActiveOpen);
      WriteLn('buffers next=', LActiveNext);
      WriteLn('buffers back=', LActiveBack);
      WriteLn('buffers header0=', LHead0);
      WriteLn('buffers header=', LHead);
    end;
    Result.Detail := 'tabs=' + IntToStr(Result.N) +
      ' isolate=' + BoolStr(LStateOk) +
      ' next=' + LActiveNext + ' back=' + LActiveBack +
      ' active_at_open=' + LActiveOpen;
  finally
    ProbeFreePage(LPage, LBuf);
  end;
end;

function RunProbeMode(const O: TProbeOptions; const AText: string;
  AVerdict: TEditorOpenVerdict): TProbeResult;
begin
  ProbeInitResult(Result, 'open', O.Path, System.Length(AText));
  { 只读超帽仍可打开（read-only 降级）；binary/badenc/overcap 才拒。 }
  if (AVerdict <> eovOk) and (AVerdict <> eovReadOnlyOverCap) then
  begin
    Result.Ok := False;
    Result.Detail := 'open rejected: ' + VerdictText(AVerdict);
    Exit;
  end;
  case O.Mode of
    pmOpen: Result := RunProbeOpen(O, AText);
    pmType: Result := RunProbeType(O, AText);
    pmUndo: Result := RunProbeUndoRedo(O, AText, False);
    pmRedo: Result := RunProbeUndoRedo(O, AText, True);
    pmScroll: Result := RunProbeScroll(O, AText);
    pmWrap: Result := RunProbeWrap(O, AText);
    pmFind: Result := RunProbeFind(O, AText);
    pmReplace: Result := RunProbeReplace(O, AText);
    pmSave: Result := RunProbeSave(O, AText);
    pmMem: Result := RunProbeMem(O, AText);
    pmComplete: Result := RunProbeComplete(O, AText);
    pmThemeCycle: Result := RunProbeThemeCycle(O, AText);
    pmBuffers: Result := RunProbeBuffers(O, AText);
    pmSwap, pmRecover, pmDiscard: Result := RunProbeRecovery(O, AText);
    pmRecoveryGateBench: Result := RunProbeRecoveryGateBench(O, AText);
  else
    begin
      Result.Ok := False;
      Result.Detail := 'internal: legacy mode reached new runner';
    end;
  end;
  if AVerdict = eovReadOnlyOverCap then
    Result.Detail := Result.Detail + ' readonly=1';
end;

procedure EmitProbeResult(const R: TProbeResult; AJson: Boolean);
var
  LVerdict: string;
begin
  if R.Ok then
    LVerdict := 'ok'
  else
    LVerdict := 'fail';
  if AJson then
    WriteLn('{"mode":"', JsonEscape(R.Mode), '","file":"',
      JsonEscape(R.FilePath), '","bytes":', R.Bytes, ',"rounds":', R.Rounds,
      ',"n":', R.N, ',"p50_us":', R.P50Us, ',"p99_us":', R.P99Us,
      ',"max_us":', R.MaxUs, ',"rss_kb":', R.RssKb, ',"verdict":"',
      LVerdict, '","detail":"', JsonEscape(R.Detail), '"}')
  else
    WriteLn('probe=mode=', R.Mode, ' file=', R.FilePath, ' bytes=', R.Bytes,
      ' rounds=', R.Rounds, ' n=', R.N, ' p50_us=', R.P50Us,
      ' p99_us=', R.P99Us, ' max_us=', R.MaxUs, ' rss_kb=', R.RssKb,
      ' verdict=', LVerdict, ' detail=', R.Detail);
end;

begin
  if not ParseProbeArgs(LOpts, LParseErr) then
  begin
    if LOpts.Help then
    begin
      WriteLn(kProbeUsage);
      Halt(0);
    end;
    WriteLn('probe=FAIL usage ', LParseErr);
    Halt(2);
  end;
  if LOpts.Help then
  begin
    WriteLn(kProbeUsage);
    Halt(0);
  end;
  if LOpts.Mode <> pmLegacy then
  begin
    LPath := LOpts.Path;
    { 逐字节原样读：坏 UTF-8 必须走到打开门（ReadFileText 会先解码，
      把非法字节洗成合法 UTF-8，门形同虚设）。 }
    try
      LText := ReadFileTextVerbatim(LPath);
    except
      WriteLn('probe=FAIL io detail=read failed: ', LPath);
      Halt(4);
    end;
    LVerdict := FileOpenCheck(System.Length(LText), FileHasNul(LText),
      UTF8ValidString(LText));
    LProbeRes := RunProbeMode(LOpts, LText, LVerdict);
    EmitProbeResult(LProbeRes, LOpts.Json);
    if (LVerdict <> eovOk) and (LVerdict <> eovReadOnlyOverCap) then
      Halt(3);
    if not LProbeRes.Ok then
      Halt(4);
    Halt(0);
  end;
  LOk := True;
  LPath := LOpts.Path;
  try
    LText := ReadFileTextVerbatim(LPath);
  except
    WriteLn('probe=FAIL io detail=read failed: ', LPath);
    Halt(4);
  end;
  LVerdict := FileOpenCheck(System.Length(LText), FileHasNul(LText),
    UTF8ValidString(LText));
  LLang := DetectLanguageByTool('read', LPath);

  { highlight: first paint + doc upgrade on line 0 (real per-line path:
    行表与行体走 core facade——caret 口径：行数 = 1 + #10 数，空文 1 行、
    末行尾 LF 开空尾行（'a'+#10 → 2 行）；行体不含 LF/CR 终止符） }
  LineIndexBuildEditor(LText, LStarts);
  SetLength(LLineArr, System.Length(LStarts));
  for LI := 0 to System.Length(LStarts) - 1 do
    if LineRangeOf(LText, LStarts, UInt32(LI) + 1, LStart, LLen) then
      LLineArr[LI] := System.Copy(LText, SizeInt(LStart) + 1, SizeInt(LLen));
  LLines := System.Length(LLineArr);   { lines= 与高亮行表同源（caret 口径） }

  LSrc := TProbeLineSource.Create(LLineArr);
  LH := TEditorHighlight.Create(LLang, @LSrc.GetLine, LSrc.LineCount);
  try
    if System.Length(LLineArr) > 0 then
    begin
      { 首屏行级 = code888.tui.syntax.TokenizeLine 单源（升级面已不持行文本） }
      LL0 := TokenizeLine(LLineArr[0], LLang);
      LH.UpgradeToLine(High(LLineArr));
    end;
    LUpN := LH.UpgradeTokens(0, @LBuf[0], 64);
  finally
    LH.Free;
    LSrc.Free;                         { 行指针归提供者所有：其晚于高亮面释放 }
  end;

  { buffer edit: replace first 'procedure' with 'function' on the live core
    IInputEditor（整文替换 = 单撤销步），Undo/Redo 往返自证 }
  LPos := System.Pos('procedure', LText);
  if LPos > 0 then
  begin
    LNew := System.Copy(LText, 1, LPos - 1) + 'function' +
      System.Copy(LText, LPos + 9, System.Length(LText));
    LEd := TInputEditor.New;
    LEd.ReplaceContent(LText, 0);
    LEd.ReplaceContent(LNew, 0);
    LEd.Undo;
    LDepth := 1;                     { 一步撤销即回编辑前文本 }
    if LEd.Content <> LText then
      LOk := False;
    LEd.Redo;
    if LEd.Content <> LNew then
      LOk := False;
  end
  else
    LOk := False;

  { E3-T2 find stage：shipped 编辑页（gutter / 命中装饰 / 页脚栏 / 跳转 /
    全部替换单撤销步）真渲染，数值由 PTY 场景断言。 }
  LQuery := 'procedure';
  LPage := TEditorPageCtl.Create(TuiThemeBuild(ttGrokNight));
  LScreen := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  LGutterOk := False;
  LHitOk := False;
  LGotoOk := False;
  LUndoOk := False;
  LBarOk := False;
  LFindHits := 0;
  LReplaceN := 0;
  try
    LLay := Default(TTuiLayout);
    LLay.Side := TRect.Make(0, 0, 100, 30);
    if not LPage.Open(LPath, LText, tfrOk, System.Length(LText), False,
      True, '', LFailNote) then
      LOk := False;
    LContent0 := LPage.Ed.Editor.Content;
    LPage.Render(LScreen, LLay);
    { 16 行夹具 → gutter 宽 3（位数 2 + 1）：行 1 = ' 1 '，正文 x=3 }
    LGutterOk := (ProbeGlyph(LScreen, 1, 1) = '1') and
      (ProbeGlyph(LScreen, 2, 1) = ' ') and
      (ProbeGlyph(LScreen, 3, 1) = System.Copy(LText, 1, 1));

    LPage.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    for LI := 1 to System.Length(LQuery) do
      LPage.KeyOp(KeyCharEvent(Ord(LQuery[LI]), []).Key, LEffects, LHandled);
    LFindHits := LPage.Ed.FindHitCount;
    LBarText := LPage.BarText;
    LBarOk := LHandled and (LPage.BarKind = ebkFind) and
      (System.Pos(' 1/' + IntToStr(LFindHits), LBarText) > 0);
    LPage.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    LBarOk := LBarOk and (LPage.BarKind = ebkNone) and LPage.Ed.FindActive;

    { 当前命中：光标落在命中起点 → 后一格起反色底（Primary） }
    LCurStyle := ThemeStyleFindCurrent(TuiThemeBuild(ttGrokNight));
    LMatBg := ThemeStyleFindMatch(TuiThemeBuild(ttGrokNight)).Bg;
    LPage.Render(LScreen, LLay);
    LCurRow := LPage.Ed.Editor.CursorRow;
    LCurVis := ProbeVisualRow(LPage, LCurRow);
    LHitOk := (LCurVis >= 0) and
      ColorEquals(LScreen.CellAt(4, 1 + LCurVis)^.Bg, LCurStyle.Bg);
    { F3 → 第 2 命中：当前反色随之前移，第 1 命中降为轻 tint（Surface 底） }
    LLastRow := LCurRow;
    LLastVis := LCurVis;
    LPage.KeyOp(KeyFunctionEvent(3, []).Key, LEffects, LHandled);
    LPage.Render(LScreen, LLay);
    LCurRow := LPage.Ed.Editor.CursorRow;
    LCurVis := ProbeVisualRow(LPage, LCurRow);
    LHitOk := LHitOk and (LCurRow <> LLastRow) and (LCurVis >= 0) and
      (LLastVis >= 0) and
      ColorEquals(LScreen.CellAt(4, 1 + LCurVis)^.Bg, LCurStyle.Bg) and
      ColorEquals(LScreen.CellAt(4, 1 + LLastVis)^.Bg, LMatBg);
    { F3 环绕回第 1 命中 }
    LPage.KeyOp(KeyFunctionEvent(3, []).Key, LEffects, LHandled);
    LHitOk := LHitOk and (LPage.Ed.FindCursor = 0);

    { Ctrl+G 99：clamp 到末行 }
    LPage.KeyOp(KeyCharEvent(Ord('g'), [kmCtrl]).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCharEvent(Ord('9'), []).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCharEvent(Ord('9'), []).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    LLastRow := LPage.Ed.LineCount - 1;
    LGotoOk := LPage.Ed.Editor.CursorRow = LLastRow;

    { Ctrl+H：上次查询预填（BarOpen 单源）→ Tab → 替换文 → Ctrl+Enter
      全部替换（单撤销步） }
    LPage.KeyOp(KeyCharEvent(Ord('h'), [kmCtrl]).Key, LEffects, LHandled);
    LBarOk := LBarOk and (LPage.Ed.FindQuery = LQuery) and
      (LPage.Ed.FindHitCount = LFindHits);
    LPage.KeyOp(KeyCodeEvent(kcTab, []).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCharEvent(Ord('P'), []).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCharEvent(Ord('R'), []).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCharEvent(Ord('O'), []).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCharEvent(Ord('C'), []).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCodeEvent(kcEnter, [kmCtrl]).Key, LEffects, LHandled);
    LReplaceN := LFindHits;
    LBarText := LPage.BarText;
    LBarOk := LBarOk and (System.Pos('处已替换', LBarText) > 0);
    if (LPage.Ed.FindHitCount <> 0) or
      (System.Pos(LQuery, LPage.Ed.Editor.Content) <> 0) then
      LOk := False;
    LPage.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key, LEffects, LHandled);
    LUndoOk := LPage.Ed.Editor.Content = LContent0;
    LPage.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    LBarOk := LBarOk and (not LPage.Ed.FindActive);
    if not (LGutterOk and LHitOk and LGotoOk and LUndoOk and LBarOk and
      (LFindHits = LReplaceN) and (LFindHits > 0)) then
      LOk := False;
  finally
    LScreen.Free;
    LPage.Free;
  end;

  { E3-T6 wrap stage（--wrap）：shipped 编辑页在 100×30 屏上按正文宽断行
    （末列留给续行标记）。断点/段界/字节→段映射取纯算法真值，分段渲染取
    真缓冲：续行 gutter 留白、标记只在非末段、内容按 96/96/8 三段铺开。 }
  LWrapMode := LOpts.LegacyFlag = '--wrap';
  LWrapSegs := 0;
  LBoundsOk := False;
  LMapOk := False;
  LRenderOk := False;
  if LWrapMode then
  begin
    LFirstLen := System.Pos(#10, LText) - 1;
    if LFirstLen <= 0 then
      LFirstLen := System.Length(LText);
    LWrapPage := TEditorPageCtl.Create(TuiThemeBuild(ttGrokNight));
    LWrapBuf := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30),
      TCell(CELL_EMPTY));
    try
      LWrapLay := Default(TTuiLayout);
      LWrapLay.Side := TRect.Make(0, 0, 100, 30);
      if not LWrapPage.Open(LPath, LText, tfrOk, System.Length(LText), False,
        True, '', LFailNote) then
        LOk := False;
      LWrapPage.Render(LWrapBuf, LWrapLay);
      LWrapSegs := TuiWrapBreaksCols(PAnsiChar(LText), LFirstLen,
        LWrapPage.Ed.WrapCols, LBreaks, LColStarts);
      { 100 列屏 − gutter 3 = 正文 97；末列标记 → 内容宽 96。
        200 列 = 96 + 96 + 8。 }
      LBoundsOk := (LWrapPage.Ed.WrapCols = 96) and (LWrapSegs = 3);
      if LBoundsOk then
      begin
        TuiWrapSegment(LBreaks, LWrapSegs, LFirstLen, 0, LSegStart, LSegEnd);
        LBoundsOk := (LSegStart = 0) and (LSegEnd = 96);
        TuiWrapSegment(LBreaks, LWrapSegs, LFirstLen, 1, LSegStart, LSegEnd);
        LBoundsOk := LBoundsOk and (LSegStart = 96) and (LSegEnd = 192);
        TuiWrapSegment(LBreaks, LWrapSegs, LFirstLen, 2, LSegStart, LSegEnd);
        LBoundsOk := LBoundsOk and (LSegStart = 192) and (LSegEnd = 200);
        LMapOk := (TuiWrapSegOf(LBreaks, LWrapSegs, 0) = 0) and
          (TuiWrapSegOf(LBreaks, LWrapSegs, 95) = 0) and
          (TuiWrapSegOf(LBreaks, LWrapSegs, 96) = 1) and
          (TuiWrapSegOf(LBreaks, LWrapSegs, 191) = 1) and
          (TuiWrapSegOf(LBreaks, LWrapSegs, 192) = 2) and
          (TuiWrapSegOf(LBreaks, LWrapSegs, 199) = 2);
      end;
      LRenderOk :=
        (ProbeSlice(LWrapBuf, 1, 3, 96) = System.Copy(LText, 1, 96)) and
        (ProbeSlice(LWrapBuf, 2, 3, 96) = System.Copy(LText, 97, 96)) and
        (ProbeSlice(LWrapBuf, 3, 3, 8) = System.Copy(LText, 193, 8)) and
        (ProbeGlyph(LWrapBuf, 99, 1) = '↪') and
        (ProbeGlyph(LWrapBuf, 99, 2) = '↪') and
        (ProbeGlyph(LWrapBuf, 99, 3) = ' ') and
        (ProbeGlyph(LWrapBuf, 1, 2) = ' ') and
        (ProbeGlyph(LWrapBuf, 1, 3) = ' ');
      if not (LBoundsOk and LMapOk and LRenderOk) then
        LOk := False;
    finally
      LWrapBuf.Free;
      LWrapPage.Free;
    end;
  end;

  { E3-T4 typing stage（--type）：shipped 编辑页真键路 20 键 ×5 轮，逐键
    「KeyOp + 整帧 Render」计时；内容自证 = 100 键落正文首部（非空转计时）。 }
  LTypeMode := LOpts.LegacyFlag = '--type';
  LTypeN := 0;
  LTypeP50 := 0;
  LTypeP99 := 0;
  LTypeJankOk := False;
  LTypeP50Ok := False;
  if LTypeMode then
  begin
    LTypePage := TEditorPageCtl.Create(TuiThemeBuild(ttGrokNight));
    LTypeBuf := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30),
      TCell(CELL_EMPTY));
    try
      LTypeLay := Default(TTuiLayout);
      LTypeLay.Side := TRect.Make(0, 0, 100, 30);
      if not LTypePage.Open(LPath, LText, tfrOk, System.Length(LText), False,
        True, '', LFailNote) then
        LOk := False;
      LTypePage.Render(LTypeBuf, LTypeLay);
      { 预热 2 键：token/行缓存进稳态，不计样本 }
      LTypePage.KeyOp(KeyCharEvent(Ord('x'), []).Key, LEffects, LHandled);
      LTypePage.Render(LTypeBuf, LTypeLay);
      LTypePage.KeyOp(KeyCharEvent(Ord('y'), []).Key, LEffects, LHandled);
      LTypePage.Render(LTypeBuf, LTypeLay);
      SetLength(LTypeSamples, kTypeBurstKeys * kTypeBursts);
      for LI := 0 to kTypeBursts - 1 do
        for LJ := 0 to kTypeBurstKeys - 1 do
        begin
          LTypeStart := TInstant.Now;
          LTypePage.KeyOp(KeyCharEvent(Ord(kTypeKeys[LJ + 1]), []).Key,
            LEffects, LHandled);
          LTypePage.Render(LTypeBuf, LTypeLay);
          LTypeSamples[LI * kTypeBurstKeys + LJ] :=
            TInstant.Now.DurationSince(LTypeStart).AsMicroseconds;
        end;
      LTypeN := System.Length(LTypeSamples);
      LTypeP50 := PercentileUs(LTypeSamples, 50);
      LTypeP99 := PercentileUs(LTypeSamples, 99);
      LTypeJankOk := (LTypeP50 > 0) and
        (LTypeP99 <= LTypeP50 * kTypeJankFactor);
      LTypeP50Ok := (LTypeP50 > 0) and (LTypeP50 <= kTypeP50MaxUs);
      LTypeText := 'xy';
      for LI := 1 to kTypeBursts do
        LTypeText := LTypeText + kTypeKeys;
      LTypeContent := LTypePage.Ed.Editor.Content;
      if System.Copy(LTypeContent, 1, System.Length(LTypeText)) <>
        LTypeText then
        LOk := False;
      if not (LTypeJankOk and LTypeP50Ok) then
        LOk := False;
    finally
      LTypeBuf.Free;
      LTypePage.Free;
    end;
  end;

  { dirty machine }
  LDoc := FileDocClean;
  LDoc := FileDirtyMark(LDoc);
  LDoc := FileSaveBegin(LDoc, LStarted);
  if not LStarted then
    LOk := False;

  { save temp copy + re-read verify (fixture itself untouched) }
  LOutPath := PathJoin2(GetTempDir, 'editor-probe-out.pas');
  WriteFileText(LOutPath, LNew);
  LBack := ReadFileText(LOutPath);
  if LBack <> LNew then
    LOk := False;
  LDoc := FileSaveFinished(LDoc, LBack = LNew);
  try
    DeleteFile(LOutPath);
  except
  end;

  LVerdictLine := ' open=' + VerdictText(LVerdict) +
    ' lines=' + IntToStr(LLines) +
    ' first_tokens=' + IntToStr(System.Length(LL0)) +
    ' upgrade_tokens=' + IntToStr(LUpN) +
    ' undo_depth=' + IntToStr(LDepth) +
    ' find_hits=' + IntToStr(LFindHits) +
    ' bar_ok=' + IntToStr(Ord(LBarOk)) +
    ' gutter_ok=' + IntToStr(Ord(LGutterOk)) +
    ' hit_ok=' + IntToStr(Ord(LHitOk)) +
    ' goto_ok=' + IntToStr(Ord(LGotoOk)) +
    ' replace_all=' + IntToStr(LReplaceN) +
    ' undo_ok=' + IntToStr(Ord(LUndoOk));
  if LWrapMode then
    LVerdictLine := LVerdictLine +
      ' wrap_segs=' + IntToStr(LWrapSegs) +
      ' wrap_bounds_ok=' + IntToStr(Ord(LBoundsOk)) +
      ' wrap_map_ok=' + IntToStr(Ord(LMapOk)) +
      ' wrap_render_ok=' + IntToStr(Ord(LRenderOk));
  if LTypeMode then
    LVerdictLine := LVerdictLine +
      ' type_n=' + IntToStr(LTypeN) +
      ' type_p50_us=' + IntToStr(LTypeP50) +
      ' type_p99_us=' + IntToStr(LTypeP99) +
      ' type_jank_ok=' + IntToStr(Ord(LTypeJankOk)) +
      ' type_p50_ok=' + IntToStr(Ord(LTypeP50Ok));
  if LOpts.Json then
  begin
    LProbeRes := Default(TProbeResult);
    LProbeRes.Mode := 'open';
    if LTypeMode then
      LProbeRes.Mode := 'type'
    else if LWrapMode then
      LProbeRes.Mode := 'wrap';
    LProbeRes.FilePath := LPath;
    LProbeRes.Bytes := System.Length(LText);
    LProbeRes.Rounds := 1;
    LProbeRes.RssKb := ProbeRssKb;
    if LTypeMode then
    begin
      LProbeRes.N := LTypeN;
      LProbeRes.P50Us := LTypeP50;
      LProbeRes.P99Us := LTypeP99;
      LProbeRes.MaxUs := LTypeP99;
    end;
    LProbeRes.Ok := LOk and (LDoc.Dirty = fdsClean);
    LProbeRes.Detail := System.Copy(LVerdictLine, 2,
      System.Length(LVerdictLine));
    EmitProbeResult(LProbeRes, True);
    if not LProbeRes.Ok then
      Halt(4);
    Halt(0);
  end;
  if LOk and (LDoc.Dirty = fdsClean) then
    WriteLn('probe=ok' + LVerdictLine)
  else
  begin
    WriteLn('probe=FAIL' + LVerdictLine);
    Halt(4);
  end;
end.
