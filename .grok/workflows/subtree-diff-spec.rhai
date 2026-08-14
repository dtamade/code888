// subtree-diff-spec.rhai — S44「对话对比（子树 diff）」实施规格书。
// 本方向在 TREE.md §3.3 仅有原始行（「两个子树 diff（工具序列对比）」依赖「导出 + diff 组件」），
// 无正式设计、无 closeout 评审记录，且 8 个已知设计缺口高度耦合（入口↔动作栏索引↔既有断言、
// 对比对象选择↔子模态交互、diff 算法↔口径、展示↔框高），
// 故沿用 subtree-search-spec 的「架构师先行」结构：基线→架构（整体骨架）→设计（逐缺口细化）→验证（对抗评审）→综合（规格书）。
// 只读工作流：不直接改仓库；产出一份 Markdown 规格书（scratch/subtree-diff-spec.md），实际实施另行执行。
let meta = #{
    name: "subtree-diff-spec",
    description: "S44 对话对比（子树 diff）：架构师定整体骨架（对比对象/入口/算法/展示）+ 对 8 个已知设计缺口逐条设计+对抗评审，产出可直接实施的规格书",
    when_to_use: "对话对比方向（模态对比动作 → 会话内双根子树工具序列 diff）从零设计并清零已知设计缺口、拿到可落地规格书时；可用 args.issues 选子集",
    phases: [
        #{ title: "基线", detail: "一名基线员读现状（TREE §3.3 原始行 / 树模型 / 模态动作栏 / S43 搜索子模态 / S42 统计 / app 状态 / 门测 / 三仓）" },
        #{ title: "架构", detail: "一名架构师产出整体设计骨架（对比对象选择/入口与索引/算法口径/展示/边界），供设计员约束" },
        #{ title: "设计", detail: "每设计缺口一名设计员（读真实代码，在骨架约束下产出定案：口径/断言/改动点）" },
        #{ title: "验证", detail: "每缺口一名对抗评审（读真实代码证伪，sound 需实证）" },
        #{ title: "综合", detail: "综合产出 S44 实施规格书（三仓对照 + 设计要点 + 精确断言 + 文档同步 + 提交计划）" },
    ],
};

const REF_CODEBASE = "/home/dtamade/projects/code888";
const REF_CODEX = "/home/dtamade/projects/codex";
const REF_OPENCODE = "/home/dtamade/projects/opencode";
const REF_GROK = "/home/dtamade/projects/grok-build";

