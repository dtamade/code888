#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# 模块化守护（module-registry.md + design-conventions §0.2/§3 的可执行检查）
# 规则：
#   1. 依赖朝内 —— 低层单元不得 uses 高层单元（分层见 layer()，与 module-registry 对齐）
#   2. code888.protocol 子域内聚 —— types 零 code888 依赖；
#      filechanges 仅 types；validate/codec 仅 types+filechanges；fold 仅 types+validate；
#      子单元互指/回指门面/外层一律红（见 proto_denied()；纯叶子独立编译、无循环）
#   3. 禁止 FPC RTL 单元 —— Classes/SysUtils/Math/StrUtils/DateUtils/Process 不得出现在 uses
#      （范围：src + programs + tests + benchmarks；唯一豁免见 RTL_EXEMPT：
#       tests/provider/test_provider.lpr 的 SysUtils 仅 B10 异类异常替身，测试专用，不进产品路径）
#      审批口径：RTL_EXEMPT 由 guard 任务定义，本脚本变量为唯一真相源；
#      新增豁免须同步更新本变量 + docs/plans/layer-mapping.md §7 附录并注明理由/轮次；
#      行为判定以本脚本 exit code 为准，grep 仅辅助。
#   4. core 门面 TC-DEP —— http 出站仅 provider，入站仅 server.http；git.libgit2 注册不入 cli/tui/server；
#      git 不入 protocol/config/hooks/cli/server/tools/permission；
#      core.tui 仅 tui；fs 不入 protocol/permission（见 core_denied()，与 bridge §7.1 对齐）
#   5. tui 四子域 allowlist —— core/view/session/feature（见 tui_denied()；
#      清单见 docs/plans/tui-allowlist.md；view/feature 禁回指 session 聚合、
#      session 禁回指装配顶、base 叶仅 base 内聚、逆链一律红）
#   6. ws/tools 子域 allowlist —— ws-base/ws-core/ws-ops/ws-facade 与
#      tools-base/tools-reg/tools-impl/tools-facade（见 wstools_denied()；
#      清单见 docs/plans/ws-tools-allowlist.md；ws→tools 一律红、
#      tools→ws 仅 permission 例外、base 叶仅 base 内聚、impl 禁回指 reg/facade、逆链一律红）
#   7. session 单源收敛（W2）—— index 低层禁直连门面（只许 session.core）；
#      消息轨写侧仅 runtime + session.core 定义 + checkpoint 内部（server/tui/cli
#      新增直写即红）；TUI 全局搜索禁直调 index 全量表（经门面 TrySessionFindBrief）
#   8. allow-list v2（T-51a/T-51b）—— 逐模块白名单机器源 scripts/module-allowlist.txt
#      （unit/允许前缀/理由/到期），与同一张 uses 图比对；默认硬门（T-51b 起），
#      MODULES_ALLOWLIST_ENFORCE=0 退回只报不拦、MODULES_ALLOWLIST_ONLY=1 只跑本相位。
#      未登记/过期/死例外 → 红；body 漂移（机器源未随 uses 图重建）同样判红——
#      再生成单源＝scripts/module-allowlist-regen.sh --check（本脚本末相位调用）。
#      uses 提取唯一实现＝scripts/uses-graph.sh（T-51a/T-58a 同源，本脚本不自带第二套解析）
# 结构债计数口径（R27 T7 书面；三项均按「命中行数」计：含注释行、一行算一条；
# 只减不增，改口径先改本块与下方守卫阈值；命令在仓库根实跑）：
#   src COMPAT      = grep -rn "COMPAT" src/*.pas | wc -l   （R27 实测：17）
#   src REMOVAL_IN  = grep -rn "REMOVAL_IN" src | wc -l     （R27 实测：113；
#                     与 docs/tui/CONTRACT.md §10「REMOVAL_IN 分布表」同式）
#   tools.pas 兼容转发 = grep -c "deprecated 'use " src/code888.tools.pas
#                     （R27 实测：28；N2 守卫冻结上限同值）
# 用法: scripts/check-modules.sh [repo-root]  (默认取脚本所在目录的上级)
set -u

ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
SRC="$ROOT/src"
# K0.1 豁免表：B10 异类异常替身必须真正属于另一异常族，测试专用，不进产品路径
RTL_EXEMPT="tests/provider/test_provider.lpr"
fail=0

# 分层（权威映射见 docs/plans/layer-mapping.md；数字仅表序，同层互用合法。
# 注：本函数数字（0 protocol → 4 表层）与 registry 表 L1/L2/L3 编号相反、
# 方向一致（均为依赖朝内）；行为判定以本脚本 exit code 为准）
# protocol* 统一 0 仅表外层最内；子域内序见 proto_rank()，
# 子域 allowlist 见 proto_denied()（纯叶子独立编译、无循环、越层必红）。
# 裁决：version=1 底座（零依赖，被所有外层依赖）；promptlib=4 表层
# （依赖 tools.skill 中性类型，被 tui 消费，故必须外于 tools）；shared=1
# 纯函数底座（含 shared.tokens，经 version D1-D4，被 tui/server 消费）。
# 双模过渡（physical-guard-decision）：现行平铺 src/*.pas 为真源，目标目录
# 布局（见 docs/plans/physical-isolation-decision.md §3）仅登记不搬，判据看
# unit 名不看路径，搬迁时本函数分支原样生效。
layer() {
  case "$1" in
    code888.protocol*)                       echo 0 ;;
    code888.diag*|code888.session*|code888.provider*|code888.auth*|code888.config*|code888.context*|code888.hooks*|code888.version*|code888.shared*|code888.errors*|code888.secrets*|code888.permission*) echo 1 ;;
    code888.workspace*|code888.tools*)       echo 2 ;;
    code888.runtime*|code888.lsp*)           echo 3 ;;
    code888.cli*|code888.tui*|code888.server*|code888.promptlib*|code888.acp*) echo 4 ;;
    *)                                       echo 9 ;;
  esac
}

# code888 依赖归一化（deps 正则在实现体全限定名处截断：
# types.TMessage → "types." 尾点；cpAlwaysStop → "types.cp" 小写后缀）。
# 去尾点后逐级上剥直到命中 src/<unit>.pas；无命中返回去尾点原值交 UNKNOWN-DEP。
canon_code888() {
  d="$1"
  while case "$d" in *.) true;; *) false;; esac; do d="${d%.}"; done
  orig="$d"
  while [ -n "$d" ]; do
    if [ -f "$SRC/$d.pas" ]; then printf '%s' "$d"; return; fi
    case "$d" in *.*) d="${d%.*}";; *) break;; esac
  done
  printf '%s' "$orig"
}

# protocol 子域内序（types 0 → filechanges 1 → validate/codec 2 → fold 3 → 门面 4；仅报错可视化）
proto_rank() {
  case "$1" in
    code888.protocol.types) echo 0 ;;
    code888.protocol.filechanges) echo 1 ;;
    code888.protocol.validate|code888.protocol.codec) echo 2 ;;
    code888.protocol.fold) echo 3 ;;
    code888.protocol) echo 4 ;;
    *) echo 9 ;;
  esac
}

# protocol 子域 allowlist（回 0=命中禁止，调用方报错；回非0=允许；与 core_denied 同形）
proto_denied() {
  unit="$1"; dep="$2"
  case "$unit" in
    code888.protocol.types)
      case "$dep" in code888.*) return 0;; esac
      return 1 ;;
    code888.protocol.filechanges)
      case "$dep" in code888.protocol.types) return 1;; code888.*) return 0;; esac
      return 1 ;;
    code888.protocol.validate|code888.protocol.codec)
      case "$dep" in code888.protocol.types|code888.protocol.filechanges) return 1;; code888.*) return 0;; esac
      return 1 ;;
    code888.protocol.fold)
      case "$dep" in code888.protocol.types|code888.protocol.validate) return 1;; code888.*) return 0;; esac
      return 1 ;;
    code888.protocol)
      case "$dep" in code888.protocol.types|code888.protocol.validate|code888.protocol.fold|code888.protocol.codec) return 1;; code888.*) return 0;; esac
      return 1 ;;
    code888.protocol.*)
      case "$dep" in code888.*) return 0;; esac
      return 1 ;;
    *) return 1 ;;
  esac
}

# tui 四子域（清单见 docs/plans/tui-allowlist.md；单元全覆盖无遗漏）
# core(15)：app/app.status/app.view/loop/loop.services/port/facade/launch/
#   launch.policy/runtimeport/runtimeport.cells/foldpersist/memo/memostore/
#   themeconfig（主题持久化桥：config.toml 读改写，同 foldpersist 归 core-base）
# view(21)：blockrender/dirty/input/layout/modal/render/render.row/review/scroll/
#   scrollback.*(7)/selection/terminal/tree/tree.nav/tree.tokens
# session(10)：session/session.*(9)
# feature(26)：mermaid/mermaid.*(6)/syntax/complete/slash/motion/statusproc/
#   theme/img/link/keybinds/escape/clipimage/filepane（image 伴生，归 feature；
#   filepane 为 FM 文件面纯单元，归 feature）+ editor.doc/highlight/
#   paste/filestate（E-EDITOR 家族 4；filestate = E2-T1 编辑状态机装配面）
#   + editor.lsp（T6.0 LSP 窄口纯契约）+ editor.lsp.requests（T6.3 L1 请求编排纯模型）
#   + editor.lsp.complete（T6.3 L2 补全结果→候选纯模型） + editor.lsp.hover（T6.3 L3 hover/签名纯解析叶）+ lsp.bridge（T6.1 L4 编辑器语义桥）
#   + editor.diagnostics（T6.2 L1 诊断纯模型）+ editor.problems（T6.2 L3 问题面板纯模型）
#   （udssnap 走下方单列分支，不计入本 26）
tui_dom() {
  case "$1" in
    code888.tui.app|code888.tui.app.status|code888.tui.app.view|code888.tui.loop|code888.tui.loop.services|code888.tui.port|code888.tui.facade|code888.tui.launch|code888.tui.launch.policy|code888.tui.runtimeport|code888.tui.runtimeport.cells|code888.tui.foldpersist|code888.tui.memo|code888.tui.memostore|code888.tui.themeconfig) echo core ;;
    code888.tui.blockrender|code888.tui.dirty|code888.tui.input|code888.tui.layout|code888.tui.modal|code888.tui.render|code888.tui.render.row|code888.tui.rowrender|code888.tui.review|code888.tui.scroll|code888.tui.scrollback.compat|code888.tui.scrollback.layout|code888.tui.scrollback.mermaid|code888.tui.scrollback.model|code888.tui.scrollback.projection|code888.tui.scrollback.types|code888.tui.scrollback.viewport|code888.tui.selection|code888.tui.terminal|code888.tui.tree|code888.tui.tree.nav|code888.tui.tree.tokens) echo view ;;
    code888.tui.session|code888.tui.session.*) echo session ;;
    code888.tui.mermaid|code888.tui.mermaid.*|code888.tui.syntax|code888.tui.complete|code888.tui.slash|code888.tui.motion|code888.tui.statusproc|code888.tui.theme|code888.tui.img|code888.tui.link|code888.tui.keybinds|code888.tui.escape|code888.tui.clipimage|code888.tui.filepane|code888.tui.editor.doc|code888.tui.editor.highlight|code888.tui.editor.paste|code888.tui.editor.filestate|code888.tui.editor.lsp|code888.tui.editor.lsp.requests|code888.tui.editor.lsp.complete|code888.tui.editor.lsp.hover|code888.tui.editor.diagnostics|code888.tui.editor.problems|code888.tui.lsp.bridge) echo feature ;;
    # D2 L1 UDS 快照订阅客户端面：tui 域内唯一允许 uses server.* 的例外
    #（见 docs/tui/tests/focused-gate.md TC-DEP-003 L1 注记；只读使用
    # server.udsrpc/discover/rpc/client，不改 server 行为）
    code888.tui.udssnap) echo feature ;;
    *) echo other ;;
  esac
}

