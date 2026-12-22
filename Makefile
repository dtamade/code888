# code888 Phase 1 build
# FPC 3.3.1+ ; unit path → sibling nextPas/core/src（可用 NEXTPAS_CORE 覆盖）
#
# 测试：nextpas.core.test
# 基准：nextpas.core.bench

FPC      ?= fpc
# 发行 flags 分离（K18c）：dev 默认 = 调试友好（-O1 -gl -Sg，可断言/行号/堆栈）；
# dist（发布二进制加固）= 去符号 + 优化：make code888 FPC_MODE="-MObjFPC -Sh -O2 -Xs -XX"
# （-Xs 去符号/-XX 智能链接；加固说明：默认 dev 构建保留符号便于崩溃转储定位，
# dist 构建经 release-check.sh 全门后执行，不改变默认行为）。
# R141：默认构建改 `-O2 -XX`（优化 + 智能链接）。实测 `--version` 启动
# （同一台机器、同一次测量，中位数）：
#     -O1 -gl -Sg -XX : 8.00ms   ← 旧默认
#     -O2 -gl -Sg -XX : 7.36ms   ← 现默认
#     -O2      -XX    : 5.96ms   ← 若愿意放弃行号调试信息
# 保留 `-gl -Sg`：崩溃转储需要源码行号，代价约 1.4ms（上表第三行）。
# 需要极致启动时可 `make FPC_MODE="-MObjFPC -Sh -O2 -XX"` 覆盖。
FPC_MODE := -MObjFPC -Sh -O2 -gl -Sg -XX

ROOT     := $(abspath .)
SRC_DIR  := $(ROOT)/src
PROG_DIR := $(ROOT)/programs
TEST_DIR := $(ROOT)/tests/phase1
PROTO_TEST_DIR := $(ROOT)/tests/protocol
SESS_TEST_DIR := $(ROOT)/tests/session
PROV_TEST_DIR := $(ROOT)/tests/provider
PERM_TEST_DIR := $(ROOT)/tests/workspace/permission
GIT_TEST_DIR := $(ROOT)/tests/workspace/git
SECRETS_TEST_DIR := $(ROOT)/tests/secrets
AUTH_TEST_DIR := $(ROOT)/tests/auth
INIT_TEST_DIR := $(ROOT)/tests/init
WS_TEST_DIR := $(ROOT)/tests/workspace
TOOLS_TEST_DIR := $(ROOT)/tests/tools
RUNTIME_TEST_DIR := $(ROOT)/tests/runtime
SERVER_TEST_DIR := $(ROOT)/tests/server
BENCH_DIR:= $(ROOT)/benchmarks/phase1
TUI_BENCH_DIR:= $(ROOT)/benchmarks/tui
BUILD    := $(ROOT)/build
LIB_DIR  := $(BUILD)/lib
BENCH_LIB_DIR := $(BUILD)/lib-bench
BIN_DIR  := $(BUILD)/bin

# 增量源闭包（T-58b per-target）：每个二进制只依赖其传递 uses 闭包（lpr + 单元 + inc/helper）。
# `build/closures.mk` 由 scripts/dep-closure.sh --all 一次生成（复用 uses-graph 同一张图）；
# 生成规则见下（闭包源或 Makefile 变更即重生成，随后 make 自动重启并重读片段）。
# 片段生成失败必须阻断构建；缺失变量的全源回退仅用于没有专属闭包的目标。
# CODE888_SRC_ALL 只保留给「闭包生成输入 + 回退 + 收尾/发布聚合」，不再逐 target 展开。
CODE888_SRC_ALL := $(shell find $(ROOT)/src $(ROOT)/tests $(ROOT)/benchmarks $(ROOT)/programs -type f \( -name '*.pas' -o -name '*.inc' -o -name '*.lpr' \) 2>/dev/null)
CODE888_SRC_DIRS := $(shell find $(ROOT)/src $(ROOT)/tests $(ROOT)/benchmarks $(ROOT)/programs -type d 2>/dev/null)
CLOSURES_MK := $(BUILD)/closures.mk
include $(CLOSURES_MK)
CLOSURE = $(if $(strip $(CLOSURE_$(1))),$(CLOSURE_$(1)),$(CODE888_SRC_ALL))
# Actual compiler-output rules share one freshness stamp; wrapper goals without binary rules
# already call compile-pas on every invocation and keep fingerprint reuse there.
CORE_BUILD_OUTPUTS := $(addprefix $(BIN_DIR)/,$(shell sed -n 's|^\$$(BIN_DIR)/\([^: ]*\):.*|\1|p' $(ROOT)/Makefile))

# core 检出（跟随最新 main，不锁 rev；口径见 docs/nextpas-core-bridge.md §2.4；T-02 案 B）：
# 优先专用 main 血缘检出 <parent>/nextPas/.worktrees/code888-core-main/core（与 code888 同一
# 修订序列、可回滚、不动共享检出；pin 的 rev 见 NEXTPAS_CORE.rev 注释）；其次 sibling
# <parent>/nextPas/core；纵深布局（grok worktree 等）下退 $HOME/projects/nextPas/core。
# 显式覆盖仍走 make NEXTPAS_CORE=/path/to/nextPas/core <target>。
NEXTPAS_CORE ?= $(if $(wildcard $(abspath $(ROOT)/../nextPas/.worktrees/code888-core-main)/core/src),$(abspath $(ROOT)/../nextPas/.worktrees/code888-core-main)/core,$(if $(wildcard $(HOME)/projects/nextPas/.worktrees/code888-core-main/core/src),$(HOME)/projects/nextPas/.worktrees/code888-core-main/core,$(if $(wildcard $(abspath $(ROOT)/../nextPas/core)/src),$(abspath $(ROOT)/../nextPas/core),$(HOME)/projects/nextPas/core)))
CORE_SRC     := $(NEXTPAS_CORE)/src

FPC_FLAGS := $(FPC_MODE) -FU$(LIB_DIR) -FE$(BIN_DIR) \
	-Fu$(SRC_DIR) -Fu$(CORE_SRC) -dCODE888_USE_GENERATED_BUILDINFO -Fi$(BUILD)/generated -Fi$(SRC_DIR) -Fi$(CORE_SRC)

# 发布 dist：去符号 + 优化；独立 lib/dist 目录避免与 dev 增量缓存混用。
DIST_DIR := $(BUILD)/dist
DIST_LIB_DIR := $(BUILD)/lib-dist
DIST_FPC_MODE := -MObjFPC -Sh -O2 -Xs -XX
DIST_FPC_FLAGS := $(DIST_FPC_MODE) -FU$(DIST_LIB_DIR) -FE$(DIST_DIR) \
	-Fu$(SRC_DIR) -Fu$(CORE_SRC) -dCODE888_USE_GENERATED_BUILDINFO \
	-Fi$(BUILD)/generated -Fi$(SRC_DIR) -Fi$(CORE_SRC)

# 子集过滤（向后兼容）：TEST_ONLY 为空=全跑；非空=空格分隔的子集名（不带 test- 前缀），
# 如 make test TEST_ONLY="protocol session" 只跑 test-protocol test-session（静态守护仍跑）。
# 资源纪律：全量默认锁死，需 FULL=1 显式放行，仅限收尾/发布。日常走增量子集。
# 日常子集：make test TEST_ONLY=protocol | make test-quick MOD=protocol |
#   make test-parallel MOD=protocol JOBS=4 | make check-quick | make bench-quick |
#   make smoke-quick | make stress-quick。收尾全量见下 FULL 表。
FULL ?=
CORE_PIN ?=
export FULL
export CORE_PIN
# 子脚本（build-inc.sh/compile-pas.sh 等）必须看到与编译 flags 同一 core 检出，
# 否则增量指纹回退到 sibling 共享检出 → 换 checkout 产生假 SKIP（2026-10-18 实测：
# 二进制编译自 r37 worktree，指纹却记共享检出 HEAD，切换后仍报 SKIP）。
export NEXTPAS_CORE BUILD
# Binary targets need a Make-visible core freshness edge. The checker updates the stamp only
# when the same core identity inputs used by build-inc fingerprints actually change.
CORE_STATE_STAMP := $(BUILD)/.core-state
.PHONY: FORCE_CORE_STATE
FORCE_CORE_STATE:
$(CORE_STATE_STAMP): FORCE_CORE_STATE
	@sh scripts/build-inc.sh --refresh-core-state "$(CORE_STATE_STAMP)"
$(CORE_BUILD_OUTPUTS): $(CORE_STATE_STAMP)
MOD ?=
JOBS ?=
ROUNDS ?=
BUILD_LOCK := $(BUILD)/.build.lock
TEST_ONLY ?=
TEST_ALL := test-protocol test-outcome test-acp test-inbox test-usage test-session test-session-gc test-provider test-catalog test-permission test-git test-secrets test-auth test-init test-workspace test-worktree test-tools test-runtime test-hooks test-config test-tui test-server test-phase1 test-version test-promptlib-contract test-worktree-util test-worktree-store test-review test-examples
TEST_SELECTED := $(if $(strip $(TEST_ONLY)),$(addprefix test-,$(strip $(TEST_ONLY))),$(TEST_ALL))

.PHONY: buildinfo dist release-verify package-assets install uninstall check-release-contract check-release-identity check-release-env check-docs-truth check-plan-id-graph
.PHONY: check-tui-pty-fast check-tui-terminals all dirs code888 test-phase1 test-protocol test-outcome test-inbox test-usage test-session test-session-gc test-provider test-inner test-full-inner guard-test-inner guard-test-full-inner test-quick test-parallel check check-quick check-full bench-quick bench-phase1-bin bench-tui-bin bench-session-open bench-session-index bench-session-index-bin bench-check-selftest gen-session-fixture tui-load-gate bench-fixtures editor-fixtures check-editor-fixtures bench-editor-1m check-editor check-tui-contrast check-editor-1m check-editor-complete check-editor-theme check-editor-memory check-editor-leak check-editor-structure test-lsp-client test-diagnostics test-problems test-lsp-session test-lsp-assembly test-lsp-requests test-lsp-complete test-lsp-wiring test-lsp-hover-wiring test-lsp-hover-state test-lsp-signature-wiring test-lsp-nav-wiring test-lsp-complete-candidates test-lsp-audit test-lsp-outline-wiring test-lsp-rename-wiring test-lsp-actions test-lsp-actions-wiring test-lsp-functional test-editor-commands test-lsp-stability test-lsp-semantics test-lsp-semantics-wiring check-editor-lsp check-editor-lsp-functional smoke-quick stress-quick purge worktrees test-permission test-git test-workspace test-worktree test-tools test-runtime test-hooks test-config test-server test test-full test-phase2 bench-phase1 bench-sched bench-sched-bin bench-slow bench-turn bench-turn-bin bench-turn-real bench-turn-real-bin bench-reactor bench-reactor-bin bench-relay-bin bench-tui bench version help clean check-core check-core-negatives core-record docs-check smoke-tui check-modules check-followup check-duplication bench-check check-idle-cpu check-cli-contract check-cli-docs check-usage check-bg check-acp check-codelink-anchors check-web-ui check-server-e2e check-crash-matrix e2e-move-changes test-statusproc test-runner test-terminal test-dirty test-tui test-tui-nested test-version test-promptlib-contract test-worktree-util test-worktree-store test-review release-check install package hello test-examples stress-setmeta check-cancel-feeder check-editor-1m-stability bench-redact bench-redact-bin check-test-tempdir check-core-resolve-single check-release-filter check-session-open-cpu test-lsp-overlay-state accept-0.1.0 accept-0.3.0 check-turn-phase-contract accept-real-chain check-approval-decide check-daemon-provider-boundary check-lsp-ui test-editor-recovery test-editor-ai-context test-editor-ai-patch test-editor-ai-review test-editor-fuzz check-editor-ai-ui check-editor-ai-patch-ui check-editor-ai-diag-ui check-editor-recovery check-recovery-ui check-editor-perf check-editor-look check-tool-writes-file check-real-llm-wire check-provider-config-wire check-tui-provider-config-wire check-tui-real-use check-tui-no-ssl-log check-bench-repeat-best-of check-tui-ws-note

all: code888

dirs:
	@mkdir -p $(LIB_DIR) $(BENCH_LIB_DIR) $(BIN_DIR) $(BUILD)/.fingerprints $(BUILD)/generated
	@sh scripts/gen-build-info.sh --out $(BUILD)/generated/code888.buildinfo.generated.inc
	@touch $(BUILD_LOCK)

# 构建身份单源（版本/commit/core/FPC/日期/通道）；任何目标先经 dirs 生成 include。
buildinfo: dirs
	@sh scripts/gen-build-info.sh --out $(BUILD)/generated/code888.buildinfo.generated.inc

# 闭包片段生成（T-58b）：源文件集合/目录/Makefile/生成器变更即重生成；PID 临时文件 + 原子替换，
# 防并行 make 读到半写片段（GNU make 在重生成 include 后自动重启并重读）。
$(CLOSURES_MK): scripts/dep-closure.sh scripts/uses-graph.sh Makefile $(CODE888_SRC_ALL) $(CODE888_SRC_DIRS)
	@mkdir -p $(BUILD)
	@tmp=$@.$$$$; \
	 if sh scripts/dep-closure.sh --all --format make --prev $@ --out "$$tmp"; then mv "$$tmp" $@; else rm -f "$$tmp"; exit 1; fi

# 协作与工作树只读视图（T-61）：列出各仓 worktree/分支/脏数/最后提交/写者清单。
# 只读、无编译，故不设 FULL 门；透传参数：make worktrees WORKTREES_ARGS="--all"
worktrees:
	@sh scripts/worktrees.sh $(WORKTREES_ARGS)

# core 跟随门：存在性/完整性 + 记录可解析 + 检出事实报告（rev 漂移不红；见 bridge §2.4）
check-core:
	@sh scripts/check-core.sh "$(NEXTPAS_CORE)"

# R882 T0.8：FPC/目标/core/tmux 前置基线（FPC 版本 + 目标三元组 + core 检出）
check-toolchain:
	@sh scripts/check-toolchain.sh

# core-record：记录刷新（rev=/date= 两行；全量验证绿后跑，历史注释保留）
core-record:
	@sh scripts/core-record.sh "$(NEXTPAS_CORE)"

# core 跟随门反例（valid + rev-mismatch 须 PASS；missing-dir/facade/record + malformed fail-closed）
check-core-negatives: dirs
	@sh scripts/check-core-negatives.sh "$(NEXTPAS_CORE)"

# 文档链接断裂检查（相对链接；http/mailto 跳过）
# E3-T9 套件清单单源断言：scripts/tui-suites.txt == Makefile test-tui ∪
# test-tui-nested 的套件集合，且 run-tui-shards.sh 不内嵌第二份清单
# （E-EDITOR3 F27 收口；docs-check 已并入本断言）。
tui-suites-check:
	@sh scripts/tui-suites-check.sh

docs-check:
	@fail=0; \
	for f in $$(find docs -name "*.md"); do \
		dir=$$(dirname "$$f"); \
		for link in $$(grep -o '\]([^)]*)' "$$f" 2>/dev/null | sed 's/^](//;s/)$$//'); do \
			case "$$link" in \
				http*|mailto*|ftp*) continue;; \
			esac; \
			case "$$link" in \
				*#*) link=$${link%%#*};; \
			esac; \
			if [ "$$link" != "" ] && [ ! -e "$$dir/$$link" ] && [ ! -e "$$link" ]; then \
				echo "BROKEN: $$f -> $$link"; fail=1; \
			fi; \
		done; \
	done; \
	src_membs=$$(sed -n '/TCliCommand = (/,/);/p' src/code888.cli.base.pas | grep -o 'cc[A-Za-z]*' | sort -u); \
	doc_membs=$$(sed -n '/TCliCommand = (/,/);/p' docs/cli/README.md | grep -o 'cc[A-Za-z]*' | sort -u); \
	if [ "$$src_membs" != "$$doc_membs" ]; then \
		echo "ENUM-DRIFT: TCliCommand members differ from docs/cli/README.md pascal block"; \
		echo "src: $$src_membs"; \
		echo "doc: $$doc_membs"; \
		fail=1; \
	fi; \
	for f in src/code888.server.daemon.pas docs/server/CONTRACT.md docs/server/README.md; do n=$$(grep -c "const ATenant: string = ''" "$$f"); \
		[ "$$n" = "2" ] || { echo "SIG-DRIFT: ATenant tail param count in $$f = $$n"; fail=1; }; done; \
	sh scripts/gen-test-count.sh --check || fail=1; \
	sh scripts/tui-suites-check.sh || fail=1; \
	sh scripts/check-editor-plan.sh || fail=1; \
	if [ $$fail -eq 0 ]; then echo "docs: all relative links OK"; fi; \
	exit $$fail

# 模块化守护：依赖方向朝内（module-registry 分层）+ FPC RTL 禁止 + protocol 零依赖
check-modules: check-followup
	@python3 tests/tooling/test_uses_graph.py
	@python3 tests/tooling/test_closure_admission.py
	@sh scripts/check-modules.sh

# T-56：src/ 后刀/FOLLOW-UP 零容忍门禁（口径单源 scripts/check-followup.sh）
check-followup:
	@sh scripts/check-followup.sh

# R941：测试临时目录命名单源门（禁 Random(1000000) 临时 HOME；core TempDir 收敛）
check-test-tempdir:
	@sh scripts/check-test-tempdir.sh

# LR-00..03 发布真值门（G0）
check-release-contract:
	@sh scripts/check-release-contract.sh

check-release-identity:
	@sh scripts/check-release-identity.sh $(if $(BIN),--bin $(BIN),)

# LR-10 dist 形状门：stripped/无构建机路径/依赖白名单/version JSON 与 build-info 一致
.PHONY: check-dist docker-smoke check-install-channels
check-dist:
	@sh scripts/check-dist.sh $(DIST_DIR)/code888

# D01a 安装通道：静态 bootstrap 契约 + 可选本地正/负控（INSTALL_CHANNELS_RUN=1）
check-install-channels:
	@python3 scripts/check-install-channels.py $(if $(filter 1,$(INSTALL_CHANNELS_RUN)),--run,)

# LR-14 容器镜像 smoke（需本机 Docker；镜像构建见 docs/user/install.md）
docker-smoke:
	@sh scripts/docker-smoke.sh $(DOCKER_IMAGE)

check-release-env:
	@sh scripts/check-release-env.sh

check-docs-truth:
	@sh scripts/check-docs-truth.sh

check-plan-id-graph:
	@python3 scripts/check_plan_id_graph.py
	@python3 scripts/check_plan_graph_030.py