// S44 的 8 个已知设计缺口（detail=缺口描述；focus=必读代码；author=作者建议方向，可修正）
const ISSUES = [
    #{
        id: "1",
        title: "对比入口与动作栏索引：新增动作如何不重排既有索引",
        detail: "S43 已定案 kModalActCopy=0/Export=1/Search=2/Fold=3/Close=4/JumpFail=5/Count=6，kActionNames 六项（copy/export/search/fold/close/locate ✗），模态动作栏 56 宽。新增「对比」动作若插队重排将再次冲击既有断言（TestTreeModalFold ↓×3=fold、TestModalJumpFail ↓×5=locate、smoke 8.7a ↓↓↓/8.8 ↓↓）；append 末尾（=6，Count=7）不触碰既有索引，但动作栏宽度能否容纳 7 项、动态隐藏规则（单根会话无对比对象 → 对齐 S39 失败子树动态隐藏）需核算。",
        focus: "src/code888.tui.app.pas kModalAct 常量（S43 后，grep kModalAct 定位）与 taModalAction 分支链；src/code888.tui.session.pas kActionNames（grep 定位）与 RenderModal 动作栏循环（LBoxW≤56 约束）；tests/tui/test_session.lpr TestTreeModalFold/TestModalJumpFail 索引断言（grep ModalSel/ModalActCount 定位）；scripts/smoke_tui.py round 8.7a（↓↓↓）/8.8（↓↓）注入字节",
        author: "给出精确新常量值（append=6 vs 插队）与断言冲击表（含 smoke 注入字节变化与否）、动作栏 7 项宽度核算、动态隐藏规则定案",
    },
    #{
        id: "2",
        title: "对比对象选择：会话内双根怎么选（子模态选择器 vs 快捷语义）",
        detail: "TREE.md 原意「两个子树 diff」未定义对象选择。候选 A：模态动作「对比」→ 对比子模态（列出会话内其他根，↑↓ 选择，Enter 展开 diff 结果视图，Esc 两段）；候选 B：快捷语义「当前根 vs 上一根」（一步直达，无选择器）。多根会话（>2 根）、单根会话、隐式根（合成 '… 续'）行为各异，需定案。",
        focus: "src/code888.tui.tree.pas TResponseTree.RootIndex/RootCount/RootOf（grep 定位）；src/code888.tui.session.pas ModalRootNode/BlockStartRow 既有导航、S43 搜索子模态（ModalSearchOpen 子分支，grep 定位）；tests/tui/test_session.lpr TestModalSearchJump 子模态断言先例",
        author: "定案对比对象选择交互（建议 A：子模态选择器，与 S43 搜索子模态同构），明确单根/双根/多根/隐式根的可用性与断言",
    },
    #{
        id: "3",
        title: "diff 算法与口径：LCS vs 简化；什么算相同；输出结构",
        detail: "工具序列 diff 无定案。候选算法：LCS 动态规划 O(nm)（n,m=两侧子树 rkTool 数，agent 单次尝试 5-20 步，规模可接受；需 DP 表内存与回溯）；简化方案（集合差集/前缀对齐）丢失顺序信息。『相同』判定：ToolName 相同即可 vs 含 Ok 状态（同名但一成一败算相同还是修改）？输出结构：可序列化 diff 记录数组（步类型 + 左侧下标 + 右侧下标 + 工具名 + Ok）？",
        focus: "src/code888.tui.tree.pas 纯函数层先例（SubtreeOf/SubtreeStats/TuiSearchTree，grep 定位）；TResponseNode 字段（Id/Kind/ToolName/Failed/TokensUsed）；协议无时间戳（S42 已诚实排除耗时）",
        author: "定案算法（建议 LCS + 回溯，给出 DP 边界与内存约束）、『相同』判定口径（建议 ToolName 相同且 Ok 相同=公共，同名异 Ok=修改）、输出结构（diff 记录数组字段）+ 纯函数签名",
    },
    #{
        id: "4",
        title: "diff 结果展示：视图形态、行文本、框高与截断",
        detail: "diff 结果在模态内怎么展示未定。复用 S43 搜索框模式（框高 4+max(1,min(行,8)) 上限 12、底部锚定、命中循环断行守卫）？行文本格式（+/-/= 前缀 + 工具名 + ok/fail 标记 + token 后缀？）；步骤多时截断（渲染上限 + 全量计数，对齐 S43『查询行全量计数、渲染截断 8 条』）；与搜索子模态/普通模态的视觉区分。",
        focus: "src/code888.tui.session.pas RenderModal S43 搜索态（grep kModalSearchMaxHits 定位：LBoxH=4+max(1,min(LH,8))、断行守卫、动作栏 [jump][close]）；src/code888.tui.layout.pas 模态布局约束；S42 统计脚注行（『N 响应 · K 工具 …』）",
        author: "定案 diff 结果视图（建议：对比子模态内二次视图，行序=标题/统计行/步骤行/动作栏）、行文本格式、框高算式与截断策略、断言行号（按 Scrollback Bottom=20 口径）",
    },
    #{
        id: "5",
        title: "边界用例：单根/对比自身/空子树/隐式根/无差异",
        detail: "单根会话无对比对象（动作隐藏还是禁用？对齐 S39 动态隐藏先例）；A vs A 对比自身（全公共零差异）；空子树（零 rkTool 节点）；隐式根参与对比（ToolName='… 续'、SearchText 空——对比面是 rkTool 序列，隐式根无 rkTool 时等效空序列）；无差异时输出（『无差异』状态 vs 空列表）；对比结果视图的 Esc 两段与返回路径。",
        focus: "src/code888.tui.session.pas ModalActCount（S39 动态动作数，grep 定位）；src/code888.tui.tree.pas TuiBuildTree 隐式根合成（grep '… 续' 定位）、SubtreeStats 空子树先例；tests/tui/test_session.lpr TestModalJumpFail（动态隐藏断言先例）",
        author: "补齐边界用例：每个给精确断言（动作可用性/子模态状态/diff 结果/零 effect 断言），定案无差异输出语义",
    },
    #{
        id: "6",
        title: "对比面口径：仅 rkTool 序列 vs 含 commentary/final；与 S43 搜索面区分",
        detail: "TREE.md §3.3 行「工具序列对比」暗示对比面=rkTool 序列，但未定案是否含 rkFinal（最终答复）与 rkCommentary（思考）。S43 搜索面=SearchText 全文+仅 rkTool ToolName，对比面若也含文本则与搜索面语义重叠；建议对比面=rkTool 序列 (ToolName, Ok)，与搜索面刻意区分。文档表述需统一（不得称『全文对比』）。",
        focus: "src/code888.tui.tree.pas TResponseNode.Kind（rkTool/rkCommentary/rkFinal）与 TuiSearchTree 匹配面 docstring（S43）；docs/tui/TREE.md §3.3 子树搜索行（S43 已落地口径）与对话对比原始行",
        author: "定案对比面（建议 = 子树内 rkTool 序列 (ToolName, Ok)，顺序=块序），与 S43 搜索面区分表述，TREE.md §3.3 对话对比行写清口径",
    },
    #{
        id: "7",
        title: "范围声明：本期只做会话内双根对比，跨会话列为未来（文档占位纪律）",
        detail: "TREE.md 原意「两个子树 diff」未声明是否含跨会话（两个会话的响应树）。跨会话需会话数据源（桥加载另一会话的树）——超出 TUI 模块内部（runtimeport 单会话镜像），按 S43 ARoot=-1 冻结先例：本期收窄为会话内双根，跨会话列入文档『未来独立入口』，不得在本期摊跨模块半成品。",
        focus: "docs/tui/TREE.md §3.3 对话对比行依赖列（『导出 + diff 组件』）；docs/plans/ROADMAP.md M13；src/code888.tui.runtimeport.pas 会话镜像（单会话绑定，grep 定位）；S43 TuiSearchTree docstring『未来全局搜索须新独立入口』冻结先例",
        author: "收窄本期范围（会话内双根）并在 TREE.md/规格书注明跨会话=未来独立入口（对齐 S43 -1 冻结纪律），实施不触碰 runtimeport/桥",
    },
    #{
        id: "8",
        title: "三仓对照实证：codex/opencode/grok-build 是否存在对话/子树对比先例",
        detail: "对话对比在 TUI 模块内无直接先例，三仓对照必须逐仓实证：grok-build（tabs/对比/历史视图？）、opencode（session 对比/时间线？）、codex（resume/plan 对比？）。引用不得虚构（S43 issue 6 教训：『S18/S26 fuzzy 先例』引用不实被评审抓出）。若三家均无直接先例 → 定位为差异化功能并说明依据；若有可借鉴（交互/算法/展示）→ 逐条列出落点。",
        focus: "~/projects/grok-build、~/projects/opencode、~/projects/codex 只读勘探（ls/grep，找 compare/diff/timeline/tab 等关键字）；docs/tui/TREE.md §3.3 与 docs/design-conventions.md §0.3（三仓对照方法论）",
        author: "逐仓实证（给出检索到的文件/行），差异化定位或借鉴落点，引用修正；规格书三仓对照表如实填写",
    },
];