# tui 子域 allowlist（回 0=命中禁止，调用方报错；回非0=允许；与 proto_denied 同形）
# core-base(8)叶仅 base 内聚；app 中枢允 base/view/feature 禁 session/装配顶；
# view 允 base/view/feature 禁 session/app/装配顶；session 允 base/app/view/
# feature/session 禁装配顶(loop/loop.services/launch/facade/runtimeport)；
# feature 允 base/view/feature 禁 session/app/装配顶；装配顶(loop/loop.services/
# launch/facade/runtimeport)聚合允许全向（由下三域禁回指保证无环）。
tui_denied() {
  unit="$1"; dep="$2"
  case "$unit" in
    code888.tui.port|code888.tui.foldpersist|code888.tui.memo|code888.tui.memostore|code888.tui.themeconfig|code888.tui.app.status|code888.tui.app.view|code888.tui.launch.policy|code888.tui.runtimeport.cells)
      case "$dep" in
        code888.tui.port|code888.tui.foldpersist|code888.tui.memo|code888.tui.memostore|code888.tui.themeconfig|code888.tui.app.status|code888.tui.app.view|code888.tui.launch.policy|code888.tui.runtimeport.cells) return 1 ;;
      esac
      return 0 ;;
  esac
  case "$unit" in
    code888.tui.app)
      case "$dep" in code888.tui.session|code888.tui.session.*) return 0 ;; esac
      case "$dep" in code888.tui.loop|code888.tui.loop.services|code888.tui.launch|code888.tui.facade|code888.tui.runtimeport) return 0 ;; esac
      return 1 ;;
  esac
  case "$unit" in
    code888.tui.loop|code888.tui.loop.services|code888.tui.launch|code888.tui.facade|code888.tui.runtimeport) return 1 ;;
  esac
  case "$unit" in
    code888.tui.blockrender|code888.tui.dirty|code888.tui.input|code888.tui.layout|code888.tui.modal|code888.tui.render|code888.tui.render.row|code888.tui.rowrender|code888.tui.review|code888.tui.scroll|code888.tui.scrollback.compat|code888.tui.scrollback.layout|code888.tui.scrollback.mermaid|code888.tui.scrollback.model|code888.tui.scrollback.projection|code888.tui.scrollback.types|code888.tui.scrollback.viewport|code888.tui.selection|code888.tui.terminal|code888.tui.tree|code888.tui.tree.nav|code888.tui.tree.tokens)
      case "$dep" in code888.tui.session|code888.tui.session.*) return 0 ;; esac
      case "$dep" in code888.tui.app|code888.tui.loop|code888.tui.loop.services|code888.tui.launch|code888.tui.facade|code888.tui.runtimeport) return 0 ;; esac
      return 1 ;;
  esac
  case "$unit" in
    code888.tui.session|code888.tui.session.*)
      case "$dep" in code888.tui.loop|code888.tui.loop.services|code888.tui.launch|code888.tui.facade|code888.tui.runtimeport) return 0 ;; esac
      return 1 ;;
  esac
  case "$unit" in
    code888.tui.mermaid|code888.tui.mermaid.*|code888.tui.syntax|code888.tui.complete|code888.tui.slash|code888.tui.motion|code888.tui.statusproc|code888.tui.theme|code888.tui.img|code888.tui.link|code888.tui.keybinds|code888.tui.escape|code888.tui.clipimage|code888.tui.filepane|code888.tui.settings|code888.tui.udssnap|code888.tui.editor.doc|code888.tui.editor.highlight|code888.tui.editor.paste|code888.tui.editor.filestate|code888.tui.editor.lsp|code888.tui.editor.lsp.requests|code888.tui.editor.lsp.complete|code888.tui.editor.lsp.hover|code888.tui.editor.diagnostics|code888.tui.editor.problems|code888.tui.lsp.bridge)
      case "$dep" in code888.tui.session|code888.tui.session.*) return 0 ;; esac
      case "$dep" in code888.tui.app|code888.tui.loop|code888.tui.loop.services|code888.tui.launch|code888.tui.facade|code888.tui.runtimeport) return 0 ;; esac
      return 1 ;;
  esac
  return 1
}

# ws/tools 子域（清单见 docs/plans/ws-tools-allowlist.md；ws 8 单元 + tools 22 单元全覆盖，
# 另预留 tools.assemble/tools.converters 给 tools-assemble/toolctx 阶段）
# ws-base(5)：permission/worktree.util/worktree.store/permission.gitrisk/worktree.guard
# （叶，base 内聚：permission→gitrisk、guard→permission/util 合法；→core/ops/facade 红）
# ws-core(2)：workspace.core/workspace.git（core 零 ws 依赖；git 仅读 base 叶 + core 类型）
# ws-ops(2)：worktree/restore（装配者，可组装全域；无环由 facade/base/core 不反指 ops 保证）
# ws-facade(1)：workspace（薄转发，仅 core）
# tools-base(9)：base/errors/truncate/fuzzy/graph/mcp/mcp.store/validate/converters（中性叶，仅 base 内聚）
# tools-reg(2)：registry/assemble（装配者，可组装 base/impl/reg；禁反指 facade）
# tools-impl(14)：exec/fetch/fs/git/lsp/lsp.codec/media/memory/meta/patch/planmode/question/search/skill
#   （叶协作，仅 base/impl；禁回指 reg/facade）
# tools-facade(1)：tools（聚合顶，允全向；由下三域禁回指保证无环）
wstools_dom() {
  case "$1" in
    code888.workspace.permission|code888.workspace.worktree.util|code888.workspace.worktree.store|code888.workspace.permission.gitrisk|code888.workspace.worktree.guard) echo ws-base ;;
    code888.workspace.core|code888.workspace.git) echo ws-core ;;
    code888.workspace.worktree|code888.workspace.restore) echo ws-ops ;;
    code888.workspace) echo ws-facade ;;
    code888.tools.base|code888.tools.errors|code888.tools.truncate|code888.tools.filechanges|code888.tools.fuzzy|code888.tools.graph|code888.tools.mcp|code888.tools.mcp.store|code888.tools.validate|code888.tools.converters) echo tools-base ;;
    code888.tools.registry|code888.tools.assemble) echo tools-reg ;;
    code888.tools.exec|code888.tools.fetch|code888.tools.fs|code888.tools.git|code888.tools.lsp|code888.tools.lsp.codec|code888.tools.media|code888.tools.memory|code888.tools.meta|code888.tools.patch|code888.tools.planmode|code888.tools.question|code888.tools.search|code888.tools.skill|code888.tools.mcp.wire|code888.tools.mcp.oauth) echo tools-impl ;;
    code888.tools) echo tools-facade ;;
    *) echo other ;;
  esac
}

