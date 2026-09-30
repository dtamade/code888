unit code888.tui.mermaid.render;

{**
 * K4.1 mermaid render 簇——class/er/state/sequence/pie 解析 + 序列布局 + 主入口。
 * 逐字搬移自 code888.tui.mermaid，零逻辑改动。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.text.width,
  code888.version,
  code888.tui.mermaid.model,
  code888.tui.mermaid.canvas,
  code888.tui.mermaid.layout,
  code888.tui.mermaid.draw,
  code888.tui.mermaid.graph;

procedure ParseClass(const ASrc: string; out G: TMermaidGraph);
procedure ParseEr(const ASrc: string; out G: TMermaidGraph);
function StripStateId(const S: string): string;
procedure ParseState(const ASrc: string; out G: TMermaidGraph);
function SeqParticipant(var Q: TMermaidSequence; const AId: string;
  const ALabel: string): Integer;
procedure ParseSequence(const ASrc: string; out Q: TMermaidSequence);
function LayoutSequence(const Q: TMermaidSequence; var C: TCanvas): Boolean;
function ParsePie(const ASrc: string; out P: TMermaidPie): Boolean;
function FormatPieRow(const ACap: string; AWidth: Integer; const ABar, APct: string;
  AShowData: Boolean; AValue: Double): string;
function BuildPieRows(const P: TMermaidPie; out ARows: TStringArray): Boolean;
function TuiMermaidRender(const ASrc: string): TMermaidArt;
{ T12 三重封顶（单源 CODE888_TUI_MERMAID_MAX_COLS/ROWS/PIXELS；同步渲染
  裁决见 tui CONTRACT T12，worker 线程/子进程书面 defer）：
  超限 fail-closed（渲染入口 TooWide 落源），只增上限钳制，不换既有语义。 }
function TuiMermaidLimitsOk(ACols, ARows: Integer): Boolean;
function TuiMermaidRowsLimitsOk(const ARows: array of string): Boolean;

implementation

{ 泛型 `~T~` → `<T>`（mermaid class 泛型；只处理第一对） }
function GenericOf(const S: string): string;
var
  I, J: Integer;
begin
  I := System.Pos('~', S);
  if I = 0 then
    Exit(S);
  J := System.Pos('~', System.Copy(S, I + 1, System.Length(S) - I));
  if J = 0 then
    Exit(S);
  Result := System.Copy(S, 1, I - 1) + '<' +
    System.Copy(S, I + 1, J - 1) + '>' +
    System.Copy(S, I + J + 1, System.Length(S) - I - J);
end;

{ 类注解提取：`<<ann>>` / `«ann»`（从名称串中剔出；AAnn=注解文本） }
procedure ExtractAnn(var AName: string; out AAnn: string);
var
  I, J: Integer;
  LO: string;
  LSkip: Integer;
begin
  AAnn := '';
  I := System.Pos('<<', AName);
  LO := '>>';
  LSkip := 2;
  if I = 0 then
  begin
    I := System.Pos('«', AName);
    LO := '»';
    LSkip := 1;
  end;
  if I = 0 then
    Exit;
  { J 相对 (I+1) 起；<<x>> 跳过双楔，«x» 跳过单引号 }
  J := System.Pos(LO, System.Copy(AName, I + 1,
    System.Length(AName) - I));
  if (J = 0) or (J < LSkip) then
    Exit;
  AAnn := TrimStr(System.Copy(AName, I + LSkip, J - LSkip));
  AName := TrimStr(System.Copy(AName, 1, I - 1) +
    System.Copy(AName, I + J + LSkip,
      System.Length(AName) - I - J - LSkip + 1));
end;

{ class 关系操作符（锚 grok CLASS_OPS 14 个）：<|-- --|> <|.. ..|> *--
  --* o-- --o <-- --> <.. ..> -- ..。返回 op 字符区间 + 两端头 + 线型。 }
function FindClassOp(const S: string; out AOpFrom, AOpTo: Integer;
  out AHeadF, AHeadT: TMermaidHead; out AKind: TMermaidLineKind): Boolean;
var
  I: Integer;
begin
  Result := False;
  I := 1;
  while I <= System.Length(S) do
  begin
    case S[I] of
      '<':
        if (I + 3 <= System.Length(S)) and (S[I + 1] = '|') and
          (S[I + 2] = '-') and (S[I + 3] = '-') then
        begin
          AOpFrom := I; AOpTo := I + 3;
          AHeadF := mhTriangle; AHeadT := mhNone; AKind := mlSolid;
          Exit(True);
        end
        else if (I + 3 <= System.Length(S)) and (S[I + 1] = '|') and
          (S[I + 2] = '.') and (S[I + 3] = '.') then
        begin
          AOpFrom := I; AOpTo := I + 3;
          AHeadF := mhTriangle; AHeadT := mhNone; AKind := mlDotted;
          Exit(True);
        end
        else if (I + 2 <= System.Length(S)) and (S[I + 1] = '-') and
          (S[I + 2] = '-') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhArrow; AHeadT := mhNone; AKind := mlSolid;
          Exit(True);
        end
        else if (I + 2 <= System.Length(S)) and (S[I + 1] = '.') and
          (S[I + 2] = '.') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhArrow; AHeadT := mhNone; AKind := mlDotted;
          Exit(True);
        end;
      '-':
        if (I + 3 <= System.Length(S)) and (S[I + 1] = '-') and
          (S[I + 2] = '|') and (S[I + 3] = '>') then
        begin
          AOpFrom := I; AOpTo := I + 3;
          AHeadF := mhNone; AHeadT := mhTriangle; AKind := mlSolid;
          Exit(True);
        end
        else if (I + 3 <= System.Length(S)) and (S[I + 1] = '-') and
          (S[I + 2] = '*') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhNone; AHeadT := mhDiamondFill; AKind := mlSolid;
          Exit(True);
        end
        else if (I + 3 <= System.Length(S)) and (S[I + 1] = '-') and
          (S[I + 2] = 'o') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhNone; AHeadT := mhDiamondOpen; AKind := mlSolid;
          Exit(True);
        end
        else if (I + 2 <= System.Length(S)) and (S[I + 1] = '-') and
          (S[I + 2] = '>') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhNone; AHeadT := mhArrow; AKind := mlSolid;
          Exit(True);
        end
        else if (I + 1 <= System.Length(S)) and (S[I + 1] = '-') then
        begin
          AOpFrom := I; AOpTo := I + 1;
          AHeadF := mhNone; AHeadT := mhNone; AKind := mlSolid;
          Exit(True);
        end;
      '*':
        if (I + 2 <= System.Length(S)) and (S[I + 1] = '-') and
          (S[I + 2] = '-') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhDiamondFill; AHeadT := mhNone; AKind := mlSolid;
          Exit(True);
        end;
      'o':
        if (I + 2 <= System.Length(S)) and (S[I + 1] = '-') and
          (S[I + 2] = '-') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhDiamondOpen; AHeadT := mhNone; AKind := mlSolid;
          Exit(True);
        end;
      '.':
        if (I + 3 <= System.Length(S)) and (S[I + 1] = '.') and
          (S[I + 2] = '|') and (S[I + 3] = '>') then
        begin
          AOpFrom := I; AOpTo := I + 3;
          AHeadF := mhNone; AHeadT := mhTriangle; AKind := mlDotted;
          Exit(True);
        end
        else if (I + 2 <= System.Length(S)) and (S[I + 1] = '.') and
          (S[I + 2] = '>') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhNone; AHeadT := mhArrow; AKind := mlDotted;
          Exit(True);
        end
        else if (I + 1 <= System.Length(S)) and (S[I + 1] = '.') then
        begin
          AOpFrom := I; AOpTo := I + 1;
          AHeadF := mhNone; AHeadT := mhNone; AKind := mlDotted;
          Exit(True);
        end;
    end;
    Inc(I);
  end;
end;

{ 引号基数去壳：`"1"` / `"*" Order` / `Customer "1"` → 剥离引号段，
  返回基数，S 为剩余 id（空则无效）。 }
function QuotedCardOf(var S: string): string;
var
  I: Integer;
begin
  Result := '';
  S := TrimStr(S);
  if System.Length(S) = 0 then
    Exit;
  { 首部引号段：`"x" rest` }
  if S[1] = '"' then
  begin
    I := System.Pos('"', System.Copy(S, 2, System.Length(S) - 1));
    if I > 0 then
    begin
      Result := System.Copy(S, 2, I - 1);
      S := TrimStr(System.Copy(S, I + 2, System.Length(S) - I - 1));
      Exit;
    end;
  end;
  { 尾部引号段：`rest "x"` }
  if S[System.Length(S)] = '"' then
  begin
    I := System.Length(S) - 1;
    while (I >= 1) and (S[I] <> '"') do
      Dec(I);
    if I >= 1 then
    begin
      Result := System.Copy(S, I + 1, System.Length(S) - I - 1);
      S := TrimStr(System.Copy(S, 1, I - 1));
    end;
  end;
end;

{ er 卡度符号 → 标签（Crow's foot：双竖 一 / o竖、竖o 零或一 /
  括竖、竖括、竖左花 一或多 / o左花、左花o 零或多；左右镜像同表） }
function ErCardOf(const ASym: string): string;
begin
  if ASym = '||' then
    Result := '1'
  else if (ASym = 'o|') or (ASym = '|o') then
    Result := '0..1'
  else if (ASym = '}|') or (ASym = '|}') or (ASym = '|{') then
    Result := '1..*'
  else if (ASym = 'o{') or (ASym = '{o') then
    Result := '0..*'
  else
    Result := '';
end;

{ 卡度/关系标签合成：非空段空格 join（锚 grok parse_class/parse_er
  `[card_from, rel_label, card_to].join(" ")`——卡度不单独画，并入边标签） }
function CardLabel(const A: array of string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to System.Length(A) - 1 do
    if A[I] <> '' then
    begin
      if Result <> '' then
        Result := Result + ' ';
      Result := Result + A[I];
    end;
end;

{ er 关系操作符扫描：`--`（实）或 `..`（虚）居中，两端各 2 字符卡度符号。
  返回 op 位置、两侧卡度符号、线型。 }
function FindErOp(const S: string; out AOpPos: Integer;
  out AFromSym, AToSym: string; out AKind: TMermaidLineKind): Boolean;
var
  L1, L2: Integer;
begin
  L1 := System.Pos('--', S);
  L2 := System.Pos('..', S);
  if (L1 = 0) then
    L1 := L2
  else if (L2 > 0) and (L2 < L1) then
    L1 := L2;
  { 需两端各 ≥2 字符：op 起点 ≥ 3 且 op 起点 + 4 ≤ 长度 }
  if (L1 < 3) or (L1 + 4 > System.Length(S)) then
    Exit(False);
  AOpPos := L1;
  AFromSym := System.Copy(S, L1 - 2, 2);
  AToSym := System.Copy(S, L1 + 2, 2);
  if System.Copy(S, L1, 2) = '--' then
    AKind := mlSolid
  else
    AKind := mlDotted;
  Result := True;
end;

{ er 实体名解析：id / id["显示名"] → id；AName=显示名，无别名 → 空
  （调用方回退 Caption=Id）。 }
function ErEntity(const S: string; out AName: string): string;
var
  LBr, LBr2: Integer;
  LMid: string;
begin
  Result := TrimStr(S);
  LBr := System.Pos('[', Result);
  if LBr = 0 then
  begin
    AName := '';
    Exit;
  end;
  LBr2 := System.Pos(']', System.Copy(Result, LBr + 1,
    System.Length(Result) - LBr));
  if LBr2 = 0 then
  begin
    AName := '';
    Exit;
  end;
  LMid := System.Copy(Result, LBr + 1, LBr2 - 1);
  AName := TrimStr(LMid);
  if (System.Length(AName) >= 2) and (AName[1] = '"') and
    (AName[System.Length(AName)] = '"') then
    AName := DecodeEntities(System.Copy(AName, 2,
      System.Length(AName) - 2));
  Result := TrimStr(System.Copy(Result, 1, LBr - 1));
end;

{ class 成员入区格：块式按 方法→区格2 / 属性→区格1；非块式 → 区格1 }
procedure ClassMember(var G: TMermaidGraph; ANode: Integer;
  const AMember: string; ABlock: Boolean);
var
  LCham: Integer;
begin
  LCham := 1;
  if ABlock and
    ((System.Pos('(', AMember) > 0) or (System.Pos(')', AMember) > 0)) then
    LCham := 2;
  if System.Length(G.Nodes[ANode].Chambers) < LCham + 1 then
    System.SetLength(G.Nodes[ANode].Chambers, LCham + 1);
  System.SetLength(G.Nodes[ANode].Chambers[LCham],
    System.Length(G.Nodes[ANode].Chambers[LCham]) + 1);
  G.Nodes[ANode].Chambers[LCham][
    High(G.Nodes[ANode].Chambers[LCham])] := AMember;
end;

{ classDiagram-v2 解析（锚 grok parse_class 子集）：类块 / «ann» /
  `A : member` / CLASS_OPS 14 关系 / 泛型 ~T~ / 基数引号 / direction。 }
procedure ParseClass(const ASrc: string; out G: TMermaidGraph);
var
  LLines: array of string;
  LI, LColon, LOp1, LOp2: Integer;
  LST, LKW, LRest, LName, LMember: string;
  LAnn: string;
  LHeadF, LHeadT: TMermaidHead;
  LKind: TMermaidLineKind;
  LFromS, LToS: string;
  LCardF, LCardT: string;
  LCur: Integer;
  LN: Integer;
  LSubTmp: string;
  LDirW: string;
begin
  G := Default(TMermaidGraph);
  G.Dir := mdLR;   { classDiagram 默认横向（锚 mermaid 官方） }
  LCur := -1;      { -1 = 块外 }
  { 分行 }
  LLines := SplitSrcLines(ASrc);
  for LI := 0 to System.Length(LLines) - 1 do
  begin
    LST := StripComment(TrimStr(LLines[LI]));
    if LST = '' then Continue;
    LKW := LowerStr(FirstWord(LST, LRest));
    { 首行图型声明 / title 跳过；首行/语句 direction 设方向 }
    if (LKW = 'classdiagram') or (LKW = 'classdiagram-v2') or
      (LKW = 'title') or (LKW = 'direction') then
    begin
      LDirW := LowerStr(FirstWord(LRest, LSubTmp));
      if LDirW = 'lr' then
        G.Dir := mdLR
      else if LDirW = 'rl' then
        G.Dir := mdRL
      else if LDirW = 'bt' then
        G.Dir := mdBT
      else if (LDirW = 'tb') or (LDirW = 'td') then
        G.Dir := mdTD;
      Continue;
    end;
    if (LKW = 'classDef') or (LKW = 'style') or (LKW = 'click') then
      Continue;
    if LKW = 'class' then
    begin
      LST := LRest;   { 去 `class ` 前缀（class X 开块 / 声明） }
      if LST = '' then Continue;
      LKW := FirstWord(LST, LRest);
    end;
    { 块内成员行 }
    if LCur >= 0 then
    begin
      if LST = '}' then
      begin
        LCur := -1;
        Continue;
      end;
      ClassMember(G, LCur, DecodeEntities(LST), True);
      Continue;
    end;
    { 开块：行尾左花括 }
    if LST[System.Length(LST)] = '{' then
    begin
      LName := TrimStr(System.Copy(LST, 1, System.Length(LST) - 1));
      ExtractAnn(LName, LAnn);
      if LName = '' then Continue;
      LN := NodeIndex(G, LName, -1);
      G.Nodes[LN].Shape := msCompartment;
      G.Nodes[LN].Caption := GenericOf(LName);
      if LAnn <> '' then
        G.Nodes[LN].Caption := G.Nodes[LN].Caption + ' «' + LAnn + '»';
      System.SetLength(G.Nodes[LN].Chambers, 1);
      G.Nodes[LN].Chambers[0] := WrapCaption(G.Nodes[LN].Caption);
      LCur := LN;
      Continue;
    end;
    if LST = '}' then Continue;
    { 成员行：`A : member` }
    LColon := System.Pos(':', LST);
    if LColon > 0 then
    begin
      LName := TrimStr(System.Copy(LST, 1, LColon - 1));
      LMember := TrimStr(System.Copy(LST, LColon + 1,
        System.Length(LST) - LColon));
      if LName = '' then Continue;
      ExtractAnn(LName, LAnn);
      if LMember <> '' then
        ExtractAnn(LMember, LAnn);   { `A : <<interface>>` 注解后移 }
      LN := NodeIndex(G, LName, -1);
      G.Nodes[LN].Shape := msCompartment;
      { 未自定义标题才重设（保留类块/既有注解标题） }
      if G.Nodes[LN].Caption = G.Nodes[LN].Id then
        G.Nodes[LN].Caption := GenericOf(LName);
      if LAnn <> '' then
        G.Nodes[LN].Caption := G.Nodes[LN].Caption + ' «' + LAnn + '»';
      { 保留既有区格（块式成员不被清掉） }
      if System.Length(G.Nodes[LN].Chambers) = 0 then
      begin
        System.SetLength(G.Nodes[LN].Chambers, 1);
      end;
      G.Nodes[LN].Chambers[0] := WrapCaption(G.Nodes[LN].Caption);
      if LMember <> '' then
        ClassMember(G, LN, DecodeEntities(LMember), False);
      Continue;
    end;
    { 关系行 }
    if FindClassOp(LST, LOp1, LOp2, LHeadF, LHeadT, LKind) then
    begin
      LFromS := TrimStr(System.Copy(LST, 1, LOp1 - 1));
      LToS := TrimStr(System.Copy(LST, LOp2 + 1,
        System.Length(LST) - LOp2));
      LCardF := QuotedCardOf(LFromS);
      LCardT := QuotedCardOf(LToS);
      if (LFromS = '') or (LToS = '') then Continue;
      LN := NodeIndex(G, LFromS, -1);
      { 仅在未自定义标题时设 Caption（保留类块/注解标题） }
      if G.Nodes[LN].Caption = G.Nodes[LN].Id then
        G.Nodes[LN].Caption := GenericOf(LFromS);
      if System.Length(G.Edges) >= kMermaidMaxEdges then Continue;
      System.SetLength(G.Edges, System.Length(G.Edges) + 1);
      G.Edges[High(G.Edges)].From := LN;
      G.Edges[High(G.Edges)].Dest := NodeIndex(G, LToS, -1);
      if G.Nodes[G.Edges[High(G.Edges)].Dest].Caption =
        G.Nodes[G.Edges[High(G.Edges)].Dest].Id then
        G.Nodes[G.Edges[High(G.Edges)].Dest].Caption := GenericOf(LToS);
      G.Edges[High(G.Edges)].Kind := LKind;
      G.Edges[High(G.Edges)].Head := LHeadT;
      G.Edges[High(G.Edges)].Tail := LHeadF;
      G.Edges[High(G.Edges)].FromCard := LCardF;
      G.Edges[High(G.Edges)].ToCard := LCardT;
      G.Edges[High(G.Edges)].Caption := CardLabel([LCardF, LCardT]);
      Continue;
    end;
    { 纯类声明：`Animal` / `Animal <<interface>>` }
    LName := LST;
    ExtractAnn(LName, LAnn);
    if LName = '' then Continue;
    LN := NodeIndex(G, LName, -1);
    G.Nodes[LN].Shape := msCompartment;
    { 未自定义标题才重设（保留类块/既有注解标题） }
    if G.Nodes[LN].Caption = G.Nodes[LN].Id then
      G.Nodes[LN].Caption := GenericOf(LName);
    if LAnn <> '' then
      G.Nodes[LN].Caption := G.Nodes[LN].Caption + ' «' + LAnn + '»';
    { 保留既有区格（块式成员不被清掉） }
    if System.Length(G.Nodes[LN].Chambers) = 0 then
    begin
      System.SetLength(G.Nodes[LN].Chambers, 1);
    end;
    G.Nodes[LN].Chambers[0] := WrapCaption(G.Nodes[LN].Caption);
  end;
end;

{ erDiagram 解析（锚 grok parse_er 子集）：实体块 / 裸实体 / 别名
  `p[Person]` / 6 字符关系 op 卡度映射 / direction。 }
procedure ParseEr(const ASrc: string; out G: TMermaidGraph);
var
  LLines: array of string;
  LI, LColon, LOpPos: Integer;
  LST, LKW, LRest, LRel: string;
  LFromSym, LToSym: string;
  LKind: TMermaidLineKind;
  LFromS, LToS: string;
  LFromCard, LToCard: string;
  LCur: Integer;
  LN: Integer;
  LName, LShow: string;
  LSubTmp: string;
  LDirW: string;
  LFoundOp: Boolean;
begin
  G := Default(TMermaidGraph);
  G.Dir := mdLR;   { erDiagram 默认横向（锚 mermaid 官方） }
  LCur := -1;
  { 分行 }
  LLines := SplitSrcLines(ASrc);
  for LI := 0 to System.Length(LLines) - 1 do
  begin
    LST := StripComment(TrimStr(LLines[LI]));
    if LST = '' then Continue;
    LKW := LowerStr(FirstWord(LST, LRest));
    { 首行图型声明 / title 跳过；首行/语句 direction 设方向 }
    if (LKW = 'erdiagram') or (LKW = 'title') or
      (LKW = 'direction') then
    begin
      LDirW := LowerStr(FirstWord(LRest, LSubTmp));
      if LDirW = 'lr' then
        G.Dir := mdLR
      else if LDirW = 'rl' then
        G.Dir := mdRL
      else if LDirW = 'bt' then
        G.Dir := mdBT
      else if (LDirW = 'tb') or (LDirW = 'td') then
        G.Dir := mdTD;
      Continue;
    end;
    if LKW = '}' then
    begin
      LCur := -1;
      Continue;
    end;
    { er 关系 op 一次性探测：裸块式 行尾左花括 与关系行（o左花/竖左花）
      同形 → 先探 op，裸块式/关系分支共用，避免重复扫描 }
    LFoundOp := FindErOp(LST, LOpPos, LFromSym, LToSym, LKind);
    if LKW = 'entity' then
    begin
      { entity ID 开块 / entity ID["名"] 开块 }
      LST := TrimStr(LRest);
      if (LST <> '') and (LST[System.Length(LST)] = '{') then
        LST := TrimStr(System.Copy(LST, 1, System.Length(LST) - 1))
      else if LST = '' then Continue;
      LShow := '';
      LName := ErEntity(LST, LShow);
      if LName = '' then Continue;
      LN := NodeIndex(G, LName, -1);
      G.Nodes[LN].Shape := msCompartment;
      if LShow <> '' then
        G.Nodes[LN].Caption := LShow;
      System.SetLength(G.Nodes[LN].Chambers, 1);
      G.Nodes[LN].Chambers[0] := WrapCaption(G.Nodes[LN].Caption);
      LCur := LN;
      Continue;
    end;
    { 裸实体块式：CUSTOMER 左花括 开块（grok parse_er 两种块式均支持；
      关系行尾的左花括已被 LFoundOp 排除） }
    if (LST <> '') and (LST[System.Length(LST)] = '{') and
      (not LFoundOp) then
    begin
      LST := TrimStr(System.Copy(LST, 1, System.Length(LST) - 1));
      LShow := '';
      LName := ErEntity(LST, LShow);
      if LName = '' then Continue;
      LN := NodeIndex(G, LName, -1);
      G.Nodes[LN].Shape := msCompartment;
      if LShow <> '' then
        G.Nodes[LN].Caption := LShow;
      if System.Length(G.Nodes[LN].Chambers) = 0 then
      begin
        System.SetLength(G.Nodes[LN].Chambers, 1);
        G.Nodes[LN].Chambers[0] := WrapCaption(G.Nodes[LN].Caption);
      end;
      LCur := LN;
      Continue;
    end;
    { 实体块内属性行 }
    if LCur >= 0 then
    begin
      if System.Length(G.Nodes[LCur].Chambers) < 2 then
        System.SetLength(G.Nodes[LCur].Chambers, 2);
      System.SetLength(G.Nodes[LCur].Chambers[1],
        System.Length(G.Nodes[LCur].Chambers[1]) + 1);
      G.Nodes[LCur].Chambers[1][
        High(G.Nodes[LCur].Chambers[1])] := DecodeEntities(LST);
      Continue;
    end;
    { 关系行：A 空格 卡度op 空格 B : rel（6 字符 op 见 FindErOp） }
    if LFoundOp then
    begin
      LFromS := TrimStr(System.Copy(LST, 1, LOpPos - 3));
      LToS := TrimStr(System.Copy(LST, LOpPos + 4,
        System.Length(LST) - LOpPos - 3));
      LFromCard := ErCardOf(LFromSym);
      LToCard := ErCardOf(LToSym);
      LRel := '';
      LColon := System.Pos(':', LToS);
      if LColon > 0 then
      begin
        LRel := DecodeEntities(TrimStr(System.Copy(LToS, LColon + 1,
          System.Length(LToS) - LColon)));
        LToS := TrimStr(System.Copy(LToS, 1, LColon - 1));
      end;
      if (LFromS = '') or (LToS = '') then Continue;
      LName := ErEntity(LFromS, LShow);
      LN := NodeIndex(G, LName, -1);
      G.Nodes[LN].Shape := msCompartment;
      if LShow <> '' then
        G.Nodes[LN].Caption := LShow;
      if System.Length(G.Nodes[LN].Chambers) = 0 then
      begin
        System.SetLength(G.Nodes[LN].Chambers, 1);
        G.Nodes[LN].Chambers[0] := WrapCaption(G.Nodes[LN].Caption);
      end;
      if System.Length(G.Edges) >= kMermaidMaxEdges then Continue;
      System.SetLength(G.Edges, System.Length(G.Edges) + 1);
      G.Edges[High(G.Edges)].From := LN;
      LName := ErEntity(LToS, LShow);
      G.Edges[High(G.Edges)].Dest := NodeIndex(G, LName, -1);
      G.Nodes[G.Edges[High(G.Edges)].Dest].Shape := msCompartment;
      if LShow <> '' then
        G.Nodes[G.Edges[High(G.Edges)].Dest].Caption := LShow;
      if System.Length(
        G.Nodes[G.Edges[High(G.Edges)].Dest].Chambers) = 0 then
      begin
        System.SetLength(
          G.Nodes[G.Edges[High(G.Edges)].Dest].Chambers, 1);
        G.Nodes[G.Edges[High(G.Edges)].Dest].Chambers[0] :=
          WrapCaption(G.Nodes[G.Edges[High(G.Edges)].Dest].Caption);
      end;
      G.Edges[High(G.Edges)].Kind := LKind;
      G.Edges[High(G.Edges)].Caption := CardLabel([LFromCard, LRel, LToCard]);
      G.Edges[High(G.Edges)].Head := mhNone;
      G.Edges[High(G.Edges)].Tail := mhNone;
      G.Edges[High(G.Edges)].FromCard := LFromCard;
      G.Edges[High(G.Edges)].ToCard := LToCard;
      Continue;
    end;
    { 裸实体声明：`CUSTOMER` / `CUSTOMER["Customer"]` }
    LName := ErEntity(LST, LShow);
    if LName = '' then Continue;
    LN := NodeIndex(G, LName, -1);
    G.Nodes[LN].Shape := msCompartment;
    if LShow <> '' then
      G.Nodes[LN].Caption := LShow;
    if System.Length(G.Nodes[LN].Chambers) = 0 then
    begin
      System.SetLength(G.Nodes[LN].Chambers, 1);
      G.Nodes[LN].Chambers[0] := WrapCaption(G.Nodes[LN].Caption);
    end;
  end;
end;
{ ── state 解析：`[*] --> A` 迁移语法 → graph ───────────────────────── }

{ state 端点清洗：stateId / "描述" / [*]；返回显示名 }
function StripStateId(const S: string): string;
begin
  Result := TrimStr(S);
  { 引号描述：作为保留名（锚 grok state_desc） }
  if (System.Length(Result) >= 2) and (Result[1] = '"') and
    (Result[System.Length(Result)] = '"') then
    Result := DecodeEntities(System.Copy(Result, 2, System.Length(Result) - 2));
end;

procedure ParseState(const ASrc: string; out G: TMermaidGraph);
var
  LLines: array of string;
  LI: Integer;
  LST: string;
  LFrom, LTo: string;
  LCaption: string;
  LArrow: Integer;
  LColon: Integer;
begin
  G := Default(TMermaidGraph);
  { 分行 }
  LLines := SplitSrcLines(ASrc);
  for LI := 0 to System.Length(LLines) - 1 do
  begin
    LST := StripComment(TrimStr(LLines[LI]));
    if LST = '' then Continue;
    LArrow := System.Pos('-->', LST);
    if LArrow = 0 then Continue;
    LFrom := TrimStr(System.Copy(LST, 1, LArrow - 1));
    LST := TrimStr(System.Copy(LST, LArrow + 3, System.Length(LST) - LArrow - 2));
    LColon := System.Pos(':', LST);
    if LColon > 0 then
    begin
      LTo := TrimStr(System.Copy(LST, 1, LColon - 1));
      LCaption := DecodeEntities(TrimStr(System.Copy(LST, LColon + 1,
        System.Length(LST) - LColon)));
    end
    else
    begin
      LTo := TrimStr(LST);
      LCaption := '';
    end;
    LFrom := StripStateId(LFrom);
    LTo := StripStateId(LTo);
    if (LFrom = '') or (LTo = '') then Continue;
    if System.Length(G.Nodes) >= kMermaidMaxNodes then Exit;
    NodeIndex(G, LFrom, -1);
    NodeIndex(G, LTo, -1);
    G.Nodes[NodeIndex(G, LFrom, -1)].Caption := LFrom;
    G.Nodes[NodeIndex(G, LTo, -1)].Caption := LTo;
    if System.Length(G.Edges) < kMermaidMaxEdges then
    begin
      SetLength(G.Edges, System.Length(G.Edges) + 1);
      G.Edges[High(G.Edges)].From := NodeIndex(G, LFrom, -1);
      G.Edges[High(G.Edges)].Dest := NodeIndex(G, LTo, -1);
      G.Edges[High(G.Edges)].Caption := LCaption;
      G.Edges[High(G.Edges)].Kind := mlSolid;
      G.Edges[High(G.Edges)].Head := mhArrow;
    end;
  end;
end;
{ ── sequence 解析 ──────────────────────────────────────────────────── }

function SeqParticipant(var Q: TMermaidSequence; const AId: string;
  const ALabel: string): Integer;
var
  I: Integer;
begin
  for I := 0 to System.Length(Q.Ids) - 1 do
    if Q.Ids[I] = AId then
      Exit(I);
  SetLength(Q.Ids, System.Length(Q.Ids) + 1);
  SetLength(Q.Labels, System.Length(Q.Labels) + 1);
  Q.Ids[High(Q.Ids)] := AId;
  if ALabel <> '' then
    Q.Labels[High(Q.Labels)] := ALabel
  else
    Q.Labels[High(Q.Labels)] := AId;
  Result := System.Length(Q.Ids) - 1;
end;

procedure ParseSequence(const ASrc: string; out Q: TMermaidSequence);
var
  LLines: array of string;
  LI: Integer;
  LST: string;
  LF, LR: string;
  LKW: string;
  LOp: Integer;
  LFrom, LTo: string;
  LText: string;
  LDashed: Boolean;
  LNote: string;
  LAnchor: TMermaidSeqAnchor;
  LId1, LId2: string;
  LP2, LText2: string;
  LPos: Integer;
begin
  { 分行 }
  LLines := SplitSrcLines(ASrc);
  for LI := 0 to System.Length(LLines) - 1 do
  begin
    LST := StripComment(TrimStr(LLines[LI]));
    if LST = '' then Continue;
    LKW := LowerStr(FirstWord(LST, LR));
    { participant/actor 声明 }
    if (LKW = 'participant') or (LKW = 'actor') then
    begin
      LF := FirstWord(LR, LText);
      if LF = '' then Continue;
      { participant A as 标签 / participant "名字"：as 后为标签，否则余下为标签 }
      LP2 := LowerStr(FirstWord(LText, LText2));
      if LP2 = 'as' then
        SeqParticipant(Q, LF, DecodeEntities(TrimStr(LText2)))
      else
        SeqParticipant(Q, LF, DecodeEntities(TrimStr(LText)));
      Continue;
    end;
    if LKW = 'note' then
    begin
      { note over A, B: text / note left of A: text / note right of A: text }
      LNote := TrimStr(System.Copy(LST, 5, System.Length(LST) - 4));
      LPos := 1;
      while (LPos <= System.Length(LNote)) and not IsSpace(LNote[LPos]) do
        Inc(LPos);
      LF := System.Copy(LNote, 1, LPos - 1);
      LNote := TrimStr(System.Copy(LNote, LPos + 1, System.Length(LNote) - LPos));
      LId1 := '';
      LId2 := '';
      if LF = 'over' then
      begin
        LAnchor := msaOver;
        { 读 id1, id2 直到 ':' }
        LPos := System.Pos(':', LNote);
        if LPos = 0 then Continue;
        LId1 := TrimStr(System.Copy(LNote, 1, LPos - 1));
        LText := TrimStr(System.Copy(LNote, LPos + 1, System.Length(LNote) - LPos));
        LOp := System.Pos(',', LId1);
        if LOp > 0 then
        begin
          LId2 := TrimStr(System.Copy(LId1, LOp + 1, System.Length(LId1) - LOp));
          LId1 := TrimStr(System.Copy(LId1, 1, LOp - 1));
        end
        else
          LId2 := LId1;
      end
      else if LF = 'left' then
      begin
        LAnchor := msaLeft;
        LPos := System.Pos(':', LNote);
        if LPos = 0 then Continue;
        LId1 := TrimStr(System.Copy(LNote, 1, LPos - 1));
        LText := TrimStr(System.Copy(LNote, LPos + 1, System.Length(LNote) - LPos));
      end
      else if LF = 'right' then
      begin
        LAnchor := msaRight;
        LPos := System.Pos(':', LNote);
        if LPos = 0 then Continue;
        LId1 := TrimStr(System.Copy(LNote, 1, LPos - 1));
        LText := TrimStr(System.Copy(LNote, LPos + 1, System.Length(LNote) - LPos));
      end
      else
        Continue;
      if LId1 = '' then Continue;
      if System.Length(Q.Items) < kMermaidMaxEdges then
      begin
        SetLength(Q.Items, System.Length(Q.Items) + 1);
        Q.Items[High(Q.Items)].Kind := msiNote;
        Q.Items[High(Q.Items)].From := SeqParticipant(Q, LId1, '');
        Q.Items[High(Q.Items)].Dest := SeqParticipant(Q, LId2, '');
        Q.Items[High(Q.Items)].Anchor := LAnchor;
        Q.Items[High(Q.Items)].Text := DecodeEntities(LText);
      end;
      Continue;
    end;
    if LKW = 'activate' then Continue;
    if LKW = 'deactivate' then Continue;
    if (LKW = 'loop') or (LKW = 'alt') or (LKW = 'opt') or (LKW = 'par') or
      (LKW = 'rect') or (LKW = 'end') or (LKW = 'autonumber') or
      (LKW = 'title') then Continue;
    if LKW = '--' then
    begin
      SetLength(Q.Items, System.Length(Q.Items) + 1);
      Q.Items[High(Q.Items)].Kind := msiDivider;
      Continue;
    end;
    { 消息：A -> B: text / A --> B / A ->> B / A -->> B / A -x B 等——简化
      支持 -> 与 --> 族；先匹配 -->（dashed）再 ->（solid），避免 '-->' 被
      '->' 子串截断 From }
    LDashed := False;
    LOp := System.Pos('-->', LST);
    if LOp > 0 then
      LDashed := True
    else
      LOp := System.Pos('->', LST);
    if LOp = 0 then Continue;
    LFrom := TrimStr(System.Copy(LST, 1, LOp - 1));
    LR := TrimStr(System.Copy(LST, LOp + 2, System.Length(LST) - LOp - 1));
    { 删净前导箭头符号（'-' 与 '>' 任意组合，'-->>'/'->>' 等） }
    while (LR <> '') and ((LR[1] = '-') or (LR[1] = '>')) do
      System.Delete(LR, 1, 1);
    LTo := '';
    LText := '';
    LPos := System.Pos(':', LR);
    if LPos > 0 then
    begin
      LTo := TrimStr(System.Copy(LR, 1, LPos - 1));
      LText := DecodeEntities(TrimStr(System.Copy(LR, LPos + 1,
        System.Length(LR) - LPos)));
    end
    else
      LTo := TrimStr(LR);
    if (LFrom = '') or (LTo = '') then Continue;
    if System.Length(Q.Items) < kMermaidMaxEdges then
    begin
      SetLength(Q.Items, System.Length(Q.Items) + 1);
      Q.Items[High(Q.Items)].Kind := msiMessage;
      Q.Items[High(Q.Items)].From := SeqParticipant(Q, LFrom, '');
      Q.Items[High(Q.Items)].Dest := SeqParticipant(Q, LTo, '');
      Q.Items[High(Q.Items)].Text := LText;
      Q.Items[High(Q.Items)].Dashed := LDashed;
    end;
  end;
end;
{ ── sequence 布局（参与者列 + 消息行；锚 grok layout_sequence 简化） ── }

function LayoutSequence(const Q: TMermaidSequence; var C: TCanvas): Boolean;
const
  kGap = CODE888_TUI_MERMAID_SEQ_GAP;
  kPAD = CODE888_TUI_MERMAID_SEQ_PAD;
var
  N: Integer;
  I: Integer;
  LW: array of Integer;
  LColX: array of Integer;
  LTotalW: Integer;
  LY: Integer;
  LMsgCount: Integer;
  LFrom, LTo: Integer;
  LFromX: Integer;
  LToX: Integer;
  LBoxRow1: Integer;
  LBoxRow2: Integer;
  LTextX: Integer;
  J: Integer;
begin
  Result := False;
  N := System.Length(Q.Ids);
  if N = 0 then Exit;
  { 列宽 = 标签显示宽 + PAD*2 + 边框 2 + gap }
  SetLength(LW, N);
  SetLength(LColX, N);
  LTotalW := 0;
  for I := 0 to N - 1 do
  begin
    LW[I] := Integer(StringDisplayWidth(Q.Labels[I])) + kPAD * 2 + 2;
    LColX[I] := LTotalW;
    Inc(LTotalW, LW[I] + kGap);
  end;
  LMsgCount := System.Length(Q.Items);
  LTotalW := LTotalW - kGap;
  { 总高 = 顶部盒(2) + 生命线 + 每 item 1 行(+note 框) }
  LY := 0;
  LBoxRow1 := LY;
  LBoxRow2 := LY + 1;
  Inc(LY, 3);
  for I := 0 to LMsgCount - 1 do
    Inc(LY);
  if LY > kMermaidMaxWidth * 2 then
    LY := kMermaidMaxWidth * 2;
  { canvas 宽 = 总列宽（宽高反用：序列图横向为主） }
  if LTotalW > kMermaidMaxWidth then
    Exit(False);
  if LTotalW * LY > kMermaidMaxCells then
    Exit(False);
  CvInit(C, LTotalW, LY);
  { 参与者盒顶行 }
  for I := 0 to N - 1 do
  begin
    CvSet(C, LColX[I], LBoxRow1, '┌');
    CvSet(C, LColX[I] + LW[I] - 1, LBoxRow1, '┐');
    CvSet(C, LColX[I], LBoxRow2, '└');
    CvSet(C, LColX[I] + LW[I] - 1, LBoxRow2, '┘');
    for J := LColX[I] + 1 to LColX[I] + LW[I] - 2 do
    begin
      CvSet(C, J, LBoxRow1, '─');
      CvSet(C, J, LBoxRow2, '─');
    end;
    CvSet(C, LColX[I] + (LW[I] - Integer(StringDisplayWidth(Q.Labels[I]))) div 2,
      LBoxRow1, Q.Labels[I]);
  end;
  { 生命线（每列中心） }
  for I := 0 to N - 1 do
    CvLineV(C, LColX[I] + (LW[I] div 2), LBoxRow2 + 1, LY - 1);
  { 消息/note/divider 行 }
  LY := LBoxRow2 + 1;
  for I := 0 to LMsgCount - 1 do
  begin
    case Q.Items[I].Kind of
      msiMessage:
        begin
          LFrom := Q.Items[I].From;
          LTo := Q.Items[I].Dest;
          LFromX := LColX[LFrom] + (LW[LFrom] div 2);
          LToX := LColX[LTo] + (LW[LTo] div 2);
          if LFrom <> LTo then
          begin
            if LFromX < LToX then
            begin
              CvLineH(C, LY, LFromX, LToX);
              CvSet(C, LToX, LY, '▶');
            end
            else
            begin
              CvLineH(C, LY, LToX, LFromX);
              CvSet(C, LFromX, LY, '◀');
            end;
            if Q.Items[I].Text <> '' then
            begin
              LTextX := (LFromX + LToX) div 2 -
                Integer(StringDisplayWidth(Q.Items[I].Text)) div 2;
              if LTextX < 0 then LTextX := 0;
              { 文本与消息线同行（盖线中段） }
              CvSet(C, LTextX, LY, Q.Items[I].Text);
            end;
          end
          else
          begin
            { 自消息：A -> A：小环 }
            if Q.Items[I].Text <> '' then
              CvSet(C, LFromX + 1, LY, '↻ ' + Q.Items[I].Text);
          end;
        end;
      msiNote:
        begin
          LFrom := Q.Items[I].From;
          LTo := Q.Items[I].Dest;
          LFromX := LColX[LFrom] + (LW[LFrom] div 2);
          LToX := LColX[LTo] + (LW[LTo] div 2);
          { note 框：左/右锚建立在参与者列上 }
          if Q.Items[I].Anchor = msaOver then
          begin
            if LToX < LFromX then
            begin
              J := LToX; LToX := LFromX; LFromX := J;
            end;
            CvSet(C, LFromX, LY, '┌');
            CvSet(C, LToX, LY, '┐');
            for J := LFromX + 1 to LToX - 1 do
            begin
              CvSet(C, J, LY, '─');
              CvSet(C, J, LY + 1, '─');
            end;
            { 文本放框顶行中段（盖 '─'） }
            CvSet(C, LFromX + 1, LY, TruncateToWidth(Q.Items[I].Text,
              LToX - LFromX - 1));
            CvSet(C, LFromX, LY + 1, '└');
            CvSet(C, LToX, LY + 1, '┘');
            Inc(LY);
          end
          else
          begin
            { left/right of：画在参与者列外侧（挨着生命线左侧/右侧） }
            CvSet(C, LFromX, LY, TruncateToWidth(Q.Items[I].Text,
              kMermaidLabelWidth));
          end;
        end;
      msiDivider:
        begin
          CvLineH(C, LY, 0, C.W - 1);
        end;
    end;
    Inc(LY);
  end;
  Result := True;
end;
{ ── 解析/渲染：pie ──────────────────────────────────────────────────── }

{ pie 源解析（锚 grok mermaid-to-svg pie_diagram.rs parse 语义子集）：
  首个有效行须为 `pie [showData]`；`title ...` 可选标题；`%%` 整行注释；
  切片 `"Label" : value`（标签引号可选，值走 core TryStrToFloat）。
  宽容侧：声明词/showData/title 大小写不敏感（grok 大小写敏感，此处只把
  落框变成 art，不把 art 变成落框）；负值拒绝（终端条形无法诚实表达）。
  total<=0 / 零切片 / 非法行 / 超解析上限 → False（调用方源码落框）。 }
function ParsePie(const ASrc: string; out P: TMermaidPie): Boolean;
var
  LLines: TStringArray;
  I, J, LC: Integer;
  LLine, LTok, LRest, LLabel, LValStr: string;
  LValue: Double;
begin
  P := Default(TMermaidPie);
  Result := False;
  LLines := SplitSrcLines(ASrc);
  I := 0;
  while I < System.Length(LLines) do
  begin
    LLine := TrimStr(LLines[I]);
    if (LLine <> '') and (System.Copy(LLine, 1, 2) <> '%%') then
      Break;
    Inc(I);
  end;
  if I >= System.Length(LLines) then
    Exit;
  { 声明行首 token 须为 pie }
  J := 1;
  while (J <= System.Length(LLine)) and not IsSpace(LLine[J]) do Inc(J);
  if LowerStr(System.Copy(LLine, 1, J - 1)) <> 'pie' then
    Exit;
  LRest := TrimStr(System.Copy(LLine, J, System.Length(LLine) - J + 1));
  while LRest <> '' do
  begin
    J := 1;
    while (J <= System.Length(LRest)) and not IsSpace(LRest[J]) do Inc(J);
    LTok := LowerStr(System.Copy(LRest, 1, J - 1));
    if LTok = 'showdata' then
      P.ShowData := True;
    LRest := TrimStr(System.Copy(LRest, J, System.Length(LRest) - J + 1));
  end;
  Inc(I);
  while I < System.Length(LLines) do
  begin
    LLine := TrimStr(LLines[I]);
    Inc(I);
    if (LLine = '') or (System.Copy(LLine, 1, 2) = '%%') then
      Continue;
    if LowerStr(System.Copy(LLine, 1, 6)) = 'title ' then
    begin
      LLine := TrimStr(System.Copy(LLine, 7, System.Length(LLine) - 6));
      if LLine <> '' then
        P.Title := LLine;
      Continue;
    end;
    LC := System.Pos(':', LLine);
    if LC <= 0 then
      Exit;
    LLabel := TrimStr(System.Copy(LLine, 1, LC - 1));
    if (System.Length(LLabel) >= 2) and (LLabel[1] = '"') and
      (LLabel[System.Length(LLabel)] = '"') then
      LLabel := System.Copy(LLabel, 2, System.Length(LLabel) - 2);
    LValStr := TrimStr(System.Copy(LLine, LC + 1, System.Length(LLine) - LC));
    if not TryStrToFloat(LValStr, LValue) then
      Exit;
    if LValue < 0 then
      Exit;
    if System.Length(P.Slices) >= kMermaidMaxNodes then
      Exit;
    SetLength(P.Slices, System.Length(P.Slices) + 1);
    P.Slices[System.Length(P.Slices) - 1].Caption := LLabel;
    P.Slices[System.Length(P.Slices) - 1].Value := LValue;
    P.Total := P.Total + LValue;
  end;
  if System.Length(P.Slices) = 0 then
    Exit;
  if P.Total <= 0 then
    Exit;
  Result := True;
end;

{ pie art 行：可选标题 + 每切片一行 `标签  bar  百分比 [值]`（源码序；
  grok 引擎饼片按值降序、图例保序——终端取源码序保可预测，注释见类型）。
  bar 宽 kPieBarMax 按占比四舍五入、>0 切片至少 1 格，余段 ░ 补齐等宽；
  百分比一位小数（整数十分位 tenth 拼串，不引入浮点格式化依赖）。
  任一行超 kMermaidMaxWidth → False（调用方 TooWide 落源）。 }
{ pie 单行组装。 }
function FormatPieRow(const ACap: string; AWidth: Integer; const ABar, APct: string;
  AShowData: Boolean; AValue: Double): string;
var
  ToStr: function(const AValue: Double): string;
begin
  Result := PadRightWidth(ACap, AWidth) + '  ' + ABar + ' ' + APct;
  if AShowData then
  begin
    { 间接调用：core FloatToStr 为 inline，其内嵌 BytesCopy 在直接展开点报 note }
    ToStr := @FloatToStr;
    Result := Result + ' (' + ToStr(AValue) + ')';
  end;
end;

function BuildPieRows(const P: TMermaidPie; out ARows: TStringArray): Boolean;
const
  kPieBarMax = 24;
var
  I, LW, LFull, LTenth: Integer;
  LCap, LBar, LPct, LRow: string;
begin
  Result := False;
  SetLength(ARows, 0);
  if (P.Total <= 0) or (System.Length(P.Slices) = 0) then
    Exit;
  LW := 0;
  for I := 0 to System.Length(P.Slices) - 1 do
  begin
    LCap := TruncateToWidth(P.Slices[I].Caption, kMermaidLabelWidth);
    if Integer(StringDisplayWidth(LCap)) > LW then
      LW := Integer(StringDisplayWidth(LCap));
  end;
  for I := 0 to System.Length(P.Slices) - 1 do
  begin
    LFull := Integer(System.Round(P.Slices[I].Value / P.Total * kPieBarMax));
    if (P.Slices[I].Value > 0) and (LFull <= 0) then
      LFull := 1;
    if LFull > kPieBarMax then
      LFull := kPieBarMax;
    LBar := DupeStr('█', LFull) + DupeStr('░', kPieBarMax - LFull);
    LTenth := Integer(System.Round(P.Slices[I].Value / P.Total * 1000));
    LPct := IntToStr(LTenth div 10) + '.' + IntToStr(LTenth mod 10) + '%';
    LCap := TruncateToWidth(P.Slices[I].Caption, kMermaidLabelWidth);
    LRow := FormatPieRow(LCap, LW, LBar, LPct, P.ShowData, P.Slices[I].Value);
    if Integer(StringDisplayWidth(LRow)) > kMermaidMaxWidth then
      Exit;
    SetLength(ARows, System.Length(ARows) + 1);
    ARows[System.Length(ARows) - 1] := LRow;
  end;
  if P.Title <> '' then
  begin
    SetLength(ARows, System.Length(ARows) + 1);
    for I := System.Length(ARows) - 1 downto 1 do
      ARows[I] := ARows[I - 1];
    ARows[0] := TruncateToWidth(P.Title, kMermaidMaxWidth);
  end;
  Result := True;
end;

{ ── 渲染入口 ───────────────────────────────────────────────────────── }

{ T12：三重封顶钳制——列/行/像素三上限任一超即 False（调用方 TooWide 落源）。 }
function TuiMermaidLimitsOk(ACols, ARows: Integer): Boolean;
begin
  if (ACols <= 0) or (ARows <= 0) then
    Exit(False);
  if ACols > CODE888_TUI_MERMAID_MAX_COLS then
    Exit(False);
  if ARows > CODE888_TUI_MERMAID_MAX_ROWS then
    Exit(False);
  Result := Int64(ACols) * Int64(ARows) <=
    Int64(CODE888_TUI_MERMAID_MAX_PIXELS);
end;

function TuiMermaidRowsLimitsOk(const ARows: array of string): Boolean;
var
  I, LW, LH: Integer;
begin
  LH := System.Length(ARows);
  LW := 0;
  for I := 0 to System.Length(ARows) - 1 do
    if Integer(StringDisplayWidth(ARows[I])) > LW then
      LW := Integer(StringDisplayWidth(ARows[I]));
  Result := TuiMermaidLimitsOk(LW, LH);
end;

function TuiMermaidRender(const ASrc: string): TMermaidArt;
var
  LKind: TMermaidKind;
  G: TMermaidGraph;
  Q: TMermaidSequence;
  LPie: TMermaidPie;
  C: TCanvas;
  LLines: array of string;
  I: Integer;
  LFirst: string;
begin
  Result := Default(TMermaidArt);
  G := Default(TMermaidGraph);
  Q := Default(TMermaidSequence);
  { 首行判定图型 }
  LFirst := TrimStr(ASrc);
  I := System.Pos(#10, LFirst);
  if I > 0 then
    LFirst := System.Copy(LFirst, 1, I - 1);
  LKind := TuiMermaidKindOf(LFirst);
  case LKind of
    mkGraph:
      begin
        if not ParseGraph(ASrc, G) then
          Exit(FallbackArt(ASrc, False));
        if System.Length(G.Nodes) = 0 then
          Exit(FallbackArt(ASrc, False));
        ComputeRanks(G);
        C := Default(TCanvas);
        if not LayoutFlowchart(G, C) then
          Exit(FallbackArt(ASrc, True));
        LLines := CvToLines(C);
        { T12：三重封顶——成功产物仍过上限钳，超限 TooWide 落源。 }
        if not TuiMermaidRowsLimitsOk(LLines) then
          Exit(FallbackArt(ASrc, True));
        Result.OK := True;
        Result.Rows := LLines;
        Result.NodeHits := CollectNodeHits(G);   { 刀 47：节点命中 span }
      end;
    mkState:
      begin
        G := Default(TMermaidGraph);
        ParseState(ASrc, G);
        if System.Length(G.Nodes) = 0 then
          Exit(FallbackArt(ASrc, False));
        ComputeRanks(G);
        C := Default(TCanvas);
        if not LayoutFlowchart(G, C) then
          Exit(FallbackArt(ASrc, True));
        LLines := CvToLines(C);
        { T12：三重封顶——成功产物仍过上限钳，超限 TooWide 落源。 }
        if not TuiMermaidRowsLimitsOk(LLines) then
          Exit(FallbackArt(ASrc, True));
        Result.OK := True;
        Result.Rows := LLines;
        Result.NodeHits := CollectNodeHits(G);   { 刀 47：节点命中 span }
      end;
    mkClass:
      begin
        G := Default(TMermaidGraph);
        ParseClass(ASrc, G);
        if System.Length(G.Nodes) = 0 then
          Exit(FallbackArt(ASrc, False));
        ComputeRanks(G);
        C := Default(TCanvas);
        if not LayoutFlowchart(G, C) then
          Exit(FallbackArt(ASrc, True));
        LLines := CvToLines(C);
        { T12：三重封顶——成功产物仍过上限钳，超限 TooWide 落源。 }
        if not TuiMermaidRowsLimitsOk(LLines) then
          Exit(FallbackArt(ASrc, True));
        Result.OK := True;
        Result.Rows := LLines;
        Result.NodeHits := CollectNodeHits(G);   { 刀 47：节点命中 span }
      end;
    mkEr:
      begin
        G := Default(TMermaidGraph);
        ParseEr(ASrc, G);
        if System.Length(G.Nodes) = 0 then
          Exit(FallbackArt(ASrc, False));
        ComputeRanks(G);
        C := Default(TCanvas);
        if not LayoutFlowchart(G, C) then
          Exit(FallbackArt(ASrc, True));
        LLines := CvToLines(C);
        { T12：三重封顶——成功产物仍过上限钳，超限 TooWide 落源。 }
        if not TuiMermaidRowsLimitsOk(LLines) then
          Exit(FallbackArt(ASrc, True));
        Result.OK := True;
        Result.Rows := LLines;
        Result.NodeHits := CollectNodeHits(G);   { 刀 47：节点命中 span }
      end;
    mkSequence:
      begin
        Q := Default(TMermaidSequence);
        ParseSequence(ASrc, Q);
        if System.Length(Q.Ids) = 0 then
          Exit(FallbackArt(ASrc, False));
        C := Default(TCanvas);
        if not LayoutSequence(Q, C) then
          Exit(FallbackArt(ASrc, True));
        LLines := CvToLines(C);
        { T12：三重封顶——成功产物仍过上限钳，超限 TooWide 落源。 }
        if not TuiMermaidRowsLimitsOk(LLines) then
          Exit(FallbackArt(ASrc, True));
        Result.OK := True;
        Result.Rows := LLines;
        Result.NodeHits := CollectNodeHits(G);   { 刀 47：节点命中 span }
      end;
    mkPie:
      begin
        LPie := Default(TMermaidPie);
        if not ParsePie(ASrc, LPie) then
          Exit(FallbackArt(ASrc, False));
        if not BuildPieRows(LPie, LLines) then
          Exit(FallbackArt(ASrc, True));
        { T12：三重封顶——pie 行产物同样过上限钳。 }
        if not TuiMermaidRowsLimitsOk(LLines) then
          Exit(FallbackArt(ASrc, True));
        Result.OK := True;
        Result.Rows := LLines;
        { 命中 span：饼行为聚合文本行，无节点盒 → 空（序列图空 G 同例） }
      end;
    else
      Result := FallbackArt(ASrc, False);
  end;
end;

end.
