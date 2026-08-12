// subtree-stats-spec.rhai — S42「子树统计」实施规格书：清零 CLOSEOUT-M13.md §3.4 的 8 项评审问题。
// 只读工作流：基线勘察 → 每问题一名设计员（读真实代码定案）→ 每问题一名对抗评审（读真实代码证伪）→
// 综合产出「S42 子树统计实施规格书」（含精确断言/文件清单/文档同步/提交计划）。
// 产出一份 Markdown 规格书（scratch/subtree-stats-spec.md），不直接改仓库；实际实施另行执行。
let meta = #{
    name: "subtree-stats-spec",
    description: "S42 子树统计：对 CLOSEOUT-M13.md §3.4 的 8 项评审问题逐条做设计+对抗评审，产出可直接实施的实施规格书",
    when_to_use: "子树统计方向（TREE §3.3 首行）评审暂缓、要清零 8 项评审问题并拿到可落地规格书时；可用 args.issues 选子集",
    phases: [
        #{ title: "基线", detail: "一名基线员读现状（CLOSEOUT §3 / tree / scrollback / session / protocol / 门测）" },
        #{ title: "设计", detail: "每评审问题一名设计员（读真实代码，产出定案：口径/断言/改动点）" },
        #{ title: "验证", detail: "每问题一名对抗评审（读真实代码证伪，sound 需实证）" },
        #{ title: "综合", detail: "综合产出 S42 实施规格书（精确断言 + 文件清单 + 文档同步 + 提交计划）" },
    ],
};

const REF_CODEBASE = "/home/dtamade/projects/code888";
const REFS = "/home/dtamade/projects/codex、/home/dtamade/projects/opencode、/home/dtamade/projects/grok-build";

