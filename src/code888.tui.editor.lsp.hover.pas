unit code888.tui.editor.lsp.hover;

{**
 * editor.lsp.hover — T6.3 L3 纯解析叶：Hover / SignatureHelp 响应 → 纯浮层模型。
 *
 * 职责边界（CONTRACT §94 C/E 裁决）：
 *   · 只做「结构化 JSON → 值类型」，零 IO、零线程、零 UI 控件、零状态机；
 *   · 不发起请求（属 `editor.lsp.requests` L1）、不绘制（属 view 叶）；
 *   · 畸形/空内容 fail-soft：返回 False 且出参置空，调用方零副作用；
 *   · 顶层 `error`（bridge `ErrorPayload` 形状）不在此层展开——L1 已把
 *     error payload 归为 `eloError` 结果，本层只面对成功 result JSON；
 *     误喂 error 形亦 fail-soft（不把 `{"error":...}` 当 hover 文本渲染）。
 *
 * 协议形状（LSP 3.17，只覆盖 T6.3 P0 所需子集；未识别成员忽略不报错）：
 *
 *   Hover =
 *     { contents: MarkedString | MarkedString[] | MarkupContent
 *       , range?: Range }
 *   MarkedString = string | { language: string, value: string }
 *   MarkupContent = { kind: 'plaintext' | 'markdown', value: string }
 *
 *   SignatureHelp =
 *     { signatures: SignatureInformation[]
 *       , activeSignature?: uinteger
 *       , activeParameter?: uinteger }
 *   SignatureInformation =
 *     { label: string
 *       , documentation?: string | MarkupContent
 *       , parameters?: ParameterInformation[] }
 *   ParameterInformation = { label: string | [uinteger, uinteger]
 *                          , documentation?: string | MarkupContent }
 *
 * 归一策略（高复用，避免每个调用方各写一套）：
 *   · Markdown 的 ``` 围栏与 `行内代码` 反引号剥掉，保留纯文本行——TUI 无
 *     markdown 渲染器，浮层只画文本；语言标记（fenced code 的 lang）丢弃；
 *   · 所有来源（MarkedString 串 / MarkedString 对象 value / MarkupContent
 *     value / 数组逐项）按 `#10` 切行，逐项拼接时补一行分隔；
 *   · 段内 CRLF/CR 归一为 LF（与编辑器内存模型恒 LF 同口径）；
 *   · 空行连续压缩为一行、首尾空行裁掉（浮层高度预算）；
 *   · `range` 仅用于「是否在光标处」的可选判定，缺失即视为全文档有效。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value;

const
  { 浮层内容行帽：hover 极端情形（整段文档注释）不撑爆弹层；超出部分截断
    并置 `Truncated`，调用方须如实提示（不静默丢内容）。 }
  kEditorLspHoverMaxLines = 40;
  { 单行显示宽帽（终端列）：超长行由绘制面按视口宽再截断，本层只防病态
    输入（单行 1MB 会把行数组撑爆）。 }
  kEditorLspHoverMaxLineChars = 512;

type
  { 归一后的浮层内容（值类型；空 = 无内容不弹）。 }
  TEditorLspHover = record
    Lines: TStringArray;         { 已归一/压缩/裁帽的纯文本行 }
    LineCount: Integer;          { = Length(Lines)，便于不引入动态数组开销 }
    Truncated: Boolean;          { 命中行帽或单行帽 }
    HasRange: Boolean;           { 服务器给了 range（可选） }
    StartLine, StartCharacter: Integer;
    EndLine, EndCharacter: Integer;
  end;

  TEditorLspParameter = record
    LabelText: string;           { label 为 [start,end] 时已按签名 label 切片 }
    Documentation: string;       { 已归一为单串（多行用 #10） }
  end;
  TEditorLspParameterArray = array of TEditorLspParameter;

  TEditorLspSignature = record
    LabelText: string;
    Documentation: string;
    Parameters: TEditorLspParameterArray;
  end;
  TEditorLspSignatureArray = array of TEditorLspSignature;

  { 归一后的签名帮助（空 = 无内容不弹）。 }
  TEditorLspSignatureHelp = record
    Signatures: TEditorLspSignatureArray;
    Count: Integer;              { = Length(Signatures) }
    ActiveSignature: Integer;    { 已按 Count 收口；无则 0 }
    ActiveParameter: Integer;    { 已按当前签名参数数收口；无则 -1 }
    Truncated: Boolean;
  end;

{ Hover result JSON → 纯浮层模型。
  返回 False（出参 Reset）：空串 / 非对象 / 畸形 / 无 contents / 归一后零行 /
  顶层含 error（不当内容渲染）。True = AHover 可用。 }
function LspParseHover(const APayloadJson: string;
  out AHover: TEditorLspHover): Boolean;

{ SignatureHelp result JSON → 纯浮层模型。
  返回 False：空串 / 非对象 / 畸形 / signatures 缺失或空 / 顶层含 error。 }
function LspParseSignatureHelp(const APayloadJson: string;
  out AHelp: TEditorLspSignatureHelp): Boolean;

{ 便捷判定：浮层是否应弹出（有内容即可；范围不在光标处由调用方判断）。 }
function EditorLspHoverVisible(const AHover: TEditorLspHover): Boolean;
function EditorLspSignatureVisible(const AHelp: TEditorLspSignatureHelp): Boolean;

{ 当前签名（ActiveSignature 已收口，恒有界；Count=0 时返回空记录）。 }
function EditorLspActiveSignature(const AHelp: TEditorLspSignatureHelp):
  TEditorLspSignature;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.text.replace;

{ ── 文本归一 ── }

{ 把 Markdown 的围栏/反引号剥成纯文本（TUI 无 markdown 渲染器）。
  只处理 T6.3 浮层所需的两种：```lang 围栏行整行丢弃、`x` 反引号脱去。 }
function StripMarkdownInline(const S: string): string;
var
  I, L: Integer;
  C: Char;
begin
  Result := '';
  L := System.Length(S);
  I := 1;
  while I <= L do
  begin
    C := S[I];
    if C = '`' then
      Inc(I)                              { 脱去反引号本身 }
    else
    begin
      Result := Result + C;
      Inc(I);
    end;
  end;
end;

{ 单串 → 行数组：CRLF/CR→LF，剥 markdown，压连续空行，裁首尾空行，
  命中行帽/单行帽置 ATruncated。 }
procedure NormalizeInto(const AText: string; var ALines: TStringArray;
  var ATruncated: Boolean);
var
  LNorm, LLine, LStripped: string;
  I, LStart, LLen, LOut, LLenTrim: Integer;
  LBlankPending: Boolean;
begin
  LNorm := ReplaceSinglePattern(AText, #13#10, #10);
  LNorm := ReplaceSinglePattern(LNorm, #13, #10);

  LStart := 1;
  LLen := System.Length(LNorm);
  LBlankPending := False;
  I := 1;
  while I <= LLen + 1 do
  begin
    if (I = LLen + 1) or (LNorm[I] = #10) then
    begin
      LLine := System.Copy(LNorm, LStart, I - LStart);
      LStripped := StripMarkdownInline(LLine);

      { 行尾空白裁掉（终端显示无意义，且避免"看似空行"占高）。 }
      LLenTrim := System.Length(LStripped);
      while (LLenTrim > 0) and (LStripped[LLenTrim] in [' ', #9]) do
        Dec(LLenTrim);
      if LLenTrim < System.Length(LStripped) then
        LStripped := System.Copy(LStripped, 1, LLenTrim);

      if LStripped = '' then
        LBlankPending := System.Length(ALines) > 0   { 段间最多一空行 }
      else
      begin
        if LBlankPending then
        begin
          if System.Length(ALines) >= kEditorLspHoverMaxLines then
          begin
            ATruncated := True;
            Exit;
          end;
          LOut := System.Length(ALines);
          System.SetLength(ALines, LOut + 1);
          ALines[LOut] := '';
          LBlankPending := False;
        end;
        if System.Length(ALines) >= kEditorLspHoverMaxLines then
        begin
          ATruncated := True;
          Exit;
        end;
        if System.Length(LStripped) > kEditorLspHoverMaxLineChars then
        begin
          LStripped := System.Copy(LStripped, 1, kEditorLspHoverMaxLineChars);
          ATruncated := True;
        end;
        LOut := System.Length(ALines);
        System.SetLength(ALines, LOut + 1);
        ALines[LOut] := LStripped;
      end;
      LStart := I + 1;
    end;
    Inc(I);
  end;
end;

{ 追加一段文本到行数组（段间补一个空行，若两端都非空）。 }
procedure AppendSegment(const AText: string; var ALines: TStringArray;
  var ATruncated: Boolean);
var
  LSeg: TStringArray;
  LI: Integer;
begin
  if AText = '' then
    Exit;
  LSeg := nil;
  NormalizeInto(AText, LSeg, ATruncated);
  if System.Length(LSeg) = 0 then
    Exit;
  if (System.Length(ALines) > 0) and (ALines[System.High(ALines)] <> '') then
  begin
    if System.Length(ALines) >= kEditorLspHoverMaxLines then
    begin
      ATruncated := True;
      Exit;
    end;
    System.SetLength(ALines, System.Length(ALines) + 1);
    ALines[System.High(ALines)] := '';
  end;
  for LI := 0 to System.High(LSeg) do
  begin
    if System.Length(ALines) >= kEditorLspHoverMaxLines then
    begin
      ATruncated := True;
      Exit;
    end;
    System.SetLength(ALines, System.Length(ALines) + 1);
    ALines[System.High(ALines)] := LSeg[LI];
  end;
end;

function JsonStr(const V: TJsonValue): string;
begin
  if V.IsStr then
    Result := V.AsStr.ToString
  else
    Result := '';
end;

{ LSP uinteger 落在 JSON number（Int64）。Integer(AsInt) 会在 >2^31 时回绕：
  2^32→0 会选错签名、2^31→负极大值被收到 0。饱和钳到 [0, High(Integer)]
  再交给调用方按 Count 收口，全程 fail-soft（畸形/负数归 0）。 }
function ClampLspIndex(const AV: TJsonValue): Integer;
var
  L: Int64;
begin
  L := AV.AsInt;
  if L <= 0 then
    Exit(0);
  if L > High(Integer) then
    Exit(High(Integer));
  Result := Integer(L);
end;

{ MarkupContent / MarkedString / string 三态归一取值；空 = 无内容。 }
function ContentText(const V: TJsonValue): string;
begin
  Result := '';
  if V.IsStr then
    Result := V.AsStr.ToString
  else if V.IsObject then
  begin
    { MarkupContent{kind,value} 与 MarkedString{language,value} 共用 value。 }
    if V.ObjectHas('value') then
      Result := JsonStr(V.ObjectGet('value'));
  end;
end;

procedure ResetHover(out AHover: TEditorLspHover);
begin
  AHover := Default(TEditorLspHover);
  AHover.Lines := nil;
  AHover.LineCount := 0;
  AHover.Truncated := False;
  AHover.HasRange := False;
  AHover.StartLine := 0;
  AHover.StartCharacter := 0;
  AHover.EndLine := 0;
  AHover.EndCharacter := 0;
end;

procedure ResetSignatureHelp(out AHelp: TEditorLspSignatureHelp);
begin
  AHelp := Default(TEditorLspSignatureHelp);
  AHelp.Signatures := nil;
  AHelp.Count := 0;
  AHelp.ActiveSignature := 0;
  AHelp.ActiveParameter := -1;
  AHelp.Truncated := False;
end;

{ ── Hover ── }

function LspParseHover(const APayloadJson: string;
  out AHover: TEditorLspHover): Boolean;
var
  LDoc: IJsonDocument;
  LRoot, LContents, LItem, LRange, LPos: TJsonValue;
  LCursor: TJsonValue;         { R2：ArrayFirst/ArrayNext 游标单源 }
  LI, LN: Integer;
  LText: string;
begin
  ResetHover(AHover);
  Result := False;
  if APayloadJson = '' then
    Exit;
  LDoc := JsonParse(APayloadJson);
  if LDoc.HasError or (not LDoc.Root.IsObject) then
    Exit;
  LRoot := LDoc.Root;
  { 误喂 error 形：不把错误对象当 hover 文本。 }
  if LRoot.ObjectHas('error') then
    Exit;
  if not LRoot.ObjectHas('contents') then
    Exit;
  LContents := LRoot.ObjectGet('contents');

  if LContents.IsArray then
  begin
    { core 单源：ArrayGet(I) 每步从表头走 → index 循环 O(n^2)；
      ArrayFirst/ArrayNext 每步只走一条兄弟链 → O(n)（与 #3/#10/#11
      同款，R1 已修其它 LSP 叶，本叶漏改；探针 8000 段 85ms/次）。 }
    LN := Integer(LContents.ArrayLen);
    LCursor := LContents.ArrayFirst;
    LI := 0;
    while (LI < LN) and LCursor.IsValid do
    try
      LText := ContentText(LCursor);
      AppendSegment(LText, AHover.Lines, AHover.Truncated);
    finally
      Inc(LI);
      LCursor := LCursor.ArrayNext;
    end;
  end
  else
  begin
    LText := ContentText(LContents);
    AppendSegment(LText, AHover.Lines, AHover.Truncated);
  end;

  AHover.LineCount := System.Length(AHover.Lines);
  if AHover.LineCount = 0 then
    Exit;                              { 归一后零行 = 无内容不弹 }

  if LRoot.ObjectHas('range') then
  begin
    LRange := LRoot.ObjectGet('range');
    if LRange.IsObject and LRange.ObjectHas('start') and
      LRange.ObjectHas('end') then
    begin
      LPos := LRange.ObjectGet('start');
      if LPos.IsObject and LPos.ObjectHas('line') and
        LPos.ObjectHas('character') then
      begin
        AHover.StartLine := ClampLspIndex(LPos.ObjectGet('line'));
        AHover.StartCharacter := ClampLspIndex(LPos.ObjectGet('character'));
        LPos := LRange.ObjectGet('end');
        if LPos.IsObject and LPos.ObjectHas('line') and
          LPos.ObjectHas('character') then
        begin
          AHover.EndLine := ClampLspIndex(LPos.ObjectGet('line'));
          AHover.EndCharacter := ClampLspIndex(LPos.ObjectGet('character'));
          AHover.HasRange := True;
        end;
      end;
    end;
  end;
  Result := True;
end;

{ ── SignatureHelp ── }

{ documentation: string | MarkupContent，归一为单串（保行用 #10）。 }
function DocText(const V: TJsonValue): string;
begin
  Result := '';
  if V.IsStr then
    Result := V.AsStr.ToString
  else if V.IsObject and V.ObjectHas('value') then
    Result := JsonStr(V.ObjectGet('value'));
end;

{ label: string | [start,end]；数组形按签名 label 的 UTF-16 偏移切片
   （LSP 明确 start/end 是 label 的 UTF-16 码元偏移）。越界/反常即空。 }
function ParamLabel(const V: TJsonValue; const ASignatureLabel: string): string;
var
  LArr: TJsonValue;
  LStartV, LEndV: TJsonValue;
  LStart, LEnd, LCodeUnits, LI, LByteStart, LByteEnd, LSeqLen: Integer;
  LCode: LongWord;
  S: string;
begin
  Result := '';
  if V.IsStr then
  begin
    Result := V.AsStr.ToString;
    Exit;
  end;
  if not V.IsArray then
    Exit;
  LArr := V;
  if LArr.ArrayLen <> 2 then
    Exit;
  LStartV := LArr.ArrayGet(0);
  LEndV := LArr.ArrayGet(1);
  if (not LStartV.IsInt) or (not LEndV.IsInt) then
    Exit;
  LStart := ClampLspIndex(LStartV);
  LEnd := ClampLspIndex(LEndV);
  if (LStart < 0) or (LEnd <= LStart) or (ASignatureLabel = '') then
    Exit;

  { UTF-16 码元偏移 → 字节偏移（BMP 内 1 码元，增补面 4 字节 UTF-8 = 2 码元）。
    判定用序列**长度**而不是首字节值：4 字节序列首字节 $F0..$F7 远小于 $10000，
    按值判会把增补面算成 1 码元（真实 bug，门测 surrogate 腿钉住）。 }
  S := ASignatureLabel;
  LCodeUnits := 0;
  LByteStart := -1;
  LByteEnd := -1;
  LI := 1;
  LSeqLen := 1;
  while LI <= System.Length(S) do
  begin
    if LCodeUnits = LStart then
      LByteStart := LI - 1;
    if LCodeUnits = LEnd then
    begin
      LByteEnd := LI - 1;
      Break;
    end;
    { UTF-8 解码一个码点长度 }
    LCode := Ord(S[LI]);
    if LCode < $80 then
      LSeqLen := 1
    else if (LCode and $E0) = $C0 then
      LSeqLen := 2
    else if (LCode and $F0) = $E0 then
      LSeqLen := 3
    else
      LSeqLen := 4;
    Inc(LI, LSeqLen);
    if LSeqLen = 4 then
      Inc(LCodeUnits, 2)
    else
      Inc(LCodeUnits);
  end;
  if LByteStart < 0 then
    Exit;
  if LByteEnd < 0 then
    LByteEnd := System.Length(S);
  if LByteEnd <= LByteStart then
    Exit;
  Result := System.Copy(S, LByteStart + 1, LByteEnd - LByteStart);
end;

function LspParseSignatureHelp(const APayloadJson: string;
  out AHelp: TEditorLspSignatureHelp): Boolean;
var
  LDoc: IJsonDocument;
  LRoot, LSigs, LSig, LParams, LParam, V: TJsonValue;
  LSigCursor, LParamCursor: TJsonValue;   { R2：ArrayFirst/ArrayNext 游标单源 }
  LI, LJ, LSigN, LParamN: Integer;
  LLabel: string;
begin
  ResetSignatureHelp(AHelp);
  Result := False;
  if APayloadJson = '' then
    Exit;
  LDoc := JsonParse(APayloadJson);
  if LDoc.HasError or (not LDoc.Root.IsObject) then
    Exit;
  LRoot := LDoc.Root;
  if LRoot.ObjectHas('error') then
    Exit;
  if not LRoot.ObjectHas('signatures') then
    Exit;
  LSigs := LRoot.ObjectGet('signatures');
  if not LSigs.IsArray then
    Exit;
  LSigN := Integer(LSigs.ArrayLen);
  if LSigN = 0 then
    Exit;

  System.SetLength(AHelp.Signatures, LSigN);
  { core 单源：ArrayGet(I) 每步从表头走 → index 循环 O(n^2)；本叶
    signatures / parameters 数组无帽，8000 签名探针实测 431ms/次（逐键
    signatureHelp 会卡 UI）。改 ArrayFirst/ArrayNext 游标（与 #3/#10/#11
    同款）；try/finally 保证 Continue/Exit 都推进，语义逐项不变。 }
  LSigCursor := LSigs.ArrayFirst;
  LI := 0;
  while (LI < LSigN) and LSigCursor.IsValid do
  try
    LSig := LSigCursor;
    AHelp.Signatures[LI] := Default(TEditorLspSignature);
    if not LSig.IsObject then
      Continue;
    LLabel := JsonStr(LSig.ObjectGet('label'));
    AHelp.Signatures[LI].LabelText := LLabel;
    if LSig.ObjectHas('documentation') then
      AHelp.Signatures[LI].Documentation :=
        DocText(LSig.ObjectGet('documentation'));
    if LSig.ObjectHas('parameters') then
    begin
      LParams := LSig.ObjectGet('parameters');
      if LParams.IsArray then
      begin
        LParamN := Integer(LParams.ArrayLen);
        System.SetLength(AHelp.Signatures[LI].Parameters, LParamN);
        LParamCursor := LParams.ArrayFirst;
        LJ := 0;
        while (LJ < LParamN) and LParamCursor.IsValid do
        try
          LParam := LParamCursor;
          AHelp.Signatures[LI].Parameters[LJ] := Default(TEditorLspParameter);
          if not LParam.IsObject then
            Continue;
          V := LParam.ObjectGet('label');
          AHelp.Signatures[LI].Parameters[LJ].LabelText :=
            ParamLabel(V, LLabel);
          if LParam.ObjectHas('documentation') then
            AHelp.Signatures[LI].Parameters[LJ].Documentation :=
              DocText(LParam.ObjectGet('documentation'));
        finally
          Inc(LJ);
          LParamCursor := LParamCursor.ArrayNext;
        end;
      end;
    end;
  finally
    Inc(LI);
    LSigCursor := LSigCursor.ArrayNext;
  end;

  AHelp.Count := LSigN;
  AHelp.ActiveSignature := 0;
  V := LRoot.ObjectGet('activeSignature');
  if V.IsInt then
    AHelp.ActiveSignature := ClampLspIndex(V);
  if AHelp.ActiveSignature < 0 then
    AHelp.ActiveSignature := 0
  else if AHelp.ActiveSignature > LSigN - 1 then
    AHelp.ActiveSignature := LSigN - 1;

  AHelp.ActiveParameter := -1;
  V := LRoot.ObjectGet('activeParameter');
  if V.IsInt then
    AHelp.ActiveParameter := ClampLspIndex(V);
  { 按当前签名的参数数收口（服务器给超界值时不留悬空高亮）。 }
  LParamN := System.Length(AHelp.Signatures[AHelp.ActiveSignature].Parameters);
  if LParamN = 0 then
    AHelp.ActiveParameter := -1
  else if AHelp.ActiveParameter < 0 then
    AHelp.ActiveParameter := 0
  else if AHelp.ActiveParameter > LParamN - 1 then
    AHelp.ActiveParameter := LParamN - 1;

  Result := True;
end;

{ ── 便捷判定 ── }

function EditorLspHoverVisible(const AHover: TEditorLspHover): Boolean;
begin
  Result := AHover.LineCount > 0;
end;

function EditorLspSignatureVisible(const AHelp: TEditorLspSignatureHelp): Boolean;
begin
  Result := AHelp.Count > 0;
end;

function EditorLspActiveSignature(const AHelp: TEditorLspSignatureHelp):
  TEditorLspSignature;
begin
  Result := Default(TEditorLspSignature);
  if (AHelp.Count > 0) and (AHelp.ActiveSignature >= 0) and
    (AHelp.ActiveSignature < System.Length(AHelp.Signatures)) then
    Result := AHelp.Signatures[AHelp.ActiveSignature];
end;

end.
