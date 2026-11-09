unit code888.tui.editor.lsp.semantics;

{**
 * editor.lsp.semantics — T6.4：语义 token / inlay hints 纯解析叶
 * （layer 4 feature 叶，零 IO / 零线程 / 零 UI 控件）。
 *
 * 分层：L1 协调器管请求编排；本叶只把 LSP 响应变成**纯值模型**；渲染与
 * 叠加由页控 RowTokensInto 与行服务负责。复用 `code888.tui.syntax` 的
 * 9 值 TTuiTokenKind 词表，不新造枚举/第二套色。
 *
 * semanticTokens/full：data 是 5 元组扁平 uint 数组
 *   (deltaLine, deltaStart, length, tokenType, tokenModifiers)。
 *   tokenType = legend 下标；未知 → tkText 回退。
 * /delta：edits = [{start, deleteCount, data?}] 按序作用于 evolving data；
 *   亦兼容 server 回全量 SemanticTokens{data} 当 delta 应答。
 * inlayHint：position + label(string | labelPart[]) + padding 位。
 *
 * 本叶产出 **UTF-16 列**记录（与 LSP 协议同口径）；UTF-8 字节换算由页控经
 * TEditorLspColumnResolver 回调完成——叶零全文复制、零回调持有。
 * 默认关 / 关闭零开销：本叶是纯函数，不自行发起请求。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,          { T6.4 L2：delta params 安全构造 }
  code888.tui.syntax;

const
  kEditorLspSemanticMaxTokens = 20000;
  kEditorLspInlayMaxHints = 4096;

type
  TEditorLspUIntArray = array of UInt32;

  { 行内 UTF-16 列 → UTF-8 字节（页控注入，复用其行表单源）。 }
  TEditorLspColumnResolver = function(ALine, AUtf16Col: Integer): Integer
    of object;

  TEditorLspSemanticToken = record
    Line: Integer;
    ByteStart: Integer;         { UTF-16 列（由页控 resolver 换算字节） }
    ByteLen: Integer;           { UTF-16 长度 }
    Kind: TTuiTokenKind;
    TokenTypeIndex: Integer;
  end;
  TEditorLspSemanticTokenArray = array of TEditorLspSemanticToken;

  TEditorLspInlayHint = record
    Line: Integer;
    Character: Integer;
    Text: string;
    PaddingLeft, PaddingRight: Boolean;
  end;
  TEditorLspInlayHintArray = array of TEditorLspInlayHint;

  TEditorLspSemanticFrame = record
    Tokens: TEditorLspSemanticTokenArray;
    Count: Integer;
    ResultId: string;
    Data: TEditorLspUIntArray;   { 原始扁平 data，供 /delta 补丁 }
    LegendNames: TStringArray;   { full 时存下供 delta 复用 }
    Truncated: Boolean;
    Malformed: Boolean;
  end;

{ legend 名 → 既有 TTuiTokenKind；未知 → tkText（回退）。 }
function EditorLspSemanticKindOf(const ALegendName: string): TTuiTokenKind;

{ 从 initialize result 取 semanticTokensProvider.legend.tokenTypes；
  无声明/畸形 → 空数组（解码时全部回退 tkText，不猜 legend）。 }
function EditorLspLegendFromInit(const AInitResultJson: string): TStringArray;

{ full 结果 JSON → 帧。ALegend 传 legend 名数组（可空）。 }
function LspParseSemanticTokensFull(const AResultJson: string;
  const ALegend: TStringArray; out AFrame: TEditorLspSemanticFrame): Boolean;

{ /delta 结果 JSON → 新帧。ABase = 上一帧；畸形/越界 → False 且
  AFrame=ABase（零副作用）。ALegend 帧用于解码（取 ABase.LegendNames）。 }
function LspApplySemanticTokensDelta(const AResultJson: string;
  const ABase: TEditorLspSemanticFrame;
  out AFrame: TEditorLspSemanticFrame): Boolean;

{ T6.4 L2：把文档级 params 安全扩成 /full/delta 请求参数。AParamsJson 必须
  是合法 JSON 对象（页控从 loop 的 HoverParamsOf 拿到 textDocument.uri）；
  APreviousResultId 是 opaque 字符串，经 builder 转义，杜绝引号/反斜杠注入。
  用 ObjectKeyAt/ObjectValueAt 单遍重建 + RawJson 保形，畸形/非对象返回 ''。 }
function LspBuildSemanticDeltaParams(const AParamsJson,
  APreviousResultId: string): string;

{ inlayHint 结果 JSON → hints；空/畸形 fail-soft 返回合法空数组。 }
function LspParseInlayHints(const AResultJson: string;
  out AHints: TEditorLspInlayHintArray): Boolean;

{ 某行语义 token 视图（页控 RowTokensInto 覆盖语法 token 的单源出口）。
  AColOfLine 把 UTF-16 列换算字节；AOut 写满，ANeeded 报真实条数。 }
procedure EditorLspSemanticTokensOfLine(const AFrame: TEditorLspSemanticFrame;
  ALine: Integer; ALineByteLen: Integer; AColOfLine: TEditorLspColumnResolver;
  AOut: PTuiTokenSpan; ACap: Integer; out ANeeded: Integer);

{ 某行 inlay hints（页控渲染虚拟文本用）。 }
procedure EditorLspInlayHintsOfLine(const AHints: TEditorLspInlayHintArray;
  ALine: Integer; out AOut: TEditorLspInlayHintArray);

implementation

uses
  nextpas.core.text.conv;

function JsonStr(const V: TJsonValue): string;
begin
  if V.IsStr then
    Result := V.AsStr.ToString
  else
    Result := '';
end;

{ LSP uinteger 落在 JSON number（Int64）。Integer(AsInt) 会在 >2^31 时回绕：
  delta edit start=2^32→0 会静默从数组开头删改、inlay 坐标 2^31→负极大值
  会渲染到错误位置。饱和钳到 [0, High(Integer)]，负数/畸形归 0；越界大值
  由调用方随后的长度检查 fail-soft 拒绝。纯叶零新依赖，3 行。 }
function ClampLspUIntIndex(const AV: TJsonValue): Integer;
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

function EditorLspSemanticKindOf(const ALegendName: string): TTuiTokenKind;
var
  L: string;
begin
  L := LowerCase(ALegendName);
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
    Result := tkText;
end;

function EditorLspLegendFromInit(const AInitResultJson: string): TStringArray;
var
  LDoc: IJsonDocument;
  LRoot, LCaps, LProvider, LLegend, LArr, LElem: TJsonValue;
  LI: Integer;
begin
  Result := nil;
  if AInitResultJson = '' then
    Exit;
  LDoc := JsonParse(AInitResultJson);
  if LDoc.HasError or (not LDoc.Root.IsObject) then
    Exit;
  LRoot := LDoc.Root;
  if LRoot.ObjectHas('capabilities') and
    LRoot.ObjectGet('capabilities').IsObject then
    LCaps := LRoot.ObjectGet('capabilities')
  else
    LCaps := LRoot;
  if not LCaps.ObjectHas('semanticTokensProvider') then
    Exit;
  LProvider := LCaps.ObjectGet('semanticTokensProvider');
  if (not LProvider.IsObject) or
    (not LProvider.ObjectHas('legend')) then
    Exit;
  LLegend := LProvider.ObjectGet('legend');
  if (not LLegend.IsObject) or
    (not LLegend.ObjectHas('tokenTypes')) then
    Exit;
  LArr := LLegend.ObjectGet('tokenTypes');
  if not LArr.IsArray then
    Exit;
  System.SetLength(Result, Integer(LArr.ArrayLen));
  LElem := LArr.ArrayFirst;
  for LI := 0 to Integer(LArr.ArrayLen) - 1 do
  begin
    Result[LI] := JsonStr(LElem);
    LElem := LElem.ArrayNext;
  end;
end;

procedure ResetFrame(out AFrame: TEditorLspSemanticFrame);
begin
  AFrame.Tokens := nil;
  AFrame.Count := 0;
  AFrame.ResultId := '';
  AFrame.Data := nil;
  AFrame.LegendNames := nil;
  AFrame.Truncated := False;
  AFrame.Malformed := False;
end;

{ 从 result 对象取 data 数组（O(1) 顺序遍历，性能红线见下）与 resultId。 }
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
  { core ArrayGet(I) 是 O(n) 从头步进 → 105000 项实测 27.8s（O(n^2)）。
    必须用 ArrayFirst/ArrayNext O(1) 顺序遍历；ArrayNext 对**元素**调。 }
  System.SetLength(AData, Integer(LArr.ArrayLen));
  LElem := LArr.ArrayFirst;
  for LI := 0 to Integer(LArr.ArrayLen) - 1 do
  begin
    if not LElem.IsInt then
      Exit(False);
    AData[LI] := UInt32(LElem.AsInt);
    LElem := LElem.ArrayNext;
  end;
  Result := True;
end;

{ 5 元组扁平 data → token 记录（UTF-16 列，不换算字节）。 }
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
  if not ReadDataAndId(LDoc.Root, LData, LResultId) then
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
  const ABase: TEditorLspSemanticFrame;
  out AFrame: TEditorLspSemanticFrame): Boolean;
