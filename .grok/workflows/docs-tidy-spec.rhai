// docs-tidy-spec.rhai — 项目文档整体整理「实施规格书」工作流。
// 背景：code888（Pascal 旗舰 agent）文档体系已膨胀到 ~140 个 md / 2.2 万行，
// 且先导侦察已发现实打实的整洁问题：根 README/ROADMAP §0/§4/handover 停在 M13 早期
// （M13 实际已到 S44）、superpowers 58 个历史文件无归档策略、M13 行超长不可读、
// testing.md 测试数过时、tui 专题 12 文件缺索引。
// 只读工作流：不直接改仓库；产出「文档整理实施规格书」（scratch/docs-tidy-spec.md），
// 含逐文件动作清单（改/删/移/新建+内容要点+风险标注+执行顺序），实际实施另行执行。
let meta = #{
    name: "docs-tidy-spec",
    description: "项目文档整体整理：6 主题并发审计（门面/ROADMAP/模块/tui/归档/标注）→ 架构师定文档树目标结构 → 6 主题设计+对抗评审 → 综合产出逐文件动作清单",
    when_to_use: "需要理顺文档体系、优化文档设计与路线图、清理过时/冗余/无索引内容时；产出可执行的逐文件整理清单",
    phases: [
        #{ title: "审计", detail: "6 名审计员并发（explore 只读）：门面与入口 / ROADMAP / 模块文档 / tui 专题 / 历史归档 / 交叉引用与状态标注" },
        #{ title: "架构", detail: "一名架构师（plan 只读）基于审计产出文档树目标结构：导航层设计、归档策略、ROADMAP 重构方向、统一状态标注规范" },
        #{ title: "设计", detail: "每主题一名设计员（只读）产出该主题逐文件动作清单（改/删/移/新建、内容要点、风险）" },
        #{ title: "验证", detail: "每主题一名对抗评审（只读）对照审计发现与架构约束证伪：删除/移动的引用安全、更新内容与真实状态一致、无重复劳动" },
        #{ title: "综合", detail: "主编合并六主题清单为一份实施规格书：执行顺序、风险标注、验证方式（docs-check/链接/一致性）、提交计划" },
    ],
};

const REF_CODEBASE = "/home/dtamade/projects/code888";

