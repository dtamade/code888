unit code888.version;
{**
 * code888 版本常量（产品 Phase 表见 docs/plans/ROADMAP.md §2）。
 *
 * Truth source-contract：契约见 docs/version/{README,CONTRACT,ARCHITECTURE,
 * tests/focused-gate}，门测 tests/version（make test-version）。
 * 纯常量单源，无 code888/core 依赖，禁止 IO；改值先改 pin（见 CONTRACT §5）。
 *}

{$mode objfpc}{$H+}

interface

const
  CODE888_NAME = 'code888';
  CODE888_VERSION_MAJOR = 0;
  CODE888_VERSION_MINOR = 3;
  CODE888_VERSION_PATCH = 0;
  CODE888_VERSION = '0.3.0';
  CODE888_PHASE = 'phase6';
  // 区间钳制定量（复用单源：runner/launch/cli/statusproc 共用 1..86400 秒 = 1 日，缺省 10s 锚 grok）
  CODE888_INTERVAL_MIN_SEC = 1;
  CODE888_INTERVAL_MAX_SEC = 86400;
  CODE888_INTERVAL_DEFAULT_SEC = 10;
  // 状态行两侧留白 0..16/侧（复用单源：app/launch/cli 共用，锚 grok MAX_PADDING_PER_SIDE）
  CODE888_STATUS_PADDING_MIN = 0;
  CODE888_STATUS_PADDING_MAX = 16;
  CODE888_STATUS_PADDING_DEFAULT = 0;
  // command 段外进程执行上限（复用单源：statusproc/测试共用，锚 grok COMMAND_TIMEOUT/MAX_COMMAND_OUTPUT/POLL_FAILURES_TO_PAINT）
  CODE888_STATUS_CMD_TIMEOUT_MS = 10000;
  CODE888_STATUS_CMD_MAX_BYTES = 65536;
  CODE888_STATUS_CMD_FAIL_PAINT_AFTER = 3;
  // 会话补丁/未跟踪文件 10MB 帽（复用单源：session Capture tracked/untracked 共用，防超大 patch 内存风暴）
  CODE888_SESSION_PATCH_MAX_BYTES = 10 * 1024 * 1024;
  // 文件/帧上限（复用单源：fold 1MiB / tui image 50MB/64MiB / rpc 8MiB 帧头）
  CODE888_FOLD_MAX_BYTES = 1024 * 1024;
  CODE888_TUI_IMAGE_MAX_FILE_BYTES = Int64(50) * 1024 * 1024;
  CODE888_TUI_IMAGE_MAX_BYTES = 64 * 1024 * 1024;
  CODE888_RPC_MAX_FRAME_HEADER = 8 * 1024 * 1024;
  // 事件/布局上限（复用单源：session 64 攒批 / fold 512 截断 / tui image 40×24 占位 / runtime 16 缓存）
  CODE888_EVENT_SYNC_BATCH = 64;
  CODE888_FOLD_MAX_COUNT = 512;
  // D-T5/D-T7 diff 降级阈值唯一单源（中缀 n·m>1e6 降级左删+右增；tui.tree×2 + session.export×1 四处互链，改值须四处同改；改值先改 pin，见 version CONTRACT §5）
  CODE888_DIFF_DEGRADE_PROD = 1000000;
  CODE888_TUI_IMAGE_MAX_COLS = 40;
  CODE888_TUI_IMAGE_MAX_ROWS = 24;
  // T2：半块解码 LRU 槽数（复用单源：同屏多图轮替不重解；round-robin 逐出；
  // 语义见 tui.render TuiHalfCacheFind/Store；改值先改 pin，见 version CONTRACT §5）
  CODE888_TUI_IMAGE_LRU_CAP = 4;
  CODE888_GIT_CFG_CACHE_CAP = 16;
  { git CLI 兜底统一超时（复用单源：worktree/git 全部 RunIn 经此；锚 codex 5s 偏短不取，
    取 15s 容大仓 prune/diff；改值先改 pin，见 version CONTRACT §5） }
  CODE888_GIT_CLI_TIMEOUT_MS = 15000;
  // K1.1: 缺键档位迁移截止（ppUnspecified 兼容旧语义至该版本，其后按 read-only 收紧；
  // 改值先改 pin，见 version CONTRACT §5）
  CODE888_PERMISSION_DEPRECATION_DUE = '0.2.0';
  // 工具/注入/韧性上限（复用单源：tools 64KiB/2000行/64/8192 + exec 默认 2min（锚 opencode 2min；codex 10s 偏短不取），server 32KB/128KB，provider/http 10s/1MiB/5s）
  CODE888_TOOL_OUTPUT_MAX_LINES = 2000;
  CODE888_TOOL_OUTPUT_MAX_BYTES = 65536;
  CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS = 120000;
  CODE888_TOOL_EXEC_MAX_TIMEOUT_MS = 3600000;
  CODE888_TODO_MAX_ITEMS = 64;
  CODE888_PLAN_MAX_CHARS = 8192;
  CODE888_INJECT_MAX_PER_FILE = 32768;
  CODE888_INJECT_MAX_TOTAL = 131072;
  CODE888_IDE_INJECT_MAX_ITEMS = 64;
  CODE888_LLM_RETRY_CAP_MS = 10000;
  CODE888_SSE_ERR_BODY_CAP = 1048576;
  // K3 MCP 生产级：不可达退避（锚 grok-build xai-grok-mcp：60s cooldown / 600s lease；
  // 改值先改 pin，见 version CONTRACT §5；语义见 tools.mcp McpNoteUnreachable/McpCoolingDown）
  CODE888_MCP_COOLDOWN_MS = 60000;
  CODE888_MCP_LEASE_MS = 600000;
  // K3 MCP 生产级：图标摄取配额（锚 grok-build xai-grok-mcp owned_clients/icon：
  // 8 图/每图 64KB/总量 512KB；改值先改 pin，见 version CONTRACT §5；
  // 语义见 tools.mcp McpCheckIconQuota）
  CODE888_MCP_ICON_MAX_COUNT = 8;
  CODE888_MCP_ICON_MAX_BYTES = 64 * 1024;
  CODE888_MCP_ICON_TOTAL_MAX_BYTES = 512 * 1024;
  // W2 MCP minimal loop: call timeout + OAuth discover + naming caps
  // (single source; change requires pin update per version CONTRACT §5)
  CODE888_MCP_CALL_TIMEOUT_DEFAULT_MS = 30000;
  CODE888_MCP_CALL_TIMEOUT_MAX_MS = 120000;
  CODE888_MCP_OAUTH_DISCOVER_MS = 5000;
  CODE888_MCP_NAME_MAX = 64;
  CODE888_MCP_QUALIFIED_MAX = 256;
  CODE888_SSE_ERR_SETTLE_MS = 5000;
  // SSE idle 看门狗：超此毫秒无块即终端错误（缺省；总 10min 上限内，防滴流挂死）
  CODE888_SSE_IDLE_TIMEOUT_MS = 120000;
  // mermaid/动效渲染预算（复用单源：mermaid 100×24×4/128/512/2M，motion 15fps 锚 grok）
  CODE888_MERMAID_MAX_WIDTH = 100;
  CODE888_MERMAID_LABEL_WIDTH = 24;
  CODE888_MERMAID_LABEL_LINES = 4;
  CODE888_MERMAID_MAX_NODES = 128;
  CODE888_MERMAID_MAX_EDGES = 512;
  CODE888_MERMAID_MAX_CELLS = 1 shl 21;
  CODE888_MOTION_FPS = 15;   // 动效节拍上限（t13i：三仓一律卡节拍不卡行数，见 UX.md §1.4）
  // P2-169 动效消费面：新块 fade 首 300ms 线性 0→1；新内容锚闪 2 次
  // （4 × 200ms 相）后静态常显。改值先改 pin，见 version CONTRACT §5。
  CODE888_MOTION_FADE_MS = 300;
  CODE888_TUI_UNSEEN_BLINK_MS = 800;
  CODE888_TUI_UNSEEN_BLINK_PHASE_MS = 200;
  // 选区拖到视口边缘的自滚（t13m）。锚 grok-build `EDGE_THRESHOLD = 2`
  // （scrollback/text_selection.rs:35）与速度阶梯上限（:69-77，裸字面量
  // 1·2·3·5）——三仓里只有 grok-build 实现了拖选边缘自滚（codex 无鼠标输入、
  // opencode 全委托未安装的 @opentui/core），这套数值是现有唯一实证来源。
  CODE888_TUI_SEL_EDGE_ROWS = 2;        // 边缘带行数：绝对常量，不随视口高度缩放
  CODE888_TUI_SEL_AUTOSCROLL_MAX = 5;   // 自滚速度上限（行/拍）
  // TUI 布局断点与容器预算（复用单源：布局 80/16/48/2/1/44/24/80 与容器 12/2/1/4，锚 LAYOUT.md §2）
  CODE888_LAYOUT_W_NARROW = 80;
  CODE888_LAYOUT_H_SHORT = 16;
  CODE888_LAYOUT_H_TALL = 48;
  CODE888_LAYOUT_PAD_NORMAL = 2;
  CODE888_LAYOUT_PAD_NARROW = 0;
  CODE888_LAYOUT_SIDE_GAP = 1;
  CODE888_LAYOUT_SIDE_MAX_W = 44;
  CODE888_LAYOUT_SIDE_MIN_W = 24;
  CODE888_LAYOUT_MAIN_MIN_W = 80;
  { 左会话树固定宽（SESSION-TREE.md §2：左 32 列；wide 专属，窄屏隐藏） }
  CODE888_LAYOUT_TREE_W = 32;
  CODE888_LAYOUT_COMPOSER_H = 2;
  CODE888_LAYOUT_STATUS_H = 1;
  CODE888_LAYOUT_HINT_H = 1;
  CODE888_LAYOUT_SHORT_MERGED_H = 1;
  CODE888_LAYOUT_WORKBENCH_MAX_H = 12;
  CODE888_LAYOUT_WORKBENCH_BORDER_H = 2;
  CODE888_LAYOUT_TABBAR_H = 1;
  CODE888_LAYOUT_SUBVIEW_MAX_H = 4;
  // 回滚缓冲折叠与包裹预算（复用单源：折叠 8/10 / 包裹 100 / 头 48 / 按钮列 12，锚 LAYOUT §5.1）
  CODE888_SCROLL_FOLD_TOOL_ROWS = 8;
  CODE888_SCROLL_FOLD_GROUP_MAX = 10;
  CODE888_SCROLL_WRAP_DEFAULT = 100;
  CODE888_SCROLL_MAX_HEADER = 48;
  CODE888_SCROLL_MERMAID_BUTTON_COL = 12;
  // TUI 会话与交互节拍（复用单源：滚轮 3 行 / OSC52 100KB / 复制提示 2s / 最近工具 8 / 子代理 24 / 待办 12 / 完成 8 / 滚动 16ms/80ms，锚 codex/grok SCROLL §3 + clipboard_copy.rs + S21/S32/S27/S34）
  CODE888_TUI_SCROLL_WHEEL_LINES = 3;
  { T-34：`tui.scroll.step` 的合法区间（与 config schema 的 1..100 同值；
    schema 是 CLI/env 第一道闸，这里给非 CLI 装配路径与运行期 setter 兜底）。 }
  CODE888_TUI_SCROLL_WHEEL_MIN = 1;
  CODE888_TUI_SCROLL_WHEEL_MAX = 100;
  CODE888_TUI_OSC52_MAX_BYTES = 100000;
  // t13q：读系统剪贴板的子进程 deadline 与粘贴体积上限。
  // deadline 是必需项而非调优项——子进程读的是外部工具（锚 grok-build 明确
  // 要求「所有子进程必须带 deadline + 预先关闭 stdin + 管道落临时文件」，
  // 否则管道写阻塞会冻住 UI 线程）。1500ms 够 X11 冷启动。
  CODE888_TUI_CLIP_READ_MS = 1500;
  // 粘贴体积上限：**拒绝**而非截断（锚 codex clipboard_copy.rs:488-493 的
  // 「reject, don't truncate」——截断出来的半段文本粘进 composer 比不粘更坏）。
  // 64KB 远超任何一次人手粘贴。
  CODE888_TUI_CLIP_PASTE_MAX_BYTES = 65536;
  CODE888_TUI_COPY_HINT_SEC = 2.0;
  CODE888_TUI_MAX_RECENT_TOOLS = 8;
  CODE888_TUI_MAX_SUBAGENTS = 24;
  CODE888_TUI_MAX_TODOS = 12;
  CODE888_TUI_COMPLETE_MAX_PROMPTS = 8;
  CODE888_TUI_SCROLL_FRAME_SEC = 0.016;
  CODE888_TUI_SCROLL_GAP_SEC = 0.08;
  // TUI 视图/同步/持久化上限（复用单源：面板 2 行 / 搜索 8 命中 / 补全目录 500 / 语法 mermaid 标签 11 / 动效 8 帧 / picker 12/10/10 / 折叠 1 版，锚 LAYOUT §4.1/§4.2 + S43 + S33 + UX §2）
  CODE888_TUI_PANEL_MIN_H = 2;
  CODE888_TUI_MODAL_SEARCH_MAX_HITS = 8;
  CODE888_TUI_RUNTIMEPORT_MAX_ENTRIES = 500;
  CODE888_TUI_SYNTAX_MERMAID_LABEL_BYTES = 11;
  CODE888_TUI_SPINNER_COUNT = 8;
  CODE888_TUI_PICKER_RECENT_MAX = 12;
  CODE888_TUI_PICKER_RECENT_VIS = 10;
  CODE888_TUI_PICKER_COMPLETE_MAX = 10;
  { P3-bptui：断点调用选择器候选帽（子树 tool_use 扫描上限；64 与断点表
    单会话封顶同值，picker 永远装得下全表语义）。 }
  CODE888_TUI_BREAKPOINT_CAND_CAP = 64;
  CODE888_TUI_FOLD_VERSION = 1;
  { M-memo：备忘录上限三件（单源；锚 grok MAX_MANUAL_OBSERVATION_BYTES 64KB
    单条 + memory 1000 条库容；条目不可变，置顶/归档只改 index.json）。 }
  CODE888_TUI_MEMO_VERSION = 1;
  CODE888_TUI_MEMO_MAX_BYTES = 65536;
  CODE888_TUI_MEMO_MAX_COUNT = 1000;
  { R27 tab 显示宽单源（显示列）：渲染期把 #9 展开为 4 空格并记 4 列
    （render.row.RenderRow 绘制、selection.RowDisplayStep 宽度步进）；
    缓冲与文件保原始 #9 字节（文件编辑器往返保真）。
    锚 grok-build textarea tab_width=4（与 scrollback appearance 同值）；
    拒 codex 三口径并存（composer 1 列 / diff 4 列 / transcript 8 列制表位）。 }
  CODE888_TUI_TAB_WIDTH = 4;
  { E4 运行时可配 tab 宽（`tui.editor.tab_width`）合法区间：三处共读
    （config schema / options 钳制 / selection 单源），禁第二套阈值。 }
  CODE888_TUI_TAB_WIDTH_MIN = 1;
  CODE888_TUI_TAB_WIDTH_MAX = 16;
  // TUI 循环与渲染几何（复用单源：流式 16ms / 倒计时 250ms / mermaid 列距 3 / 行距 2 / 序列间隙 2 / 内边 1 / token 千分位 1K/1M/1B/1T，锚 EVENTLOOP + LAYOUT + S42）
  CODE888_TUI_TICK_STREAM_MS = 16;
  { T-14 装载期输入回显：core 主循环在输入批次后要再 poll 一次才回到
    Render；装载期把该 poll 窗压到 4ms，端到端回显（poll 窗 + 帧）
    才能守住 16ms 预算。装载完成即回正常节拍。 }
  CODE888_TUI_TICK_LOAD_MS = 4;
  CODE888_TUI_TICK_RETRY_MS = 250;
  { 空闲轮询超时（关闸 0.1%）：双闲时事件等待从 core 默认 200ms 放到此值；
    输入仍由 PollEvent 阻塞等待即时唤醒，延迟不变；2000ms 下 15s 窗量子
    自唤醒期望 ~0，关闸 1.5 tick 下留足余量。 }
  CODE888_TUI_TICK_IDLE_MS = 2000;
  { 动画续帧节拍（1000 div CODE888_MOTION_FPS = 66ms）。只在动画门开
    （动画开关 ∧ turn 活跃）时经 core RequestAnimationFrame 生效，门关即
    回落 CODE888_TUI_TICK_IDLE_MS。不变式：**节拍 ≥ 标称 fps**——步长一旦
    整除 shimmer(2s)/breathing(1s) 周期，两个连续场会永久停在相位 0。
    66ms × 15fps = 0.99 帧/拍，恰好不整除任何周期。 }
  CODE888_TUI_TICK_ANIM_MS = 1000 div CODE888_MOTION_FPS;
  { T12：resize 16ms 合并窗（单源；锚 grok RESIZE_DEBOUNCE 16ms；
    loop.services LoopResizeCoalesce 窗内合并取最新、窗外放行）。 }
  CODE888_TUI_RESIZE_MERGE_MS = 16;
  { R836：本地 run 请求节拍踢一程窗（单源）。Enter/续跑后本窗内下一 tick 用
    流节拍 16ms 重跑泵：turn 由运行时落账有一拍延迟，空闲节拍（2000ms）下
    首帧要空等到下一个空闲拍才上屏（实测 Enter→对话框上屏 2.0s，全程零帧）；
    踢一程把首帧拉到 1 tick，turn 真起后 ScrollStreamActive 自然接管快节拍，
    窗过期即交回仲裁（空闲闸 0.1% 口径不变：只在请求后短暂窗内快拍）。 }
  CODE888_TUI_TURN_KICK_MS = 2000;
  { R-B76：输入后短踢窗（ms）。一个读批次可能只吐第一个事件，尾部还在读
    缓冲里；空闲闸 2000ms 会让尾字符等满一窗（实测爆发 3 字符只显示 1 个，
    第 2s 才补齐）。100ms 覆盖批次尾部，又不把空闲 CPU 拉成快拍。 }
  CODE888_TUI_INPUT_KICK_MS = 100;
  { T12：mermaid 同步渲染三重封顶（单源；渲染入口钳制超限 fail-closed
    截断/拒收；worker 线程/子进程书面 defer，见 tui CONTRACT T12）。 }
  CODE888_TUI_MERMAID_MAX_COLS = 200;
  CODE888_TUI_MERMAID_MAX_ROWS = 60;
  CODE888_TUI_MERMAID_MAX_PIXELS = 48000;
  CODE888_TUI_MERMAID_GAP_X = 3;
  CODE888_TUI_MERMAID_GAP_Y = 2;
  CODE888_TUI_MERMAID_SEQ_GAP = 2;
  CODE888_TUI_MERMAID_SEQ_PAD = 1;
  CODE888_TUI_TOKENS_D1 = 1000;
  CODE888_TUI_TOKENS_D2 = 1000000;
  CODE888_TUI_TOKENS_D3 = 1000000000;
  CODE888_TUI_TOKENS_D4 = Int64(1000000000000);
  // Provider/Theme/Hooks 微阈值（复用单源：anthropic 默认 4K token / hooks 执行器 4K 容量·5s 门限 / 主题 eps 1e-9 + surface/rowfocus/对比度 3.0 + workbench 6%/3%/7:1/4.5:1，锚 provider/ hooks/ ThemeValidate）
  CODE888_PROVIDER_ANTHROPIC_DEFAULT_MAX_TOKENS = 4096;
  CODE888_HOOKS_EXEC_CAPACITY = 4096;
  CODE888_HOOKS_GATE_TIMEOUT_MS = 5000;
  CODE888_TUI_THEME_EPS = 1e-9;
  CODE888_TUI_THEME_SURFACE_DELTA = 0.025;
  CODE888_TUI_THEME_ROWFOCUS_DELTA = 0.045;
  CODE888_TUI_THEME_CONTRAST_MIN = 3.0;
  CODE888_TUI_THEME_WORKBENCH_SURFACE = 0.060;
  CODE888_TUI_THEME_WORKBENCH_BORDER = 0.030;
  CODE888_TUI_THEME_WORKBENCH_TEXT = 7.0;
  CODE888_TUI_THEME_WORKBENCH_SOFT = 4.5;
  // Theme 语法/语义/交互细阈（复用单源：popup 1.5 + text/soft 1.15 + 语法 2.0/2.5/1.90/1.14/1.30/1.15/1.06/1.05 + 交互 0.020/0.015/0.010/0.003/1.08/1.01，锚 ThemeValidate 细粒度双轨）
  CODE888_TUI_THEME_POPUP_THUMB = 1.5;
  CODE888_TUI_THEME_TEXT_SOFT = 1.15;
  CODE888_TUI_THEME_SYNTAX_KW_COMMENT = 2.0;
  CODE888_TUI_THEME_SYNTAX_STR_COMMENT = 2.5;
  CODE888_TUI_THEME_SYNTAX_NUMBER_COMMENT = 2.5;
  CODE888_TUI_THEME_SYNTAX_TYPE_COMMENT = 1.90;
  CODE888_TUI_THEME_SYNTAX_OP_TEXT = 1.14;
  CODE888_TUI_THEME_SYNTAX_KW_TEXT = 1.30;
  CODE888_TUI_THEME_SYNTAX_TYPE_NUMBER = 1.15;
  CODE888_TUI_THEME_SYNTAX_TYPE_TEXT = 1.06;
  CODE888_TUI_THEME_SYNTAX_STRING_OP = 1.05;
  CODE888_TUI_THEME_SYNTAX_NUMBER_TEXT = 1.13;
  CODE888_TUI_THEME_SYNTAX_KW_TYPE = 1.06;
  CODE888_TUI_THEME_SYNTAX_STR_TYPE = 1.04;
  CODE888_TUI_THEME_SYNTAX_TYPE_OP = 1.05;
  CODE888_TUI_THEME_SYNTAX_KW_STRING = 1.10;
  CODE888_TUI_THEME_SYNTAX_KW_NUMBER = 1.07;
  CODE888_TUI_THEME_SYNTAX_NUMBER_OP = 1.03;
  CODE888_TUI_THEME_SEMANTIC_PRIMARY_SECONDARY = 1.03;
  CODE888_TUI_THEME_SEMANTIC_PRIMARY_ACCENT = 1.06;
  CODE888_TUI_THEME_SEMANTIC_SECONDARY_ACCENT = 1.15;
  CODE888_TUI_THEME_HOVER_DELTA = 0.020;
  CODE888_TUI_THEME_SELECTION_DELTA = 0.015;
  CODE888_TUI_THEME_DISABLED_DELTA = 0.010;
  CODE888_TUI_THEME_POPUP_BG_DELTA = 0.003;
  { 弱线/轮次轨：装饰线只需可见（lift>0），阈按五套实测 minima 取整：
    Line lift min 0.0105 → 0.005；Rail lift min 0.0361 → 0.020；
    Rail vs Bg min 1.61 → 1.5；RailActive(=Primary) vs Rail min 3.79 → 1.5 }
  CODE888_TUI_THEME_LINE_DELTA = 0.005;
  CODE888_TUI_THEME_RAIL_DELTA = 0.020;
  CODE888_TUI_THEME_RAIL_CONTRAST_MIN = 1.5;
  CODE888_TUI_THEME_RAIL_ACTIVE_DISTINCT = 1.5;
  CODE888_TUI_THEME_HOVER_SELECTION = 1.08;
  CODE888_TUI_THEME_SELECTION_DISABLED = 1.01;
  // Theme warn 薄余量阈（复用单源：T02 1.005-1.02 + T04 1.02-1.08 + 保留 1.32/1.16，锚 ThemeValidateWarn 薄余量分级，精确0.01）
  CODE888_TUI_THEME_WARN_1_01 = 1.01;
  CODE888_TUI_THEME_WARN_1_005 = 1.005;
  CODE888_TUI_THEME_WARN_1_02 = 1.02;
  CODE888_TUI_THEME_WARN_1_03 = 1.03;
  CODE888_TUI_THEME_WARN_1_04 = 1.04;
  CODE888_TUI_THEME_WARN_1_05 = 1.05;
  CODE888_TUI_THEME_WARN_1_06 = 1.06;
  CODE888_TUI_THEME_WARN_1_07 = 1.07;
  CODE888_TUI_THEME_WARN_1_08 = 1.08;
  CODE888_TUI_THEME_WARN_1_16 = 1.16;
  CODE888_TUI_THEME_WARN_1_32 = 1.32;
  // Server 富化列表单源（锚 SupersetRow 首屏占位 + single-cursor 分页）
  CODE888_SERVER_LIST_LIMIT = 64;
  CODE888_SERVER_PREVIEW_CHARS = 80;
  // Server 连接收尾单源（B11：writer 排空宽限；超时后放弃等待任务照常返回）
  CODE888_SERVER_WRITER_DRAIN_MS = 5000;
  { L1-8 cost 灰显行文案单源（caps.Cost 永 False=服务端计费不支持，hub 侧
    已定不做；本地换算现货见 tools BillingToMicroCents；doctor 第 8 行消费，
    只报不拦非 Severe——与 lan tcp probe 行同门）。 }
  CODE888_COST_CAPS_NOTE = 'cost: server billing unsupported (caps.Cost=False); local estimate via tools BillingToMicroCents';
  // Provider 默认模型与渲染掩码（复用单源：各族默认模型 + mermaid 掩码 1/2/4/8 + 模态动作数 7 + 框线字形，锚 assemble + Canvas Mask + TREE §3.2）
  // T-23：五族默认模型单源（model 选择/清单/状态栏/装配共用；改值只改这里）
  CODE888_PROVIDER_DEFAULT_CLAUDE_MODEL = 'claude-sonnet-4-20250514';
  CODE888_PROVIDER_DEFAULT_OPENAI_MODEL = 'gpt-4o-mini';
  CODE888_PROVIDER_DEFAULT_GEMINI_MODEL = 'gemini-2.5-flash';
  CODE888_PROVIDER_DEFAULT_GROK_MODEL = 'grok-beta';
  CODE888_PROVIDER_DEFAULT_FAKE_MODEL = 'fake-model';
  CODE888_PROVIDER_DEFAULT_REPLAY_MODEL = 'replay';
  CODE888_TUI_MERMAID_BIT_U = 1;
  CODE888_TUI_MERMAID_BIT_D = 2;
  CODE888_TUI_MERMAID_BIT_L = 4;
  CODE888_TUI_MERMAID_BIT_R = 8;
  CODE888_TUI_MODAL_ACT_COUNT = 10; { P3-bptui：copy/export/search/fold/breakpoint/close/fork/xdiff/locate/diff }
  { R-B72：两个**独立**可见性开关的规范 id（顺序见 SessionModalActionNames）。
    export 的可见动作掩码要用它们，而 export 不引 tui.app（避免环）——
    app 侧 kModalAct* 直接别名到这两个值。 }
  CODE888_TUI_MODAL_ACT_JUMPFAIL = 8;
  CODE888_TUI_MODAL_ACT_DIFF = 9;
  CODE888_TUI_MERMAID_FRAME_TL = '┌';
  CODE888_TUI_MERMAID_FRAME_TR = '┐';
  CODE888_TUI_MERMAID_FRAME_BL = '└';
  CODE888_TUI_MERMAID_FRAME_BR = '┘';
  CODE888_TUI_MERMAID_FRAME_H = '─';
  CODE888_TUI_MERMAID_FRAME_V = '│';
  // K11 workflow 常量护栏单源（锚 grok xai-workflow：MAX_WORKFLOW_PHASES=64 /
  // MAX_HOST_CALLS=10000；MAX_PARALLEL 收敛为 8=team/jobs/sched agent 上限，
  // 拒 grok 1024——Pascal 每 agent 一 OS 线程，50 即 50 线程起步；
  // 改值先改 pin，见 version CONTRACT §5）
  CODE888_WORKFLOW_MAX_PHASES = 64;
  CODE888_WORKFLOW_MAX_PARALLEL = 8;
  CODE888_WORKFLOW_MAX_HOST_CALLS = 10000;
  CODE888_WORKFLOW_JOURNAL_MAX_BYTES = Int64(64) * 1024 * 1024;
  // D 章 T2：turn 执行池容量护栏单源（= sched TurnCaps.MaxRunning =
  // daemon turn 池 workers；运行位跟 turn 池走，改值先改 pin，见 CONTRACT §5）
  CODE888_TURN_POOL_CAP = 8;
  // K14 主题量化 rollout 单源（0=关=既有视觉不变，1=开；弱终端才量化；
  // 改值先改 pin，见 version CONTRACT §5）
  CODE888_TUI_QUANT_ROLLOUT = 0;
  CODE888_TUI_QUANT_THROUGHPUT_MAX_US = 2000;
  // FM-G/FM-F 文件预览与拍平配额（复用单源：filepane 文本预览封顶 +
  // 可视窗拍平上限共用；改值先改 pin，见 version CONTRACT §5）
  CODE888_TUI_FILE_PREVIEW_MAX_ROWS = 32;
  CODE888_TUI_FILE_PREVIEW_MAX_BYTES = 32768;
  CODE888_TUI_FILE_FLATTEN_MAX = 100000;
  // E-EDITOR 文件编辑与高亮配额（复用单源：editor.doc/editor.document 打开帽
  // + editor.highlight 双帽；高亮行帽/行长帽锚 codex
  // MAX_HIGHLIGHT_LINES/LINE_BYTES；字节帽**并文件帽**（R28 裁决：消灭
  // 「可开面但无升级面」的 512KiB–1MiB 死带；每拍成本 O(SLICE) 有界，
  // band 顶档实测见 build/logs/r28-band-probe.log）；撤销史上下限由 core
  // IInputEditor 自持（UNDO_MAX/UNDO_MAX_BYTES），不作 app 常量；
  // 改值先改 pin，见 version CONTRACT §5）
  CODE888_TUI_FILE_MAX_BYTES = 1024 * 1024;
  // E3-T6 只读降级上限：超过写帽（1 MiB）但 ≤ 本值的文件以只读面打开
  // （浏览/查找/复制可用，编辑与保存 fail-closed）；超过本值仍拒绝打开，
  // 避免只读路径变成无界内存入口。改值先改 pin。
  CODE888_TUI_FILE_READONLY_MAX_BYTES = 8 * 1024 * 1024;
  CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES = CODE888_TUI_FILE_MAX_BYTES;
  CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES = 10000;
  // E3-T7 保存前侧写后缀（同路径保留最近 1 份；用户可见文件名，改名即迁移
  // 面）。分片拼接：uses 图提取不剥字符串，整写会造出假单元边（check-modules
  // UNKNOWN-DEP code888.bak）。
  CODE888_TUI_FILE_BAK_SUFFIX = '.code888' + '.bak';
  CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINE_BYTES = 4096;
  // E2-T1 高亮泵分片步长（复用单源：loop 泵每次 UpgradeToLine 请求的前沿
  // 行数量子；E3-T3 起拍内可连推进多片，见下条预算；改值先改 pin）
  CODE888_TUI_EDIT_HIGHLIGHT_SLICE = 64;
  // E3-T3 高亮泵拍内时间预算 = 1/4 帧（4ms）：预算内尽量推进、到预算即让帧；
  // 拍内行数上限复用 CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES（整篇行帽）。
  // 改值先改 pin，见 version CONTRACT §5
  CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US = 4000;
  // E3-T7 文件指纹 stat 节流（毫秒）：编辑页在场时 loop tick 至多每 1s 取
  // 一次 size+mtime 判外部变更（观察事件只作信号，判据恒为指纹对比）。
  // 改值先改 pin。
  CODE888_TUI_EDITOR_STAT_INTERVAL_MS = 1000;
  // E3-T6 wrap 断点行缓存条数（键 = 行号 + 视口列宽 + 内容世代）：稳态命中
  // 即零重算；编辑使世代 +1 → 可见行才重算（O(可见)）。64 = 200×40 PTY 正文
  // 行数（38）的余量，直接映射槽（行号 mod 64）使可见行零碰撞。改值先改 pin。
  CODE888_TUI_EDITOR_WRAP_CACHE_LINES = 64;
  // E3-T6 单行断点缓存段数上限：超帽长行不进缓存（每帧按需全扫，正确性不变，
  // 只占一份复用 scratch）。段总数受文件字节帽约束（1 MiB / 最小列宽），
  // 实存上界约 20 万列 → 缓存实际驻留 ~百 KB 级。改值先改 pin。
  CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS = 32768;
  // E3-T6 wrap 关时 Alt+Left/Right 的水平滚动步长（显示列）。改值先改 pin。
  CODE888_TUI_EDITOR_HSCROLL_STEP = 8;
  // E3-T3 行渲染服务 token 池集数（每集 8 路；行身份定集，滚动跨屏行复用；
  // 同集超路仅轮转换出，正确性不变）。逐条目 token 缓冲首次按需 64 个起步、
  // 按真实需要扩容（稳态零分配）。改值先改 pin。
  CODE888_TUI_ROWTOKEN_CACHE_CAP = 256;

