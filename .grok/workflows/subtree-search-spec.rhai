// subtree-search-spec.rhai — S43「子树搜索」实施规格书：补正式设计方案 + 清零 CLOSEOUT-M13.md §2.4 的 8 项评审问题。
// 与 subtree-stats-spec 的差异：本方向尚无正式设计（closeout §2 仅历史方案+8 issues），且 8 项 issues 高度耦合
// （常量重编号↔既有断言、状态机↔跳转模态语义、匹配面↔ARoot=-1 语义、渲染↔框高规则），
// 故在「基线→设计→验证」之间插入一名架构师阶段：先产出整体设计骨架（状态机字段/action/常量重编号/匹配面/渲染），
// 8 名设计员在骨架约束下逐 issue 细化，防碎片化。
// 只读工作流：不直接改仓库；产出一份 Markdown 规格书（scratch/subtree-search-spec.md），实际实施另行执行。
let meta = #{
    name: "subtree-search-spec",
    description: "S43 子树搜索：补正式设计方案（架构师定骨架）+ 对 CLOSEOUT-M13.md §2.4 的 8 项评审问题逐条设计+对抗评审，产出可直接实施的实施规格书",
    when_to_use: "子树搜索方向（对话模态动作栏新增「搜索」）暂缓、要补设计并清零 8 项评审问题、拿到可落地规格书时；可用 args.issues 选子集",
    phases: [
        #{ title: "基线", detail: "一名基线员读现状（closeout §2 历史方案+8 issues / session 模态 / tree / scrollback / app 状态 / core / 门测）" },
        #{ title: "架构", detail: "一名架构师产出整体设计骨架（状态机字段/action/常量重编号/匹配面/渲染），供设计员约束" },
        #{ title: "设计", detail: "每评审问题一名设计员（读真实代码，在骨架约束下产出定案：口径/断言/改动点）" },
        #{ title: "验证", detail: "每问题一名对抗评审（读真实代码证伪，sound 需实证）" },
        #{ title: "综合", detail: "综合产出 S43 实施规格书（三仓对照 + 设计要点 + 精确断言 + 文档同步 + 提交计划）" },
    ],
};

const REF_CODEBASE = "/home/dtamade/projects/code888";

