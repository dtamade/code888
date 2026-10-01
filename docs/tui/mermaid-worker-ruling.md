# G25 mermaid worker 裁决执行书（线程 vs 子进程；Wave 6 首刀）

> 去向登记：真 worker 子进程面排后刀（G26 后另起刀）；本刀交付执行协议 + 超时链证据 + 回退门测。
> CONTRACT 主节见 `docs/tui/CONTRACT.md` §38（§37 后追加，只增不改旧节）；本文件为 defer 统一格式附录。

## 1. 借鉴/拒绝/理由

| # | 对照项 | 借鉴 | 拒绝/理由 |
|---|--------|------|-----------|
| G1 | grok `xai-grok-markdown/src/mermaid/engine.rs`：`RenderLimits { max_source_bytes: 64*1024 }` + `render_checked`（超限不进引擎） | 64KiB 输入上限单源（U2 `kMermaidWorkerMaxSrcBytes` 已立；本刀执行协议输出上限复用同一单源）+ 先限后渲 | 拒照搬 `catch_unwind` 裸吞错：Pascal 侧为异常隔离 + 超时杀，禁裸吞 |
| G2 | grok `xai-grok-markdown/src/mermaid/mermaid_worker.rs`：`RENDER_TIMEOUT 3s / OPEN 20s` + `timeout_for(quality)` 分档 + `run_with_timeout` 真进程 kill + 失败回退代码块 | 超时三档单源（U2 `MermaidWorkerTimeoutMs` 3000/10000/20000ms 已立）+ 超时 kill + 进程组回收语义 + 失败回退落源 | 拒照搬 mmdc/Chromium 光栅管线与 `MAX_OUTPUT_MEGAPIXELS 32` 数值：本仓 Unicode 盒绘图，三重封顶 `200/60/48000` 单源不变 |
| G3 | grok `subprocess` 面：超时 kill + 进程组回收 | 执行协议 `NewProcessGroup(True)` 恒开 + core `Timeout/Output/WaitWithOutput` 链（本刀门测真进程驱动） | — |
| C1 | codex：无同形真 worker 面 | 无物可借 | 拒照搬线程模型：线程在 abort 下同样被带走，且杀不掉失控渲染 |
| O1 | opencode：渲染为前端侧，无隔离执行语义 | 无物可借 | 拒照搬前端渲染线程：同上，无隔离性 |

对照仓版本锚点沿 `docs/remediation.md` §0。

## 2. 裁决

- 缺省子进程隔离，线程为备选（沿 U5-U2-render.md §2；CONTRACT §27/§38 冻结）。
- 理由一（沿 grok 思想）：`panic="abort"` 下同步渲染无法自我超时，只有外部主体能 wall-clock kill。
- 理由二（Pascal 成本）：短命子进程低成本 + 天然复用失败回退语义。
- 备选去向：`edit_highlight_worker` 式单线程 + mpsc + tick 轮询，作后刀轻量升级候选，不做缺省。

## 3. 去向（无悬空）

- 真 worker（子进程 spawn/超时 kill/失败回退端到端）：G26 后另起刀；执行面拟落
  `tui.{mermaid,mermaid.*,loop}` 最小必要改动，优先不动 loop 系。
- 本刀交付：执行协议纯面（`MermaidWorkerExecNewProcessGroup/MaxOutputBytes`）+
  超时链真进程证据（`sleep 5` → `TimedOut` + 有界返回）+
  超限/超字节回退门测（`FallbackArt` fail-closed 保持）。
- 纪律：无公开 API 变更；`uses` 只走 nextpas.core facade；主循环永不 block（有界等待断言）；
  不碰 `render/img/tree/complete/picker/theme/terminal/statusproc`。
