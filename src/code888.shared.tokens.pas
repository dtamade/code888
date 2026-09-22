unit code888.shared.tokens;

{**
 * Token 紧凑串共享单源（S42 half-up；tui.tree.tokens 与 server.superset 唯一入口）。
 * 阈值单源 CODE888_TUI_TOKENS_D1..D4（见 code888.version）；纯函数，无 IO。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.text.conv,
  code888.version;

{ token 紧凑展示（对齐 codex helpers.rs：≥1000 就近舍入 half-up，分级 K/M/B/T；
  999999 → '1000K' 属预期进位；负值钳 0） }
function FormatTokensCompact(const AValue: Int64): string;

implementation

{ 纯整数 half-up，避免 FPU 平局模式不确定性；单源 CODE888_TUI_TOKENS_D* }
function FormatTokensCompact(const AValue: Int64): string;
const
  kD1 = CODE888_TUI_TOKENS_D1;
  kD2 = CODE888_TUI_TOKENS_D2;
  kD3 = CODE888_TUI_TOKENS_D3;
  kD4 = CODE888_TUI_TOKENS_D4;
var
  LDiv, LV: Int64;
  LInt, LDec, LTenth: Int64;
  LSuffix: string;
begin
  if AValue <= 0 then
    Exit('0');
  if AValue < kD1 then
    Exit(IntToStr(AValue));
  LSuffix := 'K';
  LDiv := kD1;
  if AValue >= kD4 then
  begin
    LSuffix := 'T';
    LDiv := kD4;
  end
  else if AValue >= kD3 then
  begin
    LSuffix := 'B';
    LDiv := kD3;
  end
  else if AValue >= kD2 then
  begin
    LSuffix := 'M';
    LDiv := kD2;
  end;
  { 小数位：值 ≥ 100*LDiv→0 位；≥10*LDiv→1 位；否则 2 位 }
  if AValue >= 100 * LDiv then
    LV := (AValue + (LDiv div 2)) div LDiv
  else if AValue >= 10 * LDiv then
    LV := (AValue * 10 + (LDiv div 2)) div LDiv
  else
    LV := (AValue * 100 + (LDiv div 2)) div LDiv;
  { LV 现在带 d 位小数（d=0/1/2）的整数；拆整数与小数部分 }
  case LDiv of
    kD2, kD3, kD4:
      if AValue < 100 * LDiv then
      begin
        { d=1（值 [10,100)*LDiv） 或 d=2（值 <10*LDiv） }
        if AValue < 10 * LDiv then
        begin
          LInt := LV div 100;
          LDec := LV mod 100;
          LTenth := LDec mod 10;
          if LTenth = 0 then
            LDec := LDec div 10;
          Result := IntToStr(LInt);
          if LDec <> 0 then
          begin
            { 保持 2 位小数时 LDec<10 须左补零（closeout issue 1：1050→'1.05K'） }
            if (LTenth <> 0) and (LDec < 10) then
              Result := Result + '.0' + IntToStr(LDec)
            else
              Result := Result + '.' + IntToStr(LDec);
          end;
        end
        else
        begin
          LInt := LV div 10;
          LDec := LV mod 10;
          Result := IntToStr(LInt);
          if LDec <> 0 then
            Result := Result + '.' + IntToStr(LDec);
        end;
      end
      else
        Result := IntToStr(LV);
    else
      { LDiv = kD1（值 [1000,1e6)），同 0-2 位逻辑 }
      if AValue >= 100 * LDiv then
        Result := IntToStr(LV)
      else if AValue >= 10 * LDiv then
      begin
        LInt := LV div 10;
        LDec := LV mod 10;
        Result := IntToStr(LInt);
        if LDec <> 0 then
          Result := Result + '.' + IntToStr(LDec);
      end
      else
      begin
        LInt := LV div 100;
        LDec := LV mod 100;
        LTenth := LDec mod 10;
        if LTenth = 0 then
          LDec := LDec div 10;
        Result := IntToStr(LInt);
        if LDec <> 0 then
        begin
          { 保持 2 位小数时 LDec<10 须左补零（closeout issue 1：1050→'1.05K'） }
          if (LTenth <> 0) and (LDec < 10) then
            Result := Result + '.0' + IntToStr(LDec)
          else
            Result := Result + '.' + IntToStr(LDec);
        end;
      end;
  end;
  Result := Result + LSuffix;
end;

end.
