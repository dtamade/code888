# 编辑器整改弧 · 站位表（唯一可读入口）

> **这是什么**：`docs/tui/remediation.md` 的 63 张整改卡的**状态索引**。
> 那 268KB 的计划文档里卡片体大多没有状态行、真值散在 `ROADMAP.md` §4
> 的流水账里；本表把「做到哪 / 卡在哪 / 下一步」压成一页，逐卡给状态与证据锚。
>
> **状态口径**（四态，不设模糊档）：
> - `DONE` — 卡片 DoD 达成，有提交 + 门测/负控证据（锚见「证据」列）
> - `BLOCKED` — 前置依赖未满足，明确写阻塞物与解除条件，不是「没排期」
> - `WIP` — 进行中：已开刀但未达 DoD，写明已落部分与剩余
> - `TODO` — 未开工，按路线图分波顺序排队
>
> **本表不重复设计细节**：卡片正文在 [`remediation.md`](remediation.md)，
> API/不变量在 [`CONTRACT.md`](CONTRACT.md)，逐轮证据在仓库根 `progress.md`。
>
> **读数日期**：2026-12-06 · **main HEAD**：`774dada7`（T5.3 已合入）
> **当前开发分支**：`feat/tui-editor-t32-20261108`（**短命、基于 main、每刀即合**）
> **合并历史**：完整编辑器整改弧 R986 一次合入；R987 起改为短命分支节奏，
> 见 §3。

---

## 1. 总览

| 状态 | 卡数 | 占比 | 一句话 |
|---|---:|---:|---|
| **DONE** | **59** | 93.7% | P0 止血 → P1 度量 → P2 底座(core 反哺) → T4 编辑功能 → T5 多光标/折叠/多缓冲 → T6 LSP 全弧 → T7.3/T8.1/T8.3/T8.4/T8.5/T8.6/T8.7 |
| **BLOCKED** | **0** | 0% | 无（T5.1/T5.2/T5.3 已收口，core 阻塞均解除） |
| **WIP** | **3** | 4.8% | T3.2 组合层拆分 / T7.1 补丁审阅多文件族 / T7.4 剩余（L1 git gutter 已 DONE） |
| **TODO** | **1** | 1.6% | T7.5 编辑预测（可选卡） |
| 合计 | **63** | 100% | |

**R1（2026-11-09）编辑器逐层审计**：按真实 `uses` 拓扑把 **L0–L10 / 37 个单元 / 37 个文件**逐一读全文核验，**100% 覆盖**（台账 `docs/tui/AUDIT-PROGRESS.md`）。25 个文件有实际修复、12 个核验 OK 无改动；修掉 17 类真缺陷（Int64 坐标截断会静默改坏文件开头、4 处 O(n²) 热路径、find 增量命中漏条、引用状态越界崩溃等），每个都有红测/负控/探针证据。结构门从 12 严格 + 1 冻结扩到 **12 严格 + 4 冻结**（`session.editor` 6143L/233M、`complete` 1356L、`find` 909L、`lsp.bridge` 824L 全部纳入「只许减」；2026-12-06 复核：08d46f72 等已审修复新增必要委派/坐标判据后按实测同步，find 的重复解释已合并，之后继续只许减）。补跑并行写者新挂的 3 个重门 + 完整 `FULL=1 make test-full-inner` RC=0；`accept-0.1.0` 18/18。`ROADMAP.md` 里「6397 行 / 结构门未覆盖」是旧值，以本表与 `AUDIT-PROGRESS.md` 为准。

**R2 复审（2026-11-10，本轮 goal）**：T7.1/T7.3 落地后从第一层**重算真实拓扑**，磁盘全集由 37 → **39 单元**（新增 `editor.ai.patch` L0 / `editor.ai.review` L1，L0 `15→16`、L1 `5→6`，零循环）。按层序对 39 单元机器逐文件静态核验（行数/结构档/R1 同族缺陷残留），3 个新增/变更单元读全文深挖，修 **3 个真缺陷**：① `ai.review.EditorAiReviewKeyOf` 的 `Chr(AEv.Ch and $FF)` 把 UCS-4 码点截低 8 位，`U+0179 'Ź'` 会误触发「应用补丁」改写 buffer → 改精确码点比较（红测 `expected 0 actual 4` → 9/9，负控精确红）；② `ai.context.EditorAiExtractPatch` 逐字符 O(n²) 拼接 → 两遍线性预分配 Copy，430KB 探针 **14.62 ms → 3.08 ms（4.7×）**、语义腿 11/11、负控证明语义等价但性能回退；③ 机器核验抓出 R1 漏网的 `lsp.hover` 3 处无帽 `ArrayGet` 索引循环 → 复用 R1 同款 `ArrayFirst/ArrayNext` 游标，8000 签名 **431.60 → 24.25 ms（17.8×）**、8000 段 hover **85.10 → 6.75 ms（12.6×）**，语义腿 7/7、负控性能精确回退、影响面 7 门全绿。**39 / 39 — 100% 覆盖**（R2 节含逐文件结论与证据）。影响面全门：`code888` rc=0、`test-tui` 46 套件、`check-editor-1m` 12/12、结构门 / docs 3887 / modules / suites 67 / diff / 3 个真 PTY AI 门 / `FULL=1 make test-full-inner` RC=0 全绿。core `main` 仍脏（T5.x 与多文件族 BLOCKED，如实保留）。