// 六个审计主题（title=主题；audit=审计员必读与核对点；design=设计员输出要求）
const AREAS = [
    #{
        id: "1",
        title: "门面与入口组：根 README / docs/README / handover / user-guide / testing / glossary",
        audit: "核对 6 个文件与真实仓库状态的一致性：根 README.md（当前站位『P1 空壳已通/下一刀 protocol』是否过时）、docs/README.md（文档地图先读顺序+plans 表+模块四件套表是否覆盖 tui 专题 12 文件索引）、docs/handover.md（交接单：模块状态『M13 tui S1』/测试数 511 项/下一刀是否过时）、docs/user-guide.md、docs/testing.md（make test 套件数与断言数）、docs/glossary.md（D/M/S 编号覆盖度：S44 是否收录、与 ROADMAP §1.3 模块序是否一致）。用 make test 实跑或读 Makefile test 目标确认当前真实套件数/断言规模（逐套件 log 可省略，总数要实）。",
        design: "每个文件给出：现状问题点（引用行号）+ 修改动作（更新段落/新增索引表/删除过时句）+ 修改后内容要点（最终站位、下一刀、测试数、模块状态表要写实值）。",
    },
    #{
        id: "2",
        title: "ROADMAP 重构：§0 站位 / §4 下一刀 / M13 超长行 / §8 修订断档",
        audit: "读 docs/plans/ROADMAP.md 全文结构：§0 当前站位（tui 停在『S1 主题切片/产品面 QUEUED』、tools ⑧ 后缺 M9-M13 状态）、§1.3 模块序表（M13 行是否已成为 2500+ 字超长单行：S1-S44 全堆一行）、§4 推荐下一刀（『下一刀 M13 tui 或 M11 cli』是否过时——M13 已 S44）、§5 专题索引、§8 修订（最后记录 2026-08-02，缺 08-05 至今 S35-S44 断档）。给出重构方案：状态表化（每模块一格：状态/切片数/门测数）、M13 行拆分（正文表格化+细节进 tui 专题文档）、修订登记规则（5 行摘要式）。",
        design: "给出 ROADMAP 重构的具体结构（§0/§1.3/§4 的目标形态草稿）、M13 行拆分落点（哪些细节转 tui 专题，正文保留什么）、§8 补记条目要点、『下一刀』基于现状（M13 已 DONE 后建议方向，需读 ROADMAP §4 与 module 依赖判断）。",
    },
    #{
        id: "3",
        title: "模块文档一致性：13 模块四件套（README/CONTRACT/ARCHITECTURE/gate）",
        audit: "列 13 个模块目录（protocol/runtime/session/workspace(+git/worktree/permission)/tools/hooks/config/provider/tui/cli/server），逐模块读 README 头部状态行 + CONTRACT 头部，对照 ROADMAP §1.3 表与 make test 实际套件：状态标注（DONE/增量/占位）与实现是否一致、门测数是否更新（如 tui 测试数 vs test_tree 21+test_session 57、测试二进制增长）、README '决策 D1x/D2x' 引用是否准确。给出统一状态行模板（模块名/状态/门测/决策/权威文档链接）。",
        design: "给出统一状态行模板 + 每模块一行修正（文件+现值+目标值）；标出内容陈旧需刷新的模块 README/CONTRACT 具体段落。",
    },
    #{
        id: "4",
        title: "tui 专题文档组：TREE/UX/LAYOUT/EVENTLOOP/SCROLL/PERFORMANCE/WORKBENCH/VIEWS/DESIGN/DESIGN-FROM-GROK/LAYOUT-REVIEW/CLOSEOUT-M13",
        audit: "读 docs/tui/README.md（是否索引全部专题文件）、docs/tui/CONTRACT.md、逐个专题文件头部与定位：DESIGN.md vs DESIGN-FROM-GROK.md 是否重复/谁权威、LAYOUT.md vs LAYOUT-REVIEW.md 关系、CLOSEOUT-M13.md 内容定位（M13 收口报告：S41 时存档，是否需 S42-S44 增补或标『历史存档』）、TREE.md（S44 后当前最活跃）、UX/VIEWS/WORKBENCH/SCROLL/EVENTLOOP/PERFORMANCE 的时效（引用 S 编号是否仍有效）。给出：索引表方案（tui README 加『专题文档指南』表）、重复文件处置（合并/标注权威）、CLOSEOUT 定位。",
        design: "给出 tui README 增加专题索引表的目标形态、每专题文件的状态标注（活跃/历史存档/合并入 X）、重复文件处置定案（保留谁/移动谁/写清关系）。",
    },
    #{
        id: "5",
        title: "历史与草稿归档：superpowers 58 文件 / plans 草案族 / 旧 phase 文档",
        audit: "读 docs/superpowers/plans+specs（2026-08-05/06 超能力会话产物 ~58 文件）与 docs/plans/ 下 phase0/phase1/phase1x/phase2/discussion-roadmap/vendor-protocols/core-http-gap/core-tui-gap/env-secrets-draft/prompt-library/tui-autocomplete/tui-keyboards/tui-subagents：逐个判断——(a) 已被正式结构取代（如 phase 文档被 ROADMAP/模块四件套取代）(b) 仍为活跃权威（如 core-*-gap 仍是 core 缺口登记、tui-keyboards 是否含已合并 core 修复需刷新）(c) 纯历史存档。查文档相互引用与 docs-check 依赖（docs/README.md 明确引用者不得破坏）。给出归档方案：移入 docs/archive/（保留 git 历史）vs 原位标注『历史存档』vs 删除（仅当无人引用且内容完全取代），每条给推荐动作+理由。",
        design: "逐文件（或逐类）给出推荐动作〔移入 docs/archive/<类>/ · 原位标存档 · 保留活跃 · 删除〕+ 理由 + 引用影响（谁链接了它，docs/README/ROADMAP 引用者需同步改）。superpowers 类统一决策（整体归档 vs 逐文件评估）。",
    },
    #{
        id: "6",
        title: "交叉引用与状态标注规范：D/S 编号一致性 / 权威指向 / 统一标注",
        audit: "核对跨文档的一致性：(a) design-conventions.md §7 决策表 D1-D28 与 glossary.md D 表是否一致；(b) glossary.md 的 S 编号段（S1-S44）覆盖度与 ROADMAP M13 段的 S 编号是否对齐；(c) 各文档『权威』自称是否名实相符（如某 README 标权威但内容滞后）；(d) 统一状态标注（✅/DONE/增量/占位）在 ROADMAP/TREE/模块 README 的使用是否一致；(e) reference-codebases.md 三仓对照索引是否仍为最新引用（S42-S44 新增实证是否收录）。给出统一标注规范（何时用 ✅ 何时 DONE、状态行放哪个位置）+ 需同步修正的点清单。",
        design: "给出状态标注规范正文（可直接粘贴进 design-conventions.md 或 ROADMAP 的规范段落）+ glossary/testing/README 需同步点清单（逐条文件+改动要点）。",
    },
];

