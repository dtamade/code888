// code888s-perfection.rhai — code888s 旗舰精修：模块化/性能/高级感/复用度/稳定性/完整性 六维闭环
// 派生自 full-delivery，满足 code888s 前缀命名约束，聚焦剩余抛光：主题矩阵 K172、文档同步、门禁全绿（stable 基线）
let meta = #{
    name: "code888s-perfection",
    description: "code888s 旗舰精修：六维审计→高质量实施→全链验证→验收（主题/文档/门禁一次性闭环，code888s 前缀）",
    when_to_use: "需要以 code888s 前缀一次性高质量交付剩余抛光（主题校验/文档一致性/门禁）时",
    phases: [
        #{ title: "规划", detail: "三维审计+架构师定实施方案" },
        #{ title: "实施", detail: "并行落地（主题/文档/工程）高质量实现" },
        #{ title: "验证", detail: "全链门禁：test/bench/docs-check/check-modules（stable 基线）" },
        #{ title: "验收", detail: "综合报告+提交清单+风险标注" },
    ],
};

const ROOT = "/home/dtamade/projects/code888";

let plan_schema = #{
    "type": "object",
    "required": ["summary", "tasks", "risks"],
    "properties": #{
        "summary": #{ "type": "string" },
        "tasks": #{ "type": "array", "maxItems": 16, "items": #{ "type": "string" } },
        "risks": #{ "type": "array", "maxItems": 8, "items": #{ "type": "string" } }
    }
};

let impl_schema = #{
    "type": "object",
    "required": ["done", "evidence", "files"],
    "properties": #{
        "done": #{ "type": "boolean" },
        "evidence": #{ "type": "string" },
        "files": #{ "type": "array", "maxItems": 16, "items": #{ "type": "string" } }
    }
};

let verify_schema = #{
    "type": "object",
    "required": ["passed", "evidence", "failures"],
    "properties": #{
        "passed": #{ "type": "boolean" },
        "evidence": #{ "type": "string" },
        "failures": #{ "type": "array", "maxItems": 8, "items": #{ "type": "string" } }
    }
};

let report_schema = #{
    "type": "object",
    "required": ["report", "order", "summary"],
    "properties": #{
        "report": #{ "type": "string" },
        "order": #{ "type": "array", "maxItems": 14, "items": #{ "type": "string" } },
        "summary": #{ "type": "string" }
    }
};

phase("规划");

let audit_jobs = [];
audit_jobs.push(#{
    prompt: "你是 code888 主题审计员。只读侦察（read_file/grep/list_dir）以下文件：src/code888.tui.theme.pas、tests/tui/test_tui_theme.lpr、Makefile 的 test-tui 目标、docs/tui/CONTRACT.md。任务：1) 精读 ThemeValidate 全部校验项（行号引用），2) 核对 test_tui_theme.lpr 已覆盖的语义对（K151-K172）与未覆盖的矩阵空白，3) 运行 git diff 确认当前脏改动，4) 给出主题实现质量评价。输出紧凑中文事实清单，带文件:行引用，禁止凭记忆。",
    label: "audit:theme",
    capability_mode: "read-only"
});
audit_jobs.push(#{
    prompt: "你是 code888 文档一致性审计员。只读侦察 docs/plans/ROADMAP.md §0/§1.3/§8、docs/handover.md、docs/design-conventions.md §7、src 代码与 Makefile test 目标。任务：1) 核对 ROADMAP §1.3 模块状态与真实实现，2) 核对 §8 修订流水是否覆盖最近 20 笔，3) 核对 handover 是否滞后，4) 检查 docs-check 潜在断链。输出紧凑中文事实清单，带文件:行引用。",
    label: "audit:docs",
    capability_mode: "read-only"
});
audit_jobs.push(#{
    prompt: "你是 code888 工程门禁审计员。只读侦察 Makefile、scripts/check-modules.sh、scripts/bench-check.sh、docs/nextpas-core-bridge.md。任务：1) 确认 make test 全量套件数与 test-tui 26 项是否完整，2) 确认 bench-check 阈值与 PERFORMANCE.md 对应，3) 确认 check-modules 对 FPC RTL 禁止与依赖方向的检查覆盖。输出紧凑中文事实清单，带文件:行引用。",
    label: "audit:gate",
    capability_mode: "read-only"
});
let audit_res = parallel(audit_jobs);
let audit_txt = "";
let ai = 0;
for r in audit_res {
    let ok = r != () && r.success && r.output != () && r.output != "";
    audit_txt += "【审计" + ai.to_string() + "】" + (if ok { r.output.to_string() } else { "(审计失败)" }) + "\n";
    ai += 1;
}
if audit_txt.len() > 10000 { audit_txt = audit_txt.sub_string(0, 10000); }
log("audit done: " + audit_res.len().to_string() + " streams");

