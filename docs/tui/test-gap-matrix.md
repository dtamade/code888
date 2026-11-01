# TUI 测试缺口矩阵（D2；缺口×任务×门测名）

> **口径（R882 T1.6）**：本表是 TUI T0–T14 历史缺口台账；编辑器现行整改的
> 任务/门测以 [`remediation.md`](./remediation.md) 为准（T1.x 度量、T4.x 查找、
> T5.x 多光标/折叠），本表只保留追溯。门测计数以
> `docs/testing.md` 的 `GEN:TEST-COUNT` 块为单源。

| 缺口 | 任务 | 门测名（新增 ≥1 有名单） |
|------|------|--------------------------|
| ≥64 行动画脏标（C1） | T2 | `test_dirty`: anim narrow marks full height (T2 C1) |
| resize 窄宽记因（C2） | T2 | `test_loop`: resize note pure (T2 C2) |
| 多图同屏 LRU 命中（C3） | T2 | `test_render`: half lru hit evict (T2 C3) |
| 主题显传（C4） | T2 | `test_scroll`: explicit theme honored (T2 C4) |
| 反色单源（C5） | T2 | `test_render` 或 `test_slash`: invert-single-source |
| 全局 `@` 文件词 + 文件 picker + 非阻塞（F1） | T5 | `test_complete`: at-file-recall；`test_complete`: file-picker-filter-preview；FM 附章（FM-6/FM-8 精度同步）：`test_session`: side-tab-titles/file-pane-tab-cycle/file-pane-session-wire/file-pane-fingerprint-skip/file-pane-sort-once/change-groups-counts/change-hunks-aggregate/file-empty-error-placeholder/file-changes-failed-placeholder/file-hidden-switch；`test_layout`: filetree-state-assemble/file-flatten-window；`test_complete`: file-sort-group-hidden/file-generation-fence/file-names-generation-gate/file-preview-caps/file-range-clamp/file-filter-range-tail；`test_input`: file-pane-keys/file-pane-ops；`test_tui_theme`: file-git-colors |
| 全局会话搜索 + 空/加载/错误三态（F10/F7） | T9 | `test_session`: global-search-recall-fallback；subagent-tri-state |
| 图像五级门 + kitty/上限（F3） | T6 | `test_img`: inspect-gates + quota |
| auto 跟随 + 自定义 + 预览 + 终端降级（F5/F9） | T7 | `test_tui_theme`: auto-custom-preview；`test_terminal`: probe-degrade-matrix |
| 全量重绑（F6） | T8 → R882 T0.6/T4.5 | `test_input`：`RebindRoundtrip (T8)`；leader/帮助视图未接线，R882 T0.6 已撤下死 API，重设计见 remediation T4.5（不再有 leader-sequence/help-view 门） |
| 沙箱档 + hunk + fail-closed（F4） | T10 | `test_permission`（tui 侧 `test_session`）：tier-switch + fail-closed |
| slash 注册 + status leaf 两层（F2） | T11 | `test_slash`: registry-reject-dup；status-raw-resolved |
| resize 合并 + mermaid 封顶 + 45 场景 + 全链路（P1–P3） | T12 | `test_loop`: resize-coalesce；`test_layout`: invariant-20-300x5-60；mermaid 落源文案由 test_mermaid TestOversize 组合覆盖 |
| ReducedMotion + fade/▼N（F8） | T13 / P2-169 / P2-170 | `test_motion`: reduced-motion-static-fallback + motion fade 300ms + unseen blink + copy；`test_scrollback`: block fade 300ms + birth；`test_rowrender`: block fade row；`test_session`: status animation（row 20 锚行/相/帧门）；`test_loop`: fade frame gate；P2-170 偏好源：`test_phase1`（真实 TOML→解析→渲染口）+ `test_runner`（launch 注入缝）+ `test_slash`（面板 21 键） |
| 搜索装配闭环 + Ctrl+G 触发（U1） | U1 | `test_session`: global-search-run-fallback；global-search-run-empty-noop；global-search-jump-noop |
| worker 决策 + 超时档（U2） | U2 | `test_mermaid`: worker offload/refuse；worker timeout tiers |
| 启动幽灵/噪声过滤（U3） | U3 | `test_loop`: startup typeahead filter；startup noise table |
| doctor 分级 + 恢复序列（U6） | U6 | `test_terminal`: doctor matrix；doctor fix dry-run + restore |
| 设置注册表 + 文档联动（U4） | U4 | `test_slash`: settings register/order；settings undocumented gate |
| checkpoint + fallback + VTE 子集（U7） | U7 | `test_blockrender`: fallback unknown tool；vte subset；`test_scrollback`: checkpoint tail/frozen |
| O(1) 高度 + 视口裁剪（U5） | U5 | `test_layout`: scrollback desired height O(1)；scrollback clip range |
| 快照门 + 场景库持续扩（U8） | U8 | `scripts/check-tui-snapshots.sh` 场景逐字节比对 |
| 备忘录 codec/store/装配（M-memo） | M | `test_memo`：codec 往返/容错/归一/路径/id/哈希/预览/过滤排序/模板/键分类 + store 写读/拒收/重建/坏条目/删确认/置顶归档/重开 + 装配 parity/loop/render |
| 文件编辑产品面 + 两阶段高亮 + 编辑缝（E-EDITOR） | E-T1/E-T2/E-T4/E-T7 | `test_editor`：plan apply/delta/outcome + plan 四错拒绝 + atomic 膨胀 + undo 分批/分组/上限/redo + 打开门四 verdict + BOM + 脏态机 + 外部回退矩阵 + 高亮双帽（含边界）/五校验/队列合流 + 文档升级真分词 + 语言裁决（toml 进/yaml 出）+ 跨行块状态 + 粘贴占位展开 + 真实文件往返；`test_syntax`：围栏/工具检测 + toml/yaml 边界 + 首屏无状态；`bench_tui`：`tui.Editor.edit-apply/highlight-upgrade/undo-push` 三行（R29 三行均落 `bench-check.sh` THR 阈值）；PTY：R882 T1.5 起 12 个编辑器场景（open/find/undo/redo/type/wrap/replace/save/external-change/1m/readonly/legacy-upgrade-save，退出码受检）；R882 T1.4 内存门 `check-editor-memory`/`check-editor-leak`；R882 T1.2 1MiB 门 `check-editor-1m` |

