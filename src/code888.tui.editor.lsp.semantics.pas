unit code888.tui.editor.lsp.semantics;

{**
 * editor.lsp.semantics — T6.4 L0：语义 token / inlay hints 纯解析叶
 * （layer 4 feature 叶，零 IO / 零线程 / 零 UI 控件）。
 *
 * 职责边界（与既有分层一致）：
 *   · L1 协调器只管请求编排；本叶只把 LSP 响应变成**纯值模型**；
 *   · 渲染/叠加由页控 `RowTokensInto` 与行服务负责，本叶不碰 TBuffer；
 *   · 复用 `code888.tui.syntax.TTuiTokenKind`（9 值词表单源），不新造枚举。
 *
 * semanticTokens/full 与 /delta：
 *   · LSP `data` 是**5 个一组**的扁平 uint 数组：
 *     `deltaLine, deltaStart, length, tokenType, tokenModifiers`。
 *     deltaLine=0 时 deltaStart 相对前一 token 的 start，否则相对行首。
 *   · tokenType 是 legend 下标（`semanticTokensProvider.legend.tokenTypes`）。
 *     本叶把 legend 名映射到既有 `TTuiTokenKind`；未知类型 → `tkText`
 *     （**回退**：不与语法 token 争色，也不会因未知值崩）。
 *   · `resultId` 透传供 /delta 请求；delta 的 `edits` 形是
 *     `{start, deleteCount, data?}` 对**上一版 data 数组**的补丁。
 *
 * inlayHint：
 *   · `position{line,character}` + `label`（string 或 labelPart 数组）+
 *     `paddingLeft/Right`；超出视线/畸形 fail-soft 丢弃。
 *   · 输出是**虚拟文本 mark**（不进 buffer、不参与编辑/撤销），页控在
 *     渲染时按行插入显示列。
 *
 * 默认关 / 关闭零开销：本叶是纯函数，不自行发起请求；开关与能力门在页控。
 * 性能：解析 O(token 数)，不全文复制；卡片预算「语义 token 更新 ≤ 4ms」由
 * 页控在响应到达时一次性解析（不进逐键热路径）保证。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  code888.tui.syntax;

const
  { 单文档语义 token 帽（防恶意/异常响应把 UI 帧打穿）。 }
  kEditorLspSemanticMaxTokens = 20000;
  { 单文档 inlay 帽。 }
  kEditorLspInlayMaxHints = 4096;

type
  { 一条语义 token（字节区间 + 映射后的 kind；Line 为 0-based 文档行）。 }
  TEditorLspSemanticToken = record
    Line: Integer;
    ByteStart: Integer;         { 行内 UTF-8 字节偏移（由 deltaStart 换算） }
    ByteLen: Integer;
    Kind: TTuiTokenKind;
    TokenTypeIndex: Integer;    { 原始 legend 下标（诊断/调试用） }
  end;
  TEditorLspSemanticTokenArray = array of TEditorLspSemanticToken;

  { 一条 inlay 虚拟文本（不进 buffer）。 }
  TEditorLspInlayHint = record
    Line: Integer;
    Character: Integer;         { LSP 0-based UTF-16 列；页控换算显示列 }
    Text: string;
    PaddingLeft, PaddingRight: Boolean;
  end;
  TEditorLspInlayHintArray = array of TEditorLspInlayHint;

  TEditorLspUIntArray = array of UInt32;

  { 行内 UTF-16 列 → UTF-8 字节的换算回调（页控注入，复用其行表单源）。 }
  TEditorLspColumnResolver = function(ALine, AUtf16Col: Integer): Integer
    of object;

  TEditorLspSemanticFrame = record
    Tokens: TEditorLspSemanticTokenArray;
    Count: Integer;
    ResultId: string;           { /delta 用；空 = server 未给 }
    Data: TEditorLspUIntArray;  { 原始扁平 data，供 /delta 补丁 }
    Truncated: Boolean;
    Malformed: Boolean;         { 非 5 倍数 / 坏 JSON / 非数组 }
    LegendNames: TStringArray;  { full 时存下供 delta 解码复用 }
  end;

{ legend 名 → 既有 TTuiTokenKind。未知 → tkText（回退，不造第二套色）。 }
function EditorLspSemanticKindOf(const ALegendName: string): TTuiTokenKind;

{ full 结果 JSON → 帧。ALegend 传 server 的 legend.tokenTypes 名数组
  （从 initialize result 取；空数组时所有 tokenType 回退 tkText）。
  本叶产出 **UTF-16 列**记录；字节换算由页控经 AColOfLine 回调完成。 }
function LspParseSemanticTokensFull(const AResultJson: string;
  const ALegend: TStringArray; out AFrame: TEditorLspSemanticFrame): Boolean;

{ delta 结果 JSON → 新帧。ABase 是上一帧；edits 按 start/deleteCount/data
  顺序应用（LSP 规范：多个 edit 按给出顺序依次作用于 evolving 数组）。
  返回 False 且 AFrame=ABase（零副作用）当畸形/非 edits 形。 }
function LspApplySemanticTokensDelta(const AResultJson: string;
  const ABase, ALegend: TEditorLspSemanticFrame;
  out AFrame: TEditorLspSemanticFrame): Boolean;
function LspParseInlayHints(const AResultJson: string;
  out AHints: TEditorLspInlayHintArray): Boolean;

{ 取某行的语义 token 视图（供页控 RowTokensInto 覆盖语法 token）。
  返回值语义：AOut 写满，ANeeded 报真实条数（可 > ACap → 调用方扩容）。
  这是卡片「语义/语法一致」的单源出口：语义 token 优先，未覆盖区间由
  页控保留语法 token（回退）。 }
procedure EditorLspSemanticTokensOfLine(const AFrame: TEditorLspSemanticFrame;
  ALine: Integer; ALineByteLen: Integer; AColOfLine: TEditorLspColumnResolver;
  AOut: PTuiTokenSpan; ACap: Integer; out ANeeded: Integer);

{ 取某行的 inlay hints（页控渲染虚拟文本用）。 }
procedure EditorLspInlayHintsOfLine(const AHints: TEditorLspInlayHintArray;
  ALine: Integer; out AOut: TEditorLspInlayHintArray);

implementation

uses
  nextpas.core.text.conv;

function EditorLspSemanticKindOf(const ALegendName: string): TTuiTokenKind;
var
  L: string;
begin
  L := LowerCase(ALegendName);
  { 9 值词表映射：语义类别就近归属，未知/装饰类一律 tkText 回退。 }
  if (L = 'keyword') or (L = 'modifier') then
    Result := tkKeyword
  else if (L = 'string') or (L = 'regexp') then
    Result := tkString
  else if L = 'comment' then
    Result := tkComment
  else if L = 'number' then
    Result := tkNumber
  else if (L = 'type') or (L = 'class') or (L = 'enum') or
    (L = 'interface') or (L = 'struct') or (L = 'namespace') or
    (L = 'typeParameter') or (L = 'enumMember') then
    Result := tkType
  else if L = 'operator' then
    Result := tkOperator
  else
    Result := tkText;                { function/method/variable/property/
                                        parameter/event/macro/未知 → 回退 }
end;

procedure ResetFrame(out AFrame: TEditorLspSemanticFrame);
begin
  AFrame.Tokens := nil;
  AFrame.Count := 0;
  AFrame.ResultId := '';
  AFrame.Data := nil;
  AFrame.Truncated := False;
  AFrame.Malformed := False;
end;

function JsonStr(const V: TJsonValue): string;
begin
  if V.IsStr then
    Result := V.AsStr.ToString
  else
    Result := '';
end;

{ 从 full/delta 的 result 对象里取 data 数组与 resultId。 }
function ReadDataAndId(const ARoot: TJsonValue; out AData: TEditorLspUIntArray;
  out AResultId: string): Boolean;
var
  LArr, LObj, LElem: TJsonValue;
  LI: Integer;
begin
  AData := nil;
  AResultId := '';
  Result := False;
  LObj := ARoot;
  if LObj.IsObject and LObj.ObjectHas('result') then
    LObj := LObj.ObjectGet('result');
  if not LObj.IsObject then
    Exit;
  if LObj.ObjectHas('resultId') then
    AResultId := JsonStr(LObj.ObjectGet('resultId'));
  if not LObj.ObjectHas('data') then
    Exit;
  LArr := LObj.ObjectGet('data');
  if not LArr.IsArray then
    Exit;
  { 性能红线：core 的 `ArrayGet(I)` 是 O(n) 从头步进（见 json.value L60 注释），
    105000 个数字逐项 ArrayGet 实测 27.8s（O(n^2)），远超卡片「语义 token
    更新 ≤ 4ms」。必须用 `ArrayFirst`/`ArrayNext` 的 O(1) 顺序遍历。 }
  System.SetLength(AData, Integer(LArr.ArrayLen));
  LI := 0;
  LElem := LArr.ArrayFirst;
  while LI < Integer(LArr.ArrayLen) do
  begin
    if not LElem.IsInt then
      Exit(False);
    AData[LI] := UInt32(LElem.AsInt);
    Inc(LI);
    LElem := LElem.ArrayNext;
  end;
  Result := True;
end;

{ 扁平 data（5 个一组）→ token 记录。ALegend 为空时全部 tkText。
  ALineText 回调由页控给；本叶**不持有全文**（零复制）。 }
procedure DecodeData(const AData: TEditorLspUIntArray;
  const ALegend: TStringArray;
  out ATokens: TEditorLspSemanticTokenArray; out AMalformed: Boolean;
  out ATruncated: Boolean);
var
  LI, LN, LGroup, LLine, LStartU16, LTypeIdx, LCap: Integer;
  LDeltaLine, LDeltaStart, LLength: UInt32;
  LTok: TEditorLspSemanticToken;
begin
  ATokens := nil;
  AMalformed := False;
  ATruncated := False;
  LN := System.Length(AData);
  if (LN mod 5) <> 0 then
  begin
    AMalformed := True;
    Exit;
  end;
  LGroup := LN div 5;
  LCap := LGroup;
  if LCap > kEditorLspSemanticMaxTokens then
  begin
    LCap := kEditorLspSemanticMaxTokens;
    ATruncated := True;
  end;
  System.SetLength(ATokens, LCap);
  LLine := 0;
  LStartU16 := 0;
  LN := 0;
  for LI := 0 to LCap - 1 do
  begin
    LDeltaLine := AData[LI * 5];
    LDeltaStart := AData[LI * 5 + 1];
    LLength := AData[LI * 5 + 2];
    LTypeIdx := Integer(AData[LI * 5 + 3]);
    if LDeltaLine > 0 then
    begin
      LLine := LLine + Integer(LDeltaLine);
      LStartU16 := Integer(LDeltaStart);
    end
    else
      LStartU16 := LStartU16 + Integer(LDeltaStart);
    { 纯叶只产出 **UTF-16 列**（与 LSP 协议同口径）；字节换算由页控在
      RowTokensInto 时用自身行表做（页控已有 ResolveDiagPosition 同一单源）。
      叶零回调、零全文复制。字段名沿用 ByteStart/ByteLen 但值为 UTF-16 单位，
      由 EditorLspSemanticTokensOfLine 的 AColOfLine 回调统一换算。 }
    LTok.Line := LLine;
    LTok.ByteStart := LStartU16;
    LTok.ByteLen := Integer(LLength);
    LTok.TokenTypeIndex := LTypeIdx;
    if (LTypeIdx >= 0) and (LTypeIdx < System.Length(ALegend)) then
      LTok.Kind := EditorLspSemanticKindOf(ALegend[LTypeIdx])
    else
      LTok.Kind := tkText;
    ATokens[LN] := LTok;
    Inc(LN);
  end;
  System.SetLength(ATokens, LN);
end;

function LspParseSemanticTokensFull(const AResultJson: string;
  const ALegend: TStringArray; out AFrame: TEditorLspSemanticFrame): Boolean;
var
  LDoc: IJsonDocument;
  LRoot: TJsonValue;
  LData: TEditorLspUIntArray;
  LResultId: string;
begin
  ResetFrame(AFrame);
  Result := False;
  if AResultJson = '' then
  begin
    AFrame.Malformed := True;
    Exit;
  end;
  LDoc := JsonParse(AResultJson);
  if LDoc.HasError then
  begin
    AFrame.Malformed := True;
    Exit;
  end;
  LRoot := LDoc.Root;
  if not ReadDataAndId(LRoot, LData, LResultId) then
  begin
    AFrame.Malformed := True;
    Exit;
  end;
  AFrame.Data := LData;
  AFrame.ResultId := LResultId;
  AFrame.LegendNames := ALegend;
  DecodeData(LData, ALegend, AFrame.Tokens, AFrame.Malformed,
    AFrame.Truncated);
  AFrame.Count := System.Length(AFrame.Tokens);
  Result := not AFrame.Malformed;
end;

function LspApplySemanticTokensDelta(const AResultJson: string;
  const ABase, ALegend: TEditorLspSemanticFrame;
  out AFrame: TEditorLspSemanticFrame): Boolean;
var
  LDoc: IJsonDocument;
  LRoot, LObj, LEdits, LEdit, LDataArr: TJsonValue;
  LWork, LNewData, LNext: TEditorLspUIntArray;
  LI, LP, LStart, LDelete, LNewLen, LKeep, LDataLen: Integer;
  LResultId: string;
begin
  AFrame := ABase;
  Result := False;
  if AResultJson = '' then
    Exit;
  LDoc := JsonParse(AResultJson);
  if LDoc.HasError then
    Exit;
  LRoot := LDoc.Root;
  if LRoot.IsObject and LRoot.ObjectHas('result') then
    LRoot := LRoot.ObjectGet('result');
  if not LRoot.IsObject then
    Exit;
  LObj := LRoot;
  LResultId := '';
  if LObj.ObjectHas('resultId') then
    LResultId := JsonStr(LObj.ObjectGet('resultId'));
  { server 直接回全量 SemanticTokens{data} 当 delta 应答：按 full 解码。 }
  if LObj.ObjectHas('data') then
  begin
    if not ReadDataAndId(LRoot, LWork, LResultId) then
      Exit;
    AFrame.Data := LWork;
    AFrame.ResultId := LResultId;
    DecodeData(LWork, ALegend.LegendNames, AFrame.Tokens, AFrame.Malformed,
      AFrame.Truncated);
    AFrame.Count := System.Length(AFrame.Tokens);
    Exit(not AFrame.Malformed);
  end;
  if not LObj.ObjectHas('edits') then
    Exit;
  LEdits := LObj.ObjectGet('edits');
  if not LEdits.IsArray then
    Exit;
  LWork := nil;
  System.SetLength(LWork, System.Length(ABase.Data));
  for LI := 0 to System.Length(ABase.Data) - 1 do
    LWork[LI] := ABase.Data[LI];
  { LSP 规范：多个 edit 按给出顺序依次作用于 evolving 数组。 }
  for LP := 0 to Integer(LEdits.ArrayLen) - 1 do
  begin
    LEdit := LEdits.ArrayGet(UInt32(LP));
    if (not LEdit.IsObject) or (not LEdit.ObjectHas('start')) then
      Exit;
    LStart := Integer(LEdit.ObjectGet('start').AsInt);
    LDelete := 0;
    if LEdit.ObjectHas('deleteCount') then
      LDelete := Integer(LEdit.ObjectGet('deleteCount').AsInt);
    if (LStart < 0) or (LDelete < 0) or
      (LStart + LDelete > System.Length(LWork)) then
      Exit;                            { 越界：零副作用，保留上一帧 }
    LNewData := nil;
    if LEdit.ObjectHas('data') then
    begin
      LDataArr := LEdit.ObjectGet('data');
      if not LDataArr.IsArray then
        Exit;
      LDataLen := Integer(LDataArr.ArrayLen);
      System.SetLength(LNewData, LDataLen);
      for LI := 0 to LDataLen - 1 do
        if LDataArr.ArrayGet(UInt32(LI)).IsInt then
          LNewData[LI] := UInt32(LDataArr.ArrayGet(UInt32(LI)).AsInt)
        else
          Exit;
    end;
    LKeep := System.Length(LWork) - LStart - LDelete;
    LNewLen := LStart + System.Length(LNewData) + LKeep;
    System.SetLength(LNext, LNewLen);
    for LI := 0 to LStart - 1 do
      LNext[LI] := LWork[LI];
    for LI := 0 to System.Length(LNewData) - 1 do
      LNext[LStart + LI] := LNewData[LI];
    for LI := 0 to LKeep - 1 do
      LNext[LStart + System.Length(LNewData) + LI] :=
        LWork[LStart + LDelete + LI];
    LWork := LNext;
  end;
  AFrame.Data := LWork;
  AFrame.ResultId := LResultId;
  DecodeData(LWork, ALegend.LegendNames, AFrame.Tokens, AFrame.Malformed,
    AFrame.Truncated);
  AFrame.Count := System.Length(AFrame.Tokens);
  Result := not AFrame.Malformed;
end;

function LspParseInlayHints(const AResultJson: string;
  out AHints: TEditorLspInlayHintArray): Boolean;
var
  LDoc: IJsonDocument;
  LRoot, LArr, LItem, LPos, LLabel, LPart: TJsonValue;
  LI, LN, LCap, LP: Integer;
  LText: string;
begin
  AHints := nil;
  Result := False;
  if AResultJson = '' then
    Exit(True);                        { 空 = 无 hint，合法 }
  LDoc := JsonParse(AResultJson);
  if LDoc.HasError then
    Exit(True);                        { 畸形 fail-soft：空数组 }
  LRoot := LDoc.Root;
  if LRoot.IsObject and LRoot.ObjectHas('result') then
    LRoot := LRoot.ObjectGet('result');
  if LRoot.IsNull then
    Exit(True);
  if not LRoot.IsArray then
    Exit(True);
  LArr := LRoot;
  LCap := Integer(LArr.ArrayLen);
  if LCap > kEditorLspInlayMaxHints then
    LCap := kEditorLspInlayMaxHints;
  AHints := nil;
  LN := 0;
  for LI := 0 to LCap - 1 do
  begin
    if LI = 0 then
      LItem := LArr.ArrayFirst
    else
      LItem := LItem.ArrayNext;   { ArrayNext 对**元素**调，不是数组 }
    if not LItem.IsObject then
      Continue;
    if not LItem.ObjectHas('position') then
      Continue;
    LPos := LItem.ObjectGet('position');
    if not LPos.IsObject then
      Continue;
    { label 两形：string 或 InlayHintLabelPart[]（拼 value）。 }
    LText := '';
    if LItem.ObjectHas('label') then
    begin
      LLabel := LItem.ObjectGet('label');
      if LLabel.IsStr then
        LText := JsonStr(LLabel)
      else if LLabel.IsArray then
      begin
        LPart := LLabel.ArrayFirst;
        for LP := 0 to Integer(LLabel.ArrayLen) - 1 do
        begin
          if LPart.IsObject and LPart.ObjectHas('value') then
            LText := LText + JsonStr(LPart.ObjectGet('value'));
          LPart := LPart.ArrayNext;
        end;
      end;
    end;
    if LText = '' then
      Continue;
    System.SetLength(AHints, LN + 1);
    AHints[LN].Line := 0;
    AHints[LN].Character := 0;
    if LPos.ObjectHas('line') then
      AHints[LN].Line := Integer(LPos.ObjectGet('line').AsInt);
    if LPos.ObjectHas('character') then
      AHints[LN].Character := Integer(LPos.ObjectGet('character').AsInt);
    AHints[LN].Text := LText;
    AHints[LN].PaddingLeft := False;
    AHints[LN].PaddingRight := False;
    if LItem.ObjectHas('paddingLeft') and
      LItem.ObjectGet('paddingLeft').IsBool then
      AHints[LN].PaddingLeft := LItem.ObjectGet('paddingLeft').AsBool;
    if LItem.ObjectHas('paddingRight') and
      LItem.ObjectGet('paddingRight').IsBool then
      AHints[LN].PaddingRight := LItem.ObjectGet('paddingRight').AsBool;
    Inc(LN);
  end;
  Result := True;
end;

procedure EditorLspSemanticTokensOfLine(const AFrame: TEditorLspSemanticFrame;
  ALine: Integer; ALineByteLen: Integer; AColOfLine: TEditorLspColumnResolver;
  AOut: PTuiTokenSpan; ACap: Integer; out ANeeded: Integer);
var
  LI, LN: Integer;
  LStart, LLen: Integer;
begin
  ANeeded := 0;
  LN := 0;
  for LI := 0 to System.Length(AFrame.Tokens) - 1 do
  begin
    if AFrame.Tokens[LI].Line <> ALine then
      Continue;
    { UTF-16 列/长度 → UTF-8 字节（页控注入的行内换算单源）。 }
    LStart := AColOfLine(ALine, AFrame.Tokens[LI].ByteStart);
    LLen := AColOfLine(ALine, AFrame.Tokens[LI].ByteStart +
      AFrame.Tokens[LI].ByteLen) - LStart;
    if LStart < 0 then
      LStart := 0;
    if LStart > ALineByteLen then
      LStart := ALineByteLen;
    if LStart + LLen > ALineByteLen then
      LLen := ALineByteLen - LStart;
    if LLen <= 0 then
      Continue;
    if LN < ACap then
      if AOut <> nil then
      begin
        AOut[LN].ByteFrom := LStart;
        AOut[LN].ByteLen := LLen;
        AOut[LN].Kind := AFrame.Tokens[LI].Kind;
      end;
    Inc(LN);
  end;
  ANeeded := LN;
end;

procedure EditorLspInlayHintsOfLine(const AHints: TEditorLspInlayHintArray;
  ALine: Integer; out AOut: TEditorLspInlayHintArray);
var
  LI, LN: Integer;
begin
  AOut := nil;
  LN := 0;
  for LI := 0 to System.Length(AHints) - 1 do
    if AHints[LI].Line = ALine then
    begin
      System.SetLength(AOut, LN + 1);
      AOut[LN] := AHints[LI];
      Inc(LN);
    end;
end;

end.
