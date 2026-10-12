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
FPC_MODE := -MObjFPC -Sh -O1 -gl -Sg

ROOT     := $(abspath .)
SRC_DIR  := $(ROOT)/src
PROG_DIR := $(ROOT)/programs
TEST_DIR := $(ROOT)/tests/phase1
PROTO_TEST_DIR := $(ROOT)/tests/protocol
SESS_TEST_DIR := $(ROOT)/tests/session
PROV_TEST_DIR := $(ROOT)/tests/provider
PERM_TEST_DIR := $(ROOT)/tests/workspace/permission
GIT_TEST_DIR := $(ROOT)/tests/workspace/git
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

# 增量源闭包（plan §1.3）：测试二进制新于 .lpr+src 则跳过重编；编译/运行 timeout 600 保留（§8.1）
CODE888_SRC_ALL := $(shell find $(ROOT)/src $(ROOT)/tests -type f \( -name '*.pas' -o -name '*.inc' \) 2>/dev/null)

# sibling: <parent>/code888 + <parent>/nextPas/core
NEXTPAS_CORE ?= $(abspath $(ROOT)/../nextPas/core)
CORE_SRC     := $(NEXTPAS_CORE)/src

FPC_FLAGS := $(FPC_MODE) -FU$(LIB_DIR) -FE$(BIN_DIR) \
	-Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC)

# 子集过滤（向后兼容）：TEST_ONLY 为空=全跑；非空=空格分隔的子集名（不带 test- 前缀），
# 如 make test TEST_ONLY="protocol session" 只跑 test-protocol test-session（静态守护仍跑）。
TEST_ONLY ?=
TEST_ALL := test-protocol test-session test-provider test-permission test-git test-workspace test-worktree test-tools test-runtime test-hooks test-config test-tui test-server test-phase1 test-version test-promptlib-contract test-worktree-util test-worktree-store test-review test-examples
TEST_SELECTED := $(if $(strip $(TEST_ONLY)),$(addprefix test-,$(strip $(TEST_ONLY))),$(TEST_ALL))

.PHONY: all dirs code888 test-phase1 test-protocol test-session test-provider \ test-inner test-full-inner
	test-permission test-git test-workspace test-worktree test-tools test-runtime test-hooks test-config test-server test test-full test-phase2 bench-phase1 bench-sched bench-sched-bin bench-slow bench-turn bench-turn-bin bench-turn-real bench-turn-real-bin bench-reactor bench-reactor-bin bench-relay-bin bench-tui bench version help clean check-core check-core-negatives docs-check smoke-tui check-modules check-duplication bench-check check-idle-cpu check-server-e2e e2e-move-changes test-statusproc test-runner test-terminal test-dirty test-tui test-version test-promptlib-contract test-worktree-util test-worktree-store test-review release-check install package hello test-examples stress-setmeta check-cancel-feeder

all: code888

dirs:
	@mkdir -p $(LIB_DIR) $(BENCH_LIB_DIR) $(BIN_DIR)

check-core:
	@sh scripts/check-core-pin.sh "$(NEXTPAS_CORE)"

# pin 反例门（valid PASS + missing/malformed/drifted 三探针 fail-closed；暂存自清理）
check-core-negatives: dirs
	@sh scripts/check-core-pin-negatives.sh "$(NEXTPAS_CORE)"

# 文档链接断裂检查（相对链接；http/mailto 跳过）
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
	if [ $$fail -eq 0 ]; then echo "docs: all relative links OK"; fi; \
	exit $$fail

# 模块化守护：依赖方向朝内（module-registry 分层）+ FPC RTL 禁止 + protocol 零依赖
check-modules:
	@sh scripts/check-modules.sh

# 单源漂移守护（five-phase §12/§13-3：用量/路径/token/Retry-After/主子重试）
check-duplication:
	@sh scripts/check-duplication.sh

code888: dirs check-core
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/code888 $(PROG_DIR)/code888.lpr

# Phase 1 门测子集 — nextpas.core.test (TTestSuite + Check*)
test-phase1: dirs check-core code888 $(BIN_DIR)/test_phase1
	timeout 600 $(BIN_DIR)/test_phase1
$(BIN_DIR)/test_phase1: $(TEST_DIR)/test_phase1.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_phase1 $(TEST_DIR)/test_phase1.lpr

# M1 protocol 模块门测 — nextpas.core.test
test-protocol: dirs check-core $(BIN_DIR)/test_protocol
	timeout 600 $(BIN_DIR)/test_protocol
