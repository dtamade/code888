# T0 存量基线审计（2026-09-30 实测冻结）

> 方法：只读；每行含文件:行或注销理由；计数命令留痕。
> 计数：`ls src/code888.tui.* | wc -l` = 99；`ls tests/tui/*.lpr | wc -l` = 29；
> `ls tests/tui/pty/*.yaml | wc -l` = 12；`wc -l src/code888.tui.session.view.* | tail -1` = 3868 行；
> `src/code888.tui.*` 合计约 41212 行（`wc -l` 实测）。

## §1 ID 去向表

| ID | 现状（文件:行） | 任务 |
|----|-----------------|------|
| A1 | `src/code888.tui.session.pas:2540`，`session.pas:37-88` 直引 20+ 单元 | T3 |
| A2 | `src/code888.tui.session.view.*` 20 文件共 3868 行；`sel.pas:3` 零持有转发 | T4 |
| A3 | `src/code888.tui.tree.pas:780` vs `src/code888.tui.sessiontree.pas:821` vs `src/code888.tui.session.tree.pas:692` | T4 |
| A4 | `src/code888.tui.scrollback.viewport.pas:31-41` vs `src/code888.tui.scrollback.projection.pas:219-265` 同名并存；`src/code888.tui.blockrender.pas:128` 第三层转发 | T3 |
| A5 | `src/code888.tui.render.pas:952`；图片 `SettlePlace` 嵌套 + `render.pas:744-747,873-912` 双路径 + 围栏 `render.pas:354-388` | T3 |
| A6 | `src/code888.tui.runtimeport.pas:1696`；`src/code888.tui.runtimeport.cells.pas:778` 已下沉 | T3 |
| A7 | `src/code888.tui.session.clipboard.pas` vs `src/code888.tui.session.clipop.pas`；`src/code888.tui.cliptext.pas:121` vs `src/code888.tui.clipimage.pas:98` 同形链 | T4 |
| A8 | `src/code888.tui.review.pas` vs `session.review` vs `session.view.review`；`modal` vs `view.modal` vs `nodemodal`；`slash` vs `view.slash`；`app.status` vs `statusproc` vs `session.statusbar` vs `view.status` | T4 |
| A9 | `src/code888.tui.port.pas:173-204` IRuntimePort deprecated + `src/code888.tui.scrollback.compat.pas:63` + `blockrender` 串重载 | T4 |
| C1 | `src/code888.tui.dirty.pas:25-93` 双轨；`src/code888.tui.session.view.anim.pas:72` 旧 `TuiMarkDirty`；调用方 `session.composer.pas:76` 经窄口 | T2 |
| C2 | `src/code888.tui.loop.pas:318-325` evResize + 空 `except`；自愈 `src/code888.tui.render.pas:937-949` CellAt=nil | T2 |
| C3 | `src/code888.tui.render.pas:72,396,416,744-747,888` FHalfBlock 单槽 | T2 |
| C4 | `src/code888.tui.scroll.pas:192-197` 旧重载默认 `TuiThemeBuild(ttGrokNight)`；唯一显传调用 `src/code888.tui.session.pas:2497` | T2 |
| C5 | `src/code888.tui.render.pas:314-316` StyleInverted 转发 `src/code888.tui.render.row.pas:38`；调用 `src/code888.tui.session.view.slash.pas:107` | T2 |
| P1 | `docs/tui/PERFORMANCE.md §4.1` 等价路径口径；全链路真机对比未做 | T12 |
| P2 | `src/code888.tui.loop.pas:318` 即时重排无防抖；`mermaid.draw:1365/render:1306` 主线程 | T12 |
| P3 | `tests/tui/pty/*.yaml` 12 vs grok 45；`scripts/check-tui-pixels.sh:29` Playwright 仅注释 | T12 |
| F1 | `src/code888.tui.complete.pas` 四源；`csCommand/csPath/csSession/csPrompt`；缺 `@` 文件词与全局文件 picker | T5 |
| F2 | `src/code888.tui.slash.pas:75-89` 15 命令；`CONTRACT §4.2` 后移插件动态等 | T11 |
| F3 | `src/code888.tui.img.pas:9` kitty f=100 待 core P5；只读 CLIPBOARD；文本 64KB/OSC52 100KB | T6 |
| F4 | `src/code888.tui.session.view.permission.pas` 等纯判据 + `CONTRACT §11`；无沙箱档/hunk 持久 | T10 |
| F5 | `src/code888.tui.theme.pas:72` 5 写死；QuantGate 默认关；57 项 WCAG 矩阵强项 | T7 |
| F6 | `src/code888.tui.keybinds.pas:11` 拒 leader；v1 四动作 | T8 |
| F7 | `docs/tui/VIEWS.md §3` S15 前隐藏 | T9 |
| F8 | `docs/tui/UX.md §1.3` fade/▼N ❌；全仓 `a11y/ScreenReader` 零命中 | T13 |
| F9 | `src/code888.tui.terminal.pas:106` guard；缺 DA2/XTVERSION/kitty/tmux 探测 | T7 |
| F10 | `src/code888.tui.session.nodemodal.pas:105-110` 仅 S43 子树搜索 | T9 |
| D1 | `docs/plans/tui-allowlist.md §1` 记 61 单元 vs 现状 99 文件；`docs/plans/*.md` 42 个 | T1 |
| D2 | 29 门测 + 12 yaml vs grok 92 + 45；缺口见 `test-gap-matrix.md` | T1/T12 |
| O1–O6 | 布局属性测试；57 项矩阵；选区重锚；动画节拍锁死；单二进制行级脏 diff；帧成本 ∝ 脏行数 | T12/T13 |

## core 反哺候选（TUI 相关面存在性，pin rev 8d8d9d96）

- `core.image.dispatch` 存在（`nextpas.core.image.dispatch.pas` + png/gif/bmp/qoi/webp/jpeg）→ T6 经 core，不自写解码。
- `core.text.*` 存在（ansi/ascii/width/conv/grapheme）→ T9 分词面可用，无需反哺；若需 CJK/分词强化，T9 内裁决。
- `core.dns.*` 存在（answer/base/bridge/cache/codec）+ `core.net.async.resolve` → T6/T11 如需解析后验，经 core，不自写 DNS。
- `core.checksum.fnv64/crc32`、`core.crypto.*` 存在 → T2 指纹、T5 缓存键复用现货。
- LSP 符号面：core 内未见 TUI 可用符号面 → T5 进反哺队列，不在仓内第二套实现。
- screen-reader/IME 面：core 未见 → T13 书面裁决 + 反哺队列。

## E4 类分片需求

- `scripts/run-tui-shards.sh` 已落盘（29 二进制逐个指名，任一红即停）；单入口 `make test-tui` 保留。
