let meta = #{
    name: "tri-repo-compare",
    description: "三仓对照择优：codex/opencode/grok-build 8 主题侦察 → 对照建议 → 对抗验证 → 综合修订规格书（文档 + 代码方向）",
    when_to_use: "用户要求对照三仓设计择优、修订文档与代码方向、超越三家时",
    phases: [
        #{ title: "侦察", detail: "每仓一个 agent 扫 8 主题设计要点" },
        #{ title: "对照", detail: "每主题一个 agent 产出三仓对比 + code888 差距 + 修订建议" },
        #{ title: "验证", detail: "每主题一个 skeptic 对抗验证证据与不变量" },
        #{ title: "综合", detail: "architect 汇总为修订规格书" },
    ],
};

// ---------- schemas ----------

let scan_schema = #{
    "type": "object",
    "required": ["cli", "runtime", "hooks", "tools_permission", "session_resume", "worktree_isolation", "headless_rpc", "config_secrets"],
    "properties": #{
        "cli": #{ "type": "array", "maxItems": 8, "items": #{ "type": "string" } },
        "runtime": #{ "type": "array", "maxItems": 8, "items": #{ "type": "string" } },
        "hooks": #{ "type": "array", "maxItems": 8, "items": #{ "type": "string" } },
        "tools_permission": #{ "type": "array", "maxItems": 8, "items": #{ "type": "string" } },
        "session_resume": #{ "type": "array", "maxItems": 8, "items": #{ "type": "string" } },
        "worktree_isolation": #{ "type": "array", "maxItems": 8, "items": #{ "type": "string" } },
        "headless_rpc": #{ "type": "array", "maxItems": 8, "items": #{ "type": "string" } },
        "config_secrets": #{ "type": "array", "maxItems": 8, "items": #{ "type": "string" } },
    },
};

let compare_schema = #{
    "type": "object",
    "required": ["comparison", "gap", "recommendations", "revisions"],
    "properties": #{
        "comparison": #{ "type": "array", "maxItems": 10, "items": #{ "type": "string" } },
        "gap": #{ "type": "string" },
        "recommendations": #{ "type": "array", "maxItems": 6, "items": #{
            "type": "object", "required": ["adopt", "reject", "reason"],
            "properties": #{
                "adopt": #{ "type": "string" },
                "reject": #{ "type": "string" },
                "reason": #{ "type": "string" },
            },
        }},
        "revisions": #{ "type": "array", "maxItems": 6, "items": #{ "type": "string" } },
    },
};

let verify_schema = #{
    "type": "object",
    "required": ["verdict", "issues"],
    "properties": #{
        "verdict": #{ "type": "string", "enum": ["sound", "unsound", "partial"] },
        "issues": #{ "type": "array", "maxItems": 8, "items": #{ "type": "string" } },
    },
};

let spec_schema = #{
    "type": "object",
    "required": ["summary", "revision_plan"],
    "properties": #{
        "summary": #{ "type": "string" },
        "revision_plan": #{ "type": "array", "items": #{
            "type": "object", "required": ["target", "action", "priority", "basis"],
            "properties": #{
                "target": #{ "type": "string" },
                "action": #{ "type": "string" },
                "priority": #{ "type": "string", "enum": ["P0", "P1", "P2"] },
                "basis": #{ "type": "string" },
            },
        }},
    },
};

// ---------- 主题表（slug 与 phase1 schema 字段一一对应） ----------

let topics = [
    #{ slug: "cli", title: "CLI 面", locus: "M11 cli 深化；code888 落点 docs/cli/（CONTRACT/README/ARCHITECTURE + tests/focused-gate）" },
    #{ slug: "runtime", title: "agent 循环编排", locus: "M8 runtime；code888 落点 docs/runtime/（CONTRACT/README）" },
    #{ slug: "hooks", title: "事件 / hook 系统", locus: "M10 hooks；code888 落点 docs/hooks/（README）" },
    #{ slug: "tools_permission", title: "工具注册 / 权限 / sandbox", locus: "M7 tools + D6/D25；code888 落点 docs/tools/（README）+ design-conventions §7 D6/D25" },
    #{ slug: "session_resume", title: "会话 / 持久化 / resume", locus: "M2 session（D19 冻结）；code888 落点 docs/session/（CONTRACT/README）" },
    #{ slug: "worktree_isolation", title: "多工作区 / 隔离 / worktree", locus: "M5 git Diff/Log（阻塞于 core.git facade）；code888 落点 docs/workspace/git/（README）" },
    #{ slug: "headless_rpc", title: "headless / LSP / server / ACP", locus: "M12 server（D24）；code888 落点 docs/server/（CONTRACT/README + tests/focused-gate）" },
    #{ slug: "config_secrets", title: "配置 / 密钥 / 环境", locus: "M9 config DONE + M3 env；code888 落点 docs/config/（README）+ docs/plans/env-secrets-draft.md" },
];