let issue_schema = #{
    "type": "object",
    "required": ["issue", "resolution", "code_change", "test_change", "evidence"],
    "properties": #{
        "issue": #{ "type": "string" },
        "resolution": #{ "type": "string" },
        "code_change": #{ "type": "string" },
        "test_change": #{ "type": "string" },
        "evidence": #{ "type": "string" },
    },
};
let verdict_schema = #{
    "type": "object",
    "required": ["sound", "issues_remaining", "evidence"],
    "properties": #{
        "sound": #{ "type": "boolean" },
        "issues_remaining": #{ "type": "array", "maxItems": 8, "items": #{ "type": "string" } },
        "evidence": #{ "type": "string" },
    },
};
let arch_schema = #{
    "type": "object",
    "required": ["skeleton", "constraints", "evidence"],
    "properties": #{
        "skeleton": #{ "type": "string" },
        "constraints": #{ "type": "array", "maxItems": 20, "items": #{ "type": "string" } },
        "evidence": #{ "type": "string" },
    },
};
let spec_schema = #{
    "type": "object",
    "required": ["report", "order", "summary"],
    "properties": #{
        "report": #{ "type": "string" },
        "order": #{ "type": "array", "maxItems": 14, "items": #{ "type": "string" } },
        "summary": #{ "type": "string" },
    },
};

