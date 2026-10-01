# G21 补全后台化附录草稿（Wave 3，G17 合拢前草稿）

> 状态：附录草稿，供 Wave3 CONTRACT 写者 G17 合拢进 CONTRACT 主节。
> 本刀禁碰 `CONTRACT.md` 主节、禁碰 `tui.session.{nodemodal,keyroute}`（G17 范围）
> 与 `render*/loop*/modal/tree*/img*`。前置 G14/G15 已完成。
> 落点：`src/code888.tui.complete.pas` + `src/code888.tui.session.picker.pas`
> + 门测 `tests/tui/test_complete.lpr`；`slash`/`session.view.picker` 本刀零改
> （复用既有面，见 §4）。

## 1. 三仓对照（关键设计，借鉴/拒绝/理由；实现不 uses 三仓）

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 后台取数 | frame_requester 多请求合一次刷新 | Effect 纤程挂起（运行时调度） | nucleo daemon + channel + poll 非阻塞（后台 glob/历史搜索） | 取 grok 形：注入侧后台 glob + channel + poll；取 codex 一则：连发合并一次取数（Sent 合并）；拒 opencode 纤程模型（Pascal 经 core.thread，忌全量锁 UI） |
| 补全下拉可视 | 长列表键盘导航 | 下拉组件 | 三套补全下拉 MAX_VISIBLE_ROWS=6 | 取 grok 6 行：文件 picker 可视 `kFilePickerVisRows=6`；补全面板 `PICKER_COMPLETE_MAX=10` 为补全形态，不复用 |
| 符号源 | 未定位对等面 | lsp.ts 九操作（符号源语义可学） | lsp 全栈（主借鉴源） | 符号源只读消费落 core（GQ2），本仓零第二套实现 |

## 2. 后台化语义（G21）

- 两态机（与 `ckPath` `DirPending/DirSent` 同族）：`FilePending`（后台在飞）
  + `FileSent`（请求已发）。`SetFiles` 后 `Sent=True` 常置为已加载标，
  空表亦不再重发；`NeedsFetch = Pending 且未 Sent`（O(1)，无 IO 无锁）。
- channel + poll（Pascal 经 `core.thread`）：缝 `ICompletePumpSubmit`
 （provider K70 同形，只说往哪投，不说用哪个池）+ 生产适配
  `CompletePumpFromPool`（经 `core.thread.intf` `IThreadPool.SubmitDirect`）。
  低层 complete 不持池实例；UI 侧 `Poll` 为 TryReceive 形非阻塞取
  （未 Pending 或 `AHasFiles=False` 即 False 立返；True 即交付后 True）。
  锁只在后台投递侧，UI 线程不持桥锁做 filter（忌全量锁 UI）。
- 防抖 50ms 保持：`TUI_COMPLETE_SUBSTRING_DEBOUNCE_MS=50` + 
  `TuiCompletionSubstringReady` 既有门不变；后台就绪后同步内存 filter 仍走
  前缀恒前 + 子串兜底两腿。
- `@` 文件词行为不变：token（词首 `@`，`ALen>=2` 为 `ckFile`，单 `@` 为
  `ckNone` 零噪音）+ filter（去首 `@`）+ 写出（与 `csPath` 同语义保留目录基）
  + `Source=csFile`/`Detail='file'` 不补尾部 `/`，全部不变。
- 既有四源行为不变：`csCommand/csPath/csSession/csPrompt` 构建与截断不变；
  新源（后台 glob 文件表）只增候选，不重排既有（见 §3）。

## 3. 排序口径（冻结，G17 合拢时原文入 CONTRACT）

1. 命令：表序即分组序（`TuiSlashCommands` 序），fuzzy 命中保序，截断保序。
2. 路径：前缀恒前，子串仅前缀零命中兜底；目录补尾部 `/`；输出槽 64 写满即停，
   前缀腿在前（截断保前缀）。
3. 文件：与路径腿同契约（前缀恒前 + 子串兜底；`TuiPrefixNorm/TuiSubstringNorm`
   复用）；写出即完整相对路径，不补尾部 `/`。
4. 会话：输入序 = 最近更新序；Id 或标题任一前缀命中；写满即停保新。
5. 提示词：并入 `ckSession` 分支，位于会话候选之后（全局内置库，不依赖注入）。
6. 后台只增：文件表就绪前后既有四源相对序不变；文件候选插 `csPath` 之后，
   不抢占命令/路径/会话/提示词既有位置；64 槽截断保序。
