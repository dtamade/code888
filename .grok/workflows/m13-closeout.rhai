// m13-closeout.rhai — M13/tui 收口：TREE §3.3 剩余方向的三仓对照设计 + 对抗验证 + 落地排序。
// 只读工作流：基线勘察 → 每方向一名设计师（强制三仓对照 codex/opencode/grok-build）→
// 每方向一名对抗评审（读真实代码证伪）→ 综合报告（含落地顺序）。
// 产出一份 Markdown 收口报告（scratch/m13-closeout.md），不直接改仓库；实际实施另行执行。
let meta = #{
    name: "m13-closeout",
    description: "M13/tui 收口：对 TREE §3.3 剩余方向（默认：折叠持久化/子树搜索/子树统计）做三仓对照设计、对抗验证，产出含落地顺序的收口报告",
    when_to_use: "要给 M13 tui 模块收口、对剩余方向做设计评审并排落地顺序时。默认三个模块内方向，可用 args.directions 扩展（如对话对比/会话分叉）",
    phases: [
        #{ title: "基线", detail: "一名基线员读现状（TREE/ROADMAP/相关模块/持久化基座）" },
        #{ title: "设计", detail: "每方向一名设计师（三仓对照 codex/opencode/grok-build）" },
        #{ title: "验证", detail: "每方向一名对抗评审（读真实代码证伪）" },
        #{ title: "综合", detail: "综合报告 + 落地顺序" },
    ],
};

const DEFAULT_DIRS = ["折叠持久化", "子树搜索", "子树统计"];
const REF_CODEBASE = "/home/dtamade/projects/code888";
const REFS = "/home/dtamade/projects/codex、/home/dtamade/projects/opencode、/home/dtamade/projects/grok-build";

let design_schema = #{
    "type": "object",
    "required": ["direction", "adopt", "reject", "proposal", "tests", "files"],
    "properties": #{
        "direction": #{ "type": "string" },
        "adopt": #{ "type": "string" },
        "reject": #{ "type": "string" },
        "proposal": #{ "type": "string" },
        "tests": #{ "type": "string" },
        "files": #{ "type": "array", "maxItems": 12, "items": #{ "type": "string" } },
    },
};
let verdict_schema = #{
    "type": "object",
    "required": ["sound", "issues", "evidence"],
    "properties": #{
        "sound": #{ "type": "boolean" },
        "issues": #{ "type": "array", "maxItems": 8, "items": #{ "type": "string" } },
        "evidence": #{ "type": "string" },
    },
};
let report_schema = #{
    "type": "object",
    "required": ["report", "order", "summary"],
    "properties": #{
        "report": #{ "type": "string" },
        "order": #{ "type": "array", "maxItems": 10, "items": #{ "type": "string" } },
        "summary": #{ "type": "string" },
    },
};

// 先守卫 args 本身（unit 上取属性是运行时报错），再过滤非字符串条目
let raw = if args == () { () } else { args };
let dirs = DEFAULT_DIRS;
if raw != () && raw.directions != () && type_of(raw.directions) == "array" && raw.directions.len() > 0 {
    let f = [];
    for x in raw.directions {
        if type_of(x) == "string" { f.push(x); }
    }
    if f.len() > 0 { dirs = f; }
}

