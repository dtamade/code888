# workspace/tools 子域 allowlist（ws-tools-allowlist）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 来源：`docs/plans/five-phase-89ebc79139045f9fdf4351c9433fa4b6.md` §3
> （`workspace.*禁引tools.*`，`tools.*禁引workspace.*`，`workspace内部…只向core单向依赖`，
> `tools内部各Tool*只向registry/converters/base依赖`）。
> 行为判定以 `scripts/check-modules.sh`（`wstools_denied()`/`wstools_dom()`）exit code 为准，本文只注映射。
> 范围：只做守护口径落盘，不改 `src/` 语义与物理布局（平铺 `src/*.pas` 不动，unit 名不变）。

## 1. 子域清单（ws 8 + tools 22 全覆盖，另预留 2）

- `ws-base(3)`：`code888.workspace.permission`、`code888.workspace.worktree.util`、
  `code888.workspace.worktree.store`（叶，零 `workspace.*` 依赖）
- `ws-core(2)`：`code888.workspace.core`、`code888.workspace.git`
 （`core` 零 `workspace.*` 依赖；`git` 仅读 base 叶 + `core` 类型）
- `ws-ops(2)`：`code888.workspace.worktree`、`code888.workspace.restore`（装配者，可组装全域）
- `ws-facade(1)`：`code888.workspace`（薄转发，仅 `workspace.core`）
- `tools-base(8)`：`code888.tools.base`、`code888.tools.errors`、`code888.tools.truncate`、
  `code888.tools.fuzzy`、`code888.tools.graph`、`code888.tools.mcp`、
  `code888.tools.validate`、`code888.tools.converters`（中性叶，仅 base 内聚；
  `converters` 为 toolctx 阶段预留，现状不存在）
- `tools-reg(2)`：`code888.tools.registry`、`code888.tools.assemble`（装配者；
  `assemble` 为 tools-assemble 阶段预留单源，现状不存在）
- `tools-impl(13)`：`code888.tools.exec`、`fetch`、`fs`、`git`、`lsp`、`media`、`memory`、
  `meta`、`patch`、`planmode`、`question`、`search`、`skill`（叶协作）
- `tools-facade(1)`：`code888.tools`（聚合顶，允全向）

归属注：`workspace.permission` 为中性政策类型（纯数据 + 纯函数裁决，无 IO），
`tools.*` 对它的 7 处引用（`base/registry/exec/fetch/fs/search/门面`）为例外允许，
形同 `promptlib→tools.skill` 中性类型引用；Plan §3 `tools.*禁引workspace.*`
按字面将致现状 7 处全红、与“正常链绿”冲突，故本 allowlist 收窄为“仅 `permission`
例外”，其余 `workspace.*` 一律红；彻底解耦（`permission` 下沉或端口化）留待
tools-assemble 阶段修订本 allowlist。`workspace.worktree→workspace` 与
`workspace.restore→workspace` 为装配者取门面薄别名（门面只透传 `core`，无环），
记为合法不记为例外。

## 2. allowlist 矩阵（`wstools_denied()` 可执行版）

- 跨域互引禁令（禁令优先于同层合法，wstools-explicit-cap）：`workspace*`/`tools*`
  同属 `layer()`=2，同层互用默认合法，但本禁令先于同层判定——脚本先判
  `wstools_denied()` 再落 `layer()` 朝内判定。`ws→tools` 一律红（现状零引用，
  禁后仍绿）；`tools→ws` 仅 `→workspace.permission` 允（中性政策类型例外，
  现状仅 7 处 `permission`，禁后仍绿），其余一律红。值面不经 `uses` 直调：
  联网裁决面经 runtime `InjectToolContextPerTool` 门面注入（`TToolContext`/
  `TNetCtx` 盖章，空表即拒），git 句柄经同一门面注入 `GitRepo`
 （`IToolGitRepository` 端口归 tools 拥有，workspace 经适配供给）。
- `ws-base(3)`：仅允 base 内聚；`→ws-core/ws-ops/ws-facade` 一律红（叶须守叶；
  现状三叶零 `workspace.*` 依赖，禁后仍绿）。
- `ws-core`：`workspace.core` 零 `workspace.*` 依赖（→任一 `workspace.*` 即红）；
  `workspace.git` 仅允 `→ws-base + workspace.core`，`→ws-ops/ws-facade` 红
  （现状 `git→worktree.util` 合法，禁后仍绿）。
- `ws-ops(2)`：允全域（`ws-base/ws-core/ws-ops/ws-facade`；现状 `worktree→workspace/
  permission/core/store/util`、`restore→workspace/git/worktree/store` 合法）；
  无环由 `facade/base/core` 不反指 `ops` 保证（下两条钉死）。
- `ws-facade(1)`：仅允 `→workspace.core`（现状唯一边）；`→permission/git/restore/
  worktree.*` 红（防门面膨胀，与 `tools` 聚合顶形成对照：`workspace` 是薄转发，
  `tools` 才是聚合顶）。
