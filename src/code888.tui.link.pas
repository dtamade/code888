unit code888.tui.link;

{**
 * @desc OSC 8 超链接检测（刀 21，锚 grok `render/osc8.rs`）。
 *
 * 渲染后扫描 buffer：检测三类链接——URL（scheme://）、绝对/~ 文件路径、
 * root 相对路径（存在性验证）。命中 cell 改写样式（下划线 + Theme.Link
 * 色）——样式差异驱动 diff 输出（链接出现/消失/变化 → cell 变化 → 重写），
 * 同时收集 TTuiLinkSpan 供 loop 设到 TTerminal，由输出层包裹 OSC 8。
 *
 * 与 grok 差异：grok 用 linkify crate + 正则 + 存在性 gate；本单元手写
 * 扫描（无字符串正则可用），相对路径要求「root 拼接存在」——与 grok
 * 「caller gate on file existing under cwd」同语义。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.tui.buffer,      { TBuffer, TTuiLinkSpan }
  nextpas.core.tui.cell,
  nextpas.core.tui.style,
  nextpas.core.tui.color,
  nextpas.core.tui.modifier,
  code888.tui.theme;

{ 扫描 buffer 检测 URL / 绝对路径 / ~ 路径 / root 相对路径 → 命中 cell
  改样式（下划线 + Link 色）+ 收集 span。ARoot <> '' 时未带前缀的相对路径
  以 root 为基准做存在性验证（存在才链接）；AHome <> '' 时 ~/ 展开为 home。
  返回 span 数（写入 ALinks；调用方保证容量 ≥ 行数 × 2）。
  span.Y 为 buffer 绝对行（Area.Y + 行）。 }
function TuiScanLinks(var ABuf: TBuffer; const ATheme: TTuiTheme;
  const ARoot, AHome: string; out ALinks: array of TTuiLinkSpan): Integer;

{ 刀 46：带 hover 的扫描（唯一实现）。AHoverRow/AHoverCol = buffer 绝对
  坐标（-1/-1 = 无 hover）：链接命中 hover 位置 → cell 加粗强调（保留下划线/
  Link 色）；未命中 → 剥粗 + 下划线（canonical idle）。scan 每帧全量重写
  所有链接 cell = 样式单写入者，hover 状态变化天然自愈（无滞留、无旧行
  记账——与刀 44 剥/加对称同哲学）。剥 mbBold 安全：渲染器不产 bold，
  按钮 hover 的 bold 在非链接 cell 上。 }
function TuiScanLinksHover(var ABuf: TBuffer; const ATheme: TTuiTheme;
  const ARoot, AHome: string; AHoverRow, AHoverCol: Integer;
  out ALinks: array of TTuiLinkSpan): Integer;

implementation

uses
  nextpas.core.fs;

function PathJoinRoot(const ARoot, ARel: string): string;
begin
  if ARoot = '' then
    Exit(ARel);
  if ARoot[Length(ARoot)] = '/' then
    Result := ARoot + ARel
  else
    Result := ARoot + '/' + ARel;
end;

{ 文件路径 → file:// URL：保留 `/ : @`（UrlEncode 会编 '/'，对 file://
  无效），其余非 unreserved 字符 %XX。 }
function FileUrl(const APath: string): string;
const
  HEX: array[0..15] of Char = '0123456789ABCDEF';
var
  I: Integer;
  LB: Byte;
begin
  Result := 'file://';
  for I := 1 to Length(APath) do
  begin
    LB := Ord(APath[I]);
    if ((LB >= Ord('a')) and (LB <= Ord('z'))) or
       ((LB >= Ord('A')) and (LB <= Ord('Z'))) or
       ((LB >= Ord('0')) and (LB <= Ord('9'))) or
       (APath[I] in ['-', '_', '.', '~', '/', ':', '@']) then
      Result := Result + APath[I]
    else
      Result := Result + '%' + HEX[LB shr 4] + HEX[LB and $F];
  end;
end;

function IsUrlScheme(const ARow: string; AStart: Integer): Boolean;
var
  I: Integer;
  LCh: Char;
begin
  Result := False;
  if (AStart <= 0) or (AStart > Length(ARow)) then
    Exit;
  LCh := ARow[AStart];
  if not (((LCh >= 'a') and (LCh <= 'z')) or
          ((LCh >= 'A') and (LCh <= 'Z'))) then
    Exit;
  I := AStart + 1;
  while (I <= Length(ARow)) and (ARow[I] in
    ['a'..'z', 'A'..'Z', '0'..'9', '+', '-', '.']) do
    Inc(I);
  Result := (I + 2 <= Length(ARow)) and (ARow[I] = ':') and
            (ARow[I + 1] = '/') and (ARow[I + 2] = '/');
end;

function IsTerminator(const ACh: Char): Boolean; inline;
begin
  Result := (ACh <= ' ') or (ACh in ['"', '''', '<', '>', '`', '|',
    '{', '}', '[', ']', '(', ')']);
end;

{ 从 AStart 扩展至终止符，再剥尾部标点（.,;:!? 与右括号）。
  返回结束位置（不含，1-based）。 }
function ScanToEnd(const ARow: string; AStart: Integer): Integer;
begin
  Result := AStart;
  while (Result <= Length(ARow)) and (not IsTerminator(ARow[Result])) do
    Inc(Result);
  while (Result - 1 > AStart) and (ARow[Result - 1] in
    ['.', ',', ';', ':', '!', '?', ')', ']', '}']) do
    Dec(Result);
end;

{ 路径候选 → 存在性验证 → 绝对路径。返回 True 且 AEndPos = 结束位置、 
  AAbs = 规范化绝对路径（存在才链接，防误报对齐 grok gate）。
  类别：绝对 '/...'、'~/...'（AHome 展开）、'./'/'../'、含 '/' 且
  最终段含 '.' 的裸相对（ARoot 拼接）。 }
function ScanFilePath(const ARow: string; AStart: Integer;
  const ARoot, AHome: string; out AEndPos: Integer;
  out AAbs: string): Boolean;
var
  J: Integer;
  LPath: string;
  LSlash: Integer;
  LTail: string;
  LI: Integer;
  LIsHome: Boolean;
  LIsDotRel: Boolean;
begin
  Result := False;
  AEndPos := AStart;
  AAbs := '';
  J := ScanToEnd(ARow, AStart);
  if J - AStart < 3 then
    Exit;
  LPath := Copy(ARow, AStart, J - AStart);
  while (Length(LPath) > 1) and (LPath[Length(LPath)] = '/') do
    Delete(LPath, Length(LPath), 1);
  if Length(LPath) < 2 then
    Exit;
  if Copy(LPath, 1, 2) = '//' then
    Exit;   { 协议前缀（URL 分支处理）}
  LIsHome := Copy(LPath, 1, 2) = '~/';
  LIsDotRel := (Copy(LPath, 1, 2) = './') or (Copy(LPath, 1, 3) = '../');
  if LIsHome then
  begin
    if AHome = '' then
      Exit;
    AAbs := AHome + Copy(LPath, 2, MaxInt);
  end
  else if LIsDotRel then
  begin
    if ARoot = '' then
      Exit;
    AAbs := PathJoinRoot(ARoot, LPath);
  end
  else if LPath[1] = '/' then
    AAbs := LPath
  else
  begin
    { 裸相对：含 '/' + 最终段含 '.'（类似文件）；"and/or"、"a/b" 不误链 }
    LSlash := 0;
    for LI := 1 to Length(LPath) do
      if LPath[LI] = '/' then
        LSlash := LI;
    if LSlash = 0 then
      Exit;
    LTail := Copy(LPath, LSlash + 1, MaxInt);
    if Pos('.', LTail) = 0 then
      Exit;
    if (LTail = '..') or (LTail = '.') then
      Exit;
    if ARoot = '' then
      Exit;
    AAbs := PathJoinRoot(ARoot, LPath);
  end;
  if not nextpas.core.fs.FileExists(AAbs) then
    Exit;
  AEndPos := J;
  Result := True;
end;

function TuiScanLinksHover(var ABuf: TBuffer; const ATheme: TTuiTheme;
  const ARoot, AHome: string; AHoverRow, AHoverCol: Integer;
  out ALinks: array of TTuiLinkSpan): Integer;
var
  LRow, LI, LN, LPos, LE: Integer;
  LW, LH: Integer;
  LAreaY, LY, LColStart, LColEnd: Word;
  LRowText: string;
  LColOf: array of Integer;      { 文本索引(0-based) → buffer 列 }
  LWidths: array of Byte;        { 文本索引 → cell 显示宽 }
  LCell: PCell;
  LUrl, LAbs: string;
  LSpan: TTuiLinkSpan;
  LWidth: Integer;
  LHover: Boolean;

  { 链接 cell 样式（URL/路径两分支共用）：hover 命中加粗强调，未命中剥粗。
    嵌套过程读外层 LPos/LE/LY/LColOf/LWidths/LHover（词法闭包）。 }
  procedure ApplyLinkStyle;
  var
    LI2: Integer;
  begin
    LHover := (AHoverRow = Integer(LSpan.Y)) and
      (AHoverCol >= Integer(LSpan.ColStart)) and
      (AHoverCol < Integer(LSpan.ColEnd));
    for LI2 := LPos - 1 to LE - 2 do
    begin
      LCell := ABuf.CellAt(LColOf[LI2], LY);
      if LCell <> nil then
      begin
        if ColorIsSet(ATheme.Link) then
          LCell^.Fg := ATheme.Link;
        if LHover then
          LCell^.Modifier := (LCell^.Modifier + [mbBold]) + [mbUnderlined]
        else
          LCell^.Modifier := (LCell^.Modifier - [mbBold]) + [mbUnderlined];
      end;
    end;
  end;

begin
  Result := 0;
  LW := Integer(ABuf.Area.Width);
  LH := Integer(ABuf.Area.Height);
  LAreaY := ABuf.Area.Y;
  if (LW <= 0) or (LH <= 0) then
    Exit;
  SetLength(LColOf, LW);
  SetLength(LWidths, LW);
  for LRow := 0 to LH - 1 do
  begin
    LY := LAreaY + Word(LRow);
    { 拼行文本 + 列映射（跳 Skip；宽字符 1 字符 2 列）。
      多字节 glyph（中文等）用单字节 '.' 占位——链接目标只可能是
      ASCII，占位保持「字符索引 = 列索引」对齐（列宽另行累加）。 }
    LRowText := '';
    LN := 0;
    for LI := 0 to LW - 1 do
    begin
      LCell := ABuf.CellAt(LI, LY);
      if (LCell = nil) or LCell^.Skip or (LCell^.Glyph.Len = 0) then
        Continue;
      if LN >= LW then
        Break;
      LColOf[LN] := LI;
      LWidths[LN] := LCell^.Width;
      if LCell^.Glyph.Len = 1 then
        LRowText := LRowText + Chr(LCell^.Glyph.Bytes[0])
      else
        LRowText := LRowText + '.';
      Inc(LN);
    end;
    if LN = 0 then
      Continue;

    LPos := 1;
    while LPos <= Length(LRowText) do
    begin
      { URL：scheme:// }
      if IsUrlScheme(LRowText, LPos) then
      begin
        LE := ScanToEnd(LRowText, LPos);
        if LE - LPos >= 4 then
        begin
          LUrl := Copy(LRowText, LPos, LE - LPos);
          LSpan := Default(TTuiLinkSpan);
          LSpan.Y := LY;
          LSpan.ColStart := Word(LColOf[LPos - 1]);
          LWidth := 0;
          for LI := LPos - 1 to LE - 2 do
            LWidth := LWidth + Integer(LWidths[LI]);
          LSpan.ColEnd := Word(Integer(LSpan.ColStart) + LWidth);
          LSpan.Url := LUrl;
          { 命中 cell 改样式（下划线 + Link 色；hover 命中加粗——刀 46）：
            驱动 diff 重写 }
          ApplyLinkStyle;
          if Result < Length(ALinks) then
          begin
            ALinks[Result] := LSpan;
            Inc(Result);
          end;
        end;
        LPos := LE;
        Continue;
      end;

      { 路径候选：/ ~ . 开头，或中间含 '/'（裸相对）}
      if (LRowText[LPos] = '/') or (LRowText[LPos] = '~') or
         (Copy(LRowText, LPos, 2) = './') or
         (Copy(LRowText, LPos, 3) = '../') or
         ((LRowText[LPos] <> '.') and (Pos('/', LRowText, LPos) > LPos)) then
      begin
        if ScanFilePath(LRowText, LPos, ARoot, AHome, LE, LAbs) then
        begin
          LSpan := Default(TTuiLinkSpan);
          LSpan.Y := LY;
          LSpan.ColStart := Word(LColOf[LPos - 1]);
          LWidth := 0;
          for LI := LPos - 1 to LE - 2 do
            LWidth := LWidth + Integer(LWidths[LI]);
          LSpan.ColEnd := Word(Integer(LSpan.ColStart) + LWidth);
          LSpan.Url := FileUrl(LAbs);
          ApplyLinkStyle;
          if Result < Length(ALinks) then
          begin
            ALinks[Result] := LSpan;
            Inc(Result);
          end;
        end;
        if LE > LPos then
          LPos := LE
        else
          Inc(LPos);
        Continue;
      end;

      Inc(LPos);
    end;
  end;
end;

{ 兼容包装（刀 21 既有签名；无 hover = 全部 idle 样式）——14 处测试调用
  零改动。 }
function TuiScanLinks(var ABuf: TBuffer; const ATheme: TTuiTheme;
  const ARoot, AHome: string; out ALinks: array of TTuiLinkSpan): Integer;
begin
  Result := TuiScanLinksHover(ABuf, ATheme, ARoot, AHome, -1, -1, ALinks);
end;

end.