phase("基线");
let bp = "";
bp += "你是 code888（Pascal/FPC 旗舰 TUI AI 编码代理，仓库 " + REF_CODEBASE + "）的基线勘察员。";
bp += "用只读工具（read_file/grep/list_dir）真实读取，输出一份紧凑的基线事实，供后续设计评审复用。禁止凭记忆。";
bp += "必须读：";
bp += "  1) docs/tui/TREE.md §3.3（可挖掘方向清单，含依赖列）与 §3.1-§3.2（树/滚动/模态现状）；";
bp += "  2) docs/plans/ROADMAP.md M13 行（已落地 S1-S40 增量，避免设计撞车）；";
bp += "  3) docs/design-conventions.md §0.3（三仓对照纪律）与 §7（CONTRACT/不变量纪律）、docs/nextpas-core-bridge.md（实现底座约束）；";
bp += "  4) src/ 下 code888.tui.tree.pas、code888.tui.scrollback.pas、code888.tui.session.pas 的实现要点（树构建/折叠/模态/S39 导航），";
bp += "     以及 config/io 相关模块是否存在持久化基座（折叠持久化依赖 config/io）。";
bp += "输出（中文，紧凑，纯事实 + 引用文件路径，不写方案）：当前树的构建/折叠/模态 API 清单、";
bp += "每个剩余方向对应的依赖模块现状、config/io 持久化基座现状、任何与剩余方向相关的既有半成品或冲突。";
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
let jobs = [];
for d in dirs {
    let p = "";
    p += "你是 code888（" + REF_CODEBASE + "）的 M13 设计评审员。对 TREE §3.3 方向「" + d + "」做三仓对照设计，产出可直接进入实现的方案。";
    p += "先用只读工具真实读取，禁止凭记忆：";
    p += "  1) docs/tui/TREE.md §3.3「" + d + "」行及其依赖列；";
    p += "  2) docs/plans/ROADMAP.md M13 行（既有 S1-S40，避免重复/冲突）；";
    p += "  3) src/ 下与「" + d + "」及依赖相关的模块源码（树：code888.tui.tree.pas；滚动：code888.tui.scrollback.pas；";
    p += "     会话/模态：code888.tui.session.pas；折叠持久化还需看 config/io 持久化基座与 code888.tui.launch/loop 装配点）；";
    p += "  4) 三仓对照（强制纪律 design-conventions §0.3）：在 " + REFS + " 三个仓库里各找到与「" + d + "」最接近的";
    p += "     既有机制（持久化/搜索/统计/树状 UI 状态），读源码后写清借鉴/拒绝/理由——不能只有「参考」没有取舍。";
    if baseline_txt != "" {
        p += "基线勘察摘要（仍需以你自己读代码为准）：" + baseline_txt;
    }
    p += "硬约束（违反即不合格）：";
    p += "  1) 应用代码禁止 uses FPC RTL（Classes/SysUtils/System.*），只能 uses nextpas.core.* facade；";
    p += "  2) nextpas.core 是多人共享仓——若方案需 core 反哺（如新增持久化/输入原语），必须单独注明「需 worktree 反哺 core」，默认优先用既有 core API 完成；";
    p += "  3) 遵循模块 CONTRACT 与 TDD（nextpas.core.test 门测），tests/<module> 必须给出具体测试计划（测试文件 + 断言要点）；";
    p += "  4) 只改 tui 模块内部（M13 收口），不做跨模块摊饼。";
    p += "输出（JSON schema 约束）：「direction」= 本方向名；「adopt」= 从三仓借鉴什么（写明从哪个仓、哪个机制）；";
    p += "「reject」= 明确拒绝什么及理由；「proposal」= 设计要点 + 实现步骤（含数据流/状态归属/渲染接入）；";
    p += "「tests」= 门测计划（文件 + 断言）；「files」= 拟新增/修改文件（相对仓库根路径）。全部中文。";
    jobs.push(#{
        prompt: p,
        label: "design:" + d,
        capability_mode: "read-only",
        output_schema: design_schema,
    });
}
let dres = parallel(jobs);

let designs = [];
let i = 0;
for d in dirs {
    let r = dres[i];
    if r != () && r.success && r.output != () && r.output.direction != () && r.output.proposal != () {
        designs.push(#{
            direction: d,
            ok: true,
            design: r.output,
        });
    } else {
        designs.push(#{
            direction: d,
            ok: false,
        });
        log("design failed: " + d);
    }
    i += 1;
}
log("designs done: " + (designs.len()).to_string() + "/" + (dirs.len()).to_string());