// 先守卫 args 本身，再按 args.issues 子集过滤（非字符串/未知 id 丢弃并 log）；过滤后为空则退回全部 8 项
let raw = if args == () { () } else { args };
let sel_ids = [];
if raw != () && raw.issues != () && type_of(raw.issues) == "array" && raw.issues.len() > 0 {
    for x in raw.issues {
        if type_of(x) == "string" {
            let known = false;
            for it in ISSUES {
                if it.id == x { known = true; }
            }
            if known {
                sel_ids.push(x);
            } else {
                log("unknown issue id dropped: " + x);
            }
        }
    }
}
if sel_ids.len() == 0 {
    for it in ISSUES {
        sel_ids.push(it.id);
    }
}
let issues = [];
for it in ISSUES {
    let want = false;
    for sid in sel_ids {
        if sid == it.id { want = true; }
    }
    if want {
        issues.push(it);
    }
}
log("issues selected: " + (issues.len()).to_string());

fn hard_rules(p) {
    p += "硬约束（违反即不合格）：";
    p += "  1) 应用代码禁止 uses FPC RTL（Classes/SysUtils/System.*），只能 uses nextpas.core.* facade（text.conv/json/fs 等）；";
    p += "  2) nextpas.core 是多人共享仓，禁止反哺——本方向必须只用既有 core API，零 worktree；";
    p += "  3) TDD 纪律：每个断言必须给出精确预期值（数字/字符串/状态），且与真实代码（kModalAct 常量/动作栏渲染/既有断言）核对过，不得凭空捏造；";
    p += "  4) 只改 tui 模块内部（tree.pas/app.pas/session.pas/门测/smoke/TREE.md），不做跨模块摊饼（会话分叉/跨会话对比属协议/桥范畴，本期禁止）；";
    p += "  5) 既有 6 项动作（copy/export/search/fold/close/locate ✗）语义不得改变，只允许增补/重排索引并同步断言。";
    p;
}