# R944：core 检出解析单源门（禁 release-check / check-core-negatives 私有链）
check-core-resolve-single:
	@sh scripts/check-core-resolve-single.sh

# R945：发布门第 1 节零警告过滤的双向门（三类良性忽略 / 真告警仍捕获）
check-release-filter:
	@sh scripts/check-release-filter.sh

# R949：session.open.* 发布门必须走 CPU 口径（bench 头注 §T-11）
check-session-open-cpu:
	@sh scripts/check-session-open-cpu.sh

# 单源漂移守护（five-phase §12/§13-3：用量/路径/token/Retry-After/主子重试）
check-duplication:
	@sh scripts/check-duplication.sh

code888: dirs check-core
	@touch $(BUILD_LOCK)
	sh scripts/compile-pas.sh code888 $(BIN_DIR)/code888 $(PROG_DIR)/code888.lpr $(FPC_FLAGS) -- $(call CLOSURE,code888)

# 发布 dist（LR-10）：固定 SOURCE_DATE_EPOCH/构建根，强制重编，输出 build/dist/code888。
dist: dirs check-core
	@mkdir -p $(DIST_DIR) $(DIST_LIB_DIR)
	@touch $(BUILD_LOCK)
	@set -e; export SOURCE_DATE_EPOCH="$${SOURCE_DATE_EPOCH:-$$(git show -s --format=%ct HEAD)}"; \
	sh scripts/gen-build-info.sh --out $(BUILD)/generated/code888.buildinfo.generated.inc; \
	sh scripts/compile-pas.sh --force code888-dist $(DIST_DIR)/code888 $(PROG_DIR)/code888.lpr $(DIST_FPC_FLAGS) -- $(call CLOSURE,code888); \
	$(DIST_DIR)/code888 version --format json > $(DIST_DIR)/build-info.json; \
	sed -n 's/^core_rev=/core_rev=/p; s/^core_date=/core_date=/p; s/^core_branch=/core_branch=/p' $(BUILD)/core-head.txt > $(DIST_DIR)/core-head.txt

# Phase 1 门测子集 — nextpas.core.test (TTestSuite + Check*)
test-acp: dirs check-core code888 $(BIN_DIR)/test_acp
	timeout 600 $(BIN_DIR)/test_acp
$(BIN_DIR)/test_acp: $(call CLOSURE,test_acp)
	sh scripts/compile-pas.sh test_acp $(BIN_DIR)/test_acp $(SERVER_TEST_DIR)/test_acp.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_acp)

test-phase1: dirs check-core code888 $(BIN_DIR)/test_phase1
	timeout 600 $(BIN_DIR)/test_phase1
$(BIN_DIR)/test_phase1: $(call CLOSURE,test_phase1)
	sh scripts/compile-pas.sh test_phase1 $(BIN_DIR)/test_phase1 $(TEST_DIR)/test_phase1.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_phase1)

# M1 protocol 模块门测 — nextpas.core.test
test-protocol: dirs check-core $(BIN_DIR)/test_protocol
	timeout 600 $(BIN_DIR)/test_protocol
	sh tests/protocol/check_dependencies.sh
$(BIN_DIR)/test_protocol: $(call CLOSURE,test_protocol)
	sh scripts/compile-pas.sh test_protocol $(BIN_DIR)/test_protocol $(PROTO_TEST_DIR)/test_protocol.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_protocol)

# A05 usage/cost（纯 ledger + budget usage_update 事件）
test-usage: dirs check-core $(BIN_DIR)/test_usage
	timeout 600 $(BIN_DIR)/test_usage
$(BIN_DIR)/test_usage: $(call CLOSURE,test_usage)
	sh scripts/compile-pas.sh test_usage $(BIN_DIR)/test_usage $(RUNTIME_TEST_DIR)/test_usage.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_usage)

# F04 inbox/steer 安全边界（FIFO/恢复/压缩移动不吞/边界谓词/有界 steer）
test-inbox: dirs check-core $(BIN_DIR)/test_inbox
	timeout 600 $(BIN_DIR)/test_inbox
$(BIN_DIR)/test_inbox: $(call CLOSURE,test_inbox)
	sh scripts/compile-pas.sh test_inbox $(BIN_DIR)/test_inbox $(RUNTIME_TEST_DIR)/test_inbox.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_inbox)

# F03 回合结果代数（纯矩阵 + retry 分类 + 事件）
test-outcome: dirs check-core $(BIN_DIR)/test_outcome
	timeout 600 $(BIN_DIR)/test_outcome
$(BIN_DIR)/test_outcome: $(call CLOSURE,test_outcome)
	sh scripts/compile-pas.sh test_outcome $(BIN_DIR)/test_outcome $(RUNTIME_TEST_DIR)/test_outcome.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_outcome)

# M2 session 模块门测
test-session: dirs check-core $(BIN_DIR)/test_session
	timeout 3600 $(BIN_DIR)/test_session
	@sh scripts/run-session-shards.sh $(BIN_DIR)/test_session  # 复检恒跑：无跳过旋钮，分片非零即红
$(BIN_DIR)/test_session: $(call CLOSURE,test_session)
	sh scripts/compile-pas.sh test_session $(BIN_DIR)/test_session $(SESS_TEST_DIR)/test_session.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_session)

# P02 会话删除/GC 门测（纯计划边界 + 活跃租约 + 原子删除/索引/审计 + CLI）
test-session-gc: dirs check-core $(BIN_DIR)/test_session_gc
	timeout 600 $(BIN_DIR)/test_session_gc
$(BIN_DIR)/test_session_gc: $(call CLOSURE,test_session_gc)
	sh scripts/compile-pas.sh test_session_gc $(BIN_DIR)/test_session_gc $(SESS_TEST_DIR)/test_session_gc.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_session_gc)

# M3 provider 模块门测（mock 双协议；默认无公网）
test-provider: dirs check-core $(BIN_DIR)/test_provider $(BIN_DIR)/test_mapper_extend
	timeout 600 $(BIN_DIR)/test_provider
	timeout 600 $(BIN_DIR)/test_mapper_extend
$(BIN_DIR)/test_provider: $(call CLOSURE,test_provider)
	sh scripts/compile-pas.sh test_provider $(BIN_DIR)/test_provider $(PROV_TEST_DIR)/test_provider.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_provider)
$(BIN_DIR)/test_mapper_extend: $(call CLOSURE,test_mapper_extend)
	sh scripts/compile-pas.sh test_mapper_extend $(BIN_DIR)/test_mapper_extend $(PROV_TEST_DIR)/test_mapper_extend.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_mapper_extend)

# A03a 模型目录 catalog（builtin 表 + JSON schema + 未知透传）
test-catalog: dirs check-core $(BIN_DIR)/test_catalog
	timeout 600 $(BIN_DIR)/test_catalog
$(BIN_DIR)/test_catalog: $(call CLOSURE,test_catalog)
	sh scripts/compile-pas.sh test_catalog $(BIN_DIR)/test_catalog $(PROV_TEST_DIR)/test_catalog.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_catalog)

# M4 workspace/permission 模块门测（无 IO 裁决）
test-permission: dirs check-core $(BIN_DIR)/test_permission
	timeout 600 $(BIN_DIR)/test_permission
$(BIN_DIR)/test_permission: $(call CLOSURE,test_permission)
	sh scripts/compile-pas.sh test_permission $(BIN_DIR)/test_permission $(PERM_TEST_DIR)/test_permission.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_permission)

# M5 workspace/git 模块门测（core.git 只读门面）
test-git: dirs check-core $(BIN_DIR)/test_git
	timeout 600 $(BIN_DIR)/test_git
$(BIN_DIR)/test_git: $(call CLOSURE,test_git)
	sh scripts/compile-pas.sh test_git $(BIN_DIR)/test_git $(GIT_TEST_DIR)/test_git.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_git)

# A02a secrets 统一凭据存储（keyring + 0600 fallback）
test-secrets: dirs check-core $(BIN_DIR)/test_secrets
	timeout 600 $(BIN_DIR)/test_secrets
$(BIN_DIR)/test_secrets: $(call CLOSURE,test_secrets)
	sh scripts/compile-pas.sh test_secrets $(BIN_DIR)/test_secrets $(SECRETS_TEST_DIR)/test_secrets.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_secrets)

# A01 auth 登录/状态面（注入式 OAuth server + 内存 keyring + 文件回退迁移）
test-auth: dirs check-core $(BIN_DIR)/test_auth
	timeout 600 $(BIN_DIR)/test_auth
$(BIN_DIR)/test_auth: $(call CLOSURE,test_auth)
	sh scripts/compile-pas.sh test_auth $(BIN_DIR)/test_auth $(AUTH_TEST_DIR)/test_auth.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_auth)

# A04 首启向导纯状态机（TTY/网络/已有 config/provider/profile 决策）
test-init: dirs check-core $(BIN_DIR)/test_init
	timeout 600 $(BIN_DIR)/test_init
$(BIN_DIR)/test_init: $(call CLOSURE,test_init)
	sh scripts/compile-pas.sh test_init $(BIN_DIR)/test_init $(INIT_TEST_DIR)/test_init.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_init)

# M7 workspace 父模块门测（Command/Event 总线 + 状态机 + 逻辑根）
test-workspace: dirs check-core $(BIN_DIR)/test_workspace
	timeout 600 $(BIN_DIR)/test_workspace
$(BIN_DIR)/test_workspace: $(call CLOSURE,test_workspace)
	sh scripts/compile-pas.sh test_workspace $(BIN_DIR)/test_workspace $(WS_TEST_DIR)/test_workspace.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_workspace)

# M7 worktree lifecycle 门测（实际 git worktree create/remove/apply）
test-worktree: dirs check-core $(BIN_DIR)/test_worktree
	timeout 600 $(BIN_DIR)/test_worktree
$(BIN_DIR)/test_worktree: $(call CLOSURE,test_worktree)
	sh scripts/compile-pas.sh test_worktree $(BIN_DIR)/test_worktree $(WS_TEST_DIR)/test_worktree.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_worktree)

# Phase 2 门测别名
test-phase2: test-provider

# M7 tools Phase 3 门测（语义工具注册表 + 工具实现）
test-tools: dirs check-core $(BIN_DIR)/test_tools $(BIN_DIR)/test_k8
	timeout 600 $(BIN_DIR)/test_tools
	timeout 600 $(BIN_DIR)/test_k8
$(BIN_DIR)/test_tools: $(call CLOSURE,test_tools)
	sh scripts/compile-pas.sh test_tools $(BIN_DIR)/test_tools $(TOOLS_TEST_DIR)/test_tools.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_tools)
$(BIN_DIR)/test_k8: $(call CLOSURE,test_k8)
	sh scripts/compile-pas.sh test_k8 $(BIN_DIR)/test_k8 $(TOOLS_TEST_DIR)/test_k8.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_k8)

# Wave 2 刀 5 runtime steer 门测（stCurrent 重定向 / stNext 排队 / 取消保留）
test-runtime: dirs check-core $(BIN_DIR)/test_runtime $(BIN_DIR)/test_activity $(BIN_DIR)/test_team $(BIN_DIR)/test_jobs $(BIN_DIR)/test_interject $(BIN_DIR)/test_compact $(BIN_DIR)/test_checkpoint_wire $(BIN_DIR)/test_plan $(BIN_DIR)/test_retry $(BIN_DIR)/test_sched $(BIN_DIR)/test_workflow $(BIN_DIR)/test_coord $(BIN_DIR)/test_parallel $(BIN_DIR)/test_context_prompt $(BIN_DIR)/test_journal
	timeout 600 $(BIN_DIR)/test_runtime
	timeout 600 $(BIN_DIR)/test_activity
	timeout 600 $(BIN_DIR)/test_team
	timeout 600 $(BIN_DIR)/test_jobs
	timeout 600 $(BIN_DIR)/test_interject
	timeout 600 $(BIN_DIR)/test_compact
	timeout 600 $(BIN_DIR)/test_checkpoint_wire
	timeout 600 $(BIN_DIR)/test_plan
	timeout 600 $(BIN_DIR)/test_retry
	timeout 600 $(BIN_DIR)/test_sched
	timeout 600 $(BIN_DIR)/test_workflow
	timeout 600 $(BIN_DIR)/test_coord
	timeout 600 $(BIN_DIR)/test_parallel
	timeout 600 $(BIN_DIR)/test_context_prompt
	timeout 600 $(BIN_DIR)/test_journal
$(BIN_DIR)/test_runtime: $(call CLOSURE,test_runtime)
	sh scripts/compile-pas.sh test_runtime $(BIN_DIR)/test_runtime $(RUNTIME_TEST_DIR)/test_steer.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_runtime)
$(BIN_DIR)/test_activity: $(call CLOSURE,test_activity)
	sh scripts/compile-pas.sh test_activity $(BIN_DIR)/test_activity $(RUNTIME_TEST_DIR)/test_activity.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_activity)
$(BIN_DIR)/test_team: $(call CLOSURE,test_team)
	sh scripts/compile-pas.sh test_team $(BIN_DIR)/test_team $(RUNTIME_TEST_DIR)/test_team.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_team)
$(BIN_DIR)/test_jobs: $(call CLOSURE,test_jobs)
	sh scripts/compile-pas.sh test_jobs $(BIN_DIR)/test_jobs $(RUNTIME_TEST_DIR)/test_jobs.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_jobs)
$(BIN_DIR)/test_interject: $(call CLOSURE,test_interject)
	sh scripts/compile-pas.sh test_interject $(BIN_DIR)/test_interject $(RUNTIME_TEST_DIR)/test_interject.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_interject)
$(BIN_DIR)/test_compact: $(call CLOSURE,test_compact)
	sh scripts/compile-pas.sh test_compact $(BIN_DIR)/test_compact $(RUNTIME_TEST_DIR)/test_compact.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_compact)
$(BIN_DIR)/test_checkpoint_wire: $(call CLOSURE,test_checkpoint_wire)
	sh scripts/compile-pas.sh test_checkpoint_wire $(BIN_DIR)/test_checkpoint_wire $(RUNTIME_TEST_DIR)/test_checkpoint_wire.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_checkpoint_wire)
$(BIN_DIR)/test_plan: $(call CLOSURE,test_plan)
	sh scripts/compile-pas.sh test_plan $(BIN_DIR)/test_plan $(RUNTIME_TEST_DIR)/test_plan.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_plan)
$(BIN_DIR)/test_retry: $(call CLOSURE,test_retry)
	sh scripts/compile-pas.sh test_retry $(BIN_DIR)/test_retry $(RUNTIME_TEST_DIR)/test_retry.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_retry)
$(BIN_DIR)/test_sched: $(call CLOSURE,test_sched)
	sh scripts/compile-pas.sh test_sched $(BIN_DIR)/test_sched $(RUNTIME_TEST_DIR)/test_sched.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_sched)
$(BIN_DIR)/test_workflow: $(call CLOSURE,test_workflow)
	sh scripts/compile-pas.sh test_workflow $(BIN_DIR)/test_workflow $(RUNTIME_TEST_DIR)/test_workflow.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_workflow)
$(BIN_DIR)/test_coord: $(call CLOSURE,test_coord)
	sh scripts/compile-pas.sh test_coord $(BIN_DIR)/test_coord $(RUNTIME_TEST_DIR)/test_coord.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_coord)
$(BIN_DIR)/test_parallel: $(call CLOSURE,test_parallel)
	sh scripts/compile-pas.sh test_parallel $(BIN_DIR)/test_parallel $(RUNTIME_TEST_DIR)/test_parallel.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_parallel)
$(BIN_DIR)/test_context_prompt: $(call CLOSURE,test_context_prompt)
	sh scripts/compile-pas.sh test_context_prompt $(BIN_DIR)/test_context_prompt $(RUNTIME_TEST_DIR)/test_context_prompt.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_context_prompt)
$(BIN_DIR)/test_journal: $(call CLOSURE,test_journal)
	sh scripts/compile-pas.sh test_journal $(BIN_DIR)/test_journal $(RUNTIME_TEST_DIR)/test_journal.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_journal)

# M10 hooks 注册表门测
test-hooks: dirs check-core $(BIN_DIR)/test_hooks
	timeout 600 $(BIN_DIR)/test_hooks
$(BIN_DIR)/test_hooks: $(call CLOSURE,test_hooks)
	sh scripts/compile-pas.sh test_hooks $(BIN_DIR)/test_hooks $(TEST_DIR)/test_hooks.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_hooks)

# M9 config 门测
test-config: dirs check-core $(BIN_DIR)/test_config
	timeout 600 $(BIN_DIR)/test_config
$(BIN_DIR)/test_config: $(call CLOSURE,test_config)
	sh scripts/compile-pas.sh test_config $(BIN_DIR)/test_config tests/config/test_config.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_config)

test-tui: dirs check-core test-tui-nested $(BIN_DIR)/test_tui_theme $(BIN_DIR)/test_scrollback $(BIN_DIR)/test_render $(BIN_DIR)/test_layout
	timeout 600 $(BIN_DIR)/test_tui_theme
	timeout 600 $(BIN_DIR)/test_scrollback
	timeout 600 $(BIN_DIR)/test_render
	timeout 600 $(BIN_DIR)/test_layout
$(BIN_DIR)/test_tui_theme: $(call CLOSURE,test_tui_theme)
	sh scripts/compile-pas.sh test_tui_theme $(BIN_DIR)/test_tui_theme tests/tui/test_tui_theme.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_tui_theme)
$(BIN_DIR)/test_scrollback: $(call CLOSURE,test_scrollback)
	sh scripts/compile-pas.sh test_scrollback $(BIN_DIR)/test_scrollback tests/tui/test_scrollback.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_scrollback)
$(BIN_DIR)/test_render: $(call CLOSURE,test_render)
	sh scripts/compile-pas.sh test_render $(BIN_DIR)/test_render tests/tui/test_render.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_render)
$(BIN_DIR)/test_layout: $(call CLOSURE,test_layout)
	sh scripts/compile-pas.sh test_layout $(BIN_DIR)/test_layout tests/tui/test_layout.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_layout)

# tui 嵌套套件（27 二进制；R836 提升为显式目标）：原内嵌于 $(BIN_DIR)/test_layout
# 文件规则 → test_layout 新鲜时整段跳过（覆盖面不稳定）；现为真实文件规则（编译走
# make 增量 SKIP）+ 显式目标（执行随 `make test-tui` 每次确定性真跑）。口径见
# docs/tui/tests/focused-gate.md 口径注记（R836 段）+ ROADMAP §8 R836 行。
$(BIN_DIR)/test_link: $(call CLOSURE,test_link)
	sh scripts/compile-pas.sh test_link $(BIN_DIR)/test_link tests/tui/test_link.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_link)