$(BIN_DIR)/test_protocol: $(PROTO_TEST_DIR)/test_protocol.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_protocol $(PROTO_TEST_DIR)/test_protocol.lpr

# M2 session 模块门测
test-session: dirs check-core $(BIN_DIR)/test_session
	timeout 600 $(BIN_DIR)/test_session
	@sh scripts/run-session-shards.sh $(BIN_DIR)/test_session || true  # 复核 INFO-only：权威门为上行二进制全量；分片逐片复核，多进程复跑残留即 INFO 跳过，不判红
$(BIN_DIR)/test_session: $(SESS_TEST_DIR)/test_session.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_session $(SESS_TEST_DIR)/test_session.lpr

# M3 provider 模块门测（mock 双协议；默认无公网）
test-provider: dirs check-core $(BIN_DIR)/test_provider $(BIN_DIR)/test_mapper_extend
	timeout 600 $(BIN_DIR)/test_provider
	timeout 600 $(BIN_DIR)/test_mapper_extend
$(BIN_DIR)/test_provider: $(PROV_TEST_DIR)/test_provider.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_provider $(PROV_TEST_DIR)/test_provider.lpr
$(BIN_DIR)/test_mapper_extend: $(PROV_TEST_DIR)/test_mapper_extend.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_mapper_extend $(PROV_TEST_DIR)/test_mapper_extend.lpr

# M4 workspace/permission 模块门测（无 IO 裁决）
test-permission: dirs check-core $(BIN_DIR)/test_permission
	timeout 600 $(BIN_DIR)/test_permission
$(BIN_DIR)/test_permission: $(PERM_TEST_DIR)/test_permission.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_permission $(PERM_TEST_DIR)/test_permission.lpr

# M5 workspace/git 模块门测（core.git 只读门面）
test-git: dirs check-core $(BIN_DIR)/test_git
	timeout 600 $(BIN_DIR)/test_git
$(BIN_DIR)/test_git: $(GIT_TEST_DIR)/test_git.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_git $(GIT_TEST_DIR)/test_git.lpr

# M7 workspace 父模块门测（Command/Event 总线 + 状态机 + 逻辑根）
test-workspace: dirs check-core $(BIN_DIR)/test_workspace
	timeout 600 $(BIN_DIR)/test_workspace
$(BIN_DIR)/test_workspace: $(WS_TEST_DIR)/test_workspace.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_workspace $(WS_TEST_DIR)/test_workspace.lpr

# M7 worktree lifecycle 门测（实际 git worktree create/remove/apply）
test-worktree: dirs check-core $(BIN_DIR)/test_worktree
	timeout 600 $(BIN_DIR)/test_worktree
$(BIN_DIR)/test_worktree: $(WS_TEST_DIR)/test_worktree.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_worktree $(WS_TEST_DIR)/test_worktree.lpr

# Phase 2 门测别名
test-phase2: test-provider

# M7 tools Phase 3 门测（语义工具注册表 + 工具实现）
test-tools: dirs check-core $(BIN_DIR)/test_tools $(BIN_DIR)/test_k8
	timeout 600 $(BIN_DIR)/test_tools
	timeout 600 $(BIN_DIR)/test_k8
$(BIN_DIR)/test_tools: $(TOOLS_TEST_DIR)/test_tools.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_tools $(TOOLS_TEST_DIR)/test_tools.lpr
$(BIN_DIR)/test_k8: $(TOOLS_TEST_DIR)/test_k8.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_k8 $(TOOLS_TEST_DIR)/test_k8.lpr