**R3 装配层边界复审（2026-11-11，用户「继续」）**：`git diff` 实证 R1 收口后 39 单元中 36 个零字节变更（R2 覆盖充分）、3 个 AI 单元已由 R2 复审；但 T7.1/T7.3 还改了 3 个装配层单元（`loop` +228/`session` +68/`session.commands` +24，属编辑器 UI 闭环但不在 39 口径），本轮逐段审完。修 **1 个真缺口**：`EditorAiPatchRender` 与命令面板同形却缺 `ModalRenderTrack`/`ModalRenderFooter` 框架单源，且旧 `ai.review.Title` 把键位塞 56 列标题被裁（用户看不到 y/n/Esc）→ Title 收敛为短主题、新增公开 `kEditorAiReviewFooter` 单源、renderer 补两个单源调用（400 行长补丁可见滚动轨 + 页脚键位）。证据：`code888` rc=0、`test_editor_ai_review` 9/9、`test_modal` **16/16**（真 TBuffer cell 断言 `█`/`│` + 页脚键位可见）、footer 探针显示宽 37≤54、负控换成超长旧文案精确红→还原绿、3 个 PTY AI 门回归绿、docs 3888。**未造脆弱 PTY 面板态门**（假 `wl-paste` 生产链注入可行，但需经 Files 面板打开文件、无现成先例，按不造假阳性裁定改用真 cell 渲染门 + 负控，如实记账）。core `main` 仍 `dirty=6`。收口时定位 `test_loop` doctor 腿的 env 隔离缺陷（宿主 Ghostty 的 `TERM_PROGRAM` 泄漏进 `DetectCapabilityProfileFromEnv`，独立补 3 键隔离验 133/133 + 负控）；并行写者 `bf72e866` 独立修了同一问题，**R3 按「避免重复实现」完全采用其 upstream 版（差异 0 行），本提交不含该文件改动**；R-B6 另一次回归（首窗口顶边框被新增 action 行挤出视口）经纯基线物证 + 真 TBuffer dump 定位后由并行写者 `6ab5ad3e` 自行修复，**全程不降级门/不碰他实现**（详见 AUDIT-PROGRESS R3-2/R3-3）。docs 计数以 `--emit` 实算为准。

**当前站位（2026-11-09，main 最新提交）**：**code888 0.1.0 是一个能正常用的产品**。`make accept-0.1.0` 18/18（全新 HOME、无 API key）、从零构建成功、doctor 严重失败项 0；编辑器整改弧已全部合入 main，短命分支每刀即合。

**按时间正序做了什么（只列结论；细节见 CONTRACT §93–§106 / progress）**：

| 轮 | 结论 |
|---|---|
| R986 | 编辑器整改弧（44 张 DONE 卡）一次合入 main |
| R987–R991 | 结构护栏 + 按状态所有权拆页控（6397→6217 行，12 个严格单元）；Hover/Sig/Ref 共用无虚函数骨架 |
| R992–R993 | LSP 全弧从「默认关且无入口」变成命令面板可开；订正 PTY 假阳性，输「LSP」→ Enter 真的打开 |
| R994–R995 | 崩溃恢复：原子 swap + 20/20 真 SIGKILL 矩阵 + 启动提示/恢复副本（绝不覆盖原件） |
| R996 | 差异化：选中代码直接问同一个会话的 agent（nvim 需插件+外部进程） |
| R997 | 修掉自己引入的每拍 1MiB 哈希；性能/手感有常驻硬门 |
| R998 | 4 个外观选项可在面板切换，真 buffer 像素对拍证明「切了真变、零残影」 |

**用户能用的入口**（`docs/user-guide.md` §5.3–§5.6）：`Ctrl+Shift+P` → 输「LSP / 语义 / 恢复 / 解释 / 外观」即可直达全部新增能力，不必记环境变量或内部命令名。

**干净态总验（main 上一次性重跑，全绿）**：`accept-0.1.0` 18/18；`test-tui` 65 套件；`check-editor-1m` 12/12（p50≈420µs / p99≈550µs）；G3F 9/9、异常 8/8；SIGKILL 恢复 20/20；4 个真 PTY 用户路径门；性能门 `gate_us=0 / old_us≈38000`；空闲 CPU ≤0.1%；四静态门、结构门（6217L/229M）、docs/diff 全绿。注：`accept-0.1.0` 的 case 13（worktree list）需要 `.git`，`git archive` 裸目录必然失败、真实仓库环境 18/18 PASS —— 不是产品缺陷。

**仍未做完（如实）**：3 张 WIP（T3.2 组合层拆分 / T7.1 补丁审阅多文件族 / T7.4 剩余：语义 diff/冲突、blame 已完成，多文件队列前置 T5.3 已解除）、0 张 BLOCKED（T5.1/5.2/5.3 全部 DONE）、1 张 TODO（T7.5 可选）。**下一刀若继续**：T7.1 多文件队列（T5.3 多缓冲已就绪）或 T3.2 下一个数据驱动纯逻辑候选；不继续也已经是完整可用的 0.1.0。

---

## 2. 63 卡逐张状态

### P0 止血 · T0.1–T0.8 — 8/8 DONE

| 卡 | 状态 | 证据锚 |
|---|---|---|
| T0.1–T0.8 | **DONE** | 2026-11-02，worktree `feat/tui-editor-p0-20261101`，`73 套件 3448/0/6`，已 ff 合 main `9727598b`（`ROADMAP.md` §4 编辑器整改弧段） |

### P1 度量 · T1.1–T1.7 — 7/7 DONE

| 卡 | 状态 | 证据锚 |
|---|---|---|
| T1.1–T1.7 | **DONE** | 2026-11-02 R886：`editor_probe` 12 模式、bench 口径单源、PTY 12 景、计数 GEN 块；`FULL=1 make test` 73 套件 3448/0/6 |

### P2 底座 · T2.0–T2.10 — 11/11 DONE（含 4 次 core 反哺）