# ws/tools 子域 allowlist（回 0=命中禁止，调用方报错；回非0=允许；与 proto_denied/tui_denied 同形）
# 跨域互引禁令：ws→tools 一律红；tools→ws 仅 permission 例外（中性政策类型，现状 7 处），其余红。
# 禁令优先于同层合法（wstools-explicit-cap）：workspace/tools 同属 layer 2，
# 同层互用默认合法，但跨域互引禁令先于同层判定（脚本先判 wstools_denied 再落 layer 朝内）。
# 值面经 runtime 门面注入（InjectToolContextPerTool 盖章进 TToolContext/TNetCtx），
# tools 不直调 permission Decide；git 句柄经同一门面注入 GitRepo（tools 拥有端口类型）。
# ws 域内：base 叶仅叶内聚（base→base 合法，tools-base 同形；→core/ops/facade 红）；
# core 零 ws 依赖；git 仅 base 叶 + core；
# ops 装配者允全域；facade 薄转发仅 core（防门面膨胀）。
# tools 域内：base 仅 base 内聚；reg 允 base/impl/reg 禁 facade；
# impl 允 base/impl 禁 reg/facade；facade 聚合允全向。
wstools_denied() {
  unit="$1"; dep="$2"
  case "$unit" in
    code888.workspace*)
      case "$dep" in code888.tools*) return 0 ;; esac
      ;;
    code888.tools*)
      case "$dep" in
        code888.workspace.permission) return 1 ;;
        code888.workspace*) return 0 ;;
      esac
      ;;
  esac
  case "$unit" in
    code888.workspace.permission|code888.workspace.worktree.util|code888.workspace.worktree.store|code888.workspace.permission.gitrisk|code888.workspace.worktree.guard)
      case "$dep" in
        code888.workspace.permission|code888.workspace.worktree.util|code888.workspace.worktree.store|code888.workspace.permission.gitrisk|code888.workspace.worktree.guard) return 1 ;;
      esac
      case "$dep" in code888.workspace*) return 0 ;; esac
      return 1 ;;
  esac
  case "$unit" in
    code888.workspace.core)
      case "$dep" in code888.workspace*) return 0 ;; esac
      return 1 ;;
  esac
  case "$unit" in
    code888.workspace.git)
      case "$dep" in
        code888.workspace.permission|code888.workspace.worktree.util|code888.workspace.worktree.store|code888.workspace.core) return 1 ;;
      esac
      case "$dep" in code888.workspace*) return 0 ;; esac
      return 1 ;;
  esac
  case "$unit" in
    code888.workspace.worktree|code888.workspace.restore) return 1 ;;
  esac
  case "$unit" in
    code888.workspace)
      case "$dep" in code888.workspace.core) return 1 ;; esac
      case "$dep" in code888.workspace*) return 0 ;; esac
      return 1 ;;
  esac
  case "$unit" in
    code888.tools.base|code888.tools.errors|code888.tools.truncate|code888.tools.filechanges|code888.tools.fuzzy|code888.tools.graph|code888.tools.mcp|code888.tools.mcp.store|code888.tools.validate|code888.tools.converters)
      case "$dep" in
        code888.tools.base|code888.tools.errors|code888.tools.truncate|code888.tools.filechanges|code888.tools.fuzzy|code888.tools.graph|code888.tools.mcp|code888.tools.mcp.store|code888.tools.validate|code888.tools.converters) return 1 ;;
      esac
      case "$dep" in
        code888.tools.mcp.wire|code888.tools.mcp.oauth) return 1 ;;
      esac
      case "$dep" in code888.tools*) return 0 ;; esac
      return 1 ;;
  esac
  case "$unit" in
    code888.tools.registry|code888.tools.assemble)
      case "$dep" in code888.tools) return 0 ;; esac
      return 1 ;;
  esac
  case "$unit" in
    code888.tools.exec|code888.tools.fetch|code888.tools.fs|code888.tools.git|code888.tools.lsp|code888.tools.lsp.codec|code888.tools.media|code888.tools.memory|code888.tools.meta|code888.tools.patch|code888.tools.planmode|code888.tools.question|code888.tools.search|code888.tools.skill|code888.tools.mcp.wire|code888.tools.mcp.oauth)
      case "$dep" in
        code888.tools.base|code888.tools.errors|code888.tools.truncate|code888.tools.filechanges|code888.tools.fuzzy|code888.tools.graph|code888.tools.mcp|code888.tools.mcp.store|code888.tools.validate|code888.tools.converters) return 1 ;;
      esac
      case "$dep" in
        code888.tools.exec|code888.tools.fetch|code888.tools.fs|code888.tools.git|code888.tools.lsp|code888.tools.lsp.codec|code888.tools.media|code888.tools.memory|code888.tools.meta|code888.tools.patch|code888.tools.planmode|code888.tools.question|code888.tools.search|code888.tools.skill|code888.tools.mcp.wire|code888.tools.mcp.oauth) return 1 ;;
      esac
      case "$dep" in code888.tools*) return 0 ;; esac
      return 1 ;;
  esac
  case "$unit" in
    code888.tools) return 1 ;;
  esac
  return 1
}

# uses 提取（唯一实现）＝ scripts/uses-graph.sh（T-51a/T-58a 同源）：
# 本脚本不再自带第二套解析，只在下方「uses 图」段一次性取图并全程复用。
# 等价性实测（证据 build/logs/t51a-equiv-edges.txt）：旧内联两阶段版 vs 单遍版，
# 同口径（补 0-9/_ 与尾点剥离）全仓 261 单元 2582 条边逐行零差异
# （旧版 13.0 s → 单遍版 0.21 s）；口径修正在 build/logs/t51a-graph-regex-fix.txt。

# TC-DEP core 门面 allowlist（bridge §4/§7.1 可执行版；改 uses 先改本文与注册表）
# core_denied: 回 0 = 命中禁止（调用方报错），回非 0 = 允许
core_denied() {
  unit="$1"; dep="$2"
  case "$dep" in
    nextpas.core.http*)
      # M14-L5-③ impl/ext 直链否决（bridge §4.1/§4.2 可执行化）：`http.impl.*`/`http.ext.*` 一律禁直链，
      # 唯一例外为 provider 装配 `http.impl.h1.client` 作传输工厂（D18 登记）；relay.dial/link 仅 facade。
      case "$dep" in
        nextpas.core.http.impl.h1.client)
          case "$unit" in code888.provider*) return 1 ;; esac
          return 0 ;;
        nextpas.core.http.impl*|nextpas.core.http.ext*)
          return 0 ;;
      esac
      # 出站唯一 provider（D18）+ tools.fetch 唯一收敛（K3）+ server.http 入站（M14 R1/R2 inbound only）+ server.relay.dial 出站第一跳（R3 dial：只经 ConnectWebSocket facade，不直链 http.impl.*）+ server.relay.link 出站常驻（R3 L2：只经 ConnectWebSocket facade + relay 纯面，不扩 dial 为常驻）
      # W2 MCP minimal loop: wire/oauth 两单元开口（http.client/intf/helpers 仅此两单元；mcp 本体仍禁 http）
      case "$dep" in
        nextpas.core.http.client|nextpas.core.http.intf|nextpas.core.http.client.helpers)
          case "$unit" in code888.tools.mcp.wire|code888.tools.mcp.oauth) return 1 ;; esac
          ;;
      esac
      # server.tls：入站面 TLS 接线（R03），与 server.http 同属入站；只用
      # transports facade 的 NewTlsServerStream，不直链 http.impl.*。
      case "$unit" in code888.provider*|code888.auth|code888.tools.fetch|code888.server.http|code888.server.web|code888.server.tls|code888.server.relay.dial|code888.server.relay.link) return 1 ;; esac
      return 0 ;;
    nextpas.core.git.libgit2*)
      # factory 注册归 workspace.git / runtime / worktree / session 侧持有；
      # cli/tui/server 不得直链注册
      case "$unit" in
        code888.cli*|code888.tui*|code888.server*) return 0 ;;
      esac
      return 1 ;;
    nextpas.core.git*)
      case "$unit" in
        code888.protocol*|code888.config|code888.hooks*|code888.cli*|\
        code888.server*|code888.tools*|code888.workspace.permission) return 0 ;;
      esac
      return 1 ;;
    nextpas.core.tui*)
      case "$unit" in code888.tui*) return 1 ;; esac
      return 0 ;;
    nextpas.core.fs*)
      case "$unit" in
        code888.protocol*|code888.workspace.permission) return 0 ;;
      esac
      return 1 ;;
    # W2 MCP minimal loop: agent.tools.mcp(.transport)/oauth.client/pkce ONLY wire/oauth;
    # process: wire/oauth open, mcp/store body denied (mcp stays http/process-free),
    # other existing process consumers (exec/lsp/workspace/tui) keep global allow.
    nextpas.core.agent.tools.mcp*)
      case "$unit" in code888.tools.mcp.wire|code888.tools.mcp.oauth) return 1 ;; esac
      return 0 ;;
    nextpas.core.oauth*)
      case "$unit" in code888.tools.mcp.wire|code888.tools.mcp.oauth) return 1 ;; esac
      return 0 ;;
    nextpas.core.process|nextpas.core.process.*)
      case "$unit" in code888.tools.mcp.wire|code888.tools.mcp.oauth) return 1 ;; esac
      case "$unit" in code888.tools.mcp|code888.tools.mcp.store) return 0 ;; esac
      return 1 ;;
    *) return 1 ;;
  esac
}

# ============================================================================
# uses 图（唯一提取源 scripts/uses-graph.sh；T-51a/T-58a 同源）
#   一次性取图 → 主循环 / programs-tests RTL 扫描 / editor 深依赖 / allowlist v2
#   全部复用同一张图。取图失败即置 fail（空图会让所有依赖规则静默放过，必须 fail-closed）。
# ============================================================================
USES_GRAPH="$ROOT/scripts/uses-graph.sh"
GRAPH_EDGES=$(mktemp "${TMPDIR:-/tmp}/check-modules-graph.XXXXXX" 2>/dev/null) || GRAPH_EDGES=""
GRAPH_OK=0
if [ ! -f "$USES_GRAPH" ]; then
  echo "USES-GRAPH-ERROR: uses 图提取器缺失: $USES_GRAPH（唯一提取源缺失＝依赖规则失效）"
  fail=1
elif [ -z "$GRAPH_EDGES" ]; then
  echo "USES-GRAPH-ERROR: mktemp 失败，无法生成 uses 图"
  fail=1
elif ! sh "$USES_GRAPH" edges "$ROOT" > "$GRAPH_EDGES"; then
  echo "USES-GRAPH-ERROR: uses-graph.sh edges 失败: $ROOT"
  fail=1
else
  GRAPH_OK=1
fi

# 单元 → 依赖（同一张图；图不可用时回空，fail 已在上面置位——不静默放过）
unit_deps() {
  [ "$GRAPH_OK" = 1 ] || return 0
  awk -F'\t' -v u="$1" '$1 == u { print $2 }' "$GRAPH_EDGES"
}

# 单文件 → 依赖（programs/tests/benchmarks 的 RTL 扫描用；字符串字面量由调用方先剥）
file_deps() {
  [ "$GRAPH_OK" = 1 ] || return 0
  sh "$USES_GRAPH" deps "$1" "$ROOT" 2>/dev/null
}