# Wave 2 刀 5 runtime steer 门测（stCurrent 重定向 / stNext 排队 / 取消保留）
test-runtime: dirs check-core $(BIN_DIR)/test_runtime $(BIN_DIR)/test_team $(BIN_DIR)/test_jobs $(BIN_DIR)/test_interject $(BIN_DIR)/test_compact $(BIN_DIR)/test_checkpoint_wire $(BIN_DIR)/test_plan $(BIN_DIR)/test_retry $(BIN_DIR)/test_sched $(BIN_DIR)/test_workflow $(BIN_DIR)/test_coord
	timeout 600 $(BIN_DIR)/test_runtime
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
$(BIN_DIR)/test_runtime: $(RUNTIME_TEST_DIR)/test_steer.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_runtime $(RUNTIME_TEST_DIR)/test_steer.lpr
$(BIN_DIR)/test_team: $(RUNTIME_TEST_DIR)/test_team.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_team $(RUNTIME_TEST_DIR)/test_team.lpr
$(BIN_DIR)/test_jobs: $(RUNTIME_TEST_DIR)/test_jobs.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_jobs $(RUNTIME_TEST_DIR)/test_jobs.lpr
$(BIN_DIR)/test_interject: $(RUNTIME_TEST_DIR)/test_interject.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_interject $(RUNTIME_TEST_DIR)/test_interject.lpr
$(BIN_DIR)/test_compact: $(RUNTIME_TEST_DIR)/test_compact.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_compact $(RUNTIME_TEST_DIR)/test_compact.lpr
$(BIN_DIR)/test_checkpoint_wire: $(RUNTIME_TEST_DIR)/test_checkpoint_wire.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_checkpoint_wire $(RUNTIME_TEST_DIR)/test_checkpoint_wire.lpr
$(BIN_DIR)/test_plan: $(RUNTIME_TEST_DIR)/test_plan.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_plan $(RUNTIME_TEST_DIR)/test_plan.lpr
$(BIN_DIR)/test_retry: $(RUNTIME_TEST_DIR)/test_retry.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_retry $(RUNTIME_TEST_DIR)/test_retry.lpr
$(BIN_DIR)/test_sched: $(RUNTIME_TEST_DIR)/test_sched.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_sched $(RUNTIME_TEST_DIR)/test_sched.lpr
$(BIN_DIR)/test_workflow: $(RUNTIME_TEST_DIR)/test_workflow.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_workflow $(RUNTIME_TEST_DIR)/test_workflow.lpr
$(BIN_DIR)/test_coord: $(RUNTIME_TEST_DIR)/test_coord.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_coord $(RUNTIME_TEST_DIR)/test_coord.lpr

# M10 hooks 注册表门测
test-hooks: dirs check-core $(BIN_DIR)/test_hooks
	timeout 600 $(BIN_DIR)/test_hooks
$(BIN_DIR)/test_hooks: $(TEST_DIR)/test_hooks.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_hooks $(TEST_DIR)/test_hooks.lpr

# M9 config 门测
test-config: dirs check-core $(BIN_DIR)/test_config
	timeout 600 $(BIN_DIR)/test_config
$(BIN_DIR)/test_config: tests/config/test_config.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_config tests/config/test_config.lpr

test-tui: dirs check-core $(BIN_DIR)/test_tui_theme $(BIN_DIR)/test_scrollback $(BIN_DIR)/test_render $(BIN_DIR)/test_layout
	timeout 600 $(BIN_DIR)/test_tui_theme
	timeout 600 $(BIN_DIR)/test_scrollback
	timeout 600 $(BIN_DIR)/test_render
	timeout 600 $(BIN_DIR)/test_layout
