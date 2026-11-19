# code888 — AI / 人开工入口

> 完整规范：[`docs/design-conventions.md`](docs/design-conventions.md)。  
> 进度：[`docs/plans/ROADMAP.md`](docs/plans/ROADMAP.md)。

## 产品与原则（必须遵守）

1. **旗舰定位**  
   code888 要做 **Pascal 界的旗舰级** AI coding agent 运行时（模块化、性能、可扩展、优雅），不是玩具壳。**所有代码与架构实现一律高质量高标准**（常驻指令，2026-10-16）：关键设计单源收敛、失败优先门测、真实构建与门禁证据、不留 TODO/占位/半成品。

2. **实现底座唯一**  
   底层能力 100% 来自 **nextpas.core.**（http / io / json / fs 等 facade）  
   **禁止**引用 FPC RTL（Classes.TStream、SysUtils、System. 等）作为 app 代码路径；**只** `uses nextpas.core.io.*`、`nextpas.core.json.*` 等 facade。  
   stream_adapter 存在于 core 内；code888 不得作为公开依赖使用。  
   core 缺能力时**不许**回退 RTL——走第 7 条反哺补齐（新 facade 或新模块均可）。  
   code888 内沉淀的通用能力（解析 / 算法 / 容器）应抽成 nextpas.core 新模块，保持项目层薄；每轮打磨顺带审视一次。  
   → [`docs/nextpas-core-bridge.md`](docs/nextpas-core-bridge.md)

3. **设计方法论：多仓对照 · 择优（强制）**  
   每个**关键设计**必须打开、比较、选择最好的方案，对照对象固定为：  
   - `~/projects/codex`  
   - `~/projects/opencode`  
   - `~/projects/grok-build`  
   - `~/projects/deepseek-harness`（2026-11-09 加入：第四家，插件内核/事件溯源/性能预算门）
   - `~/projects/t3code`（2026-11-19 加入：第五家，多端协同、共享客户端与移动端体验）
   写清借鉴/拒绝/理由；**实现不 `uses` 这些仓**。  
   → [`docs/reference-codebases.md`](docs/reference-codebases.md) · design-conventions **§0.3**

4. **按模块开发（强制）**  
   一次主攻 **一个** 模块（见 registry + ROADMAP §1）：读 CONTRACT → 实现本模块 → `tests/<module>` 门测绿 → 再下一模块。  
   **Phase** = 产品验收打包，**不是**同时在多个模块里摊半成品。  
   → [`docs/plans/ROADMAP.md`](docs/plans/ROADMAP.md) §1

5. **契约与进度**  
   - API/不变量：模块 **CONTRACT** + design-conventions §7  
   - 下一刀：只认 **ROADMAP**（模块序优先）  
   - 测试：`nextpas.core.test` · 基准：`nextpas.core.bench`

6. **重要变更要提交**  
   路线图、契约、模块增量等落盘后，作者应 **自行 git commit** 并写清说明（`feat(<module>): …`）。

7. **core 反哺必须开 worktree（强制）**  
   任何对 `nextpas.core` 的改动/反哺：**先 `git worktree add` 新 worktree** → 在里面完成 + 自测 → 安全合并回 core main（对方工作树干净才可合；有未提交改动先停下来问）→ **最后清理新开的 worktree**。  
   **禁止**直接在 core 的 main 工作树上改动——core 是多人共享仓，main 上摊改动会卡住所有依赖方（本仓 `make test` 直接编译 core 源码）。

8. **变更纪律：跨仓消费时序 · 并行会话写者边界（2026-10-19 起）**  
   跨仓能力**消费时序**：core 能力**先落 `origin/main`** 并登记进 `scripts/core-required-symbols.txt`（该清单第 2 列 rev 只作 advisory 追溯、**永不参与比较**），app 侧才可消费；开工硬门 `make check-core`（本仓消费的 core 能力缺失即红；口径单源见 `docs/nextpas-core-bridge.md` §2.4）。  
   **并行会话写者边界**：主树脏时验收以 HEAD 为准，禁把他人未提交改动当基线；只读写者/分支清单 `sh scripts/worktrees.sh`；细则单源见 `docs/design-conventions.md`「并行会话写者边界」。

## 建议阅读顺序

1. 本文件  
2. `docs/plans/ROADMAP.md`  
3. `docs/design-conventions.md` §0–§1  
4. `docs/nextpas-core-bridge.md`  
5. 当前 Phase 详文（见 ROADMAP）  
6. 相关模块 CONTRACT  

## 禁止

- 无五家对照就定关键产品设计（某家无相关材料须写明 N/A 与理由）
- 把对照仓当编译依赖或抄异语言公开 API  
- 绕过 core 旁路 IO/网络/git/终端  
- **uses FPC RTL**（`Classes`/`SysUtils`/`TStream`…）代替 nextpas.core  
- 公开 API 暴露 RTL `TStream`（应用 **`nextpas.core.io.IStream`** / BytesStream）  
- 默认公网 LLM 当 CI 门测  
- 手写第二套 test/bench 框架  
- **为赶 Phase 同时在多个模块摊半成品**（破坏可扩展/可重构）  