// CLOSEOUT-M13.md §2.4 保留的 8 项评审问题（detail 引自 closeout；focus=必读代码，行号为 S42 落地后实测）
const ISSUES = [
    #{
        id: "1",
        title: "kModalAct 重编号破既有断言且测试计划未覆盖",
        detail: "closeout §2.2 方案将 kModalActSearch=2、Fold=3、Close=4、JumpFail=5，tests/tui/test_session.lpr 的 TestTreeModalFold（L1729 附近，CheckEqual(2, ModalSel) 断言折叠为第 2 项）与 TestModalJumpFail（L1872-1890 附近，↓×4 落索引 4=Close 而非 locate）均不在计划的『断言翻转』之列，照方案实施必红。",
        focus: "src/code888.tui.app.pas L162-167（kModalActCopy/Export/Fold/Close/JumpFail/Count 常量）；tests/tui/test_session.lpr TestTreeModalFold 与 TestModalJumpFail（定位 kModalAct 相关断言）；src/code888.tui.session.pas ModalActCount（L988-994，无失败子树动态隐藏）",
        author: "重编号须把 TestTreeModalFold/TestModalJumpFail 的既有断言翻转显式列入测试计划（断言新索引与动作语义），或在动作栏追加「搜索」时不改变既有索引（如 append 到末尾再重排失败动作）——两种路线选一，给出精确新断言值",
    },
    #{
        id: "2",
        title: "搜索跳转的模态关闭语义含糊",
        detail: "方案写『关搜索+taScrollToRow』，但 S39 ModalJumpToFail（session.pas L997-1007）是先 taModalClose 再跳（模态覆盖层会遮住命中块）；若 Enter 只关搜索不关模态，跳转目标被覆盖层遮挡，且门测只断言 scroll effect 未断言模态状态。",
        focus: "src/code888.tui.session.pas ModalJumpToFail（L997-1007，先关模态再跳的既有语义）；taScrollToRow 应用（L1041 附近）；tests/tui/test_session.lpr TestModalJumpFail 模态状态断言现状",
        author: "定案跳转=先关模态再跳（沿用 ModalJumpToFail 语义，与 S39 一致），门测同时断言 taScrollToRow effect 与 ModalRoot 清空；若选『保留模态+内嵌搜索跳转』路线须解释覆盖层遮挡与滚动目标可见性",
    },
    #{
        id: "3",
        title: "『按内容过滤』名不副实：匹配面仅首行+工具名",
        detail: "匹配面=40 字首行 FirstLine+ToolName（tree.pas FirstLine 截断），rkFinal/rkCommentary/rkRoot 首 40 字之后与 rkTool 工具结果正文不可搜，agent 会话最常见的『工具输出关键词』将零命中。",
        focus: "src/code888.tui.tree.pas FirstLine 派生与 40 字截断（S42 后行号以 grep FirstLine 为准）；TResponseNode 字段（有无全文缓存）；src/code888.tui.scrollback.pas 块文本来源（sbToolResult 等）；closeout §2.2 匹配面定义",
        author: "匹配面扩大为整条消息全文（评估内存/派生成本与实现面：需要全文缓存还是按需拼装），或明确『首行+工具名』为初版定位并更名『首行搜索』；给出定案 + 对应 TuiSearchTree 签名与断言",
    },
    #{
        id: "4",
        title: "边界用例缺失（零命中 Enter/空查询 Backspace/隐式根）",
        detail: "零命中 Enter（ModalSearchJump 需 no-op）、空查询 Backspace、隐式根『… 续』空 FirstLine 均未入测试计划（仅『空查询 Enter 无效果』）。",
        focus: "tests/tui/test_tree.lpr 隐式根用例（合成根 '… 续'）；src/code888.tui.tree.pas Summary 对空 FirstLine 的兜底（L245-252）；tests/tui/test_session.lpr 模态输入分支断言现状",
        author: "补测试计划：零命中 Enter no-op（不产生 scroll effect）、空查询 Backspace no-op、隐式根空 FirstLine 搜索不崩且 0 命中（或按定案语义）",
    },
    #{
        id: "5",
        title: "ARoot=-1『预留全局』与既有 guard 冲突",
        detail: "SubtreeOf/FirstFailedTool（tree.pas 对 ARoot<0 直接返回空）照抄该模式则 TuiSearchTree(ARoot=-1) 静默 0 命中而非全树扫描，方案未说明特判。",
        focus: "src/code888.tui.tree.pas SubtreeOf（L505-511 附近）与 FirstFailedTool（L416-421 附近）的 ARoot<0 guard；TuiSearchTree 拟定签名（closeout §2.2）",
        author: "ARoot=-1 显式特判说明：本切片做或不做全树扫描；若不做，签名/文档明确『-1 保留未来全局搜索，当前 0 命中』并补断言；若做，给出全树扫描实现与测试",
    },
    #{
        id: "6",
        title: "『S18/S26 已有 fuzzy 先例』引用不属实",
        detail: "S26 picker 过滤是 session.pas RebuildPickerFilter 的 Pos 纯子串（非 fuzzy），fuzzy 仅 S18 TuiSlashMatch（slash.pas L31），方案引用『S18/S26 已有 fuzzy 先例』不实。",
        focus: "src/code888.tui.session.pas RebuildPickerFilter（S26，Pos 纯子串）；src/code888.tui.slash.pas TuiSlashMatch（S18，fuzzy）；closeout §2.2 引用表述",
        author: "修正引用：S26 为纯子串先例、S18 为 fuzzy 先例；规格书不得再称『S18/S26 已有 fuzzy 先例』；搜索匹配采用纯子串（确定性）并说明依据",
    },
    #{
        id: "7",
        title: "core LowerCase ASCII-only，非 ASCII 大小写折叠失效",
        detail: "core.text.conv.LowerCase 文档注明 ASCII-only（nextpas.core.text.conv.pas L33-34 附近），非 ASCII（é/Ü 等）大小写折叠不生效，『大小写不敏感子串』范围被高估且方案未注明。",
        focus: "../nextPas/core/src 下 text.conv（LowerCase ASCII-only 注释）；src/code888.tui.tree.pas 匹配实现候选；closeout §2.2 『大小写不敏感子串』表述",
        author: "声明 ASCII-only 边界（大小写不敏感仅对 ASCII 有效，非 ASCII 按原样精确匹配），或在成本评估后引入逐字 Unicode 折叠；给出定案与断言",
    },
    #{
        id: "8",
        title: "搜索模式框体尺寸未定",
        detail: "RenderModal（session.pas L1952-1990 附近，现 LBoxH=LSub+4）按节点列表长度定高，搜索态命中列表长度不同，搜索态高度重算规则未说明。",
        focus: "src/code888.tui.session.pas RenderModal（L1952-1990：LBoxH=LSub+4 计算、节点列表循环、动作栏）；src/code888.tui.layout.pas 模态布局约束",
        author: "定搜索态框高重算规则（如 LBoxH := 固定查询行 + min(命中数, 上限) + 动作行 + 边框），给出精确算式与边界（0 命中/超长命中列表）",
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
    p += "  4) 只改 tui 模块内部（tree.pas/app.pas/session.pas/门测/smoke/TREE.md），不做跨模块摊饼；";
    p += "  5) 既有 5 项动作（copy/export/fold/close/locate ✗）语义不得改变，只允许增补/重排索引并同步断言。";
    p;
}

