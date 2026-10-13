unit code888.tui.foldpersist;

{**
 * M13 S41 — 折叠持久化纯函数：FoldTree（根消息 Id 集）↔ ui.json。
 *
 * 协议：("v":1,"folds":["<fold-id>",...])。两处桶，协议同族：
 *   - S41 会话内消息折叠：sessions/<wsKey>/<sessId>/ui.json，元素是根消息 Id
 *     （与 events.jsonl/meta.json 同会话目录；D19 持久化目录契约）。
 *   - S45b 左栏项目折叠：tree/<wsKey>/fold.json，元素是项目键。桶是**工作区**
 *     不是会话——左树是跨会话的工作区级导航器，折叠是它的视图偏好；按会话
 *     分桶会让「点进另一个会话」把刚折叠的项目行弹回去。
 *
 * 反序列化容错（对齐 TryMetaFromJSON 姿势 + 两顶新增帽）：
 *   - 坏 JSON / 根非对象 → False + 空集
 *   - folds 缺失/非数组 → True + 空集（合法文件、无折叠 = 全展开语义）
 *   - 元素非字符串 → 跳过；去重保序
 *   - 上限 kFoldMaxCount（512）：截断保首（防御坏文件膨胀）
 *   - 输入 > kFoldMaxBytes（1MiB）：拒（解析前字节帽；桥层读前再挡一次）
 *
 * 归一口径单源在 TuiFoldSetNormalize（跳空串 / 去重保首 / 上限截断保首）：
 * 读侧收集后交它、调用方写盘前也交它——两侧同一份规则，不各写一遍。
 *
 * 零 FPC RTL；只用 nextpas.core.json(.builder) + core.fs.path（纯串）。
 * 不依赖 tree/session：序列化对输入零解释。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.fs.path,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  code888.version;

type
  TuiFoldIdArray = array of string;

const
  { 协议版本（显式拒收未知版本；单源 CODE888_TUI_FOLD_VERSION） }
  kFoldVersion = CODE888_TUI_FOLD_VERSION;
  { 折叠集上限：读侧收集帽 + 归一截断帽（均截断保首） }
  kFoldMaxCount = CODE888_FOLD_MAX_COUNT;
  { 折叠态文件字节帽（>1MiB 拒；桥层读前挡，这里解析二次防御） }
  kFoldMaxBytes = CODE888_FOLD_MAX_BYTES;
  { P2-156 拒绝文本叶常量唯一文本环（四件；TuiTryFoldIdsFromJson 四腿同词消费，门测同词钉住） }
  kFoldTooLargeText = 'fold json too large';
  kFoldParseErrorText = 'fold json parse error';
  kFoldRootNotObjectText = 'fold root not object';
  kFoldBadVersionText = 'fold bad version';

{ 序列化：折叠 Id 集 → ("v":1,"folds":[...])（空集 → folds:[]；跳过空串） }
function TuiFoldIdsToJson(const AIds: array of string): string;

{ 归一（读写共用的唯一口径）：跳空串 → 去重保首 → 上限 kFoldMaxCount
  截断保首。入参零解释（任意来源的键集/Id 集皆可），出参即盘上形状。
  线性扫描即可——折叠集小（项目数级），不引哈希。 }
function TuiFoldSetNormalize(const AIds: array of string): TuiFoldIdArray;

{ 反序列化：容错解析（见单元头）。返回 True = 合法 JSON 且根为对象；
  AIds 输出归一后的折叠集（缺失/非数组 folds → 空集）；AErr 描述拒绝原因。 }
function TuiTryFoldIdsFromJson(const AJson: string; out AIds: TuiFoldIdArray;
  out AErr: string): Boolean;

{ 左栏折叠态的落盘路径（纯串，单源）：<home>/tree/<workspaceKey>/fold.json。
  键为空 → 返回空串（调用方据此不落盘，无桶可写）。 }
function TreeFoldPersistPath(const AHome, AKey: string): string;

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

function TuiFoldSetNormalize(const AIds: array of string): TuiFoldIdArray;
var
  I, J, LK: Integer;
  LFound: Boolean;
begin
  Result := nil;
  LK := 0;
  for I := 0 to System.High(AIds) do
  begin
    if LK >= kFoldMaxCount then
      Break;
    if AIds[I] = '' then
      Continue;
    { 不用循环变量后值判定——for 结束后循环变量未定义（FPC），
      显式 found 标志才确定。 }
    LFound := False;
    for J := 0 to LK - 1 do
      if Result[J] = AIds[I] then
      begin
        LFound := True;
        Break;
      end;
    if LFound then
      Continue;
    System.SetLength(Result, LK + 1);
    Result[LK] := AIds[I];
    Inc(LK);
  end;
end;

function TreeFoldPersistPath(const AHome, AKey: string): string;
begin
  if (AHome = '') or (AKey = '') then
    Exit('');
  Result := FsPathJoin([AHome, 'tree', AKey, 'fold.json']);
end;

function TuiTryFoldIdsFromJson(const AJson: string; out AIds: TuiFoldIdArray;
  out AErr: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Folds, Elem, VVers: TJsonValue;
  LRaw: TuiFoldIdArray;
  I, LK: Integer;
begin
  AIds := nil;
  AErr := '';
  if System.Length(AJson) > kFoldMaxBytes then
  begin
    AErr := kFoldTooLargeText;
    Exit(False);
  end;
  Doc := JsonParse(AJson);
  if Doc.HasError then
  begin
    AErr := kFoldParseErrorText;
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    AErr := kFoldRootNotObjectText;
    Exit(False);
  end;
  { D-T2：v 显式分支——缺失视为 v1 兼容（旧文件照读）；存在且非 v1 即拒，
    空恢复全展开 + AErr 记因（调用方记 WARN，只记不弹）。 }
  if Root.ObjectHas('v') then
  begin
    VVers := Root.ObjectGet('v');
    if not VVers.IsInt or (Integer(VVers.AsInt) <> kFoldVersion) then
    begin
      AErr := kFoldBadVersionText;
      Exit(False);
    end;
  end;
  { folds 缺失 / 非数组 → 合法文件但无折叠（全展开语义） }
  if (not Root.ObjectHas('folds')) or (not Root.ObjectGet('folds').IsArray) then
    Exit(True);
  Folds := Root.ObjectGet('folds');
  { 只收集非空串，收集帽同为 kFoldMaxCount（归一后只会更少，故这里提前
    退出不改变结果，只是不给坏文件白跑）；去重/截断交归一单源。 }
  LK := 0;
  for I := 0 to Integer(Folds.ArrayLen) - 1 do
  begin
    if LK >= kFoldMaxCount then
      Break;
    Elem := Folds.ArrayGet(I);
    if not Elem.IsStr then
      Continue;
    if Elem.AsStr.ToString = '' then
      Continue;
    System.SetLength(LRaw, LK + 1);
    LRaw[LK] := Elem.AsStr.ToString;
    Inc(LK);
  end;
  AIds := TuiFoldSetNormalize(LRaw);
  Result := True;
end;

end.
