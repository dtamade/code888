unit code888.tui.foldpersist;

{**
 * M13 S41 — 折叠持久化纯函数：FoldTree（根消息 Id 集）↔ ui.json。
 *
 * 协议：{"v":1,"folds":["<root-id>",...]}（与 events.jsonl/meta.json
 * 同会话目录；D19 持久化目录契约）。
 *
 * 反序列化容错（对齐 TryMetaFromJSON 姿势 + 两顶新增帽）：
 *   - 坏 JSON / 根非对象 → False + 空集
 *   - folds 缺失/非数组 → True + 空集（合法文件、无折叠 = 全展开语义）
 *   - 元素非字符串 → 跳过；去重保序
 *   - 上限 kFoldMaxCount（512）：截断保首（防御坏文件膨胀）
 *   - 输入 > kFoldMaxBytes（1MiB）：拒（解析前字节帽；桥层读前再挡一次）
 *
 * 零 FPC RTL；只 uses nextpas.core.json(.builder)。
 * 不依赖 tree/session：序列化对输入零解释（写侧不截断、不去重——那是
 * session.RestoreFoldIds 经 FilterExistingRootIds 的职责）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  code888.version;

type
  TuiFoldIdArray = array of string;

const
  { 协议版本（未来格式演进判据；读侧暂不按版本分支；单源 CODE888_TUI_FOLD_VERSION） }
  kFoldVersion = CODE888_TUI_FOLD_VERSION;
  { 折叠根 Id 集上限（解析防御：超限截断保首） }
  kFoldMaxCount = CODE888_FOLD_MAX_COUNT;
  { ui.json 字节帽（>1MiB 拒；桥层读前挡，这里解析二次防御） }
  kFoldMaxBytes = CODE888_FOLD_MAX_BYTES;

{ 序列化：根 Id 集 → {"v":1,"folds":[...]}（空集 → folds:[]；跳过空串） }
function TuiFoldIdsToJson(const AIds: array of string): string;

{ 反序列化：容错解析（见单元头）。返回 True = 合法 JSON 且根为对象；
  AIds 输出保序去重折叠集（缺失/非数组 folds → 空集）；AErr 描述拒绝原因。 }
function TuiTryFoldIdsFromJson(const AJson: string; out AIds: TuiFoldIdArray;
  out AErr: string): Boolean;

implementation

function TuiFoldIdsToJson(const AIds: array of string): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('v');
  B.Int(kFoldVersion);
  B.Key('folds');
  B.BeginArray;
  for I := 0 to System.Length(AIds) - 1 do
    if AIds[I] <> '' then
      B.Str(AIds[I]);
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

function TuiTryFoldIdsFromJson(const AJson: string; out AIds: TuiFoldIdArray;
  out AErr: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Folds, Elem: TJsonValue;
  I, LI, LK: Integer;
  LFound: Boolean;
  LS: string;
begin
  AIds := nil;
  AErr := '';
  if System.Length(AJson) > kFoldMaxBytes then
  begin
    AErr := 'fold json too large';
    Exit(False);
  end;
  Doc := JsonParse(AJson);
  if Doc.HasError then
  begin
    AErr := 'fold json parse error';
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    AErr := 'fold root not object';
    Exit(False);
  end;
  { folds 缺失 / 非数组 → 合法文件但无折叠（全展开语义） }
  if (not Root.ObjectHas('folds')) or (not Root.ObjectGet('folds').IsArray) then
    Exit(True);
  Folds := Root.ObjectGet('folds');
  LK := 0;
  for I := 0 to Integer(Folds.ArrayLen) - 1 do
  begin
    if LK >= kFoldMaxCount then
      Break;
    Elem := Folds.ArrayGet(I);
    if not Elem.IsStr then
      Continue;
    LS := Elem.AsStr.ToString;
    if LS = '' then
      Continue;
    { 去重（线性；折叠集小，无需哈希）。不用循环变量后值判定——
      for 结束后循环变量未定义（FPC），显式 found 标志才确定。 }
    LFound := False;
    for LI := 0 to LK - 1 do
      if AIds[LI] = LS then
      begin
        LFound := True;
        Break;
      end;
    if LFound then
      Continue;
    System.SetLength(AIds, LK + 1);
    AIds[LK] := LS;
    Inc(LK);
  end;
  Result := True;
end;

end.