phase("基线");
let bp = "";
bp += "你是 code888（" + REF_CODEBASE + "，Pascal/FPC 旗舰 TUI AI 编码代理）的基线勘察员。";
bp += "用只读工具（read_file/grep/list_dir）真实读取，输出紧凑基线事实供后续架构/设计/评审复用。禁止凭记忆。";
bp += "必须读：";
bp += "  1) docs/tui/TREE.md §3.2（模态动作栏与动作列表：S43 后含「搜索」、S39「定位 ✗」）与 §3.3（可挖掘方向表：对话对比原始行「两个子树 diff（工具序列对比）」依赖「导出 + diff 组件」、S42/S43 已落地行）；";
bp += "  2) src/code888.tui.app.pas：TTuiState 模态相关字段（ModalRoot/ModalSel + S43 增 ModalSearch/Sel/Open）、action 枚举（taModalOpen/Close/Action 等）、kModalAct 常量（S43 后 Copy=0/Export=1/Search=2/Fold=3/Close=4/JumpFail=5/Count=6）、taModalOpen/taModalAction reducer（含 S43 搜索分支 begin/end 包裹）；";
bp += "  3) src/code888.tui.session.pas：模态独占分支（ApplyEvent 内 ModalSearchOpen 子分支结构 + 其后 kcUp/Down/Enter/Esc）、ModalActCount（S39 动态动作数）、ModalJumpToFail（先关模态再跳）、ModalSearchJump（S43 单键原子）、RenderModal（kActionNames 六项、S43 搜索态：LBoxH=4+max(1,min(命中数,8)) 上限 12、断行守卫、动作栏 [jump][close]）、ModalRootNode/BlockStartRow；";
bp += "  4) src/code888.tui.tree.pas：TResponseNode 字段（Id/Kind/FirstLine/SearchText/ToolName/Failed/TokensUsed/BlockFirst）、TuiBuildTree（隐式根合成 '… 续'）、SubtreeOf/SubtreeStats/TuiSearchTree（纯函数先例与 ARoot guard 家族）、RootIndex/RootCount/RootOf；";
bp += "  5) src/code888.tui.scrollback.pas：BlockStartRow/RowBlockIndex；";
bp += "  6) 三仓只读勘探：~/projects/grok-build、~/projects/opencode、~/projects/codex 下用 ls/grep 找 compare/diff/timeline/tab/session 对比相关代码（各 5-10 分钟量级的定向检索即可，找得到列文件:行，找不到如实说『无直接先例』）；";
bp += "  7) tests/tui/test_tree.lpr 与 tests/tui/test_session.lpr：S42/S43 新增断言结构（SubtreeStats/TuiSearchTree/ModalSearchJump/TestModalSearchBoxHeight 的断言风格，行号以 grep 为准）、TestTreeModalFold/TestModalJumpFail 索引断言现值；";
bp += "  8) scripts/smoke_tui.py round 8.7a（↓↓↓ 选 fold）/8.8（↓↓ 选 search）注入字节与断言；docs/plans/ROADMAP.md M13 行（S42/S43 已落地段）；";
bp += "  9) docs/design-conventions.md §0.3（三仓对照方法论：借鉴/拒绝/理由必须写清）。";
bp += "输出（中文，紧凑，纯事实 + 文件:行引用，不写方案）：树模型现状（字段/根索引/隐式根）、模态状态机现状（字段/action/常量/分支结构/子模态先例）、动作栏渲染与宽度约束、";
bp += "既有索引断言清单（文件:行+断言值，含 smoke 注入字节）、纯函数先例与 ARoot guard 清单、三仓检索结果（逐仓：找到什么/没找到什么）、任何与对比相关的既有半成品或冲突。";
let bres = agent(bp, #{
    label: "baseline",
    capability_mode: "read-only",
});
let baseline_txt = if bres != () && bres.success && bres.output != () {
    bres.output.to_string()
} else {
    ""
};
if baseline_txt.len() > 5000 {
    baseline_txt = baseline_txt.sub_string(0, 5000);
}
log("baseline " + (if bres != () && bres.success { "ok" } else { "failed" }));

phase("架构");
let ap = "";
ap += "你是 code888（" + REF_CODEBASE + "）的对话对比架构师。本方向仅有 TREE.md §3.3 一行原始描述（「两个子树 diff（工具序列对比）」），";
ap += "你的任务：基于基线（含三仓勘探结果）与 8 个设计缺口的约束，产出**整体设计骨架**，供 8 名设计员在其约束下逐缺口细化——骨架必须先行定案这些互相耦合的点，否则设计员各自为政必碎片化：";
ap += "  A) 对比对象与入口：模态动作栏新增「对比」动作的索引方案（append=6 vs 插队重排——给出推荐路线与对既有断言的冲击对比）；单根会话动态隐藏（对齐 S39）；";
ap += "  B) 对象选择交互：对比子模态（列出其他根，↑↓ 选择，Enter 展开结果视图）vs 快捷语义（当前根 vs 上一根）——推荐与 S43 搜索子模态同构的方案；";
ap += "  C) 纯函数层：TuiDiffSubtree 签名（两侧根下标 → diff 记录数组 + 统计），diff 算法定案（建议 LCS DP O(nm)+回溯；n,m=两侧 rkTool 数，规模约束与内存边界）、『相同』判定口径（ToolName+Ok）、对比面（仅 rkTool 序列，与 S43 搜索面区分）；";
ap += "  D) 结果视图：对比子模态内展示（标题/统计行/步骤行 +/-/= 格式/截断/框高算式，复用 S43 搜索框 4+max(1,min(行,8)) 上限 12 范式）；";
ap += "  E) 边界：单根（动作隐藏）/对比自身（零差异输出）/空子树/隐式根（等效空序列）/无差异状态；";
ap += "  F) 范围声明：本期只做会话内双根，跨会话=文档占位未来入口（对齐 S43 -1 冻结纪律），不触碰 runtimeport/桥；";
ap += "  G) 三仓对照：按基线勘探结果定差异化定位或借鉴落点（引用必须实证，不得虚构——S43 issue 6 教训）。";
if baseline_txt != "" {
    ap += "基线勘察摘要（仍须以你自己读代码为准）：" + baseline_txt;
}
ap += "硬约束：零 FPC RTL、零 core 反哺、只改 tui 模块内部、既有 6 项动作语义不变。";
ap += "输出（JSON schema 约束）：「skeleton」= 整体设计骨架（入口/索引/对象选择/算法/口径/展示/边界的完整方案正文，中文）；";
ap += "「constraints」= 提炼给设计员的约束清单（每条一句话，≤20，设计员必须遵守，如『对比动作索引=6 不重排既有』『对比面=仅 rkTool (ToolName,Ok)』『跳转/视图返回走 Esc 两段』）；";
ap += "「evidence」= 你核实了哪些真实文件:行（必须具体）。中文。";
let ares = agent(ap, #{
    label: "architect",
    capability_mode: "read-only",
    output_schema: arch_schema,
});
let arch_ok = ares != () && ares.success && ares.output != () && ares.output.skeleton != () && ares.output.skeleton != "";
let arch_txt = if arch_ok {
    let t = "【架构师骨架】" + ares.output.skeleton;
    t += "【设计员约束】";
    if ares.output.constraints != () {
        for c in ares.output.constraints {
            t += "- " + c;
        }
    }
    t
} else {
    "【架构师失败——设计员需自行定案整体骨架，但不得与 TREE.md §3.3 原始行（两个子树 diff（工具序列对比））冲突】"
};
log("architect " + (if arch_ok { "ok" } else { "failed" }));