$(BIN_DIR)/test_tui_theme: tests/tui/test_tui_theme.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_tui_theme tests/tui/test_tui_theme.lpr
$(BIN_DIR)/test_scrollback: tests/tui/test_scrollback.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_scrollback tests/tui/test_scrollback.lpr
$(BIN_DIR)/test_render: tests/tui/test_render.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_render tests/tui/test_render.lpr
$(BIN_DIR)/test_layout: tests/tui/test_layout.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_layout tests/tui/test_layout.lpr
# R-T5 layout_rect_probe：compile-only（此处只编不跑，无新增执行）；
# 消费者：tests/tui/pty/layout-rect-*.yaml（含 snapshots/ 逐字节比对）经 check-tui-pty 真跑，
# 数值与 tests/tui/test_layout.lpr 预算装配 pin 同源（见探针头注）。
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/layout_rect_probe tests/tui/layout_rect_probe.lpr
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_link tests/tui/test_link.lpr
	timeout 600 $(BIN_DIR)/test_link
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_img tests/tui/test_img.lpr
	timeout 600 $(BIN_DIR)/test_img
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_scroll tests/tui/test_scroll.lpr
	timeout 600 $(BIN_DIR)/test_scroll
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_modal tests/tui/test_modal.lpr
	timeout 600 $(BIN_DIR)/test_modal
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_sessiontree tests/tui/test_sessiontree.lpr
	timeout 600 $(BIN_DIR)/test_sessiontree
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_selection tests/tui/test_selection.lpr
	timeout 600 $(BIN_DIR)/test_selection
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_tree tests/tui/test_tree.lpr
	timeout 600 $(BIN_DIR)/test_tree
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_tui_session tests/tui/test_session.lpr
	timeout 600 $(BIN_DIR)/test_tui_session
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_tui_sel_session tests/tui/test_sel_session.lpr
	timeout 600 $(BIN_DIR)/test_tui_sel_session
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_tui_blockrender tests/tui/test_blockrender.lpr
	timeout 600 $(BIN_DIR)/test_tui_blockrender
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_tui_mermaid tests/tui/test_mermaid.lpr
	timeout 600 $(BIN_DIR)/test_tui_mermaid
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_tui_motion tests/tui/test_motion.lpr
	timeout 600 $(BIN_DIR)/test_tui_motion
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_tui_syntax tests/tui/test_syntax.lpr
	timeout 600 $(BIN_DIR)/test_tui_syntax
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_tui_slash tests/tui/test_slash.lpr
	timeout 600 $(BIN_DIR)/test_tui_slash
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_tui_review tests/tui/test_review.lpr
	timeout 600 $(BIN_DIR)/test_tui_review
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_complete tests/tui/test_complete.lpr
	timeout 600 $(BIN_DIR)/test_complete
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_promptlib tests/tui/test_promptlib.lpr
	timeout 600 $(BIN_DIR)/test_promptlib
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_app tests/tui/test_app.lpr
	timeout 600 $(BIN_DIR)/test_app
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_foldpersist tests/tui/test_foldpersist.lpr
	timeout 600 $(BIN_DIR)/test_foldpersist
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_memo tests/tui/test_memo.lpr
	timeout 600 $(BIN_DIR)/test_memo
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_loop tests/tui/test_loop.lpr
	timeout 600 $(BIN_DIR)/test_loop
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_statusproc tests/tui/test_statusproc.lpr
	timeout 600 $(BIN_DIR)/test_statusproc
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_input tests/tui/test_input.lpr
	timeout 600 $(BIN_DIR)/test_input
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_runner tests/tui/test_runner.lpr
	timeout 600 $(BIN_DIR)/test_runner
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_terminal tests/tui/test_terminal.lpr
	timeout 600 $(BIN_DIR)/test_terminal
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_dirty tests/tui/test_dirty.lpr
	timeout 600 $(BIN_DIR)/test_dirty

test-statusproc: dirs check-core $(BIN_DIR)/test_statusproc
	timeout 600 $(BIN_DIR)/test_statusproc
$(BIN_DIR)/test_statusproc: tests/tui/test_statusproc.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_statusproc tests/tui/test_statusproc.lpr

test-runner: dirs check-core $(BIN_DIR)/test_runner
	timeout 600 $(BIN_DIR)/test_runner
$(BIN_DIR)/test_runner: tests/tui/test_runner.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_runner tests/tui/test_runner.lpr

test-terminal: dirs check-core $(BIN_DIR)/test_terminal
	timeout 600 $(BIN_DIR)/test_terminal
$(BIN_DIR)/test_terminal: tests/tui/test_terminal.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_terminal tests/tui/test_terminal.lpr

test-dirty: dirs check-core $(BIN_DIR)/test_dirty
	timeout 600 $(BIN_DIR)/test_dirty
$(BIN_DIR)/test_dirty: tests/tui/test_dirty.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_dirty tests/tui/test_dirty.lpr

# R-series L5 重入开关透传（缺席即 Skip，默认零加时；置值即跑真检查）：
# CODE888_TEST_HUB_URL / CODE888_TEST_CROSS_HOST / CODE888_TEST_QUIC_FACADE /
# CODE888_TEST_CHAOS / CODE888_TEST_TENANT_SCALE / CODE888_TEST_AUDIT_DB，
# 另 CODE888_TEST_SLOW=1 放宽停机静默窗（慢机档）。环境继承自动透传，此处显式 export 备查。
export CODE888_TEST_HUB_URL CODE888_TEST_CROSS_HOST CODE888_TEST_QUIC_FACADE CODE888_TEST_CHAOS CODE888_TEST_TENANT_SCALE CODE888_TEST_AUDIT_DB CODE888_TEST_SLOW CODE888_TEST_LAN_IP CODE888_TEST_CROSS_HOST_TOKEN

