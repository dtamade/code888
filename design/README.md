# design/ — TUI 视觉定稿（canvas cells）

本目录存放 TUI 会话工作台的视觉定稿 JSON（152×36 canvas cells，约 0.5–0.7MB/个），为
`docs/tui/SESSION-TREE.md`、`DESIGN-THREE-COLUMN.md`、`RIGHT-TABS.md`、`CONTRACT.md` 引用的设计输入。

- `design4-tokyonight.json`、`design5-tokyonight.json`、`design5-changes-tokyonight.json`、`design5-todos-tokyonight.json`：TokyoNight 主题定稿快照。
- 生成方式：设计稿为手工定稿快照，非 CI 生成物；改动视觉先改对应 tui 文档，再同步快照。
- 用途：实现对照（像素/布局回归见 `scripts/check-tui-pixels.sh`），不进构建与发布包。