- `tools-base(8)`：仅允 base 内聚；`→reg/impl/facade` 一律红
  （现状 `errors/truncate→base` 合法，`fuzzy/graph/mcp/validate/base` 零 `tools.*`
  依赖，禁后仍绿）。
- `tools-reg(2)`：允 `→base/impl/reg`；禁 `→tools` 门面（装配者不得回指聚合顶；
  现状 `registry→base` 合法；预留 `assemble→impl/reg` 合法，禁后仍绿）。
- `tools-impl(13)`：允 `→tools-base/tools-impl`；禁 `→reg/facade`
  （现状 `lsp/patch/search→fs` 叶协作、`fetch→truncate`、`search→fuzzy` 合法；
  `impl→registry/门面` 缺席故禁后仍绿）。
- `tools-facade(1)`：允全向（现状 `tools→exec/fetch/fs/git/lsp/media/meta/patch/
  question/registry/search/skill/truncate/validate/permission` 合法；由下三域禁回指保证无环）。

`tools-impl↔tools-impl` 双向为例外而非逆链：`lsp/patch/search→fs` 为叶间协作，
子域级同列允许；真正的逆链是叶回指装配（`impl→registry/门面`）与装配回指聚合
（`reg→门面`）及底座外溢（`base→外`），必红。`ws-ops→ws-facade` 为装配者取型，
非逆链（门面不反指 `ops`）。

## 3. 反例清单（逆链必红，还原后须绿）

- `ws→tools`：`workspace.git→tools.git`、`workspace.restore→tools.registry`、
  `workspace.core→tools.base`
- `tools→ws（非 permission）`：`tools.git→workspace.core`、`tools.exec→workspace.worktree.store`、
  `tools.lsp→workspace`
- `impl→聚合`：`tools.git→tools`（`impl→门面`）、`tools.exec→tools.registry`（`impl→reg`）
- `reg→聚合`：`tools.registry→tools`（`reg→门面`）
- `base→外`：`tools.errors→tools.exec`（`base→impl`）、
  `workspace.permission→workspace.core`（`base→core`）
- `facade→ops`：`workspace→workspace.git`（薄转发膨胀）
- `git→ops`：`workspace.git→workspace.worktree`

## 4. 正常链（须绿）

- `tools.base→workspace.permission`、`tools.registry→workspace.permission`、
  `tools.exec→workspace.permission`、`tools.fetch→workspace.permission`、
  `tools.fs→workspace.permission`、`tools.search→workspace.permission`、
  `tools→workspace.permission`
- `workspace→workspace.core`、`workspace.git→workspace.worktree.util`、
  `workspace.worktree→workspace/permission/core/store/util`、
  `workspace.restore→workspace/git/worktree/store`
- `tools.errors→tools.base`、`tools.truncate→tools.base`、
  `tools.lsp→tools.fs`、`tools.patch→tools.fs`、`tools.search→tools.fs/fuzzy`、
  `tools.fetch→tools.truncate`、`tools.registry→tools.base`、
  `tools→exec/fetch/fs/git/lsp/media/meta/patch/question/registry/search/skill/truncate/validate`

## 5. 验证

1. `sh scripts/check-modules.sh; echo $?` 须 `0`（`WS-TOOLS-SUB-DEP` 为空）。
2. 反例：临时给任一 `workspace.*` 加 `uses code888.tools.git`（或任一 `tools-impl`
   加 `uses code888.workspace.core`，或 `tools.git` 加 `uses code888.tools`），
   脚本须非 `0` 且报 `WS-TOOLS-SUB-DEP`；还原后重跑须 `0`。
   禁令优先反例：临时给任一 `tools-impl` 加 `uses code888.workspace.core`
  （同层 `layer()`=2 互用默认合法，但跨域禁令须先红），脚本须非 `0` 且报
   `WS-TOOLS-SUB-DEP` 而非放行；还原后重跑须 `0`。
3. 门面注入：`TestWsToolsFacadeInjection`（`tests/tools/test_tools.lpr`）——
   同一裁决面 `Decide` 放行后经 `ToolCtxFromSlices` 盖章的 `TNetCtx` 进窄主路
   `ToolFetchUrl` 须同语义放行；`GitRepo=nil` 时 `ToolGitStatus`/`ToolGitDiff`
   具名 fail-closed（`no git repository attached`），注入后由适配供给（门测只断
   nil 拒绝面，不启动真仓库）。
4. `make test-workspace test-worktree test-tools` 绿；`time sh scripts/check-modules.sh` 与
   `docs/plans/layer-mapping.md` §8 基线差 `≤20%`（脚本仅增注释分支，热路径零改；
   `src/` 注释零热路径，性能零影响）。


I01a-d2 增补：`code888.tools.filechanges` 属 tools-base 中性事实捕获叶，只有 protocol + core 依赖；fs/patch 可向它依赖，禁止其回指 tools 实现/注册/门面。现行分类与拒绝规则在 check-modules.sh 同批更新。