phase("设计");
fn build_design_prompt(it, baseline_txt, arch_txt, ref_codebase) {
    let p = "";
    p += "你是 code888（" + ref_codebase + "，Pascal/FPC 旗舰 TUI AI 编码代理）的 S44「对话对比」实施规格设计员。";
    p += "任务：清零设计缺口 #" + it.id + "「" + it.title + "」，产出一条可直接写进实施规格书的定案。";
    p += "先用只读工具读真实代码，禁止凭记忆。必读（缺口相关）：" + it.focus + "；";
    p += "另读 docs/tui/TREE.md §3.2（模态动作栏）与 §3.3（对话对比原始行）、docs/plans/ROADMAP.md M13 行（S42/S43 已落地段），";
    p += "确保你的定案与 S39/S41/S42/S43 已落地增量不冲突（S43 已定 kModalAct 六项与搜索子模态先例）。";
    if arch_txt != "" {
        p += arch_txt + "——以上为架构师整体骨架与约束，你的定案**必须**在其约束下细化（冲突时以骨架为准并说明），不得推倒重来；";
    }
    if baseline_txt != "" {
        p += "基线勘察摘要（仍须以你自己读代码为准）：" + baseline_txt;
    }
    p += "缺口原文：" + it.detail;
    p += "作者建议方向：" + it.author + "——可采纳可修正，但必须给出你读过代码后的最终口径。";
    p += "如果本缺口与其它缺口（入口索引 1、对象选择 2、算法口径 3、展示 4、边界 5、对比面 6、范围 7、三仓 8）互相牵扯，说明互动并在骨架约束内统一口径，不越界改其它缺口。";
    p += hard_rules("");
    p += "输出（JSON schema 约束）：「issue」= 缺口 id+标题；「resolution」= 定案结论（口径/规则，中文，一句话能说清则一句话）；";
    p += "「code_change」= 具体到函数/字段/行的代码改动（含精确常量值、状态机分支、渲染算式、纯函数签名与算法伪码）；";
    p += "「test_change」= 门测改动：文件 + 测试名 + 精确断言（数字/字符串/状态必须与真实代码核对，禁止照抄既有错误值）；";
    p += "「evidence」= 你核实了哪些真实文件:行作为依据（必须具体）。全部中文。";
    p;
}

let jobs = [];
for it in issues {
    jobs.push(#{
        prompt: build_design_prompt(it, baseline_txt, arch_txt, REF_CODEBASE),
        label: "design:issue" + it.id,
        capability_mode: "read-only",
        output_schema: issue_schema,
    });
}
let dres = parallel(jobs);

