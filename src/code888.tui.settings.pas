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

  { 设置元数据（Doc 为空即文档联动门红项）。
    T-34：Value/HasValue 承载**启动时从 config 解析出的真实生效值**——
    面板只做只读展示（诚实化决策：接线键显示实际值，撤下键不注册），
    无第三种「静态文案假装可配」状态。 }
  TSettingDef = record
    Key: string;
    Doc: string;
    Owner: TSettingOwner;
    Category: TSettingCategory;
    Value: string;
    HasValue: Boolean;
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
{ T-34：写单个键的**真实生效值**（启动装配一次；键不在册返回 False）。
  面板只读，值来自 config 解析终值，不在渲染期二次读盘/读配置。 }
function SettingsSetEffective(var AReg: TSettingsRegistry;
  const AKey, AValue: string): Boolean;
{ T-34：全局默认实例的生效值写点（launch 装配用；未播种时键不在册即 False）。 }
function SettingsSetGlobalEffective(const AKey, AValue: string): Boolean;

{ 默认播种：注册全分类有文档默认（tui.* 点分键），返回表内总数；
  已存在键跳过，重复调用不翻倍。T-34 后只保留**有消费者**的键
  （theme/animations/reduced_motion/mouse/scroll.step）；无消费者的 5 键已撤下。 }
function SettingsEnsureDefaults(var AReg: TSettingsRegistry): Integer;
function EnsureDefaultSettings: Integer;
function DefaultSettings: TSettingsRegistry;
{ 展示纯面：分类标题+Key+Doc 行文本（分类序，供 modal 消费）；
  HasValue 的行在键名后追加「 = 值」——面板承诺 = 配置实际值；
  值放行首区是因为 modal 行按视口宽度截断。 }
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