let issue_schema = #{
    "type": "object",
    "required": ["status", "actions"],
    "properties": #{
        "status": #{ "type": "string" },
        "actions": #{ "type": "array", "maxItems": 24, "items": #{ "type": "string" } },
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
    "required": ["structure", "constraints", "evidence"],
    "properties": #{
        "structure": #{ "type": "string" },
        "constraints": #{ "type": "array", "maxItems": 16, "items": #{ "type": "string" } },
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

let raw = if args == () { () } else { args };
let sel_ids = [];
if raw != () && raw.areas != () && type_of(raw.areas) == "array" && raw.areas.len() > 0 {
    for x in raw.areas {
        if type_of(x) == "string" {
            let known = false;
            for it in AREAS {
                if it.id == x { known = true; }
            }
            if known {
                sel_ids.push(x);
            } else {
                log("unknown area id dropped: " + x);
            }
        }
    }
}
if sel_ids.len() == 0 {
    for it in AREAS {
        sel_ids.push(it.id);
    }
}
let areas = [];
for it in AREAS {
    let want = false;
    for sid in sel_ids {
        if sid == it.id { want = true; }
    }
    if want {
        areas.push(it);
    }
}
log("areas selected: " + (areas.len()).to_string());

fn audit_rules(p) {
    p += "硬约束：";
    p += "  1) 全部只读——你只做侦察与判断，绝不修改任何文件；";
    p += "  2) 事实必须读到真实文件（read_file/grep/list_dir），禁止凭记忆；引用用 文件:行；";
    p += "  3) 『权威文档』判断要名实相符：自称权威但内容滞后 = 审计发现，不是既定事实；";
    p += "  4) 测试/断言规模以 Makefile 与真实 suite 编译产物为准（可读 Makefile 与 tests 目录，不必重跑编译）；";
    p += "  5) 输出的每一条发现都要可复核（给出现值+位置）。";
    p;
}

phase("审计");
fn build_audit_prompt(it, ref_codebase) {
    let p = "你是 code888（" + ref_codebase + "，Pascal/FPC 旗舰 TUI AI 编码代理）的文档审计员，负责主题 " + it.id + "「" + it.title + "」。";
    p += "你的任务：只读侦察该主题全部相关文件，产出「紧凑审计发现」（中文，纯事实+文件:行引用，每条可复核），供后续架构/设计/评审使用。";
    p += it.audit;
    p += audit_rules("");
    p += "输出：该主题现状清单（每个文件：定位/现状/与真实状态差距/问题点行号）+ 你确认的当前真实状态数据（模块状态/测试数/下一刀等，标注来源）。中文，紧凑。";
    p;
}
let ajobs = [];
for it in areas {
    ajobs.push(#{
        prompt: build_audit_prompt(it, REF_CODEBASE),
        label: "audit:area" + it.id,
        capability_mode: "read-only",
    });
}
let ares = parallel(ajobs);
let audit_txt = "";
let ai = 0;
for it in areas {
    let r = ares[ai];
    let ok = r != () && r.success && r.output != () && r.output != "";
    audit_txt += "【审计 " + it.id + " " + it.title + "】" + (if ok { r.output.to_string() } else { "(审计 agent 失败)" }) + "\n";
    log("audit " + it.id + ": " + (if ok { "ok" } else { "failed" }));
    ai += 1;
}
if audit_txt.len() > 12000 {
    audit_txt = audit_txt.sub_string(0, 12000);
}

