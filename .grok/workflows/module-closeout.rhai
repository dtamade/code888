// module-closeout.rhai — 通用「模块收口评审」：对给定方向清单做三仓对照设计 + 对抗评审 + 落地排序。
// 写法吸纳 grok-build 编排工程优点（~/projects/grok-build/crates/codegen）：
//   1) 模板化提示组装：TPL_BASE 公共头（仿 prompt.md）+ 角色块（仿 <role-instructions>），{{占位符}} 填充；
//   2) 声明式角色：重点是角色模板分块，spawn 时按角色拼接（默认只读），输出 schema 独立声明；
//   3) 两阶段校验：进入运行前先做 args/方向清单/引用路径护栏（仿 xai-workflow validate META+RUN）；
//   4) 生命周期显式归集：每方向 entry{ok,design,verdict{sound,issues,evidence}}，失败显式归类；
//   5) 聚焦子代理纪律：公共头写死『只做指派任务、先读真实代码、evidence 必须文件:行』。
// 输出 Markdown 收口报告（scratch/module-closeout.md），不直接改仓库；实际实施另行执行。
let meta = #{
    name: "module-closeout",
    description: "通用模块收口评审：三仓对照设计 + 对抗评审 + 落地排序（模板化/角色声明式）",
    when_to_use: "任一模块收口或新方向设计评审时；args.module=模块名，args.directions=方向清单，args.refs=对照仓（默认三仓）",
    phases: [
        #{ title: "基线", detail: "一名基线员读现状（模块/相关合约/已落地增量）" },
        #{ title: "设计", detail: "每方向一名设计师（三仓对照 codex/opencode/grok-build）" },
        #{ title: "验证", detail: "每方向一名对抗评审（读真实代码证伪，缺证据 fail-closed）" },
        #{ title: "综合", detail: "综合报告 + 落地顺序 + 评审状态表" },
    ],
};

const REF_CODEBASE = "/home/dtamade/projects/code888";
const DEFAULT_DIRS = ["折叠持久化", "子树搜索", "子树统计"];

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

// ── grok-build 式模板（公共头 + 角色块，{{占位符}} 由 fill 填充）────────────────
const TPL_BASE = "你是 code888（{{repo}}，Pascal/FPC 旗舰 TUI AI 编码代理）的聚焦子代理。纪律（GRID）：① 只完成指派任务，不扩大范围；② 先读真实代码后回答，禁止凭记忆；③ 任何结论都标注你实际读过的文件:行作为 evidence；④ 不确定就写『未核实』，不编造。";
const TPL_HARD = "硬约束（违反即不合格）：1) 应用代码禁止 uses FPC RTL（Classes/SysUtils/System.*），只能 uses nextpas.core.* facade；2) nextpas.core 是多人共享仓，禁止直接反哺——方案默认只能用既有 core API，确需反哺必须单独注明『需 worktree 反哺 core』；3) 遵循模块 CONTRACT 与 TDD（nextpas.core.test 门测），tests/ 必须给出测试文件 + 精确断言；4) 只改目标模块内部，不做跨模块摊饼；5) 方案必须读真实代码核实，禁止凭空设计。";
const TPL_BASELINE = TPL_BASE + "\n任务：基线勘察。\n用只读工具（read_file/grep/list_dir）真实读取，输出紧凑基线事实供后续设计/评审复用。\n必读：docs/plans/ROADMAP.md 的「{{module}}」行（已落地增量，避免设计撞车）；模块 CONTRACT（docs/ 下对应契约）；docs/design-conventions.md §0.3（三仓对照纪律）与 §7；docs/nextpas-core-bridge.md（实现底座约束）；src/ 下目标模块源码要点；tests/ 下目标模块门测现状。\n输出（中文，紧凑，纯事实 + 文件:行引用，不写方案）：目标模块现状 API 清单、已落地增量清单、任何与待评审方向相关的既有半成品或冲突。";