# ============================================================================
# allowlist v2 门（T-51a；机器源 + 同一张 uses 图）
#   机器源＝脚本同目录 module-allowlist.txt（TSV：unit/允许前缀/理由/到期）；
#   docs/module-registry.md 保持人读散文，不作解析源（T-51 卡）。
#   默认硬门（T-51b 起）：未登记边 / 过期条目 / 死例外 → fail=1；汇总行如实打印。
#   MODULES_ALLOWLIST_ENFORCE=0 → 只报不拦（本地排查用，合入门禁保持默认）
#   MODULES_ALLOWLIST_FILE=<path> → 覆盖白名单文件（负向测试入口）
#   边命中判据：dep == 前缀 或 dep 以「前缀 + .」开头（段边界匹配）；空前缀＝任意
#   死例外判据：某登记行未命中任何实测边（改名/删边后残留的豁免）
# ============================================================================
allowlist_v2_gate() {
  AL_SELF=$(cd "$(dirname "$0")" && pwd)
  AL_FILE="${MODULES_ALLOWLIST_FILE:-$AL_SELF/module-allowlist.txt}"
  AL_ENFORCE="${MODULES_ALLOWLIST_ENFORCE:-1}"
  AL_COUNTS=$(mktemp "${TMPDIR:-/tmp}/check-modules-al-counts.XXXXXX" 2>/dev/null) || AL_COUNTS=""
  if [ ! -f "$AL_FILE" ]; then
    echo "ALLOWLIST-ERROR: 白名单文件缺失: $AL_FILE（机器源缺失＝门禁失效）"
    fail=1
    return
  fi
  if [ "$GRAPH_OK" != 1 ]; then
    echo "ALLOWLIST-ERROR: uses 图不可用（见上方 USES-GRAPH-ERROR），白名单无法比对"
    fail=1
    return
  fi
  if [ -z "$AL_COUNTS" ]; then
    echo "ALLOWLIST-ERROR: mktemp 失败，无法比对白名单"
    fail=1
    return
  fi
  rm -f "$AL_COUNTS"
  awk -F'\t' -v today="$(date +%Y-%m-%d)" -v counts="$AL_COUNTS" '
    NR == FNR {
      if ($0 ~ /^[ \t]*#/ || $0 ~ /^[ \t]*$/) next
      if ($1 == "") { print "ALLOWLIST-MALFORMED: " $0 "（缺 unit 列）"; next }
      ri++
      rowu[ri] = $1; rowp[ri] = $2
      n = ++cnt[$1]
      pref[$1, n] = $2
      rowix[$1, n] = ri
      if ($4 != "" && $4 != "-" && $4 < today) {
        print "ALLOWLIST-EXPIRED: " $1 " -> " ($2 == "" ? "(任意)" : $2) " (到期 " $4 ")"
        expired++
      }
      next
    }
    {
      if ($0 == "") next
      if ($1 == "" || $2 == "") next
      e++
      ok = 0
      for (i = 1; i <= cnt[$1]; i++) {
        p = pref[$1, i]
        if (p == "" || $2 == p || index($2, p ".") == 1) {
          ok = 1
          hit[rowix[$1, i]] = 1
        }
      }
      if (ok) reg++
      else print "ALLOWLIST-UNREGISTERED: " $1 " -> " $2
    }
    END {
      for (i = 1; i <= ri; i++)
        if (!(i in hit)) {
          print "ALLOWLIST-DEAD: " rowu[i] " -> " (rowp[i] == "" ? "(任意)" : rowp[i])
          dead++
        }
      printf "%d %d %d %d %d\n", e, reg, e - reg, expired + 0, dead + 0 > counts
    }
  ' "$AL_FILE" "$GRAPH_EDGES"
  AL_SUM=$(cat "$AL_COUNTS" 2>/dev/null)
  rm -f "$AL_COUNTS"
  if [ -z "$AL_SUM" ]; then
    echo "ALLOWLIST-ERROR: 白名单比对未产出计数（awk 失败？），判红"
    fail=1
    return
  fi
  set -- $AL_SUM
  AL_E="${1:-0}"; AL_R="${2:-0}"; AL_U="${3:-0}"; AL_X="${4:-0}"; AL_D="${5:-0}"
  if [ "$AL_ENFORCE" = "1" ]; then AL_MODE="enforce"; else AL_MODE="report-only"; fi
  if [ "$AL_U" -gt 0 ] || [ "$AL_X" -gt 0 ] || [ "$AL_D" -gt 0 ]; then
    AL_VERDICT="FAIL"
  else
    AL_VERDICT="PASS"
  fi
  echo "check-modules: allowlist v2 [$AL_MODE] $AL_VERDICT — edges=$AL_E registered=$AL_R unregistered=$AL_U expired=$AL_X dead=$AL_D"
  if [ "$AL_ENFORCE" = "1" ] && { [ "$AL_U" -gt 0 ] || [ "$AL_X" -gt 0 ] || [ "$AL_D" -gt 0 ]; }; then
    echo "ALLOWLIST-ENFORCE: 未登记 $AL_U 条 / 过期 $AL_X 条 / 死例外 $AL_D 条 → 红（硬门默认开启；MODULES_ALLOWLIST_ENFORCE=0 仅本地排查）"
    fail=1
  fi
}

# T-51b 补：body 漂移门——机器源必须与当前 uses 图一致。
# 复用 module-allowlist-regen.sh --check 的再生成单源（不写第二套比较逻辑）；
# 实测 ~0.7 s。MODULES_ALLOWLIST_ENFORCE=0 时只报不拦（与上面同口径）。
allowlist_body_fresh_gate() {
  ALB_SELF=$(cd "$(dirname "$0")" && pwd)
  ALB_LOG=$(mktemp "${TMPDIR:-/tmp}/check-modules-al-fresh.XXXXXX" 2>/dev/null) || ALB_LOG=""
  if [ -z "$ALB_LOG" ]; then
    echo "ALLOWLIST-ERROR: mktemp 失败，无法校验 body 漂移"
    fail=1
    return
  fi
  if sh "$ALB_SELF/module-allowlist-regen.sh" --check >"$ALB_LOG" 2>&1; then
    echo "check-modules: allowlist body freshness PASS — $(tail -1 "$ALB_LOG")"
  else
    echo "ALLOWLIST-STALE: scripts/module-allowlist.txt body 与当前 uses 图不一致（机器源未重建）"
    tail -6 "$ALB_LOG"
    echo "ALLOWLIST-STALE: 修复：sh scripts/module-allowlist-regen.sh 重建 body 并提交"
    if [ "${MODULES_ALLOWLIST_ENFORCE:-1}" = "1" ]; then
      fail=1
    else
      echo "ALLOWLIST-STALE: MODULES_ALLOWLIST_ENFORCE=0 → 只报不拦"
    fi
  fi
  rm -f "$ALB_LOG"
}

# T-51a 快速通路（≤5 s 预算取证 / T-51b 硬门复用）：只跑图 + 白名单比对 + body 漂移
if [ "${MODULES_ALLOWLIST_ONLY:-0}" = "1" ]; then
  allowlist_v2_gate
  allowlist_body_fresh_gate
  rm -f "$GRAPH_EDGES"
  exit "$fail"
fi

for f in "$SRC"/*.pas; do
  unit=$(basename "$f" .pas)
  ulayer=$(layer "$unit")
  if [ "$ulayer" = 9 ]; then
    echo "UNKNOWN-LAYER: $unit 未映射分层，请登记 module-registry 后补 layer()"
    fail=1
    continue
  fi
  for dep in $(unit_deps "$unit"); do
    case "$dep" in code888.*) dep=$(canon_code888 "$dep");; esac
    [ -z "$dep" ] && continue
    [ "$dep" = "$unit" ] && continue   # 自引用（含归一后自指）
    case "$dep" in
      nextpas.core.*)
        if core_denied "$unit" "$dep"; then
          echo "CORE-DEP: $unit -> $dep 越权（bridge §4/§7.1 登记外 core 门面）"
          fail=1
        fi
        continue ;;
      Classes|SysUtils|Math|StrUtils|DateUtils|Process)
        # 白名单：nextpas.core.math 前缀（纯 facade，经 \bMath\b 误命中需排除，见 T02 risk）
        if [ "$dep" = "Math" ] && grep -qi "nextpas\.core\.math" "$f"; then
          continue
        fi
        echo "RTL-LEAK: $unit -> $dep  (禁止 FPC RTL，见设计公约 §0.2)"
        fail=1; continue ;;
    esac
    # protocol 子域内聚：纯叶子独立编译、无循环、越层必红（先于外层判定）
    case "$unit" in
      code888.protocol|code888.protocol.*)
        case "$dep" in
          code888.*)
            if [ ! -f "$SRC/$dep.pas" ]; then
              echo "UNKNOWN-DEP: $unit -> $dep 未映射分层"
              fail=1; continue
            fi
            if proto_denied "$unit" "$dep"; then
              echo "PROTOCOL-SUB-DEP: $unit(R$(proto_rank "$unit")) -> $dep(R$(proto_rank "$dep")) 越层/循环/越权（types零依赖；filechanges仅types；validate/codec仅types+filechanges；fold仅types+validate；门面四子单元）"
              fail=1
            fi
            continue ;;
        esac
        ;;
    esac
    # tui 子域内聚：四域 allowlist（清单见 docs/plans/tui-allowlist.md；先于外层判定；
    # tui→tui 命中即判，tui→非tui 落回 layer 朝内判定；同层互用仅 allowlist 内合法）
    case "$unit" in
      code888.tui*)
        case "$dep" in
          code888.tui*)
            if [ ! -f "$SRC/$dep.pas" ]; then
              echo "UNKNOWN-DEP: $unit -> $dep 未映射分层"
              fail=1; continue
            fi
            if tui_denied "$unit" "$dep"; then
              echo "TUI-SUB-DEP: $unit($(tui_dom "$unit")) -> $dep($(tui_dom "$dep")) 越层/循环/越权（见 docs/plans/tui-allowlist.md）"
              fail=1
            fi
            continue ;;
        esac
        ;;
    esac
    # ws/tools 子域内聚：互引禁令 + 域内方向（清单见 docs/plans/ws-tools-allowlist.md；先于外层判定；
    # ws/tools→ws/tools 命中即判，ws/tools→非ws/tools 落回 layer 朝内判定；同层互用仅 allowlist 内合法）
    case "$unit" in
      code888.workspace*|code888.tools*)
        case "$dep" in
          code888.workspace*|code888.tools*)
            if [ ! -f "$SRC/$dep.pas" ]; then
              echo "UNKNOWN-DEP: $unit -> $dep 未映射分层"
              fail=1; continue
            fi
            if wstools_denied "$unit" "$dep"; then
              echo "WS-TOOLS-SUB-DEP: $unit($(wstools_dom "$unit")) -> $dep($(wstools_dom "$dep")) 越层/循环/越权（见 docs/plans/ws-tools-allowlist.md）"
              fail=1
            fi
            continue ;;
        esac
        ;;
    esac
    dlayer=$(layer "$dep")
    if [ "$dlayer" = 9 ]; then
      echo "UNKNOWN-DEP: $unit -> $dep 未映射分层"
      fail=1; continue
    fi
    if [ "$ulayer" -lt "$dlayer" ]; then
      echo "REVERSE-DEP: $unit(L$ulayer) -> $dep(L$dlayer) 低层引用高层，违反依赖朝内"
      fail=1
    fi
  done
done

if [ "$fail" -eq 0 ]; then
  echo "check-modules: $(ls "$SRC"/*.pas | wc -l | tr -d ' ') 单元依赖方向朝内、RTL 干净、core 门面 TC-DEP 收敛"
fi
# K0.1：RTL 检查扩大到 programs/tests/benchmarks（仅 RTL 维，不做分层判定）
# 注：字符串字面量先剥离（门测断言文本含 SysUtils 字样，如 'no SysUtils path'，非依赖）
TMPF=$(mktemp "${TMPDIR:-/tmp}/check-modules.XXXXXX" 2>/dev/null) || TMPF=$(mktemp 2>/dev/null) || { echo "TMP-FAIL: mktemp 失败，无法执行 RTL 扫描"; rm -f "$GRAPH_EDGES"; exit 1; }
[ -n "$TMPF" ] || { echo "TMP-FAIL: mktemp 返回空，无法执行 RTL 扫描"; rm -f "$GRAPH_EDGES"; exit 1; }
trap 'rm -f "$TMPF"' EXIT INT TERM
for f in "$ROOT"/programs/*.lpr "$ROOT"/programs/*.pas "$ROOT"/benchmarks/*/*.lpr "$ROOT"/tests/*.lpr "$ROOT"/tests/*/*.lpr "$ROOT"/tests/*/*/*.lpr; do
  [ -e "$f" ] || continue
  rel="${f#$ROOT/}"
  case " $RTL_EXEMPT " in
    *" $rel "*) continue ;;
  esac
  sed "s/'\([^']\|''\)*'//g" "$f" > "$TMPF"
  for dep in $(file_deps "$TMPF"); do
    case "$dep" in
      Classes|SysUtils|Math|StrUtils|DateUtils|Process)
        if [ "$dep" = "Math" ] && grep -qi "nextpas\.core\.math" "$f"; then
          continue
        fi
        echo "RTL-LEAK: $rel -> $dep  (禁止 FPC RTL，见设计公约 §0.2)"
        fail=1 ;;
    esac
  done
