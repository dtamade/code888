# archive/ — 文档归档区

> **非权威**：归档 = 历史执行产物（设计/计划/审查记录），供回溯「当时怎么想/怎么改」。
> 权威 = ROADMAP §1.3/§8 + 模块 CONTRACT/ARCHITECTURE + design-conventions。
> 归档不参与「先读」路径；链接只从引用方（docs/README 等）按映射指向本区。

## 分区规则

- `archive/` **镜像原相对路径**：`archive/plans/`、`archive/superpowers/`、`archive/tui/`。
- 归档文件**内部相对链接自洽**（相对自己所在目录解析，可越区：如 `archive/tui/` 内
  指向 `../../archive/plans/phase1.md`）。
- 归档纪律：一律 **git mv**（保历史）；删除仅限「全仓零引用且内容被完全取代」。
- docs-check 含 archive/（Makefile find docs 扫入）——归档文件外部相对链接须写对
  `../..` 前缀，否则门测红。

## 原路径 → 新路径映射表

| 批次 | 原路径 | 新路径 | 内容 |
|------|--------|--------|------|
| A | `docs/superpowers/` | `docs/archive/superpowers/` | 2026-08-05/06 单刀设计规格（specs 29）+ 执行计划（plans 29） |
| B | `docs/plans/phase0.md` | `docs/archive/plans/phase0.md` | 文档基线（DONE，被 ROADMAP/四件套取代） |
| B | `docs/plans/phase1.md` | `docs/archive/plans/phase1.md` | 空壳竖切（DONE，被 ROADMAP §8 取代） |
| C | `docs/tui/LAYOUT-REVIEW.md` | `docs/archive/tui/LAYOUT-REVIEW.md` | LAYOUT 审查记录（修订已并入 LAYOUT.md v2） |
| C | `docs/tui/DESIGN-FROM-GROK.md` | `docs/archive/tui/DESIGN-FROM-GROK.md` | 曾对照 grok-build 的 UX 附录（灵感已吸收） |
| D | `docs/tui/SUBTREE-CLOSEOUT.md` | —（删除；内容已并入 `docs/tui/TREE.md` §3.5） | S42/S43/S44 规格—评审—门测对应索引（2026-09-28 冻结落盘；全仓零引用，内容被完全取代） |
| D | `docs/tui/smoke-b64-20260908.log` | `docs/archive/tui/smoke-b64-20260908.log` | 真 TTY 冒烟日志（2026-09-08 B61-B64 回归；移出文档目录，历史证据保留） |

## 事件日志

| 日期 | 批次 | 动作 | 映射 |
|------|------|------|------|
| 2026-08-14 | A | superpowers 58 文件 git mv | 上表 A |
| 2026-08-14 | B | phase0/phase1 git mv + 引用者 9 文件同步 | 上表 B |
| 2026-08-14 | C | tui 历史 2 文件 git mv + 引用同步 | 上表 C |
| 2026-09-28 | D | 冻结落盘：SUBTREE-CLOSEOUT 删除（并入 TREE §3.5）+ smoke-b64 日志 git mv + tui/README 索引同步 | 上表 D |

## 纪律提示

- 新增归档：`git mv` 入对应子区 + 追加本表（日期+批次+映射）+ docs/README 档案节
  + 事件日志 + `make docs-check`。
- 引用方（docs/README / ROADMAP / design-conventions / 各模块 README）的链接
  一律指向归档位，不得指回原路径。
