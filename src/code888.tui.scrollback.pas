unit code888.tui.scrollback;

{**
 * 虚拟 scrollback 视图模型（M13 S4）。
 *
 * 会话历史 → 块序列（block 投影，对齐 grok scrollback 模型）；
 * 渲染只实例化**视口内行**：定位 O(块数)，渲染 O(视口行)，
 * 与历史总量无关——10 万行滚动不扫全文。
 *
 * 数据源：TSessionSnapshot（不可变深快照）。投影只读，不腐蚀 Session。
 * 通用文本宽度/ANSI 语义解析走 nextpas.core.*（S3 反哺品）。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.tui.base,
  nextpas.core.tui.style,
  nextpas.core.tui.ansi.parse,
  code888.protocol,
  code888.session;

type
  TScrollbackKind = (sbUser, sbAgent, sbToolCall, sbToolResult, sbSystem, sbError);

  { 一个内容块：来源消息 + 逻辑行（ANSI 语义已解析）+ wrap 行数缓存 }
  TScrollbackBlock = record
    Kind: TScrollbackKind;
    MessageId: string;
    Title: string;
    Lines: TAnsiLineArray;
    RowCount: Integer;      { 按当前 WrapWidth 的渲染行数 }
    RowOffsets: array of Integer;  { 前缀和：RowOffsets[i] = 前 i 行的渲染行数 }
  end;

  { 视口内渲染行（渲染器逐行写 buffer 的最小单位） }
  TScrollbackViewLine = record
    BlockIndex: Integer;
    Text: AnsiString;
  end;

  TScrollbackModel = class
  private
    FBlocks: array of TScrollbackBlock;
    FTotalRows: Int64;
    FWrapWidth: Integer;
    procedure RecomputeBlockRow(ABlock: Integer);
    procedure RecomputeTotal;
    function FindBlockForRow(AViewRow0: Int64; out ABlock, AWithinRow: Integer): Boolean;
  public
    constructor Create; overload;
    constructor Create(const ASnap: TSessionSnapshot); overload;
    destructor Destroy; override;

    { 重置并投影整个快照 }
    procedure ProjectSnapshot(const ASnap: TSessionSnapshot);

    { 流式：向末尾消息追加逻辑行（增量维护 TotalRows） }
    procedure AppendLines(AMessageId: string; const ALines: TAnsiLineArray);

    { 窗口宽度变化 → wrap 缓存失效重算 }
    procedure SetWrapWidth(AWidth: Integer);

    { 取视口行（虚拟化核心：只产出视口内行）。返回行数（≤ AHeight）。 }
    function ViewportLines(AViewRow0: Int64; AHeight: Integer;
      out ALines: array of TScrollbackViewLine): Integer;

    function BlockCount: Integer;
    function BlockAt(AIndex: Integer): TScrollbackBlock;
    function TotalRows: Int64;
    function WrapWidth: Integer;
  end;

  { 按消息投影块（供 ProjectSnapshot 内部 + 单条追加） }
  procedure ProjectMessage(const AMsg: TMessage; AWrapWidth: Integer;
    var ABlocks: array of TScrollbackBlock; var ACount: Integer);

implementation

uses
  nextpas.core.text.grapheme,
  nextpas.core.text.width;

const
  kDefaultWrapWidth = 100;

function Min2(const A, B: Integer): Integer;
begin
  if A < B then Result := A else Result := B;
end;

{ 从 AStart 起、宽度 ≤ AWidth 的片段字节长（不拆 grapheme） }
function SliceByWidth(const AStr: PAnsiChar; ALen: Integer;
  AStart: Integer; AWidth: Integer): Integer;
var
  LCol, LI: Integer;
  LGR: TGraphemeResult;
begin
  Result := 0;
  if AStart >= ALen then
    Exit;
  LCol := 0;
  LI := AStart;
  while LI < ALen do
  begin
    LGR := GraphemeNext(PByte(AStr) + LI, ALen - LI);
    if (LGR.ByteLen <= 0) or (LGR.ByteLen > ALen - LI) then
      Inc(LI);
    if (LCol > 0) and (LCol + LGR.Width > AWidth) then
      Break;
    Inc(LCol, LGR.Width);
    Inc(LI, LGR.ByteLen);
    Result := LI - AStart;
  end;
end;

{ 逻辑行按显示宽度 wrap 的渲染行数（空行 = 1 行） }
function WrappedRowCount(const ALine: TAnsiLine; AWidth: Integer): Integer;
var
  LPos, LLen, LSeg: Integer;
begin
  Result := 0;
  if AWidth <= 0 then
    AWidth := kDefaultWrapWidth;
  LLen := System.Length(ALine.Chars);
  if LLen = 0 then
    Exit(1);
  LPos := 0;
  while LPos < LLen do
  begin
    LSeg := SliceByWidth(PAnsiChar(ALine.Chars), LLen, LPos, AWidth);
    if LSeg <= 0 then
      LSeg := 1;
    Inc(Result);
    Inc(LPos, LSeg);
  end;
end;

{ 文本按 \n 拆逻辑行（去行尾 \r）；append 到 ALines 末尾。
  容量按 2× 增长，避免每行 SetLength 的 O(n²)。 }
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

{ TScrollbackModel }

constructor TScrollbackModel.Create;
begin
  inherited Create;
  FWrapWidth := kDefaultWrapWidth;
  FTotalRows := 0;
end;

constructor TScrollbackModel.Create(const ASnap: TSessionSnapshot);
begin
  Create;
  ProjectSnapshot(ASnap);
end;

destructor TScrollbackModel.Destroy;
begin
  inherited Destroy;
end;

procedure TScrollbackModel.SetWrapWidth(AWidth: Integer);
begin
  if AWidth = FWrapWidth then
    Exit;
  FWrapWidth := AWidth;
  RecomputeTotal;
end;

procedure TScrollbackModel.RecomputeBlockRow(ABlock: Integer);
var
  I, LAcc: Integer;
begin
  System.SetLength(FBlocks[ABlock].RowOffsets,
    System.Length(FBlocks[ABlock].Lines) + 1);
  LAcc := 0;
  FBlocks[ABlock].RowOffsets[0] := 0;
  for I := 0 to System.Length(FBlocks[ABlock].Lines) - 1 do
  begin
    Inc(LAcc, WrappedRowCount(FBlocks[ABlock].Lines[I], FWrapWidth));
    FBlocks[ABlock].RowOffsets[I + 1] := LAcc;
  end;
  FBlocks[ABlock].RowCount := LAcc;
end;

procedure TScrollbackModel.RecomputeTotal;
var
  I: Integer;
begin
  FTotalRows := 0;
  for I := 0 to System.Length(FBlocks) - 1 do
  begin
    RecomputeBlockRow(I);
    Inc(FTotalRows, FBlocks[I].RowCount);
  end;
end;

procedure ProjectMessage(const AMsg: TMessage; AWrapWidth: Integer;
  var ABlocks: array of TScrollbackBlock; var ACount: Integer);
var
  I: Integer;
  LBlk: TScrollbackBlock;

  procedure PushBlock;
  begin
    if System.Length(LBlk.Lines) = 0 then
      Exit;
    if ACount < System.Length(ABlocks) then
      ABlocks[ACount] := LBlk;
    Inc(ACount);
  end;

begin
  LBlk := Default(TScrollbackBlock);
  LBlk.MessageId := AMsg.Id;
  case AMsg.Role of
    mrUser:
      begin
        LBlk.Kind := sbUser;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
          if AMsg.Parts[I].Kind = pkText then
            SplitIntoLines(AMsg.Parts[I].Text, LBlk.Lines);
      end;
    mrAssistant:
      begin
        LBlk.Kind := sbAgent;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
        begin
          if AMsg.Parts[I].Kind = pkToolUse then
          begin
            { 工具调用独立块 }
            PushBlock;
            LBlk := Default(TScrollbackBlock);
            LBlk.MessageId := AMsg.Id;
            LBlk.Kind := sbToolCall;
            LBlk.Title := AMsg.Parts[I].ToolUse.Name;
            System.SetLength(LBlk.Lines, 1);
            LBlk.Lines[0].Chars := '▶ ' + AMsg.Parts[I].ToolUse.Name;
            PushBlock;
            LBlk := Default(TScrollbackBlock);
            LBlk.MessageId := AMsg.Id;
            LBlk.Kind := sbAgent;
          end
          else if AMsg.Parts[I].Kind in [pkText, pkThinking] then
            SplitIntoLines(AMsg.Parts[I].Text, LBlk.Lines);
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
        { 工具输出：ANSI 语义解析（S3）→ 逻辑行 }
        LBlk.Kind := sbToolResult;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
        begin
          if AMsg.Parts[I].Kind = pkToolResult then
          begin
            LBlk.Title := AMsg.Parts[I].ToolResult.Id;
            if AMsg.Parts[I].ToolResult.Ok then
              LBlk.Lines := ParseAnsiLines(AMsg.Parts[I].ToolResult.Text,
                TStyle.Default, TAnsiParseOptions.Create)
            else
            begin
              LBlk.Kind := sbError;
              LBlk.Lines := ParseAnsiLines(AMsg.Parts[I].ToolResult.Error,
                TStyle.Default, TAnsiParseOptions.Create);
            end;
          end
          else if AMsg.Parts[I].Kind = pkText then
            LBlk.Lines := ParseAnsiLines(AMsg.Parts[I].Text, TStyle.Default,
              TAnsiParseOptions.Create);
        end;
      end;
  end;
  PushBlock;
end;

procedure TScrollbackModel.ProjectSnapshot(const ASnap: TSessionSnapshot);
var
  I, LCount: Integer;
begin
  FBlocks := nil;
  LCount := 0;
  for I := 0 to System.Length(ASnap.Messages) - 1 do
  begin
    if LCount + 8 >= System.Length(FBlocks) then
      System.SetLength(FBlocks, LCount + 32);
    ProjectMessage(ASnap.Messages[I], FWrapWidth, FBlocks, LCount);
  end;
  System.SetLength(FBlocks, LCount);
  RecomputeTotal;
end;

procedure TScrollbackModel.AppendLines(AMessageId: string; const ALines: TAnsiLineArray);
var
  LBlock: Integer;
  I: Integer;
  LAdded: Integer;
begin
  if System.Length(ALines) = 0 then
    Exit;
  LBlock := System.Length(FBlocks) - 1;
  if (LBlock < 0) or (FBlocks[LBlock].MessageId <> AMessageId) then
  begin
    System.SetLength(FBlocks, System.Length(FBlocks) + 1);
    LBlock := System.Length(FBlocks) - 1;
    FBlocks[LBlock] := Default(TScrollbackBlock);
    FBlocks[LBlock].Kind := sbAgent;
    FBlocks[LBlock].MessageId := AMessageId;
    System.SetLength(FBlocks[LBlock].RowOffsets, 1);
    FBlocks[LBlock].RowOffsets[0] := 0;
  end;
  LAdded := 0;
  for I := 0 to System.Length(ALines) - 1 do
  begin
    System.SetLength(FBlocks[LBlock].Lines, System.Length(FBlocks[LBlock].Lines) + 1);
    FBlocks[LBlock].Lines[System.Length(FBlocks[LBlock].Lines) - 1] := ALines[I];
    Inc(LAdded, WrappedRowCount(ALines[I], FWrapWidth));
  end;
  { 前缀和增量：SetLength 扩容后旧前缀和不变，只续填新段 }
  System.SetLength(FBlocks[LBlock].RowOffsets,
    System.Length(FBlocks[LBlock].Lines) + 1);
  for I := System.Length(FBlocks[LBlock].Lines) - System.Length(ALines) + 1 to
    System.Length(FBlocks[LBlock].Lines) do
    FBlocks[LBlock].RowOffsets[I] := FBlocks[LBlock].RowOffsets[I - 1] +
      WrappedRowCount(FBlocks[LBlock].Lines[I - 1], FWrapWidth);
  Inc(FBlocks[LBlock].RowCount, LAdded);
  Inc(FTotalRows, LAdded);
end;

function TScrollbackModel.FindBlockForRow(AViewRow0: Int64;
  out ABlock, AWithinRow: Integer): Boolean;
var
  LRemain: Int64;
  I: Integer;
begin
  Result := False;
  if System.Length(FBlocks) = 0 then
    Exit;
  if AViewRow0 >= FTotalRows then
  begin
    ABlock := System.Length(FBlocks) - 1;
    AWithinRow := FBlocks[ABlock].RowCount;
    Result := True;
    Exit;
  end;
  LRemain := AViewRow0;
  for I := 0 to System.Length(FBlocks) - 1 do
  begin
    if LRemain < FBlocks[I].RowCount then
    begin
      ABlock := I;
      AWithinRow := LRemain;
      Result := True;
      Exit;
    end;
    Dec(LRemain, FBlocks[I].RowCount);
  end;
  Result := False;
end;

function TScrollbackModel.ViewportLines(AViewRow0: Int64; AHeight: Integer;
  out ALines: array of TScrollbackViewLine): Integer;
var
  LBlock, LWithin: Integer;
  LRowsLeft: Integer;
  LRow: Integer;
  LPos, LLen, LSeg: Integer;
  LRowOff: Integer;
begin
  Result := 0;
  if AHeight <= 0 then
    Exit;
  if not FindBlockForRow(AViewRow0, LBlock, LWithin) then
    Exit;
  LRowsLeft := AHeight;
  while (LBlock < System.Length(FBlocks)) and (LRowsLeft > 0) do
  begin
    { 前缀和二分：RowOffsets[LRow] <= LWithin < RowOffsets[LRow+1] → 逻辑行 LRow。
      视口按逻辑行粒度取景（wrap 不跨逻辑行，向上对齐）。 }
    LRowOff := 0;
    LRow := System.Length(FBlocks[LBlock].Lines) - 1;
    while LRowOff < LRow do
    begin
      LSeg := (LRowOff + LRow) div 2;
      if FBlocks[LBlock].RowOffsets[LSeg + 1] <= LWithin then
        LRowOff := LSeg + 1
      else
        LRow := LSeg;
    end;
    LRow := LRowOff;
    LWithin := 0;
    while (LRow < System.Length(FBlocks[LBlock].Lines)) and (LRowsLeft > 0) do
    begin
      LPos := 0;
      LLen := System.Length(FBlocks[LBlock].Lines[LRow].Chars);
      if LLen = 0 then
      begin
        if Result < System.Length(ALines) then
        begin
          ALines[Result].BlockIndex := LBlock;
          ALines[Result].Text := '';
        end;
        Inc(Result);
        Dec(LRowsLeft);
      end
      else
        while (LRowsLeft > 0) and (LPos < LLen) do
        begin
          LSeg := SliceByWidth(PAnsiChar(FBlocks[LBlock].Lines[LRow].Chars),
            LLen, LPos, FWrapWidth);
          if LSeg <= 0 then
            LSeg := 1;
          if Result < System.Length(ALines) then
          begin
            ALines[Result].BlockIndex := LBlock;
            ALines[Result].Text := System.Copy(
              FBlocks[LBlock].Lines[LRow].Chars, LPos + 1, LSeg);
          end;
          Inc(Result);
          Inc(LPos, LSeg);
          Dec(LRowsLeft);
        end;
      Inc(LRow);
    end;
    Inc(LBlock);
  end;
end;

function TScrollbackModel.BlockCount: Integer;
begin
  Result := System.Length(FBlocks);
end;

function TScrollbackModel.BlockAt(AIndex: Integer): TScrollbackBlock;
begin
  Result := FBlocks[AIndex];
end;

function TScrollbackModel.TotalRows: Int64;
begin
  Result := FTotalRows;
end;

function TScrollbackModel.WrapWidth: Integer;
begin
  Result := FWrapWidth;
end;

end.