done
rm -f "$TMPF"
trap - EXIT INT TERM

if [ "$fail" -eq 0 ]; then
  echo "check-modules: programs/tests/benchmarks RTL 干净（豁免：$RTL_EXEMPT）"
fi

# 退役面守护（runtime-caller-migrate + 图像降级落地 + K16c 垫片删除）：Bridge*8 / SetSandboxMode /
# PlaceImageEncoded 在 src/programs 零命中（生产调用方走主面 + 五端口，图像走元数据
# 降级；精确词匹配，RegisterFatBridge 等含 Bridge 子串的合法名不受影响；
# 判据见 docs/runtime/CONTRACT.md §3.8）。
# K16c 收口：TRuntime 31 deprecated 转发 + workspace ws*/wo* 19 别名已删除；
# 下列标识在 src/programs/tests/benchmarks 零命中（注释行除外，考古注释允许点名）。
# TRuntime 旧面经 Assembly 端口名拦截（SetPermissionContext 等在 ports/cluster/env/budget
# 仍为合法实现名，故只拦 `Rt.SetX(` 直调形——经 Assembly 端口的合法调用不受影响）。
for rid in ConfigureBridge BridgeExecRequest CreateBridgeProvider BridgeProviderName BridgeCompareProvider BridgeCompareExec BridgeInstallProvider BridgeOptimizeOnce SetSandboxMode PlaceImageEncoded; do
  if [ "$rid" = "SetSandboxMode" ]; then
    hits=$(grep -rn --include='*.pas' --include='*.lpr' -w "$rid" "$SRC" "$ROOT/programs" 2>/dev/null | grep -v 'src/code888.runtime.pas' | head -5)
  else
    # 注释行不算调用点：排除同行 {…} / // / (*…*) 内的提及（考古注释允许点名已下线 API）
    hits=$(grep -rn --include='*.pas' --include='*.lpr' -w "$rid" "$SRC" "$ROOT/programs" 2>/dev/null | grep -v -E "\{[^}]*$rid|//.*$rid|\(\*.*$rid" | head -5)
  fi
  if [ -n "$hits" ]; then
    printf '%s\n' "$hits" | while IFS= read -r line; do echo "RETIRED-SURFACE: $line"; done
    fail=1
  fi
done

if [ "$fail" -eq 0 ]; then
  echo "check-modules: retired surface gone (Bridge*8/SetSandboxMode/PlaceImageEncoded zero hits)"
fi

# K16c 收口：已删除面复活即红 ————————————————————————————————
# (a) TRuntime 旧直调面：`Rt.SetX(` 形（31 个已删方法任一复活即红；Assembly 端口
#     同名实现合法，不在此列；注释行除外）。
for rid in SetPermissionContext SetToolContext PrepareDecisionContext SetLogicalRoot SetMaxToolRounds SetBudgetLimits SetBudgetWarnThreshold SetDoomLoopThreshold SetProviderRetryPolicy BuildRetryPolicy SetCompactionBudget SetCompactionOptions GetCompactionOptions SetCompactionKnobs SetCompactionTokenBudget SetCompactionAuto SetCompactionProvider SetCheckpointPerPrompt SetCheckpointHost SetAssistantStreamCallback SetTurnRestartCallback SetRetryNoteCallback SetHookRegistry ApplyConfig EnablePhase3Tools SetApprovalStore SetConfirmCallback GetApprovalStore EnableSessionPersist; do
  hits=$(grep -rn --include='*.pas' --include='*.lpr' -E "(Rt|FRuntime|ARuntime|LOldRuntime|Rt2)\.$rid\s*\(" "$SRC" "$ROOT/programs" "$ROOT/tests" "$ROOT/benchmarks" 2>/dev/null | grep -v -E "\{[^}]*$rid|//.*$rid|\(\*.*$rid" | head -5)
  if [ -n "$hits" ]; then
    printf '%s\n' "$hits" | while IFS= read -r line; do echo "RETIRED-SURFACE: $line"; done
    fail=1
  fi
done
# (b) workspace ws*/wo* 别名：裸标识在 src/programs/tests/benchmarks 零命中
#     （定义宿主 code888.workspace.core.pas 自身除外；core 限定引用合法；注释行除外）。
for rid in wsDetached wsAttaching wsBoundMain wsCreatingWT wsBoundWorktree wsApplying wsNeedsResolve wsRemoving wsGone woAttach woTrust woCreateWorktree woBindWorktree woApply woSyncDirty woRemoveWorktree woRefreshStatus woCancelOp; do
  hits=$(grep -rn --include='*.pas' --include='*.lpr' -w "$rid" "$SRC" "$ROOT/programs" "$ROOT/tests" "$ROOT/benchmarks" 2>/dev/null | grep -v 'src/code888.workspace.core.pas' | grep -v 'code888\.workspace\.core\.' | grep -v -E "\{[^}]*$rid|//.*$rid|\(\*.*$rid" | head -5)
  if [ -n "$hits" ]; then
    printf '%s\n' "$hits" | while IFS= read -r line; do echo "RETIRED-SURFACE: $line"; done
    fail=1
  fi
done

# K16c: RegisterFatBridge 新增调用点守护 —— 胖桥唯一合法宿主为 tools.assemble
# （REMOVAL_IN t18b；新增业务逻辑引用即红，一行转发到单源豁免 = assemble 自身）。
fathits=$(grep -rn --include='*.pas' --include='*.lpr' 'RegisterFatBridge' "$SRC" "$ROOT/programs" "$ROOT/tests" "$ROOT/benchmarks" 2>/dev/null | grep -v 'src/code888.tools.assemble.pas' | grep -v 'src/code888.tools.registry.pas' | grep -v -E "\{[^}]*RegisterFatBridge|//.*RegisterFatBridge|\(\*.*RegisterFatBridge" | head -5)
if [ -n "$fathits" ]; then
  printf '%s\n' "$fathits" | while IFS= read -r line; do echo "RETIRED-SURFACE: $line"; done
  fail=1
fi

if [ "$fail" -eq 0 ]; then
  echo "check-modules: K16c retired shims gone (TRuntime*31/ws-wo*19 zero hits)"
fi
if [ "$fail" -eq 0 ]; then
  echo "check-modules: K16c fat bridge confined (RegisterFatBridge only in tools.assemble)"
fi

# N2 全局垫片只减不增：tools.pas/registry.pas 新增 deprecated 转发即红
# （28 处 REMOVAL_IN next-round 存量冻结；删除轮次见 docs/tools/CONTRACT.md §14.2）。
depbefore=$(grep -c "deprecated 'use " "$SRC/code888.tools.pas" 2>/dev/null || echo 0)
if [ "$depbefore" -gt 28 ]; then
  echo "N2-SHIM-GROWTH: tools.pas deprecated forwarding grew past 28 ($depbefore)"
  fail=1
fi

# T2 脏标/渲染单源守护（C1/C4/C5）：
# (a) 旧 QWord 口 TuiMarkDirty( 在 src 仅 dirty.pas 自身定义可出现
#     （anim 窄口已迁 core MarkRowDirty；render 图片直写走 TuiMarkDirtyFull；
#     注释行除外；tests/tui/test_dirty.lpr 旧口单元测试豁免）。
dirtyhits=$(grep -rn --include='*.pas' 'TuiMarkDirty(' "$SRC" 2>/dev/null | grep -v 'src/code888.tui.dirty.pas' | grep -v 'TuiMarkDirtyFull' | grep -v -E "\{[^}]*TuiMarkDirty|//.*TuiMarkDirty|\(\*.*TuiMarkDirty" | head -5)
if [ -n "$dirtyhits" ]; then
  printf '%s\n' "$dirtyhits" | while IFS= read -r line; do echo "T2-DIRTY-SINGLE-SOURCE: $line"; done
  fail=1
fi
# (b) 反色转发壳 StyleInverted 在 src 零命中（单源 render.row.RenderRowInvertStyle；
#     注释行除外）。
inverthits=$(grep -rn --include='*.pas' -w 'StyleInverted' "$SRC" 2>/dev/null | grep -v -E "\{[^}]*StyleInverted|//.*StyleInverted|\(\*.*StyleInverted" | head -5)
if [ -n "$inverthits" ]; then
  printf '%s\n' "$inverthits" | while IFS= read -r line; do echo "T2-INVERT-SINGLE-SOURCE: $line"; done
  fail=1