| 卡 | 状态 | 证据锚 |
|---|---|---|
| T2.0 spike | **DONE** | R887，选中 AVL rope + 行首数组（1MiB p50 30.3µs / p99 78.9µs / mem 2.648×） |
| T2.1 `text.buffer` | **DONE** | R890，core `52f6cee669`；8/8 门测 + 10^6 编辑对拍 |
| T2.2 `text.undo` | **DONE** | R892，core `6b8a34cf74`；7/7 + 5 万事务对拍 |
| T2.3 `text.marks` | **DONE** | R893，core `82edf75721`；6/6 + 2 万随机对拍 |
| T2.4 `IInputEditor` 适配 | **DONE** | R895，core `492521aa58` |
| T2.5 filestate 去镜像 | **DONE** | R897，core `5bf4a43dec`；`test_editor` 81/81（含 1MiB 往返） |
| T2.6 缓存键/补全索引/find 增量 | **DONE** | R902–R904；`test_editor` 84/84、`test_rowrender` 19/19 |
| T2.7 长行与 tab 停位 | **DONE** | R913–R915 + core `ba1f6b1cdf`/`b71a7acbcc`；1MiB 单行 p50 277–288µs |
| T2.8 高亮帽与只读大文件 | **DONE** | R916；8MiB open p50 55.6ms / scroll p99 309–420µs |
| T2.9 1MiB 性能门 | **DONE** | R917；`check-editor-1m` 12/12，当前 p50 408µs / p99 487µs（门 500/1000µs） |
| T2.10 兼容与符号登记 | **DONE** | R894；`check-core` capabilities missing 0 |

> **性能红线（不得静默放宽）**：typing p50 ≤500µs / p99 ≤1ms、open/save
> 50/100ms、scroll p99 ≤2ms、mem ≤6×。每轮 `make check-editor-1m` 复验。

### T3 模块化 · 4/8 DONE，1 WIP，3 TODO

| 卡 | 状态 | 证据锚 / 说明 |
|---|---|---|
| T3.1 filestate 拆分 | **DONE** | R901；删 3701 行，门面 + 7 层继承链，8 单元全 ≤800 行 |
| T3.2 session.editor 拆分 | **WIP** | **R987 L0** 冻结护栏（6397L/229M 只许减，5 组负控 + 真实 +1 行生产级负控）→ **R989 L1** hover 首搬（冻结 6338）→ **R990 L2** 共享骨架（无虚函数）+ signature 复用（冻结 6288）→ **R991 L3** references 复用 + 骨架并列窄方法（2 项版本陈旧 / Activate 不增 applied，**不硬塞 4 项闸**）→ **R4 L4 纯逻辑下沉** `TrimTrailingInRange`（61L/0 字段伪方法 → `editor.doc.EditorTrimTrailingInRange`），**冻结 6154** → **R5 L5 gutter 几何/行号下沉**（`editor.gutter`），**冻结 6094**。每刀真实减量：6397→6338→6288→6217→6154→6094。L4 顺带修 2 个真缺陷：0-based `LineStart` 偏移在 1-based string 上的 **off-by-one**（整行空白漏删首字节；负控 `expected 1 actual 0` 精确红）+ 逐行 `+=` 的 **O(n²)** → `IStringBuilder` 线性。门测 `test_editor` 109/109、真实 `TrimTrailingWhitespace` 集成 9/9。范式 = 状态自持 + 门面转发 + 共享骨架 + 纯逻辑归位，零 context 层、零热路径改动。DoD「≤800 行」尚未达成（组合层 88 字段硬拆会撕裂不变量），后续只做数据驱动的低耦合真候选 |
| T3.3 词法判据单源 | **DONE** | R919；新增 `code888.tui.lex`，删 4 份副本 |
| T3.4 双语法引擎单源 / 16 语言 | **DONE** | R921；core `e995e31284`，`test_tui_syntax` 17/17 |
| T3.5 死代码与双枚举清理 | **DONE** | R920；删 `editor.paste` 与 `TFileOpenVerdict` |
| T3.6 弹层用 modal 原语 | **DONE** | **2026-11-12**：recon 确认弹层（commands/problems/picker/lspinfo/modal/review/confirm）全部走 `code888.tui.modal` 的 `ModalRenderBox/Footer/Track`；`view.modal`/`view.picker` 框线字面量仅为注释，`view.panel`/`frame` 是常驻工作区边框（不属弹层）。**加守护**：`check-duplication.sh` 复用 `strip` 骨架断言 5 个弹层文件实现体内无 `╭╮╰╯┌┐└┘═║`，负控插 `kNegBox='╭'` 精确红→还原绿。证据：`check-tui-snapshots` **65 场景全通过**、`check-duplication` rc=0、`test-tui` 47 套件 |
| T3.7 registry 与 src 一一对应 | **DONE** | **2026-11-12**：机器检查（registry 模块 ↔ src 前缀双向覆盖）抓到 **2 个真实缺项**：`code888.shared.shell`（X1 shell 启动表）与 `code888.shared.text`（X4 换行/BOM）未登记 → 按既有 `shared/*` 形态补两行（L2 底座/layer()=1 叶/零 IO/零 code888 依赖）。补后 **32 模块 / 329 单元 / 未覆盖 0 / 无 STALE 行**。**加机器守护**：`check-modules.sh` 新增 `registry coverage` 相位——每个 `code888.*` 单元必须被某模块行前缀覆盖，漏登记报 `UNREGISTERED`、registry 有行而 src 无单元报 `STALE-REGISTRY`。负控：临时建 `code888.negtest.pas` → 精确红 `UNREGISTERED` → 删除后 rc=0。证据：`check-modules` PASS、`test-tui` 47、snapshots 65、1m 12/12、accept 18/18 |
| T3.8 截断 helper 单源 | **DONE** | **2026-11-12**：`TuiEllipsize` 已在 `code888.shared.textfit`（R-B17 下沉，显示宽 + core `TruncateToWidth` + 省略号），`session.view.geom/status`/`statusproc`/`scrollback.projection` 已复用，`editor.view`/`editor.find` 用 core 单源。本轮修**唯一残留真重复**：`editor.complete.EditorSignatureFormat` 按字节截断 （300 CJK 只留 53 个，宽度 ~118）→ 改 `TuiEllipsize`（160 列 → 79 个，宽度 170），FROZEN complete **1347→1345**（真实减量）。**门测用上界+下界双断言**：只测不溢出会假绿（旧实现反而更窄），加 `width>=150` 后负控精确红 `CJK truncation keeps near-full width`。证据：`test_editor` 108/108、`test-tui` 47、1m 12/12、accept 18/18、结构门 PASS |

### T4 编辑功能 · 8/8 DONE

