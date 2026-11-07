# TUI 四子域 allowlist（tui-allowlist）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**
> 来源：`docs/plans/five-phase-89ebc79139045f9fdf4351c9433fa4b6.md` §3
> （`core(app/loop/port/facade/launch)←view(...)←session(session.*)←feature(...)；逆链必红`）。
> 行为判定以 `scripts/check-modules.sh`（`tui_denied()`/`tui_dom()`）exit code 为准，本文只注映射。
> 范围：只做守护口径落盘，不改 `src/` 语义与物理布局（平铺 `src/*.pas` 不动，unit 名不变）。
> 61 单元：`modal` 为模态可复用外壳（view 叶，仅 `theme/scroll` + core.tui，无滚动自研）。

## 1. 四子域清单（104 文件全覆盖，2026-10-01 实测含 M-memo 3 单元；101 基线见 G16 2026-09-30 实测；分组口径同 §2 守护矩阵）

- `core(12+3)`：`code888.tui.app`、`app.status`、`app.view`、`loop`、`loop.services`、
  `port`、`facade`、`launch`、`launch.policy`、`runtimeport`、`runtimeport.cells`、`foldpersist`、
  `themeconfig`
  （+ `memo` codec 纯面、`memostore` 落盘桥：M-memo 新增，同 core-base 内聚，
  `port/foldpersist` 同列；`runtimeport` 零改，行数封顶 1800 保持；W1 新增
  `themeconfig` 主题持久化桥，同 core-base 内聚）
- `view(22+1)`：`blockrender`、`dirty`、`input`、`layout`、`modal`、`render`、`render.row`、`rowrender`、`review`,
  `scroll`、`scrollback.compat`、`scrollback.layout`、`scrollback.mermaid`、
  `scrollback.model`、`scrollback.projection`、`scrollback.types`、`scrollback.viewport`、
  `selection`、`terminal`、`tree`、`tree.nav`、`tree.tokens`（+ `sessiontree.view` 左栏绘制叶，按实现归 view）
- `session(10+19)`：`session`、`session.clipboard`、`session.composer`、`session.derive`、
  `session.export`、`session.input`、`session.mermaid`、`session.picker`、
  `session.state`、`session.view`（聚合口）+ `session.commands/clipop/pickerctl/pointerctl/keyroute/stream/tree/review/statusbar/subviews/frame/fold/escarm/navring/paste/completion/nodemodal/memoctl/loop.services直连`（S 切片下沉，聚合内聚；G16 补登记 `paste/completion/nodemodal` 三单元，`ls` 实测 101；M-memo 新增 `memoctl`）
- `session.view(22 二级)`：`seam/frame/coord/geom/hover/sel/anim/confirm/modal/commands/problems/picker/slash/status/subview/image/question/plan/permission/review/panel/fold`（T4 裁决对象，见 `docs/tui/view-ruling.md`；单源委托保留，纯透传壳删除）
- `session.view.approval` 新增（T4 泛化真源；`question/plan/permission` 各一行转发 + deprecated，REMOVAL_IN 0.2.0；渲染仍走 `view.confirm`；T-51b 起 `ConsentLegible`/`ConsentCanAccept` 直取 `shared.consent`，不再拉入 `workspace.permission`）
- `feature(18+mermaid6)`：`mermaid`、`mermaid.canvas`、`mermaid.draw`、`mermaid.graph`、
  `mermaid.layout`、`mermaid.model`、`mermaid.render`、`syntax`、`complete`、`slash`、
  `motion`、`statusproc`、`theme`、`img`、`link`、`keybinds`、`escape`、`clipimage`、`editor.lsp`（T6.0 LSP 窄口纯契约）、`editor.diagnostics`（T6.2 L1 纯诊断模型：publishDiagnostics→跨行 UTF-16 range→UTF-8 字节/severity/source/code，per-file 整组替换+帽，零 IO/线程）、`editor.lsp.hover`（T6.3 L3 hover/签名纯解析叶：MarkupContent/MarkedString/数组归一 + UTF-16 参数偏移切片，零 IO/线程/状态）、`editor.problems`（T6.2 L3 问题面板纯模型：store 组 API O(n) 快照/severity 位图/稳定排序/位置索引环绕/URI→路径/行文，零 IO/线程）、`lsp.bridge`（T6.1 L4 编辑器语义桥：UTF-16/影子文档/能力/重放；+ `cliptext` 文链伴生，按实现归 feature；+ `udssnap` L1 UDS 快照订阅客户端面，D2 新增，只读使用 server.udsrpc/discover/rpc/client，不改 server 行为；D-UDS-L1 起含启动决议 `TuiUdsResolveSock/UdsLocalToken` + 节流 `TuiUdsPollDue` + 跟随轮询 `TuiUdsPollFollow` 三薄 helper，消费方为 `launch/loop.services`，仍禁第二处 server 引用）
