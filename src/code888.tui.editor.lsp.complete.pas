unit code888.tui.editor.lsp.complete;

{**
 * editor.lsp.complete — T6.3 L2：LSP 补全结果 → 编辑器候选，及与本地候选
 * 合并去重（layer 4 feature 叶，零 IO/线程/UI）。
 *
 * 为什么单独一片（而不是塞进 editor.lsp.requests）：
 *   · requests 的职责是「请求编排」（槽/gen/轮询/丢弃），不含任何特性语义；
 *     若在那里解析 completion，L3 hover / L4 goto / L7 symbols 都会跟着往里
 *     塞，退化成规划 §1.5 明确拒绝的「每特性一套状态机」；
 *   · 本单元只依赖 core JSON + 既有 `editor.complete` 的纯类型，可被门测
 *     直测、被 session.editor 单点调用，不引入第二套弹层/匹配器。
 *
 * LSP → 候选的映射规则（逐条对齐 LSP 3.17 与本地既有语义）：
 *   · 结果两形：CompletionList（含 items / isIncomplete 字段）与裸
 *     `CompletionItem[]`；`null` = 无结果（不弹）。
 *   · 插入文本优先级：`textEdit.newText` > `insertText` > `label`。本卡不引
 *     snippet 引擎（ClientCapabilities 已声明 snippetSupport=false），故
 *     InsertTextFormat=Snippet 的占位符（dollar-N 与 dollar-brace-N 两形）
 *     一律按纯文本降级剔除。
 *   · `CompletionItemKind`（1..25）→ 本地 `TEditorCompletionKind`：
 *     Keyword(14)/Snippet(15) 直映；其余按「缓冲区符号」处理（本地只有
 *     三档，不新造枚举，避免 UI 分叉）。
 *   · `detail` 直接用作 Detail；`documentation` 取首行（string 或
 *     MarkupContent.value），空则空。
 *   · 去重键用 label 的大小写不敏感形式（与 `TCompletionIndex` 的同词
 *     去重同口径）；同键保留**先出现者**（LSP 顺序即 server 的相关度序）。
 *
 * 合并规则（规划 §1.5 / CONTRACT §94 E）：
 *   · LSP 候选在前（server 排序优先），本地候选仅补充 LSP 未覆盖的 label；
 *   · 去重大小写不敏感、稳定序（不重排 LSP 内部序）；
 *   · 总帽沿用 `CODE888_TUI_EDIT_COMPLETE_MAX`（不新造第二套上限）；
 *   · 本地候选为 nil（LSP 缺席）时结果等于本地；LSP 为 nil 时等于本地，
 *     两侧都空则空（调用方据此关弹层，不画空框）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.text.conv,
  code888.tui.editor.complete;

const
  { snippet 占位符剥离的扫描上限（防御性：不让异常长 label 拖住 UI 帧）。 }
  kEditorLspCompleteMaxItemBytes = 8192;

type
  { 解析结果：候选 + 是否不完整（isIncomplete=true 表示 server 建议重发）。 }
  TEditorLspCompletionParse = record
    Items: TEditorCompletionEntryArray;
    IsIncomplete: Boolean;
    Malformed: Boolean;       { 顶层不是对象/数组 → True（fail-soft，Items 空） }
    DroppedItems: Integer;    { 超帽或非法条目被丢弃的条数 }
  end;

{ completion 结果 JSON → 候选（已按上述规则映射/降级/帽内截断）。 }
function EditorLspCompletionParse(const AResultJson: string;
  AMax: Integer = CODE888_TUI_EDIT_COMPLETE_MAX): TEditorLspCompletionParse;

{ 本地候选 + LSP 候选合并去重（LSP 优先、label 大小写不敏感、稳定序、总帽）。
  `ALocal` 可为 nil；结果不复用入参内存。 }
function EditorLspCompletionMerge(const ALsp, ALocal: TEditorCompletionEntryArray;
  AMax: Integer = CODE888_TUI_EDIT_COMPLETE_MAX): TEditorCompletionEntryArray;

{ 触发字符判定：server 在 initialize result 的
  completionProvider.triggerCharacters 声明；命中则该次输入可立即请求
  （不需要 prefix>=2 门槛）。大小写敏感（LSP 规范）。
  直接吃 initialize result JSON，避免中间再拷一份数组文本。 }
function EditorLspCompletionIsTriggerChar(const AInitResultJson: string;
  AChar: Char): Boolean;

{ 剥离 LSP snippet 占位符（dollar-N / dollar-brace-N:name / dollar-brace-N|a,b|
  与反斜线转义），
  保留可读文本。非 snippet 文本原样返回（幂等）。 }
function EditorLspStripSnippetPlaceholders(const AText: string): string;

implementation

const
  kKindKeyword = 14;
  kKindSnippet = 15;

function JsonStr(const V: TJsonValue): string;
begin
  if V.IsStr then
    Result := V.AsStr.ToString
  else
    Result := '';
end;

function FirstLineOf(const AText: string): string;
var
  LP: Integer;
begin
  LP := Pos(#10, AText);
  if LP > 0 then
    Result := System.Copy(AText, 1, LP - 1)
  else
    Result := AText;
  { 去尾 CR（CRLF 文档）与首尾空白（Trim 单源在 core.text.conv）。 }
  if (Result <> '') and (Result[System.Length(Result)] = #13) then
    Result := System.Copy(Result, 1, System.Length(Result) - 1);
  Result := Trim(Result);
end;

{ documentation 三形：string / MarkupContent（value 字段）/ MarkedString 数组。 }
function DocumentationText(const V: TJsonValue): string;
var
  LI: Integer;
  LItem: TJsonValue;
begin
  Result := '';
  if not V.IsValid then
    Exit;
  if V.IsStr then
    Exit(FirstLineOf(V.AsStr.ToString));
  if V.IsObject then
  begin
    if V.ObjectHas('value') then
      Exit(FirstLineOf(JsonStr(V.ObjectGet('value'))));
    Exit;
  end;
  if V.IsArray then
  begin
    for LI := 0 to Integer(V.ArrayLen) - 1 do
    begin
      LItem := V.ArrayGet(UInt32(LI));
      Result := DocumentationText(LItem);
      if Result <> '' then
        Exit;
    end;
  end;
end;

function EditorLspStripSnippetPlaceholders(const AText: string): string;
var
  LI, LLen: Integer;
  LDepth: Integer;
  LCh: Char;
  LOut: Integer;
begin
  LLen := System.Length(AText);
  if LLen = 0 then
    Exit('');
  if LLen > kEditorLspCompleteMaxItemBytes then
    LLen := kEditorLspCompleteMaxItemBytes;
  SetLength(Result, LLen);
  LI := 1;
  LDepth := 0;
  LOut := 0;
  while LI <= LLen do
  begin
    LCh := AText[LI];
    if (LCh = '\') and (LI < LLen) and
      ((AText[LI + 1] = '$') or (AText[LI + 1] = '\')) then
    begin
      Inc(LOut);
      Result[LOut] := AText[LI + 1];
      Inc(LI, 2);
      Continue;
    end;
    if LCh = '$' then
    begin
      if (LI < LLen) and (AText[LI + 1] = '{') then
      begin
        Inc(LDepth);
        Inc(LI, 2);
        { 跳过 dollar-brace 的序数部分 }
        while (LI <= LLen) and (AText[LI] >= '0') and (AText[LI] <= '9') do
          Inc(LI);
        if (LI <= LLen) and ((AText[LI] = ':') or (AText[LI] = '|')) then
        begin
          if AText[LI] = '|' then
          begin
            { 选项形（竖线包裹）取第一个选项文本。 }
            Inc(LI);
            while (LI <= LLen) and (AText[LI] <> '|') and
              (AText[LI] <> ',') do
            begin
              Inc(LOut);
              Result[LOut] := AText[LI];
              Inc(LI);
            end;
            while (LI <= LLen) and (AText[LI] <> '|') do
              Inc(LI);
            if LI <= LLen then
              Inc(LI);          { 跳过收尾 '|' }
          end
          else
            Inc(LI);            { 跳过 ':'，保留默认文本 }
        end;
        Continue;
      end;
      { `$N` 形：整个跳过。 }
      Inc(LI);
      while (LI <= LLen) and (AText[LI] >= '0') and (AText[LI] <= '9') do
        Inc(LI);
      Continue;
    end;
    if (LCh = '}') and (LDepth > 0) then
    begin
      Dec(LDepth);
      Inc(LI);
      Continue;
    end;
    Inc(LOut);
    Result[LOut] := LCh;
    Inc(LI);
  end;
  System.SetLength(Result, LOut);
end;

function EditorLspCompletionIsTriggerChar(const AInitResultJson: string;
  AChar: Char): Boolean;
var
  LDoc: IJsonDocument;
  LRoot, LCaps, LComp, LTrig: TJsonValue;
  LI: Integer;
  LStr: string;
begin
  Result := False;
  if (AInitResultJson = '') or (AChar = #0) then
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
  if not LCaps.ObjectHas('completionProvider') then
    Exit;
  LComp := LCaps.ObjectGet('completionProvider');
  if (not LComp.IsObject) or (not LComp.ObjectHas('triggerCharacters')) then
    Exit;
  LTrig := LComp.ObjectGet('triggerCharacters');
  if not LTrig.IsArray then
    Exit;
  for LI := 0 to Integer(LTrig.ArrayLen) - 1 do
  begin
    LStr := JsonStr(LTrig.ArrayGet(UInt32(LI)));
    if (LStr <> '') and (LStr[1] = AChar) then
      Exit(True);
  end;
end;

{ 单个 CompletionItem → 候选；非法（无文本）返回 False。 }
function ItemToEntry(const AItem: TJsonValue;
  out AEntry: TEditorCompletionEntry): Boolean;
var
  LLabel, LInsert, LText: string;
  LKind: Int64;
  LTextEdit, LDoc: TJsonValue;
begin
  AEntry.Text := '';
  AEntry.Detail := '';
  AEntry.Kind := eckBuffer;
  AEntry.Body := '';
  AEntry.CaretOffset := -1;
  Result := False;
  if not AItem.IsObject then
    Exit;
  LLabel := JsonStr(AItem.ObjectGet('label'));
  { 插入文本优先级：textEdit.newText > insertText > label。 }
  LText := '';
  if AItem.ObjectHas('textEdit') then
  begin
    LTextEdit := AItem.ObjectGet('textEdit');
    if LTextEdit.IsObject and LTextEdit.ObjectHas('newText') then
      LText := JsonStr(LTextEdit.ObjectGet('newText'));
  end;
  if LText = '' then
  begin
    LInsert := JsonStr(AItem.ObjectGet('insertText'));
    if LInsert <> '' then
      LText := LInsert
    else
      LText := LLabel;
  end;
  if LText = '' then
    Exit;
  { snippet 占位符降级：本卡在 ClientCapabilities 声明 snippetSupport=false，
    所以**无论** item 标不标 insertTextFormat=2，插入体都必须是纯文本 ——
    一律剥离。原写成 `if LFormat = 2 then X else X`（两分支相同）是死分支，
    且让 LFormat 成为死变量；这里合并并去掉该变量。 }
  LText := EditorLspStripSnippetPlaceholders(LText);
  if LText = '' then
    LText := LLabel;
  if LText = '' then
    Exit;

  AEntry.Text := LLabel;
  if AEntry.Text = '' then
    AEntry.Text := LText;
  AEntry.Body := LText;      { 非片段：Body 即插入体（与既有 Apply 语义一致） }
  AEntry.CaretOffset := -1;

  LKind := 0;
  if AItem.ObjectHas('kind') then
    LKind := AItem.ObjectGet('kind').AsInt;
  case LKind of
    kKindKeyword: AEntry.Kind := eckKeyword;
    kKindSnippet: AEntry.Kind := eckSnippet;
  else
    AEntry.Kind := eckBuffer;  { 本地三档；函数/变量/类等统一按缓冲符号 }
  end;

  if AItem.ObjectHas('detail') then
    AEntry.Detail := FirstLineOf(JsonStr(AItem.ObjectGet('detail')));
  if AEntry.Detail = '' then
  begin
    if AItem.ObjectHas('documentation') then
    begin
      LDoc := AItem.ObjectGet('documentation');
      AEntry.Detail := DocumentationText(LDoc);
    end;
  end;
  Result := True;
end;

function EditorLspCompletionParse(const AResultJson: string;
  AMax: Integer): TEditorLspCompletionParse;
var
  LDoc: IJsonDocument;
  LRoot, LItems, LItem: TJsonValue;
  LI, LN, LTotal: Integer;
  LEntry: TEditorCompletionEntry;
begin
  Result.Items := nil;
  Result.IsIncomplete := False;
  Result.Malformed := False;
  Result.DroppedItems := 0;
  if AMax <= 0 then
    AMax := CODE888_TUI_EDIT_COMPLETE_MAX;
  if AResultJson = '' then
  begin
    Result.Malformed := True;
    Exit;
  end;
  LDoc := JsonParse(AResultJson);
  if LDoc.HasError then
  begin
    Result.Malformed := True;
    Exit;
  end;
  LRoot := LDoc.Root;
  if LRoot.IsNull then
    Exit;                       { null = 无结果，合法 }
  if LRoot.IsObject then
  begin
    { CompletionList 形。 }
    if LRoot.ObjectHas('isIncomplete') then
      Result.IsIncomplete := LRoot.ObjectGet('isIncomplete').AsBool;
    if not LRoot.ObjectHas('items') then
      Exit;
    LItems := LRoot.ObjectGet('items');
    if not LItems.IsArray then
      Exit;
  end
  else if LRoot.IsArray then
    LItems := LRoot           { 裸 CompletionItem[] }
  else
  begin
    Result.Malformed := True;
    Exit;
  end;

  { 复用 core ArrayFirst/ArrayNext O(1) 顺序游标（ArrayGet(I) 每步从表头
    走是 O(n²)）。达 AMax 后**只计数剩余元素、不再逐条 ItemToEntry**：
    5000 条结果（AMax=200）实测 1946ms/10 次，绝大部分耗在把 4800 条
    注定丢弃的 item 完整解析一遍。 }
  LTotal := Integer(LItems.ArrayLen);
  LN := 0;
  LItem := LItems.ArrayFirst;
  for LI := 0 to LTotal - 1 do
  begin
    if LN >= AMax then
    begin
      Inc(Result.DroppedItems, LTotal - LI);
      Break;
    end;
    if not ItemToEntry(LItem, LEntry) then
    begin
      Inc(Result.DroppedItems);
      LItem := LItem.ArrayNext;
      Continue;
    end;
    SetLength(Result.Items, LN + 1);
    Result.Items[LN] := LEntry;
    Inc(LN);
    LItem := LItem.ArrayNext;
  end;
end;

{ 去重键：label 的大小写不敏感形式（与 TCompletionIndex 同口径）。 }
function EntryKey(const AEntry: TEditorCompletionEntry): string;
begin
  Result := LowerCase(AEntry.Text);
end;

function EditorLspCompletionMerge(const ALsp,
  ALocal: TEditorCompletionEntryArray;
  AMax: Integer): TEditorCompletionEntryArray;
var
  LN, LI, LScan: Integer;
  LKey: string;
  LDup: Boolean;
  { 去重键缓存：每个已收条目的小写 label 只算一次。原实现在内层循环里
    对每个已收条目**重新** LowerCase 整个 label，200+200 实测 1.88ms/次
    （补全弹层每次 LSP 结果都要跑）；缓存后内层只剩字符串比较。 }
  LKeys: array of string;
begin
  Result := nil;
  if AMax <= 0 then
    AMax := CODE888_TUI_EDIT_COMPLETE_MAX;
  { 一次性预分配到上限：逐条 SetLength 是 O(n²) 分配（200 条 = 200 次重分配）。 }
  SetLength(Result, AMax);
  SetLength(LKeys, AMax);
  LN := 0;
  { LSP 优先：保持 server 顺序，仅做同键去重。 }
  for LI := 0 to System.Length(ALsp) - 1 do
  begin
    if ALsp[LI].Text = '' then
      Continue;
    if LN >= AMax then
      Break;
    LKey := LowerCase(ALsp[LI].Text);
    LDup := False;
    for LScan := 0 to LN - 1 do
      if LKeys[LScan] = LKey then
      begin
        LDup := True;
        Break;
      end;
    if LDup then
      Continue;
    Result[LN] := ALsp[LI];
    LKeys[LN] := LKey;
    Inc(LN);
  end;
  { 本地补充：只填 LSP 未覆盖的 label，稳定序不重排。 }
  for LI := 0 to System.Length(ALocal) - 1 do
  begin
    if ALocal[LI].Text = '' then
      Continue;
    if LN >= AMax then
      Break;
    LKey := LowerCase(ALocal[LI].Text);
    LDup := False;
    for LScan := 0 to LN - 1 do
      if LKeys[LScan] = LKey then
      begin
        LDup := True;
        Break;
      end;
    if LDup then
      Continue;
    Result[LN] := ALocal[LI];
    LKeys[LN] := LKey;
    Inc(LN);
  end;
  SetLength(Result, LN);               { 收缩到实际条数 }
end;

end.
