unit code888.tui.editor.encoding;

{**
 * T4.7 — 文件编码检测 / 转码纯层（零 IO、零 RTL 数据路径）。
 *
 * 为什么独立成单元：编码判定与双向转换是纯字节算法，与 `editor.doc` 的
 * 打开门 / 脏态机 / 注释切换正交；抽成纯单元后可独立门测（编码矩阵 +
 * 保存 round-trip），`editor.doc` 只做形状单源装配。
 *
 * 检测口径（确定性、单点 `FileDetectEncoding`）：
 *   ① UTF-16 BOM `FF FE` → feUtf16LE；`FE FF` → feUtf16BE（BOM 在场）；
 *   ② UTF-8 BOM `EF BB BF` → feUtf8（BOM 在场）；
 *   ③ 合法 UTF-8（`UTF8IsValid`）→ feUtf8（无 BOM）；
 *   ④ GBK 可整体解码（`GbkBytesToUtf8Bytes` 非空）→ feGbk；
 *   ⑤ 其余 → feLatin1（每字节 → U+00xx 的 Latin-1 兜底，永不拒）。
 *
 * 三仓对照（AGENTS#3）：
 * - codex：apply_patch / file reader 只认 UTF-8，非 UTF-8 走 byte 回退；
 *   **借鉴**「检测与转换分离、失败不伪装成功」，**拒绝**「非 UTF-8 一律拒」
 *   （产品目标要开 GBK/UTF-16）。
 * - opencode / grok-build：编辑器输入面为 UTF-8，文件系统编码由运行时
 *   codec 兜底；本卡不抄异语言 API，复用本仓 core 已有的
 *   `nextpas.core.text.utf16` / `nextpas.core.encoding.gbk`（**core 零改动**，
 *   卡片里「core 缺 UTF-16 codec」的论断相对当前 core main 已过期）。
 *
 * 零 FPC RTL：只用 `nextpas.core.*` facade 与 `code888.shared.text`。
 * `string` 在此一律是**字节容器**（UTF-16/GBK/Latin-1 的盘上字节），
 * 与 core `StringToBytes`/`BytesToString` 逐字节同形。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.shared.text,
  nextpas.core.base,
  nextpas.core.bytes.ops,
  nextpas.core.text.utf8,
  nextpas.core.text.utf16,
  nextpas.core.encoding.gbk;

type
  { 文件编码（打开时检测、随 TFileShape 记录、保存按原编码回写）。
    成员序 append-only：feUtf8 保持 0，缺省形状零变化。 }
  TFileEncoding = (feUtf8, feUtf16LE, feUtf16BE, feGbk, feLatin1);

{ 编码名（稳定小写串；页脚/另存命令文案用，不参与判定）。 }
function FileEncodingName(AEnc: TFileEncoding): string;

{ 检测（对**原始盘上字节**；AHasBom 回该编码 BOM 是否在场）。
  UTF-16 只经 BOM 识别（无 BOM 的 UTF-16 会含 NUL，按 binary 门处理，
  不在本层转码——避免把任意二进制误当文本）。 }
function FileDetectEncoding(const ARaw: string;
  out AHasBom: Boolean): TFileEncoding;

{ 原始字节 → UTF-8 文本（供编辑 buffer；剥该编码 BOM、不做 LF 归一，
  行尾归一仍由 `editor.doc.FileShapeNormalize` 统一做）。
  out AOk：编解码是否成功（UTF-16/GBK 失败 → False + AText 空）。 }
procedure FileDecodeToUtf8(const ARaw: string; AEnc: TFileEncoding;
  AHasBom: Boolean; out AText: string; out AOk: Boolean);

{ UTF-8 文本 → 目标编码盘上字节（按原编码回写；不处理行尾，行尾编码
  由 `editor.doc.FileShapeEncode` 先做）。out AOk：失败（GBK 未映射码位 /
  Latin-1 不可表示码位）时 AData 为空且 AOk=False，调用方 fail-soft。 }
procedure FileEncodeFromUtf8(const AUtf8: string; AEnc: TFileEncoding;
  AHasBom: Boolean; out AData: string; out AOk: Boolean);

{ 读侧「可展示性」二值事实（供 `IWorkspacePort.ReadFileText` 的
  AHasNul/AValidUtf8 回包采集；检测单源 = FileDetectEncoding）。
  T4.7 起：五种检测编码全部可解码（Latin-1 兜底覆盖任意字节），故
  AValidUtf8 恒 True（「坏编码」裁决对桥读面不再触发，改由 Latin-1
  fail-open）。AHasNul 仅对非 UTF-16 编码按原始字节判——UTF-16 的
  0x00 是合法码元编码而非二进制污染，避免 UTF-16 BOM 文件被 eovBinary
  误拒；真正二进制（无 UTF-16 BOM 且含 NUL）仍由 binary 门挡下。 }
procedure FileReadFacts(const ARaw: string; out AHasNul, AValidUtf8: Boolean);

implementation

function FileEncodingName(AEnc: TFileEncoding): string;
begin
  case AEnc of
    feUtf16LE: Result := 'utf-16le';
    feUtf16BE: Result := 'utf-16be';
    feGbk: Result := 'gbk';
    feLatin1: Result := 'latin-1';
  else
    Result := 'utf-8';
  end;
end;

function HasUtf16BomLE(const ARaw: string): Boolean; inline;
begin
  Result := (System.Length(ARaw) >= 2) and (ARaw[1] = #$FF) and
    (ARaw[2] = #$FE);
end;

function HasUtf16BomBE(const ARaw: string): Boolean; inline;
begin
  Result := (System.Length(ARaw) >= 2) and (ARaw[1] = #$FE) and
    (ARaw[2] = #$FF);
end;

function StripLead(const ARaw: string; ACount: Integer): string; inline;
begin
  Result := System.Copy(ARaw, ACount + 1, System.Length(ARaw) - ACount);
end;

{ 高位字节序列是否「像 GB2312 中文」——审查（2026-11-30，editor 批次3 high）。
  **精确判据（字节级，不需要先解码）**：
    · GB2312 双字节的**尾字节范围是 `$A1..$FE`**；
    · 而 Latin-1/CP1252 的变音字母（`$C0..$FF`）后跟 ASCII 字母时，尾字节落在
      `$41..$7A` —— **远小于 `$A1`**，只有 GBK 扩展区才允许这个范围。
  所以：统计所有「首字节 `$81..$FE`」的双字节对，若其中**多数**尾字节 >= `$A1`，
  才是真中文；否则判为 Latin-1。
  这条规则同时保住「GBK 源码夹少量中文注释」的情形（中文用 GB2312，尾字节 >= $A1），
  而精确排除「西欧文本被误判」（尾字节是 ASCII 字母）。
  `$80` 单字节出现即非法 GBK，直接返回 False。 }
function GbkLooksLikeGb2312(const ABytes: TBytes): Boolean;
var
  LI, LN, LPairs, LGb2312: Integer;
  LB: Byte;
begin
  Result := False;
  LN := System.Length(ABytes);
  LI := 0;
  LPairs := 0;
  LGb2312 := 0;
  while LI < LN do
  begin
    LB := ABytes[LI];
    if LB < $80 then
    begin
      Inc(LI);                        { ASCII 单字节 }
      Continue;
    end;
    if LB = $80 then
      Exit(False);                    { $80 不是合法 GBK 首字节 }
    if LI + 1 >= LN then
    begin
      Inc(LI);                        { 末尾孤立高位字节：交给调用方兜底 }
      Continue;
    end;
    Inc(LPairs);
    if ABytes[LI + 1] >= $A1 then
      Inc(LGb2312);
    Inc(LI, 2);
  end;
  if LPairs = 0 then
    Exit(False);
  Result := LGb2312 * 10 >= LPairs * 6;   { 多数双字节落在 GB2312 尾字节区 }
end;

function FileDetectEncoding(const ARaw: string;
  out AHasBom: Boolean): TFileEncoding;
var
  LBytes: TBytes;
begin
  AHasBom := False;
  { ① UTF-16 BOM（先于 UTF-8 BOM：FF FE 也可能是合法 UTF-8 起始，
     但作为 UTF-16 文件更常见且含 NUL，必须优先） }
  if HasUtf16BomLE(ARaw) then
  begin
    AHasBom := True;
    Exit(feUtf16LE);
  end;
  if HasUtf16BomBE(ARaw) then
  begin
    AHasBom := True;
    Exit(feUtf16BE);
  end;
  { ② UTF-8 BOM }
  if HasUtf8Bom(ARaw) then
  begin
    AHasBom := True;
    Exit(feUtf8);
  end;
  { ③ 合法 UTF-8（含纯 ASCII） }
  if UTF8ValidString(ARaw) then
    Exit(feUtf8);
  { ④ GBK 可整体解码 **且解码结果像中文** 才判 GBK。
    审查（2026-11-30，editor 批次3 high）：旧实现只判「能整体解码」，而 GBK
    尾字节区间 `$40..$FE` 覆盖 ASCII 字母数字 ⇒ 任意「高字节 + 后续 ASCII」
    都能凑成合法双字节，于是西欧 Latin-1/CP1252 文本被整篇误判成 GBK：
      Ueber-alles 类、Gruesse 类、senor 类、naive 类、Angstroem 类、francais 类
    （都在注释里举过具体乱码形态）。后果：界面全是乱码，页脚还提示
    「编码 gbk · 保存按原编码写回」；用户一旦在乱码行输入 GBK 不能映射的
    字符（emoji/西里尔），FileShapeEncodeChecked fail-soft 回落整篇 UTF-8
    （doc.pas:319-329）⇒ **原 Latin-1 字节被永久改写**。
    修法：对解码结果打分（见 GbkDecodeLooksLikeCjk），不像中文就落 feLatin1。 }
  LBytes := StringToBytes(ARaw);
  if GbkLooksLikeGb2312(LBytes) then
    Exit(feGbk);
  { ⑤ Latin-1 兜底：任何字节序列都可解释，永不拒 }
  Result := feLatin1;
end;

procedure FileDecodeToUtf8(const ARaw: string; AEnc: TFileEncoding;
  AHasBom: Boolean; out AText: string; out AOk: Boolean);
var
  LBody: string;
  LBytes: TBytes;
  LI: Integer;
  LCh: AnsiChar;
begin
  AText := '';
  AOk := False;
  { 剥 BOM（该编码的 BOM；UTF-8 BOM 由 shared.text 同形处理） }
  case AEnc of
    feUtf16LE, feUtf16BE:
      if AHasBom then
        LBody := StripLead(ARaw, 2)
      else
        LBody := ARaw;
    feUtf8:
      if AHasBom then
        LBody := StripUtf8Bom(ARaw)
      else
        LBody := ARaw;
  else
    LBody := ARaw;
  end;

  case AEnc of
    feUtf8:
    begin
      AText := LBody;
      AOk := True;
    end;
    feUtf16LE:
    begin
      { 审查（2026-11-30，editor 批次3 medium）：**严格校验后才能 AOk**。
        旧实现恒 `AOk := True`，而 core 的 ERROR_MODEL L0 会把孤立代理项/截断
        尾映射成 U+FFFD ⇒ 一个 5 字节的 UTF-16LE 文件（BOM+2 字节字符+1 个残
        字节）解码为 "A"+U+FFFD，**AOk 仍为 True 且无任何提示**；保存时 U+FFFD
        被编码成 FF FD，**文件长度和内容都变了**——这正是「失败必须具名」被
        吞掉的场景。
        修法：把「宽容展示」与「可安全回写」分开 —— core `UTF16IsValid` 严格
        校验不合法即 `AOk := False`（`doc.pas:280` 据此 fail-soft 保留原稿、
        不把替换字符写回盘），合法才解码。
        空文视为合法（与 feGbk 分支同形）。 }
      LBytes := StringToBytes(LBody);
      if System.Length(LBytes) = 0 then
      begin
        AText := '';
        AOk := True;
        Exit;
      end;
      if not UTF16IsValid(LBytes) then
        Exit;                              { AOk 保持 False，调用方 fail-soft }
      AText := UTF16BytesToUTF8(LBytes);
      AOk := True;
    end;
    feUtf16BE:
    begin
      { 同上：严格校验后才 AOk。 }
      LBytes := StringToBytes(LBody);
      if System.Length(LBytes) = 0 then
      begin
        AText := '';
        AOk := True;
        Exit;
      end;
      if not UTF16BEIsValid(LBytes) then
        Exit;
      AText := UTF16BEBytesToUTF8(LBytes);
      AOk := True;
    end;
    feGbk:
    begin
      AText := GbkToUtf8(LBody);
      AOk := AText <> '';
      if LBody = '' then
        AOk := True;                     { 空文合法 }
    end;
    feLatin1:
    begin
      { 每字节 → U+00xx → UTF-8 两字节；ASCII 单字节原样 }
      System.SetLength(AText, System.Length(LBody) * 2);
      LI := 0;
      for LCh in LBody do
      begin
        if Byte(LCh) < $80 then
        begin
          Inc(LI);
          AText[LI] := LCh;
        end
        else
        begin
          Inc(LI);
          AText[LI] := AnsiChar($C0 or (Byte(LCh) shr 6));
          Inc(LI);
          AText[LI] := AnsiChar($80 or (Byte(LCh) and $3F));
        end;
      end;
      System.SetLength(AText, LI);
      AOk := True;
    end;
  end;
end;

procedure FileEncodeFromUtf8(const AUtf8: string; AEnc: TFileEncoding;
  AHasBom: Boolean; out AData: string; out AOk: Boolean);
var
  LBody: string;
  LBytes: TBytes;
  LI, LJ, LK: Integer;
  LB: Byte;
  LErrAt: SizeUInt;
begin
  AData := '';
  AOk := False;
  case AEnc of
    feUtf8:
    begin
      LBody := AUtf8;
      AOk := True;
    end;
    feUtf16LE:
    begin
      LBytes := UTF8ToUTF16Bytes(AUtf8);
      LBody := BytesToString(LBytes);
      AOk := True;
    end;
    feUtf16BE:
    begin
      LBytes := UTF8ToUTF16BEBytes(AUtf8);
      LBody := BytesToString(LBytes);
      AOk := True;
    end;
    feGbk:
    begin
      if not TryUtf8ToGbk(AUtf8, LBytes) then
        Exit;                            { 未映射码位：fail-soft }
      LBody := BytesToString(LBytes);
      AOk := True;
    end;
    feLatin1:
    begin
      { UTF-8 → Latin-1：U+00xx 回单字节；其余（含 ASCII 外的多字节码点）
        不可表示 → 失败 fail-soft，不静默丢字。预分配 + 单次写入 O(n)：
        结果长度 ≤ 输入（2 字节 UTF-8 → 1 字节 Latin-1）。
        复用 core TryUtf8Strict 单源做整体合法性校验：手写 2 字节解析
        只能看到 lead byte，畸形续字节/overlong 会被静默编成错字节
        （如 C2 'A' → 0x81、C0 80 → NUL）且伪装 AOk=True。严格校验
        失败即返回 False + 空输出，守住「失败不伪装成功」契约。 }
      LErrAt := 0;
      if not TryUtf8Strict(AUtf8, LErrAt) then
        Exit;
      System.SetLength(LBody, System.Length(AUtf8));
      LJ := 0;                           { 写出游标（0 基个数） }
      LI := 1;
      while LI <= System.Length(AUtf8) do
      begin
        LB := Byte(AUtf8[LI]);
        if LB < $80 then
        begin
          Inc(LJ);
          LBody[LJ] := AUtf8[LI];
          Inc(LI);
        end
        else if (LB and $E0) = $C0 then
        begin
          if LI + 1 > System.Length(AUtf8) then
            Exit;
          LK := ((LB and $1F) shl 6) or (Byte(AUtf8[LI + 1]) and $3F);
          if LK > $FF then
            Exit;
          Inc(LJ);
          LBody[LJ] := AnsiChar(LK);
          Inc(LI, 2);
        end
        else
          Exit;                          { 3/4 字节码点：Latin-1 不可表示 }
      end;
      System.SetLength(LBody, LJ);
      AOk := True;
    end;
  else
    Exit;
  end;
  if not AOk then
    Exit;
  { BOM 回填（该编码的 BOM；UTF-8 用 shared.text 同形） }
  case AEnc of
    feUtf16LE:
      if AHasBom then AData := #$FF#$FE + LBody else AData := LBody;
    feUtf16BE:
      if AHasBom then AData := #$FE#$FF + LBody else AData := LBody;
    feUtf8:
      AData := ApplyUtf8Bom(LBody, AHasBom);
  else
    AData := LBody;
  end;
end;

{ UTF-16 码元流是否「不像二进制」——审查（2026-11-30，editor 批次3 medium）。
  判据：零码元（U+0000）占比 <= 10%。真文本里 NUL 字符几乎不出现，而
  「FF FE 起头的任意二进制」剥掉 BOM 后往往是一大片零码元。
  这是 code-point 合法性之外的第二道闸——`00 00 78 00 00 00` 是合法
  UTF-16（3 个 NUL 字符），光靠 UTF16IsValid 放不过去。 }
function NotMostlyZeroWords(const ABytes: TBytes; ASwap: Boolean): Boolean;
var
  LI, LN, LWords, LZero: Integer;
  LB0, LB1: Byte;
begin
  LN := System.Length(ABytes);
  if (LN = 0) or ((LN and 1) <> 0) then
    Exit(False);
  LWords := LN div 2;
  LZero := 0;
  LI := 0;
  while LI < LN do
  begin
    LB0 := ABytes[LI];
    LB1 := ABytes[LI + 1];
    if ASwap then
    begin
      if (LB0 = 0) and (LB1 = 0) then
        Inc(LZero);
    end
    else if (LB1 = 0) and (LB0 = 0) then
      Inc(LZero);
    Inc(LI, 2);
  end;
  Result := LZero * 10 <= LWords;
end;

procedure FileReadFacts(const ARaw: string; out AHasNul, AValidUtf8: Boolean);
var
  LBytes: TBytes;
  LSwap, LValid16: Boolean;
begin
  { 五种检测编码全部可解码（Latin-1 兜底覆盖任意字节），故读面不再有
    「坏编码」——AValidUtf8 恒 True，eovBadEncoding 对桥读面不再触发。
    纯层仍保留 eovBadEncoding 供显式注入该旗标的调用方（门测/自定义窄口）。
    这里只做 binary 门所需的 UTF-16 BOM 前缀判据，不做整篇编码检测（那是
    FileShapeDecode 的单源职责），避免打开热路径重复整篇扫描。 }
  AValidUtf8 := True;
  if HasUtf16BomLE(ARaw) or HasUtf16BomBE(ARaw) then
  begin
    { 审查（2026-11-30，editor 批次3 medium）：**BOM 前缀不能豁免二进制门**。
      旧实现见 BOM 就 `AHasNul := False`，而二进制门唯一判据就是「含 NUL」
      ⇒ UTF-32LE 的 BOM 正是 `FF FE 00 00`、UTF-32BE 是 `00 00 FE FF`，任何
      以 FF FE / FE FF 起头的二进制都被判「非二进制」放行；保存时按 UTF-16
      整篇重写（加 BOM + 码元），**原文件不可恢复**。
      修法：BOM 之后做两道校验 —— ① UTF-32 BOM 显式识别；② 码元合法性
      （core `UTF16IsValid`/`UTF16BEIsValid`）+ 零码元密度（真文本里 U+0000
      几乎不出现）。任一不过即按普通字节流走 NUL 检查（二进制 → 拒开）。 }
    if (System.Copy(ARaw, 1, 4) = #$FF#$FE#$00#$00) or
      (System.Copy(ARaw, 1, 4) = #$00#$00#$FE#$FF) then
      LValid16 := False
    else
    begin
      LBytes := StringToBytes(System.Copy(ARaw, 3, MaxInt));
      LSwap := HasUtf16BomBE(ARaw);
      if LSwap then
        LValid16 := UTF16BEIsValid(LBytes)
      else
        LValid16 := UTF16IsValid(LBytes);
      if LValid16 then
        LValid16 := NotMostlyZeroWords(LBytes, LSwap);
    end;
    if LValid16 then
      AHasNul := False
    else
      AHasNul := System.Pos(#0, ARaw) > 0;
  end
  else
    AHasNul := System.Pos(#0, ARaw) > 0;
end;

end.