// CLOSEOUT-M13.md §3.4 保留的 8 项评审问题（detail 含文件:行证据；focus=必读代码；author=作者建议方向）
const ISSUES = [
    #{
        id: "1",
        title: "门测断言 FullSnap→BlockCount=7 落空，实为 4",
        detail: "test_tree.lpr 门测计划断言 FullSnap→BlockCount=7。但 MsgFinal（test_tree.lpr L29-35）无 Parts；按 MessageBlockCount（scrollback.pas L454-501）：u1/a1/a2/t1 各 1 块、a3 空消息 0 块，子树实为 4 块。7 疑误抄自 TestTreeFoldViewport 手造 BlockTo=6（L222），照写必红。",
        focus: "tests/tui/test_tree.lpr L29-35/L79-90/L222；src/code888.tui.scrollback.pas L454-501；src/code888.tui.tree.pas 块区间赋值处",
        author: "BlockCount 断言改 4，规格书里逐块列出 u1=1/a1=1/a2=1/t1=1/a3=0 的依据",
    },
    #{
        id: "2",
        title: "『快照只有输出侧/仅输出 token 汇总』理由不实",
        detail: "protocol.pas L1543 将 Budget.TokensUsed 赋为 InputTokens+OutputTokens 总量，runtime 主路径均经此，树节点 TokensOut 实为总量而非输出侧；后续展示文案不得按『输出 token』口径表述。",
        focus: "src/code888.protocol.pas L1543（TokensUsed=Input+Output）及 TMessage 字段；src/code888.tui.tree.pas LSubtreeTokenSum；CLOSEOUT-M13.md §3.1/§3.2 相关表述",
        author: "口径统一为『token 总量』：tree.pas 字段注释、Summary 文案、模态脚注文案全部同步，规格书不得出现『输出 token』字样",
    },
    #{
        id: "3",
        title: "『状态机/键盘/渲染管线零改动』言过其实",
        detail: "方案③④会改 session.pas RenderViewport（L1457 折叠摘要构建）与 RenderModal（L1928/L1950 LBoxH=LSub+3），即渲染路径在动；仅 dispatch/键盘映射/scrollback 核心未动。",
        focus: "src/code888.tui.session.pas L1457 附近（RenderViewport 摘要行）、L1948-1955（RenderModal LBoxH）；src/code888.tui.tree.pas Summary",
        author: "规格书声称改为『dispatch/键盘映射/scrollback 核心不动；渲染路径（RenderViewport 摘要构建、RenderModal 框高/脚注）按需扩展』",
    },
    #{
        id: "4",
        title: "零块节点倒置块区间，BlockCount 统计口径未定义",
        detail: "零块消息节点产生倒置块区间（如 FullSnap final 节点 BlockFirst=4>BlockLast=3），TSubtreeStats.BlockCount 的统计口径（节点 span 求和 vs 子树首末块区间差）未定义、测试未覆盖，且连带影响模态『B 块』数值。",
        focus: "src/code888.tui.tree.pas 节点 BlockFirst/BlockLast 赋值（零块节点倒置）；src/code888.tui.scrollback.pas MessageBlockCount（L454-501）；tests/tui/test_tree.lpr FullSnap",
        author: "口径定案=『子树内非空块数』：BlockCount 为 MessageBlockCount>0 的节点块数之和，零块节点不计；补倒置区间测试；模态『B 块』同步该口径",
    },
    #{
        id: "5",
        title: "grok『右对齐紧凑摘要』借用手法证据不足",
        detail: "仅查到 'N more' 折叠头与 +N/-M 摘要（verb_group.rs L199、appearance/config.rs L459），未见右对齐渲染实现，『右对齐』表述无据。",
        focus: "/home/dtamade/projects/grok-build 下 verb_group.rs（L199 附近）与 appearance/config.rs（L459 附近）；CLOSEOUT-M13.md §3.1 对应表述",
        author: "借用手法表述修正为『紧凑折叠头/摘要』（N more / +N -M），删除『右对齐』字样",
    },
    #{
        id: "6",
        title: "Summary 新格式『F✗』与 TREE.md §3.1 既有产品稿『· ✗1』不一致",
        detail: "方案只划除 §3.3 行、未同步修订 §3.1 示例行，会造成文档×实现漂移。",
        focus: "docs/tui/TREE.md §3.1（Summary 示例行）与 §3.3（首行『子树统计』）；src/code888.tui.tree.pas Summary（L345-384 现格式）",
        author: "TREE.md §3.1 示例行同步为新 Summary 格式（定案格式后给出原文→新文对照）",
    },
    #{
        id: "7",
        title: "FormatTokensCompact 边界语义未定（进位/大小写）",
        detail: "codex 源在 999,999 会进位成 '1000K'（helpers.rs L122-147）；方案正文写小写 'k'、测试写 'M'、对照源用大写 'K'，规格与断言大小写/进位规则未统一。core text.conv 有 FloatToStrF/FormatFloat（L12-14）可支撑。",
        focus: "/home/dtamade/projects/codex 下 status/helpers.rs L111-147 与 goal_display.rs L101-109；nextpas/core/src/.../text.conv.pas L12-14（FloatToStrF/FormatFloat）；CLOSEOUT-M13.md §3.3 测试计划",
        author: "定案建议：对齐 codex——≥1000 向上取整进位、统一大写 K/M、999,999 输出 '1000K' 属预期；TestFormatTokensCompact 断言 0/640/8200/1200000/999999 的精确输出",
    },
    #{
        id: "8",
        title: "TestModalStatsFooter 弱断言（只查字符串存在）",
        detail: "仅断言『响应/工具/块/失败』字符串存在而不断言具体计数（如『5 块』『1 工具』），弱断言无法捕捉 BlockCount/工具数语义错误。",
        focus: "tests/tui/test_session.lpr MakeTreeSession/模态渲染测试现状；src/code888.tui.session.pas RenderModal（L1948-1990 附近）",
        author: "补数值断言：按 FullSnap 类快照断言『4 块』『1 工具』『1 响应』等具体计数（数值以 issue 1/4 定案口径为准）",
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
let spec_schema = #{
    "type": "object",
    "required": ["report", "order", "summary"],
    "properties": #{
        "report": #{ "type": "string" },
        "order": #{ "type": "array", "maxItems": 12, "items": #{ "type": "string" } },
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
    p += "  2) nextpas.core 是多人共享仓，禁止反哺——本方向必须只用既有 core API（IntToStr/StringToUTF8Bytes/JsonBuilder/FloatToStrF 等），零 worktree；";
    p += "  3) TDD 纪律：每个断言必须给出精确预期值（数字/字符串），且与真实代码（MessageBlockCount/树节点块区间）核对过，不得照抄既有测试里的错误值；";
    p += "  4) 只改 tui 模块内部（tree.pas/session.pas 渲染接入/门测/TREE.md），不做跨模块摊饼。";
    p;
}