let designs = [];
let i = 0;
for it in issues {
    let r = dres[i];
    if r != () && r.success && r.output != () && r.output.resolution != () && r.output.resolution != "" {
        designs.push(#{
            id: it.id,
            title: it.title,
            ok: true,
            design: r.output,
        });
    } else {
        designs.push(#{
            id: it.id,
            title: it.title,
            ok: false,
        });
        log("design failed: issue" + it.id);
    }
    i += 1;
}
log("designs done: " + (designs.len()).to_string() + "/" + (issues.len()).to_string());

phase("验证");
fn build_verify_prompt(e, baseline_txt, arch_txt) {
    let p = "";
    p += "你是 code888 的对抗评审员（skeptic）。对设计缺口 #" + e.id + "「" + e.title + "」的设计定案做对抗验证——默认立场是「这定案站不住」，只有读到真实证据才改判。";
    p += "必须用只读工具读真实代码，禁止凭记忆。设计定案（JSON）：" + json_encode(e.design);
    if arch_txt != "" {
        p += arch_txt + "——以上为架构师骨架与约束，核对定案是否与骨架一致（不一致处若合理可指出，否则判不通过）；";
    }
    if baseline_txt != "" {
        p += "基线勘察摘要（仍须以你自己读代码为准）：" + baseline_txt;
    }
    p += "核对点：a) resolution 是否完整回答该缺口（口径唯一、无二义）；";
    p += "b) code_change 是否具体到函数/字段/行、是否可执行，是否违反 FPC RTL 禁令或需 core 反哺（本方向必须零反哺），是否破坏既有 6 项动作语义；";
    p += "c) test_change 的断言数值/状态是否与真实代码核对一致（特别核对：对比动作索引新增后既有断言是否仍成立、LCS diff 的输入输出样例、单根/对比自身/空子树边界值、框高算式）——";
    p += "   照抄既有错误值或凭空捏造数值 → 直接判不通过；";
    p += "d) 与 TREE.md §3.2 动作栏/§3.3 对话对比行、门测计划其余断言是否一致；";
    p += "e) 边界与失败路径（单根会话、对比自身、空子树、隐式根、无差异、超长步骤列表）是否覆盖；";
    p += "f) 三仓引用（issue 8）是否实证（检索到的文件:行），未实证的引用 → 判不通过。";
    p += "sound=true 仅在你能独立核实定案成立时；缺证据、断言落空、口径仍二义或任一核对点站不住 → sound=false 并给出 issues_remaining。";
    p += "输出（JSON schema 约束）：「sound」= 是否通过；「issues_remaining」= 仍存在的问题清单（每条一句话；无则空数组）；";
    p += "「evidence」= 你核实了哪些真实文件:行（必须具体，不能空泛）。中文。";
    p;
}
let vjobs = [];
for e in designs {
    if e.ok {
        vjobs.push(#{
            prompt: build_verify_prompt(e, baseline_txt, arch_txt),
            label: "verify:issue" + e.id,
            capability_mode: "read-only",
            output_schema: verdict_schema,
        });
    }
}
let vres = if vjobs.len() > 0 { parallel(vjobs) } else { [] };

let pairs = [];
let j = 0;
for e in designs {
    let entry = #{
        id: e.id,
        title: e.title,
        ok: e.ok,
        design: (),
        verdict: (),
    };
    if e.ok {
        entry.design = e.design;
        if vres.len() > j {
            let v = vres[j];
            if v != () && v.success && v.output != () && v.output.sound != () {
                entry.verdict = #{
                    sound: v.output.sound,
                    issues_remaining: v.output.issues_remaining,
                    evidence: v.output.evidence,
                };
            } else {
                entry.verdict = #{
                    sound: false,
                    issues_remaining: ["评审 agent 失败，按未通过处理"],
                    evidence: "",
                };
            }
        } else {
            entry.verdict = #{
                sound: false,
                issues_remaining: ["评审结果缺失"],
                evidence: "",
            };
        }
        j += 1;
    }
    pairs.push(entry);
}
let sound_cnt = 0;
for x in pairs {
    if x.ok && x.verdict != () && x.verdict.sound { sound_cnt += 1; }
}
log("verify: " + (sound_cnt).to_string() + "/" + (pairs.len()).to_string() + " sound");