fi
# (c) 滚动旧三参 Render 重载复活即红（主题必须显传；注释行除外）。
scrollhits=$(grep -rn --include='*.pas' 'TuiThemeBuild(ttGrokNight)' "$SRC/code888.tui.scroll.pas" 2>/dev/null | grep -v -E "\{[^}]*TuiThemeBuild|//.*TuiThemeBuild|\(\*.*TuiThemeBuild" | head -5)
if [ -n "$scrollhits" ]; then
  printf '%s\n' "$scrollhits" | while IFS= read -r line; do echo "T2-EXPLICIT-THEME: $line"; done
  fail=1
fi

if [ "$fail" -eq 0 ]; then
  echo "check-modules: T2 dirty/invert/theme single-source (anim Full, no StyleInverted, explicit theme)"
fi

# T4 命名收敛守护（见 docs/tui/view-ruling.md）：
# (a) approval 泛化真源必须存在（旧 permission/plan/question 三单元仅兼容转发）。
if [ ! -f "$SRC/code888.tui.session.view.approval.pas" ]; then
  echo "T4-APPROVAL-SINGLE-SOURCE: src/code888.tui.session.view.approval.pas 缺失（旧 permission/plan/question 真源）"
  fail=1
fi
# (b) 新增业务逻辑禁直引旧三单元（src/programs；三兼容单元自身 + 注释行除外；
#     tests 现存 K4 门测引用不在此列）。新代码直用 view.approval。
t4hits=$(grep -rn --include='*.pas' --include='*.lpr' -E 'session\.view\.(permission|plan|question)' "$SRC" "$ROOT/programs" 2>/dev/null | grep -v 'src/code888.tui.session.view.permission.pas' | grep -v 'src/code888.tui.session.view.plan.pas' | grep -v 'src/code888.tui.session.view.question.pas' | grep -v 'src/code888.tui.session.view.approval.pas' | grep -v -E "\{[^}]*session\.view\.(permission|plan|question)|//.*session\.view\.(permission|plan|question)|\(\*.*session\.view\.(permission|plan|question)" | head -5)
if [ -n "$t4hits" ]; then
  printf '%s\n' "$t4hits" | while IFS= read -r line; do echo "T4-VIEW-APPROVAL: $line"; done
  fail=1
fi

if [ "$fail" -eq 0 ]; then
  echo "check-modules: T4 approval single-source (view.approval present, no new refs to old permission/plan/question)"
fi

# T2/T3 git 旧口守护（见 docs/plans/git-change-remediation.md T2：workspace.git 经
# StatusDetailed/DiffWorkingTreeEx/DiffWithOptions 单源；旧口 StatusEntries(
# /DiffWorkingTree(/DiffEx( 在 src/code888.workspace.git.pas 零调用。
# 注释行与 compat 转发除外；core 内实现与其他消费方不受此限）。
githits=$(grep -n -E 'StatusEntries\(|DiffWorkingTree\(|Ext\.DiffEx\(' "$SRC/code888.workspace.git.pas" 2>/dev/null | grep -v -E "\{[^}]*StatusEntries|\{[^}]*DiffWorkingTree|\{[^}]*DiffEx|//.*StatusEntries|//.*DiffWorkingTree|//.*DiffEx|\(\*.*StatusEntries|\(\*.*DiffWorkingTree|\(\*.*DiffEx" | head -5)
if [ -n "$githits" ]; then
  printf '%s\n' "$githits" | while IFS= read -r line; do echo "GIT-OLD-API: src/code888.workspace.git.pas:$line"; done
  fail=1
fi
# G12 调用点收敛守护（见 docs/tui/CONTRACT.md §32）：
# (a) IRuntimePort 旧组合引用：仅定义宿主 port.pas + 兼容构造 loop.pas
#     （一次 QI 转发到窄口）+ 别名实现者 runtimeport.pas + 装配持有
#     launch.pas（G14 迁，删版号同族）可出现；其余 src/programs 新增即红。
#     loop.pas 方法体旧 `as` 强转清零（QueryInterface，无 `as`）。
oldporthits=$(grep -rn --include='*.pas' --include='*.lpr' -w 'IRuntimePort' "$SRC" "$ROOT/programs" 2>/dev/null | grep -v 'src/code888.tui.port.pas' | grep -v 'src/code888.tui.loop.pas' | grep -v 'src/code888.tui.runtimeport.pas' | grep -v 'src/code888.tui.launch.pas' | grep -v -E "\{[^}]*IRuntimePort|//.*IRuntimePort|\(\*.*IRuntimePort" | head -5)
if [ -n "$oldporthits" ]; then
  printf '%s\n' "$oldporthits" | while IFS= read -r line; do echo "G12-IRUNTIME-REF: $line"; done
  fail=1
fi
loophits=$(grep -n -E ' as I(Snapshot|Workspace|Fold|Run|Runtime|TreeFold)Port' "$SRC/code888.tui.loop.pas" 2>/dev/null | grep -v -E "\{[^}]* as I|//.* as I|\(\*.* as I" | head -5)
if [ -n "$loophits" ]; then
  printf '%s\n' "$loophits" | while IFS= read -r line; do echo "G12-LOOP-NARROW: src/code888.tui.loop.pas:$line"; done
  fail=1
fi
# (b) blockrender 旧单例引用：GDefault 仅定义宿主 blockrender.pas +
#     tools.registry.pas（异域同名各管各）可出现；其余 src/programs 即红。
#     全局旧转发 DispatchBlock(/Register/Unregister) 仅定义宿主 +
#     唯一生产调用 render.pas（G13/G14 迁显式）可出现；新增即红。
gdefhits=$(grep -rn --include='*.pas' --include='*.lpr' -w 'GDefault' "$SRC" "$ROOT/programs" 2>/dev/null | grep -v 'src/code888.tui.blockrender.pas' | grep -v 'src/code888.tools.registry.pas' | grep -v -E "\{[^}]*GDefault|//.*GDefault|\(\*.*GDefault" | head -5)
if [ -n "$gdefhits" ]; then
  printf '%s\n' "$gdefhits" | while IFS= read -r line; do echo "G12-BLOCK-SINGLETON: $line"; done
  fail=1
fi
oldfwdhits=$(grep -rn --include='*.pas' --include='*.lpr' -E '(DispatchBlock\(|RegisterBlockRenderer|UnregisterBlockRenderer)' "$SRC" "$ROOT/programs" 2>/dev/null | grep -v 'src/code888.tui.blockrender.pas' | grep -v 'src/code888.tui.render.pas' | grep -v -E "\{[^}]*(DispatchBlock|RegisterBlockRenderer|UnregisterBlockRenderer)|//.*(DispatchBlock|RegisterBlockRenderer|UnregisterBlockRenderer)|\(\*.*(DispatchBlock|RegisterBlockRenderer|UnregisterBlockRenderer)" | head -5)
if [ -n "$oldfwdhits" ]; then
  printf '%s\n' "$oldfwdhits" | while IFS= read -r line; do echo "G12-BLOCK-FWD: $line"; done
  fail=1
fi

if [ "$fail" -eq 0 ]; then
  echo "check-modules: G12 call-site convergence (IRuntimePort confined, loop as-free, block explicit)"
fi

# D2 L1 例外收敛（见 docs/tui/tests/focused-gate.md TC-DEP-003 L1 注记）：
# tui → server.* 仅 udssnap 一处可出现（UDS 快照订阅客户端面，只读使用
# server.udsrpc/discover/rpc/client）；其余 tui 单元新增 server 引用即红。
# 注释行不算引用；tests 下的门测引用不在此列（产品面 only）。
# D-UDS-L1 接线存在门：launch 经 udssnap 薄 helper 决议路径 + loop 节流消费
# 缺任一即红（防纯面回退）。
tuidsshits=$(grep -rn --include='*.pas' 'code888\.server\.' "$SRC"/code888.tui.*.pas 2>/dev/null | grep -v 'src/code888.tui.udssnap.pas' | grep -v -E "\{[^}]*code888\.server\.|//.*code888\.server\.|\(\*.*code888\.server\." | head -5)
if [ -n "$tuidsshits" ]; then
  printf '%s\n' "$tuidsshits" | while IFS= read -r line; do echo "D2-TUI-SERVER-USES: $line"; done
  fail=1
fi
udswirehits=$(grep -rln --include='*.pas' -E 'TuiUdsResolveSock|PumpUdsFollow|SetUdsLink' "$SRC"/code888.tui.launch.pas "$SRC"/code888.tui.loop.pas "$SRC"/code888.tui.loop.services.pas 2>/dev/null | head -5)
if [ -z "$udswirehits" ]; then
  echo "D2-UDS-WIRED: launch/loop wiring via udssnap helpers missing"
  fail=1
fi

if [ "$fail" -eq 0 ]; then
  echo "check-modules: D2 tui-server single exception (udssnap only)"
fi

# 补刀 D1（G13-SINGLE-SOURCE）：64MB 键零消费——`CODE888_TUI_IMAGE_MAX_BYTES`
# 仅 version.pas 定义一处可出现（书面保留，删键走删版号）；其余 src/programs
# 消费（比较/赋值/别名）即红。上限比较唯一入口为 `TuiImageOverCap`。
maxbyteshits=$(grep -rn --include='*.pas' --include='*.lpr' -w 'CODE888_TUI_IMAGE_MAX_BYTES' "$SRC" "$ROOT/programs" 2>/dev/null | grep -v 'src/code888.version.pas' | grep -v -E "\{[^}]*MAX_BYTES|//.*MAX_BYTES|\(\*.*MAX_BYTES" | head -5)
if [ -n "$maxbyteshits" ]; then
  printf '%s\n' "$maxbyteshits" | while IFS= read -r line; do echo "G13-SINGLE-SOURCE: $line"; done
  fail=1
fi
if [ "$fail" -eq 0 ]; then
  echo "check-modules: G13 image cap single-source (64MB zero consumers)"
fi