function SettingsSetEffective(var AReg: TSettingsRegistry;
  const AKey, AValue: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  I := SettingsLookup(AReg, AKey);
  if I < 0 then
    Exit;
  AReg.Entries[I].Value := AValue;
  AReg.Entries[I].HasValue := True;
  Result := True;
end;

const
  { T-34 决策表终态：**只有两种去向**——
    接线（进 config schema/env + 真实消费者 + 面板显示生效值）：
      tui.theme（launch 主题解析）、tui.animations（初始态）、
      tui.reduced_motion（P2-170：launch 注入 motion 全局开关）、
      tui.mouse（终端鼠标模式 + 事件门）、tui.scroll.step（滚轮步长）；
      E4 追加 tui.editor.* 十六键（编辑页渲染/编辑态机/tab 宽单源）。
    撤下（无消费者/无实现，连展示一起删）：tui.editor.vim（无 Vim 实现）、
    tui.agent.autonomy（自主档位从未立项，真实面是 permission.profile）、
    tui.privacy.telemetry（本仓不做外发遥测，scope-rulings §2）、
    tui.session.autosave（会话恒落盘，无开关）、
    tui.advanced.debug（无调试日志开关）。
    每条接线键的生效值由 launch 在 `EnsureDefaultSettings` 后经
    SettingsSetEffective 写入，面板据此显示实际值。 }
  SETTINGS_DEFAULTS: array[0..20] of TSettingDef = (
    (Key: 'tui.theme'; Doc: '配色主题（grok-night/obsidian/atelier/catppuccin-mocha/tokyo-night）。';
     Owner: soPager; Category: scAppearance),
    (Key: 'tui.animations'; Doc: '界面动画总开关，关则首帧即终态。';
     Owner: soPager; Category: scAppearance),
    (Key: 'tui.reduced_motion'; Doc: '减少动态效果（开 = spinner 静态、动画门关闭）。';
     Owner: soPager; Category: scAppearance),
    (Key: 'tui.mouse'; Doc: '鼠标事件接管开关，含点击定位。';
     Owner: soShared; Category: scMouse),
    (Key: 'tui.scroll.step'; Doc: '滚轮单步行数（1..100），越界由装配侧钳制。';
     Owner: soShared; Category: scMouse),
    { E4 编辑器可定制层：十六键全部有真实消费者（编辑页渲染/编辑态机/
      运行期 tab 宽单源），生效值由 launch 装配时写入。 }
    (Key: 'tui.editor.line_numbers'; Doc: '编辑页行号（开/关）。';
     Owner: soPager; Category: scEditor),
    (Key: 'tui.editor.sign_column'; Doc: '变更标记列（开/关）。';
     Owner: soPager; Category: scEditor),
    (Key: 'tui.editor.gutter_pad'; Doc: '行号块与正文间空白列（0..8，缺省 1）。';
     Owner: soPager; Category: scEditor),
    (Key: 'tui.editor.tab_width'; Doc: 'tab 显示宽（1..16，缺省 4；编辑器与 scrollback 同源）。';
     Owner: soShared; Category: scEditor),
    (Key: 'tui.editor.cursorline'; Doc: '当前行底色 tint（开/关）。';
     Owner: soPager; Category: scEditor),
    (Key: 'tui.editor.colorcolumn'; Doc: '第 N 列底色提示（1-based，0 = 关）。';
     Owner: soPager; Category: scEditor),
    (Key: 'tui.editor.eol_marks'; Doc: '行尾 ↵ 标记（开/关，缺省关）。';
     Owner: soPager; Category: scEditor),
    (Key: 'tui.editor.wrap'; Doc: '软换行（开/关，缺省开）。';
     Owner: soShared; Category: scEditor),
    (Key: 'tui.editor.scrolloff'; Doc: '光标距视口边最少保留行（0..100，缺省 0）。';
     Owner: soShared; Category: scEditor),
    (Key: 'tui.editor.highlight_max_lines'; Doc: '高亮行帽下调值（0 = core 硬顶 10000）。';
     Owner: soShared; Category: scEditor),
    (Key: 'tui.editor.color.gutter'; Doc: 'gutter 行号前景色（#rrggbb，空 = 主题）。';
     Owner: soPager; Category: scEditor),
    (Key: 'tui.editor.color.gutter_current'; Doc: '当前行行号前景色（#rrggbb，空 = 主题）。';
     Owner: soPager; Category: scEditor),
    (Key: 'tui.editor.color.cursorline'; Doc: '当前行底色（#rrggbb，空 = 主题）。';
     Owner: soPager; Category: scEditor),
    (Key: 'tui.editor.color.colorcolumn'; Doc: 'colorcolumn 底色（#rrggbb，空 = 主题）。';
     Owner: soPager; Category: scEditor),
    (Key: 'tui.editor.color.eol'; Doc: '行尾标记前景色（#rrggbb，空 = 主题）。';
     Owner: soPager; Category: scEditor),
    (Key: 'tui.editor.color.sign'; Doc: '变更标记前景色（#rrggbb，空 = 主题）。';
     Owner: soPager; Category: scEditor)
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

function SettingsSetGlobalEffective(const AKey, AValue: string): Boolean;
begin
  Result := SettingsSetEffective(GSettingsDefaults, AKey, AValue);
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
  LRow: string;
begin
  All := SettingsOrderedAll(AReg);
  Result := nil;
  System.SetLength(Result, System.Length(All));
  for I := 0 to System.Length(All) - 1 do
  begin
    { 生效值紧跟键名（行首区）：面板行会被视口宽度截断，值放行尾等于看不见。 }
    if All[I].HasValue then
      LRow := '[' + SettingsCategoryTitle(All[I].Category) + '] ' +
        All[I].Key + ' = ' + All[I].Value + ' - ' + All[I].Doc
    else
      LRow := '[' + SettingsCategoryTitle(All[I].Category) + '] ' +
        All[I].Key + ' - ' + All[I].Doc;
    Result[I] := LRow;
  end;
end;

end.