phase("架构");
let ap = "";
ap += "你是 code888（" + REF_CODEBASE + "）的文档体系架构师。任务：基于 6 主题审计发现，产出文档树『目标结构』设计，供 6 名设计员在约束下产出逐文件动作清单。";
ap += "审计发现摘要（仍须以你自己读文件为准）：" + audit_txt;
ap += "必须设计并定案：";
ap += "  A) 导航层：根 README / docs/README / handover 三者的分工与门面更新要点（谁是『现在在哪』唯一权威；handover 是交接单还是被 ROADMAP 取代）；";
ap += "  B) 归档策略：历史/草稿文档（superpowers 58 文件、旧 phase 文档等）→ docs/archive/ 分区的规则（什么可以归档、什么保留活跃、删除的唯一条件=无人引用且内容完全取代；归档不破坏 docs-check 与既有链接——给出引用者同步改清单要求）；";
ap += "  C) ROADMAP 重构方向：状态表化（每模块一格）+ M13 超长行拆分（正文表格 + 细节沉到 tui 专题）+ §8 修订登记规则（摘要行式）+ 『下一刀』判定方法；";
ap += "  D) 统一状态标注规范：✅/DONE/增量/占位的使用场景与位置（放 README 头部第几行），供设计员统一执行；";
ap += "  E) tui 专题文档：活跃/历史/合并三分类判定规则（DESIGN vs DESIGN-FROM-GROK、LAYOUT vs LAYOUT-REVIEW、CLOSEOUT 定位）；";
ap += "  F) 一致性机制：glossary D/S 编号、testing 测试数、模块状态行——谁在什么时候同步（写进哪份文档的维护节）。";
ap += "硬约束：不改代码；不破坏 docs-check（相对链接完整性）；归档保留 git 历史（移动非删除优先）；所有『现状』判断必须与审计真实读数一致，不得凭印象。";
ap += "输出（JSON schema 约束）：「structure」= 目标文档树结构设计正文（导航分工/归档分区/ROADMAP 形态/标注规范/tui 分类/一致性机制，中文）；";
ap += "「constraints」= 给设计员的约束清单（每条一句话，≤16，必须遵守）；「evidence」= 你核实了哪些真实文件:行。中文。";
let ares2 = agent(ap, #{
    label: "architect",
    capability_mode: "read-only",
    output_schema: arch_schema,
});
let arch_ok = ares2 != () && ares2.success && ares2.output != () && ares2.output.structure != () && ares2.output.structure != "";
let arch_txt = if arch_ok {
    let t = "【架构师目标结构】" + ares2.output.structure;
    t += "【设计员约束】";
    if ares2.output.constraints != () {
        for c in ares2.output.constraints {
            t += "- " + c;
        }
    }
    t
} else {
    "【架构师失败——设计员需自行设计该主题的目标形态，但不得与其他主题交叉冲突】"
};
log("architect " + (if arch_ok { "ok" } else { "failed" }));

phase("设计");
fn build_design_prompt(it, audit_txt, arch_txt, ref_codebase) {
    let p = "你是 code888（" + ref_codebase + "）的文档整理设计员，负责主题 " + it.id + "「" + it.title + "」。";
    p += "任务：产出该主题的『逐文件动作清单』——每一条动作必须具体到文件+段落/行+改什么（或新建/移动/归档/删除+理由），可直接供执行者照做。";
    p += "先用只读工具读真实文件确认现状（禁止凭记忆）。";
    if arch_txt != "" {
        p += arch_txt + "——以上为架构师目标结构与约束，你的动作清单必须在其约束下细化，不得另起炉灶；";
    }
    p += "审计发现（仍须以你自己读文件为准）：" + audit_txt;
    p += "你的设计主题要求：" + it.design;
    p += "输出（JSON schema 约束）：「status」= 主题当前整体评价（一句话）；";
    p += "「actions」= 动作清单数组（每条格式：『文件路径 — 动作（update/create/move/archive/delete/note）— 具体段落/行 — 改成什么/要点』；中文；每条一行，≤24 条；删除/移动类必须写明引用者同步改点）。";
    p;
}
let jobs = [];
for it in areas {
    jobs.push(#{
        prompt: build_design_prompt(it, audit_txt, arch_txt, REF_CODEBASE),
        label: "design:area" + it.id,
        capability_mode: "read-only",
        output_schema: issue_schema,
    });
}
let dres = parallel(jobs);
let designs = [];
let di = 0;
for it in areas {
    let r = dres[di];
    if r != () && r.success && r.output != () && r.output.actions != () && (r.output.actions.len() > 0 || r.output.status != "") {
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
        log("design failed: area" + it.id);
    }
    di += 1;
}
log("designs done: " + (designs.len()).to_string() + "/" + (areas.len()).to_string());

