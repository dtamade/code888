unit code888.tui.settings;

{**
 * U4 — 设置注册表（feature 域纯单元，供 view/modal 消费）。
 * 同族 slash 注册表写法（T11）：重名拒绝，OrderedAll 按分类稳定顺序。
 * 既有 config 键行为零变，本单元只做注册/查询/文档联动计数。
 *}

{$mode objfpc}{$H+}

interface

type
  { 设置所有权三分（渲染归属，不做权限判定） }
  TSettingOwner = (soPager, soShell, soShared);

  { 设置分类（枚举序即 modal 渲染序，grok 同源） }
  TSettingCategory = (scAppearance, scMouse, scEditor, scAgent,
    scPrivacy, scModels, scSession, scAdvanced);

  { 设置元数据（Doc 为空即文档联动门红项） }
  TSettingDef = record
    Key: string;
    Doc: string;
    Owner: TSettingOwner;
    Category: TSettingCategory;
  end;
  TSettingDefArray = array of TSettingDef;

  { modal 展示行（纯文本，分类序；modal 渲染装配前由 HelpRows 单源供行） }
  TSettingsHelpRows = array of string;

  { 注册表：Entries 无内置初值（config 键行为零变，由调用方注册） }
  TSettingsRegistry = record
    Entries: TSettingDefArray;
  end;

function SettingsRegistryInit: TSettingsRegistry;
function SettingsRegister(var AReg: TSettingsRegistry;
  const ADef: TSettingDef): Boolean;
function SettingsUnregister(var AReg: TSettingsRegistry;
  const AKey: string): Boolean;
function SettingsLookup(const AReg: TSettingsRegistry;
  const AKey: string): Integer;
function SettingsOrderedAll(const AReg: TSettingsRegistry): TSettingDefArray;
function SettingsUndocumentedCount(const AReg: TSettingsRegistry): Integer;

{ 默认播种：注册全分类有文档默认（>=8 项，tui.* 点分键），返回表内总数；
  已存在键跳过，重复调用不翻倍。 }
function SettingsEnsureDefaults(var AReg: TSettingsRegistry): Integer;
{ 全局默认实例（record 值语义，launch 装配只调 Ensure，不直写表）。 }
function EnsureDefaultSettings: Integer;
function DefaultSettings: TSettingsRegistry;
{ 展示纯面：分类标题+Key+Doc 行文本（分类序，供 modal 消费）。 }
function SettingsHelpRows(const AReg: TSettingsRegistry): TSettingsHelpRows;

implementation

function SettingsRegistryInit: TSettingsRegistry;
begin
  Result.Entries := nil;
end;

function SettingsLookup(const AReg: TSettingsRegistry;
  const AKey: string): Integer;
var
  I: Integer;
begin
  for I := 0 to System.Length(AReg.Entries) - 1 do
    if AReg.Entries[I].Key = AKey then
      Exit(I);
  Result := -1;
end;

function SettingsRegister(var AReg: TSettingsRegistry;
  const ADef: TSettingDef): Boolean;
var
  L: Integer;
begin
  Result := False;
  if System.Length(ADef.Key) = 0 then
    Exit;
  if SettingsLookup(AReg, ADef.Key) >= 0 then
    Exit;
  L := System.Length(AReg.Entries);
  System.SetLength(AReg.Entries, L + 1);
  AReg.Entries[L] := ADef;
  Result := True;
end;

function SettingsUnregister(var AReg: TSettingsRegistry;
  const AKey: string): Boolean;
var
  J, I: Integer;
begin
  Result := False;
  J := SettingsLookup(AReg, AKey);
  if J < 0 then
    Exit;
  for I := J to System.Length(AReg.Entries) - 2 do
    AReg.Entries[I] := AReg.Entries[I + 1];
  System.SetLength(AReg.Entries, System.Length(AReg.Entries) - 1);
  Result := True;
end;

function SettingsOrderedAll(const AReg: TSettingsRegistry): TSettingDefArray;
var
  I, J: Integer;
  T: TSettingDef;

  function Less(const A, B: TSettingDef): Boolean;
  begin
    if Ord(A.Category) <> Ord(B.Category) then
      Exit(Ord(A.Category) < Ord(B.Category));
    Result := A.Key < B.Key;
  end;

