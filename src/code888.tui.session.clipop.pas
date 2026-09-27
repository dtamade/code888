{ S45h —— 剪贴板编排（组合面）：通道配置落账 + 统一复制出口 + 反馈
  hint 瞬态。

  归属：从 `code888.tui.session` 搬出的**剪贴板编排**面（原拆分方案表
    刀 6 的 K 簇）。`code888.tui.session.clipboard` 是这套东西的**纯决策
    单源**（三分支判据 / 载荷上限 / 反馈文案 / TClipboard 构造）；本单元
    只持锁执行它给的那一个副作用。

  持有什么：两件剪贴板自持态——
    `FCfg`（TSessionClipboardCfg：Method + TmuxPassthrough；发布层注入
      Detect，默认 cmNone 静默）与 `FHint`（TSessionCopyHint：反馈文本 +
      过期时刻；状态行前插段）。
  不持有什么：复制发射钩子 `FCopySink`——它在 public 段有属性
    `CopySink`，public 面冻结 ⇒ 字段仍由会话侧持有，本单元只借它的**字段
    地址**（PTCopySink），nil 时按纯决策面的判定走 core 真发射。
    渲染时钟（NowSec）经窄口借，不转移所有权。

  纯度：三分支判据（TuiCopyDecide）、hint 文案（TuiCopyHintText/
    TuiCopyHintDelivered）、通道构造（TuiBuildClipboard）、Detect 落账
    （SessionClipboardCfgApply）、hint 写入/过期翻转全在
    `code888.tui.session.clipboard`；本单元零决策。
}
unit code888.tui.session.clipop;

interface

uses
  nextpas.core.base,
  nextpas.core.tui.clipboard,
  code888.tui.app.status,
  code888.tui.session.clipboard;

type
  { 复制发射测试钩子的**字段地址**（不是实例）——实例仍由会话侧持有，
    因为 public 面 `CopySink` 属性直读写那个字段。 }
  TCopySink = procedure(const AText: string) of object;
  PTCopySink = ^TCopySink;
  { 渲染时钟窄口（hint 写入要盖过期时刻戳；时钟本身仍归会话侧）。 }
  TNowSecFn = function: Double of object;
  { 复制 hint 只读投影（跨域窄口：状态条渲染面消费 Hint + 过期时刻）。 }
  TCopyHintFn = procedure(out AHint: string; out AUntilSec: Double) of object;

  TClipOpCtl = class
  public
    constructor Create(ASink: PTCopySink; ANowSec: TNowSecFn);
    destructor Destroy; override;

    { 刀 48：剪贴板设置注入（发布层 config 消费） }
    procedure ApplyCfg(const ASetting: TClipboardSetting);
    function Method: TClipboardMethod;
    procedure SetMethod(const AValue: TClipboardMethod);
    function TmuxPassthrough: Boolean;

    { hint 落账（新替旧；过期时刻 = 写入时钟 + 时长单源） }
    procedure SetHint(const AHint: string);
    function Hint: string;
    { 刀 50：hint 过期翻转——恰到期清空并返回 True 一次（loop 置重渲）。 }
    function AdvanceHint(ANowSec: Double): Boolean;
    { 跨域只读投影（状态条渲染面一次性取齐两件，避免两窄口） }
    procedure HintProj(out AHint: string; out AUntilSec: Double);

    { 统一复制出口：决策单源见 session.clipboard（TuiCopyDecide 三分支；
      grok ClipboardDelivery 语义）。持有者仅执行唯一副作用：
      reject → 落账取消 hint；sink → 钩子捕获 + 落账送达 hint；
      core → TClipboard 真发射 + 结果回填 hint。 }
    procedure Copy(const AText: string);

  private
    PSink: PTCopySink;
    FNowSec: TNowSecFn;
    FCfg: TSessionClipboardCfg;
    FHint: TSessionCopyHint;
  end;

implementation

constructor TClipOpCtl.Create(ASink: PTCopySink; ANowSec: TNowSecFn);
begin
  inherited Create;
  PSink := ASink;
  FNowSec := ANowSec;
  SessionClipboardCfgInit(FCfg);
  SessionCopyHintInit(FHint);
end;

destructor TClipOpCtl.Destroy;
begin
  inherited Destroy;
end;

procedure TClipOpCtl.ApplyCfg(const ASetting: TClipboardSetting);
begin
  { 装配注入单源见 session.clipboard（Apply 内聚 Detect + 落账）。 }
  SessionClipboardCfgApply(FCfg, ASetting);
end;

function TClipOpCtl.Method: TClipboardMethod;
begin
  Result := FCfg.Method;
end;

procedure TClipOpCtl.SetMethod(const AValue: TClipboardMethod);
begin
  FCfg.Method := AValue;
end;

function TClipOpCtl.TmuxPassthrough: Boolean;
begin
  Result := FCfg.TmuxPassthrough;
end;

procedure TClipOpCtl.SetHint(const AHint: string);
begin
  SessionCopyHintWrite(FHint, AHint, FNowSec());
end;

function TClipOpCtl.Hint: string;
begin
  Result := FHint.Hint;
end;

function TClipOpCtl.AdvanceHint(ANowSec: Double): Boolean;
begin
  Result := SessionCopyHintAdvance(FHint, ANowSec);
end;

procedure TClipOpCtl.HintProj(out AHint: string; out AUntilSec: Double);
begin
  AHint := FHint.Hint;
  AUntilSec := FHint.UntilSec;
end;

procedure TClipOpCtl.Copy(const AText: string);
var
  LCB: TClipboard;
  LHint: string;
begin
  case TuiCopyDecide(FCfg.Method, AText, (PSink <> nil) and (PSink^ <> nil),
    LHint) of
    ckeReject:
      begin
        SetHint(LHint);
        Exit;
      end;
    ckeSink:
      begin
        PSink^(AText);
        SetHint(LHint);
        Exit;
      end;
  end;
  LCB := TuiBuildClipboard(FCfg.Method, FCfg.TmuxPassthrough);
  SetHint(TuiCopyHintDelivered(FCfg.Method, AText, LCB.Copy(AText)));
end;

end.
