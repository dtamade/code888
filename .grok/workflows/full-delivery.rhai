// full-delivery.rhai — code888 完整交付工作流：规划→实施→验证→验收
// 背景：用户要求“以上所有做成 workflow 一次性完整处理好，注意实现质量，完整规划 完整实施 完整验证 完整验收”。
// 范围：基于当前站位（M1-M13 DONE，33套件基准）收敛剩余抛光：
//   - TUI 主题语义区分度 K172 及其矩阵完整性校验
//   - 文档/ROADMAP/handover 与实现一致性
//   - 门禁全链（make test / bench-check / docs-check / check-modules / smoke-tui）可重复验证
// 质量约束：nextpas.core 唯一底座（禁 FPC RTL）、三仓择优有据、按模块纪律、测试只认 nextpas.core.test/bench
let meta = #{
    name: "full-delivery",
    description: "code888 完整交付：审计规划→高质量实施→全链验证→验收报告（主题/文档/门禁一次性闭环）",
    when_to_use: "需要把当前剩余抛光（主题校验/文档一致性/门禁）一次性高质量交付时；产出实施报告与验收清单",
    phases: [
        #{ title: "规划", detail: "三维审计+架构师定实施方案" },
        #{ title: "实施", detail: "并行落地（主题/文档/工程）高质量实现" },
        #{ title: "验证", detail: "全链门禁：test/bench/docs-check/check-modules/smoke" },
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

// 规划阶段：3 个只读审计并发 + 1 个架构师综合
let audit_jobs = [];
audit_jobs.push(#{
    prompt: "你是 code888 主题审计员。只读侦察（read_file/grep/list_dir）以下文件：src/code888.tui.theme.pas、tests/tui/test_tui_theme.lpr、Makefile 的 test-tui 目标、docs/tui/CONTRACT.md。任务：1) 精读 ThemeValidate 全部校验项（行号引用），2) 核对 test_tui_theme.lpr 已覆盖的语义对（K151-K172）与未覆盖的矩阵空白，3) 运行 git diff 确认当前脏改动（K172 info vs warn），4) 给出主题实现质量评价（WCAG 阈值合理性、对比度数值的三仓依据、测试命名一致性）。输出紧凑中文事实清单，带文件:行引用，禁止凭记忆。",
    label: "audit:theme",
    capability_mode: "read-only"
});
audit_jobs.push(#{
    prompt: "你是 code888 文档一致性审计员。只读侦察 docs/plans/ROADMAP.md §0/§1.3/§8、docs/handover.md、docs/design-conventions.md §7、src 代码与 Makefile test 目标。任务：1) 核对 ROADMAP §1.3 模块状态与真实实现（M13 DONE 声明是否与代码一致），2) 核对 §8 修订流水是否覆盖最近 20 笔 theme 提交，3) 核对 handover 是否滞后，4) 检查 docs-check 潜在断链风险（grep 相对链接）。输出紧凑中文事实清单，带文件:行引用。",
    label: "audit:docs",
    capability_mode: "read-only"
});
audit_jobs.push(#{
    prompt: "你是 code888 工程门禁审计员。只读侦察 Makefile、scripts/check-modules.sh、scripts/bench-check.sh、docs/nextpas-core-bridge.md。任务：1) 确认 make test 全量套件数与 test-tui 列出的 20 个二进制是否完整，2) 确认 bench-check 阈值与 PERFORMANCE.md 的对应关系，3) 确认 check-modules 对 FPC RTL 禁止与依赖方向的检查覆盖，4) 给出当前工程纪律风险清单。输出紧凑中文事实清单，带文件:行引用。",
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
arch_prompt += "你是 code888 架构师。基于三维审计，产出完整实施方案（高质量标准）。";
arch_prompt += "审计摘要（仍须自读文件为准）：" + audit_txt;
arch_prompt += "要求：1) 明确本次交付的 Done 定义（主题矩阵完整性+文档同步+门禁全绿），2) 列出不超过 12 项实施任务（每项含文件+改动要点+质量门），3) 标注风险（回退策略、并发写冲突、测试 flake 处理），4) 给出验证矩阵（make test / make test-tui / make bench-check / make docs-check / make check-modules / smoke 抽样）。";
arch_prompt += "硬约束：nextpas.core 唯一底座、测试只认 nextpas.core.test/bench、三仓择优有据、按模块纪律一次一模块、FPC RTL 禁止。中文输出，紧凑但可执行。";
let arch_res = agent(arch_prompt, #{
    label: "architect:plan",
    capability_mode: "read-only",
    output_schema: plan_schema
});
let plan_ok = arch_res != () && arch_res.success && arch_res.output != () && arch_res.output.summary != () && arch_res.output.tasks != ();
let plan_txt = if plan_ok { arch_res.output.summary + " | tasks=" + arch_res.output.tasks.len().to_string() } else { "plan failed" };
log("plan: " + plan_txt);
if !plan_ok {
    // 降级：用审计原文作为 plan
    arch_res = #{
        success: true,
        output: #{
            summary: "降级方案：基于审计直接实施 K172 收口+门禁验证",
            tasks: ["收口 K172 info vs warn 校验并补测试", "同步 ROADMAP §8 与 handover", "全量门禁回归"],
            risks: ["测试 flake 重试", "文档行号漂移"]
        }
    };
}

