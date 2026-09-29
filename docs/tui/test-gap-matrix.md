# TUI 测试缺口矩阵（D2；缺口×任务×门测名）

| 缺口 | 任务 | 门测名（新增 ≥1 有名单） |
|------|------|--------------------------|
| ≥64 行动画脏标（C1） | T2 | `test_dirty`: anim narrow marks full height（`TestAnimFullTallMarks`）+ composer cursor tall marks（`TestComposerCursorTallMarks`） |
| resize 窄宽记因（C2） | T2 | `test_loop`: resize note pure（`TestResizeNotePure`） |
| 多图同屏 LRU 命中（C3） | T2 | `test_render`: half lru hit evict（`TestHalfLru`） |
| 主题显传（C4） | T2 | `test_scroll`: explicit theme honored（`TestExplicitThemeHonored`） |
| 反色单源（C5） | T2 | `test_render`: invert single source（`TestInvertSingleSource`） |
| 全局 `@` 文件词 + 文件 picker + 非阻塞（F1） | T5 | `test_complete`: at-file-recall；`test_session`: file-picker-filter-preview |
| 全局会话搜索 + 空/加载/错误三态（F10/F7） | T9 | `test_session`: global-search-recall-fallback；subagent-tri-state |
| 图像五级门 + kitty/上限（F3） | T6 | `test_img`: inspect-gates + quota |
| auto 跟随 + 自定义 + 预览 + 终端降级（F5/F9） | T7 | `test_tui_theme`: auto-custom-preview；`test_terminal`: probe-degrade-matrix |
| leader + 全量重绑 + 帮助（F6） | T8 | `test_keybinds`（或 `test_input`）：leader-sequence + help-view |
| 沙箱档 + hunk + fail-closed（F4） | T10 | `test_permission`（tui 侧 `test_session`）：tier-switch + fail-closed |
| slash 注册 + status leaf 两层（F2） | T11 | `test_slash`: registry-reject-dup；status-raw-resolved |
| resize 合并 + mermaid 封顶 + 45 场景 + 全链路（P1–P3） | T12 | `test_loop`: resize-coalesce；`test_layout`: invariant-20-300x5-60 |
| ReducedMotion + fade/▼N（F8） | T13 | `test_motion`: reduced-motion-static-fallback |

现状门测 29 个（`tests/tui/*.lpr`）；PTY 12 yaml（`tests/tui/pty/*.yaml`）；
目标场景库 ≥45（T12）；每刀新增门测名单回写 `docs/remediation.md §5`。
数字唯一源：`docs/plans/ROADMAP.md §8`（本文件不抄数）。
