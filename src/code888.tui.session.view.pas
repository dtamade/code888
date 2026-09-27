{ S45j —— 会话渲染面的**类型门面**（刀 8 拆分后的兼容桥）。
  原 3164 行 / 146 个纯函数已按关注点切进 16 个函数单元 + 1 个 seam
  契约单元：
    .geom（几何截断原语）/ .coord（视口坐标与跟随态）/ .fold（折叠投影）
    / .sel（选区判据）/ .hover（hover 命中与高亮）/ .frame（帧装配与视口）
    / .modal / .panel / .slash / .review / .picker / .subview / .status
    / .confirm / .anim / .image / .seam（view↔session 注入契约，纯类型）。
  **本单元零实现体**：146 个函数、5 个 geom helper、31 个真类型全部搬走。

  持有什么：31 个会话门面类型别名（叶单元类型的转出口，字段改名减 churn）
    + THoverTarget 的一行别名。
  不持有什么：任何判据、任何渲染、任何状态、任何实现。

  为何保留：12 个消费者按调用面各自 `uses` 窄单元，本单元是它们的
  类型来源；三仓一致结论是「类型跟着消费者走」，故刀 9 会让每个消费者
  改用本地别名直指叶单元、整个删掉本单元。
}
unit code888.tui.session.view;

{$mode objfpc}{$H+}

interface



uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.text,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.event,
  nextpas.core.tui.modifier,
  nextpas.core.tui.style,
  code888.protocol,
  code888.session,
  code888.tui.app,
  code888.tui.layout,
  code888.tui.theme,
  code888.tui.port,
  code888.tui.keybinds,
  code888.tui.review,
  code888.tui.scrollback.types,
  code888.tui.scrollback.model,
  code888.tui.selection,
  code888.tui.slash,
  code888.tui.render,
  code888.tui.scroll,
  code888.tui.tree,
  code888.tui.session.picker,
  code888.tui.session.input,
  code888.tui.session.export,
  code888.tui.session.state,
  code888.tui.complete,
  code888.tui.statusproc,
  code888.tui.app.status,
  code888.tui.img,
  code888.tui.app.view,
  code888.version,
  code888.tui.session.view.seam;

type
  { 会话门面类型转出口（与叶单元同 underlying 类型；session 接口保留
    叶单元直引保绿，此处别名仅供字段改名减少 churn，不作 uses 收敛口）。 }
  TSessionTheme = code888.tui.theme.TTuiTheme;
  TSessionModel = code888.tui.scrollback.model.TScrollbackModel;
  TSessionRenderer = code888.tui.render.TScrollbackRenderer;
  TSessionSelection = code888.tui.selection.TTextSelection;
  TSessionSlashGroup = code888.tui.slash.TuiSlashGroup;
  TSessionSlashGroupArray = code888.tui.slash.TuiSlashGroupArray;
  TSessionCommandMeta = code888.tui.slash.TuiCommandMeta;
  TSessionCommandMetaArray = code888.tui.slash.TuiCommandMetaArray;
  TSessionScrollHit = code888.tui.scroll.TuiScrollHit;
  TSessionScrollCtrl = code888.tui.scroll.TuiScrollCtrl;
  TSessionScrollRegion = code888.tui.scroll.TuiScrollRegion;
  TSessionScrollState = code888.tui.scroll.TuiScrollState;
  TSessionRenderMermaid = code888.tui.scrollback.types.TRenderMermaid;
  TSessionFoldOptions = code888.tui.scrollback.types.TScrollbackFoldOptions;
  TSessionBlock = code888.tui.scrollback.types.TScrollbackBlock;
  TSessionCompletionArray = code888.tui.complete.TCompletionEntryArray;
  TSessionCompleteDirArray = code888.tui.complete.TDirEntryArray;
  TSessionCompleteEntryArray = code888.tui.complete.TSessionEntryArray;
  TSessionStatusRunner = code888.tui.statusproc.TStatusCmdRunner;
  TSessionLayout = code888.tui.layout.TTuiLayout;
  TSessionResponseTree = code888.tui.tree.TResponseTree;
  TSessionNavTicks = code888.tui.tree.TNavTickArray;
  TSessionReqState = code888.tui.scrollback.types.TReqSpanState;
  TSessionTodoArray = code888.tui.app.TTodoItemArray;
  TSessionDiffItem = code888.tui.tree.TuiDiffItem;
  TSessionDiffStats = code888.tui.tree.TuiDiffStats;
  TSessionKeybinds = code888.tui.keybinds.TKeybindMap;
  TSessionRootIds = code888.tui.tree.TuiRootIdArray;

const
  kMouseWheelLines = CODE888_TUI_SCROLL_WHEEL_LINES;

{ 单击定位装配（与 ModalActionAtRow 旧内联一致；返回动作码；
  0=无操作/已内部处理；AMermaid=复制源码载荷；AFoldToggle=折叠切换源；
  ANode=复制节点标签；ARootOpen=开模态根 Id。调用方据码执行唯一副作用——
  view 不直引 clipboard/dispatch，消单元循环）。 }

type
  { S45j：THoverTarget 归 seam（view↔session 共享词汇），此处留别名保 public 面不变。 }
  THoverTarget = code888.tui.session.view.seam.THoverTarget;

implementation

end.