phase("基线");
let bp = "";
bp += "你是 code888（" + REF_CODEBASE + "，Pascal/FPC 旗舰 TUI AI 编码代理）的基线勘察员。";
bp += "用只读工具（read_file/grep/list_dir）真实读取，输出紧凑基线事实供后续设计/评审复用。禁止凭记忆。";
bp += "必须读：";
bp += "  1) docs/tui/CLOSEOUT-M13.md §3（方向三 子树统计：3.1 三仓对照 / 3.2 设计要点 / 3.3 门测计划 / 3.4 评审结论 8 issues / 3.5 作者建议）；";
bp += "  2) src/code888.tui.tree.pas：TResponseNode 字段（约 L28-36）、Summary（约 L345-384，现 3 遍扫描：SubtreeOf + LSubtreeTokenSum + LSubtreeFailed）、";
bp += "     LSubtreeTokenSum/LSubtreeFailed 实现、FirstLine 派生与截断（约 L165-176）、节点 BlockFirst/BlockLast 赋值（零块节点倒置场景）；";
bp += "  3) src/code888.tui.scrollback.pas MessageBlockCount（L454-501）——块统计的权威口径；";
bp += "  4) src/code888.tui.session.pas：RenderViewport 折叠摘要调用点（约 L1457）、RenderModal（L1948-1955，LBoxH=LSub+3）与动作栏；";
bp += "  5) src/code888.protocol.pas：TMessage 无时间戳字段（L118-120）、TokensUsed=InputTokens+OutputTokens 总量（L1543）；";
bp += "  6) tests/tui/test_tree.lpr：FullSnap（L79-90）、MsgFinal 无 parts（L29-35）、TestTreeFoldViewport 手造块（约 L222）；";
bp += "  7) docs/tui/TREE.md §3.1（Summary 示例行『· ✗1』）与 §3.3 首行『子树统计』；docs/plans/ROADMAP.md M13 行（S40/S41 已落地）；";
bp += "  8) nextpas/core 的 text.conv（IntToStr/FloatToStrF/FormatFloat）——FormatTokensCompact 的可选实现底座。";
bp += "输出（中文，紧凑，纯事实 + 文件:行引用，不写方案）：树的节点字段/Summary 现状与扫描遍数、MessageBlockCount 口径、";
bp += "零块倒置区间是否真实存在（给出具体节点）、TokensOut 的赋值来源（总量还是输出侧）、TREE.md §3.1 示例行原文、";
bp += "既有门测里与 BlockCount/token 相关的断言现状、任何与子树统计相关的既有半成品或冲突。";
let bres = agent(bp, #{
    label: "baseline",
    capability_mode: "read-only",
});
let baseline_txt = if bres != () && bres.success && bres.output != () {
    bres.output.to_string()
} else {
    ""
};
if baseline_txt.len() > 4000 {
    baseline_txt = baseline_txt.sub_string(0, 4000);
}
log("baseline " + (if bres != () && bres.success { "ok" } else { "failed" }));

phase("设计");
fn build_design_prompt(it, baseline_txt, ref_codebase) {
    let p = "";
    p += "你是 code888（" + ref_codebase + "，Pascal/FPC 旗舰 TUI AI 编码代理）的 S42「子树统计」实施规格设计员。";
    p += "任务：清零 CLOSEOUT-M13.md §3.4 评审问题 #" + it.id + "「" + it.title + "」，产出一条可直接写进实施规格书的定案。";
    p += "先用只读工具读真实代码，禁止凭记忆。必读（问题相关）：" + it.focus + "；";
    p += "另读 docs/tui/CLOSEOUT-M13.md §3.3 门测计划与 §3.5 作者建议、docs/tui/TREE.md §3.1/§3.3、docs/plans/ROADMAP.md M13 行，";
    p += "确保你的定案与 S40/S41 已落地增量不冲突。";
    if baseline_txt != "" {
        p += "基线勘察摘要（仍须以你自己读代码为准）：" + baseline_txt;
    }
    p += "问题原文：" + it.detail;
    p += "作者建议方向：" + it.author + "——可采纳可修正，但必须给出你读过代码后的最终口径。";
    p += "如果本问题与其它问题（BlockCount 口径 1/4、tok 口径 2、断言数值 8）互相牵扯，说明互动并在你的 scope 内统一口径（以你读到的最新代码为准），不越界改其它问题。";
    p += hard_rules("");
    p += "输出（JSON schema 约束）：「issue」= 问题 id+标题；「resolution」= 定案结论（口径/规则，中文，一句话能说清则一句话）；";
    p += "「code_change」= 具体到函数/字段/行的代码改动（含 FormatTokensCompact 进位与大小写规则、BlockCount 计算式、Summary 文案）；";
    p += "「test_change」= 门测改动：文件 + 测试名 + 精确断言（数字/字符串必须与真实代码核对，禁止照抄既有错误值）；";
    p += "「evidence」= 你核实了哪些真实文件:行作为依据（必须具体）。全部中文。";
    p;
}