let topic_names = [
    "CLI 面（旗标/子命令/交互入口）",
    "agent 循环编排（状态机/budget/错误与取消）",
    "事件 / hook 系统（生命周期触发点/插件接线）",
    "工具注册 / 权限分级 / sandbox / 隔离",
    "会话模型 / 持久化 / resume / 归档",
    "多工作区 / 隔离 / worktree",
    "headless / LSP / server / ACP / stdio RPC",
    "配置 / 密钥 / 环境变量 / 多 profile",
];

// ---------- 工具函数 ----------

fn join_list(items) {
    let s = "";
    if type_of(items) == "array" {
        for it in items {
            if it != () && it != "" {
                s += "- ";
                s += it;
                s += "\n";
            }
        }
    }
    s
}

fn topic_items(repo, slug) {
    if repo != () && repo.success && type_of(repo.output) == "map" {
        let v = repo.output[slug];
        if type_of(v) == "array" {
            v
        } else {
            []
        }
    } else {
        []
    }
}

fn slot_text(r) {
    if r != () && r.success {
        "ok"
    } else {
        "failed"
    }
}

// ---------- Phase 1：三仓侦察（并行） ----------

phase("侦察");
let repo_jobs = [
    #{ label: "scan:codex", capability_mode: "read-only", output_schema: scan_schema, prompt: "扫描 ~/projects/codex（对照仓 A，Rust 写的 AI coding agent）。目标：对以下 8 个主题各给出 3-6 条「该仓的真实设计要点」。必须实际用 list_dir / grep / read_file 打开文件取证，禁止凭记忆。入口提示：根 README.md、docs/（含 sandbox.md、config.md、tui-*.md 等）、codex-rs/（rollout/、app-server/、exec-server/、tui/、protocol/src/）、codex-cli/。每条要点格式：「机制/设计名：一句话描述（源文件相对路径）」。8 个主题（输出字段）：cli=CLI 面；runtime=agent 循环编排；hooks=事件/hook 系统；tools_permission=工具/权限/sandbox；session_resume=会话/持久化/resume；worktree_isolation=worktree/多工作区；headless_rpc=LSP/server/ACP；config_secrets=配置/密钥。每个主题至少 3 条；如果该仓某主题确实没有材料，输出一条说明 N/A 及理由，不得编造。" },
    #{ label: "scan:opencode", capability_mode: "read-only", output_schema: scan_schema, prompt: "扫描 ~/projects/opencode（对照仓 B，TypeScript/Bun 写的 AI coding agent，monorepo）。目标：对以下 8 个主题各给出 3-6 条「该仓的真实设计要点」。必须实际用 list_dir / grep / read_file 打开文件取证，禁止凭记忆。入口提示：根 README.md、CONTEXT.md、packages/ 下各包（core、llm、tui、tools、server、httpapi、config、permission 等，先 list_dir packages/ 再深入）。每条要点格式：「机制/设计名：一句话描述（源文件相对路径）」。8 个主题（输出字段）：cli=CLI 面；runtime=agent 循环编排；hooks=事件/hook 系统；tools_permission=工具/权限/sandbox；session_resume=会话/持久化/resume；worktree_isolation=worktree/多工作区；headless_rpc=LSP/server/ACP；config_secrets=配置/密钥。每个主题至少 3 条；如果该仓某主题确实没有材料，输出一条说明 N/A 及理由，不得编造。" },
    #{ label: "scan:grok-build", capability_mode: "read-only", output_schema: scan_schema, prompt: "扫描 ~/projects/grok-build（对照仓 C，Rust 写的 AI coding agent，crates 分仓）。目标：对以下 8 个主题各给出 3-6 条「该仓的真实设计要点」。必须实际用 list_dir / grep / read_file 打开文件取证，禁止凭记忆。入口提示：根 README.md、crates/ 下（先 list_dir crates/ 找出 xai-grok-shell、xai-grok-pager、xai-grok-tools*、xai-fast-worktree、xai-grok-sampling-types、agent/stdio、ACP 相关 crate）。每条要点格式：「机制/设计名：一句话描述（源文件相对路径）」。8 个主题（输出字段）：cli=CLI 面；runtime=agent 循环编排；hooks=事件/hook 系统；tools_permission=工具/权限/sandbox；session_resume=会话/持久化/resume；worktree_isolation=worktree/多工作区；headless_rpc=LSP/server/ACP；config_secrets=配置/密钥。每个主题至少 3 条；如果该仓某主题确实没有材料，输出一条说明 N/A 及理由，不得编造。" },
];
let repo_results = parallel(repo_jobs);

