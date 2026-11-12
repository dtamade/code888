# 长期机制第 9 轮（TUI 启动告知 permission.profile 模式）

## ① 真 LLM 端到端观察（真端点、真 tmux、真任务）
`~/.cache/gotmp/opencode/ru9-real.py` + `realuse-r9-screen.txt`：
隔离 HOME 复制用户 `~/.code888`（配置/凭据分离，key 不打印），临时
workdir 放 `README.md` + `main.pas`，真 tmux + 真端点（`hy4free`）让
agent「读文件并指出入口」。

屏上抓到**真实使用摩擦**：
- 用户级 `config.toml` **未配 `permission.profile`** → TUI 默认
  `ppUnspecified`（`Trusted=false`）→ 第一个动作 `ListDir`（只读）即弹
  `确认 · ListDir`（`[y] 批准 [a] 总是允许 [n] 拒绝`）；
- ELAPSED 110s 全卡在确认框，BOOT 屏**零提示**：真人不知道自己在
  「逐次确认」模式，也不知道 `/profile` 或配置键可解。

## 事实核对（不擅自改安全策略）
- 契约 `docs/workspace/permission/CONTRACT.md` §4.7：`ppUnspecified` →
  Trusted 原样（默认 false，fail-closed），**兼容旧行为**；迁移截止
  `0.2.0` 收紧 read-only；已携 `ProfileDeprecated` 纯标志 +
  `workspace.permission.PermissionProfileWarning` 文面单源。
- 但 `tui.launch` **没有消费**这条警告（`LPres.Problem` 只覆盖 config
  schema 降级），`launch.policy` 又明确「不拉入 workspace.permission」——
  这是**漏接一根线**，不是裁决 bug。故本轮只补「告知」，裁决零变化。

## 四家对照（只读）
| 仓 | 权限/确认指引 | 借鉴/拒绝 |
|---|---|---|
| codex | 拒绝/确认文案附具体配置或参数路径 | **借**：告知要能照做 |
| opencode | 权限提示给出可选项与切档方式 | 借「给出路」 |
| grok-build / dsh | 错误分类 + 下一步 | 借「不静默」 |
| **本仓现状** | `ppUnspecified` 默认逐次确认但启动零提示 | 缺口 |

## 失败优先门（先红）
`tests/tui/test_app.lpr:TestTuiProfileHintText` 直驱
`launch.policy.TuiProfileHintText`：
- `'unspecified'` → 含 `permission.profile` + `/profile` + `confirmation`；
- `'read-only'` → 含 `/profile` + `denied`；
- `'workspace'`/`'full-access'` → 空串（零扰动负控）；
- `'bogus'` → fail-closed 仍给 `/profile` 提示（不静默）。
先落**桩**（返回 `''`）跑门：**40 passed / 1 failed**
（`unspecified names config key:`）。

## 落地（R-B16，零新边、复用既有 stderr 机制）
1. `launch.policy.TuiProfileHintText(const AProfileStr: string): string`
   纯函数：`unspecified` → 「逐次确认 + config 键 + /profile」；
   `read-only` → 「write/exec/net 被拒 + /profile」；信任档 → ''。
   发现并修一处**往返不一致**：`PermissionProfileToStr` 产出 `'unspecified'`
   但 `ParsePermissionProfile` 只认配置名（未知 fail-closed read-only），
   故先做 `''/'unspecified'` 往返识别，其余仍交 Parse fail-closed。
2. `tui.launch`：`ResolveTrustedProfileOverride` 之后按
   `TuiProfileHintText` 输出 `note: …` 到 stderr（与既有
   `warning: permission.profile=…` 同机制：进 alt screen 前写、退出后留
   scrollback）；不改任何裁决/装配。
3. `test_app` 注册 RB16 腿；`test_phase1` 曾试放但为 600s 重集成门，
   已回退（git diff 为空）。

## 证据
- `make code888` RC=0；`test_app` **41/0**；`check-modules` PASS。
- **stderr 探针**（真 tmux、隔离 HOME，`ru16-boot.py`）四项全 True：
  `NO_PROFILE_HINT` / `NO_PROFILE_PROFILE_CMD` /
  `FULL_ACCESS_HINT_ABSENT` / `FULL_ACCESS_CONFIRM`；stderr 段实测：
  `note: permission.profile not configured; tool calls ask for confirmation
  per call (set permission.profile=workspace|full-access in config, or use
  /profile)`。
- **真 LLM 端到端**（`ru16-real.py`，追加 `permission.profile="full-access"`
  后）：`CONFIRM_POPUP False`（对比未配时 ListDir 弹确认）、
  `ENTRY_MENTIONED True`（正确指出 main.pas），屏上 `ListDir` +
  两次 `ReadFile` + `Read main.pas · 4 lines` + 代码全文 + 最终回答，
  95s 完成——证明「告知 + 正确配置」后真任务顺滑。

## 观察项（登记不摊）
- `full-access` 下 Exec 仍守 `tools.exec_allowlist`（R-B15 已登记，
  安全策略变更待用户决策）。
- `ppUnspecified` 迁移到 read-only 的截止在 `0.2.0`（version 单源），
  到期后本提示文案随之失效，需同步。

## 纪律
不改裁决、不改阈、不放宽断言、零公网（真端点由用户授权）、key 不落
仓库/日志、`v0.1.0` tag 不动。