test-server: dirs check-core $(BIN_DIR)/test_rpc $(BIN_DIR)/test_transport $(BIN_DIR)/test_agent $(BIN_DIR)/test_daemon $(BIN_DIR)/test_superset $(BIN_DIR)/test_http $(BIN_DIR)/test_loopback_freeze
	timeout 600 $(BIN_DIR)/test_rpc
	timeout 600 $(BIN_DIR)/test_transport
	timeout 600 $(BIN_DIR)/test_agent
	timeout 600 $(BIN_DIR)/test_daemon
	timeout 600 $(BIN_DIR)/test_superset
	timeout 600 $(BIN_DIR)/test_http
	timeout 600 $(BIN_DIR)/test_loopback_freeze
$(BIN_DIR)/test_rpc: $(SERVER_TEST_DIR)/test_rpc.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_rpc $(SERVER_TEST_DIR)/test_rpc.lpr
$(BIN_DIR)/test_transport: $(SERVER_TEST_DIR)/test_transport.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_transport $(SERVER_TEST_DIR)/test_transport.lpr
$(BIN_DIR)/test_agent: $(SERVER_TEST_DIR)/test_agent.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_agent $(SERVER_TEST_DIR)/test_agent.lpr
$(BIN_DIR)/test_daemon: $(SERVER_TEST_DIR)/test_daemon.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_daemon $(SERVER_TEST_DIR)/test_daemon.lpr
$(BIN_DIR)/test_superset: $(SERVER_TEST_DIR)/test_superset.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_superset $(SERVER_TEST_DIR)/test_superset.lpr
$(BIN_DIR)/test_http: $(SERVER_TEST_DIR)/test_http.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_http $(SERVER_TEST_DIR)/test_http.lpr
$(BIN_DIR)/test_loopback_freeze: $(SERVER_TEST_DIR)/test_loopback_freeze.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_loopback_freeze $(SERVER_TEST_DIR)/test_loopback_freeze.lpr

# version 常量单源门测（pin：值漂移即红）
test-version: dirs check-core $(BIN_DIR)/test_version
	timeout 600 $(BIN_DIR)/test_version
$(BIN_DIR)/test_version: $(ROOT)/tests/version/test_version.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_version $(ROOT)/tests/version/test_version.lpr

# promptlib 常量词库契约门测（tui 消费侧 test_promptlib 之外）
test-promptlib-contract: dirs check-core $(BIN_DIR)/test_promptlib_contract
	timeout 600 $(BIN_DIR)/test_promptlib_contract
$(BIN_DIR)/test_promptlib_contract: $(ROOT)/tests/promptlib/test_promptlib_contract.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_promptlib_contract $(ROOT)/tests/promptlib/test_promptlib_contract.lpr

# worktree.util 无状态工具函数契约门测
test-worktree-util: dirs check-core $(BIN_DIR)/test_worktree_util
	timeout 600 $(BIN_DIR)/test_worktree_util
$(BIN_DIR)/test_worktree_util: $(WS_TEST_DIR)/worktree.util/test_worktree_util.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_worktree_util $(WS_TEST_DIR)/worktree.util/test_worktree_util.lpr

# worktree.store 注册表契约缝隙门测（CRUD/集成由 test-worktree 覆盖）
test-worktree-store: dirs check-core $(BIN_DIR)/test_worktree_store
	timeout 600 $(BIN_DIR)/test_worktree_store
$(BIN_DIR)/test_worktree_store: $(WS_TEST_DIR)/worktree.store/test_worktree_store.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_worktree_store $(WS_TEST_DIR)/worktree.store/test_worktree_store.lpr

# 轻门：仅聚合 test-* 单元门测 + 静态守护，不含 bench/smoke/e2e 重型
test:
	@scripts/gate-run.sh --heavy -- $(MAKE) --no-print-directory test-inner
test-inner: $(TEST_SELECTED) check-modules check-duplication docs-check check-core-negatives
	@sh scripts/gen-test-count.sh --check

# 重门：轻门 + 重型（bench-check 双轨 + smoke-tui + check-idle-cpu + check-server-e2e + stress 钉子；耗时抖动仅此承担）
# G16 lane 裁决：check-tui-pixels/resize/pty/snapshots 留 test-full 之外（tmux 依赖 + 时耗约 120s；由 G28 验收流程步骤⑤显式调用，不在日常重门重复跑）
test-full:
	@scripts/gate-run.sh --heavy -- $(MAKE) --no-print-directory test-full-inner
test-full-inner: test bench-check smoke-tui check-idle-cpu check-server-e2e stress-setmeta check-cancel-feeder

# 分层审查回归门测（逐单元审计实锤修复钉子测试）
test-review: dirs check-core $(BIN_DIR)/test_review_fixes
	timeout 600 $(BIN_DIR)/test_review_fixes