| 卡 | 状态 | 证据锚 |
|---|---|---|
| T4.1 查找栏/正则/预览 | **DONE** | R927–R931；`test_editor` 100/100；`UnicodeFold` 改 `Alt+F` 显式开关保住 1MiB 门 |
| T4.2 鼠标完整性 | **DONE** | R936–R940；app-only 子集；**横向滚轮/原生 ClickCount 仍挂账 core**（见 §4） |
| T4.3 剪贴板统一路由 | **DONE** | R932–R935；OSC52 读按三仓裁决不实现（`CONTRACT §75` 取舍） |
| T4.4 注释切换 | **DONE** | R922；16 语言「切换→再切还原」矩阵 |
| T4.5 命令面板/帮助/键位自定义 | **DONE** | R940–R943；复用 `TSlashRegistry` 不造第二套 |
| T4.6 寄存器/mark/jumplist | **DONE** | R923–R924；modeless Alt 键表（Vim 式前缀实测吞 1MiB typing 键，已改） |
| T4.7 编码支持 | **DONE** | R925；5 编码 round-trip，1MiB 转换 ≤50ms |
| T4.8 终端键位兼容矩阵 | **DONE** | R926；`check-tui-terminals` PASS，kitty/wezterm 标 [环境限制] |

> W3 3B 链 `T4.1→T4.3→T4.2`、3C 链 `T4.5→T4.8` 全部完成。

### T5 多光标/折叠/多缓冲 · 3/3 DONE

| 卡 | 状态 | 阻塞物 / 解除条件 |
|---|---|---|
| T5.1 多光标/多选区（6d） | **DONE（2026-12-06）** | core `text.selection`（有序不重叠半开字节区间 + 主选区 + 替换/删除计划）+ `IInputEditor` 批量事务/撤销标签；app `editor.multi`（纯状态/计划）+ `editor.multictl`（批量写回）+ `session.editor` 多选区投影/多光标块。手势 Ctrl+D / Alt+Click / Ctrl+Alt+↑↓、Esc 收拢、一次 Undo 全量回退；单光标路径零变。证据：core `test_text_selection` 8/8、`test_tui_widget_input_editor` 73/73；app `test_editor` 139/139（+11），100 caret 插入实测 0ms（门限 2ms）。边界见 CONTRACT §133.4 |
| T5.2 折叠与 sticky scroll（6d） | **DONE（2026-12-06）** | core `text.fold` 行区间/投影/sticky/adjust；app `editor.fold`（indent/marker/manual）+ `editor.foldkeys`（Alt+B a/c/o/R）+ `editor.wrap/view` 视口投影 + `session.editor` sticky/gutter + nav `fold` 持久化。证据：core `test_text_fold` 5/5（10k 1ms）、app `test_editor_fold` 9/9、`test_editor` 139/139、`test-tui` 48 套全绿 |
| T5.3 多缓冲/tab/会话恢复（5d） | **DONE（2026-12-06，已合 main `774dada7`）** | app-only：`editor.buffers`（10 帽注册表 + LRU + 每文件视图态）+ `session.editor`（页控多面/ tab 条/`Ctrl+Tab`/`Ctrl+Shift+Tab`/`Ctrl+Shift+W`/脏二次确认/恢复）+ `editor.navstate`（`buffers`/`ab`，path+content hash）+ `editor.decor`（视图态捕获/回灌）+ `tui.loop` 注入 `IWorkspacePort.ReadFileText` 读钩子。证据：`test_editor_buffers` 6/6（10 项/帽/全脏拒绝/100 切换 0ms）、`test_editor_buffers_page` 5/5（10 文件状态隔离/100 切换 p95=0ms/tab/关闭/LRU/页级+会话级恢复）、`test_editor` 139/139、PTY `editor-buffers` 两次+合后 4/4 PASS、main `FULL=1 make test` 94 套 4014/0/6、`FULL=1 make check` RC=0、结构门（`editor.buffers` 严格档，`session.editor` 复核 re-freeze 6821L/252M）绿。边界见 CONTRACT §135 |

> T5.1/T5.2 的 core 阻塞均已解除（独立 worktree 完成）。T5.3 只依赖 T5.2，无 core 前置；任何 core 反哺仍按 AGENTS#7 走独立 worktree。历次 core `main` 脏项举例：
> `core/src/nextpas.core.mem.*.pas` (M)、`compiler/.../hir.model.pas` (M)、
> `core/src/nextpas.core.hash.keccak.pas` (??)。

### T6 LSP 全弧 · 6/6 DONE（R992 已产品化 · 开箱可达）

> **R992 补**：此前 6 张卡虽 DONE，但功能默认关且无 UI 入口，用户不带 env
> 启动完全看不到。现已在命令面板开箱可用：`Ctrl+Shift+P` → 输「LSP」→
> 选「LSP 开关」；再输「语义」→ 选语义/inlay 开关。状态行有明确反馈，
> 无 server 时 fail-soft 提示且编辑器照常可用。真 PTY 门 `make check-lsp-ui`
> 可重放。详见 `docs/user-guide.md` §5.3、`CONTRACT.md` §100。

| 卡 | 状态 | 证据锚 |
|---|---|---|
| T6.0 端口契约/分层/假 server | **DONE** | R944；`IEditorLspPort` 9 方法零 IO，fake server 6 模式 |
| T6.1 异步 client 服务 | **DONE** | R945–R948；transport→client→bridge 三层，1MiB DidChange p99 27–28µs |
| T6.2 诊断与问题面板 | **DONE** | R949–R953；ensure 闭环（开文件→起 server→真端口→Did*→tick 泵） |
| T6.3 补全/hover/签名/跳转/rename/action/format/outline | **DONE** | R955–R975；G3F 能力矩阵端到端门；全量回审修 7 个真实缺陷（含「outline 接线后从未真正工作」） |
| T6.4 语义 token 与 inlay hints | **DONE** | R980–R983；L0 纯叶 → L1 接线 → L2 init 原文闭环 → **R983 最佳形态**（delta 编排 / inlay 真实绘制 / 判形单一真源 / 6 组负控） |
| T6.5 LSP 稳定性与生命周期测试 | **DONE** | R979；`test_lsp_stability` 8 格异常矩阵，`check-editor-lsp` 8/8 |