phase("综合");
let sp = "";
sp += "你是 code888 的 S44「对话对比」实施规格书主编。综合架构师整体骨架 + 8 个设计缺口的设计定案与对抗评审结论，产出一份中文 Markdown 实施规格书（写入 report 字段）。";
if arch_txt != "" {
    sp += "架构师骨架：" + arch_txt;
}
sp += "报告结构：";
sp += "  §0 设计缺口清零状态表（表格：缺口 / 定案一句话 / 评审 sound / 残留问题）；";
sp += "  §1 每缺口一节：定案结论（resolution）+ 代码改动（code_change）+ 门测改动（test_change）+ 设计员证据 + 评审结论（含 issues_remaining）；";
sp += "    评审未通过（sound=false）的条目保留 issues_remaining 并标注「未清零，实施时须先处理」，不删除；";
sp += "  §2 实施规格书（可直接开工）：三仓对照（差异化定位或借鉴落点，引用必须实证）、";
sp += "    状态机（TTuiState 新字段/action 集/kModalAct 最终索引方案 + 既有断言冲击表/对比子模态分支/Esc 两段）、";
sp += "    纯函数（TuiDiffSubtree 签名 + LCS 算法伪码 + 『相同』口径 + 对比面定案）、";
sp += "    渲染（结果视图行序/行文本 +/-= 格式/框高算式/截断）、边界（单根/对比自身/空子树/隐式根/无差异）、";
sp += "  §3 精确门测断言清单（文件 + 测试名 + 断言值，逐条列出，禁止含糊；含既有断言在新索引下是否变化）；";
sp += "  §4 文档同步：TREE.md §3.2 动作栏/对比动作说明、§3.3 对话对比行划除改 ✅S44、ROADMAP M13 追加 S44 行要点；";
sp += "  §5 提交计划（feat(tui) 源码/门测/smoke、docs(tui) 文档，信息写清改了什么为什么）；";
sp += "  §6 评审声称规范：对比面/算法/范围如实表述（不得称『全文对比』除非定案全文、跨会话必须标注未实现）、";
sp += "    三仓引用仅限实证、kModalAct 索引方案必须列出全部受影响既有断言。";
sp += "数据：";
for x in pairs {
    sp += "—— 缺口 #" + x.id + " " + x.title + "（" + (if x.ok { "设计成功" } else { "设计 agent 失败" }) + "）——";
    if x.ok {
        sp += "设计：" + json_encode(x.design);
        if x.verdict != () {
            sp += "评审：" + json_encode(x.verdict);
        }
    }
}
sp += "输出（JSON schema 约束）：「report」= 完整 Markdown 规格书正文；「order」= 实现步骤顺序（数组，每步一句话，≤14）；";
sp += "「summary」= 一句话总评（含 8 项清零状态）。中文。";
let sres = agent(sp, #{
    label: "synthesize",
    capability_mode: "read-only",
    output_schema: spec_schema,
});
if sres == () || !sres.success || sres.output == () || sres.output.report == () || sres.output.report == "" {
    let fallback = "## S44 对话对比实施规格书（降级报告）\n\n综合 agent 失败。各设计缺口状态：\n";
    for x in pairs {
        fallback += "- 缺口 " + x.id + "：" + x.title + " → ";
        if x.ok && x.verdict != () {
            fallback += "sound=" + (if x.verdict.sound { "true" } else { "false" });
            if x.verdict.issues_remaining != () && x.verdict.issues_remaining.len() > 0 {
                fallback += "（残留：" + (x.verdict.issues_remaining.len()).to_string() + " 条）";
            }
        } else {
            fallback += "设计/评审未完成";
        }
        fallback += "\n";
    }
    let fp = write_scratch_file("subtree-diff-spec.md", fallback);
    log("report saved: " + fp);
    complete(#{
        "path": fp,
        "report": fallback,
        "order": [],
        "summary": "综合 agent 失败，降级输出缺口状态表；8 项清零需重跑综合",
    });
}
let report_txt = sres.output.report;
let fp = write_scratch_file("subtree-diff-spec.md", report_txt);
log("report saved: " + fp);
complete(#{
    "path": fp,
    "report": report_txt,
    "order": sres.output.order,
    "summary": sres.output.summary,
});