- 总数：`ls src/code888.tui.* | wc -l` = 139（T6.2 L3 实测 2026-11-06；`wc -l src/code888.tui.*.pas` 合计 82684 行；最大 `session:3668/session.editor:3653/runtimeport:3641`）；G16 基线冻结见 `docs/tui/T0-baseline.md`。

归属注：`foldpersist` 为 `port` 底座归 `core-base`；`memo` codec 纯面与
`memostore` 落盘桥同列归 `core-base`（M-memo 新增，仅依 `port/foldpersist`
同列与 core 门面，`runtimeport` 零改）；`app.status`/`app.view` 零依赖类型叶归
`core-base`；`launch.policy` 归 `core-base`（T-51b 实测 uses：`config` + `shared.permissionprofile`
纯词面，无 IO；tui 子域判据只看 tui→tui 边，跨域边落 layer/allowlist）；`runtimeport.cells` 仅依 `port/foldpersist`
归 `core-base`；`clipimage` 为 `img` 管线伴生（仅 `session.view` 消费、无出站）归 `feature`；
`scrollback.mermaid` 名含 mermaid 但实现依 `feature/mermaid`，按实现归 `view`（投影层）。

## 2. allowlist 矩阵（`tui_denied()` 可执行版）

- `core-base(9)`（`port/foldpersist/memo/memostore/themeconfig/app.status/app.view/launch.policy/runtimeport.cells`）：
  仅允 `core-base` 内聚；`→view/session/feature/app/装配顶` 一律红（叶须守叶）。
- `app(1)` 中枢：允 `core-base/view/feature`；禁 `→session.*` 与 `→装配顶`
  （`loop/loop.services/launch/facade/runtimeport`），防 `app↔session` 成环。
  现状 `app→escape/scrollback.types` 为中枢→叶合法。
- `view(22)`：允 `core-base/view/feature`；禁 `→session.*` 与 `→app/装配顶`。
  现状 `input→port`（叶→底座）、`render→img/syntax/theme`（投影→原语）、
  `modal→theme/scroll`（外壳→原语/滚动）、`session.view→modal`（聚合→叶）合法；
  `view→session` 缺席故禁后仍绿。
- `session(10)` 聚合：允 `core-base/app/view/feature/session`；
  禁 `→装配顶`（`loop/loop.services/launch/facade/runtimeport`，`app` 除外）。
  现状 `session→app/port/layout/render/theme` 合法；`session→launch/loop` 缺席故禁后仍绿。
- `feature(18)`：允 `core-base/view/feature`；禁 `→session.*` 与 `→app/装配顶`。
  现状 `keybinds→input/port`（键位→视图/底座）、`theme→syntax`（同域）合法；
  `feature→session` 缺席故禁后仍绿。
- 装配顶`(5)`（`loop/loop.services/launch/facade/runtimeport`）：允全向
  （由下三域禁回指保证无环）。现状 `launch/loop→session`、`facade→launch` 合法。

`view↔feature` 双向为例外而非逆链：`view→feature`（渲染取原语）与
`feature→view`（仅 `keybinds→input` 一边）同为叶间协作，子域级同列允许；
真正的逆链是叶回指聚合（`view/feature→session`）与聚合回指装配
（`session→装配顶`）及底座外溢（`base→外`），必红。

**跨域例外（T-51b 登记）**：`tui_denied()` 只判 tui→tui 边；以下两条跨域边由
`scripts/module-allowlist.txt` 语义行登记（理由 + 到期），默认硬门下逐边校验：

- `tui.runtimeport → workspace.git`：状态条只读发现/差异（registry tui 行允许）；收窄经 runtime 快照面待 T-53，到期 `2026-12-31`。
- `tui.udssnap → server.{rpc,client,discover,udsrpc,tcprpc}`：D2 L1 只读 UDS 快照订阅客户端（TC-DEP-003），到期 `-`（随设计存续）。

## 3. 反例清单（逆链必红，还原后须绿）

- `view→session`：`scrollback.types→session`、`render→session.view`
- `feature→session`：`theme→session`、`keybinds→session`
- `view/feature→装配`：`input→launch`、`render→loop`
- `session→装配顶`：`session.view→launch`、`session→loop`
- `base→外`：`port→session`、`port→render`
- `app→聚合/装配`：`app→session`、`input→app`（`view→app`）

## 4. 正常链（须绿）

- `session→render/theme`、`session.view→theme`、`render→syntax`、
  `keybinds→port`、`launch→session`、`loop→session`、`app→scrollback.types`

## 5. 验证