# W2 session 单源收敛守护（见 docs/session/CONTRACT.md §6.6 + docs/remediation.md W2）：
# (a) S2 层环：code888.session.index 禁 uses 门面 code888.session（只许 session.core 等低层）。
s2hits=$(grep -n "^  code888\.session;" "$SRC/code888.session.index.pas" 2>/dev/null | head -5)
if [ -n "$s2hits" ]; then
  echo "S2-LAYER-RING: src/code888.session.index.pas 直连门面 code888.session（低层禁依赖高层，只许 session.core）"
  fail=1
fi
# (b) C1 写侧：消息轨直写仅允许 session.core 定义 + runtime 写侧 + checkpoint 内部；
#     server/tui/cli/workspace 新增直写即红（注释行除外）。
c1hits=$(grep -rn --include='*.pas' -E '\.(RecordMessage|AppendMessage|DropRolledBack)\b' "$SRC" 2>/dev/null | grep -v -E "src/code888\.session\.core\.pas|src/code888\.runtime\..*\.pas|src/code888\.session\.checkpoint\.pas|src/code888\.runtime\.pas" | grep -v -E "\{[^}]*\.(RecordMessage|AppendMessage|DropRolledBack)|//.*\.(RecordMessage|AppendMessage|DropRolledBack)|\(\*.*\.(RecordMessage|AppendMessage|DropRolledBack)" | head -5)
if [ -n "$c1hits" ]; then
  printf '%s\n' "$c1hits" | while IFS= read -r line; do echo "C1-NO-DIRECT-WRITE: $line"; done
  fail=1
fi
# (c) S20 单入口：TUI 禁直调 SessionIndexList/SessionIndexFind（经门面 TrySessionFindBrief）；
#     禁 TUI 侧自做 ListSessions 全量表 + FtsShouldUseIndex 阈值选路（W7 起 GlobalSearchFetchIds
#     在门面侧 ListSessions 单快照内存过滤，TUI 面禁 ListSessions/FtsShouldUseIndex）。
s20hits=$(grep -rn --include='*.pas' -E 'SessionIndex(List|Find)\(' "$SRC/code888.tui."*.pas 2>/dev/null | grep -v -E "\{[^}]*SessionIndex(List|Find)|//.*SessionIndex(List|Find)|\(\*.*SessionIndex(List|Find)" | head -5)
if [ -n "$s20hits" ]; then
  printf '%s\n' "$s20hits" | while IFS= read -r line; do echo "S20-SINGLE-ENTRY: $line"; done
  fail=1
fi
s20bhits=$(grep -rn --include='*.pas' -E '\b(ListSessions|FtsShouldUseIndex)\(' "$SRC/code888.tui."*.pas 2>/dev/null | grep -v -E "\{[^}]*\b(ListSessions|FtsShouldUseIndex)|//.*\b(ListSessions|FtsShouldUseIndex)|\(\*.*\b(ListSessions|FtsShouldUseIndex)" | head -5)
if [ -n "$s20bhits" ]; then
  printf '%s\n' "$s20bhits" | while IFS= read -r line; do echo "S20B-TUI-NO-DIRECT-LIST: $line"; done
  fail=1
fi
# (d) F-series pins：50 帽 / 100 阈 / 50ms 防抖走单源常量（禁手写字面漂移：
#     命中上限经 FtsCapHits(kFtsRecallMax)，阈值经 FtsShouldUseIndex(kFtsIndexUseThreshold)，
#     防抖经 GlobalSearchShouldFetch(kGlobalSearchDebounceMs)；单源定义处与门测断言除外）。
fpinhits=$(grep -rn --include='*.pas' -E 'FtsCapHits\(50\)|FtsShouldUseIndex\(100\)' "$SRC" 2>/dev/null | grep -v -E "\{[^}]*(FtsCapHits\(50\)|FtsShouldUseIndex\(100\))|//.*(FtsCapHits\(50\)|FtsShouldUseIndex\(100\))|\(\*.*(FtsCapHits\(50\)|FtsShouldUseIndex\(100\))" | head -5)
if [ -n "$fpinhits" ]; then
  printf '%s\n' "$fpinhits" | while IFS= read -r line; do echo "F-PIN-DRIFT: $line"; done
  fail=1
fi
# (e) F-series diff 门：跨会话文本面经 TuiDiffSessionsText 单源（禁 TUI 侧第二套 LCS）；
#     跨会话占位文字残留即红（TREE 占位已由 F-series Wave 4c 真入口取代）。
fdiffhits=$(grep -rn --include='*.pas' -E 'LCS|levenshtein|edit.distance' "$SRC/code888.tui."*.pas 2>/dev/null | grep -v -E "src/code888\.tui\.tree\.pas|\{[^}]*(LCS|levenshtein)|//.*(LCS|levenshtein)|\(\*.*(LCS|levenshtein)" | head -5)
if [ -n "$fdiffhits" ]; then
  printf '%s\n' "$fdiffhits" | while IFS= read -r line; do echo "F-DIFF-SINGLE-SOURCE: $line"; done
  fail=1
fi
ffreezehits=$(grep -rn "跨会话对比 = 文档占位\|跨会话对比保持文档占位" "$ROOT/docs/tui/TREE.md" 2>/dev/null | head -5)
if [ -n "$ffreezehits" ]; then
  printf '%s\n' "$ffreezehits" | while IFS= read -r line; do echo "F-FREEZE-PLACEHOLDER: $line"; done
  fail=1
fi
# (d2) F-series debounce 门：50ms 防抖走 kGlobalSearchDebounceMs 单源消费
#     （定义 nodemodal.pas:109；唯一消费 GlobalSearchShouldFetch；
#     会话搜索路径内标识耦合字面 50 仅定义一行可出现，注释行除外；
#     T5 自有 TUI_COMPLETE_SUBSTRING_DEBOUNCE_MS 不在本域）。
fdebouncehits=$(grep -rn --include='*.pas' -E 'LastKeyMs|ShouldFetch|Debounce' "$SRC/code888.tui.session.nodemodal.pas" "$SRC/code888.tui.session.keyroute.pas" 2>/dev/null | grep -E '\b50\b' | grep -v -E "\{[^}]*50|//.*50|\(\*.*50" | grep -v -E "kGlobalSearchDebounceMs *= *50" | head -5)
if [ -n "$fdebouncehits" ]; then
  printf '%s\n' "$fdebouncehits" | while IFS= read -r line; do echo "F-PIN-DEBOUNCE: $line"; done
  fail=1
fi

if [ "$fail" -eq 0 ]; then
  echo "check-modules: git new API single-source (StatusDetailed/DiffWorkingTreeEx/DiffWithOptions, no legacy calls)"
  echo "check-modules: W2 session single-source (index no facade cycle, no direct track writes, TUI via facade)"
fi

# T10 目标 8 双 guard（见 docs/remediation.md 目标 8 章 T10）：
# (a) D37 数字 guard：读源码常量（全局 16/144、全通道运行/排队、
#     turn 128 排队 + 30s 共享预算；
#     turn 运行位取 version 护栏 CODE888_TURN_POOL_CAP，值 8 由
#     test_version/test_sched 双向钉死，此处只锁单源不断言字面量）+
#     映射存在（SchedChannelOf 名例外 run_agent→agent / image_generate→media +
#     判定序全局优先）+ 统一前缀存在（SchedShedPrefix 单源）+
#     dispatch 建池经 DispatchPoolCapEffective 单源。50 进 8 跑 42 排等行为由
#     test_sched 锁定，脚本只锁常量与映射存在，不断言 bench 数值。
#     D2-T5：全通道 + 预算 + 前缀 + dispatch 单源锁（改值先改 test_sched + CONTRACT）。
SCHEDF="$SRC/code888.runtime.sched.pas"
d37const() {
  if ! grep -qE "^  $1 = $2;" "$SCHEDF"; then
    echo "D37-NUM: code888.runtime.sched.pas: $1 期望 $2（D37 冻结，改值先改 test_sched + CONTRACT）"
    fail=1
  fi
}
# T2 单源：turn 运行位恒等于 version 护栏（值 8 由 test_version/test_sched 双向钉死，
# 此处只锁“取常量”不断言字面量，防护栏改值时门测与脚本互斥）。
if ! grep -qE "^  kSchedTurnMaxRunning = CODE888_TURN_POOL_CAP;" "$SCHEDF"; then
  echo "D37-NUM: code888.runtime.sched.pas: kSchedTurnMaxRunning 须取 CODE888_TURN_POOL_CAP（T2 单源）"
  fail=1
fi
d37const kSchedGlobalMaxRunning 16
d37const kSchedGlobalMaxQueued 144
d37const kSchedAgentMaxRunning 8
d37const kSchedAgentMaxQueued 48
d37const kSchedFileMaxRunning 8
d37const kSchedFileMaxQueued 32
d37const kSchedExecMaxRunning 4
d37const kSchedExecMaxQueued 16
d37const kSchedNetMaxRunning 4
d37const kSchedNetMaxQueued 16
d37const kSchedMediaMaxRunning 2
d37const kSchedMediaMaxQueued 8
d37const kSchedMetaMaxRunning 8
d37const kSchedMetaMaxQueued 48
d37const kSchedTurnMaxQueued 128
d37const kSchedTurnEnterTimeoutMs 30000
if ! grep -q "run_agent" "$SCHEDF" || ! grep -q "image_generate" "$SCHEDF"; then
  echo "D37-MAP: code888.runtime.sched.pas: SchedChannelOf 名例外缺失（run_agent→agent / image_generate→media）"
  fail=1
fi
if ! grep -q "ARunningGlobal >= ALimits.GlobalMaxRunning" "$SCHEDF"; then
  echo "D37-ORDER: code888.runtime.sched.pas: 判定序全局优先缺失（SchedDecide 先查全局再查通道）"
  fail=1
fi
if ! grep -q "function SchedShedPrefix" "$SCHEDF"; then
  echo "D37-PREFIX: code888.runtime.sched.pas: 统一拒因前缀 SchedShedPrefix 缺失（D2-T7 单源）"
  fail=1
fi
if ! grep -q "DispatchPoolCapEffective" "$SRC/code888.server.daemon.pas"; then
  echo "D37-DISPATCH: code888.server.daemon.pas: dispatch 建池须经 DispatchPoolCapEffective 单源（D2-T3）"
  fail=1
fi
if [ "$fail" -eq 0 ]; then
  echo "check-modules: D37 frozen (16/144, all lanes + 30s + prefix + dispatch single-source + name exceptions + global-first order)"