phase("验证");
let vjobs = [];
for e in designs {
    if e.ok {
        let p = "";
        p += "你是 code888 的对抗评审员（skeptic）。对方向「" + e.direction + "」的设计方案做对抗验证——你的默认立场是「这个方案站不住」，只有读到真实证据才改判。";
        p += "必须用只读工具读真实代码验证，禁止凭记忆：";
        p += "  1) 设计方案（JSON）：" + json_encode(e.design);
        p += "  2) 核对点：a) 三仓对照的借鉴/拒绝是否属实（去 " + REFS + " 相应路径找证据，写清你读了哪个文件哪段）；";
        p += "     b) 是否违反 FPC RTL 禁令或绕过 nextpas.core（读 src/ 与 core 源码核实）；";
        p += "     c) 测试计划是否具体到文件 + 断言（tests/ 下有没有对应门测文件、断言是否可执行）；";
        p += "     d) 实现步骤与 M13 既有增量（S22 树 / S38-S40 键位）是否冲突；";
        p += "     e) 边界与失败路径（空树/单根/重启丢失/IO 失败）是否覆盖。";
        p += "  3) sound=true 仅在你能独立核实设计成立时；缺证据、断言落空或任一核对点站不住 → sound=false。";
        p += "输出（JSON schema 约束）：「sound」= 是否通过；「issues」= 问题清单（每条一句话、指向具体文件/逻辑）；";
        p += "「evidence」= 你核实了哪些真实文件/代码作为依据（必须具体，不能空泛）。中文。";
        vjobs.push(#{
            prompt: p,
            label: "verify:" + e.direction,
            capability_mode: "read-only",
            output_schema: verdict_schema,
        });
    }
}
let vres = if vjobs.len() > 0 { parallel(vjobs) } else { [] };

// pairs：方向 → 设计（或失败标记）→ 评审结论（或失败标记）；评审下标只对设计成功的条目递增
let pairs = [];
let j = 0;
for e in designs {
    let entry = #{
        direction: e.direction,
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
                    issues: v.output.issues,
                    evidence: v.output.evidence,
                };
            } else {
                entry.verdict = #{
                    sound: false,
                    issues: ["评审 agent 失败，按未通过处理"],
                    evidence: "",
                };
            }
        } else {
            entry.verdict = #{
                sound: false,
                issues: ["评审结果缺失"],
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
sp += "你是 code888 的 M13 收口主编。综合以下每个方向的设计方案与对抗评审结论，产出一份中文 Markdown 收口报告（写入 report 字段），";
sp += "并给出落地顺序（order 数组，按 依赖少 → 收益高 → 门测易绿 → 不反哺 core 优先 排序）。";
sp += "报告结构：每个方向一节，含——三仓对照结论（借鉴/拒绝/理由摘要）、设计要点、门测计划、评审结论（通过/未通过 + issues）、作者建议。";
sp += "未通过评审的设计（sound=false）保留其 issues，标注「暂缓：需先解决评审问题」，不删除。";
sp += "末尾附「下一步」小节：建议按 order 顺序逐方向实施（每方向一个增量，TDD 红→绿，全量 make test + smoke-tui 回归后提交，按项目提交惯例 feat(tui)/docs(tui)）。";
sp += "数据：";
for x in pairs {
    sp += "—— 方向 " + x.direction + "（" + (if x.ok { "设计成功" } else { "设计 agent 失败" }) + "）——";
    if x.ok {
        sp += "设计：" + json_encode(x.design);
        if x.verdict != () {
            sp += "评审：" + json_encode(x.verdict);
        }
    }
}
sp += "输出（JSON schema 约束）：「report」= 完整 Markdown 报告正文；「order」= 落地顺序（方向名数组，≤10）；「summary」= 一句话总评。中文。";
let sres = agent(sp, #{
    label: "synthesize",
    capability_mode: "read-only",
    output_schema: report_schema,
});
if sres == () || !sres.success || sres.output == () || sres.output.report == () || sres.output.report == "" {
    // 综合 agent 失败：降级为手工拼装报告，不让整次运行失败
    let fallback = "## M13 收口（降级报告）\n\n综合 agent 失败。各方向评审结论：\n";
    for x in pairs {
        fallback += "- " + x.direction + "：";
        if x.ok && x.verdict != () {
            fallback += "sound=" + (if x.verdict.sound { "true" } else { "false" });
        } else {
            fallback += "设计/评审未完成";
        }
        fallback += "\n";
    }
    let fp = write_scratch_file("m13-closeout.md", fallback);
    log("report saved: " + fp);
    complete(#{ "path": fp, "report": fallback, "order": [], "summary": "综合 agent 失败，降级输出" });
}
let report_txt = sres.output.report;
let fp = write_scratch_file("m13-closeout.md", report_txt);
log("report saved: " + fp);
complete(#{ "path": fp, "report": report_txt, "order": sres.output.order, "summary": sres.output.summary });