$(BIN_DIR)/test_review_fixes: $(ROOT)/tests/review/test_review_fixes.lpr $(CODE888_SRC_ALL)
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_review_fixes $(ROOT)/tests/review/test_review_fixes.lpr

# Phase 1 微基准 — nextpas.core.bench
# 短跑默认；加长: make bench-phase1 BENCH_MIN_MS=1000
# 单元目录隔离（lib-bench）：bench 引用 core bench.report 等重型单元，
# 与测试共享 lib 时 ppcx64 在 bench.report 处内部 AV 崩溃（见 test-full 日志），
# 独立 -FU 后稳定复现；门测行为不变。
bench-phase1: dirs check-core
	timeout 600 $(FPC) $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) \
		-Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) \
		-o$(BIN_DIR)/bench_phase1 $(BENCH_DIR)/bench_phase1.lpr
	BENCH_MIN_MS=$(or $(BENCH_MIN_MS),200) $(BIN_DIR)/bench_phase1

# 并发调度专项基准（D37/E1-E3；快跑无 git 夹具；G16 结论见 docs/remediation.md：
# sched.* 五行已由 bench_phase1 同函数体输出经 bench-check 门断言，本二进制仅快跑取数，不重复进门）
bench-sched-bin: dirs check-core
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/bench_sched $(ROOT)/benchmarks/sched/bench_sched.lpr
bench-sched: bench-sched-bin
	BENCH_MIN_MS=$(or $(BENCH_MIN_MS),200) $(BIN_DIR)/bench_sched

# T10 bench 分级（目标 8）：重型波形手动档，不进默认门（秒级波动见 N11/C8.1 注记）。
# 全波形（BENCH_FAST 为空）+ bench_sched 全量；输出落 build/bench-slow.log 备查；
# 参考阈值见 benchmarks/bench-slow-thresholds.txt（备查，不进门）。
bench-slow: bench-turn-bin bench-turn-real-bin bench-reactor-bin bench-sched-bin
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
	timeout 600 $(FPC) $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) \
	-Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) -Fu$(SERVER_TEST_DIR) \
	-o$(BIN_DIR)/bench_turn $(TURN_BENCH_DIR)/bench_turn.lpr
bench-turn: bench-turn-bin
	$(BIN_DIR)/bench_turn

# 真实出站 HTTP 路径的并发 turn 基准（C8.1/goal）：turn 经 core 真实 H1 客户端
# 打本地 SSE 端点 ⇒ 真实 feeder 线程被创建，分别报 turn 池 / feeder / 进程 OS
# 线程三层峰值。可选参：BENCH_N 并发 BENCH_DELAY_MS 帧间延迟 BENCH_POOL 池上限）
# N11：TBench 快体（turn.Feeder.live-read + turn.AsyncPending.snapshot）同上，
# 本地 SSE 端点，不触公网；bench-check 以 BENCH_FAST=1 只跑快体。
bench-turn-real-bin: dirs check-core
	timeout 600 $(FPC) $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) 	-Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) -Fu$(SERVER_TEST_DIR) -Fu$(TURN_BENCH_DIR) 	-o$(BIN_DIR)/bench_turn_real $(TURN_BENCH_DIR)/bench_turn_real.lpr
bench-turn-real: bench-turn-real-bin
	$(BIN_DIR)/bench_turn_real

# reactor 高并发基准（C1-C5 架构答卷：1 reactor + 固定池承载 N 并发连接，
# 线程数有界；对比 grok-build 912 线程。可选参：连接数 每连接请求数 池上限）
# N11：TBench 快体（reactor.Pool.peak-workers）同上；bench-check 以 BENCH_FAST=1 只跑快体。
REACTOR_BENCH_DIR = $(ROOT)/benchmarks/reactor
bench-reactor-bin: dirs check-core
	timeout 600 $(FPC) $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) \
		-Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) \
		-o$(BIN_DIR)/bench_reactor $(REACTOR_BENCH_DIR)/bench_reactor.lpr
bench-reactor: bench-reactor-bin
	$(BIN_DIR)/bench_reactor $(or $(REACTOR_CONNS),256) $(or $(REACTOR_REQS),4) $(or $(REACTOR_WORKERS),8)

# M13 S2 — TUI 渲染管线基准（buffer diff / ANSI 后端，同上隔离）
bench-tui: dirs check-core
	timeout 600 $(FPC) $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) \
		-Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) \
		-o$(BIN_DIR)/bench_tui $(TUI_BENCH_DIR)/bench_tui.lpr
	BENCH_MIN_MS=$(or $(BENCH_MIN_MS),200) $(BIN_DIR)/bench_tui