$(BIN_DIR)/test_img: $(call CLOSURE,test_img)
	sh scripts/compile-pas.sh test_img $(BIN_DIR)/test_img tests/tui/test_img.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_img)
$(BIN_DIR)/test_scroll: $(call CLOSURE,test_scroll)
	sh scripts/compile-pas.sh test_scroll $(BIN_DIR)/test_scroll tests/tui/test_scroll.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_scroll)
$(BIN_DIR)/test_modal: $(call CLOSURE,test_modal)
	sh scripts/compile-pas.sh test_modal $(BIN_DIR)/test_modal tests/tui/test_modal.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_modal)
$(BIN_DIR)/test_sessiontree: $(call CLOSURE,test_sessiontree)
	sh scripts/compile-pas.sh test_sessiontree $(BIN_DIR)/test_sessiontree tests/tui/test_sessiontree.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_sessiontree)
$(BIN_DIR)/test_selection: $(call CLOSURE,test_selection)
	sh scripts/compile-pas.sh test_selection $(BIN_DIR)/test_selection tests/tui/test_selection.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_selection)
$(BIN_DIR)/test_tree: $(call CLOSURE,test_tree)
	sh scripts/compile-pas.sh test_tree $(BIN_DIR)/test_tree tests/tui/test_tree.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_tree)
$(BIN_DIR)/test_tui_session: $(call CLOSURE,test_tui_session)
	sh scripts/compile-pas.sh test_tui_session $(BIN_DIR)/test_tui_session tests/tui/test_session.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_tui_session)
$(BIN_DIR)/test_tui_sel_session: $(call CLOSURE,test_tui_sel_session)
	sh scripts/compile-pas.sh test_tui_sel_session $(BIN_DIR)/test_tui_sel_session tests/tui/test_sel_session.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_tui_sel_session)
$(BIN_DIR)/test_lsp_client: $(call CLOSURE,test_lsp_client)
	sh scripts/compile-pas.sh test_lsp_client $(BIN_DIR)/test_lsp_client tests/tui/test_lsp_client.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_client)
test-lsp-client: $(BIN_DIR)/test_lsp_client
	timeout 600 $(BIN_DIR)/test_lsp_client
	timeout 60 python3 tests/tui/lsp/fake_server.py --selftest
$(BIN_DIR)/test_diagnostics: $(call CLOSURE,test_diagnostics)
	sh scripts/compile-pas.sh test_diagnostics $(BIN_DIR)/test_diagnostics tests/tui/test_diagnostics.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_diagnostics)
test-diagnostics: $(BIN_DIR)/test_diagnostics
	timeout 600 $(BIN_DIR)/test_diagnostics
$(BIN_DIR)/test_problems: $(call CLOSURE,test_problems)
	sh scripts/compile-pas.sh test_problems $(BIN_DIR)/test_problems tests/tui/test_problems.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_problems)
test-problems: $(BIN_DIR)/test_problems
	timeout 600 $(BIN_DIR)/test_problems
$(BIN_DIR)/test_lsp_session: $(call CLOSURE,test_lsp_session)
	sh scripts/compile-pas.sh test_lsp_session $(BIN_DIR)/test_lsp_session tests/tui/test_lsp_session.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_session)
test-lsp-session: $(BIN_DIR)/test_lsp_session
	timeout 600 $(BIN_DIR)/test_lsp_session
$(BIN_DIR)/test_lsp_assembly: $(call CLOSURE,test_lsp_assembly)
	sh scripts/compile-pas.sh test_lsp_assembly $(BIN_DIR)/test_lsp_assembly tests/tui/test_lsp_assembly.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_assembly)
test-lsp-assembly: $(BIN_DIR)/test_lsp_assembly
	timeout 600 $(BIN_DIR)/test_lsp_assembly
$(BIN_DIR)/test_lsp_requests: $(call CLOSURE,test_lsp_requests)
	sh scripts/compile-pas.sh test_lsp_requests $(BIN_DIR)/test_lsp_requests tests/tui/test_lsp_requests.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_requests)
test-lsp-requests: $(BIN_DIR)/test_lsp_requests
	timeout 600 $(BIN_DIR)/test_lsp_requests
$(BIN_DIR)/test_lsp_complete: $(call CLOSURE,test_lsp_complete)
	sh scripts/compile-pas.sh test_lsp_complete $(BIN_DIR)/test_lsp_complete tests/tui/test_lsp_complete.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_complete)
test-lsp-complete: $(BIN_DIR)/test_lsp_complete
	timeout 600 $(BIN_DIR)/test_lsp_complete
$(BIN_DIR)/test_lsp_wiring: $(call CLOSURE,test_lsp_wiring)
	sh scripts/compile-pas.sh test_lsp_wiring $(BIN_DIR)/test_lsp_wiring tests/tui/test_lsp_wiring.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_wiring)
test-lsp-wiring: $(BIN_DIR)/test_lsp_wiring
	timeout 600 $(BIN_DIR)/test_lsp_wiring
	timeout 600 $(BIN_DIR)/test_lsp_hover_wiring
	timeout 600 $(BIN_DIR)/test_lsp_hover_state
	timeout 600 $(BIN_DIR)/test_lsp_overlay_state
	timeout 600 $(BIN_DIR)/test_lsp_reference_state
	timeout 600 $(BIN_DIR)/test_lsp_signature_wiring
	timeout 600 $(BIN_DIR)/test_lsp_nav_wiring
	timeout 600 $(BIN_DIR)/test_lsp_complete_candidates
	timeout 600 $(BIN_DIR)/test_lsp_audit
	timeout 600 $(BIN_DIR)/test_lsp_outline_wiring
	timeout 600 $(BIN_DIR)/test_lsp_rename_wiring
	timeout 600 $(BIN_DIR)/test_lsp_actions
	timeout 600 $(BIN_DIR)/test_lsp_actions_wiring
	timeout 600 $(BIN_DIR)/test_lsp_functional
	timeout 600 $(BIN_DIR)/test_editor_commands
	timeout 600 $(BIN_DIR)/test_lsp_stability
	timeout 600 $(BIN_DIR)/test_lsp_semantics
	timeout 600 $(BIN_DIR)/test_lsp_semantics_wiring $(BIN_DIR)/test_editor_recovery $(BIN_DIR)/test_editor_ai_context $(BIN_DIR)/test_editor_ai_patch $(BIN_DIR)/test_editor_ai_review
$(BIN_DIR)/test_lsp_hover_wiring: $(call CLOSURE,test_lsp_hover_wiring)
	sh scripts/compile-pas.sh test_lsp_hover_wiring $(BIN_DIR)/test_lsp_hover_wiring tests/tui/test_lsp_hover_wiring.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_hover_wiring)
test-lsp-hover-wiring: $(BIN_DIR)/test_lsp_hover_wiring
	timeout 600 $(BIN_DIR)/test_lsp_hover_wiring
$(BIN_DIR)/test_lsp_hover_state: $(call CLOSURE,test_lsp_hover_state)
	sh scripts/compile-pas.sh test_lsp_hover_state $(BIN_DIR)/test_lsp_hover_state tests/tui/test_lsp_hover_state.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_hover_state)
test-lsp-hover-state: $(BIN_DIR)/test_lsp_hover_state
	timeout 600 $(BIN_DIR)/test_lsp_hover_state
$(BIN_DIR)/test_lsp_overlay_state: $(call CLOSURE,test_lsp_overlay_state)
	sh scripts/compile-pas.sh test_lsp_overlay_state $(BIN_DIR)/test_lsp_overlay_state tests/tui/test_lsp_overlay_state.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_overlay_state)
test-lsp-overlay-state: $(BIN_DIR)/test_lsp_overlay_state
	timeout 600 $(BIN_DIR)/test_lsp_overlay_state
$(BIN_DIR)/test_lsp_reference_state: $(call CLOSURE,test_lsp_reference_state)
	sh scripts/compile-pas.sh test_lsp_reference_state $(BIN_DIR)/test_lsp_reference_state tests/tui/test_lsp_reference_state.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_reference_state)
test-lsp-reference-state: $(BIN_DIR)/test_lsp_reference_state
	timeout 600 $(BIN_DIR)/test_lsp_reference_state
$(BIN_DIR)/test_editor_recovery: $(call CLOSURE,test_editor_recovery)
	sh scripts/compile-pas.sh test_editor_recovery $(BIN_DIR)/test_editor_recovery tests/tui/test_editor_recovery.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_editor_recovery)
test-editor-recovery: $(BIN_DIR)/test_editor_recovery
	timeout 600 $(BIN_DIR)/test_editor_recovery
$(BIN_DIR)/test_editor_ai_patch: $(call CLOSURE,test_editor_ai_patch)
	sh scripts/compile-pas.sh test_editor_ai_patch $(BIN_DIR)/test_editor_ai_patch tests/tui/test_editor_ai_patch.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_editor_ai_patch)
$(BIN_DIR)/test_editor_ai_queue: $(call CLOSURE,test_editor_ai_queue)
	sh scripts/compile-pas.sh test_editor_ai_queue $(BIN_DIR)/test_editor_ai_queue tests/tui/test_editor_ai_queue.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_editor_ai_queue)
test-editor-ai-queue: $(BIN_DIR)/test_editor_ai_queue
	timeout 600 $(BIN_DIR)/test_editor_ai_queue
test-editor-ai-patch: $(BIN_DIR)/test_editor_ai_patch
	timeout 600 $(BIN_DIR)/test_editor_ai_patch
$(BIN_DIR)/test_editor_ai_review: $(call CLOSURE,test_editor_ai_review)
	sh scripts/compile-pas.sh test_editor_ai_review $(BIN_DIR)/test_editor_ai_review tests/tui/test_editor_ai_review.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_editor_ai_review)
$(BIN_DIR)/test_editor_ai_multifile: $(call CLOSURE,test_editor_ai_multifile)
	sh scripts/compile-pas.sh test_editor_ai_multifile $(BIN_DIR)/test_editor_ai_multifile tests/tui/test_editor_ai_multifile.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_editor_ai_multifile)
test-editor-ai-multifile: $(BIN_DIR)/test_editor_ai_multifile
	timeout 600 $(BIN_DIR)/test_editor_ai_multifile
$(BIN_DIR)/test_editor_semantic_diff: $(call CLOSURE,test_editor_semantic_diff)
	sh scripts/compile-pas.sh test_editor_semantic_diff $(BIN_DIR)/test_editor_semantic_diff tests/tui/test_editor_semantic_diff.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_editor_semantic_diff)
test-editor-semantic-diff: $(BIN_DIR)/test_editor_semantic_diff
	timeout 600 $(BIN_DIR)/test_editor_semantic_diff
$(BIN_DIR)/test_editor_merge3: $(call CLOSURE,test_editor_merge3)
	sh scripts/compile-pas.sh test_editor_merge3 $(BIN_DIR)/test_editor_merge3 tests/tui/test_editor_merge3.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_editor_merge3)
test-editor-merge3: $(BIN_DIR)/test_editor_merge3
	timeout 600 $(BIN_DIR)/test_editor_merge3
$(BIN_DIR)/test_editor_fuzz: $(call CLOSURE,test_editor_fuzz)
	sh scripts/compile-pas.sh test_editor_fuzz $(BIN_DIR)/test_editor_fuzz tests/tui/test_editor_fuzz.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_editor_fuzz)
test-editor-ai-review: $(BIN_DIR)/test_editor_ai_review
	timeout 600 $(BIN_DIR)/test_editor_ai_review

# T8.1：随机编辑 / 不变量对拍（确定性种子，失败给最小复现；本地 20 万步 ≈1.5s）
test-editor-fuzz: $(BIN_DIR)/test_editor_fuzz
	timeout 600 $(BIN_DIR)/test_editor_fuzz
$(BIN_DIR)/test_editor_ai_context: $(call CLOSURE,test_editor_ai_context)
	sh scripts/compile-pas.sh test_editor_ai_context $(BIN_DIR)/test_editor_ai_context tests/tui/test_editor_ai_context.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_editor_ai_context)
test-editor-ai-context: $(BIN_DIR)/test_editor_ai_context
	timeout 600 $(BIN_DIR)/test_editor_ai_context
check-editor-ai-ui: code888
	timeout 120 python3 tests/tui/pty/ai_ask_probe.py $(abspath $(BIN_DIR)/code888)
check-editor-ai-patch-ui: code888
	timeout 120 python3 tests/tui/pty/ai_patch_probe.py $(abspath $(BIN_DIR)/code888)
check-editor-ai-diag-ui: code888
	timeout 120 python3 tests/tui/pty/ai_diag_probe.py $(abspath $(BIN_DIR)/code888)
check-editor-perf: editor-probe
	timeout 120 $(BIN_DIR)/editor_probe /dev/null --recovery-gate-bench
check-editor-look: code888
	timeout 120 python3 tests/tui/pty/look_toggle_probe.py $(abspath $(BIN_DIR)/code888)
check-editor-recovery: editor-probe
	bash tests/tui/recovery/run.sh 20
check-recovery-ui: code888 editor-probe
	timeout 120 python3 tests/tui/pty/recovery_ui_probe.py $(abspath $(BIN_DIR)/code888) $(abspath $(BIN_DIR)/editor_probe)
$(BIN_DIR)/test_lsp_signature_wiring: $(call CLOSURE,test_lsp_signature_wiring)
	sh scripts/compile-pas.sh test_lsp_signature_wiring $(BIN_DIR)/test_lsp_signature_wiring tests/tui/test_lsp_signature_wiring.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_signature_wiring)
test-lsp-signature-wiring: $(BIN_DIR)/test_lsp_signature_wiring
	timeout 600 $(BIN_DIR)/test_lsp_signature_wiring
$(BIN_DIR)/test_lsp_nav_wiring: $(call CLOSURE,test_lsp_nav_wiring)
	sh scripts/compile-pas.sh test_lsp_nav_wiring $(BIN_DIR)/test_lsp_nav_wiring tests/tui/test_lsp_nav_wiring.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_nav_wiring)
test-lsp-nav-wiring: $(BIN_DIR)/test_lsp_nav_wiring
	timeout 600 $(BIN_DIR)/test_lsp_nav_wiring
$(BIN_DIR)/test_lsp_complete_candidates: $(call CLOSURE,test_lsp_complete_candidates)
	sh scripts/compile-pas.sh test_lsp_complete_candidates $(BIN_DIR)/test_lsp_complete_candidates tests/tui/test_lsp_complete_candidates.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_complete_candidates)
test-lsp-complete-candidates: $(BIN_DIR)/test_lsp_complete_candidates
	timeout 600 $(BIN_DIR)/test_lsp_complete_candidates
$(BIN_DIR)/test_lsp_audit: $(call CLOSURE,test_lsp_audit)
	sh scripts/compile-pas.sh test_lsp_audit $(BIN_DIR)/test_lsp_audit tests/tui/test_lsp_audit.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_audit)
test-lsp-audit: $(BIN_DIR)/test_lsp_audit
	timeout 600 $(BIN_DIR)/test_lsp_audit
$(BIN_DIR)/test_lsp_outline_wiring: $(call CLOSURE,test_lsp_outline_wiring)
	sh scripts/compile-pas.sh test_lsp_outline_wiring $(BIN_DIR)/test_lsp_outline_wiring tests/tui/test_lsp_outline_wiring.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_outline_wiring)
test-lsp-outline-wiring: $(BIN_DIR)/test_lsp_outline_wiring
	timeout 600 $(BIN_DIR)/test_lsp_outline_wiring
$(BIN_DIR)/test_lsp_rename_wiring: $(call CLOSURE,test_lsp_rename_wiring)
	sh scripts/compile-pas.sh test_lsp_rename_wiring $(BIN_DIR)/test_lsp_rename_wiring tests/tui/test_lsp_rename_wiring.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_rename_wiring)
test-lsp-rename-wiring: $(BIN_DIR)/test_lsp_rename_wiring
	timeout 600 $(BIN_DIR)/test_lsp_rename_wiring
$(BIN_DIR)/test_lsp_actions: $(call CLOSURE,test_lsp_actions)
	sh scripts/compile-pas.sh test_lsp_actions $(BIN_DIR)/test_lsp_actions tests/tui/test_lsp_actions.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_actions)
test-lsp-actions: $(BIN_DIR)/test_lsp_actions
	timeout 600 $(BIN_DIR)/test_lsp_actions
$(BIN_DIR)/test_lsp_actions_wiring: $(call CLOSURE,test_lsp_actions_wiring)
	sh scripts/compile-pas.sh test_lsp_actions_wiring $(BIN_DIR)/test_lsp_actions_wiring tests/tui/test_lsp_actions_wiring.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_actions_wiring)
test-lsp-actions-wiring: $(BIN_DIR)/test_lsp_actions_wiring
	timeout 600 $(BIN_DIR)/test_lsp_actions_wiring
$(BIN_DIR)/test_lsp_functional: $(call CLOSURE,test_lsp_functional)
	sh scripts/compile-pas.sh test_lsp_functional $(BIN_DIR)/test_lsp_functional tests/tui/test_lsp_functional.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_functional)
test-lsp-functional: $(BIN_DIR)/test_lsp_functional
	timeout 600 $(BIN_DIR)/test_lsp_functional
$(BIN_DIR)/test_editor_commands: $(call CLOSURE,test_editor_commands)
	sh scripts/compile-pas.sh test_editor_commands $(BIN_DIR)/test_editor_commands tests/tui/test_editor_commands.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_editor_commands)
test-editor-commands: $(BIN_DIR)/test_editor_commands
	timeout 600 $(BIN_DIR)/test_editor_commands
$(BIN_DIR)/test_lsp_stability: $(call CLOSURE,test_lsp_stability)
	sh scripts/compile-pas.sh test_lsp_stability $(BIN_DIR)/test_lsp_stability tests/tui/test_lsp_stability.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_stability)
test-lsp-stability: $(BIN_DIR)/test_lsp_stability
	timeout 600 $(BIN_DIR)/test_lsp_stability
$(BIN_DIR)/test_lsp_semantics: $(call CLOSURE,test_lsp_semantics)
	sh scripts/compile-pas.sh test_lsp_semantics $(BIN_DIR)/test_lsp_semantics tests/tui/test_lsp_semantics.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_semantics)
test-lsp-semantics: $(BIN_DIR)/test_lsp_semantics
	timeout 600 $(BIN_DIR)/test_lsp_semantics
$(BIN_DIR)/test_lsp_semantics_wiring: $(call CLOSURE,test_lsp_semantics_wiring)
	sh scripts/compile-pas.sh test_lsp_semantics_wiring $(BIN_DIR)/test_lsp_semantics_wiring tests/tui/test_lsp_semantics_wiring.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_semantics_wiring)
