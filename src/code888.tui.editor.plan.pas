unit code888.tui.editor.plan;

{**
 * E-EDITOR E-T4 — 编辑缝纯面：EditPlan 生成/校验/应用 + 增量 delta + atomic 范围。
 *
 * 借 grok-build `EditPlan+generation+validate` 形（`editor.rs`
 * `EditPlan{replaced_byte_range,replacement,removed_text,cursor_byte,affinity,
 * source_identity,source_generation}` + `validate_plan(StalePlan/InvalidRange/
 * RemovedTextMismatch/InvalidCursor)` + `apply_validated_plan→EditDelta`），
 * 经 Pascal 值语义重写，不搬运：identity/generation 为 QWord 单调计数，
 * 不复用 grok 的 Arc 身份；outcome 四值与 grok 同名同义。
 *
 * 纯函数，无 IO 无锁；调用方持有 identity/generation（buffer 装配侧），
 * 本单元只做判定与变换。cursor 语义：字节偏移，-1 = 保持。
 *}

{$mode objfpc}{$H+}

interface

type
  { 应用结果（与 grok EditOutcome 同名同义） }
  TEditPlanOutcome = (epoUnchanged, epoCursorOnly, epoTextOnly, epoTextAndCursor);
  { 校验错误（与 grok validate_plan 四错同义） }
  TEditPlanError = (epeNone, epeStalePlan, epeInvalidRange,
    epeRemovedTextMismatch, epeInvalidCursor);

  { 单次编辑计划（值语义；调用方整体传递，const 零拷贝） }
  TEditPlan = record
    ReplacedFrom: Integer;   { 0-based 字节偏移 }
    ReplacedLen: Integer;    { 被替换字节数 }
    RemovedText: string;     { 该区间期望文本（stale 检查） }
    NewText: string;         { 替换文本 }
    CursorByte: Integer;     { 应用后光标；-1 = 保持 }
    SourceIdentity: QWord;   { 发起时 buffer 身份 }
    SourceGeneration: QWord; { 发起时 buffer 世代 }
  end;

  { 增量结果（调用方只重排 Inserted 区间，不扫全文） }
  TEditDelta = record
    ReplacedFrom: Integer;
    ReplacedLen: Integer;
    InsertedFrom: Integer;   { 新文本中的偏移 }
    InsertedLen: Integer;
  end;

  { 原子不可分区间（@文件/paste 芯片：光标不可进入内部，替换范围与其
    相交即膨胀到其边界；借 grok atomic_byte_ranges 义） }
  TAtomicRange = record
    From: Integer;
    Len: Integer;
  end;

{ 构造替换计划（ACursor = -1 表保持；范围合法性由 Validate 复核） }
function EditPlanForReplace(AFrom, ALen: Integer; const ARemoved, ANew: string;
  ACursor: Integer; AIdentity, AGeneration: QWord): TEditPlan;

{ 校验计划相对当前内容是否仍可应用（四错与 grok validate_plan 同义） }
function EditPlanValidate(const APlan: TEditPlan; const AContent: string;
  AIdentity, AGeneration: QWord; out AErr: TEditPlanError): Boolean;

{ 校验 + 应用（失败返回 False + 错误码，内容不动；成功返回新文本 +
  增量 + 结果分类；AOldCursor = 应用前光标，用于 outcome 分类） }
function EditPlanApply(const APlan: TEditPlan; const AContent: string;
  AIdentity, AGeneration: QWord; AOldCursor: Integer; out ANew: string;
  out ADelta: TEditDelta; out AOutcome: TEditPlanOutcome;
  out AErr: TEditPlanError): Boolean;

{ atomic 范围膨胀：[AFrom, AFrom+ALen) 与任一原子区间相交即扩到其边界；
  返回是否发生膨胀（调用方据此重算 RemovedText 后再建计划） }
function EditAtomicExpand(const ARanges: array of TAtomicRange; AFrom, ALen: Integer;
  out AFrom2, ALen2: Integer): Boolean;

implementation

function EditPlanForReplace(AFrom, ALen: Integer; const ARemoved, ANew: string;
  ACursor: Integer; AIdentity, AGeneration: QWord): TEditPlan;
begin
  Result.ReplacedFrom := AFrom;
  Result.ReplacedLen := ALen;
  Result.RemovedText := ARemoved;
  Result.NewText := ANew;
  Result.CursorByte := ACursor;
  Result.SourceIdentity := AIdentity;
  Result.SourceGeneration := AGeneration;