# R-G21 relay stats/audit 基准（M14-L5 T-F6：纯表直驱 + 共享注册表混合；
# compile-plus-run 进门：只编 + 跑（退出码非零即红），shape-only 无阈值，
# 不进 scripts/bench-check.sh THR 表（见该文件 R-G21 注记），零阈值改动）。
RELAY_BENCH_DIR = $(ROOT)/benchmarks/relay
bench-relay-bin: dirs check-core
	timeout 600 $(FPC) $(FPC_MODE) -FU$(BENCH_LIB_DIR) -FE$(BIN_DIR) \
		-Fu$(SRC_DIR) -Fu$(CORE_SRC) -Fi$(CORE_SRC) \
		-o$(BIN_DIR)/bench_relay_stats $(RELAY_BENCH_DIR)/bench_relay_stats.lpr

# 性能回归门（0.1；先编译 bench；阈值见 scripts/bench-check.sh，依据 PERFORMANCE.md §4.1）
# 门采样窗 300ms（B123：100ms 窗内 82ms 级调度毛刺即误报；300ms 稀释 3×，
# 代价约 +40s；独立长跑仍可用 BENCH_MIN_MS=1000 覆盖——旋钮现已真实生效）。
# BENCH_REPEAT：同窗重复跑取最优（默认 3；高负载机单轮毛刺即红，重复取最优
# 降误报；仍挡持续性结构回归——真回归每轮都红）。
BENCH_REPEAT ?= 3
bench-check: bench-phase1 bench-tui bench-turn-bin bench-turn-real-bin bench-reactor-bin bench-relay-bin
	@BENCH_MIN_MS=$(or $(BENCH_MIN_MS),300) BENCH_REPEAT=$(BENCH_REPEAT) sh scripts/bench-repeat.sh $(BIN_DIR)/bench_phase1
	@BENCH_MIN_MS=$(or $(BENCH_MIN_MS),300) BENCH_REPEAT=$(BENCH_REPEAT) sh scripts/bench-repeat.sh $(BIN_DIR)/bench_tui
	@BENCH_MIN_MS=$(or $(BENCH_MIN_MS),300) BENCH_REPEAT=$(BENCH_REPEAT) BENCH_FAST=1 sh scripts/bench-repeat.sh $(BIN_DIR)/bench_turn
	@BENCH_MIN_MS=$(or $(BENCH_MIN_MS),300) BENCH_REPEAT=$(BENCH_REPEAT) BENCH_FAST=1 sh scripts/bench-repeat.sh $(BIN_DIR)/bench_turn_real
	@BENCH_MIN_MS=$(or $(BENCH_MIN_MS),300) BENCH_REPEAT=$(BENCH_REPEAT) BENCH_FAST=1 sh scripts/bench-repeat.sh $(BIN_DIR)/bench_reactor
	@$(BIN_DIR)/bench_relay_stats

bench: bench-phase1 bench-tui

version: code888
	$(BIN_DIR)/code888 version

# S29 — 真 TTY 端到端冒烟（输入 → 流式回显渲染 → 状态 Idle → /quit 干净退出）
smoke-tui: code888
	python3 scripts/smoke_tui.py

# PERFORMANCE §4.2 — M13 空闲 CPU 复核（可重复测法；静态量测 ~15s）
check-idle-cpu: code888
	python3 scripts/check_idle_cpu.py --seconds 15

# M13 装配一致性 — server 端到端冒烟（刀 14 沉淀：warning 语义矩阵 +
# UDS 完整握手 + shutdown 优雅关停退出码；量测 ~25s）
check-server-e2e: code888
	python3 scripts/check_server_e2e.py

# N11 — SetMeta 跨进程并发压测（P0-G5 钉子：8 进程 × 20 key 零丢更新，
# meta_version == 总写次数；量测 ~30s；只走真实 SetMeta 路径，不触公网）
stress-setmeta: dirs check-core
	sh scripts/stress_setmeta.sh 8 20

# N11 — 取消秒返 + feeder 零滞留钉子（P0：预取消 RetryWait <1s 即返 +
# 失败注入后桥/feeder 计数归零；量测 ~60s；本地路径，不触公网）
check-cancel-feeder: dirs check-core
	sh scripts/check_cancel_feeder.sh