let arch_prompt = "";
arch_prompt += "你是 code888 架构师。基于三维审计，产出完整实施方案。";
arch_prompt += "审计摘要（仍须自读文件为准）：" + audit_txt;
arch_prompt += "要求：1) 明确 Done 定义（主题矩阵完整性+文档同步+门禁全绿 stable 基线），2) 列出不超过 12 项实施任务（文件+改动要点+质量门），3) 标注风险，4) 给出验证矩阵（NEXTPAS_CORE=/tmp/core-stable-5f2/core make test / test-tui / bench-check / docs-check / check-modules）。";
arch_prompt += "硬约束：nextpas.core 唯一底座、测试只认 nextpas.core.test/bench、三仓择优有据、FPC RTL 禁止。中文输出，紧凑可执行。";
let arch_res = agent(arch_prompt, #{
    label: "architect:plan",
    capability_mode: "read-only",
    output_schema: plan_schema
});
let plan_ok = arch_res != () && arch_res.success && arch_res.output != () && arch_res.output.summary != () && arch_res.output.tasks != ();
let plan_txt = if plan_ok { arch_res.output.summary + " | tasks=" + arch_res.output.tasks.len().to_string() } else { "plan failed" };
log("plan: " + plan_txt);
if !plan_ok {
    arch_res = #{
        success: true,
        output: #{
            summary: "降级方案：基于审计直接实施剩余抛光+门禁验证",
            tasks: ["收口主题矩阵并补测试", "同步 ROADMAP §8 与 handover", "全量门禁回归 stable 基线"],
            risks: ["测试 flake 重试", "文档行号漂移"]
        }
    };
}

phase("实施");

let impl_jobs = [];
impl_jobs.push(#{
    prompt: "你是 code888 TUI 主题实现工程师。任务：高质量收口主题矩阵。步骤：1) read_file src/code888.tui.theme.pas 与 tests/tui/test_tui_theme.lpr 确认当前 ThemeValidate 校验，2) 若测试未通过则用 run_terminal_command 执行 NEXTPAS_CORE=/tmp/core-stable-5f2/core make test-tui 定位失败并修复，3) 检查 warn 序列是否形成递增语义阶梯，若缺口则补齐但每项必须有独立测试，4) 确保所有主题在 Validate 下全 pass。只改 theme 相关两文件，禁止动 core。完成后输出 done/evidence/files。",
    label: "impl:theme",
    capability_mode: "read-write",
    output_schema: impl_schema
});
impl_jobs.push(#{
    prompt: "你是 code888 文档同步工程师。任务：同步文档与实现。步骤：1) read_file docs/plans/ROADMAP.md §8 与 git log --oneline -20 核对是否已登记，若缺则按既有行式补登记，2) read_file docs/handover.md 若滞后则更新与 ROADMAP §1.3 对齐，3) run_terminal_command 执行 make docs-check 若有断链则修复，4) 确保改动最小。只改 docs/plans/ROADMAP.md 与 docs/handover.md。完成后输出 done/evidence/files。",
    label: "impl:docs",
    capability_mode: "read-write",
    output_schema: impl_schema
});
impl_jobs.push(#{
    prompt: "你是 code888 工程纪律工程师。任务：工程面加固。步骤：1) run_terminal_command 执行 scripts/check-modules.sh 确认无 FPC RTL 违规，2) 检查 Makefile test-tui 目标与 docs/tui/tests/focused-gate.md 对齐，3) 确保 .grok/workflows/code888s-perfection.rhai 通过 validate_only 校验。只做最小改动。完成后输出 done/evidence/files。",
    label: "impl:gate",
    capability_mode: "read-write",
    output_schema: impl_schema
});
let impl_res = parallel(impl_jobs);
let impl_ok_cnt = 0;
let impl_files = "";
for r in impl_res {
    if r != () && r.success && r.output != () && r.output.done == true {
        impl_ok_cnt += 1;
        if r.output.files != () {
            for f in r.output.files { impl_files += f + " "; }
        }
    }
}
log("impl done: " + impl_ok_cnt.to_string() + "/" + impl_res.len().to_string() + " | files: " + impl_files);