phase("验证");
fn build_verify_prompt(e, audit_txt, arch_txt) {
    let p = "你是 code888 的对抗评审员（skeptic），对文档整理主题 " + e.id + "「" + e.title + "」的设计动作清单做对抗验证——默认「这清单站不住」，只有读到真实证据才改判。";
    p += "必须用只读工具读真实文件。设计清单（JSON）：" + json_encode(e.design);
    if arch_txt != "" {
        p += arch_txt + "——核对清单是否符合架构约束（不符合处若合理可指出，否则判不通过）；";
    }
    p += "审计发现（仍须以你自己读文件为准）：" + audit_txt;
    p += "核对点：a) 每条动作是否具体可执行（文件+段落+改什么），空泛『整理一下』→ 判不通过；";
    p += "b) 事实数值（模块状态/测试数/标题/路径/引用链接）是否与真实文件一致——过时值/捏造值 → 判不通过；";
    p += "c) 删除/移动动作的引用安全：docs-check 依赖的相对链接、其他文档交叉引用是否处理（给出你核实的引用者清单）；";
    p += "d) 与架构约束冲突（如把活跃文档归档、破坏导航分工、状态标注规范不一致）→ 判不通过；";
    p += "e) 主题间不重叠不遗漏（如 ROADMAP 重构与模块状态行、tui 索引与归档）；";
    p += "f) 本次整理不动代码与门测（纯文档 scope），动作里出现改源码/测试 → 判不通过。";
    p += "sound=true 仅在你能独立核实清单成立时；否则 sound=false 并给 issues_remaining。";
    p += "输出（JSON schema 约束）：「sound」= 布尔；「issues_remaining」= 问题清单（每条一句话，无则空数组）；「evidence」= 核实的文件:行。中文。";
    p;
}
let vjobs = [];
for e in designs {
    if e.ok {
        vjobs.push(#{
            prompt: build_verify_prompt(e, audit_txt, arch_txt),
            label: "verify:area" + e.id,
            capability_mode: "read-only",
            output_schema: verdict_schema,
        });
    }
}
let vres = if vjobs.len() > 0 { parallel(vjobs) } else { [] };

let pairs = [];
let vj = 0;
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
        if vres.len() > vj {
            let v = vres[vj];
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
        vj += 1;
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
sp += "你是 code888 的文档整理主编。综合架构师目标结构 + 6 主题动作清单与对抗评审结论，产出中文 Markdown『文档整理实施规格书』（写入 report 字段）。";
if arch_txt != "" {
    sp += "架构师目标结构：" + arch_txt;
}
sp += "报告结构：";
sp += "  §0 主题清零状态表（表格：主题 / 动作数 / 评审 sound / 残留问题）；";
sp += "  §1 每主题一节：现状评价（status）+ 逐条动作清单（文件+动作+要点）+ 评审结论（含 issues_remaining，sound=false 保留并标『未清零，实施时须先处理』）；";
sp += "  §2 实施规格书（可直接开工）：导航与门面更新要点（根 README/docs-README/handover 分工与最终形态）、";
sp += "    ROADMAP 重构最终形态（§0 状态表草稿/M13 行拆分落点/§8 补记/下一刀判定）、归档执行清单（superpowers 等逐类动作+引用者同步改）、";
sp += "    tui 专题分类与索引表、统一状态标注规范正文、glossary/testing 同步点；";
sp += "  §3 执行顺序（先门面→ROADMAP→模块→tui→归档→标注，每步验证 docs-check + git 提交点）；";
sp += "  §4 验证方式（make docs-check、链接完整性、新旧文档一致性抽查清单）；";
sp += "  §5 提交计划（docs 提交组：每组的文件清单+提交信息要点）。";
sp += "  §6 风险标注：所有 delete/move 动作必须已在动作清单写明引用者同步改（未写→移入 §0 残留）；不得改代码/门测。";
sp += "数据：";
for x in pairs {
    sp += "—— 主题 " + x.id + " " + x.title + "（" + (if x.ok { "设计成功" } else { "设计 agent 失败" }) + "）——";
    if x.ok {
        sp += "设计：" + json_encode(x.design);
        if x.verdict != () {
            sp += "评审：" + json_encode(x.verdict);
        }
    }
}
sp += "输出（JSON schema 约束）：「report」= 完整 Markdown 规格书正文；「order」= 执行顺序（数组，每步一句话，≤14）；「summary」= 一句话总评。中文。";
let sres = agent(sp, #{
    label: "synthesize",
    capability_mode: "read-only",
    output_schema: spec_schema,
});
if sres == () || !sres.success || sres.output == () || sres.output.report == () || sres.output.report == "" {
    let fallback = "## 文档整理实施规格书（降级报告）\n\n综合 agent 失败。各主题状态：\n";
    for x in pairs {
        fallback += "- 主题 " + x.id + "：" + x.title + " → ";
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
    let fp = write_scratch_file("docs-tidy-spec.md", fallback);
    log("report saved: " + fp);
    complete(#{
        "path": fp,
        "report": fallback,
        "order": [],
        "summary": "综合 agent 失败，降级输出主题状态表",
    });
}
let report_txt = sres.output.report;
let fp = write_scratch_file("docs-tidy-spec.md", report_txt);
log("report saved: " + fp);
complete(#{
    "path": fp,
    "report": report_txt,
    "order": sres.output.order,
    "summary": sres.output.summary,
});