let codex_out = repo_results[0];
let opencode_out = repo_results[1];
let grok_out = repo_results[2];
log("侦察：codex=" + slot_text(codex_out) + " opencode=" + slot_text(opencode_out) + " grok=" + slot_text(grok_out));

// ---------- Phase 2：8 主题对照（并行） ----------

phase("对照");
let compare_jobs = [];
let i = 0;
for t in topics {
    let slug = t.slug;
    let title = topic_names[i];
    let locus = t.locus;
    let codex_items = topic_items(codex_out, slug);
    let opencode_items = topic_items(opencode_out, slug);
    let grok_items = topic_items(grok_out, slug);

    let p = "对照主题：";
    p += title;
    p += "。code888 落点：";
    p += locus;
    p += "。\n\n你的任务：1) 打开 code888 对应文档（docs/<模块>/ 下 README/CONTRACT/ARCHITECTURE，必要时 src/<模块>/ 与 tests/<模块>/）核实 code888 现状；2) 对照三家要点；3) 产出结构化结果。\n";
    p += "必须用工具实际读文件（read_file/grep/list_dir），禁止凭记忆。\n\n";
    p += "【codex 该主题要点】\n";
    p += join_list(codex_items);
    p += "【opencode 该主题要点】\n";
    p += join_list(opencode_items);
    p += "【grok-build 该主题要点】\n";
    p += join_list(grok_items);
    p += "\n输出要求：\n";
    p += "comparison：3-8 条「codex 怎么做 / opencode 怎么做 / grok-build 怎么做 / code888 现状」的差异点（每条含来源仓）。\n";
    p += "gap：code888 与该主题旗舰水准的差距（1-3 句；若已领先写明已领先）。\n";
    p += "recommendations：最多 4 条择优决策，每条 = adopt（采纳哪个设计/来自哪家，若自创更优则写明自创）+ reject（拒绝哪个设计/来自哪家）+ reason（旗舰理由：Pascal 单一语言、nextpas.core 门面、模块 registry、门测纪律；并指明三家各自的短板，code888 如何超越）。\n";
    p += "revisions：最多 5 条「修订点」，每条 = 具体落点（文件路径 + 章节）+ 怎么改（一句话）。修订对象是文档与代码方向（ROADMAP/CONTRACT/设计文档），不是实现代码。\n";
    p += "禁止把 Rust/TS 类型名、包名原样当 code888 公开 API。";

    compare_jobs.push(#{
        label: "compare:" + slug,
        capability_mode: "read-only",
        output_schema: compare_schema,
        prompt: p,
    });
    i += 1;
}
let compare_results = parallel(compare_jobs);

let sound_count = 0;
for r in compare_results {
    if r != () && r.success { sound_count += 1; }
}
log("对照：" + sound_count + "/8 主题产出建议");

// ---------- Phase 3：对抗验证（并行） ----------

phase("验证");
let verify_jobs = [];
let j = 0;
for t in topics {
    let slug = t.slug;
    let title = topic_names[j];
    let cr = compare_results[j];
    let cr_json = if cr != () && cr.success { json_encode(cr.output) } else { "（该主题对照产出缺失或失败）" };
    let p = "你是对抗验证者。验证下面这份「三仓对照 + code888 修订建议」是否可信、可执行、不违背 code888 不变量。主题：";
    p += title;
    p += "。\n\n【待验证内容】\n";
    p += cr_json;
    p += "\n\n验证方法：必须实际打开 ~/projects/codex、~/projects/opencode、~/projects/grok-build、~/projects/code888 的相关文件复核关键论断（至少抽查 2 条对照结论的证据），禁止凭记忆或顺水推舟。\n";
    p += "检查维度：1) 证据真实性——对照论断是否有真实文件支撑；2) 不变量——建议是否违反 code888 强制纪律（实现只 uses nextpas.core.*、禁止 FPC RTL、公开 API 不得泄漏异语言类型名、关键设计必须三仓对照）；3) 可执行性——修订点是否具体到文件+章节+改法；4) 方向正确性——是否与 ROADMAP 增量队列（M11 cli→M8 runtime→M10 hooks→M5 git）冲突。\n";
    p += "输出 verdict=sound（全部通过）/ partial（部分可信，issues 列明）/ unsound（不可信，issues 列明）；issues 每条 = 具体问题 + 证据缺失点（若没有证据支撑的对照论断，必须点名）。";

    verify_jobs.push(#{
        label: "verify:" + slug,
        capability_mode: "read-only",
        output_schema: verify_schema,
        prompt: p,
    });
    j += 1;
}
let verify_results = parallel(verify_jobs);