test-lsp-semantics-wiring: $(BIN_DIR)/test_lsp_semantics_wiring
	timeout 600 $(BIN_DIR)/test_lsp_semantics_wiring

# T6.3 L8 / 卡片 §10.4.1 G3F：LSP 功能门（能力矩阵）。
# 逐能力起真 server（fake_server.py --mode cap-*），经 transport→client→bridge
# 全链跑通；矩阵缺格时 test_lsp_functional 末尾的覆盖断言会 Halt(1)。
# 先跑 Python 侧形状自检（30 模式：7 生命周期 + 23 能力），确保假 server 自身
# 的响应形状是对的，再跑 Pascal 端到端——顺序不能倒，否则 Pascal 门测会在
# 假 server 自身坏掉时给出误导性的失败点。
check-editor-lsp-functional: $(BIN_DIR)/test_lsp_functional
	timeout 60 python3 tests/tui/lsp/fake_server.py --selftest
	timeout 300 $(BIN_DIR)/test_lsp_functional

# T6.3 L8 / 卡片 T6.5：LSP 异常矩阵（生命周期 + 传输层故障）。
# 本卡只接能力列；异常矩阵归 T6.5，这里先把既有 T6.1 门测聚合起来，使
# `make check-editor-lsp` 立刻可用（不假装 T6.5 已完成）。
# T6.5 异常矩阵：8 格逐格断言 + 覆盖计数（缺格即 Halt(1)）+ 泄漏等价格。
# test_lsp_client 是能力级 47 腿，test_lsp_stability 是卡片要求的「异常矩阵」——
# 二者互补，都必须在 check-editor-lsp 里；卡片「测试 <= 60s」由 timeout 守。
check-editor-lsp: $(BIN_DIR)/test_lsp_client $(BIN_DIR)/test_lsp_requests $(BIN_DIR)/test_lsp_stability
	timeout 120 python3 tests/tui/lsp/fake_server.py --selftest
	timeout 600 $(BIN_DIR)/test_lsp_client
	timeout 600 $(BIN_DIR)/test_lsp_requests
	timeout 600 $(BIN_DIR)/test_lsp_stability
$(BIN_DIR)/test_lsp_locations: $(call CLOSURE,test_lsp_locations)
	sh scripts/compile-pas.sh test_lsp_locations $(BIN_DIR)/test_lsp_locations tests/tui/test_lsp_locations.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_locations)
test-lsp-locations: $(BIN_DIR)/test_lsp_locations
	timeout 600 $(BIN_DIR)/test_lsp_locations
$(BIN_DIR)/test_lsp_edits: $(call CLOSURE,test_lsp_edits)
	sh scripts/compile-pas.sh test_lsp_edits $(BIN_DIR)/test_lsp_edits tests/tui/test_lsp_edits.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_edits)
test-lsp-edits: $(BIN_DIR)/test_lsp_edits
	timeout 600 $(BIN_DIR)/test_lsp_edits
$(BIN_DIR)/test_lsp_symbols: $(call CLOSURE,test_lsp_symbols)
	sh scripts/compile-pas.sh test_lsp_symbols $(BIN_DIR)/test_lsp_symbols tests/tui/test_lsp_symbols.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_symbols)
test-lsp-symbols: $(BIN_DIR)/test_lsp_symbols
	timeout 600 $(BIN_DIR)/test_lsp_symbols
$(BIN_DIR)/test_lsp_hover: $(call CLOSURE,test_lsp_hover)
	sh scripts/compile-pas.sh test_lsp_hover $(BIN_DIR)/test_lsp_hover tests/tui/test_lsp_hover.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_hover)
test-lsp-hover: $(BIN_DIR)/test_lsp_hover
	timeout 600 $(BIN_DIR)/test_lsp_hover
$(BIN_DIR)/test_lsp_info: $(call CLOSURE,test_lsp_info)
	sh scripts/compile-pas.sh test_lsp_info $(BIN_DIR)/test_lsp_info tests/tui/test_lsp_info.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_lsp_info)
test-lsp-info: $(BIN_DIR)/test_lsp_info
	timeout 600 $(BIN_DIR)/test_lsp_info
$(BIN_DIR)/test_tui_blockrender: $(call CLOSURE,test_tui_blockrender)
	sh scripts/compile-pas.sh test_tui_blockrender $(BIN_DIR)/test_tui_blockrender tests/tui/test_blockrender.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_tui_blockrender)
$(BIN_DIR)/test_tui_mermaid: $(call CLOSURE,test_tui_mermaid)
	sh scripts/compile-pas.sh test_tui_mermaid $(BIN_DIR)/test_tui_mermaid tests/tui/test_mermaid.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_tui_mermaid)
$(BIN_DIR)/test_mermaid_worker: $(call CLOSURE,test_mermaid_worker)
	sh scripts/compile-pas.sh test_mermaid_worker $(BIN_DIR)/test_mermaid_worker tests/tui/test_mermaid_worker.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_mermaid_worker)
$(BIN_DIR)/test_tui_motion: $(call CLOSURE,test_tui_motion)
	sh scripts/compile-pas.sh test_tui_motion $(BIN_DIR)/test_tui_motion tests/tui/test_motion.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_tui_motion)
$(BIN_DIR)/test_tui_syntax: $(call CLOSURE,test_tui_syntax)
	sh scripts/compile-pas.sh test_tui_syntax $(BIN_DIR)/test_tui_syntax tests/tui/test_syntax.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_tui_syntax)
$(BIN_DIR)/test_tui_slash: $(call CLOSURE,test_tui_slash)
	sh scripts/compile-pas.sh test_tui_slash $(BIN_DIR)/test_tui_slash tests/tui/test_slash.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_tui_slash)
$(BIN_DIR)/test_tui_review: $(call CLOSURE,test_tui_review)
	sh scripts/compile-pas.sh test_tui_review $(BIN_DIR)/test_tui_review tests/tui/test_review.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_tui_review)
$(BIN_DIR)/test_complete: $(call CLOSURE,test_complete)
	sh scripts/compile-pas.sh test_complete $(BIN_DIR)/test_complete tests/tui/test_complete.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_complete)
$(BIN_DIR)/test_promptlib: $(call CLOSURE,test_promptlib)
	sh scripts/compile-pas.sh test_promptlib $(BIN_DIR)/test_promptlib tests/tui/test_promptlib.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_promptlib)
$(BIN_DIR)/test_app: $(call CLOSURE,test_app)
	sh scripts/compile-pas.sh test_app $(BIN_DIR)/test_app tests/tui/test_app.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_app)
$(BIN_DIR)/test_foldpersist: $(call CLOSURE,test_foldpersist)
	sh scripts/compile-pas.sh test_foldpersist $(BIN_DIR)/test_foldpersist tests/tui/test_foldpersist.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_foldpersist)
$(BIN_DIR)/test_memo: $(call CLOSURE,test_memo)
	sh scripts/compile-pas.sh test_memo $(BIN_DIR)/test_memo tests/tui/test_memo.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_memo)
$(BIN_DIR)/test_loop: $(call CLOSURE,test_loop)
	sh scripts/compile-pas.sh test_loop $(BIN_DIR)/test_loop tests/tui/test_loop.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_loop)
$(BIN_DIR)/test_input: $(call CLOSURE,test_input)
	sh scripts/compile-pas.sh test_input $(BIN_DIR)/test_input tests/tui/test_input.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_input)
$(BIN_DIR)/test_editor: $(call CLOSURE,test_editor)
	sh scripts/compile-pas.sh test_editor $(BIN_DIR)/test_editor tests/tui/test_editor.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_editor)
$(BIN_DIR)/test_editor_fold: $(call CLOSURE,test_editor_fold)
	sh scripts/compile-pas.sh test_editor_fold $(BIN_DIR)/test_editor_fold tests/tui/test_editor_fold.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_editor_fold)
$(BIN_DIR)/test_editor_buffers: $(call CLOSURE,test_editor_buffers)
	sh scripts/compile-pas.sh test_editor_buffers $(BIN_DIR)/test_editor_buffers tests/tui/test_editor_buffers.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_editor_buffers)
$(BIN_DIR)/test_editor_buffers_page: $(call CLOSURE,test_editor_buffers_page)
	sh scripts/compile-pas.sh test_editor_buffers_page $(BIN_DIR)/test_editor_buffers_page tests/tui/test_editor_buffers_page.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_editor_buffers_page)
$(BIN_DIR)/test_rowrender: $(call CLOSURE,test_rowrender)
	sh scripts/compile-pas.sh test_rowrender $(BIN_DIR)/test_rowrender tests/tui/test_rowrender.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_rowrender)

# R884 的 test_mermaid_worker 用真子进程自重入 build/bin/code888 --mermaid-render-child；
# 干净树若不先建 code888，该套件会等超时假红（R882 P1 收口实测）。
test-tui-nested: dirs check-core code888 $(BIN_DIR)/test_link $(BIN_DIR)/test_img $(BIN_DIR)/test_scroll $(BIN_DIR)/test_modal $(BIN_DIR)/test_sessiontree $(BIN_DIR)/test_selection $(BIN_DIR)/test_tree $(BIN_DIR)/test_tui_session $(BIN_DIR)/test_tui_sel_session $(BIN_DIR)/test_tui_blockrender $(BIN_DIR)/test_tui_mermaid $(BIN_DIR)/test_mermaid_worker $(BIN_DIR)/test_tui_motion $(BIN_DIR)/test_tui_syntax $(BIN_DIR)/test_tui_slash $(BIN_DIR)/test_tui_review $(BIN_DIR)/test_complete $(BIN_DIR)/test_promptlib $(BIN_DIR)/test_app $(BIN_DIR)/test_foldpersist $(BIN_DIR)/test_memo $(BIN_DIR)/test_loop $(BIN_DIR)/test_statusproc $(BIN_DIR)/test_input $(BIN_DIR)/test_runner $(BIN_DIR)/test_terminal $(BIN_DIR)/test_dirty $(BIN_DIR)/test_editor $(BIN_DIR)/test_editor_fold $(BIN_DIR)/test_editor_buffers $(BIN_DIR)/test_editor_buffers_page $(BIN_DIR)/test_rowrender $(BIN_DIR)/test_lsp_client $(BIN_DIR)/test_diagnostics $(BIN_DIR)/test_problems $(BIN_DIR)/test_lsp_session $(BIN_DIR)/test_lsp_assembly $(BIN_DIR)/test_lsp_requests $(BIN_DIR)/test_lsp_complete $(BIN_DIR)/test_lsp_hover $(BIN_DIR)/test_lsp_info $(BIN_DIR)/test_lsp_wiring $(BIN_DIR)/test_lsp_locations $(BIN_DIR)/test_lsp_edits $(BIN_DIR)/test_lsp_symbols $(BIN_DIR)/test_lsp_hover_wiring $(BIN_DIR)/test_lsp_hover_state $(BIN_DIR)/test_lsp_overlay_state $(BIN_DIR)/test_lsp_reference_state $(BIN_DIR)/test_lsp_signature_wiring $(BIN_DIR)/test_lsp_nav_wiring $(BIN_DIR)/test_lsp_complete_candidates $(BIN_DIR)/test_lsp_audit $(BIN_DIR)/test_lsp_outline_wiring $(BIN_DIR)/test_lsp_rename_wiring $(BIN_DIR)/test_lsp_actions $(BIN_DIR)/test_lsp_actions_wiring $(BIN_DIR)/test_lsp_functional $(BIN_DIR)/test_editor_commands $(BIN_DIR)/test_lsp_stability $(BIN_DIR)/test_lsp_semantics $(BIN_DIR)/test_lsp_semantics_wiring $(BIN_DIR)/test_editor_recovery $(BIN_DIR)/test_editor_ai_context $(BIN_DIR)/test_editor_ai_queue $(BIN_DIR)/test_editor_ai_patch $(BIN_DIR)/test_editor_ai_review $(BIN_DIR)/test_editor_ai_multifile $(BIN_DIR)/test_editor_semantic_diff $(BIN_DIR)/test_editor_merge3 $(BIN_DIR)/test_editor_fuzz
	timeout 600 $(BIN_DIR)/test_link
	timeout 600 $(BIN_DIR)/test_img
	timeout 600 $(BIN_DIR)/test_scroll
	timeout 600 $(BIN_DIR)/test_modal
	timeout 600 $(BIN_DIR)/test_sessiontree
	timeout 600 $(BIN_DIR)/test_selection
	timeout 600 $(BIN_DIR)/test_tree
	timeout 600 $(BIN_DIR)/test_tui_session
	timeout 600 $(BIN_DIR)/test_tui_sel_session
	timeout 600 $(BIN_DIR)/test_tui_blockrender
	timeout 600 $(BIN_DIR)/test_tui_mermaid
	timeout 600 $(BIN_DIR)/test_mermaid_worker
	timeout 600 $(BIN_DIR)/test_tui_motion
	timeout 600 $(BIN_DIR)/test_tui_syntax
	timeout 600 $(BIN_DIR)/test_tui_slash
	timeout 600 $(BIN_DIR)/test_tui_review
	timeout 600 $(BIN_DIR)/test_complete
	timeout 600 $(BIN_DIR)/test_promptlib
	timeout 600 $(BIN_DIR)/test_app
	timeout 600 $(BIN_DIR)/test_foldpersist
	timeout 600 $(BIN_DIR)/test_memo
	timeout 600 $(BIN_DIR)/test_loop
	timeout 600 $(BIN_DIR)/test_statusproc
	timeout 600 $(BIN_DIR)/test_input
	timeout 600 $(BIN_DIR)/test_runner
	timeout 600 $(BIN_DIR)/test_terminal
	timeout 600 $(BIN_DIR)/test_dirty
	timeout 600 $(BIN_DIR)/test_editor
	timeout 600 $(BIN_DIR)/test_editor_fold
	timeout 600 $(BIN_DIR)/test_editor_buffers
	timeout 600 $(BIN_DIR)/test_editor_buffers_page
	timeout 600 $(BIN_DIR)/test_rowrender
	timeout 600 $(BIN_DIR)/test_lsp_client
	timeout 600 $(BIN_DIR)/test_diagnostics
	timeout 600 $(BIN_DIR)/test_problems
	timeout 600 $(BIN_DIR)/test_lsp_session
	timeout 600 $(BIN_DIR)/test_lsp_assembly
	timeout 600 $(BIN_DIR)/test_lsp_requests
	timeout 600 $(BIN_DIR)/test_lsp_complete
	timeout 600 $(BIN_DIR)/test_lsp_hover
	timeout 600 $(BIN_DIR)/test_lsp_info
	timeout 600 $(BIN_DIR)/test_lsp_wiring
	timeout 600 $(BIN_DIR)/test_lsp_locations
	timeout 600 $(BIN_DIR)/test_lsp_edits
	timeout 600 $(BIN_DIR)/test_lsp_symbols
	timeout 600 $(BIN_DIR)/test_editor_ai_context
	timeout 600 $(BIN_DIR)/test_editor_ai_queue
	timeout 600 $(BIN_DIR)/test_editor_ai_patch
	timeout 600 $(BIN_DIR)/test_editor_ai_review
	timeout 600 $(BIN_DIR)/test_editor_ai_multifile
	timeout 600 $(BIN_DIR)/test_editor_semantic_diff
	timeout 600 $(BIN_DIR)/test_editor_merge3
	timeout 600 $(BIN_DIR)/test_editor_fuzz


test-statusproc: dirs check-core $(BIN_DIR)/test_statusproc
	timeout 600 $(BIN_DIR)/test_statusproc
$(BIN_DIR)/test_statusproc: $(call CLOSURE,test_statusproc)
	sh scripts/compile-pas.sh test_statusproc $(BIN_DIR)/test_statusproc tests/tui/test_statusproc.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_statusproc)

test-runner: dirs check-core $(BIN_DIR)/test_runner
	timeout 600 $(BIN_DIR)/test_runner
$(BIN_DIR)/test_runner: $(call CLOSURE,test_runner)
	sh scripts/compile-pas.sh test_runner $(BIN_DIR)/test_runner tests/tui/test_runner.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_runner)

test-terminal: dirs check-core $(BIN_DIR)/test_terminal
	timeout 600 $(BIN_DIR)/test_terminal
$(BIN_DIR)/test_terminal: $(call CLOSURE,test_terminal)
	sh scripts/compile-pas.sh test_terminal $(BIN_DIR)/test_terminal tests/tui/test_terminal.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_terminal)

test-dirty: dirs check-core $(BIN_DIR)/test_dirty
	timeout 600 $(BIN_DIR)/test_dirty
$(BIN_DIR)/test_dirty: $(call CLOSURE,test_dirty)
	sh scripts/compile-pas.sh test_dirty $(BIN_DIR)/test_dirty tests/tui/test_dirty.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_dirty)

# R-series L5 重入开关透传（缺席即 Skip，默认零加时；置值即跑真检查）：
# CODE888_TEST_HUB_URL / CODE888_TEST_CROSS_HOST / CODE888_TEST_QUIC_FACADE /
# CODE888_TEST_CHAOS / CODE888_TEST_TENANT_SCALE / CODE888_TEST_AUDIT_DB，
# 另 CODE888_TEST_SLOW=1 放宽停机静默窗（慢机档）。环境继承自动透传，此处显式 export 备查。
export CODE888_TEST_HUB_URL CODE888_TEST_CROSS_HOST CODE888_TEST_QUIC_FACADE CODE888_TEST_CHAOS CODE888_TEST_TENANT_SCALE CODE888_TEST_AUDIT_DB CODE888_TEST_SLOW CODE888_TEST_LAN_IP CODE888_TEST_CROSS_HOST_TOKEN

test-server: dirs check-core $(BIN_DIR)/test_rpc $(BIN_DIR)/test_transport $(BIN_DIR)/test_agent $(BIN_DIR)/test_daemon $(BIN_DIR)/test_diag_profile $(BIN_DIR)/test_superset $(BIN_DIR)/test_http $(BIN_DIR)/test_loopback_freeze $(BIN_DIR)/test_server_sessions $(BIN_DIR)/test_notify $(BIN_DIR)/test_daemon_status
	timeout 600 $(BIN_DIR)/test_rpc
	timeout 600 $(BIN_DIR)/test_transport
	timeout 600 $(BIN_DIR)/test_agent
	timeout 600 $(BIN_DIR)/test_daemon
	timeout 600 $(BIN_DIR)/test_diag_profile
	timeout 600 $(BIN_DIR)/test_superset
	timeout 600 $(BIN_DIR)/test_http
	timeout 600 $(BIN_DIR)/test_loopback_freeze
	timeout 600 $(BIN_DIR)/test_server_sessions
	timeout 600 $(BIN_DIR)/test_notify
	timeout 600 $(BIN_DIR)/test_daemon_status