let jobs = [];
for it in issues {
    jobs.push(#{
        prompt: build_design_prompt(it, baseline_txt, REF_CODEBASE),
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
fn build_verify_prompt(e, baseline_txt) {
    let p = "";
    p += "你是 code888 的对抗评审员（skeptic）。对评审问题 #" + e.id + "「" + e.title + "」的设计定案做对抗验证——默认立场是「这定案站不住」，只有读到真实证据才改判。";
    p += "必须用只读工具读真实代码，禁止凭记忆。设计定案（JSON）：" + json_encode(e.design);
    if baseline_txt != "" {
        p += "基线勘察摘要（仍须以你自己读代码为准）：" + baseline_txt;
    }
    p += "核对点：a) resolution 是否完整回答该问题（口径唯一、无二义）；";
    p += "b) code_change 是否具体到函数/字段/行、是否可执行，是否违反 FPC RTL 禁令或需 core 反哺（本方向必须零反哺）；";
    p += "c) test_change 的断言数值是否与真实代码核对一致（特别核对 MessageBlockCount 口径、FullSnap 各节点块数、token 总量口径、FormatTokensCompact 进位/大小写边界）——";
    p += "   照抄既有错误值或凭空捏造数值 → 直接判不通过；";
    p += "d) 与 CLOSEOUT-M13.md §3.3 门测计划其余断言、TREE.md §3.1 文档是否一致（新 Summary 格式须给出可与文档对账的文案）；";
    p += "e) 边界与失败路径（零块节点倒置区间、空子树、ARoot 越界、999999 进位）是否覆盖。";
    p += "sound=true 仅在你能独立核实定案成立时；缺证据、断言落空、口径仍二义或任一核对点站不住 → sound=false 并给出 issues_remaining。";
    p += "输出（JSON schema 约束）：「sound」= 是否通过；「issues_remaining」= 仍存在的问题清单（每条一句话；无则空数组）；";
    p += "「evidence」= 你核实了哪些真实文件:行（必须具体，不能空泛）。中文。";
    p;
}
let vjobs = [];
for e in designs {
    if e.ok {
        vjobs.push(#{
            prompt: build_verify_prompt(e, baseline_txt),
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
sp += "你是 code888 的 S42「子树统计」实施规格书主编。综合以下 8 项评审问题的设计定案与对抗评审结论，产出一份中文 Markdown 实施规格书（写入 report 字段）。";
sp += "报告结构：";
sp += "  §0 评审问题清零状态表（表格：issue / 定案一句话 / 评审 sound / 残留问题）；";
sp += "  §1 每问题一节：定案结论（resolution）+ 代码改动（code_change）+ 门测改动（test_change）+ 设计员证据 + 评审结论（含 issues_remaining）；";
sp += "    评审未通过（sound=false）的条目保留 issues_remaining 并标注「未清零，实施时须先处理」，不删除；";
sp += "  §2 实施规格书（可直接开工）：数据结构（TSubtreeStats 字段与 BlockCount=子树内非空块数口径）、纯函数（SubtreeStats 单遍聚合收敛 Summary 3 遍扫描、";
sp += "    FormatTokensCompact 进位/大小写规则——对齐 codex：≥1000 向上取整进位、统一大写 K/M、999,999 输出 '1000K'）、渲染接入（Summary 增强 + AMaxWidth 预算、";
sp += "    RenderModal 脚注行『N 响应 · K 工具（F 失败）· M tok · B 块』+ LBoxH := LSub + 4）、边界（零块倒置区间/空子树/ARoot 越界）；";
sp += "  §3 精确门测断言清单（文件 + 测试名 + 断言值，逐条列出，禁止含糊）；";
sp += "  §4 文档同步：TREE.md §3.1 示例行原文→新文对照（含『· ✗1』→新 Summary 格式）、§3.3 首行划除、ROADMAP M13 追加 S42 行要点；";
sp += "  §5 提交计划（feat(tui) 源码/门测、docs(tui) 文档，信息写清改了什么为什么）；";
sp += "  §6 评审声称规范：只能写『dispatch/键盘映射/scrollback 核心不动；渲染路径按需扩展』，禁止『零改动/零渲染改动』字样；";
sp += "    token 口径只能写『token 总量』，禁止『输出 token』字样；grok 借用手法只能写『紧凑折叠头/摘要』，禁止『右对齐』字样。";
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
sp += "输出（JSON schema 约束）：「report」= 完整 Markdown 规格书正文；「order」= 实现步骤顺序（数组，每步一句话，≤12）；";
sp += "「summary」= 一句话总评（含 8 项清零状态）。中文。";
let sres = agent(sp, #{
    label: "synthesize",
    capability_mode: "read-only",
    output_schema: spec_schema,
});
if sres == () || !sres.success || sres.output == () || sres.output.report == () || sres.output.report == "" {
    let fallback = "## S42 子树统计实施规格书（降级报告）\n\n综合 agent 失败。各评审问题状态：\n";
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
    let fp = write_scratch_file("subtree-stats-spec.md", fallback);
    log("report saved: " + fp);
    complete(#{
        "path": fp,
        "report": fallback,
        "order": [],
        "summary": "综合 agent 失败，降级输出问题状态表；8 项清零需重跑综合",
    });
}
let report_txt = sres.output.report;
let fp = write_scratch_file("subtree-stats-spec.md", report_txt);
log("report saved: " + fp);
complete(#{
    "path": fp,
    "report": report_txt,
    "order": sres.output.order,
    "summary": sres.output.summary,
});
