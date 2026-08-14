# tui 切片台账（M13 · SLICES）

> **进程台账，非权威**：状态以 [`ROADMAP.md`](../plans/ROADMAP.md) §1.3 / §8 为准；数字引用 §8 不复制。
> 本文件只回答「某切片做了什么、落点在哪」，供快速回溯；详细设计进各专题文档。

## 切片分组（按落点文档）

| 切片 | 内容一句话 | 落地日期 | 落点文档 |
|------|-----------|----------|----------|
| S1 | 主题切片（grok-night + WCAG 门测） | 08-09 | DESIGN.md |
| S2-S6 | 渲染管线压测 → ANSI 解析反哺 core → 虚拟 scrollback → 流式增量渲染 → 基准验收关闸 | 08-09 | PERFORMANCE.md §4 |
| S7 | app 层 Dispatch 核心（三区布局 + slash 解析 + 纯函数 reducer） | 08-09 | DESIGN.md |
| S8-S10 | 会话渲染闭环（IRuntimePort 依赖反转 + 三区合成 + Hint 轨 + 布局引擎断点矩阵） | 08-09 | LAYOUT.md |
| S11-S12 | 右栏面板栈 + 消息折叠/sticky headers | 08-09 | VIEWS.md |
| S13 | 文本选择（三态状态机 + 会话鼠标） | 08-09 | VIEWS.md · SCROLL.md |
| S14-S15 | 块渲染器注册表 + 子代理面板 | 08-09 | VIEWS.md |
| S16-S18 | 动画引擎 + 代码高亮 + slash 高级感 | 08-09 | UX.md |
| S19-S20 | 工作台容器 + 子视图切换 | 08-09 | WORKBENCH.md |
| S21 | 统一滚动（控制器全委托 core IScrollbar） | 08-09 | SCROLL.md |
| S22 | 响应树（派生索引 + 树级折叠 + 对话模态） | 08-09 | TREE.md |
| S23 | 真终端事件循环 + 会话集成（runtimeport 快照镜像桥） | 08-09~10 | EVENTLOOP.md |
| S24-S31 | 会话 picker / provider 装配 / 过滤 / Todo / INTEROP / 冒烟 / 恢复 / 空会话剔除 | 08-09~10 | ROADMAP §8 · EVENTLOOP.md（S23 承接） |
| S32-S38+3 | subagents / 键盘流录制 / 补全 / /optimize / 提示词库 / 空会话 / 双向匹配 / /new / slash 收尾 / 键位审计 / 粘贴 / 词删除 / 编辑态 Home/End | 08-10~11 | ROADMAP §8 · tui-keyboards.md（键位） |
| S39 | 响应树导航（Alt+↑/↓）+ 失败定位（taScrollToRow + 动态动作） | 08-12 | TREE.md §3.3 |
| S40 | 多行 composer ↑↓ 编辑器光标优先 | 08-13 | ROADMAP §8 |
| S41 | 折叠持久化（FoldTree ↔ 会话 ui.json，重启静默恢复） | 08-13 | CLOSEOUT-M13.md · TREE.md §3.3 |
| S42 | 子树统计（SubtreeStats 单遍聚合 + 模态统计脚注） | 08-14 | TREE.md §3.3 · CLOSEOUT-M13.md |
| S43 | 子树搜索（SearchText 全文 + TuiSearchTree 纯函数 + 搜索子模态） | 08-14 | TREE.md §3.3 · CLOSEOUT-M13.md |
| S44 | 对话对比（TuiDiffSubtree LCS + 对比子模态两阶段） | 08-14 | TREE.md §3.3 · CLOSEOUT-M13.md |

后缀说明：S32+/S33b/S35b/S38+/S38+2/S38+3/S39+ 为同号深化项（补丁切片，编号随主号）。

## 约定

- 新切片收口：当日登记 ROADMAP §8（摘要行式）+ 本表一行 + 更新 tui/README §6.2。
- 本表不复制测试数字（唯一记录 = ROADMAP §8）。
