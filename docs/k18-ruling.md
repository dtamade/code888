# K18 分发与规模治理裁决表（17 裁决 + 4 保持，以表为准）

> 本刀零 src 改动（除 NOTICE 新建 + Makefile 注释已落盘）；adopt 项另立 K18-x 刀，默认关。
> 对照：grok-build 分发面（bundle/marketplace/dashboard）+ 规模面（graph/gix/hunk/sampler/hover/fsnotify）。

| # | 项 | 裁决 | 理由 / 落点 |
|---|----|------|-------------|
| 1 | bundle 缓存 | defer | 需发行流水线，当前 tarball 可复现已够用；K18-x 候选 |
| 2 | marketplace | defer | 需签名分发面（依赖 K5 签名落地后）；K18-x 候选 |
| 3 | dashboard | defer | 需可观测聚合（依赖 K17 通知落地后）；K18-x 候选 |
| 4 | foreign-sessions | defer | 需跨会话安全模型；K18-x 候选 |
| 5 | active-sessions | adopt（最小） | 已有 server.presence/diag 快照清单，KEEP 现状即最小可用 |
| 6 | secrets | defer | 需 KMS/保险库对接面（core 无面）；K18-x 候选 |
| 7 | extra-ca | defer | 需传输层 CA 注入（core http 面确认后）；K18-x 候选 |
| 8 | graph（全量） | defer | 保持 `TNullGraphSearch` 诚实骨架；全量图检索另立大刀 |
| 9 | gix-status | defer | 需 core git 增量面；K18-x 候选 |
| 10 | hunk-tracker | defer | 依赖 gix-status；随 9 |
| 11 | compaction-transcript | adopt（最小） | 显示侧经 session.export/tui.review 现有面，KEEP 现状 |
| 12 | memory（规模化） | defer | 最小闭环已立（默认关）；规模化（向量/持久索引）另立大刀 |
| 13 | fuzzy（规模化） | defer | K4.5 已立；10 万行级索引随 K7 FTS 面复用，不另起面 |
| 14 | sampler（解耦） | adopt（最小） | K10 分层契约已立（rulings + 重试顶 + doom 隔离），即解耦 |
| 15 | hover/多模态预览 | adopt（最小） | hover 判据已在 view.hover，图片占位已在 tui.img，KEEP 现状 |
| 16 | fsnotify 增量刷新 | defer | 需 core fs 监听面；K18-x 候选 |
| 17 | 远端压缩路径 | defer | 需传输压缩面；K18-x 候选 |

保持项（4，不做，书面）：

| # | 项 | 状态 |
|---|----|------|
| K1 | otel | 不做（diag 快照书面：`otel: not implemented`） |
| K2 | 75+ 模型表 | 不做（已裁决：不维护大模型目录） |
| K3 | Env overlay + GetOrigin | 已最佳，保持 |
| K4 | taxonomy/version/persistence 三字段 | K6.1 已立，保持 |

NOTICE 一致性：`make package` 后 tar 含 `THIRD-PARTY-NOTICES`（Makefile 已接线，K19 验收点名）。
dev/dist flags：Makefile 顶部注释已分离（dev 默认 `-O1 -gl -Sg`，dist `-O2 -Xs -XX`），加固说明落盘。
