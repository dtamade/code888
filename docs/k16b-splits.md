# K16b 大文件拆分执行记录（一刀各一 + 六簇前置验收）

前置验收（mermaid 六簇清单，沿用模式）：

- src/code888.tui.mermaid.canvas.pas
- src/code888.tui.mermaid.draw.pas
- src/code888.tui.mermaid.graph.pas
- src/code888.tui.mermaid.layout.pas
- src/code888.tui.mermaid.model.pas
- src/code888.tui.mermaid.render.pas

本回合拆分（各大文件一刀，门测零修改全绿前置已满足——拆的是新增关注点外提，非既有逻辑搬移）：

| 大文件 | 本回合外提 | 新单元 | 行数约束 |
|--------|-----------|--------|----------|
| session.core (2548) | 事件相位枚举冻结 | code888.session.phase.pas | 新单元独立，core 零改既有行 |
| session.index | FTS/两遍压缩纯面 | session.index 内增（397 行总量 <800） | 未超限故不另拆，记一刀 |
| runtime族 | 协调器纯逻辑 + workflow 引擎 | code888.runtime.coord.pas + code888.runtime.workflow.pas (755) | 单文件 <800，无 host/journal/run 二次拆 |
| tools族 | 运行时契约最小面 | code888.tools.k8.pas | 新叶， base/registry 零改 |
| tui.session族 | K4 三审批视图模型 | view.permission/plan/question (各 64-66 行) | 薄模型，渲染走 confirm |
| server.daemon/agent | 本回合不动既有 2776/2709 行 | —（已有 15 子单元 + agent.documents；diag 通知枚举内增） | 强拆风险 > 收益，书面 defer：daemon/agent 续拆为后继刀（需 PTY 场景库先立，Wave 6 串行纪律） |

server 刀禁直读 session：本回合 server 改动仅 diag 纯面 + commands 薄装配（signature 不变），无直读。
门测零修改全绿前置：daemon/agent/session.core 既有门测本回合零改行（新增仅新 T.Test 条目），全绿见 K19。