phase("基线");
let bp = "";
bp += "你是 code888（" + REF_CODEBASE + "，Pascal/FPC 旗舰 TUI AI 编码代理）的基线勘察员。";
bp += "用只读工具（read_file/grep/list_dir）真实读取，输出紧凑基线事实供后续架构/设计/评审复用。禁止凭记忆。";
bp += "必须读：";
bp += "  1) docs/tui/CLOSEOUT-M13.md §2（方向二 子树搜索：2.1 三仓对照 / 2.2 设计要点 / 2.3 门测计划 / 2.4 评审结论 8 issues / 2.5 作者建议）与 §4（下一步次序）；";
bp += "  2) src/code888.tui.app.pas：TTuiState 模态相关字段（ModalRoot/ModalSel，L104-107）、action 枚举（taModalOpen/Close/SelNext/SelPrev/Action，L137-143）、";
bp += "     kModalAct 常量（L162-167）、taModalOpen/taModalAction 的 reducer（L533-593）；";
bp += "  3) src/code888.tui.session.pas：模态独占分支（ApplyEvent 内 kcUp/Down/Enter/Esc 处理，L1176-1179 附近与前置分支结构）、";
bp += "     ModalActCount（L988-994）、ModalJumpToFail（L997-1007，先关模态再跳）、RenderModal（L1952-1990：kActionNames L1955、LBoxH=LSub+4 L1976、节点列表与动作栏循环）、";
bp += "     ModalActionAtRow（单击根块入口）、RebuildPickerFilter（S26，Pos 纯子串）；";
bp += "  4) src/code888.tui.tree.pas：TResponseNode 字段、FirstLine 派生与 40 字截断、SubtreeOf/FirstFailedTool 的 ARoot<0 guard（L421/L511 附近）、Summary 对空 FirstLine 兜底（L245-252）；";
bp += "  5) src/code888.tui.scrollback.pas：BlockStartRow（L146/L973）、RowBlockIndex；";
bp += "  6) src/code888.tui.slash.pas TuiSlashMatch（S18，fuzzy 先例）；";
bp += "  7) ../nextPas/core/src 下 text.conv：LowerCase ASCII-only 注释（L33-34 附近）、Pos/子串可用原语；";
bp += "  8) tests/tui/test_app.lpr 与 tests/tui/test_session.lpr：TestTreeModalFold/TestModalJumpFail 的 kModalAct 相关断言（逐条记录断言值与行号）、动作栏断言；";
bp += "  9) docs/tui/TREE.md §3.2（模态动作栏与示例框）、docs/plans/ROADMAP.md M13 行（S41/S42 已落地）；scripts/smoke_tui.py 现有 round（有无可复用的鼠标注入基建，8.7a/b）。";
bp += "输出（中文，紧凑，纯事实 + 文件:行引用，不写方案）：模态状态机现状（字段/action/常量/分支结构）、既有 kModalAct 相关断言清单（文件:行+断言值）、";
bp += "跳转既有语义（ModalJumpToFail 关闭顺序）、匹配面现状（FirstLine 截断/无全文缓存）、ARoot<0 guard 清单、core 子串原语（LowerCase ASCII-only 确认）、";
bp += "smoke 鼠标注入基建现状（8.7a/b 可复用性）、任何与搜索相关的既有半成品或冲突。";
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
ap += "你是 code888（" + REF_CODEBASE + "）的子树搜索架构师。本方向尚未有正式设计（closeout §2.2 仅为历史方案摘要），";
ap += "你的任务：基于基线与 8 项评审问题的约束，产出**整体设计骨架**，供 8 名设计员在其约束下逐 issue 细化——骨架必须先行定案这些互相耦合的点，否则设计员各自为政必碎片化：";
ap += "  A) TTuiState 新增搜索态字段（如 ModalSearch/ModalSearchSel/ModalSearchQuery）与初始化/复位点（taModalOpen 一并复位）；";
ap += "  B) kModalAct 常量重编号方案：『search 插到最前（=2 换位）』vs『append 末尾再重排失败动作』——两种路线对既有断言（TestTreeModalFold CheckEqual(2,...)、TestModalJumpFail ↓×4）冲击不同，必须给出**推荐路线**与两路线的断言冲击对比；";
ap += "  C) 新 action 集（taModalSearchOpen/SelNext/SelPrev/Jump/Close？）与 taModalAction 增 kModalActSearch 分支；";
ap += "  D) 输入消费位置：模态独占分支前置搜索子分支（kcChar≥32 追加/Backspace 删尾/↑↓ 不回绕/Enter 跳/Esc 两段），不经 TuiMapKey、不新增全局键路径；";
ap += "  E) TuiSearchTree 签名：作用域 [ARoot,下一根)、ARoot=-1 语义（issue 5）、匹配面定案（issue 3：首行+工具名 vs 全文）、大小写规则（issue 7：ASCII-only 声明）、输出（命中节点数组按块序）；";
ap += "  F) RenderModal 搜索模式：标题、命中列表（选中反色）、底部动作、框高重算规则（issue 8）；";
ap += "  G) 三仓对照沿用 closeout §2.1（grok 两阶段搜索/n-N 循环/entry 定位、codex 独占输入+两段式 Esc、opencode filter 框），核实引用是否仍成立，不推倒重来。";
if baseline_txt != "" {
    ap += "基线勘察摘要（仍须以你自己读代码为准）：" + baseline_txt;
}
ap += "硬约束：零 FPC RTL、零 core 反哺、只改 tui 模块内部、既有 5 项动作语义不变。";
ap += "输出（JSON schema 约束）：「skeleton」= 整体设计骨架（状态机字段/action/常量/输入分支/渲染/匹配面/框高的完整方案正文，中文）；";
ap += "「constraints」= 提炼给设计员的约束清单（每条一句话，≤20，设计员必须遵守，如『ModalSel 索引 0..计数-1 不回绕』『跳转=先关模态再跳』）；";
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
    "【架构师失败——设计员需自行定案整体骨架，但不得与 closeout §2.2 历史方案冲突】"
};
log("architect " + (if arch_ok { "ok" } else { "failed" }));

