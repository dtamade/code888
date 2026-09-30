# U4 设置注册表 + U7 渲染完整性（extend）

> 范围：`code888.tui.settings`（新建，feature 域）+ `blockrender` fallback/VTE（append）
> + `scrollback.projection` checkpoint（append）+ 门测 append。

## 对照短表（借鉴/拒绝/理由；实现不 uses 对照仓）

| # | 对照点 | 借鉴 | 拒绝 | 理由 |
|---|--------|------|------|------|
| 1 | grok `settings/registry.rs` 所有权 | 所有权三分（Pager/Shell/Shared） | — | 渲染归属与文档联动单源 |
| 2 | grok `settings/defs.rs` 分类顺序 | 分类枚举序即 modal 渲染序（`scAppearance..scAdvanced`） | 动态 loader | Pascal 单二进制静态注册足够，动态加载成本无收益 |
| 3 | opencode `tool-display.ts` unknown fallback | 未知 tool 通用占位 + 回显名，坏元数据不炸整会话 | — | Kind 级 fallback 已有 `BuiltinDispatch` 全覆盖，只补 tool 名级回显 |
| 4 | grok checkpoint 冻结 | 稳定边界后只重渲 tail，世代守卫同源判据 | 算法替换 | 零视觉变更，只减重绘 |

## minimal 裁决（书面，零实现）

拒做 minimal/headless 独立模式：Pascal 单二进制 + 现有纯函数面（checkpoint/VTE/fallback）
已覆盖可测性；grok 双模式（pager/shell 双进程）成本在本仓无对应收益。
本刀书面裁决，后续如需 headless 另立任务，不扩本刀范围。

## 验收证据（命令 + 通过数 + 日期 2026-09-30）

- `build/bin/test_tui_slash`：U4 `settings register/order` + `settings undocumented gate`
  （注册/重名拒绝/分类顺序；`UndocumentedCount` 一正一反）全绿。
- `build/bin/test_tui_blockrender`：U7 `fallback unknown tool`（未知 tool 不炸 + 回显名）
  + `vte subset`（SGR 去除 + `\r` 覆盖）全绿。
- `build/bin/test_scrollback`：U7 `checkpoint tail/frozen`（tail 切片 + 越界钳制）全绿。
- `make check-modules`：绿（含新增 `code888.tui.settings` feature 域）。
- 零视觉变更：既有渲染语义不变（fallback 只产文本、VTE 只净化串、checkpoint 只定重渲边界）。

## 生产消费链（settings 注册表真实消费方）

- 调用链：`LaunchTui` 装配（`code888.tui.launch`，装配顶可调全域）
  → `EnsureDefaultSettings`（全局默认实例幂等播种：10 项 `tui.*` 全文档默认，
  覆盖 8 分类；重复调用不翻倍，返回表内总数）
  → `SettingsUndocumentedCount(DefaultSettings)` 文档联动门
  → `> 0` 才 `WriteLn(StdErr, 'warning: ...')`（仿 `LPres.Problem` 落 stderr 模式；
  默认全文档故正常零输出零噪音）。
- launch 改动 5 行（uses 1 + 播种/门/警告 4），B170/信任档/多根逻辑零动；
  settings 单元保持零依赖（只调自身；行文本类型用本地 `TSettingsHelpRows`，
  不为复用 `TStringArray` 而引入 core uses）。
- modal 现状结论：全仓 grep 无 settings modal 消费（`modal.pas` 零 settings 引用；
  唯一生产查询在 launch，另有 `test_slash` 门测消费）。展示侧半边消费已备：
  `SettingsHelpRows`（分类标题+Key+Doc 行文本，分类序与 `OrderedAll` 同源，
  供 modal 渲染直接消费）。modal 渲染装配留后刀——CONTRACT §28 已冻结此口径
  （“设置 modal 渲染排后刀”），本刀引用不另立。
- 后刀项：config 键↔注册表双向联动（如立项，需先定键位真相单源，
  行为零变门测锁定）。

## modal 装配闭环（2026-09-30 本刀实现）

- 消费链：`LaunchTui` 播种（`EnsureDefaultSettings`，10 项全文档）
  → `Ctrl+,` 开展示态（`KeySettings` 段，`TNodeModalCtl.SettingsToggle`，
  `session.state` 形状零改动）
  → `RenderOverlay` 追加 `SettingsHelpRows(DefaultSettings)` 行
  （上限 8 + 超量 `…` 省略行，经 `SessionViewModalPopupRow` 同形截断；
  与搜索态正交共存：搜索占底行时设置行向上叠）
  → `Esc` 关（`KeySettings` 段 `SettingsClose`，置于 `KeyGlobalSearch` 之前，
  后开优先关）。
- 键位矩阵：`Ctrl+,` 全仓无 `Ord(',')`+`kmCtrl` 占用（`Ctrl+G` 搜索、
  `Ctrl+S` stash/`Ctrl+F` 树搜索等均无冲突），故无需换 `Ctrl+.`。
- CONTRACT 待同步声明：CONTRACT §28 “设置 modal 渲染排后刀”该句已被本刀
  实现，待主代理同步 CONTRACT（本刀无权改 CONTRACT）。
- 门测：`test_tui_session` 新增 `settings-modal-open-render` /
  `settings-modal-esc-close` / `settings-modal-orthogonal-search`
 （均走 `ApplyEvent`/`Render` 真实入口）。