$(BIN_DIR)/test_server_sessions: $(call CLOSURE,test_server_sessions)
	sh scripts/compile-pas.sh test_server_sessions $(BIN_DIR)/test_server_sessions $(SERVER_TEST_DIR)/test_sessions.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_server_sessions)
$(BIN_DIR)/test_notify: $(call CLOSURE,test_notify)
	sh scripts/compile-pas.sh test_notify $(BIN_DIR)/test_notify $(SERVER_TEST_DIR)/test_notify.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_notify)
$(BIN_DIR)/test_server_tls: $(call CLOSURE,test_server_tls)
	sh scripts/compile-pas.sh test_server_tls $(BIN_DIR)/test_server_tls $(SERVER_TEST_DIR)/test_server_tls.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_server_tls)
$(BIN_DIR)/test_daemon_status: $(call CLOSURE,test_daemon_status)
	sh scripts/compile-pas.sh test_daemon_status $(BIN_DIR)/test_daemon_status $(SERVER_TEST_DIR)/test_daemon_status.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_daemon_status)
$(BIN_DIR)/test_rpc: $(call CLOSURE,test_rpc)
	sh scripts/compile-pas.sh test_rpc $(BIN_DIR)/test_rpc $(SERVER_TEST_DIR)/test_rpc.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_rpc)
$(BIN_DIR)/test_transport: $(call CLOSURE,test_transport)
	sh scripts/compile-pas.sh test_transport $(BIN_DIR)/test_transport $(SERVER_TEST_DIR)/test_transport.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_transport)
$(BIN_DIR)/test_agent: $(call CLOSURE,test_agent)
	sh scripts/compile-pas.sh test_agent $(BIN_DIR)/test_agent $(SERVER_TEST_DIR)/test_agent.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_agent)
$(BIN_DIR)/test_daemon: $(call CLOSURE,test_daemon)
	sh scripts/compile-pas.sh test_daemon $(BIN_DIR)/test_daemon $(SERVER_TEST_DIR)/test_daemon.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_daemon)
$(BIN_DIR)/test_superset: $(call CLOSURE,test_superset)
	sh scripts/compile-pas.sh test_superset $(BIN_DIR)/test_superset $(SERVER_TEST_DIR)/test_superset.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_superset)
$(BIN_DIR)/test_http: $(call CLOSURE,test_http)
	sh scripts/compile-pas.sh test_http $(BIN_DIR)/test_http $(SERVER_TEST_DIR)/test_http.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_http)
$(BIN_DIR)/test_loopback_freeze: $(call CLOSURE,test_loopback_freeze)
	sh scripts/compile-pas.sh test_loopback_freeze $(BIN_DIR)/test_loopback_freeze $(SERVER_TEST_DIR)/test_loopback_freeze.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_loopback_freeze)
$(BIN_DIR)/test_diag_profile: $(call CLOSURE,test_diag_profile)
	sh scripts/compile-pas.sh test_diag_profile $(BIN_DIR)/test_diag_profile $(SERVER_TEST_DIR)/test_diag_profile.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_diag_profile)

# version 常量单源门测（pin：值漂移即红）
test-version: dirs check-core $(BIN_DIR)/test_version
	timeout 600 $(BIN_DIR)/test_version
$(BIN_DIR)/test_version: $(call CLOSURE,test_version)
	sh scripts/compile-pas.sh test_version $(BIN_DIR)/test_version $(ROOT)/tests/version/test_version.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_version)

# promptlib 常量词库契约门测（tui 消费侧 test_promptlib 之外）
test-promptlib-contract: dirs check-core $(BIN_DIR)/test_promptlib_contract
	timeout 600 $(BIN_DIR)/test_promptlib_contract
$(BIN_DIR)/test_promptlib_contract: $(call CLOSURE,test_promptlib_contract)
	sh scripts/compile-pas.sh test_promptlib_contract $(BIN_DIR)/test_promptlib_contract $(ROOT)/tests/promptlib/test_promptlib_contract.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_promptlib_contract)

# worktree.util 无状态工具函数契约门测
test-worktree-util: dirs check-core $(BIN_DIR)/test_worktree_util
	timeout 600 $(BIN_DIR)/test_worktree_util
$(BIN_DIR)/test_worktree_util: $(call CLOSURE,test_worktree_util)
	sh scripts/compile-pas.sh test_worktree_util $(BIN_DIR)/test_worktree_util $(WS_TEST_DIR)/worktree.util/test_worktree_util.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_worktree_util)

# worktree.store 注册表契约缝隙门测（CRUD/集成由 test-worktree 覆盖）
test-worktree-store: dirs check-core $(BIN_DIR)/test_worktree_store
	timeout 600 $(BIN_DIR)/test_worktree_store
$(BIN_DIR)/test_worktree_store: $(call CLOSURE,test_worktree_store)
	sh scripts/compile-pas.sh test_worktree_store $(BIN_DIR)/test_worktree_store $(WS_TEST_DIR)/worktree.store/test_worktree_store.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_worktree_store)

# 轻门：仅聚合 test-* 单元门测 + 静态守护，不含 bench/smoke/e2e 重型
# 全量锁：无 TEST_ONLY 的裸 make test 视为全量，默认拒绝，需 FULL=1；子集经 TEST_ONLY/MOD 通道畅通。
# 覆盖感知：TEST_ONLY 覆盖全集（词数>=TEST_ALL）仍视为全量，需 FULL=1；test-inner/test-full-inner 经最左 guard 伪目标直调同锁（gen-test-count 认目标行前置依赖，守卫放配方会失明）。
test:
	@if [ -z "$(strip $(TEST_ONLY))" ] && [ -z "$(strip $(MOD))" ]; then sh scripts/full-guard.sh test; fi
	@if [ -n "$(strip $(TEST_ONLY))" ]; then nsel=$$(echo "$(TEST_SELECTED)" | wc -w); nall=$$(echo "$(TEST_ALL)" | wc -w); if [ "$$nsel" -ge "$$nall" ]; then sh scripts/full-guard.sh test full-coverage; fi; fi
	@$(MAKE) --no-print-directory FULL=$(FULL) test-inner
test-inner: guard-test-inner $(TEST_SELECTED) check-modules check-duplication check-test-tempdir check-core-resolve-single check-release-filter docs-check check-core-negatives
	@sh scripts/gen-test-count.sh --check
guard-test-inner:
	@if [ -z "$(strip $(TEST_ONLY))" ]; then sh scripts/full-guard.sh test test-inner; else nsel=$$(echo "$(TEST_SELECTED)" | wc -w); nall=$$(echo "$(TEST_ALL)" | wc -w); if [ "$$nsel" -ge "$$nall" ]; then sh scripts/full-guard.sh test test-inner-full-coverage; fi; fi

# 日常通道：模块子集过滤（已向后兼容 TEST_ONLY）+ 秒级快跑 + 受控并行（编译仍串行）
test-quick:
	@if [ -z "$(strip $(MOD))" ]; then echo "test-quick: need MOD=<module> (e.g. MOD=protocol)" >&2; exit 1; fi
	@$(MAKE) --no-print-directory FULL=$(FULL) test TEST_ONLY="$(MOD)"
test-parallel:
	@if [ -z "$(strip $(MOD))" ]; then echo "test-parallel: need MOD=<module>" >&2; exit 1; fi
	@case "$(JOBS)" in ''|*[!0-9]*) echo "test-parallel: illegal JOBS='$(JOBS)' (need 1..8)" >&2; exit 1;; esac
	@if [ "$(JOBS)" -lt 1 ] || [ "$(JOBS)" -gt 8 ]; then echo "test-parallel: illegal JOBS='$(JOBS)' (need 1..8)" >&2; exit 1; fi
	@echo "test-parallel: MOD=$(MOD) JOBS=$(JOBS) (run serially under lock; compile stays serial)"
	@$(MAKE) --no-print-directory FULL=$(FULL) test TEST_ONLY="$(MOD)"
check:
	@sh scripts/full-guard.sh check
	@$(MAKE) --no-print-directory FULL=$(FULL) check-modules check-duplication check-test-tempdir check-core-resolve-single check-release-filter check-turn-phase-contract docs-check check-core-negatives check-editor-structure check-web-ui check-config-docs check-protocol-schema check-error-catalog check-daemon-lifecycle check-install-channels check-cli-docs check-usage check-bg check-acp
check-full: check
check-quick:
	@$(MAKE) --no-print-directory check-modules

# 重门：轻门 + 重型（bench-check 双轨 + smoke-tui + check-idle-cpu + check-server-e2e + stress 钉子；耗时抖动仅此承担）
# G16 lane 裁决（T8.5 2026-11-11 更新，与实际一致）：check-tui-pixels/resize/snapshots
# 与 check-tui-pty 全量（65 tmux 场景、约 120s）留 test-full 之外，由 release-check
# 显式调用；**快速子集 check-tui-pty-fast（3 编辑器场景、≤30s）已常驻
# test-full-inner**。场景单源 tests/tui/pty/*.yaml（68 个）。
test-full:
	@sh scripts/full-guard.sh test test-full
	@$(MAKE) --no-print-directory FULL=$(FULL) test-full-inner
test-full-inner: guard-test-full-inner test bench-check check-editor-1m smoke-tui check-tui-pty-fast check-idle-cpu check-cli-contract check-cli-docs check-usage check-bg check-acp check-config-docs check-protocol-schema check-error-catalog check-daemon-lifecycle check-codelink-anchors check-server-e2e check-approval-decide check-daemon-provider-boundary check-tool-writes-file check-real-llm-wire check-provider-config-wire check-tui-provider-config-wire check-crash-matrix stress-setmeta check-cancel-feeder
guard-test-full-inner:
	@sh scripts/full-guard.sh test test-full-inner

# 分层审查回归门测（逐单元审计实锤修复钉子测试）
test-review: dirs check-core $(BIN_DIR)/test_review_fixes
	timeout 600 $(BIN_DIR)/test_review_fixes
$(BIN_DIR)/test_review_fixes: $(call CLOSURE,test_review_fixes)
	sh scripts/compile-pas.sh test_review_fixes $(BIN_DIR)/test_review_fixes $(ROOT)/tests/review/test_review_fixes.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_review_fixes)

# Phase 1 微基准 — nextpas.core.bench
# 短跑默认；加长: make bench-phase1 BENCH_MIN_MS=1000
# 单元目录隔离（lib-bench）：bench 引用 core bench.report 等重型单元，
# 与测试共享 lib 时 ppcx64 在 bench.report 处内部 AV 崩溃（见 test-full 日志），
# 独立 -FU 后稳定复现；门测行为不变。
bench-phase1-bin: dirs check-core
	sh scripts/compile-pas.sh bench_phase1 $(BIN_DIR)/bench_phase1 $(BENCH_DIR)/bench_phase1.lpr $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) -Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) -- $(call CLOSURE,bench_phase1)
bench-phase1: bench-phase1-bin
	@sh scripts/full-guard.sh bench bench-phase1
	BENCH_MIN_MS=$(or $(BENCH_MIN_MS),200) $(BIN_DIR)/bench_phase1

# 并发调度专项基准（D37/E1-E3；快跑无 git 夹具；G16 结论见 docs/remediation.md：
# sched.* 五行已由 bench_phase1 同函数体输出经 bench-check 门断言，本二进制仅快跑取数，不重复进门）
bench-sched-bin: dirs check-core
	sh scripts/compile-pas.sh bench_sched $(BIN_DIR)/bench_sched $(ROOT)/benchmarks/sched/bench_sched.lpr $(FPC_FLAGS) -- $(call CLOSURE,bench_sched)
bench-sched: bench-sched-bin
	@sh scripts/full-guard.sh bench bench-sched
	BENCH_MIN_MS=$(or $(BENCH_MIN_MS),200) $(BIN_DIR)/bench_sched

# T-16 会话打开基准（cold/reopen；夹具 1k/10k/63k/100k 确定性生成）。
# 运行器自编译（per-target 闭包）并按 BENCH_SAMPLES≥5 取中位，日志落 build/logs/；
# BENCH_BIG=1 放行 >100k 巨型夹具。阈值标定归 T-17（此处只保证可跑 + 基线数值）。
BENCH_SIZES ?= 63k
BENCH_CASES ?= cold,reopen
bench-session-open: dirs check-core
	@sh scripts/full-guard.sh bench bench-session-open
	sh benchmarks/session/run_bench_open.sh $(BENCH_SIZES) $(BENCH_CASES)

# T-15 会话索引十万行（生产查找路径 GATE-1000；三行：分页首面 50 / 生产查找
# 50 帽 / 事件分页）。夹具运行时自建，完整性门前后各一次；输出含 BENCHSTAT
# p50/p95/p99 行（IBenchResults 显式消费，T-17 标定口径）。
bench-session-index-bin: dirs check-core
	sh scripts/compile-pas.sh bench_session_index $(BIN_DIR)/bench_session_index $(ROOT)/benchmarks/session/bench_session_index.lpr $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) -Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) -- $(call CLOSURE,bench_session_index)
bench-session-index: bench-session-index-bin
	@sh scripts/full-guard.sh bench bench-session-index
	BENCH_MIN_MS=$(or $(BENCH_MIN_MS),200) $(BIN_DIR)/bench_session_index

# R937 外发脱敏扫描基准（core.bench 单源；干净/含密钥双语料 + 终态完整性门；
# 输出 BENCHSTAT 行，供 scripts/bench-check.sh 标定表读取）。
bench-redact-bin: dirs check-core
	sh scripts/compile-pas.sh bench_redact $(BIN_DIR)/bench_redact $(ROOT)/benchmarks/shared/bench_redact.lpr $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) -Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) -- $(call CLOSURE,bench_redact)
bench-redact: bench-redact-bin
	@sh scripts/full-guard.sh bench bench-redact
	BENCH_MIN_MS=$(or $(BENCH_MIN_MS),200) $(BIN_DIR)/bench_redact

# T-14：TUI 首帧/加载门禁（真 PTY 三档 × N 轮；探针自带阈值 + bench 双层门）。
# 依赖 code888 与夹具生成器；夹具落临时目录（--fixtures 可复用），不写用户 HOME。
TUI_LOAD_ROUNDS ?= 5
TUI_LOAD_SIZES ?= empty,12,63k
$(BIN_DIR)/gen_session_fixture: $(call CLOSURE,gen_session_fixture)
	sh scripts/compile-pas.sh gen_session_fixture $(BIN_DIR)/gen_session_fixture $(ROOT)/benchmarks/session/gen_session_fixture.lpr $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) -Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) -- $(call CLOSURE,gen_session_fixture)

gen-session-fixture: $(BIN_DIR)/gen_session_fixture

tui-load-gate: code888 gen-session-fixture
	@sh scripts/full-guard.sh bench tui-load-gate
	@mkdir -p $(BUILD)/logs
	python3 probes/tui_load_gate.py --rounds $(TUI_LOAD_ROUNDS) --sizes $(TUI_LOAD_SIZES) --bench-out $(BUILD)/logs/tui-load-bench.txt --json $(BUILD)/logs/tui-load-gate.json
	@sh scripts/bench-check.sh < $(BUILD)/logs/tui-load-bench.txt

# T10 bench 分级（目标 8）：重型波形手动档，不进默认门（秒级波动见 N11/C8.1 注记）。
# 全波形（BENCH_FAST 为空）+ bench_sched 全量；输出落 build/bench-slow.log 备查；
# 参考阈值见 benchmarks/bench-slow-thresholds.txt（备查，不进门）。
bench-slow: bench-turn-bin bench-turn-real-bin bench-reactor-bin bench-sched-bin
	@sh scripts/full-guard.sh bench bench-slow
	@mkdir -p $(BUILD)
	@echo "== bench_turn (full waveforms) ==" | tee $(BUILD)/bench-slow.log
	@$(BIN_DIR)/bench_turn 2>&1 | tee -a $(BUILD)/bench-slow.log
	@echo "== bench_turn_real (full waveforms, local SSE) ==" | tee -a $(BUILD)/bench-slow.log
	@$(BIN_DIR)/bench_turn_real 2>&1 | tee -a $(BUILD)/bench-slow.log
	@echo "== bench_reactor (256 conns) ==" | tee -a $(BUILD)/bench-slow.log
	@$(BIN_DIR)/bench_reactor $(or $(REACTOR_CONNS),256) $(or $(REACTOR_REQS),4) $(or $(REACTOR_WORKERS),8) 2>&1 | tee -a $(BUILD)/bench-slow.log
	@echo "== bench_sched (full) ==" | tee -a $(BUILD)/bench-slow.log
	@BENCH_MIN_MS=$(or $(BENCH_MIN_MS),200) $(BIN_DIR)/bench_sched 2>&1 | tee -a $(BUILD)/bench-slow.log
	@echo "bench-slow: log at $(BUILD)/bench-slow.log (reference only, not gated)"

# 并发 turn 压测（C8 决策依据：实测 D37 的 kSchedGlobalMaxRunning=16 够不够用。
# N 个 session 各发一个异步 turn，采样 turn 池 PoolPending/PoolStarted 峰值；
# 读数取自 core 池自身计数器。可选参：BENCH_TURN_N 并发数 BENCH_TURN_DELAY_MS
# fake 延迟 BENCH_TURN_POOL 池上限）
# N11：TBench 快体（turn.Stats.snapshot + turn.Gate.acquire-release）随二进制
# 同发，iters 行走 bench-check 双层门；重型波形秒级波动不进门，
# bench-check 以 BENCH_FAST=1 跳波形只跑快体。
TURN_BENCH_DIR = $(ROOT)/benchmarks/turn
bench-turn-bin: dirs check-core
	sh scripts/compile-pas.sh bench_turn $(BIN_DIR)/bench_turn $(TURN_BENCH_DIR)/bench_turn.lpr $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) -Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) -Fu$(SERVER_TEST_DIR) -- $(call CLOSURE,bench_turn)
bench-turn: bench-turn-bin
	@sh scripts/full-guard.sh bench bench-turn
	$(BIN_DIR)/bench_turn