1. `sh scripts/check-modules.sh; echo $?` 须 `0`（`TUI-SUB-DEP` 为空）。
2. 反例：临时给任一 `view/feature` 加 `uses code888.tui.session`（或 `session` 加
   `uses code888.tui.launch`），脚本须非 `0` 且报 `TUI-SUB-DEP`；还原后重跑须 `0`。
3. `make test-tui` 绿；`time sh scripts/check-modules.sh` 与
   `docs/plans/layer-mapping.md` §8 基线差 `≤20%`（TUI 热路径零改，脚本仅增 `case` 分支）。
4. `sh scripts/module-allowlist-regen.sh --check` 须 `0`（T-51b：body 与当前 uses 图一致；
   语义例外仍命中实测边，死例外/漂移即非零）。

- `feature` 增补：`code888.tui.settings`（U4 设置注册表，feature 域纯单元，供 view/modal 消费）
- `feature` 增补：`code888.tui.filepane`（FM 文件面薄适配，feature 域纯单元：模型 + 装配，零通用树库；供 session.frame/panel 消费，渲染经 core `widget.file_tree`）
- `feature` 增补：`code888.tui.editor`（E2-T1/T3.1 编辑状态机门面：继承链对外唯一入口，键路 `KeyOp` + 旧公共符号别名/纯函数转发；零 I/O 零线程；供 session.editor 编辑页控制与 loop 高亮泵直取消费）
- `feature` 增补：`code888.tui.editor.document`（T3.1 文档层：buffer/脏态机/`TFileShape`/高亮升级面/行几何；打开·保存·外编单源）
- `feature` 增补：`code888.tui.editor.findbar`（T4.1 查找栏纯模型：薄封装 core `TLineEdit` 的键路/历史/标志/鼠标/粘贴，零命中扫描/零栏文格式化；uses 仅 `nextpas.core.tui.event` + `nextpas.core.tui.widget.lineedit`；`session.editor` 单向消费，`TEditorBarKind` 唯一声明下沉此处并以类型别名+const 转发导出）
- `core` 域 `code888.tui.runtimeport`→`feature` 域 `editor.encoding` 与 `session.editor`→`editor.findbar` 均为装配顶允许的单向边（T4.7/T4.1，feature 域禁回指装配顶保证无环）
- `feature` 增补：`code888.tui.editor.keytables`（T4.8 行命令扩展/回退两套键表纯单元：`ExtendedCharCommand`/`FallbackCommand`/`EditorCommandOfEx`/`EditorCommandOf` + `CtrlLetterIs` 单源；实测 uses 仅 `code888.tui.editor.doc` + `nextpas.core.tui.event`，零 IO；`editor.command` 转发，避免其超 800 行结构门）
- T4.8 底层下沉：`TEditorCommand`/`TEditorKeyTable` 枚举唯一声明移到 `code888.tui.editor.doc`（最底层纯层），`editor.command`/`editor` 门面以类型+const 别名导出（T3.5 同形，公共 API 零改），避免 `document↔command` 循环依赖；`tui.loop` 新增对 `editor.doc` 的单向边（装配点映射 `TTermKeyTable→TEditorKeyTable`）
- `feature` 增补：`code888.tui.editor.encoding`（T4.7 编码检测/转码纯层：`TFileEncoding` 五值 + `FileDetectEncoding`/`FileDecodeToUtf8`/`FileEncodeFromUtf8`/`FileReadFacts`；实测 uses 仅 `code888.shared.text` + `nextpas.core.base`/`bytes.ops`/`text.utf8`/`text.utf16`/`encoding.gbk`，零 code888 深依赖；供 `editor.doc` 装配形状单源 + `runtimeport` 读面事实消费）
- `core` 域 `code888.tui.runtimeport` 新增对 `feature` 域 `code888.tui.editor.encoding` 的单向依赖边（T4.7 读面 `FileReadFacts`；装配顶允许全向，由 feature 域禁回指装配顶保证无环）
- `feature` 增补：`code888.tui.editor.wrap`（T3.1 软换行几何：断点缓存/视觉段/页顶段钳制）
- `feature` 增补：`code888.tui.editor.view`（T3.1 视口层：滚动/页顶跟随/视口映射/光标选区读口）
- `feature` 增补：`code888.tui.editor.command`（T3.1 编辑语义：插入/删除/缩进/行命令）
- `feature` 增补：`code888.tui.editor.mouse`（T3.1 视觉寻址：保列上下移动/选区锚反推）
- `feature` 增补：`code888.tui.editor.navstate`（T4.6 导航态纯数据层：命名寄存器 `a-z` / mark `(path,byte)` / jumplist 环形前后游标 + `nextpas.core.json` 协议序列化；实测 uses `nextpas.core.base` + `json`/`value`/`builder`，零 code888 依赖、零 IO，供 `tui.session.editor` 持有）；R924 起 `tui.session.editor` 消费（新增两条 feature 边），`tui.session` 经 `EditorNavJson/RestoreEditorNav` 转存，`tui.loop.services` 经 `IFoldPort` QI 得 `INavPort` 做指纹 diff，`tui.runtimeport.cells` 经 `NavCacheLoad/Save` 落 `editor-nav.json`
- `feature` 增补：`code888.tui.editor.navkey`（T4.6 导航前缀键纯判据：`TEditorNavPending` 一拍态 + `EditorNavKey` 打表；实测 uses 仅 `nextpas.core.tui.event`，零 code888 依赖，供 `tui.session.editor` 键路消费）
- `feature` 增补：`code888.tui.lex`（T3.3 词法判据单源：ASCII 标识符谓词 + `TTuiLexSpec` 参数化字符串/注释扫描状态机，Pascal/C-like/Hash/SQL/HTML/纯文本六张规格表；实测 uses 为空（零 code888/core 依赖），纯函数零分配零 I/O；供 `tui.syntax`/`editor.doc`/`editor.find`/`editor.complete`/`editor.pair` 消费，T3.4 语言表下沉 core 后本单元只换表源）
- `feature` 增补：`code888.tui.editor.pair`（T3.1 E6-A 自动配对：成对插入/空对退格/选区包裹）
- `feature` 增补：`code888.tui.editor.decor`（T3.1 行装饰：变更标记/括号匹配/查找替换状态）
- `feature` 增补：`code888.tui.editor.doc`（E-EDITOR E-T1 编辑产品面纯判据：打开门 + 脏态机 + 外部回退，含 EOL/BOM 往返面；T3.3 起 uses `code888.version` + `code888.tui.lex`，零 I/O；T3.5 起打开裁决单枚举 `TEditorOpenVerdict` 的唯一声明在此）
- `feature` 增补：`code888.tui.editor.highlight`（E-EDITOR2 E-T2 两阶段高亮装配纯面：首屏 `tui.syntax.TokenizeLine` + 文档域异步升级；实测 uses `code888.version` + `code888.tui.syntax` + core `tui.widget.input_editor`/`tui.widget.syntax`）
- `feature` 增补（T3.4）：`code888.tui.syntax` 新增 core 边 `nextpas.core.tui.langspec`（16 语言规格表/检测/关键字判定/表驱动高亮器）与 `nextpas.core.tui.widget.syntax`（`NewLangSpecHighlighter` 工厂 + 值类型别名；`tui.syntax.base` 由 core 内部消费）；`code888.tui.editor.highlight` 的 8 个新语言升级面对位同一工厂，core 边集合不变
- `feature` 增补：`code888.tui.editor.options`（E4 编辑器可定制层纯选项单元：`TTuiEditorOptions` + 默认/归一/钳制/颜色解析，区间常量与 `version`/`selection` 单源对齐；实测 uses `code888.tui.selection` + core `text`/`tui.base`/`tui.color`，零 I/O；供 `tui.launch` 解析装配与 `tui.session.editor` 消费）
- `feature` 增补：`code888.tui.editor.complete`（E5 编辑智能纯单元：token 判定 + 前缀/CI/模糊评分 + 缓冲扫描/快照过滤 + 替换区间 + 参数提示解析；实测 uses core `base`/`text.ascii`/`text.conv`，零 I/O 零线程；供 `tui.session.editor` 弹层与页脚参数提示消费）
- `feature` 增补：`code888.tui.editor.diagnostics`（T6.2 L1 纯诊断模型；T6.2 L2 起 `tui.session.editor` 单向消费：绑定 URI、publish 过滤、sign E/W/I/H、正文 severity 下划线；store 零 code888 依赖，页面经 `IInputEditor` 行表回调换算字节，不建第二套行表）
- `feature` 增补：`code888.tui.editor.problems`（T6.2 L3 问题面板纯模型；`session.editor` 单向消费 + `session.view.problems` 纯绘制：severity 位图过滤、稳定排序/位置索引环绕、file:// URI→路径、选中/跳转目标；零 IO/线程、零 TUI 状态）
- T7 深用守卫（`check-modules.sh` 失败码 `T7-EDITOR-DEEP`）：`tui.editor.*` 家族禁 `workspace.git`/`provider.*`/`runtime.*` 深依赖，R27 实测零命中已锁死；判据 `grep -rn "workspace\.git" src/code888.tui.editor.*.pas` 零检出（见 `docs/remediation.md` T7「禁 workspace.git 实现/深引 runtime/provider http」）