fi

# (b) 池接线 guard：src/ 非注册表 ThreadPool( 白名单（T3 名单 + 建表失败兜底一行）。
#     注释行不算调用点（{…} 跨行块 + // 行尾双剥离；字符串字面量先清空）。
#     白名单：code888.runtime.pool（注册表实现，建池单源）+
#     code888.tui.runtimeport（TUI 亲和独立豁免，T3 裁决）+
#     code888.runtime.subagent（默认经表，建表失败兜底直建；Q-series Q-T2 起
#     TeamPoolRegistry 默认共享单例，兜底分支保留 fail-closed）。
#     其余 src 文件出现即红。
poolhits=$(for f in "$SRC"/*.pas; do
  unit=$(basename "$f" .pas)
  case "$unit" in
    code888.runtime.pool|code888.tui.runtimeport|code888.runtime.subagent) continue ;;
  esac
  sed "s/'[^']*'//g" "$f" | awk -v u="$unit" '
    BEGIN { c=0 }
    {
      s=$0
      while (1) {
        if (c) {
          i=index(s, "}");
          if (i == 0) { s=""; break }
          s=substr(s, i+1); c=0; continue
        }
        i=index(s, "{"); j=index(s, "//");
        if (j > 0 && (i == 0 || j < i)) { s=substr(s, 1, j-1); break }
        if (i == 0) break
        k=index(substr(s, i+1), "}");
        if (k == 0) { s=substr(s, 1, i-1); c=1; break }
        s=substr(s, 1, i-1) substr(s, i+k+1)
      }
      if (s ~ /ThreadPool\(/) print u": "FNR": "s
    }'
done | head -5)
if [ -n "$poolhits" ]; then
  printf '%s\n' "$poolhits" | while IFS= read -r line; do echo "POOL-WIRING: src/$line（非注册表直建池，须经 code888.runtime.pool 注册表或入白名单）"; done
  fail=1
fi
if [ "$fail" -eq 0 ]; then
  echo "check-modules: pool wiring single-source (registry + TUI exempt + subagent default-via-registry)"
fi

# T7 结构卫生：裸 `System.*` 限定直调收敛（设计公约 §0.2 禁 RTL；规则 3 RTL-LEAK
# 只拦 uses 单元名，拦不住 `System.LowerCase(...)` 这类限定直调，故补本规则）。
# 判定：先剔字符串字面量，再逐行剥 { } / (* *) / // 注释，命中 `System.<Ident>(` 即算。
#   (a) 折叠/转换族（LowerCase/UpperCase/IntToHex/IntToHexLower/Trim/TrimLeft/
#       TrimRight）在 src 零容忍 —— 一律经 `nextpas.core.text.conv` 门面
#       （ASCII-only、locale 无关；非 ASCII 字节原样保留，差分证据见
#       probes/t7_system_fold_probe.lpr：256 单字节 + 65536 字节对零差分）。
#   (b) 其余非内建裸调（Delete/Str/UpCase/…）存量冻结只减不增（上限 T7_BARE_MAX）：
#       新增即红，同走 core 门面。编译器固有内建（Length/Copy/SetLength/Pos/High/
#       Low/Ord/Move/Round）按设计公约 §0.2 豁免行不计（System 无 UpperCase/Trim/
#       IntToHex —— 三者在 SysUtils，本仓禁 SysUtils，故只会以门面形出现）。
T7_BARE_MAX=33
t7_bare_system() {
  for f in "$SRC"/*.pas; do
    sed "s/'[^']*'//g" "$f" | awk -v u="$(basename "$f" .pas)" '
      BEGIN { c=0 }
      {
        s=$0
        while (1) {
          if (c == 1) { e=index(s, "}");  if (e == 0) { s=""; break } s=substr(s, e+1); c=0; continue }
          if (c == 2) { e=index(s, "*)"); if (e == 0) { s=""; break } s=substr(s, e+2); c=0; continue }
          i=index(s, "{"); k=index(s, "(*"); j=index(s, "//"); b=i
          if (k > 0 && (b == 0 || k < b)) b=k
          if (j > 0 && (b == 0 || j < b)) b=j
          if (b == 0) break
          if (b == j) { s=substr(s, 1, j-1); break }
          if (b == k) { e=index(substr(s, k+2), "*)"); if (e == 0) { s=substr(s, 1, k-1); c=2; break } s=substr(s, 1, k-1) substr(s, k+e+2); continue }
          e=index(substr(s, i+1), "}"); if (e == 0) { s=substr(s, 1, i-1); c=1; break } s=substr(s, 1, i-1) substr(s, i+e+1)
        }
        while (match(s, /System\.[A-Za-z_][A-Za-z0-9_]*\(/)) {
          print "src/" u ":" FNR ": " substr(s, RSTART, RLENGTH)
          s=substr(s, RSTART+RLENGTH)
        }
      }'
  done
}
t7_bare_all=$(t7_bare_system)
t7_family_hits=$(printf '%s\n' "$t7_bare_all" | grep -E 'System\.(LowerCase|UpperCase|IntToHex|IntToHexLower|Trim|TrimLeft|TrimRight)\(' | head -5)
if [ -n "$t7_family_hits" ]; then
  printf '%s\n' "$t7_family_hits" | while IFS= read -r line; do
    echo "T7-RTL-CALL: $line（裸 System 折叠/转换直调；改走 nextpas.core.text.conv 门面，ASCII-only、locale 无关、与旧 RTL 逐字节一致）"
  done
  fail=1
fi
t7_bare_n=$(printf '%s\n' "$t7_bare_all" | grep -vE 'System\.(LowerCase|UpperCase|IntToHex|IntToHexLower|Trim|TrimLeft|TrimRight)\(|System\.(Length|SetLength|Copy|Pos|High|Low|Ord|Move|Round)\(' | grep -c .)
if [ "$t7_bare_n" -gt "$T7_BARE_MAX" ]; then
  echo "T7-RTL-CALL-GROWTH: src 非内建裸 System.* 直调 $t7_bare_n 处 > 冻结上限 $T7_BARE_MAX（存量只减不增；新增改走 core 门面）"
  fail=1
fi
if [ "$fail" -eq 0 ]; then
  echo "check-modules: T7 bare System.* converged (text fold family zero, non-intrinsic frozen <= $T7_BARE_MAX)"
fi

# T7 结构卫生：editor 家族纯面深用守护（E2-EDITOR 结构闭环；docs/remediation.md
# T7 章「禁 workspace.git 实现/深引 runtime/provider http」+ A7 判据
# `grep -rn "workspace\.git" src/code888.tui.editor.*.pas` 零检出）。
# 判据：editor.* 任一单元经 uses 图（unit_deps；注释/字面量剥离后全限度归一化）出现
#   code888.workspace.git / code888.provider* / code888.runtime* 即红——
#   编辑面为零 IO 纯面（读写走窄口，编辑体经 core widget.input_editor）。
editor_deep=$(for f in "$SRC"/code888.tui.editor.*.pas; do
  [ -e "$f" ] || continue
  unit=$(basename "$f" .pas)
  for dep in $(unit_deps "$unit"); do
    case "$dep" in
      code888.workspace.git|code888.provider|code888.provider.*|code888.runtime|code888.runtime.*)
        echo "src/$unit -> $dep" ;;
    esac
  done
done | head -5)
if [ -n "$editor_deep" ]; then
  printf '%s\n' "$editor_deep" | while IFS= read -r line; do echo "T7-EDITOR-DEEP: $line（编辑家族纯面深依赖 workspace.git/provider/runtime；读写走窄口，见 docs/remediation.md T7）"; done
  fail=1
fi
if [ "$fail" -eq 0 ]; then
  echo "check-modules: T7 editor family pure (no workspace.git/provider/runtime deep deps)"
fi

# ============================================================================
# allowlist v2（T-51a/T-51b）——实现见上方 allowlist_v2_gate()：同一张 uses 图 + 机器源比对
#   （默认硬门；MODULES_ALLOWLIST_ENFORCE=0 退回只报不拦；MODULES_ALLOWLIST_ONLY=1 只跑本相位）
# ============================================================================
# ============================================================================
# registry 覆盖（T3.7）——每个 code888.* src 单元必须归入 module-registry.md
#   的某个模块行；新增单元漏登记即红（防「代码进了、模块表没进」）。
#   反向（registry 有行但无 src）同样报 STALE，防过期行误导依赖判断。
# ============================================================================
REGISTRY="$ROOT/docs/module-registry.md"
if [ -f "$REGISTRY" ]; then
  python3 - "$SRC" "$REGISTRY" <<'PY_REGC' || fail=1
import re, glob, os, sys
src_dir, reg_path = sys.argv[1], sys.argv[2]
reg = open(reg_path, encoding='utf-8').read()
mods = [m.group(1) for m in re.finditer(r'^\|\s*`([^`]+)`\s*\|', reg, re.M)]
units = sorted(os.path.basename(f)[:-4] for f in glob.glob(os.path.join(src_dir, '*.pas'))
               if os.path.basename(f).startswith('code888.'))
def owner(u):
    parts = u[len('code888.'):].split('.')
    for n in range(len(parts), 0, -1):
        cand = '/'.join(parts[:n])
        if cand in mods:
            return cand
    return None
missing = [u for u in units if owner(u) is None]
stale = []
for m in mods:
    pre = 'code888.' + m.replace('/', '.') + '.'
    exact = 'code888.' + m.replace('/', '.')
    if not any(u == exact or u.startswith(pre) for u in units):
        stale.append(m)
bad = False
for u in missing:
    print('UNREGISTERED: %s（未归入 module-registry 任何模块）' % u)
    bad = True
for m in stale:
    print('STALE-REGISTRY: %s（registry 有行，src 无对应单元）' % m)
    bad = True
sys.exit(1 if bad else 0)
PY_REGC
  if [ "$fail" -eq 0 ]; then
    echo "check-modules: registry coverage (all code888 units registered, no stale rows)"
  fi
else
  echo "UNREGISTERED: missing $REGISTRY"; fail=1
fi

allowlist_body_fresh_gate

rm -f "$GRAPH_EDGES"
if [ "$fail" -eq 0 ]; then
  echo "check-modules: PASS (all rules + allowlist v2 + body fresh)"
else
  echo "check-modules: FAIL (rc=1；命中项见上行)"
fi
exit "$fail"