**当前门测基线（R983 提交态，全绿）**：
`test-tui` 60 套件 · `check-editor-1m` 12/12（p50 408µs / p99 487µs）·
`check-editor-lsp-functional` 34 模式 + **9/9 行 24 组断言** ·
`check-editor-lsp` **8/8** 异常矩阵 · `check-core` / `check-modules`
(edges 3137) / `gen-test-count` (3767) / `tui-suites-check (60)` / `docs-check` /
`diff --check` 全 PASS。纯叶 `test_lsp_semantics` 9/9、接线
`test_lsp_semantics_wiring` 13/13（含 Render 像素级读回）。

**架构裁决不做（非遗漏）**：`semanticTokens/range` —— 客户端已声明
`requests.range=false`，本模块是「文档级单帧 + 驻留触发 + 单槽」模型，
视口级 range 会引入第二套帧/请求模型，与 1MiB 热路径及默认关零开销冲突。
详见 `CONTRACT.md` §95 H。

### T7 Agent 集成 · 2 DONE / 1 WIP / 2 TODO

| 卡 | 状态 | 说明 |
|---|---|---|
| T7.1 补丁预览/逐 hunk 应用 | **WIP** | **L1+L2+L3 已落（2026-11-09/10）**：L1 纯模型叶 `editor.ai.patch`（复用 `tools.patch` 解析/应用 + `tui.review` 逐 hunk 状态机 + `editor.ai.context.EditorAiExtractPatch` 从 agent 回复抽 ```diff 代码块）；**L2 用户可见闭环**：新控制器叶 `editor.ai.review`（Open/Key/Rows/CursorRow/Outcome），由 loop 持有、在 `FSession.Render` 之后用 `ModalRenderBox` 叠画审阅面板、在 `ApplyEvent` 之前拦键，**`session.editor` 一行未改（FROZEN 6217L 不破）**；命令面板第 15 项 `/editor.aiPatch` 优先取本会话 agent 回复（剪贴板兜底）→ 逐 hunk 空格切换 / y 应用 / n 拒绝 / Esc 中止 → `TEditorFile.ApplyText` 单撤销步落真 buffer（Ctrl+Z 完整回退），BaseVersion 闸防审阅期间编辑漂移。证据：`test_editor_ai_patch` 7/7、`test_editor_ai_context` 9/9、`test_editor_ai_review` **6/6**（含真 TEditorFile buffer + 单 Ctrl+Z 回退）、`test_editor_commands` 7/7（15 项）、**真 PTY `check-editor-ai-patch-ui`**：`AI_PATCH_ITEM_VISIBLE/AI_PATCH_DISPATCHED/PTY_EXIT_CLEAN/AI_PATCH_UI_REACHABLE` 全 True；2 组负控（去 loop 分派 → PTY 红；去拒绝路径原文回填 → 门测红）逐字节还原绿；`test-tui` 67 套件、1MiB 12/12、`check-modules` allowlist 3214/3214、docs/计数 3876/suites 67/diff/accept 18/18 全绿。**仍未达 DoD（如实）**：多文件队列的前置 = **T5.3 多缓冲（仍 BLOCKED，core main 脏）**，当前单缓冲下已用「明确拒绝 + 具名原因 + 门测」三层 fail-closed，不伪造能力；`SourceSessionId` / 同文件串行异文件并行；1000 行 patch 应用 0.18ms、渲染行帽 400 已实测达标（门测 9/9） → 不标 DONE |
| T7.2 选区 ask-agent / inline | **DONE** | **2026-11-12 收口（复核 DoD）**：**端到端可用** —— 命令面板 3 项（解释/测试/改写）→ `EditorAiAsk` 取真选区 → `editor.ai.context` 结构化打包（文件/范围/语言/fence 防注入/空选区·超限拒绝）→ 复用既有 `efRunRequest` 送同一会话 agent；**结果回填** = 消息进会话；**patch 预览** = agent 回复含 ```diff 时由 T7.1 L3 `LastAssistantText` 自动进逐 hunk 审阅（`test_editor_ai_review` 9/9 含 `auto source` 腿）。**失败 fail-soft** = 未开文件/空选区/超帽各有具名 hint（`test_lsp_assembly` 6/6 真选区→假 run port、空选区零 turn）；**取消/超时** = 复用既有 turn 通道的 Cancel（`ClearCancelNote`+`ArmTurnKick`+`RunRequest`），不新建第二套请求面。**刻意不建 `IEditorAiPort`**：卡片 §6.3 的窄口被「复用既有 efRunRequest」取代——零新 port、零重复请求面、UI 线程零阻塞（异步 turn），符合本仓「编辑器与 agent 同会话」独有优势。证据：`test_editor_ai_context`/`test_lsp_assembly`/`check-editor-ai-ui`(真 PTY) 全绿，2 组负控历史精确红→还原绿。**多文件选区/并发队列**仍归 T7.4（前置 T5.3 BLOCKED），不在本卡 |
| T7.3 诊断解释与一键修复 | **DONE** | **2026-11-10**：`editor.ai.context` 加 `TEditorAiDiagContext` / `EditorAiBuildDiagContext`（解释·修复双模、诊断 fence 防注入、空/超帽 fail-soft）；`TuiSession.EditorSelectedProblem` 从真问题面板读当前诊断的扁平字段（含真源码行）；loop `EditorAiDiag` 复用既有 `efRunRequest` 送 agent，命令面板 2 项「解释诊断 / 修复诊断」；修复回复含 ```diff 时由 T7.1 L3 自动从会话取到、输「补丁」即逐 hunk 审阅（**零重复请求面、零新 port**）。证据：`test_editor_ai_context` **10/10**、`test_tui_session` **243/243**（装配级真问题面板→诊断→修复 prompt）、`test_editor_commands` 7/7（17 项）、真 PTY `AI_DIAG_UI_REACHABLE=True`、2 组负控（去 loop 分派→PTY 红；去问题读口→装配腿红）还原绿；`test-tui` 67 套件 / 1MiB 12/12 / 重门链 / docs 3882 / modules 3217 / accept 18/18 全绿 |
| T7.4 多文件审阅/语义 diff/git gutter/并发队列 | **WIP** | **L1 git gutter DONE（2026-11-13）**：纯模型 `editor.gitmark`（hunk→逐行标记，10 组矩阵）+ 取数窄口 `runtimeport.TuiEditorGitDiffHunks`（经 `workspace.git` 只读，非仓库 fail-soft）+ `workspace.git.DiffWorkdir`（unified=0/路径过滤，`test_git` 41/41）+ 页控符号优先级「诊断 > git > 变更」+ loop 开面/保存/外编刷新。证据：`test_editor` 113/113（4 新腿含真仓库装配闭环）、3 组负控精确红→还原绿、`test-tui` 47、`check-editor` 13、1m 12/12、edges 3240、计数 3922。FROZEN 净减 3（死代码 `EditorBarPasteDigits` 合并进 findbar 单源）。**L2 blame DONE（2026-11-13）**：`BlameLine`（作者/摘要，慢→必须异步）+ `TLoopBlameJob`（TTaskManager 单飞/排空）+ `/editor.blame` 命令（18 项）→ 状态行 hint + 单条缓存（开面/保存/外编失效）。证据：`test_editor` 115/115（命令闭环）、`test_editor_commands` 7/7、`test_git` 42/42；负控 off-by-one/去分派精确红。**L3 冲突 diff DONE（2026-11-13）**：`/editor.diffDisk`（第 19 项）→ core Myers diff（reuse）→ T7.1 审阅面板逐 hunk 采用磁盘（空格反选 / y 应用 / 单撤销步）；磁盘按开面同源形状解码，防 GBK/CRLF 误判。证据：`test_editor` 117/117（两 hunk 逐段合并）、命令 7/7、负控 2 组。**L3b 安全合并 DONE（2026-11-13）**：`/editor.mergeDisk`（第 20 项）；**F5 脏面**改走安全合并（干净面仍为既有重载），页头「外部已变更 F5 重载/合并」按 base→buffer 本地改动区间预选——无重叠自动采用磁盘、冲突留空；base 未知全留空；不做 diff3（core 无算法且 main 脏）。证据：`test_editor` 119/119（1 安全 / 1 冲突 → y 只取安全项）、负控 2 组。**L3c 异步化 DONE（2026-11-13）**：`TLoopDiskDiffJob`（TTaskManager）把 Myers 移出 UI 线程（实测 50k 行/1000 处 1.27s）；命令/F5 只投递，OnTick 交付后开面板；计算期间编辑由版本闸取消。证据：`test_editor` 120/120（stale + 计算中）、负控 2 组。**剩余**：多文件队列（前置 T5.3 BLOCKED）、真 diff3 拼接（需 core 反哺）、多 agent 串行 |
| T7.5 编辑预测（可选） | **TODO** | 可选卡 |

### T8 稳定性与发布 · 7 DONE / 0 WIP / 0 TODO

| 卡 | 状态 | 说明 |
|---|---|---|
| T8.1 fuzz/属性测试 | **DONE** | **2026-11-11（用户「你决定 你安排」）**：新增 `tests/tui/test_editor_fuzz.lpr`——独立 `AnsiString` + 光标参考模型（不调被测 buffer）、自实现 xorshift32 固定种子、每步对拍全文/光标/行数三不变量、失败给「种子/步骤/操作/期望/实际」最小复现；覆盖插入/换行/退格/前删/撤销/重做/越界光标跳转 + UTF-8 码点逐字节对拍 + 空 buffer 50 轮边界 + 随机源自检。**20 万步（4×50000）1.53s 4/4**（≤60s 卡要求），2 组负控（参考 backspace 不删 / UTF-8 编码 +1）精确红→还原绿。挂 `test-editor-fuzz` target + `test-tui-nested` 配方末尾真跑（`make test-tui` **47 绿套件**，日志实证 `editor fuzz / invariants (T8.1)`）、计数 3894 / binaries 108 / suites 68 / allowlist 3220 全同步。10^6 步 nightly 长跑同代码调常量。详见 `AUDIT-PROGRESS.md` T8.1 节（含「首版挂错规则 → 日志无输出 → 自查改挂」的返工记账） |
| T8.2 崩溃恢复/swap | **DONE** | **R994 L1**：`code888.tui.editor.recovery`（JSON+`WriteAtomic`+FNV+损坏/超期/超帽 fail-soft+扫描清理）、`editor_probe --swap/--recover/--discard/--hold`、`make check-editor-recovery` **20/20 真 SIGKILL → 全新进程恢复**、2 组负控红→绿、门测 8/8。**R995 L2（用户路径闭环）**：`OnInit` 启动扫描提示、命令面板 `/editor.recoverApply` `/editor.recoverDiscard`（写 **`.recovered` 副本，绝不覆盖原件**）、`OnTick` 2s 节流 + 脏态 + 内容哈希去重（`EditorRecoveryShouldSnapshot` 纯判据单源，门测 9/9）、保存成功删 swap；**`make check-recovery-ui` 真 PTY E2E 全绿**（启动提示→面板恢复→副本含未保存编辑→原件未变→干净退出）+ 负控删分流精确红。**T8.2 补齐（2026-11-12，目标「完全无后顾之忧」）**：① 快照从「写死 CaretByte=0/DocVersion=0」改为记录**真实光标与文档版本**（loop 后门 `FireRecoveryTickForTest` 直驱，`test_loop` 134/134，负控写死 0 精确红）；② 恢复副本按**原件当前形状**（编码/EOL/BOM）写回——`FileShapeCapture(ReadFileTextVerbatim(原件))` + 单源 `FileShapeEncode`，真 PTY 断言 `RECOVERED_COPY_KEEPS_CRLF=True` + 负控红；③ 顺带修真缺陷：`OnEdEdit` 的 `Inc(FDocVersion)` 原在 `FLspEditHook=nil` 之后 → **无 LSP 时 T7.1 补丁版本闸失效**，已移到函数首（FROZEN 6217L 净增 0，结构门 PASS）。**T8.2 收口（2026-11-12）**：异步 worker（`TRecoverySaveJob` 复用 `TTaskManager`，UI 零阻塞）+ 删除竞态排空（保存/恢复两路 `WaitDone`）+ 可配置间隔（`CODE888_EDITOR_SWAP_INTERVAL_MS`，钳制 200..60000）+ 光标/版本/文件形状保真。DoD「恢复矩阵绿 + 常驻 G3」达成（`check-editor-recovery` **20/20 真 SIGKILL**，已在 `test-full-inner`）。**唯一未做：事务增量**——core `IInputEditor` 未暴露 `SaveToBytes`，整篇快照 ≤2MB 是有意权衡（隔离日志明确），不伪造能力。证据：`test_loop` 135/135（含异步竞态负控）、`test_editor_recovery` 15/15、`check-recovery-ui` 真 PTY、KEEPS_CRLF=True | |
| T8.3 故障注入与竞态 | **DONE** | **2026-11-11**：复用 `editor.recovery` 既有 `try/except` + 显式 `ANowMs`（不加注入 port、不造 fake clock、不新建套件），在 `test_editor_recovery.lpr` 加 3 腿：写盘故障矩阵（真实 POSIX：父路径是文件 / swap 目标名是目录 → Save False、无 `.tmp` 残留、Scan 空、故障后正常目录仍可写）、外部变更竞态（畸形 JSON / 外部删除 → Load False 且出参清空）、确定性时间连续 20 次（125ms，无墙钟）。**顺带抓修 1 个产品真缺陷**：`EditorRecoveryLoad` 超期/路径不符分支 Decode 后未清空 `ARec`，调用方在 False 后仍可能拿脏内容 → 两出口统一 `Default(...)`。证据：14/14、2 组负控精确红（删产品修复 → `expired clears out` 红；删 `try/except` → `unexpected exception` 红）还原绿、`check-editor-recovery` 20/20 真 SIGKILL 矩阵、`test-tui` 47 套件、docs 3897 全绿。详见 `AUDIT-PROGRESS.md` T8.3 节 |
| T8.4 性能/内存/泄漏门 | **DONE** | **2026-11-11**：新增 `make check-editor` 聚合 **12 门**（1m/memory/leak/structure/complete/theme/lsp-functional/recovery/3 个真 PTY AI/contrast）+ `check-tui-contrast`（T8.6）。实测子门总耗时 ~99s > 60s，按卡片「只接 release-check」挂 `release-check: code888 test-full check-editor`，**不进 `test-full-inner`**（避免与其中已常驻的 `check-editor-1m` 重复跑）。`make check-editor` **rc=0 / PASS (aggregate 12 gates)**，`make -n release-check` 含聚合门，docs/suites 绿。各子门均为既有单源，本目标只聚合、零第二套门 |
| T8.5 PTY 全量场景与发布门 | **DONE** | **2026-11-11**：实测已有 **68 个 `.yaml` 场景（65 tmux）**、`check-tui-pty-fast`（3 编辑器场景 **9s ≤30s**）常驻 `test-full-inner`、`run-pty-scenes.sh` 已检 `__PTY_EXIT__` 退出码 + `timeout` 超时。补最后两处：`release-check` 依赖加 `check-tui-pty` 全量（`make -n` 实证含 `run-pty-scenes.sh`）；723 行 G16 注释由「pty 留 test-full 之外」更新为与实际一致（快速子集已常驻、全量进 release-check）。`check-tui-pty-fast` rc=0 / `全部通过 (run=3)`；零新场景、零第二套驱动 |
| T8.6 文档收口与可访问性 | **DONE** | **2026-11-11**：复用既有 `code888.tui.theme.ContrastRatio` 单源与 `test_tui_theme`（全 5 主题 `Text/Bg >= WCAG AA 4.5:1` + K128–K136 语义可读性 + `TestThemeValidateCatches` 负控），**新建 `make check-tui-contrast` 显式门**（94/94，零新对比度算法）；新增 [`ACCESSIBILITY.md`](ACCESSIBILITY.md) 现行可访问性检查表（对比度/不只靠颜色：severity 符号 `EditorDiagnosticSeveritySign` 已被 2 处 UI 消费/仅键盘 6 项/高对比主题/屏幕阅读器限制与 3 条替代路径）；README 顶部替换为现行结论 + 文档地图 + 编辑器能力矩阵（含 BLOCKED/TODO 如实标注）。负控把 `Result.Text := Result.Bg` → `theme contrast: text/bg readable (0)` 精确红 → 还原绿；`docs-check` 全链接 OK |
| T8.7 保持项守护 | **DONE** | **2026-11-11**：核 8 个保持项，发现 E5 `RowDisplayColP`/E15 选项归一/B8 包裹缓存/C21 会话树等符号此前**无单源守护**。在 `check-duplication.sh` 末尾复用既有 `strip`/`fail`/`DRIFT` 骨架加规则：钉死「定义只在 owner，其它单元不得复制」+ owner 缺定义也红。E4/R5 的 `TRowRenderService`、E8 的 `WordBounded/kFoldQueryCap`、B6 的 page-frame 400µs R 回归门、E15 的 `EditorOptionClampInt` Int64 极值腿、E5 的字素列映射腿**均已有守护**（不重复造）。证据：`check-duplication` rc=0 + 单源收敛输出；负控在 `editor.mouse.pas` 复制 `RowDisplayColP` → 精确 `DRIFT ... 重定义 RowDisplayColP (E5)` 红 → 还原绿 |

---

## 3. 分支与合并状态（**看得到推进的关键**）

| 项 | 值 |
|---|---|
| 工作分支 | `feat/tui-editor-t27-20261104`（独立 worktree） |
| 本分支（合并前）HEAD | `08e8175a` — `docs(editor): record read-only merge assessment … (R985)` |
| 分叉点 | `2ee3d30a` — `fix(session): make session verify truly read-only (R912)` |
| 本分支独有提交 | **94**（自 2026-11-04 起，R902→R985） |
| 合并前 `main` | `d056b433`（R943–R944 + S1 发布门轨，34 提交）；并行写者 WIP 已清空 |
| 合并状态 | **已合入 main（2026-11-08，R986）**。`--no-ff` 一次合并，合并前双 tag 备份：`backup/pre-editor-arc-merge-20261108`(`d056b433`) / `backup/editor-arc-head-20261108`(`08e8175a`)；合并态全门绿（§3.1） |
| 合并边界（用户 2026-11-08 确认） | **可批量确认**：评估无冲突后一次性合回 main，但合并前仍需给一次明确确认 |

> 历史上「看不到推进」的根因是：94 个提交长期留在 worktree 分支、从未进入
> `main`，而 `ROADMAP.md` §0 仍写「M13 tui DONE 2026-08-15」。可见性修复
> = 本表 + `ROADMAP.md` §0 活表指针（R984）；合并落地 = R986。两者都已闭环。

### 3.1 合并评估与落地（2026-11-08；评估只读，合并于 R986 完成）

评估方式：`git merge-tree --write-tree` 预测 + 隔离 worktree（detached）
真实 `git merge main`，全门验证后移除评估树。评估阶段全程未改动工作分支与 main；
合并阶段在**另一个隔离树**完成 `--no-ff`，全门绿后才快进 main ref（未触碰 main 工作树的写者环境）。

| 项 | 结果 |
|---|---|
| 评估 / 落地时 main | 评估快照 `dc677e28`；落地时重抓 `d056b433`（重跑 merge-tree，冲突面仍为同 4 个、零源码冲突）。本分支 `08e8175a`（94 提交 vs main 34） |
| 双方都改的路径 | **10 个**：7 个自动合并成功，**4 个内容冲突** |
| 冲突文件 | `Makefile`(.PHONY 并集) · `docs/plans/ROADMAP.md`(§0 站位) · `docs/testing.md`(GEN 块) · `progress.md`(R 流水并集) —— **全部是文档/构建清单，零源码冲突** |
| 真冲突块数 | Makefile 1 / ROADMAP 1 / testing 1 / progress 1 = **4 块**（progress 与 ROADMAP 正文里另有历史文字提到 `<<<<<<<`，非本次冲突） |
| 解决方式 | GEN 块由 `gen-test-count.sh --emit` 重算（合并态 `ttest_entries=3815`）；`.PHONY` 取两侧 token 并集(130)；两份流水按时间线并集；ROADMAP §0 以新站位为主 + 保留 main 的历史归档行 |
| 合并态全门 | **`test-tui` 60 套件全绿** · `check-editor-1m` 12/12（p50 398µs / p99 490µs）· `check-editor-lsp-functional` 34 模式 + 9/9 行 · `check-editor-lsp` 8/8 · `check-core` PASS · `gen-test-count` / `tui-suites-check (60)` / `module-allowlist --check` (**edges 3151**) / `check-modules` / `check-editor-plan` / `docs-check`(链接全 OK) / `diff --check` **全绿** |
| 结论 | **合并可行、风险可控**；所有冲突都是可机械判定的追加型，无源码语义冲突，合并态产品门无回归 |

⚠ **动态目标处理（已闭环）**：评估期间 main 从 `dc677e28` 前进到
`fcce5b0f`(R944)，并行写者的 `M ROADMAP.md` 随后自行提交、工作树归零。
合并前按纪律**重抓最新 main `d056b433` 并重跑 merge-tree**，确认冲突面未扩大
（仍 4 个文档/构建清单、零源码冲突）才执行。main 侧新版 §0 是活表，合并时
删除了我们侧并存的旧 text 块、把编辑器弧压成活表一行，避免两套 §0 与
「尚未合回 main」的过时表述。回滚锚点见 §3 表格双 tag。

---

## 4. 已知挂账（DONE 卡内仍未做的细项，不静默）

| 项 | 归属 | 阻塞/取舍 |
|---|---|---|
| T4.2 横向滚轮 / 终端原生 `ClickCount` | T4.2 | core SGR 把横向滚轮映射成 `mkScrollDown`，app 无法区分；需 core additive `DeltaX`/`ClickCount` + 解析填充，登记在 `core-required-symbols.txt`。**同样卡在 core `main` 脏** |
| OSC52 **读** | T4.3 | 三仓对照裁决不实现；写侧三通道已有门测覆盖（`CONTRACT §75`） |
| 万命中截断形状 57–60ms | T4.1 | core `FindAll(10001)` 截断特例，如实记录不设硬门、不静默放宽（`CONTRACT §71`） |
| `semanticTokens/range` | T6.4 | 架构裁决不做，见 §2 |
| T6.3 遗留细项 | T6.3 | `source.fixAll` 批量、`workspace/executeCommand`；去尾空格选区版(B1)与命令面板入口(B2)已于 R977/R978 补齐 |

---

## 5. 维护约定

- **每轮提交后**：在 §2 对应卡更新状态与证据锚；§1 总览数字同步；§3 的
  HEAD / 提交数按 `git log --oneline main..HEAD` 实测刷新。
- **状态变更必须带证据**：不接受「感觉做完了」。DONE 至少要有提交哈希 +
  门测结果；BLOCKED 必须写阻塞物与解除条件。
- **不在本表写设计细节**：避免变成第二个 268KB 文档。详情各自指向
  `remediation.md`（卡正文）、`CONTRACT.md`（不变量）、`progress.md`（逐轮 R 记录）。
- **单写者**：本表是编辑器弧状态的唯一可读索引；`ROADMAP.md` §0/§4 与
  `remediation.md` 文件头只放指针，不复制本表内容。