{$IFDEF CODE888_USE_GENERATED_BUILDINFO}
  {$I code888.buildinfo.generated.inc}
{$ELSE}
  {$I code888.buildinfo.inc}
{$ENDIF}

function Code888VersionLine: string;
function Code888VersionJson: string;

implementation

function Code888VersionLine: string;
begin
  Result := CODE888_NAME + ' ' + CODE888_VERSION + ' (' +
    CODE888_BUILD_CHANNEL + ', ' + CODE888_BUILD_COMMIT_SHORT +
    ', core ' + CODE888_BUILD_CORE_SHORT +
    ', fpc ' + CODE888_BUILD_FPC +
    ', ' + CODE888_BUILD_DATE + ')';
end;

function Code888VersionJson: string;
begin
  { Values are semver/hex/channel/date/fpc version; no escaping needed. Keep the
    unit pure (no nextpas.core dependency) per docs/version/CONTRACT.md. }
  Result := '{"name":"' + CODE888_NAME + '"' +
    ',"version":"' + CODE888_VERSION + '"' +
    ',"channel":"' + CODE888_BUILD_CHANNEL + '"' +
    ',"commit":"' + CODE888_BUILD_COMMIT + '"' +
    ',"commit_short":"' + CODE888_BUILD_COMMIT_SHORT + '"' +
    ',"core_rev":"' + CODE888_BUILD_CORE_REV + '"' +
    ',"core_short":"' + CODE888_BUILD_CORE_SHORT + '"' +
    ',"fpc":"' + CODE888_BUILD_FPC + '"' +
    ',"build_date":"' + CODE888_BUILD_DATE + '"' +
    ',"dirty":';
  if CODE888_BUILD_DIRTY then
    Result := Result + 'true}'
  else
    Result := Result + 'false}';
end;

end.
