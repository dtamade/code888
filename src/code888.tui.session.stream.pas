{ 刀 10（S45o）—— 流式尾：增量投影的快/全路径判定 + 守卫记账。

  归属：从 `TuiSession` 下沉的**流式尾**面（session-split-plan 刀 10 第四刀）。

  持有什么：**什么都不持**。流式状态与投影源都靠形参传入。
  不持有什么：**帧投影本身**（`SetSnapshot` 那条全量路径仍在会话侧，它是
    组合根该有的）、以及快照的构造（`loop.services` 侧）。

  纯度：三条判据单源全在 `code888.tui.session.state` 的纯面
    （`SessionStreamSameTail` 尾同长 / `SessionStreamTailFast` 史稳+世代同 /
    `SessionStreamRemember` 守卫记账）。本单元只做「读状态 → 调纯面 → 落回
    状态 + 重投影 + 记账」这一串编排，**不复制任何判据**。

  **最容易踩的一条不变量**（随代码走的注记）：快路径判定**必须在覆盖尾之前**
  做。守卫存的是旧尾长，新尾长已变时再判恒假 ⇒ 快路径永不可达。所以
  `Tail` 里的顺序是「判 → 写尾 → 重投影 → 记账」，不是「写尾 → 判」。

  顺带清掉两条 t16 旧别名：`T16HistoryStable` 全仓零调用点（它自己的注记写着
  「COMPAT：一版过渡，下一 Phase 移除，外部勿新增调用」——本单元就是那一版
  过渡的下一 Phase）；`GuardStable` 唯一的调用者就是它，故一并删除。
  `T16Remember` / `GuardRemember` 是同一件事的两层别名，搬进来合成一个
  `Remember`。

  借用面只有两个字段，**不是为了凑 AppRenderParams 的形状**，是它真的只需要
  两条事实：`PStream` 每帧被回写故**按地址借**（按值拷会静默停在初值），
  `FModel` 是只读投影源故按值带。
}
unit code888.tui.session.stream;

interface

uses
  code888.session.core,
  code888.tui.scrollback.model,
  code888.tui.session.state;

type
  { 借用面的本地别名（类型跟着消费者走，刀 9 定的规矩）。 }
  { `TSessionSnapshot` 不从 `code888.tui.session.state` 白拿——它在那边是经
    `code888.session.core` 传递转出的，本单元直接引真身并自己声明别名：
    依赖写在明面上，比「靠白拿」少一层猜。 }
  TSessionSnapshot = code888.session.core.TSessionSnapshot;
  TSessionModel = code888.tui.scrollback.model.TScrollbackModel;
  TSessionStreamState = code888.tui.session.state.TSessionStreamState;
  PTSessionStreamState = ^TSessionStreamState;

  TStreamParams = record
    PStream: PTSessionStreamState; { 流式状态：每帧被回写，按值拷会停在初值 }
    FModel: TSessionModel;         { 投影源：世代号 + 尾回写 + 快照重投影 }
  end;

type
  TStreamCtl = class
  public
    { 流式尾推进：同长即稳态跳过；无基线只记尾；有基线则按「史稳 + 世代同」
      走末块增量快路径、否则全量回退。 }
    procedure Tail(const AParams: TStreamParams; const AThink, AText: string);
    { 守卫记账：把这条快照记进流式守卫（原 `GuardRemember` / `T16Remember`
      两层别名的合体）。 }
    procedure Remember(const AParams: TStreamParams;
      const ASnap: TSessionSnapshot);
    { 流式尾活性查询下沉（G14 第一刀：只搬家不改签名；纯面仍在 session.state）。 }
    function IsActive(const AStream: TSessionStreamState): Boolean;
  end;

implementation

procedure TStreamCtl.Tail(const AParams: TStreamParams;
  const AThink, AText: string);
var
  LFast: Boolean;
begin
  { tick 稳态同长即无增量：直接返回，禁全串比对（大流式每帧 O(total) 比较）。
    同长判定单源见 session.state（SameTail 纯面）。 }
  if SessionStreamSameTail(AParams.PStream^, AThink, AText) then
    Exit;
  if not AParams.PStream^.HasSnap then
  begin
    SessionStreamSetTail(AParams.PStream^, AThink, AText);
    Exit;
  end;
  { 史稳 + 世代同 → 快路径（末块增量）；否则全量回退。
    须在覆盖尾之前判定：守卫存旧尾长，新尾长已变时再判恒假，
    快路径永不可达；旧尾长下史稳才真表史稳（尾变预期内，不判尾）。
    判定单源见 session.state（TailFast 纯面）。 }
  LFast := SessionStreamTailFast(AParams.PStream^, AParams.FModel.Generation);
  SessionStreamSetTail(AParams.PStream^, AThink, AText);
  AParams.FModel.SetStreamTail(AThink, AText);
  AParams.FModel.ProjectSnapshot(AParams.PStream^.LastSnap);
  Remember(AParams, AParams.PStream^.LastSnap);
  if LFast then
    Inc(AParams.PStream^.Fast)
  else
    Inc(AParams.PStream^.Full);
end;

procedure TStreamCtl.Remember(const AParams: TStreamParams;
  const ASnap: TSessionSnapshot);
begin
  SessionStreamRemember(AParams.PStream^, ASnap, AParams.FModel.Generation);
end;

function TStreamCtl.IsActive(const AStream: TSessionStreamState): Boolean;
begin
  { G14 第一刀：只搬家不改签名；纯面仍在 session.state。 }
  Result := SessionStreamTailActive(AStream);
end;

end.