# 真实出站 HTTP 路径的并发 turn 基准（C8.1/goal）：turn 经 core 真实 H1 客户端
# 打本地 SSE 端点 ⇒ 真实 feeder 线程被创建，分别报 turn 池 / feeder / 进程 OS
# 线程三层峰值。可选参：BENCH_N 并发 BENCH_DELAY_MS 帧间延迟 BENCH_POOL 池上限）
# N11：TBench 快体（turn.Feeder.live-read + turn.AsyncPending.snapshot）同上，
# 本地 SSE 端点，不触公网；bench-check 以 BENCH_FAST=1 只跑快体。
bench-turn-real-bin: dirs check-core
	sh scripts/compile-pas.sh bench_turn_real $(BIN_DIR)/bench_turn_real $(TURN_BENCH_DIR)/bench_turn_real.lpr $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) -Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) -Fu$(SERVER_TEST_DIR) -Fu$(TURN_BENCH_DIR) -- $(call CLOSURE,bench_turn_real)
bench-turn-real: bench-turn-real-bin
	@sh scripts/full-guard.sh bench bench-turn-real
	$(BIN_DIR)/bench_turn_real

# reactor 高并发基准（C1-C5 架构答卷：1 reactor + 固定池承载 N 并发连接，
# 线程数有界；对比 grok-build 912 线程。可选参：连接数 每连接请求数 池上限）
# N11：TBench 快体（reactor.Pool.peak-workers）同上；bench-check 以 BENCH_FAST=1 只跑快体。
REACTOR_BENCH_DIR = $(ROOT)/benchmarks/reactor
bench-reactor-bin: dirs check-core
	sh scripts/compile-pas.sh bench_reactor $(BIN_DIR)/bench_reactor $(REACTOR_BENCH_DIR)/bench_reactor.lpr $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) -Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) -- $(call CLOSURE,bench_reactor)
bench-reactor: bench-reactor-bin
	@sh scripts/full-guard.sh bench bench-reactor
	$(BIN_DIR)/bench_reactor $(or $(REACTOR_CONNS),256) $(or $(REACTOR_REQS),4) $(or $(REACTOR_WORKERS),8)

# MC3 活动视图纯基准（无 daemon/连接；连接面另刀）
bench-activity-bin: dirs check-core
	sh scripts/compile-pas.sh bench_activity $(BIN_DIR)/bench_activity $(CURDIR)/benchmarks/activity/bench_activity.lpr $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) -Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) -- $(call CLOSURE,bench_activity)
bench-activity: bench-activity-bin
	@sh scripts/full-guard.sh bench bench-activity
	$(BIN_DIR)/bench_activity

# MC3 连接面预算基准（1/2/8/32 连接；真 socket + 生产 daemon 装配；
# 与 bench_turn 同夹具 -Fu$(SERVER_TEST_DIR) 取 test_daemon_fixture）
bench-activity-conn-bin: dirs check-core
	sh scripts/compile-pas.sh bench_activity_conn $(BIN_DIR)/bench_activity_conn $(CURDIR)/benchmarks/activity/bench_activity_conn.lpr $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) -Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) -Fu$(SERVER_TEST_DIR) -- $(call CLOSURE,bench_activity_conn)
bench-activity-conn: bench-activity-conn-bin
	@sh scripts/full-guard.sh bench bench-activity-conn
	$(BIN_DIR)/bench_activity_conn

# E-EDITOR3 T4 编辑页 bench 夹具（确定性生成器；产物 build/fixtures/ gitignored
# 不入仓）：已存在且 --check 通过即复用，不重生成；缺失/漂移才重生成。
bench-fixtures:
	@mkdir -p $(BUILD)/fixtures
	@if python3 $(ROOT)/tests/tui/fixtures/gen_page_frame_fixture.py --lines 10000 --bytes 249856 --check $(BUILD)/fixtures/e3-10k-244k.txt >/dev/null 2>&1; then \
	  echo "bench-fixtures: e3-10k-244k.txt reuse (check PASS)"; \
	else \
	  python3 $(ROOT)/tests/tui/fixtures/gen_page_frame_fixture.py --lines 10000 --bytes 249856 --out $(BUILD)/fixtures/e3-10k-244k.txt; \
	fi
	@if python3 $(ROOT)/tests/tui/fixtures/gen_page_frame_fixture.py --lines 10000 --bytes 986112 --check $(BUILD)/fixtures/e3-963k.txt >/dev/null 2>&1; then \
	  echo "bench-fixtures: e3-963k.txt reuse (check PASS)"; \
	else \
	  python3 $(ROOT)/tests/tui/fixtures/gen_page_frame_fixture.py --lines 10000 --bytes 986112 --out $(BUILD)/fixtures/e3-963k.txt; \
	fi

# R882 T1.1 编辑器固定夹具（确定性生成器 + 提交的 bytes/sha256 清单；
# 产物 build/fixtures/ gitignored 不入仓）。editor-fixtures = 生成并校验，
# check-editor-fixtures = 只校验（CI 用，缺产物即红）。
editor-fixtures: dirs
	@sh scripts/gen-editor-fixtures.sh

check-editor-fixtures: dirs
	@sh scripts/gen-editor-fixtures.sh --check

# R882 T1.2：1MiB 编辑器基线门（open/type/undo/redo/scroll/wrap/find/replace/
# save/complete/theme-cycle/mem；首版门限 = 实测 ×1.5，T2.9 收紧）。
bench-editor-1m: editor-probe editor-fixtures
	@sh scripts/check-editor-1m.sh --bench

# T8.6：可访问性对比度门。复用既有的 test_tui_theme（内含全 5 主题
# Text/Bg >= WCAG AA 4.5:1 + K128~K136 语义可读性 + 负控），不新建第二套
# 对比度算法。现行结论与检查表见 docs/tui/ACCESSIBILITY.md。
check-tui-contrast: $(BIN_DIR)/test_tui_theme
	timeout 600 $(BIN_DIR)/test_tui_theme
	@echo "check-tui-contrast: PASS (5 themes, WCAG AA 4.5:1, symbol+text severity)"

# T8.4：编辑器发布聚合门。实测总耗时 ~99s（1m 51s + 3 PTY AI 30s +
# lsp-functional/recovery 10s + memory/leak/structure/complete/theme 8s），
# > 60s 故按卡片「只接 release-check」，不进 test-full-inner（避免与其中
# 已常驻的 check-editor-1m 重复跑 + 拖慢日常全门）。
# 各子门均为既有单源，本目标只做聚合，不新建第二套门。
check-editor: check-editor-1m check-editor-memory check-editor-leak \
	check-editor-structure check-editor-complete check-editor-theme \
	check-tui-contrast \
	check-editor-lsp-functional check-editor-recovery check-recovery-ui \
	check-editor-ai-ui check-editor-ai-patch-ui check-editor-ai-diag-ui
	@echo "check-editor: PASS (aggregate 13 gates; incl. empty-HOME TUI startup via recovery-ui)"

check-editor-1m: editor-probe editor-fixtures
	@sh scripts/check-editor-1m.sh

# T2.9：3 次运行 p50/p99 波动门（本机共享负载下 p99 可能抖动；本地诊断/CI 专用）
check-editor-1m-stability: editor-probe editor-fixtures
	@sh scripts/check-editor-1m.sh --stability

# T1.3：补全/主题两个独立门目标（同一 THR 表单源）
check-editor-complete: editor-probe editor-fixtures
	@sh scripts/check-editor-1m.sh --only complete

check-editor-theme: editor-probe editor-fixtures
	@sh scripts/check-editor-1m.sh --only theme-cycle

# R882 T1.4：内存峰值门（1MiB ≤ 6×）与泄漏门（100 轮开关 RSS ±5%）
check-editor-memory: editor-probe editor-fixtures
	@sh scripts/check-editor-memory.sh

check-editor-leak: editor-probe editor-fixtures
	@sh scripts/check-editor-memory.sh --leak

# T3.1：编辑态机拆分结构门（≤800 行/类 ≤40 常规方法/字段单一所有者；
# 内含 801 行与 41 方法负控，负控不红即门红）。
check-editor-structure:
	@python3 scripts/check-editor-structure.py --self-test

# M13 S2 — TUI 渲染管线基准（buffer diff / ANSI 后端，同上隔离）
# -Fu$(ROOT)/tests/tui：编辑页 bench 复用 TFakeRuntimePort 装配腿（同
# e3t3-rowrender-probe 写法）；夹具经 bench-fixtures 先备好。
bench-tui-bin: dirs check-core bench-fixtures
	sh scripts/compile-pas.sh bench_tui $(BIN_DIR)/bench_tui $(TUI_BENCH_DIR)/bench_tui.lpr $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) -Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) -Fu$(ROOT)/tests/tui -- $(call CLOSURE,bench_tui)
bench-tui: bench-tui-bin
	@sh scripts/full-guard.sh bench bench-tui
	BENCH_MIN_MS=$(or $(BENCH_MIN_MS),200) $(BIN_DIR)/bench_tui

# R-G21 relay stats/audit 基准（M14-L5 T-F6：纯表直驱 + 共享注册表混合；
# compile-plus-run 进门：只编 + 跑（退出码非零即红），shape-only 无阈值，
# 不进 scripts/bench-check.sh THR 表（见该文件 R-G21 注记），零阈值改动）。
RELAY_BENCH_DIR = $(ROOT)/benchmarks/relay
bench-relay-bin: dirs check-core
	sh scripts/compile-pas.sh bench_relay_stats $(BIN_DIR)/bench_relay_stats $(RELAY_BENCH_DIR)/bench_relay_stats.lpr $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) -Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) -- $(call CLOSURE,bench_relay_stats)

# 性能回归门（0.1；先编译 bench；阈值见 scripts/bench-check.sh，依据 PERFORMANCE.md §4.1）
# 门采样窗 300ms（B123：100ms 窗内 82ms 级调度毛刺即误报；300ms 稀释 3×，
# 代价约 +40s；独立长跑仍可用 BENCH_MIN_MS=1000 覆盖——旋钮现已真实生效）。
# BENCH_REPEAT：同窗重复跑取最优（默认 3；高负载机单轮毛刺即红，重复取最优
# 降误报；仍挡持续性结构回归——真回归每轮都红）。
BENCH_REPEAT ?= 3
# 基准降档硬拒绝：BENCH_MIN_MS 显式低于 300 即降档，门禁直接失败（日常小窗走 bench-quick）
bench-check: bench-phase1-bin bench-tui-bin bench-turn-bin bench-turn-real-bin bench-reactor-bin bench-relay-bin gen-session-fixture bench-session-index-bin
	@if [ -n "$(BENCH_MIN_MS)" ] && [ "$(BENCH_MIN_MS)" -lt 300 ] 2>/dev/null; then echo "bench-check: refuse downgraded BENCH_MIN_MS=$(BENCH_MIN_MS) (<300); use bench-quick for small windows" >&2; exit 1; fi
	@sh scripts/full-guard.sh bench bench-check
	@BENCH_MIN_MS=$(or $(BENCH_MIN_MS),300) BENCH_REPEAT=$(BENCH_REPEAT) sh scripts/bench-repeat.sh $(BIN_DIR)/bench_phase1
	@BENCH_MIN_MS=$(or $(BENCH_MIN_MS),300) BENCH_REPEAT=$(BENCH_REPEAT) sh scripts/bench-repeat.sh $(BIN_DIR)/bench_tui
	@BENCH_MIN_MS=$(or $(BENCH_MIN_MS),300) BENCH_REPEAT=$(BENCH_REPEAT) BENCH_FAST=1 sh scripts/bench-repeat.sh $(BIN_DIR)/bench_turn
	@BENCH_MIN_MS=$(or $(BENCH_MIN_MS),300) BENCH_REPEAT=$(BENCH_REPEAT) BENCH_FAST=1 sh scripts/bench-repeat.sh $(BIN_DIR)/bench_turn_real
	@BENCH_MIN_MS=$(or $(BENCH_MIN_MS),300) BENCH_REPEAT=$(BENCH_REPEAT) BENCH_FAST=1 sh scripts/bench-repeat.sh $(BIN_DIR)/bench_reactor
	@$(BIN_DIR)/bench_relay_stats
	@mkdir -p $(BUILD)/logs
	@BENCH_MIN_MS=300 NEXTPAS_BENCH_MIN_SAMPLES=3 NEXTPAS_BENCH_MAX_ITERS=100 NEXTPAS_BENCH_TIMEOUT=600000 $(BIN_DIR)/bench_session_index > $(BUILD)/logs/bench-session-index.txt
	@sh scripts/bench-check.sh < $(BUILD)/logs/bench-session-index.txt
	@BENCH_SAMPLES=9 BENCH_MIN_MS=300 BENCH_TIMEOUT_MS=900000 BENCH_REPEAT=$(BENCH_REPEAT) sh benchmarks/session/run_bench_open.sh 63k cold,reopen > $(BUILD)/logs/bench-session-open-gate.txt
	@sh scripts/bench-check.sh < $(BUILD)/logs/bench-session-open-gate.txt
	@sh scripts/check-session-open-cpu.sh
	@python3 probes/tui_load_gate.py --rounds $(TUI_LOAD_ROUNDS) --sizes $(TUI_LOAD_SIZES) --bench-out $(BUILD)/logs/tui-load-bench.txt
	@sh scripts/bench-check.sh < $(BUILD)/logs/tui-load-bench.txt

# T-17 负向红证：逐条门限合成越界 + 真 bench 退化注入（约 10s；不进默认门）。
bench-check-selftest:
	@sh scripts/bench-check-selftest.sh

bench: bench-phase1 bench-tui
	@sh scripts/full-guard.sh bench
bench-quick:
	@if [ -n "$(ROUNDS)" ]; then case "$(ROUNDS)" in ''|*[!0-9]*) echo "bench-quick: illegal ROUNDS='$(ROUNDS)' (need 1..10)" >&2; exit 1;; esac; if [ "$(ROUNDS)" -lt 1 ] || [ "$(ROUNDS)" -gt 10 ]; then echo "bench-quick: illegal ROUNDS='$(ROUNDS)' (need 1..10)" >&2; exit 1; fi; fi
	@$(MAKE) --no-print-directory bench-phase1-bin
	@r=$${ROUNDS:-1}; i=1; while [ $$i -le $$r ]; do tmp=$$(mktemp); BENCH_MIN_MS=50 $(BIN_DIR)/bench_phase1 >"$$tmp" 2>&1; rc=$$?; head -n 40 "$$tmp"; rm -f "$$tmp"; if [ $$rc -ne 0 ]; then echo "bench-quick: FAIL round $$i/$$r (rc=$$rc)" >&2; exit $$rc; fi; i=$$((i+1)); done
	@echo "bench-quick: PASS (small window, not gated)"

version: code888
	$(BIN_DIR)/code888 version

# S29 — 真 TTY 端到端冒烟（输入 → 流式回显渲染 → 状态 Idle → /quit 干净退出）
# 0.1.0 真机可用性验收（"拿到就能用"）：全新 HOME、无 API key、fake provider，
# 18 条用户命令链逐条断言；负控=坏二进制 RC=91；见 docs/plans/RELEASE-0.1.0.md 判据 5b。
# 0.2 真实链路离线验收（replay 流 + 工具授权事件源 + 五面 verify + 确定性重放）
# R-A3：daemon `code888/approval/decide` 生产 RPC 门（交互确认面仲裁核心）
# R-A4：daemon provider 注入边界门（env-only 不劫持装配；负向证据门）
# R-A5：daemon `--provider <name>` 正向能力门（tool 真写盘 + 双负控）
check-daemon-provider-boundary: code888
	@sh scripts/full-guard.sh e2e check-daemon-provider-boundary
	python3 scripts/check_daemon_provider_boundary.py

check-approval-decide: code888
	@sh scripts/full-guard.sh e2e check-approval-decide
	python3 scripts/check_approval_decide.py

$(BIN_DIR)/test_approval_loop: $(call CLOSURE,test_approval_loop)
	sh scripts/compile-pas.sh test_approval_loop $(BIN_DIR)/test_approval_loop $(SERVER_TEST_DIR)/test_approval_loop.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_approval_loop)

test-approval-loop: dirs check-core code888 $(BIN_DIR)/test_approval_loop
	timeout 120 $(BIN_DIR)/test_approval_loop

check-approval-loop: test-approval-loop
	python3 scripts/check_approval_decide.py --bin build/bin/code888

check-server-security: code888
	python3 scripts/check_server_security.py $(BIN_DIR)/code888

check-hello-negotiation: code888
	python3 scripts/check_hello_negotiation.py $(BIN_DIR)/code888

check-daemon-lifecycle: code888
	python3 scripts/check_daemon_lifecycle.py $(BIN_DIR)/code888

check-command-receipts: code888
	python3 scripts/check_command_receipts.py $(BIN_DIR)/code888

check-migration: code888
	python3 scripts/check_migration.py $(BIN_DIR)/code888

check-public-api:
	@python3 scripts/check_public_api.py

gen-protocol-docs: code888
	python3 scripts/gen_protocol_docs.py --bin $(BIN_DIR)/code888 --write

check-protocol-schema: code888
	python3 scripts/gen_protocol_docs.py --bin $(BIN_DIR)/code888 --check

gen-config-docs: code888
	python3 scripts/gen_config_docs.py --bin $(BIN_DIR)/code888 --write

check-config-docs: code888
	python3 scripts/gen_config_docs.py --bin $(BIN_DIR)/code888 --check

gen-error-docs: code888
	python3 scripts/gen_error_docs.py --bin $(BIN_DIR)/code888 --write

check-error-catalog: code888
	python3 scripts/gen_error_docs.py --bin $(BIN_DIR)/code888 --check

check-scc:
	@python3 scripts/check_scc.py

check-test-quality:
	@python3 scripts/check_test_quality.py

check-audit-residual:
	@sh scripts/check_audit_residual.sh

check-readyz: code888
	python3 scripts/check_readyz.py $(BIN_DIR)/code888

check-permission-sources: code888
	python3 scripts/check_permission_sources.py $(BIN_DIR)/code888

check-session-integrity: code888
	python3 scripts/check_session_integrity.py $(BIN_DIR)/code888

$(BIN_DIR)/test_pty_caps: $(call CLOSURE,test_pty_caps)
	sh scripts/compile-pas.sh test_pty_caps $(BIN_DIR)/test_pty_caps $(TOOLS_TEST_DIR)/test_pty_caps.lpr $(FPC_FLAGS) -- $(call CLOSURE,test_pty_caps)

test-pty-caps: dirs check-core code888 $(BIN_DIR)/test_pty_caps
	timeout 60 $(BIN_DIR)/test_pty_caps

check-pty-caps: test-pty-caps

release-verify:
	@sh scripts/release-verify.sh

accept-0.3.0:
	@sh e2e/accept-0.3.0.sh

check-tool-writes-file: code888
	@sh scripts/full-guard.sh e2e check-tool-writes-file
	python3 scripts/check_tool_writes_file.py

check-real-llm-wire: code888
	@sh scripts/full-guard.sh e2e check-real-llm-wire
	python3 scripts/check_real_llm_wire.py

