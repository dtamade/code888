# tools CONTRACT.md

> code888/tools — 语义能力契约（Phase 0）  
> 决策 **D2 / D6 / D25**；权限只认 class 见 [`../workspace/permission/CONTRACT.md`](../workspace/permission/CONTRACT.md)。

## 1. 模块职责

注册并实现 **语义工具**（能力优先，D2）：读文件、观察 git、写文件、受控 Exec 等。  
经 `ToolSpec.PermissionClass` 交 runtime → permission 裁决；经 workspace 访问 git/逻辑根，**禁止**工具内 chdir 或直链 libgit2。

## 2. 公开类型

```pascal
type Tool = record
  name   : string
  spec   : ToolSpec          // 见 protocol：name, input schema, class, sideeffect
  Invoke : function(ctx: ToolContext; input: JSONValue): ToolResult
end;

type ToolContext = record
  logical_root : Path        // 仅逻辑根；禁止假设进程 cwd
  // permission 已在进入 Invoke 前裁决通过；ctx 可带 session 只读引用（实现定）
end;
```

`ToolSpec` / `ToolResult` / `PermissionClass` 以 **protocol** 为类型权威；permission 模块只做 `Decide(spec)`。

## 3. 工具目录（D25 冻结）

### 3.1 总表

| name | PermissionClass | Phase | 说明 |
|------|-----------------|-------|------|
| **ReadFile** | Read | **3 必达** | 读逻辑根下文件；input: path 等 |
| **ListDir** | Read | **3 建议** | 列目录；可与 ReadFile 同批 |
| **GitStatus** | Read | **3 必达** | 经 workspace/git 语义，不直链 git2 |
| **GitDiff** | Read | **3 必达** | 同上 |
| **WriteFile** | Write | **3 必达** | 写逻辑根下文件；策略串行（D6） |
| **Exec** | Exec | **3 必达（桩可）** | **受控例外 / fallback**（D2），非主模型；须白名单（permission 不变量） |
| **FetchUrl** | Net | **名已冻结 / 实现后移** | 经 core.http 实现内使用；非 Phase3 必达 |
| WorktreeCreate / Apply 等 | Meta 或专用 | **后移** | 优先走 WorkspaceCommand，不一定暴露为 LLM Tool |

### 3.2 不变量（目录级）

1. 每个工具 **必须** 声明 `PermissionClass`；注册表拒绝缺 class 的 spec。  
2. Runtime **Decide 只看 class，不看 name**（D6 / permission）。  
3. **Exec = 受控例外**，不是默认能力模型；Phase 3 允许 **桩**（固定拒绝或回显），但须走完整 Invoke + 裁决路径。  
4. Read 类可并行；Write / Exec / Net / Meta **策略串行**（D6）。  
5. Git* **只**调 workspace 门面，不 `uses` libgit2。  
6. FetchUrl **不**经 code888 公开 HttpClient；实现内 `nextpas.core.http`（D18）。  
7. 逻辑根外路径 → 拒绝（PermissionDenied 或 ToolResult.ok=false，须可测）。  

### 3.3 与 WorkspaceCommand

创建/绑定/apply worktree 等 **生命周期** 以 `WorkspaceCommand` 为主路径；是否再包一层 Tool 给模型，**后移**决策。D25 最小集 **不含** Worktree* Tool 必达项。

## 4. 不变量（模块）

1. 工具必须声明 `PermissionClass`  
2. Runtime 裁决时不看工具名  
3. Exec = 受控例外，不是主模型  
4. 改前读本 CONTRACT  

## 5. 错误契约

- `ToolResult.error` 含阶段（与 protocol 一致）  
- 权限拒绝：permission 侧 `PermissionDenied`（含工具名 + class）；tools 可不 Invoke  
- Exec 非白名单：拒绝且可测  

## 6. 开发契约

- 新增工具：先改本目录表（D25），再实现  
- 补丁不跨模块塞 git/http 第二栈  
- 通用能力反哺 core  

## 7. 相关文档

| 文档 | 说明 |
|------|------|
| [README.md](README.md) / [ARCHITECTURE.md](ARCHITECTURE.md) | 导航 |
| [../protocol/CONTRACT.md](../protocol/CONTRACT.md) | ToolSpec / Part |
| [../workspace/permission/CONTRACT.md](../workspace/permission/CONTRACT.md) | Decide |
| [../workspace/git/CONTRACT.md](../workspace/git/CONTRACT.md) | Status/Diff |
| [../design-conventions.md](../design-conventions.md) | D2 / D6 / **D25** |
| [../plans/discussion-roadmap.md](../plans/discussion-roadmap.md) | 轮次 |

---

本文件作为 tools 层稳定契约。