// ── 角色块（仿 grok-build <role-instructions>）────────────
const TPL_DESIGN_BODY = "角色：M{{module}} 方向评审设计师。\n任务：对方向「{{dir}}」做三仓对照设计，产出可直接进入实现的方案。\n必须用只读工具真实读取，禁止凭记忆：1) ROADMAP「{{module}}」行与相关契约；2) 目标模块/依赖模块源码；3) 三仓对照（强制纪律 design-conventions §0.3）：在 {{refs}} 三个仓库里各找到与「{{dir}}」最接近的既有机制，读源码后写清借鉴/拒绝/理由——不能只有『参考』没有取舍。\n{{baseline}}（基线条目仍须以你自己读代码为准）\n{{hard}}\n输出（JSON schema 约束）：「direction」= 本方向名；「adopt」= 从哪仓借鉴什么机制；「reject」= 拒绝什么及理由；「proposal」= 设计要点 + 实现步骤（数据流/状态归属/渲染接入）；「tests」= 门测计划（文件 + 断言）；「files」= 拟新增/修改文件（相对仓库根路径）。全部中文。";
const TPL_VERIFY_BODY = "角色：M{{module}} 对抗评审员（skeptic）。\n任务：对方向「{{dir}}」的设计方案做对抗验证——默认立场是「这方案站不住」，只有读到真实证据才改判。\n必须用只读工具读真实代码，禁止凭记忆。设计方案（JSON）：{{design}}\n核对点：a) 三仓对照的借鉴/拒绝是否属实（去 {{refs}} 相应路径找证据，写清文件:段）；b) 是否违反 FPC RTL 禁令或绕过 nextpas.core（读 src/ 与 core 源码核实）；c) 测试计划是否具体到文件+断言、断言是否可执行；d) 实现步骤与已落地增量是否冲突；e) 边界与失败路径（空态/越界/IO 失败/重启）是否覆盖。\n{{baseline}}（基线条目仍须以你自己读代码为准）\n{{hard}}\nsound=true 仅在你能独立核实设计成立时；缺证据、断言落空或任一核对点站不住 → sound=false 并给出 issues。\n输出（JSON schema 约束）：「sound」= 是否通过；「issues」= 问题清单（每条一句话、指向具体文件/逻辑，无则空数组）；「evidence」= 你核实了哪些真实文件:行（必须具体，不能空泛）。中文。";
const TPL_SYNTH_BODY = "角色：M{{module}} 收口主编。\n综合以下每个方向的设计方案与对抗评审结论，产出中文 Markdown 收口报告（report 字段）+ 落地顺序（order 数组，按 依赖少→收益高→门测易绿→不反哺 core 优先 排序）。\n报告结构：每个方向一节——三仓对照结论（借鉴/拒绝/理由摘要）、设计要点、门测计划、评审结论（通过/未通过 + issues）、作者建议。未通过（sound=false）的设计保留 issues 并标注『暂缓：需先解决评审问题』，不删除。\n{{baseline}}（基线条目仍须以你自己读代码为准）\n末尾附『下一步』：按 order 顺序逐方向实施（每方向一个增量，TDD 红→绿，全量 make test + smoke 回归后提交，按项目提交惯例）。\n数据：\n{{pairs}}\n输出（JSON schema 约束）：「report」= 完整 Markdown 报告正文；「order」= 落地顺序（方向名数组 ≤10）；「summary」= 一句话总评。中文。";

// ── Rhai 工具函数（纯，全部参数显式传递——Rhai 函数作用域不含外层常量）─────
fn replace_all(s, find, repl) {
    if type_of(repl) != "string" {
        repl = "";
    }
    let out = "";
    loop {
        let i = s.index_of(find);
        if i < 0 {
            out += s;
            break;
        }
        out += s.sub_string(0, i);
        out += repl;
        s = s.sub_string(i + find.len());
    }
    out
}

fn fill(tpl, params) {
    let out = tpl;
    for kv in params {
        let key = "{{" + kv[0] + "}}";
        out = replace_all(out, key, kv[1]);
    }
    out
}

fn join(list, sep) {
    let out = "";
    let i = 0;
    for x in list {
        if i > 0 {
            out += sep;
        }
        out += x;
        i += 1;
    }
    out
}

fn safe_str(v) {
    if type_of(v) == "string" {
        v
    } else {
        ""
    }
}

// ── 护栏阶段（仿 xai-workflow 两阶段校验：先验 args/范围，不合法不带病跑）──
let raw = if args == () { () } else { args };
let mod_name = if raw != () && raw["module"] != () && type_of(raw["module"]) == "string" {
    raw["module"]
} else {
    ""
};
if mod_name == "" {
    pause("user", "需要 args.module（如 \"M13 tui\"）——本工作流按模块做收口评审。");
}
let dirs = [];
if raw != () && raw.directions != () && type_of(raw.directions) == "array" {
    for x in raw.directions {
        let s = safe_str(x);
        if s != "" {
            dirs.push(s);
        }
    }
}
if dirs.len() == 0 {
    for d in DEFAULT_DIRS {
        dirs.push(d);
    }
    log("directions defaulted to: " + join(dirs, " / "));
} else {
    log("directions: " + join(dirs, " / "));
}
let refs = [];
if raw != () && raw.refs != () && type_of(raw.refs) == "array" {
    for x in raw.refs {
        let s = safe_str(x);
        if s != "" && s.index_of("/") == 0 {
            refs.push(s);   // 只收绝对路径（作用域不变式在脚本层强制）
        }
    }
}
if refs.len() == 0 {
    refs.push("/home/dtamade/projects/codex");
    refs.push("/home/dtamade/projects/opencode");
    refs.push("/home/dtamade/projects/grok-build");
}
let refs_txt = join(refs, "、");