check-provider-config-wire: code888
	@sh scripts/full-guard.sh e2e check-provider-config-wire
	python3 scripts/check_provider_config_wire.py

check-tui-provider-config-wire: code888
	@sh scripts/full-guard.sh e2e check-tui-provider-config-wire
	python3 scripts/check_tui_provider_config_wire.py

# R-B5：L3 真实使用门（真 tmux TUI + 工具真写盘）。
# 默认本地 mock、零公网零真 key；不挂 test-full-inner / release-check
# （tmux PTY 依赖 + AGENTS.md「公网 LLM 不进 CI」；--real 为一次性手工实证）。
check-tui-real-use: code888
	@sh scripts/full-guard.sh e2e check-tui-real-use
	python3 scripts/check_tui_real_use.py

# R-B8：真 tmux TUI 帧不得被 core selInfo 日志污染（真 HTTPS 触发）。
# 用真端点 + PTY，不进 test-full-inner / release-check（公网 LLM 禁令）。
check-tui-no-ssl-log: code888
	@sh scripts/full-guard.sh e2e check-tui-no-ssl-log
	python3 scripts/realuse/check_tui_no_ssl_log.py

# R-B9：session.open 发布门「多轮取最优」语义负控（纯文本、零性能阈值改动）。
check-bench-repeat-best-of:
	sh scripts/check_bench_repeat_best_of.sh

# R-B10：空目录 TUI 状态栏不得出现被截断的 WorkspaceNote 半句。
# 本地 fake + 真 tmux，不进 test-full-inner（PTY 资源节流）。
check-tui-ws-note: code888
	@sh scripts/full-guard.sh e2e check-tui-ws-note
	python3 scripts/realuse/check_tui_ws_note.py

accept-real-chain: code888
	@sh e2e/accept-real-chain.sh

accept-0.1.0: code888
	@sh e2e/accept-0.1.0.sh

smoke-tui: code888
	@sh scripts/full-guard.sh smoke smoke-tui
	python3 scripts/smoke_tui.py
smoke-quick: code888
	python3 scripts/smoke_tui.py --quick --only round1

# T6 UI 可开：真 PTY 验证 LSP/语义开关在命令面板里可达（独立探针，零网络）
check-lsp-ui: code888
	timeout 120 python3 tests/tui/pty/lsp_toggle_probe.py $(abspath $(BIN_DIR)/code888)

# PERFORMANCE §4.2 — M13 空闲 CPU 复核（可重复测法；静态量测 ~15s）
check-idle-cpu: code888
	@sh scripts/full-guard.sh check check-idle-cpu
	python3 scripts/check_idle_cpu.py --seconds 15

# R896 — CLI 声明一致性门：`--help`/cli CONTRACT §5 声明的 --format 支持矩阵、
# 位置无关性与退出码分类，逐条对真机断言（45 项；量测 ~10s；零网络零落盘）。
check-first-run-baseline: code888
	python3 scripts/check_first_run_baseline.py --bin $(BIN_DIR)/code888
	python3 scripts/check_first_run_baseline.py --bin $(BIN_DIR)/code888 --with-key
	python3 scripts/check_first_run_baseline.py --bin $(BIN_DIR)/code888 --local-model

check-local-model: code888
	python3 scripts/check_local_model.py $(BIN_DIR)/code888

check-provider-precedence: code888
	python3 scripts/check_provider_precedence.py $(BIN_DIR)/code888

check-keyring-cost: code888
	python3 scripts/check_keyring_cost.py $(BIN_DIR)/code888

check-startup-budget: code888
	python3 probes/startup_budget.py --bin $(BIN_DIR)/code888

check-startup-lead: code888
	python3 probes/startup_five_way.py --code888 $(BIN_DIR)/code888 --assert-lead

check-replay-capability: code888
	python3 probes/replay_capability.py --bin $(BIN_DIR)/code888 --assert-lead

check-integrity-capability: code888
	python3 probes/integrity_capability.py --bin $(BIN_DIR)/code888 --assert-lead

check-tool-ledger-capability: code888
	python3 probes/tool_ledger_capability.py --bin $(BIN_DIR)/code888 --assert-lead

check-rewind-capability: code888
	python3 probes/rewind_capability.py --bin $(BIN_DIR)/code888 --assert-lead

check-permission-explain-capability: code888
	python3 probes/permission_explain_capability.py --bin $(BIN_DIR)/code888 --assert-lead

check-session-concurrency-capability: code888
	python3 probes/session_concurrency_capability.py --bin $(BIN_DIR)/code888 --assert

check-write-failure-capability: code888
	python3 probes/write_failure_capability.py --bin $(BIN_DIR)/code888 --assert

check-corrupt-cache-capability: code888
	python3 probes/corrupt_cache_capability.py --bin $(BIN_DIR)/code888 --assert

check-mcp-schema-capability: code888
	python3 probes/mcp_schema_capability.py --bin $(BIN_DIR)/code888 --assert

check-config-corruption-capability: code888
	python3 probes/config_corruption_capability.py --bin $(BIN_DIR)/code888 --assert

check-corrupt-config-backup-capability: code888
	python3 probes/corrupt_config_backup_capability.py --bin $(BIN_DIR)/code888 --assert

check-config-last-good-capability: code888
	python3 probes/config_last_good_capability.py --bin $(BIN_DIR)/code888 --assert

check-background-job-capability: code888
	python3 probes/background_job_capability.py --bin $(BIN_DIR)/code888 --assert

check-daemon-transport-capability: code888
	python3 probes/daemon_transport_capability.py --bin $(BIN_DIR)/code888 --assert

# R206 跨 agent 会话导入（codex rollout -> 可 -r 接续）；五方，~1 分钟。
check-session-import: code888
	python3 probes/five_way_session_import.py --bin $(BIN_DIR)/code888 --assert

# R213 崩溃后无 prompt 自动续跑（工具中途 SIGKILL；五方，~2 分钟）。
check-crash-autoresume: code888
	python3 probes/five_way_crash_resume.py --bin $(BIN_DIR)/code888 --assert

# R218 取消运行中的 turn 并继续同一会话（code888 门；~1 分钟）。
check-turn-cancel: code888
	python3 probes/turn_cancel_capability.py --bin $(BIN_DIR)/code888 --assert

# R219 新会话首轮 RPC 必须在 daemon 上带工具（stub 断言；~5s）。
check-daemon-first-turn-tools: code888
	python3 probes/daemon_first_turn_tools.py --bin $(BIN_DIR)/code888 --assert

# R220 摘要请求失败时历史不丢（code888 门；~1 分钟，需 magpie 网关）。
check-compaction-failure-safety: code888
	python3 probes/compaction_failure_safety.py --bin $(BIN_DIR)/code888 --assert

# R214 工具挂起 300s 的超时恢复（五方；~10 分钟，慢门）。
check-hang-recovery: code888
	python3 probes/five_way_hang_recovery.py --bin $(BIN_DIR)/code888 --assert

check-session-observability-capability: code888
	python3 probes/session_observability_capability.py --bin $(BIN_DIR)/code888 --assert

check-compaction-retention-capability: code888
	python3 probes/compaction_retention_capability.py --bin $(BIN_DIR)/code888 --assert

check-workspace-resume-capability: code888
	python3 probes/workspace_resume_capability.py --bin $(BIN_DIR)/code888 --assert

check-config-value-validation-capability: code888
	python3 probes/config_value_validation_capability.py --bin $(BIN_DIR)/code888 --assert

check-credential-permission-capability: code888
	python3 probes/credential_permission_capability.py --bin $(BIN_DIR)/code888 --assert

check-secret-redaction-capability: code888
	python3 probes/secret_redaction_capability.py --bin $(BIN_DIR)/code888 --assert

check-provider-fallback-capability: code888
	python3 probes/provider_fallback_capability.py --bin $(BIN_DIR)/code888 --assert

check-config-duplicate-key-capability: code888
	python3 probes/config_duplicate_key_capability.py --bin $(BIN_DIR)/code888 --assert

check-local-magpie-capability: code888
	python3 probes/local_magpie_capability.py --bin $(BIN_DIR)/code888 --assert

check-zero-config-local-capability: code888
	python3 probes/zero_config_local_capability.py --bin $(BIN_DIR)/code888 --assert

check-session-export-redaction-capability: code888
	python3 probes/session_export_redaction_capability.py --bin $(BIN_DIR)/code888 --assert

check-mcp-crash-recovery-capability: code888
	python3 probes/mcp_crash_recovery_capability.py --bin $(BIN_DIR)/code888 --assert

check-opencode-import-capability: code888
	python3 probes/opencode_import_capability.py --bin $(BIN_DIR)/code888 --assert

check-opencode-mcp-import-capability: code888
	python3 probes/opencode_mcp_import_capability.py --bin $(BIN_DIR)/code888 --assert

check-session-undo-capability: code888
	python3 probes/session_undo_capability.py --bin $(BIN_DIR)/code888 --assert

check-write-atomic-capability: code888
	python3 probes/write_atomic_capability.py --bin $(BIN_DIR)/code888 --assert

scorecard:
	python3 scripts/check_capability_scorecard.py

scorecard-done:
	python3 scripts/check_capability_scorecard.py --assert-done

check-parallel-tools: code888
	python3 probes/parallel_tools.py --bin $(BIN_DIR)/code888

check-search-deadline: code888
	python3 probes/search_deadline.py --bin $(BIN_DIR)/code888

check-search-deadline-five-way: code888
	python3 probes/search_deadline_five_way.py --bin $(BIN_DIR)/code888 --assert

# 端到端共享任务（真实模型；~4 分钟）：五方修同一个失败测试。
check-five-way-bugfix: code888
	python3 probes/five_way_bugfix.py --bin $(BIN_DIR)/code888 --assert

# 端到端五方任务矩阵（真实模型 + FUSE；~10 分钟）：共享 bugfix + 4 个能力任务。
check-five-way-suite: code888
	python3 probes/five_way_suite.py --bin $(BIN_DIR)/code888 --assert

# 中性共享任务（真实模型；~10 分钟）：data transform + search-and-edit。
check-five-way-neutral: code888
	python3 probes/five_way_neutral_tasks.py --bin $(BIN_DIR)/code888 --assert

check-special-files: code888
	python3 probes/special_files.py --bin $(BIN_DIR)/code888

check-bom-crlf: code888
	python3 probes/bom_crlf_search.py --bin $(BIN_DIR)/code888

check-encoding-search: code888
	python3 probes/encoding_search.py --bin $(BIN_DIR)/code888

check-unreadable-entries: code888
	python3 probes/unreadable_entries.py --bin $(BIN_DIR)/code888

check-boundary-inputs: code888
	python3 probes/boundary_inputs.py --bin $(BIN_DIR)/code888

check-disk-full: code888
	python3 scripts/check_disk_full.py $(BIN_DIR)/code888

check-doctor-config: code888
	python3 scripts/check_doctor_config.py $(BIN_DIR)/code888

check-tui-interaction: code888
	python3 probes/tui_interaction.py --bin $(BIN_DIR)/code888

check-daemon-default: code888
	python3 scripts/check_daemon_default.py $(BIN_DIR)/code888

check-model-forward: code888
	python3 scripts/check_model_forward.py $(BIN_DIR)/code888

check-repo-retrieval: code888
	python3 scripts/check_repo_retrieval.py $(BIN_DIR)/code888

check-egress-parity: code888
	python3 scripts/check_egress_parity.py $(BIN_DIR)/code888

check-dsh-env-only: code888
	python3 scripts/check_dsh_env_only.py $(BIN_DIR)/code888

# 原生 env provider 覆盖（OpenAI/xAI/DeepSeek），五方；~3 分钟。
check-env-provider-coverage: code888
	python3 probes/env_provider_coverage_capability.py --bin $(BIN_DIR)/code888 --assert

check-env-only: code888
	python3 scripts/check_env_only.py $(BIN_DIR)/code888

check-autostart-ability: code888
	python3 scripts/check_autostart_ability.py $(BIN_DIR)/code888

check-own-to-request: code888
	python3 scripts/check_own_to_request.py $(BIN_DIR)/code888

check-zero-config-contract: code888
	python3 scripts/check_zero_config_contract.py $(BIN_DIR)/code888

check-zero-config-tradeoff: code888
	python3 scripts/check_zero_config_tradeoff.py $(BIN_DIR)/code888

check-dsh-attribution: code888
	python3 scripts/check_dsh_attribution.py $(BIN_DIR)/code888

check-mechanism: code888
	python3 scripts/check_mechanism.py $(BIN_DIR)/code888

check-latency-attribution: code888
	python3 scripts/check_latency_attribution.py $(BIN_DIR)/code888

check-local-sources: code888
	python3 scripts/check_local_sources.py $(BIN_DIR)/code888

check-same-input: code888
	python3 scripts/check_same_input.py $(BIN_DIR)/code888

check-rival-state:
	@python3 scripts/rival_state_selftest.py

check-shared-auth: code888
	python3 scripts/check_shared_auth.py $(BIN_DIR)/code888

check-stdout-clean: code888
	python3 scripts/check_stdout_clean.py $(BIN_DIR)/code888

check-first-reply-steps: code888
	python3 scripts/check_first_reply_steps.py $(BIN_DIR)/code888

check-ollama-autostart: code888
	python3 scripts/check_ollama_autostart.py $(BIN_DIR)/code888

check-local-provenance: code888
	python3 scripts/check_local_provenance.py $(BIN_DIR)/code888

check-zero-config-guide: code888
	python3 scripts/check_zero_config_guide.py $(BIN_DIR)/code888

check-actionability: 
	@python3 scripts/actionability_selftest.py

check-onboarding: code888
	python3 scripts/check_onboarding.py $(BIN_DIR)/code888

check-mcp: code888
	python3 scripts/check_mcp.py $(BIN_DIR)/code888

check-workflow: code888
	python3 scripts/check_workflow.py $(BIN_DIR)/code888

check-init: code888
	python3 scripts/check_init.py $(BIN_DIR)/code888

check-cli-contract: code888
	python3 scripts/check_cli_contract.py

# A05 — usage/cost 真机门：fake session、JSON 双跑一致、无 usage unknown、错误路径。
check-usage: code888
	python3 scripts/check_usage.py $(BIN_DIR)/code888

# R01 — daemon background sessions (start/list/attach/logs/stop/rm/respawn)
check-bg: code888
	python3 scripts/check_bg.py $(BIN_DIR)/code888

# I01a — ACP stdio (real process): stream, request_permission approve/reject,
# tool write, load/repeat, cancel, protocol negative controls.
check-acp: code888
	python3 scripts/check_acp.py $(BIN_DIR)/code888

# C03a — 生成 CLI 参考零漂移 + privacy/upgrade/README 命令真值 +
# 删命令/引未文档命令两条负控（负控必须红，正面必须绿）。
check-cli-docs: code888
	@sh scripts/check-cli-docs.sh

# M14 codelink 三锚一致性门（R903）：hub v1 开工门的数值/判定/语义不得静默漂移。
# 只锁符号与取值（不锁行号）；改数值须同时改协作函 + docs/plans/codelink-anchors.md。
# R-A1：turn 相位迁移契约门（四家对照门化；别人靠类型，我们靠门）
check-turn-phase-contract:
	python3 scripts/check_turn_phase_contract.py

check-codelink-anchors:
	python3 scripts/check_codelink_anchors.py

# M13 装配一致性 — server 端到端冒烟（刀 14 沉淀：warning 语义矩阵 +
# UDS 完整握手 + shutdown 优雅关停退出码；量测 ~25s）
# R-B83 — PWA 必须挂在生产 daemon 的 HTTP 面（真服务 + 真 HTTP，~6s）。
# 背景：`/ui/*` 曾只有单测在调用，daemon 上 404（手机/浏览器拿不到页面）。
check-web-ui: code888
	python3 scripts/check_web_ui.py

check-server-e2e: code888
	@sh scripts/full-guard.sh e2e check-server-e2e
	python3 scripts/check_server_e2e.py

# R911 — 真实 SIGKILL × 多时点崩溃矩阵（确定性注入：就绪文件 + 外部 kill -9；
# 崩溃后经 session verify / recover / replay 产品命令断言）。重型，仅 FULL=1。
check-crash-matrix: code888
	@sh scripts/full-guard.sh e2e check-crash-matrix
	python3 scripts/check_crash_matrix.py

# N11 — SetMeta 跨进程并发压测（P0-G5 钉子：8 进程 × 20 key 零丢更新，
# meta_version == 总写次数；量测 ~30s；只走真实 SetMeta 路径，不触公网）
stress-setmeta: dirs check-core
	@sh scripts/full-guard.sh stress stress-setmeta
	sh scripts/stress_setmeta.sh 8 20
stress-quick: dirs check-core
	@if [ -n "$(ROUNDS)" ]; then case "$(ROUNDS)" in ''|*[!0-9]*) echo "stress-quick: illegal ROUNDS='$(ROUNDS)' (need 1..10)" >&2; exit 1;; esac; if [ "$(ROUNDS)" -lt 1 ] || [ "$(ROUNDS)" -gt 10 ]; then echo "stress-quick: illegal ROUNDS='$(ROUNDS)' (need 1..10)" >&2; exit 1; fi; fi
	@r=$${ROUNDS:-1}; i=1; while [ $$i -le $$r ]; do echo "stress-quick: round $$i/$$r"; sh scripts/stress_setmeta.sh 2 5 || exit $$?; i=$$((i+1)); done

# N11 — 取消秒返 + feeder 零滞留钉子（P0：预取消 RetryWait <1s 即返 +
# 失败注入后桥/feeder 计数归零；量测 ~60s；本地路径，不触公网）
check-cancel-feeder: dirs check-core
	@sh scripts/full-guard.sh check check-cancel-feeder
	sh scripts/check_cancel_feeder.sh

# K99/K100 — picker 变更随迁 pty E2E（迁移落位 + 源恢复 + 桶迁移 +
# session_moved changes 审计；量测 ~40s）
e2e-move-changes: code888
	@sh scripts/full-guard.sh e2e e2e-move-changes
	python3 scripts/e2e_move_changes.py

# K123 — TUI 像素双轨（tmux 三尺寸盒角/mermaid/OSC8；量测 ~2s）
check-tui-pixels:
	sh scripts/check-tui-pixels.sh

# K124 — TUI resize 原子验收（tmux 80->120->200 无裁剪；量测 ~2s）
check-tui-resize:
	sh scripts/check-tui-resize.sh

# K15 — PTY 场景库（62 场景：tmux 后端 59 跑 + pty-smoke 3 索引；量测 ~60s）
# FH-D2-①：fork/cross 双 yaml 由真探针二进制驱动（先编后跑；探针退出码非零即红）。
check-tui-pty: layout-rect-probe fork-picker-probe editor-probe roster-probe
	sh scripts/run-pty-scenes.sh