# K99/K100 — picker 变更随迁 pty E2E（迁移落位 + 源恢复 + 桶迁移 +
# session_moved changes 审计；量测 ~40s）
e2e-move-changes: code888
	python3 scripts/e2e_move_changes.py

# K123 — TUI 像素双轨（tmux 三尺寸盒角/mermaid/OSC8；量测 ~2s）
check-tui-pixels:
	sh scripts/check-tui-pixels.sh

# K124 — TUI resize 原子验收（tmux 80->120->200 无裁剪；量测 ~2s）
check-tui-resize:
	sh scripts/check-tui-resize.sh

# K15 — PTY 场景库（G26 起 45 场景：tmux 后端 42 跑 + pty-smoke 3 索引；量测 ~60s）
# FH-D2-①：fork/cross 双 yaml 由真探针二进制驱动（先编后跑；探针退出码非零即红）。
check-tui-pty: fork-picker-probe
	sh scripts/run-pty-scenes.sh

# FH-D2-① fork/cross 真驱动探针（shipped TuiSession 真键路；门测级证明行供 PTY contains 断言）
# R-T5 fork_picker_probe：compile-only（本目标只编；执行经 check-tui-pty 由
# tests/tui/pty/fork-picker-open.yaml + cross-diff-open.yaml 真跑，无新增执行）。
fork-picker-probe: dirs check-core
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/fork_picker_probe tests/tui/fork_picker_probe.lpr

# G26 — PTY 快照逐字节比对（45 场景快照；量测 ~60s；快照漂移即红，--regen 需作者确认）
check-tui-snapshots:
	sh scripts/check-tui-snapshots.sh

# K121 — 阈自适应生成器（80ms 中位数×5；量测 ~45s）
gen-bench-thresholds: bench-tui
	@BENCH_MIN_MS=80 $(BIN_DIR)/bench_tui 2>/dev/null | sh scripts/gen-bench-thresholds.sh

help: code888
	$(BIN_DIR)/code888 --help

# 示例入门（examples-gate-cover）：hello 复用主构建 FPC_FLAGS，API 漂移即编译红
EXAMPLE_SRC := $(ROOT)/examples/hello.pas
HELLO_BIN := $(BIN_DIR)/hello

hello: dirs check-core
	timeout 600 $(FPC) $(FPC_FLAGS) -o$(HELLO_BIN) $(EXAMPLE_SRC)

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
# 注：check-core 存在性门归 pin 任务所有，本任务只新增 install/package，不改 check-core。
VERSION    := $(shell sed -n "s/.*CODE888_VERSION *= *'\([^']*\)'.*/\1/p" $(SRC_DIR)/code888.version.pas | head -n 1)
PREFIX     ?= /usr/local
DESTDIR    ?=
INSTBINDIR := $(DESTDIR)$(PREFIX)/bin
PACKAGE    := $(BUILD)/code888-$(VERSION).tar.gz
# 可复现发布 mtime 单源：NEXTPAS_CORE.pin date（tar --mtime/gzip -n 固定时间戳）
REPRO_MTIME := $(shell sed -n 's/^date=//p' $(ROOT)/NEXTPAS_CORE.pin)

install: code888
	@mkdir -p $(INSTBINDIR)
	install -m 0755 $(BIN_DIR)/code888 $(INSTBINDIR)/code888

package: code888
	@mkdir -p $(BUILD)
	GZIP=-n tar --sort-name --owner=0 --group=0 --mtime='$(REPRO_MTIME)' -czf $(PACKAGE) -C $(BIN_DIR) code888 -C $(ROOT) LICENSE CHANGELOG.md THIRD-PARTY-NOTICES NEXTPAS_CORE.pin 2>/dev/null || GZIP=-n tar --sort=name --owner=0 --group=0 --mtime='$(REPRO_MTIME)' -czf $(PACKAGE) -C $(BIN_DIR) code888 -C $(ROOT) LICENSE CHANGELOG.md THIRD-PARTY-NOTICES NEXTPAS_CORE.pin
	@ls -l $(PACKAGE)

# 发布验收常驻门：重型（前置 test-full = 轻门 + bench-check/smoke-tui/check-idle-cpu/check-server-e2e，不重复单列重型）+ 入口构建 + version/--help 双跑一致 + 安装路径冒烟
release-check: code888 test-full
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

clean:
	rm -rf $(BUILD)

# 路径约定（S0）：不写死家目录；默认 ../nextPas/core，可用:
#   make NEXTPAS_CORE=/path/to/nextPas/core code888