phase("实施");

// 实施阶段：并行落地（读写/执行能力）
let impl_jobs = [];
impl_jobs.push(#{
    prompt: "你是 code888 TUI 主题实现工程师。任务：高质量收口 K172（Info vs Warn 区分校验）并做矩阵完整性加固。步骤：1) read_file src/code888.tui.theme.pas 与 tests/tui/test_tui_theme.lpr 确认当前 K172 脏改动已在 ThemeValidate 加 ContrastRatio(Info,Warn)<1.16 校验且测试 TestThemeValidateInfoVsWarn 已注册，2) 若测试未通过则用 run_terminal_command 执行 make test-tui 定位失败并修复（保持阈值与既有风格一致），3) 检查 ThemeValidate 中 warn vs err(1.32)/ok vs warn(1.02)/primary vs ok(1.02) 等序列是否形成递增语义阶梯，若缺口则补齐但每项必须有独立测试用例，4) 确保所有主题五套 hue 在 Validate 下全 pass（跑 test_tui_theme 单测）。只改 theme 相关两文件，禁止动 core。完成后输出 done/evidence/files。",
    label: "impl:theme",
    capability_mode: "read-write",
    output_schema: impl_schema
});
impl_jobs.push(#{
    prompt: "你是 code888 文档同步工程师。任务：同步文档与实现。步骤：1) read_file docs/plans/ROADMAP.md §8 与 git log --oneline -20 核对最近 K151-K172 是否已登记，若缺则按既有行式补登记（日期升序、门测 X→Y、引用 commit），2) read_file docs/handover.md 若滞后则更新『现在在哪/下一刀』与 ROADMAP §1.3 对齐但不复制测试数（指向 ROADMAP §8），3) run_terminal_command 执行 make docs-check 若有断链则修复相对链接，4) 确保 module-registry 与 design-conventions 无需改动则不改。只改 docs/plans/ROADMAP.md 与 docs/handover.md，改动最小且可验证。完成后输出 done/evidence/files。",
    label: "impl:docs",
    capability_mode: "read-write",
    output_schema: impl_schema
});
impl_jobs.push(#{
    prompt: "你是 code888 工程纪律工程师。任务：工程面加固。步骤：1) run_terminal_command 执行 scripts/check-modules.sh 确认无 FPC RTL 违规与依赖倒置，2) 检查 Makefile test-tui 目标已包含 test_foldpersist 等 20 项且与 docs/tui/tests/focused-gate.md 对齐，3) 若发现缺失则补齐但保持编译选项与既有一致，4) 确保 .grok/workflows/full-delivery.rhai 本身通过 validate_only 校验（meta 纯字面量、phases 与 phase() 对齐）。只做最小改动，改前 read_file 核实。完成后输出 done/evidence/files。",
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

// 验证阶段：全链门禁并行（执行能力）
let verify_jobs = [];
verify_jobs.push(#{
    prompt: "你是 code888 验证员（test 全量）。执行 run_terminal_command: make test (或分步 make test-protocol test-session test-provider test-permission test-git test-workspace test-worktree test-tools test-hooks test-config test-tui test-server test-phase1) 并解析输出。要求：33 套件全 PASS，无 FAILED；若有失败则精确定位套件/用例/行号并给出失败证据。输出 passed 布尔、evidence（关键 log 摘要）、failures 数组。",
    label: "verify:test",
    capability_mode: "execute",
    output_schema: verify_schema
});
verify_jobs.push(#{
    prompt: "你是 code888 验证员（bench/docs/modules）。顺序执行：run_terminal_command make bench-check、make docs-check、make check-modules。解析每条输出是否 PASS/OK。bench-check 要确认 tui 9 项与 phase1 3 项阈值全过；docs-check 要 all relative links OK；check-modules 要无违规。输出 passed/evidence/failures。",
    label: "verify:bench-docs",
    capability_mode: "execute",
    output_schema: verify_schema
});
verify_jobs.push(#{
    prompt: "你是 code888 验证员（theme 单测深度）。执行 run_terminal_command: make test-tui 并抓取 test_tui_theme 输出，确认 K151-K172 每个语义对（keyword/comment/string/number/type/operator/text/primary/ok/warn/err/info 互斥）均独立用例且全绿；同时执行 run_terminal_command: git status --short 确认除预期交付文件外无意外脏改动。输出 passed/evidence/failures。",
    label: "verify:theme",
    capability_mode: "execute",
    output_schema: verify_schema
});
let verify_res = parallel(verify_jobs);
let verify_pass = 0;
let verify_txt = "";
for r in verify_res {
    if r != () && r.success && r.output != () && r.output.passed == true {
        verify_pass += 1;
        verify_txt += r.output.evidence + "\n";
    } else {
        if r != () && r.output != () && r.output.failures != () {
            for f in r.output.failures { verify_txt += "FAIL: " + f + "\n"; }
        } else {
            verify_txt += "verify slot failed\n";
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
synth_prompt += "要求报告含：§0 交付总览（Done 定义是否达成、门禁矩阵）、§1 实施清单（逐文件改动+行号+质量门）、§2 验证证据（test/bench/docs-check/check-modules 关键输出与阈值）、§3 三仓对照与设计取舍（若涉及）、§4 风险与回退、§5 提交清单（feat/docs 分组+提交信息）、§6 后续建议。中文，紧凑可提交。";
synth_prompt += "审计摘要（备查）：" + audit_txt;
let synth_res = agent(synth_prompt, #{
    label: "synthesize:report",
    capability_mode: "read-only",
    output_schema: report_schema
});
if synth_res == () || !synth_res.success || synth_res.output == () || synth_res.output.report == () || synth_res.output.report == "" {
    let fallback = "## code888 完整交付报告（降级）\n\n规划：" + (if plan_ok { arch_res.output.summary } else { "降级" }) + "\n实施文件：" + impl_files + "\n验证：" + verify_txt + "\n";
    let fp = write_scratch_file("full-delivery-report.md", fallback);
    log("report saved: " + fp);
    complete(#{
        path: fp,
        report: fallback,
        order: [],
        summary: "降级报告：综合失败但保留证据"
    });
}
let report_txt = synth_res.output.report;
let fp = write_scratch_file("full-delivery-report.md", report_txt);
log("report saved: " + fp);
complete(#{
    path: fp,
    report: report_txt,
    order: synth_res.output.order,
    summary: synth_res.output.summary
});
