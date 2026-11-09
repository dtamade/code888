unit code888.tui.editor.options;
{**
 * M13 tui E4：编辑器可定制层解析终值（feature 域纯单元，零 I/O 零线程）。
 *
 * 单源纪律：
 *   - 默认值只在本单元 `EditorOptionsDefault` 定义一次，且逐字段等于 E3 现状
 *     （行号/符号列/当前行开，gutter pad=1，tab=4，wrap 开，其余关）——
 *     「无配置启动」与「配置只写别的键启动」渲染逐字节等价。
 *   - 边界钳制只在本单元 `EditorOptionsNormalize` 一处；launch 只做 config
 *     读取与颜色串解析，渲染面不再二次判值。
 *   - 颜色串走 `nextpas.core.tui.color.TryParseHexColor` 单源，接受
 *     `#rrggbb` / `#rgb` / `rrggbb`（三种写法同值）；空串 = 沿主题
 *     （无覆写），坏值 = 沿主题并由 launch 记 Problem。
 *
 * 归属：config/launch（装配）→ TuiSession.ApplyEditorOptions →
 * TEditorPageCtl.SetOptions（渲染消费）；TEditorFile 只消费 scrolloff /
 * highlight_max_lines 两个编辑态参数。扩展方式：新增键时先加字段 + 默认值
 * + 钳制，再在 launch 读取、页面消费、CONTRACT §50 登记。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.tui.color,
  code888.tui.selection;

const
  { gutter_pad：行号块与正文之间的空白列（0..8）。符号列画在 pad 末列；
    pad=0 且符号列开时单独加 1 列，避免符号压住行号。 }
  kEditorGutterPadMin = 0;
  kEditorGutterPadMax = 8;
  { tab 显示宽（1..16）：全应用单源（编辑器 + scrollback 同一显示宽）；
    边界常量归 selection 宽度口径单源。 }
  kEditorTabWidthMin = kTuiTabWidthMin;
  kEditorTabWidthMax = kTuiTabWidthMax;
  { colorcolumn：1-based 文件显示列；0 = 关。 }
  kEditorColorColumnMax = 1000;
  { scrolloff：光标距视口上下缘最少保留行；0 = 现状（贴边）。 }
  kEditorScrollOffMax = 100;
  { highlight_max_lines：只能**下调** core 硬顶（CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES
    = 10000）；0 = 沿 core 硬顶。 }
  kEditorHighlightMaxLinesMax = 10000;
  { R998：运行时外观开关命令名（命令面板 / loop 分派共用同一批字面量，
    放 interface 供两层引用，避免字符串漂移）。 }
  kEditorCmdToggleEol = '/editor.toggleEolMarks';
  kEditorCmdToggleCursorLine = '/editor.toggleCursorLine';
  kEditorCmdToggleLineNumbers = '/editor.toggleLineNumbers';
  kEditorCmdCycleColorColumn = '/editor.cycleColorColumn';

type
  { 编辑器解析终值（字段恒有效，不依赖「空 = 兜底」分支）。颜色覆写用
    Has* 双字段：False = 沿主题；True = 用给定 TColor。 }
  TTuiEditorOptions = record
    LineNumbers: Boolean;
    SignColumn: Boolean;
    GutterPad: Integer;
    TabWidth: Integer;
    CursorLine: Boolean;
    ColorColumn: Integer;
    EolMarks: Boolean;
    Wrap: Boolean;
    ScrollOff: Integer;
    HighlightMaxLines: Integer;
    GutterFg: TColor;
    HasGutterFg: Boolean;
    GutterCurrentFg: TColor;
    HasGutterCurrentFg: Boolean;
    CursorLineBg: TColor;
    HasCursorLineBg: Boolean;
    ColorColumnBg: TColor;
    HasColorColumnBg: Boolean;
    EolFg: TColor;
    HasEolFg: Boolean;
    SignFg: TColor;
    HasSignFg: Boolean;
  end;

{ 默认 = E3 现状（逐字段）。 }
function EditorOptionsDefault: TTuiEditorOptions;

{ 边界钳制（唯一实现）：越界/非正值按声明区间收口。颜色 Has 位不在此校验
  （解析期已裁决）。 }
procedure EditorOptionsNormalize(var AOpts: TTuiEditorOptions);

{ 单个钳制原语（launch 与门测共用；非法值落到最近边界）。 }
function EditorOptionClampInt(AValue: Int64; AMin, AMax,
  ADefault: Integer): Integer;

{ 颜色串解析（唯一实现）：
  ''        → AHas=False, Result=True（沿主题，不是坏值）
  #rrggbb   → AColor 有效, AHas=True, Result=True
  其他      → AHas=False, Result=False（调用方记 Problem 并沿主题） }
function EditorOptionColorParse(const AText: string; out AColor: TColor;
  out AHas: Boolean): Boolean;

implementation

uses
  nextpas.core.text,
  nextpas.core.tui.base;

function EditorOptionsDefault: TTuiEditorOptions;
begin
  Result.LineNumbers := True;
  Result.SignColumn := True;
  Result.GutterPad := 1;
  Result.TabWidth := 4;
  Result.CursorLine := True;
  Result.ColorColumn := 0;
  Result.EolMarks := False;
  Result.Wrap := True;
  Result.ScrollOff := 0;
  Result.HighlightMaxLines := 0;
  Result.GutterFg := UnsetColor;
  Result.HasGutterFg := False;
  Result.GutterCurrentFg := UnsetColor;
  Result.HasGutterCurrentFg := False;
  Result.CursorLineBg := UnsetColor;
  Result.HasCursorLineBg := False;
  Result.ColorColumnBg := UnsetColor;
  Result.HasColorColumnBg := False;
  Result.EolFg := UnsetColor;
  Result.HasEolFg := False;
  Result.SignFg := UnsetColor;
  Result.HasSignFg := False;
end;

function EditorOptionClampInt(AValue: Int64; AMin, AMax,
  ADefault: Integer): Integer;
begin
  if AValue < AMin then
    Result := AMin
  else if AValue > AMax then
    Result := AMax
  else
    Result := Integer(AValue);
  if (Result < AMin) or (Result > AMax) then
    Result := ADefault;
end;

procedure EditorOptionsNormalize(var AOpts: TTuiEditorOptions);
begin
  AOpts.GutterPad := EditorOptionClampInt(AOpts.GutterPad,
    kEditorGutterPadMin, kEditorGutterPadMax, 1);
  AOpts.TabWidth := EditorOptionClampInt(AOpts.TabWidth,
    kEditorTabWidthMin, kEditorTabWidthMax, 4);
  AOpts.ColorColumn := EditorOptionClampInt(AOpts.ColorColumn, 0,
    kEditorColorColumnMax, 0);
  AOpts.ScrollOff := EditorOptionClampInt(AOpts.ScrollOff, 0,
    kEditorScrollOffMax, 0);
  AOpts.HighlightMaxLines := EditorOptionClampInt(AOpts.HighlightMaxLines, 0,
    kEditorHighlightMaxLinesMax, 0);
end;

function EditorOptionColorParse(const AText: string; out AColor: TColor;
  out AHas: Boolean): Boolean;
var
  LText: string;
begin
  AColor := UnsetColor;
  AHas := False;
  LText := Trim(AText);
  if LText = '' then
    Exit(True);
  Result := TryParseHexColor(AnsiString(LText), AColor);
  AHas := Result;
end;

end.