# R882 T1.5：PTY 快速子集（4 个编辑器场景；≤30s，接入 test-full）
check-tui-pty-fast: editor-probe editor-fixtures
	@PTY_ONLY="editor-open-first-paint editor-find editor-type editor-buffers" sh scripts/run-pty-scenes.sh

# T4.8 终端键位兼容矩阵（**可选门**，不接 test-full/check 日常链）：
# tmux 内 xterm-256color/screen-256color 两必测 TERM 真 PTY + kitty/wezterm
# 安装探测；产出 build/logs/tui-terminals.txt；缺失终端标 [环境限制] 不判红。
check-tui-terminals: code888
	sh tests/tui/pty/terminals.sh

# FH-D2-① fork/cross 真驱动探针（shipped TuiSession 真键路；门测级证明行供 PTY contains 断言）
# R-T5 fork_picker_probe：compile-only（本目标只编；执行经 check-tui-pty 由
# tests/tui/pty/fork-picker-open.yaml + cross-diff-open.yaml 真跑，无新增执行）。

# R-T5 layout_rect_probe：compile-only（本目标只编不跑，无新增执行）；
# 消费者：tests/tui/pty/layout-rect-*.yaml（含 snapshots/ 逐字节比对）经 check-tui-pty 真跑，
# 数值与 tests/tui/test_layout.lpr 预算装配 pin 同源（见探针头注）。
layout-rect-probe: dirs check-core
	sh scripts/compile-pas.sh layout_rect_probe $(BIN_DIR)/layout_rect_probe tests/tui/layout_rect_probe.lpr $(FPC_FLAGS) -- $(call CLOSURE,layout_rect_probe)
fork-picker-probe: dirs check-core
	sh scripts/compile-pas.sh fork_picker_probe $(BIN_DIR)/fork_picker_probe tests/tui/fork_picker_probe.lpr $(FPC_FLAGS) -- $(call CLOSURE,fork_picker_probe)

# P2-166 roster_probe：compile-only（执行经 check-tui-pty 由
# tests/tui/pty/picker-roster-open.yaml 真跑）：落盘两会话 + shipped
# TuiSession.SetRoster 真面（当前 ●/过滤两段 Esc/Enter 恢复/当前空转提示）。
roster-probe: dirs check-core
	sh scripts/compile-pas.sh roster_probe $(BIN_DIR)/roster_probe tests/tui/roster_probe.lpr $(FPC_FLAGS) -- $(call CLOSURE,roster_probe)

# E-EDITOR editor_probe: headless shipped-code probe (open gate + first paint +
# doc upgrade + core undo/redo + dirty + save temp copy + re-read verify).
# PTY scenes editor-*.yaml drive this binary on the committed fixture and
# assert its computed summary line (FH-D2-① fork-picker-probe 同形).
editor-probe: dirs check-core
	sh scripts/compile-pas.sh editor_probe $(BIN_DIR)/editor_probe $(PROG_DIR)/editor_probe.lpr $(FPC_FLAGS) -- $(call CLOSURE,editor_probe)

# E-EDITOR2 W2a 热路径探针（三档规模 2k/10k/1MiB 宽行：逐键 apply/帧/排空 +
# 分量归因；`--report` 只报不红。口径/断言见 probes/w2a_hotpath_probe.lpr 头注）。
# -Fu$(ROOT)/tests/tui：装配腿复用 TFakeRuntimePort（tests/tui/tuitest.fakeport），
# 同 bench-turn-bin 引 SERVER_TEST_DIR 的做法。
w2a-hotpath-probe: dirs check-core
	sh scripts/compile-pas.sh w2a_hotpath_probe $(BIN_DIR)/w2a_hotpath_probe probes/w2a_hotpath_probe.lpr $(FPC_FLAGS) -Fu$(ROOT)/tests/tui -- $(call CLOSURE,w2a_hotpath_probe)

# K6.10 顺序抖动探针（FULL 门红腿取证：秒边界跨越 vs 并列不保序；只报不红，
# 结论看 SUMMARY/CONTINGENCY/VERDICT 行。口径见 probes/k610_order_probe.lpr 头注）
k610-order-probe: dirs check-core
	sh scripts/compile-pas.sh k610_order_probe $(BIN_DIR)/k610_order_probe probes/k610_order_probe.lpr $(FPC_FLAGS) -- $(call CLOSURE,k610_order_probe)

# E-EDITOR3 T3 行渲染服务探针（W0 基线 + 迁移后四判据：整帧 p50/max、稳态帧零堆
# 分配、泵冷开总时长与 tick p99、网格字节哈希；夹具 build/fixtures/e3-10k-244k.txt
# 与 e3-963k.txt 由 tests/tui/fixtures/gen_page_frame_fixture.py 生成）。
# -Fu$(ROOT)/tests/tui：装配腿复用 TFakeRuntimePort（同 w2a-hotpath-probe）。
# 用法/口径见 probes/e3t3_rowrender_probe.lpr 头注。
e3t3-rowrender-probe: dirs check-core
	sh scripts/compile-pas.sh e3t3_rowrender_probe $(BIN_DIR)/e3t3_rowrender_probe probes/e3t3_rowrender_probe.lpr $(FPC_FLAGS) -Fu$(ROOT)/tests/tui -- $(CODE888_SRC_ALL)

# E3-T2 查找热路径证据探针（判据/用法见 probes/e3t2_find_probe.lpr 头注；
# 证据 build/logs/e3t2-find.log）。夹具经 bench-fixtures 先备好。
e3t2-find-probe: dirs check-core bench-fixtures
	sh scripts/compile-pas.sh e3t2_find_probe $(BIN_DIR)/e3t2_find_probe probes/e3t2_find_probe.lpr $(FPC_FLAGS) -- $(CODE888_SRC_ALL)

# E3-T5 行命令 + 鼠标寻址热路径探针（判据/用法见 probes/e3t5_cmd_probe.lpr 头注；
# 证据 build/logs/e3t5-cmd-perf.log）。夹具经 bench-fixtures 先备好。
e3t5-cmd-probe: dirs check-core bench-fixtures
	sh scripts/compile-pas.sh e3t5_cmd_probe $(BIN_DIR)/e3t5_cmd_probe probes/e3t5_cmd_probe.lpr $(FPC_FLAGS) -- $(CODE888_SRC_ALL)

# E3-T7 指纹 stat 成本探针（判据/用法见 probes/e3t7_stat_probe.lpr 头注；
# 证据 build/logs/e3t7-stat.log）。真 core fs.Stat（窄口 StatFile 同一调用面）。
e3t7-stat-probe: dirs check-core
	sh scripts/compile-pas.sh e3t7_stat_probe $(BIN_DIR)/e3t7_stat_probe probes/e3t7_stat_probe.lpr $(FPC_FLAGS) -- $(CODE888_SRC_ALL)

# E3-T8 行装饰层证据探针（判据/用法见 probes/e3t8_decor_probe.lpr 头注；
# 证据 build/logs/e3t8-decor-miss.log）。真 shipped 页面路径
# `TEditorPageCtl.Open/Render/RowStats` + 真 TRowRenderService。
e3t8-decor-probe: dirs check-core
	sh scripts/compile-pas.sh e3t8_decor_probe $(BIN_DIR)/e3t8_decor_probe probes/e3t8_decor_probe.lpr $(FPC_FLAGS) -- $(CODE888_SRC_ALL)

# E3-T9 大粘贴成本证据探针（先测后判：占位机制必要性；用法见探针头注）
e3t9-paste-probe: dirs check-core
	sh scripts/compile-pas.sh e3t9_paste_probe $(BIN_DIR)/e3t9_paste_probe probes/e3t9_paste_probe.lpr $(FPC_FLAGS) -- $(CODE888_SRC_ALL)

# E5-T4 补全热路径证据探针（自动开面 p50 ≤1500µs / 过滤 ≤300µs / 关闭键路
# ≤10µs；判据与测法见 probes/e5t4_completion_perf_probe.lpr 头注）。
e5t4-completion-probe: dirs check-core
	sh scripts/compile-pas.sh e5t4_completion_perf_probe $(BIN_DIR)/e5t4_completion_perf_probe probes/e5t4_completion_perf_probe.lpr $(FPC_FLAGS) -- $(CODE888_SRC_ALL)

# P2-162b 触发条件取证探针：全域扫描「估判据放行 + 真渲染成功」的 mermaid 源，
# 报最慢单帧。退出码恒 0（条件刀：未触发是合法结果，见探针头注）。
p2-162b-mermaid-cost-probe: dirs check-core
	sh scripts/compile-pas.sh p2_162b_mermaid_cost_probe $(BIN_DIR)/p2_162b_mermaid_cost_probe probes/p2_162b_mermaid_cost_probe.lpr $(FPC_FLAGS) -- $(CODE888_SRC_ALL)

# G26 — PTY 快照逐字节比对（59 场景快照；量测 ~60s；快照漂移即红，--regen 需作者确认）
check-tui-snapshots:
	sh scripts/check-tui-snapshots.sh

# E-T5 g6 — PTY 场景端到端延迟量测（PERFORMANCE §4.4 回写取证；缺省编辑器三场景 ×5 轮；量测 ~30s）
pty-latency:
	python3 e2e/pty_scene_latency.py

# K121 — 阈自适应生成器（80ms 中位数×5；量测 ~45s）
gen-bench-thresholds: bench-tui
	@BENCH_MIN_MS=80 $(BIN_DIR)/bench_tui 2>/dev/null | sh scripts/gen-bench-thresholds.sh

help: code888
	$(BIN_DIR)/code888 --help

# 示例入门（examples-gate-cover）：hello 复用主构建 FPC_FLAGS，API 漂移即编译红
EXAMPLE_SRC := $(ROOT)/examples/hello.pas
HELLO_BIN := $(BIN_DIR)/hello

# 子构建声明：全量须经顶层 make FULL=1 <target>；本文件目标禁直跑全量。
hello: dirs check-core
	sh scripts/compile-pas.sh hello $(HELLO_BIN) $(EXAMPLE_SRC) $(FPC_FLAGS) -- $(call CLOSURE,hello)

# 示例门测：隔离 CODE888_HOME 双跑 + events.jsonl 落盘断言（~5s；失败即红）
test-examples: hello
	@tmp=$$(mktemp -d); \
	CODE888_HOME="$$tmp" $(HELLO_BIN) > "$$tmp/out1.log" 2>&1; rc1=$$?; \
	CODE888_HOME="$$tmp" $(HELLO_BIN) > "$$tmp/out2.log" 2>&1; rc2=$$?; \
	if [ $$rc1 -ne 0 ] || [ $$rc2 -ne 0 ]; then echo "FAIL: hello exit rc1=$$rc1 rc2=$$rc2"; cat "$$tmp/out1.log" "$$tmp/out2.log"; rm -rf "$$tmp"; exit 1; fi; \
	grep -q "session hello-example" "$$tmp/out1.log" || { echo "FAIL: hello output missing session id"; cat "$$tmp/out1.log"; rm -rf "$$tmp"; exit 1; }; \
	ev=$$(find "$$tmp/sessions" -name events.jsonl 2>/dev/null | head -n 1); \
	if [ -z "$$ev" ]; then echo "FAIL: events.jsonl missing under $$tmp/sessions"; find "$$tmp" -type f | head; rm -rf "$$tmp"; exit 1; fi; \
	if ! grep -q "hello from examples/hello.pas" "$$ev"; then echo "FAIL: events.jsonl missing hello text"; cat "$$ev"; rm -rf "$$tmp"; exit 1; fi; \
	echo "test-examples: PASS (rc=0 x2, events=$${ev#$$tmp/})"; \
	rm -rf "$$tmp"

# 发布收敛（release-pack-min）：install PREFIX/DESTDIR + package tar.gz
# 版本单源：src/code888.version.pas CODE888_VERSION（见 docs/version/CONTRACT.md）
# 注：check-core 门（存在性/完整性 + 记录 + 检出事实报告）归 core 跟随口径所有（bridge §2.4），本任务只新增 install/package。
VERSION    := $(shell sed -n "s/.*CODE888_VERSION *= *'\([^']*\)'.*/\1/p" $(SRC_DIR)/code888.version.pas | head -n 1)
DOCKER_IMAGE ?= code888:$(VERSION)
PREFIX     ?= /usr/local
DESTDIR    ?=
INSTBINDIR := $(DESTDIR)$(PREFIX)/bin
PACKAGE    := $(BUILD)/code888-$(VERSION).tar.gz
# 可复现发布 mtime 单源：NEXTPAS_CORE.rev date（tar --mtime/gzip -n 固定时间戳）
REPRO_MTIME := $(shell sed -n 's/^date=//p' $(ROOT)/NEXTPAS_CORE.rev)

package-assets: dist
	@sh scripts/gen-completions.sh $(DIST_DIR)/code888 $(DIST_DIR)/completions
	@sh scripts/gen-man.sh $(DIST_DIR)/code888 $(DIST_DIR)/man/code888.1
	@mkdir -p $(DIST_DIR)/LICENSES
	@core=$$(sh scripts/core-resolve.sh); cp "$$core/LICENSE" $(DIST_DIR)/LICENSES/nextpas.core-MIT.txt

install: dist package-assets
	@sh install.sh --from $(DIST_DIR) --prefix $(DESTDIR)$(PREFIX) --no-modify-path --insecure-skip-verify

uninstall:
	@sh install.sh --uninstall --prefix $(DESTDIR)$(PREFIX)

package: dist package-assets
	@mkdir -p $(BUILD)
	@rm -rf $(BUILD)/pkg-root
	@mkdir -p $(BUILD)/pkg-root/docs/releases
	@cp $(DIST_DIR)/code888 $(BUILD)/pkg-root/code888
	@cp README.md LICENSE THIRD-PARTY-NOTICES CHANGELOG.md install.sh $(BUILD)/pkg-root/
	@cp docs/user-guide.md $(BUILD)/pkg-root/docs/user-guide.md
	@cp docs/releases/$(VERSION).md $(BUILD)/pkg-root/docs/releases/$(VERSION).md
	@cp NEXTPAS_CORE.rev $(BUILD)/pkg-root/NEXTPAS_CORE.rev
	@cp $(DIST_DIR)/build-info.json $(DIST_DIR)/core-head.txt $(BUILD)/pkg-root/
	@cp -R $(DIST_DIR)/completions $(DIST_DIR)/man $(DIST_DIR)/LICENSES $(BUILD)/pkg-root/
	@( cd $(BUILD)/pkg-root && find . -type f ! -name SHA256SUMS.pkg -print | LC_ALL=C sort | xargs sha256sum > SHA256SUMS.pkg )
	@GZIP=-n tar --sort=name --owner=0 --group=0 --mtime='$(REPRO_MTIME)' -czf $(PACKAGE) -C $(BUILD)/pkg-root $$(cd $(BUILD)/pkg-root && printf '%s\n' *)
	@sha256sum $(PACKAGE) | sed 's# .*/# #' > $(PACKAGE).sha256
	@if [ -n "$${MINISIGN:-}" ] && [ -n "$${CODE888_RELEASE_SECKEY:-}" ]; then \
	  "$${MINISIGN}" -S -s "$${CODE888_RELEASE_SECKEY}" -m $(PACKAGE) -x $(PACKAGE).minisig -t "code888 $(VERSION)"; \
	  echo "signed: $(PACKAGE).minisig"; \
	else \
	  rm -f $(PACKAGE).minisig; \
	  echo "note: signature skipped (set MINISIGN and CODE888_RELEASE_SECKEY for release)"; \
	fi
	@python3 scripts/gen-sbom.py $(PACKAGE).sbom.json
	@ls -l $(PACKAGE) $(PACKAGE).sha256 $(PACKAGE).sbom.json

# 发布验收常驻门：重型（前置 test-full = 轻门 + bench-check/smoke-tui/check-idle-cpu/check-server-e2e，不重复单列重型）+ 入口构建 + version/--help 双跑一致 + 安装路径冒烟
release-check: code888 test-full check-editor check-tui-pty
	@sh scripts/full-guard.sh release release-check
	sh scripts/release-check.sh
	@tmp=$$(mktemp -d); \
	make install DESTDIR="$$tmp/stage1" PREFIX=/usr/local >/dev/null && \
	make install DESTDIR="$$tmp/stage2" PREFIX=/usr/local >/dev/null && \
	cmp "$$tmp/stage1/usr/local/bin/code888" "$$tmp/stage2/usr/local/bin/code888" && \
	$(BIN_DIR)/code888 version > "$$tmp/v0" && \
	"$$tmp/stage1/usr/local/bin/code888" version > "$$tmp/v1" && \
	cmp "$$tmp/v0" "$$tmp/v1" && \
	echo "ok: install DESTDIR staging double-run" || { echo "FAIL: install staging double-run"; rm -rf "$$tmp"; exit 1; }; \
	rm -rf "$$tmp"
	@tmp=$$(mktemp -d); cp $(PACKAGE) "$$tmp/pkg1.tgz" && sleep 1 && make package >/dev/null && cmp "$$tmp/pkg1.tgz" $(PACKAGE) && echo "ok: package reproducible" || { echo "FAIL: package not reproducible"; rm -rf "$$tmp"; exit 1; }; rm -rf "$$tmp"

# 清理分级：clean 只清二进制与临时并保留共享缓存（含 lib/lib-bench/lib-stress/.fingerprints/.build.lock）；
# purge 全清需 FULL=1 并持锁独占；core 变化的清理走持锁共用守卫（flock -s）。
clean:
	@mkdir -p $(BUILD) && touch $(BUILD_LOCK)
	flock -s $(BUILD_LOCK) sh -c 'rm -rf $(BIN_DIR) $(BUILD)/bench-slow.log $(BUILD)/*.log; mkdir -p $(BIN_DIR) $(LIB_DIR) $(BENCH_LIB_DIR) $(BUILD)/lib-stress $(BUILD)/.fingerprints'
	@echo "clean: binaries+tmp cleared, shared cache retained ($(LIB_DIR) + fingerprints + lock)"
purge:
	@sh scripts/full-guard.sh purge
	@mkdir -p $(BUILD) && touch $(BUILD_LOCK)
	flock $(BUILD_LOCK) rm -rf $(BUILD)
	@echo "purge: full clear done (FULL=1, exclusive lock)"

# 路径约定（S0）：默认 sibling ../nextPas/core，纵深布局退 $HOME/projects/nextPas/core；可用:
#   make NEXTPAS_CORE=/path/to/nextPas/core code888