phase("基线");
let bprompt = fill(TPL_BASELINE, [["repo", REF_CODEBASE], ["module", mod_name]]);
let bres = agent(bprompt, #{
    label: "baseline",
    capability_mode: "read-only",
});
let baseline_txt = "";
if bres != () && bres.success && bres.output != () {
    baseline_txt = bres.output.to_string();
    if baseline_txt.len() > 4000 {
        baseline_txt = baseline_txt.sub_string(0, 4000);
    }
}
log("baseline " + (if bres != () && bres.success { "ok" } else { "failed" }));

phase("设计");
fn build_design_prompt(dir, mod_name, repo, refs_txt, baseline_txt, tpl, hard) {
    fill(tpl, [
        ["module", mod_name],
        ["dir", dir],
        ["refs", refs_txt],
        ["baseline", "基线勘察摘要：" + baseline_txt],
        ["hard", hard],
        ["repo", repo],
    ])
}
let jobs = [];
for d in dirs {
    jobs.push(#{
        prompt: build_design_prompt(d, mod_name, REF_CODEBASE, refs_txt, baseline_txt, TPL_DESIGN_BODY, TPL_HARD),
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
    let ok = (r != () && r.success && r.output != () && r.output.proposal != () && r.output.proposal != "");
    designs.push(#{
        dir: d,
        ok: ok,
        design: if ok { r.output } else { () },
    });
    if !ok {
        log("design failed: " + d);
    }
    i += 1;
}
log("designs done: " + (designs.len()).to_string() + "/" + (dirs.len()).to_string());

phase("验证");
fn build_verify_prompt(e, mod_name, repo, refs_txt, baseline_txt, tpl, hard) {
    fill(tpl, [
        ["module", mod_name],
        ["dir", e.dir],
        ["design", json_encode(e.design)],
        ["refs", refs_txt],
        ["baseline", "基线勘察摘要：" + baseline_txt],
        ["hard", hard],
        ["repo", repo],
    ])
}
let vjobs = [];
for e in designs {
    if e.ok {
        vjobs.push(#{
            prompt: build_verify_prompt(e, mod_name, REF_CODEBASE, refs_txt, baseline_txt, TPL_VERIFY_BODY, TPL_HARD),
            label: "verify:" + e.dir,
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
        dir: e.dir,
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
    if x.ok && x.verdict != () && x.verdict.sound {
        sound_cnt += 1;
    }
}
log("verify: " + (sound_cnt).to_string() + "/" + (pairs.len()).to_string() + " sound");

phase("综合");
let sprompt = fill(TPL_SYNTH_BODY, [
    ["module", mod_name],
    ["baseline", "基线勘察摘要：" + baseline_txt],
    ["pairs", json_encode(pairs)],
    ["repo", REF_CODEBASE],
]);
let sres = agent(sprompt, #{
    label: "synthesize",
    capability_mode: "read-only",
    output_schema: report_schema,
});
if sres == () || !sres.success || sres.output == () || sres.output.report == () || sres.output.report == "" {
    let fallback = "## " + mod_name + " 收口（降级报告）\n\n综合 agent 失败。各方向评审结论：\n";
    for x in pairs {
        fallback += "- " + x.dir + "：";
        if x.ok && x.verdict != () {
            fallback += "sound=" + (if x.verdict.sound { "true" } else { "false" });
        } else {
            fallback += "设计/评审未完成";
        }
        fallback += "\n";
    }
    let fp = write_scratch_file("module-closeout.md", fallback);
    log("report saved: " + fp);
    complete(#{
        "path": fp,
        "report": fallback,
        "order": [],
        "summary": "综合 agent 失败，降级输出方向状态表",
    });
}
let report_txt = sres.output.report;
let fp = write_scratch_file("module-closeout.md", report_txt);
log("report saved: " + fp);
complete(#{
    "path": fp,
    "report": report_txt,
    "order": sres.output.order,
    "summary": sres.output.summary,
});