var
  LDoc: IJsonDocument;
  LRoot, LObj, LEdits, LEdit, LDataArr: TJsonValue;
  LWork, LNewData, LNext: TEditorLspUIntArray;
  LI, LP, LStart, LDelete, LNewLen, LKeep, LDataLen: Integer;
  LResultId: string;
  LJsonElem, LElem: TJsonValue;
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
  { server 回全量 data 当 delta 应答：按 full 解码。 }
  if LObj.ObjectHas('data') then
  begin
    if not ReadDataAndId(LRoot, LWork, LResultId) then
      Exit;
    AFrame.Data := LWork;
    AFrame.ResultId := LResultId;
    DecodeData(LWork, ABase.LegendNames, AFrame.Tokens, AFrame.Malformed,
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
  { 多个 edit 按给出顺序依次作用于 evolving 数组。 }
  for LP := 0 to Integer(LEdits.ArrayLen) - 1 do
  begin
    if LP = 0 then
      LJsonElem := LEdits.ArrayFirst
    else
      LJsonElem := LJsonElem.ArrayNext;
    LEdit := LJsonElem;
    if (not LEdit.IsObject) or (not LEdit.ObjectHas('start')) then
      Exit;
    LStart := ClampLspUIntIndex(LEdit.ObjectGet('start'));
    LDelete := 0;
    if LEdit.ObjectHas('deleteCount') then
      LDelete := ClampLspUIntIndex(LEdit.ObjectGet('deleteCount'));
    { 越界：零副作用。用 Int64 比较避免两个 High(Integer) 相加回绕成
      负数绕过检查；超大 start 被 ClampLspUIntIndex 钳到 High(Integer)，
      必然 > 数组长度，在此 fail-soft 拒绝（不静默篡改第 0 个元素）。 }
    if (LStart < 0) or (LDelete < 0) or
       (Int64(LStart) + Int64(LDelete) > System.Length(LWork)) then
      Exit;
    LNewData := nil;
    if LEdit.ObjectHas('data') then
    begin
      LDataArr := LEdit.ObjectGet('data');
      if not LDataArr.IsArray then
        Exit;
      LDataLen := Integer(LDataArr.ArrayLen);
      System.SetLength(LNewData, LDataLen);
      LElem := LDataArr.ArrayFirst;
      for LI := 0 to LDataLen - 1 do
      begin
        if not LElem.IsInt then
          Exit;
        LNewData[LI] := UInt32(LElem.AsInt);
        LElem := LElem.ArrayNext;
      end;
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
  DecodeData(LWork, ABase.LegendNames, AFrame.Tokens, AFrame.Malformed,
    AFrame.Truncated);
  AFrame.Count := System.Length(AFrame.Tokens);
  Result := not AFrame.Malformed;
end;

function LspBuildSemanticDeltaParams(const AParamsJson,
  APreviousResultId: string): string;
var
  LDoc: IJsonDocument;
  LRoot: TJsonValue;
  LB: IJsonBuilder;
  LI, LN: Integer;
  LKey: string;
begin
  Result := '';
  if AParamsJson = '' then
    Exit;
  LDoc := JsonParse(AParamsJson);
  if LDoc.HasError then
    Exit;
  LRoot := LDoc.Root;
  if not LRoot.IsObject then
    Exit;
  LN := Integer(LRoot.ObjectLen);
  LB := JsonBuilder(SizeUInt(System.Length(AParamsJson)) +
    SizeUInt(System.Length(APreviousResultId)) + 48);
  LB.BeginObject;
  LB.StrField('previousResultId', APreviousResultId);
  for LI := 0 to LN - 1 do
  begin
    LKey := LRoot.ObjectKeyAt(UInt32(LI)).ToString;
    { 与 previousResultId 同名则跳过（不入两次键，保持对象唯一性）。 }
    if LKey = 'previousResultId' then
      Continue;
    LB.Key(LKey);
    LB.RawJson(JsonStringify(LRoot.ObjectValueAt(UInt32(LI))));
  end;
  LB.EndObject;
  Result := LB.ToString;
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
    Exit(True);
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
  LN := 0;
  LItem := LArr.ArrayFirst;
  for LI := 0 to LCap - 1 do
  begin
    if LItem.IsObject and LItem.ObjectHas('position') then
    begin
      LPos := LItem.ObjectGet('position');
      if LPos.IsObject then
      begin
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
        if LText <> '' then
        begin
          System.SetLength(AHints, LN + 1);
          AHints[LN].Line := 0;
          AHints[LN].Character := 0;
          AHints[LN].Line :=
            ClampLspUIntIndex(LPos.ObjectGet('line'));
          if LPos.ObjectHas('character') then
            AHints[LN].Character :=
              ClampLspUIntIndex(LPos.ObjectGet('character'));
          AHints[LN].Text := LText;
          AHints[LN].PaddingLeft := False;
          AHints[LN].PaddingRight := False;
          if LItem.ObjectHas('paddingLeft') and
            LItem.ObjectGet('paddingLeft').IsBool then
            AHints[LN].PaddingLeft := LItem.ObjectGet('paddingLeft').AsBool;
          if LItem.ObjectHas('paddingRight') and
            LItem.ObjectGet('paddingRight').IsBool then
            AHints[LN].PaddingRight :=
              LItem.ObjectGet('paddingRight').AsBool;
          Inc(LN);
        end;
      end;
    end;
    LItem := LItem.ArrayNext;
  end;
  Result := True;
end;

procedure EditorLspSemanticTokensOfLine(const AFrame: TEditorLspSemanticFrame;
  ALine: Integer; ALineByteLen: Integer; AColOfLine: TEditorLspColumnResolver;
  AOut: PTuiTokenSpan; ACap: Integer; out ANeeded: Integer);
var
  LI, LN, LStart, LLen, LEnd: Integer;
begin
  ANeeded := 0;
  LN := 0;
  for LI := 0 to System.Length(AFrame.Tokens) - 1 do
  begin
    if AFrame.Tokens[LI].Line <> ALine then
      Continue;
    LStart := AColOfLine(ALine, AFrame.Tokens[LI].ByteStart);
    LEnd := AColOfLine(ALine,
      AFrame.Tokens[LI].ByteStart + AFrame.Tokens[LI].ByteLen);
    LLen := LEnd - LStart;
    if LStart < 0 then
      LStart := 0;
    if LStart > ALineByteLen then
      LStart := ALineByteLen;
    if LStart + LLen > ALineByteLen then
      LLen := ALineByteLen - LStart;
    if LLen <= 0 then
      Continue;
    if (LN < ACap) and (AOut <> nil) then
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
