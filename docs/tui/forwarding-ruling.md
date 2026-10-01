# G15 薄转发收敛裁决（已合拢进 CONTRACT §34，2026-09-30 G14；本稿留细节）

> 来源：`docs/remediation.md` G15（Q8，前置 G0）。Wave 2 CONTRACT 写者序为
> G16→G13/G15→G14：本稿曾只落 `docs/tui/` 附录，已由 G14 合拢进 CONTRACT
> §34，本节为准。禁碰：G11 正在改的
> `tui.{render,render.row,img,scrollback.viewport,scrollback.layout}` +
> `docs/tui/CONTRACT.md` 本刀零触碰。

## G15-1 token 双跳：删中间层，保外层直连（删）

- 现状：`tree.pas:130,189-191` → `tree.tokens.pas:17-24` →
  `shared.tokens.pas:20,57` 双跳；门禁规则 3 只查含 `1000` 文件故漏网。
- 去向：**删除中间层** `tree.tokens.FormatTokensCompact` 定义（文件留空一轮，
  保 `ls` 101 位与 G16 冻结数一致，REMOVAL_IN 0.2.0 删文件）；
  **保留** `tree.FormatTokensCompact`，改直调 `shared.tokens` 单源一行转发 +
  `deprecated 'use code888.shared.tokens.FormatTokensCompact
  (REMOVAL_IN 0.2.0)'`（外层调用方 `session.export` 零改动，零行为变化）。
- Guard：规则 3 原样 + 新增 3b（tree 定义即须直调 shared、禁中转、禁自算）+
  3c（tree.tokens 复活即红），见 `scripts/check-duplication.sh`。
- 门测：`tests/server/test_superset.lpr` 扩展 tree↔shared 等价（删除前后一致）；
  规则 3b/3c 经临时复现双跳探针验红（见本刀报告）。
- 待办（shared 刀）：`src/code888.shared.tokens.pas:4` 头注与
  `docs/shared/{CONTRACT,ARCHITECTURE}.md` 消费方行仍写
  `tui.tree.tokens`，随 shared 刀（拆分 + 文档）一并更新，本刀不碰。

## G15-2 `shared.tokens.RetryWait` 职责混杂：保留书面（文档面）

- 现状：同文件承载①紧凑串 `FormatTokensCompact`（S42）②取消等待
  `RetryWait`+`kSSEWaitGranMs`+`kSSEErrSettleMs`（P0-G3 契约）。
- 去向：**保留书面**——`docs/module-registry.md` `shared/tokens` 行回写二职责；
  代码拆分（紧凑串 vs 等待面分单元）另立 shared 刀经 bridge 登记，
  本刀 `shared.tokens.pas` 零代码改动。

## G15-3 `TuiUcsToUtf8`：保留书面（core 非等价）

- 审计：core 等价面为 `text.utf8.UTF8EncodeToStr`（经 `UTF8Encode` 单源），
  非法码点（>`$10FFFF` / 孤代理 `$D800-$DFFF`）返 `''`；
  本函数（`input.pas:38-56`）同等输入返 `'?'` fail-closed（门测
  `test_input` surrogate/beyond-max 两例钉住）。替换即行为变化，故**不委托**。
- 去向：**保留书面**——`input.pas` 头注 + 本节；反哺队列 GQ5（`bridge §6.10`）
  已登记等价面审计结论；若 core 未来接受 `'?'` 替换形参面再议委托。

## G15-4 mermaid relay 门面：保留书面 + 迁移计划（保留）

- 现状：`mermaid.pas:180-500` 全为一行 relay；引用约数 128（实测谓词：
  `tests/tui/test_mermaid.lpr` relay 家族约 133 + `test_loop.lpr` 约 18；
  src 消费 2 单元 `scrollback.mermaid/types`）。
- 去向：**保留书面**——本刀不动 128 引用；迁移分批见 `mermaid.pas` 头注
  （B1 测试按簇迁直引 → B2 src 2 消费迁直引 → B3 门面删 relay 留别名 →
  B4 删文件并同步 allowlist），每批 `make test-tui` 绿 + 双 guard 绿。

## 三仓对照（关键设计，借鉴/拒绝/理由）

- codex（`helpers.rs` 紧凑串 half-up + 大写 K/M/B/T）：借鉴——口径已对齐，
  单源收敛方向一致；拒绝——无（阈值走 version D1-D4 为本仓单源要求）。
- opencode（会话/渲染薄门面聚合）：借鉴——门面保调用面 + deprecated 一轮删
  版号节奏；拒绝——一次性全迁（churn 大，取 B1-B4 分批）。
- grok-build（mermaid 首版图型范围 + fallback）：借鉴——图型范围与源码落框
  fallback 语义；拒绝——门面与实现同文件（本仓 K4.1 六簇已拆，门面只做 relay）。
- 实现不 `uses` 三仓（对照仅设计输入）。