end;

function EditPlanValidate(const APlan: TEditPlan; const AContent: string;
  AIdentity, AGeneration: QWord; out AErr: TEditPlanError): Boolean;
var
  LNewLen: Integer;
begin
  { 世代检查优先：buffer 已换代则范围/文本比对无意义 }
  if (APlan.SourceIdentity <> AIdentity) or
    (APlan.SourceGeneration <> AGeneration) then
  begin
    AErr := epeStalePlan;
    Exit(False);
  end;
  if (APlan.ReplacedFrom < 0) or (APlan.ReplacedLen < 0) or
    (APlan.ReplacedFrom + APlan.ReplacedLen > System.Length(AContent)) then
  begin
    AErr := epeInvalidRange;
    Exit(False);
  end;
  if System.Copy(AContent, APlan.ReplacedFrom + 1, APlan.ReplacedLen) <>
    APlan.RemovedText then
  begin
    AErr := epeRemovedTextMismatch;
    Exit(False);
  end;
  LNewLen := System.Length(AContent) - APlan.ReplacedLen +
    System.Length(APlan.NewText);
  if (APlan.CursorByte <> -1) and
    ((APlan.CursorByte < 0) or (APlan.CursorByte > LNewLen)) then
  begin
    AErr := epeInvalidCursor;
    Exit(False);
  end;
  AErr := epeNone;
  Result := True;
end;

function EditPlanApply(const APlan: TEditPlan; const AContent: string;
  AIdentity, AGeneration: QWord; AOldCursor: Integer; out ANew: string;
  out ADelta: TEditDelta; out AOutcome: TEditPlanOutcome;
  out AErr: TEditPlanError): Boolean;
var
  LTextChanged: Boolean;
  LCurChanged: Boolean;
  LNewCursor: Integer;
begin
  if not EditPlanValidate(APlan, AContent, AIdentity, AGeneration, AErr) then
  begin
    ANew := '';
    ADelta := Default(TEditDelta);
    AOutcome := epoUnchanged;
    Exit(False);
  end;
  ANew := System.Copy(AContent, 1, APlan.ReplacedFrom) + APlan.NewText +
    System.Copy(AContent, APlan.ReplacedFrom + APlan.ReplacedLen + 1,
      System.Length(AContent));
  ADelta.ReplacedFrom := APlan.ReplacedFrom;
  ADelta.ReplacedLen := APlan.ReplacedLen;
  ADelta.InsertedFrom := APlan.ReplacedFrom;
  ADelta.InsertedLen := System.Length(APlan.NewText);
  LTextChanged := (APlan.ReplacedLen > 0) or (System.Length(APlan.NewText) > 0);
  if APlan.CursorByte = -1 then
    LNewCursor := AOldCursor
  else
    LNewCursor := APlan.CursorByte;
  LCurChanged := LNewCursor <> AOldCursor;
  if LTextChanged and LCurChanged then
    AOutcome := epoTextAndCursor
  else if LTextChanged then
    AOutcome := epoTextOnly
  else if LCurChanged then
    AOutcome := epoCursorOnly
  else
    AOutcome := epoUnchanged;
  AErr := epeNone;
  Result := True;
end;

function EditAtomicExpand(const ARanges: array of TAtomicRange; AFrom, ALen: Integer;
  out AFrom2, ALen2: Integer): Boolean;
var
  I: Integer;
  LEnd, LTo: Integer;
begin
  AFrom2 := AFrom;
  ALen2 := ALen;
  Result := False;
  if ALen < 0 then
    Exit;
  LTo := AFrom + ALen;
  for I := 0 to High(ARanges) do
  begin
    if ARanges[I].Len <= 0 then
      Continue;
    LEnd := ARanges[I].From + ARanges[I].Len;
    { 相交（非仅端点相接）：替换区间与原子区间有重叠字节 }
    if (AFrom2 < LEnd) and (ARanges[I].From < LTo) then
    begin
      if ARanges[I].From < AFrom2 then
      begin
        { 左扩：右沿不动，长度补回左移量（否则右沿内缩丢区间） }
        ALen2 := (AFrom2 + ALen2) - ARanges[I].From;
        AFrom2 := ARanges[I].From;
      end;
      if LEnd > AFrom2 + ALen2 then
        ALen2 := LEnd - AFrom2;
      LTo := AFrom2 + ALen2;
      Result := True;
    end;
  end;
end;

end.