7. 面板：`CODE888_TUI_PICKER_COMPLETE_MAX=10` 为补全形态上限（取面板前 10）；
   文件 picker 可视 6 行（§4）不复用此值。

## 4. 文件 picker 复用（G21）

- 分组：`TuiFilePickerGroups` 单组全 0（与 Filtered 等长），经
  `TuiPickerDisplayModel` 复用显示行模型（组头一行 + 条目随后）。
- 过滤：`TuiFilePickerFilteredIndices` 判据复用 `TuiPickerRowMatches`
  （文件无标题列故标题传 `''`）；小写列经新增 `TuiFilePickerBuildLowerFiles`
  纯构造（与 `TuiPickerBuildLower` 同契约）。
- 行文本：标题 = 全路径（`TuiPickerDisplayTitle` 空标题回落，不另起行函数）；
  meta = 目录前缀（`TuiFilePickerMetaText` 经 core `fs.path.FsPathDir` 纯串，
  `'.'` 回落 `''`，零 IO）。
- 预览：纯面不做 IO；调用方经 core.fs 读入后截断至 `TuiFilePickerPreviewCap`
  再调 `view.picker.SessionViewPickerPreviewRows` 既有绘制（与
  `SessionViewPickerListRows` 同框装配）。行数上限缺省 6 行对齐 grok
  `MAX_VISIBLE_ROWS`（`kFilePickerVisRows=6`；`slash` 与 `view.picker` 本刀零改，
  复用既有面）。
- 滚动：`TuiPickerDisplayModel`（窗无关）+ `TuiPickerClampTop(…, 6)`
  （窗参数化；`TuiPickerFollowTop` 为会话 10 行窗特化，本面不用）。

## 5. LSP 符号缺（GQ2 登记，本仓禁第二套实现）

- 审计（T0 基线）：core 内未见 TUI 可用符号面；tools 侧 LSP stdio 服务器启停
  经 `core.process` 为执行面，符号消费面缺。
- 去向：进 core 反哺队列 GQ2（bridge §6.10：消费方 `tui.complete`，待审计，
  缺则排队；仓内禁第二套实现）。G21 后台 glob 两态机为第一符号无关源，
  LSP 符号为第二源（后继凭本登记重开）。
- 本刀零实现：`grep -rn "workspaceSymbol\|documentSymbol" src/code888.tui.complete.pas`
  零命中为准；只读替代为 `session.index` 只读 + 后台 glob 先行。

## 6. 门测名单（驱动真实函数，先红后绿，禁作假）

- 既有保持：`at-file-recall`（`@` 召回）/`at-single-quiet`（单 `@` 零噪音）/
  `throttle-gate` + `throttled-path-build`（50ms）/`2000 entries <=30ms`
  /`file-picker-filter-preview`/`file-nonblock-ready`。
- 新增 G21（本刀）：`bg-file-nonblock`（后台两态机 + 未就绪 poll 立返 +
  已发送合并 + 2000 条目就绪召回 + 空表不再重发 + 防抖保持）/
  `file-picker-lower`（小写列纯构造）/`file-preview-cap`（6 行钳制）。
- 先红证据：新标识缺失编译红 23 处（`FilePending/NeedsFetch/Poll/MarkSent/
  SetFiles/BuildLowerFiles/PreviewCap` 未找到，见任务报告）。
- 性能：2000 条目 filter bench 不断言退化（`COMPLETE_2000<=30ms` 保持，
  见 `benchmarks/tui/bench_tui.lpr` + `PERFORMANCE.md` §4.3；门测 `TestPerf2000`
  与 `bench-check` 双轨）。

## 7. 生产接线（本刀纯面，调用方后继）

- 请求：`TuiCompletionBoxRebuild` 的 `ckFile` 分支置 `Pending` 后，
  调用方经 `TuiCompletionBoxFileNeedsFetch`（O(1)）判需取，
  经 `TuiCompletionBoxFileMarkSent` 记已发（与 `DirSent` 同契约，
  避免每键重发）。
- 投递：注入侧后台 glob（经 `core.fs.glob`）投 `ICompletePumpSubmit`
 （生产经 `CompletePumpFromPool` 适配自家池），回主线程经
  `TuiCompletionFilePoll`（`AHasFiles=False` 即未就绪立返，不阻塞 UI）
  或 `TuiCompletionBoxSetFiles` 直接交付。
- 不确定：后台 glob 的 effect 种类复用与 loop 接线点待调用方后刀定，
  本刀纯面已就绪且门测全绿；`slash` 键位与本刀无冲突（`Ctrl+G` 归 G17，
  本刀不碰键路）。