begin
  Result := nil;
  System.SetLength(Result, System.Length(AReg.Entries));
  for I := 0 to System.Length(AReg.Entries) - 1 do
    Result[I] := AReg.Entries[I];
  { 插入排序保持稳定（Category,Key 双键，调用方渲染序单源） }
  for I := 1 to System.Length(Result) - 1 do
  begin
    T := Result[I];
    J := I - 1;
    while (J >= 0) and Less(T, Result[J]) do
    begin
      Result[J + 1] := Result[J];
      Dec(J);
    end;
    Result[J + 1] := T;
  end;
end;

function SettingsUndocumentedCount(const AReg: TSettingsRegistry): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to System.Length(AReg.Entries) - 1 do
    if AReg.Entries[I].Doc = '' then
      Inc(Result);
end;

const
  { 全分类默认目录（键按 tui.* 点分，Doc 一句话；数量与分类覆盖由门测锁定） }
  SETTINGS_DEFAULTS: array[0..8] of TSettingDef = (
    (Key: 'tui.theme'; Doc: '配色主题标识，为空则跟随终端。';
     Owner: soPager; Category: scAppearance),
    (Key: 'tui.animations'; Doc: '界面动画总开关，关则首帧即终态。';
     Owner: soPager; Category: scAppearance),
    (Key: 'tui.mouse'; Doc: '鼠标事件接管开关，含点击定位。';
     Owner: soShared; Category: scMouse),
    (Key: 'tui.scroll.step'; Doc: '滚轮单步行数，越界由渲染侧钳制。';
     Owner: soShared; Category: scMouse),
    (Key: 'tui.editor.vim'; Doc: 'vim 键位模式，只改输入映射。';
     Owner: soShell; Category: scEditor),
    (Key: 'tui.agent.autonomy'; Doc: '智能体自主执行档位，越高问得越少。';
     Owner: soShared; Category: scAgent),
    (Key: 'tui.privacy.telemetry'; Doc: '遥测上报开关，默认关，开需确认。';
     Owner: soShared; Category: scPrivacy),
    { T-23：此处原为 `tui.composer.model`（无消费者、与 `provider.model`
      双重来源）。模型选择已单源到 `provider.model`/`provider.effort`
      配置键 + `/model`/`--model`，本目录不再保留重复键。 }
    (Key: 'tui.session.autosave'; Doc: '会话自动落盘开关，关则仅手动持久化。';
     Owner: soShared; Category: scSession),
    (Key: 'tui.advanced.debug'; Doc: '调试日志开关，只追加文件不上屏。';
     Owner: soShared; Category: scAdvanced)
  );

var
  GSettingsDefaults: TSettingsRegistry;

function SettingsEnsureDefaults(var AReg: TSettingsRegistry): Integer;
var
  I: Integer;
begin
  for I := 0 to System.High(SETTINGS_DEFAULTS) do
    SettingsRegister(AReg, SETTINGS_DEFAULTS[I]);
  Result := System.Length(AReg.Entries);
end;

function EnsureDefaultSettings: Integer;
begin
  Result := SettingsEnsureDefaults(GSettingsDefaults);
end;

function DefaultSettings: TSettingsRegistry;
begin
  Result := GSettingsDefaults;
end;

function SettingsCategoryTitle(ACat: TSettingCategory): string;
begin
  case ACat of
    scAppearance: Result := '外观';
    scMouse: Result := '鼠标';
    scEditor: Result := '编辑器';
    scAgent: Result := '智能体';
    scPrivacy: Result := '隐私';
    scModels: Result := '模型';
    scSession: Result := '会话';
    scAdvanced: Result := '高级';
  end;
end;

function SettingsHelpRows(const AReg: TSettingsRegistry): TSettingsHelpRows;
var
  All: TSettingDefArray;
  I: Integer;
begin
  All := SettingsOrderedAll(AReg);
  Result := nil;
  System.SetLength(Result, System.Length(All));
  for I := 0 to System.Length(All) - 1 do
    Result[I] := '[' + SettingsCategoryTitle(All[I].Category) + '] ' +
      All[I].Key + ' - ' + All[I].Doc;
end;

end.