phase("设计");
fn build_design_prompt(it, baseline_txt, arch_txt, ref_codebase) {
    let p = "";
    p += "你是 code888（" + ref_codebase + "，Pascal/FPC 旗舰 TUI AI 编码代理）的 S43「子树搜索」实施规格设计员。";
    p += "任务：清零 CLOSEOUT-M13.md §2.4 评审问题 #" + it.id + "「" + it.title + "」，产出一条可直接写进实施规格书的定案。";
    p += "先用只读工具读真实代码，禁止凭记忆。必读（问题相关）：" + it.focus + "；";
    p += "另读 docs/tui/CLOSEOUT-M13.md §2.2 设计要点与 §2.3 门测计划、docs/tui/TREE.md §3.2（模态动作栏）、docs/plans/ROADMAP.md M13 行（S41/S42 已落地），";
    p += "确保你的定案与 S39/S41/S42 已落地增量不冲突（S42 已改 RenderModal LBoxH=LSub+4 并加统计脚注）。";
    if arch_txt != "" {
        p += arch_txt + "——以上为架构师整体骨架与约束，你的定案**必须**在其约束下细化（冲突时以骨架为准并说明），不得推倒重来；";
    }
    if baseline_txt != "" {
        p += "基线勘察摘要（仍须以你自己读代码为准）：" + baseline_txt;
    }
    p += "问题原文：" + it.detail;
    p += "作者建议方向：" + it.author + "——可采纳可修正，但必须给出你读过代码后的最终口径。";
    p += "如果本问题与其它问题（常量重编号 1、跳转语义 2、匹配面 3、ARoot=-1 5、框高 8）互相牵扯，说明互动并在骨架约束内统一口径，不越界改其它问题。";
    p += hard_rules("");
    p += "输出（JSON schema 约束）：「issue」= 问题 id+标题；「resolution」= 定案结论（口径/规则，中文，一句话能说清则一句话）；";
    p += "「code_change」= 具体到函数/字段/行的代码改动（含精确常量值、状态机分支、渲染算式）；";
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
    p += "你是 code888 的对抗评审员（skeptic）。对评审问题 #" + e.id + "「" + e.title + "」的设计定案做对抗验证——默认立场是「这定案站不住」，只有读到真实证据才改判。";
    p += "必须用只读工具读真实代码，禁止凭记忆。设计定案（JSON）：" + json_encode(e.design);
    if arch_txt != "" {
        p += arch_txt + "——以上为架构师骨架与约束，核对定案是否与骨架一致（不一致处若合理可指出，否则判不通过）；";
    }
    if baseline_txt != "" {
        p += "基线勘察摘要（仍须以你自己读代码为准）：" + baseline_txt;
    }
    p += "核对点：a) resolution 是否完整回答该问题（口径唯一、无二义）；";
    p += "b) code_change 是否具体到函数/字段/行、是否可执行，是否违反 FPC RTL 禁令或需 core 反哺（本方向必须零反哺），是否破坏既有 5 项动作语义；";
    p += "c) test_change 的断言数值/状态是否与真实代码核对一致（特别核对 kModalAct 常量重编号后 TestTreeModalFold/TestModalJumpFail 的新断言值、TuiSearchTree 命中/作用域边界、跳转模态状态、框高算式）——";
    p += "   照抄既有错误值或凭空捏造数值 → 直接判不通过；";
    p += "d) 与 closeout §2.2 设计要点、TREE.md §3.2 动作栏、门测计划其余断言是否一致；";
    p += "e) 边界与失败路径（零命中 Enter、空查询 Backspace、隐式根空 FirstLine、ARoot=-1、非 ASCII 查询、超长命中列表）是否覆盖。";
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
sp += "你是 code888 的 S43「子树搜索」实施规格书主编。综合架构师整体骨架 + 8 项评审问题的设计定案与对抗评审结论，产出一份中文 Markdown 实施规格书（写入 report 字段）。";
if arch_txt != "" {
    sp += "架构师骨架：" + arch_txt;
}
sp += "报告结构：";
sp += "  §0 评审问题清零状态表（表格：issue / 定案一句话 / 评审 sound / 残留问题）；";
sp += "  §1 每问题一节：定案结论（resolution）+ 代码改动（code_change）+ 门测改动（test_change）+ 设计员证据 + 评审结论（含 issues_remaining）；";
sp += "    评审未通过（sound=false）的条目保留 issues_remaining 并标注「未清零，实施时须先处理」，不删除；";
sp += "  §2 实施规格书（可直接开工）：三仓对照（沿用 closeout §2.1，grok 两阶段搜索/codex 两段式 Esc/opencode filter 框，引用修正）、";
sp += "    状态机（TTuiState 新字段/action 集/kModalAct 重编号最终方案 + 既有断言冲击表/模态独占分支前置搜索子分支/Esc 两段）、";
sp += "    纯函数（TuiSearchTree 签名 + 作用域 [ARoot,下一根) + ARoot=-1 语义 + 匹配面定案 + ASCII-only 大小写规则）、";
sp += "    渲染（RenderModal 搜索模式：标题/命中列表/选中反色/框高重算算式）、边界（零命中/空查询/隐式根/超长列表）、";
sp += "  §3 精确门测断言清单（文件 + 测试名 + 断言值，逐条列出，禁止含糊；含既有断言翻转后的新值）；";
sp += "  §4 文档同步：TREE.md §3.2 动作栏/搜索态说明、ROADMAP M13 追加 S43 行要点、CLOSEOUT §2 更新为已落地（8 项清零）；";
sp += "  §5 提交计划（feat(tui) 源码/门测/smoke、docs(tui) 文档，信息写清改了什么为什么）；";
sp += "  §6 评审声称规范：匹配面/大小写范围如实表述（不得称『全文过滤』除非定案全文、不得称『Unicode 大小写折叠』除非实现）、";
sp += "    fuzzy 引用仅限 S18、kModalAct 重编号必须列出全部受影响既有断言。";
sp += "数据：";
for x in pairs {
    sp += "—— 问题 #" + x.id + " " + x.title + "（" + (if x.ok { "设计成功" } else { "设计 agent 失败" }) + "）——";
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
    let fallback = "## S43 子树搜索实施规格书（降级报告）\n\n综合 agent 失败。各评审问题状态：\n";
    for x in pairs {
        fallback += "- issue " + x.id + "：" + x.title + " → ";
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
    let fp = write_scratch_file("subtree-search-spec.md", fallback);
    log("report saved: " + fp);
    complete(#{
        "path": fp,
        "report": fallback,
        "order": [],
        "summary": "综合 agent 失败，降级输出问题状态表；8 项清零需重跑综合",
    });
}
let report_txt = sres.output.report;
let fp = write_scratch_file("subtree-search-spec.md", report_txt);
log("report saved: " + fp);
complete(#{
    "path": fp,
    "report": report_txt,
    "order": sres.output.order,
    "summary": sres.output.summary,
});
