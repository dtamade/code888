# 长期机制第 22 轮（真 LLM 无配置档位 + 确认盒路径）

## 来源
真 provider + 真 tmux 跑 `WriteFile` / `ReadFile`，隔离 HOME 且**不配**
`permission.profile`（契约 §4.7 的 ppUnspecified 旧语义）。发现两个问题：

1. **无配置被提前收紧成 read-only**：模型调用 `WriteFile`，结果是
   `PermissionDenied tool=WriteFile class=Write: profile read-only`，而
   契约要求无配置保持 `ppUnspecified`（0.2.0 才收紧）；启动提示还写着
   “tool calls ask for confirmation per call”，与实际矩阵不符。
2. **确认盒快捷键提示重复**：ReadFile 的确认盒里
   `Enter=批准 Esc=拒绝` 在内容区出现一次、footer 又出现一次；断点场景
   内容区还显示错误的“批准/拒绝”（footer 才是“放行一次/阻断本次”）。

## 根因
1. `ResolveTrustedProfileOverride` 对 `ppUnspecified` 返回
   `PermissionProfileToStr` 的 `'unspecified'`；runtime
   `ConfigureAssembly` 把非空串当 override 直接交给
   `ParsePermissionProfile`，而后者只认 `read-only/workspace/full-access`，
   `'unspecified'` 走非法值 fail-closed → **read-only**。
   `ProfileDeprecated` 审计标志也因此丢失。
2. `SessionViewConfirmRows` 在内容区又画了一行
   `SessionViewConfirmDenyRow`（`Enter=批准 Esc=拒绝`）/ feedback 提示；
   `TFrameCtl.ConfirmBox` 的 `ModalRenderFooter` 同一份再画一次。断点
   场景内容区那行是固定“批准/拒绝”，与 footer 的“放行一次/阻断本次”
   矛盾。

## 修法
1. `launch.policy.ResolveTrustedProfileOverride`：`ppUnspecified → ''`
   （空 override = 不覆盖），runtime 回落 config 提取（仍
   `ppUnspecified`）；显式 read-only/workspace/full-access 原样。
2. `TuiProfileHintText` 未配置文案改为与矩阵一致：
   “read/meta ask for confirmation per call, write/exec/net are denied”。
3. `view.confirm`：删除内容区的 feedback/deny 提示行（footer 单源）；
   `frame.ConfirmBox` 内容行数 3→2、`ModalRenderTrack` total 3→2。
   断点场景内容区只剩 `[y] 放行一次 [n] 阻断本次`，footer 同词。

## 门测
- `test_app`（R-B22 腿扩展）：
  - `ResolveTrustedProfileOverride(nil) = ''`（旧实现返回 `'unspecified'`）；
  - 未配置提示包含 `confirmation` + `write` + `denied`，不再暗示“所有工具
    都只问一次”。→ **42/0**。
- `test_session:TestConfirmBoxSingleFooter`（100×30，`SetConfirmPending('bash', …)`）：
  屏上 `Enter=批准` / `Esc=拒绝` 各**恰好 1 次**，标题/动作行仍在。→
  `test_tui_session` **252/0**。
- `make test-tui` **RC=0**。

## 证据（真 tmux 120×40，真 provider）
- 未配置 + `ReadFile seed.txt`：确认盒出现
  `确认 · ReadFile` / `permission policy requires confirmation` /
  `[y] 批准 [a] 总是允许 [n] 拒绝(附理由)` / footer
  `Enter=批准 Esc=拒绝`（**单份**）；`y` 后工具块
  `Read seed.txt · 1 lines` / `seed-content`，最终回答给出文件内容。
- 未配置 + `WriteFile denied.txt`：立即拒绝
  `PermissionDenied tool=WriteFile class=Write: not trusted`（修前是
  `profile read-only`），文件不存在；状态行给
  `set permission.profile=full-access …` 动作。
- 修前确认盒 8 行、`Enter=批准` 出现 2 次；修后 7 行、1 次。

## 观察项（登记不摊）
- 未配置档位下写/执行是整类拒绝而非逐次确认（契约 §4.7 旧语义）；0.2.0
  收紧后文案需再对齐。若未来要“首启可确认写”，属权限策略变更，需四家
  对照与门测，不在本轮。
- 下一步候选：`workspace`/`full-access` 可信档的真实 WriteFile 成功路径
  （工具块 `✎ write` + 文件内容 + 状态行），以及 Exec 风险门确认。

## 纪律
不改裁决、不放宽断言、真 LLM 只读/写临时 workspace、`v0.1.0` tag 不动。