phase("验证");

let verify_jobs = [];
verify_jobs.push(#{
    prompt: "你是 code888 验证员（test 全量 stable 基线）。执行 run_terminal_command: NEXTPAS_CORE=/tmp/core-stable-5f2/core make test 并解析输出。要求 33 套件全 PASS。输出 passed/evidence/failures。",
    label: "verify:test",
    capability_mode: "execute",
    output_schema: verify_schema
});
verify_jobs.push(#{
    prompt: "你是 code888 验证员（bench/docs/modules）。顺序执行：run_terminal_command NEXTPAS_CORE=/tmp/core-stable-5f2/core make bench-check、make docs-check、make check-modules。解析是否 PASS。输出 passed/evidence/failures。",
    label: "verify:bench-docs",
    capability_mode: "execute",
    output_schema: verify_schema
});
verify_jobs.push(#{
    prompt: "你是 code888 验证员（theme 单测深度）。执行 run_terminal_command: NEXTPAS_CORE=/tmp/core-stable-5f2/core make test-tui 并抓取 test_tui_theme 输出，确认语义对均独立用例且全绿；同时 git status --short 确认无意外脏改动。输出 passed/evidence/failures。",
    label: "verify:theme",
    capability_mode: "execute",
    output_schema: verify_schema
});
let verify_res = parallel(verify_jobs);
let verify_pass = 0;
let verify_txt = "";
for r in verify_res {
    if r == () || !r.success || r.output == () {
        verify_txt += "verify slot failed (no output)\n";
        continue;
    }
    if type_of(r.output) == "string" {
        verify_txt += "FAIL: " + r.output + "\n";
        continue;
    }
    let is_pass = r.output.passed == true;
    let ev = if r.output.evidence != () { r.output.evidence.to_string() } else { r.output.to_string() };
    let fails = r.output.failures;
    if is_pass {
        verify_pass += 1;
        verify_txt += ev + "\n";
    } else {
        if fails != () {
            if type_of(fails) == "array" {
                for f in fails { verify_txt += "FAIL: " + f.to_string() + "\n"; }
            } else {
                verify_txt += "FAIL: " + fails.to_string() + "\n";
            }
        } else {
            verify_txt += "FAIL: " + ev + "\n";
        }
    }
}
log("verify: " + verify_pass.to_string() + "/" + verify_res.len().to_string() + " passed");
if verify_txt.len() > 8000 { verify_txt = verify_txt.sub_string(0, 8000); }

phase("验收");

let synth_prompt = "";
synth_prompt += "你是 code888 交付主编。基于规划/实施/验证结果，产出中文 Markdown 验收报告。";
synth_prompt += "规划：" + json_encode(arch_res.output) + "；";
synth_prompt += "实施文件：" + impl_files + "；";
synth_prompt += "验证摘要：" + verify_txt + "；";
synth_prompt += "要求报告含：§0 交付总览（Done 是否达成、门禁矩阵 stable 基线）、§1 实施清单（逐文件改动+质量门）、§2 验证证据、§3 三仓对照、§4 风险与回退、§5 提交清单、§6 后续建议。中文，紧凑可提交。";
synth_prompt += "审计摘要（备查）：" + audit_txt;
let synth_res = agent(synth_prompt, #{
    label: "synthesize:report",
    capability_mode: "read-only",
    output_schema: report_schema
});
if synth_res == () || !synth_res.success || synth_res.output == () || synth_res.output.report == () || synth_res.output.report == "" {
    let fallback = "## code888s 完整交付报告（降级）\n\n规划：" + (if plan_ok { arch_res.output.summary } else { "降级" }) + "\n实施文件：" + impl_files + "\n验证：" + verify_txt + "\n";
    let fp = write_scratch_file("code888s-perfection-report.md", fallback);
    log("report saved: " + fp);
    complete(#{
        path: fp,
        report: fallback,
        order: [],
        summary: "降级报告：综合失败但保留证据"
    });
}
let report_txt = synth_res.output.report;
let fp = write_scratch_file("code888s-perfection-report.md", report_txt);
log("report saved: " + fp);
complete(#{
    path: fp,
    report: report_txt,
    order: synth_res.output.order,
    summary: synth_res.output.summary
});