let sound_n = 0;
let partial_n = 0;
for v in verify_results {
    if v != () && v.success {
        if v.output.verdict == "sound" { sound_n += 1; }
        if v.output.verdict == "partial" { partial_n += 1; }
    }
}
log("验证：sound=" + sound_n + " partial=" + partial_n + "（unsound/失败=" + (8 - sound_n - partial_n).to_string() + "）");

// ---------- Phase 4：综合为修订规格书 ----------

phase("综合");
let summary = "";
let k = 0;
for t in topics {
    let title = topic_names[k];
    let cr = compare_results[k];
    let vr = verify_results[k];
    summary += "## 主题：";
    summary += title;
    summary += "\n";
    summary += "验证：";
    if vr != () && vr.success {
        summary += vr.output.verdict;
    } else {
        summary += "（验证失败）";
    }
    summary += "\n";
    if cr != () && cr.success {
        summary += "差距：";
        summary += cr.output.gap;
        summary += "\n";
        summary += "修订建议：\n";
        summary += join_list(cr.output.revisions);
    } else {
        summary += "（该主题对照失败）\n";
    }
    summary += "\n";
    k += 1;
}

let arch_prompt = "你是架构师。汇总以下 8 个主题的「三仓对照 → 验证后修订建议」，产出一份 code888 文档与代码方向的修订规格书。\n";
arch_prompt += "输入格式：每主题 = 验证结论 + 差距 + 修订建议列表。注意：建议未必全部可信（partial/unsound 主题的建议要打折或剔除，依据验证者的 issues）。\n\n";
arch_prompt += summary;
arch_prompt += "\n\n产出要求：revision_plan 数组，每条 = target（落点文件，如 docs/plans/ROADMAP.md §4、docs/cli/CONTRACT.md、docs/reference-codebases.md §3、新文档 docs/designs/<name>.md）+ action（具体怎么改，一句话可执行）+ priority（P0=方向性必改 / P1=建议 / P2=可选）+ basis（依据哪家哪个机制，或自创超越点）。\n";
arch_prompt += "原则：1) 只收验证可信、不与 ROADMAP 冲突、不违反 core-only 纪律的建议；2) 优先 P0 控制在 3-6 条；3) 写明 code888 超越三家之处（Pascal 单语言 + nextpas.core 门面 + 模块 registry + 门测纪律的独特组合）；4) 修订对象是文档与代码方向，不是实现代码；5) 每条 target 必须是真实存在的文件路径或明确的新文件路径。";
arch_prompt += "输出 summary（总纲 1-3 句）+ revision_plan。";

let architect = agent(arch_prompt, #{
    label: "architect",
    capability_mode: "read-only",
    output_schema: spec_schema,
});

let spec_text = "# code888 三仓对照修订规格书（tri-repo-compare 产出）\n\n";
spec_text += "## 总纲\n\n";
let plan_len = 0;
if architect != () && architect.success && type_of(architect.output) == "map" {
    spec_text += architect.output.summary;
    spec_text += "\n\n## 修订计划\n\n";
    let plan = architect.output.revision_plan;
    if type_of(plan) == "array" {
        plan_len = plan.len();
        for item in plan {
            spec_text += "### [" + item.priority + "] " + item.target + "\n\n";
            spec_text += "- 动作：" + item.action + "\n";
            spec_text += "- 依据：" + item.basis + "\n\n";
        }
    }
} else {
    spec_text += "（architect 失败）\n";
}
let scratch = write_scratch_file("tri-repo-spec.md", spec_text);
log("规格书已写入 " + scratch);

complete(#{
    path: scratch,
    summary: "三仓对照完成：8 主题，验证 sound=" + sound_n.to_string() + " partial=" + partial_n.to_string() + "；修订规格书见 scratch/tri-repo-spec.md",
    revision_count: plan_len,
});