| fork选择执行双阶段（D-T6） | D-T6 | `test_session`：`f-fork-keyroute`/`f-fork-keyroute-failure`（TC-FORK-001倒序/空诚实、002空槽不落盘、003失败留picker；CONTRACT §26 D-T3句 + `test_session.lpr` `TestModalActCountDomain`） |
| 跨会话对比双面口径（D-T6） | D-T6 | `test_session`：`f-cross-keyroute`（TC-XDIFF-001 12帽剔除、002自比全零、003缺席空结果；跨口径冻结 `LeftTools`=总数/`RightTools`恒0，见CONTRACT §36 + `nodemodal.pas:1080-1125`） |
| 折叠崩溃恢复双轨（D-T6） | D-T6 | `test_loop` + `test_foldpersist`：`Restore→Sync`顺序/收缩删键/`v=2`拒/兜底自愈（TC-FOLD-CRASH-001换绑拒写、002收缩删键、003 `v=2`拒、004兜底自愈；S41会话桶 vs S45b工作区桶见TREE §3.4双轨表） |
| 动作值域10/9/8同步（D-T6） | D-T6 | `test_session`值域门测 + `test_version` pin=10（全序 `copy0/export1/search2/fold3/breakpoint4/close5/fork6/xdiff7/locate8/diff9`，`kModalActCount=10`；单源CONTRACT §42 P3-bptui） |
现状门测与 PTY 场景数以 ROADMAP §8 唯一源为准（本文件不抄数）；
目标场景库 ≥45（T12/U8，≥45 为持续目标）；每刀新增门测名单回写 `docs/remediation.md §5`。
数字唯一源：`docs/plans/ROADMAP.md §8`（本文件不抄数）。
