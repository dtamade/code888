# workspace/permission CONTRACT.md

> code888/workspace/permission — 权限裁决契约（Phase 0）  
> 决策 **D6 / D25**；工具名→class 目录见 [`../../tools/CONTRACT.md`](../../tools/CONTRACT.md) §3。

## 1. 模块职责

对 `ToolSpec` 做 **PermissionClass 裁决**（`Decide`）。  
**只认 class，不看工具名**（名称仅用于错误信息与审计）。

## 2. 公开类型

类型权威在 **protocol**（`PermissionClass` / `ToolSpec`）。本模块消费之：

```pascal
// 与 protocol 一致
type PermissionClass = (pcPure, pcRead, pcWrite, pcExec, pcNet, pcMeta);

type PermissionDecision = record
  allowed : boolean
  reason  : string
  // 可选：要求用户确认等
end;

function Decide(const spec: ToolSpec): PermissionDecision;
```

## 3. 目录映射（D25，供人读；裁决仍只看 class）

| 工具 name（目录） | class | 并行（D6） |
|-------------------|-------|------------|
| ReadFile, ListDir, GitStatus, GitDiff | Read | 可并行 |
| WriteFile | Write | 串行 |
| Exec | Exec | 串行；**白名单** |
| FetchUrl | Net | 串行 |
| （系统压缩等） | Meta | 串行 |

实现 **禁止** `if name = 'ReadFile'` 式裁决；测试可注册假名同 class 验证「不看名」。

## 4. 不变量

1. Runtime / 本模块裁决 **只认 `PermissionClass`**，不看工具名  
2. Write / Net / Exec / Meta 默认严于 Read / Pure  
3. **Exec 必须白名单**（配置或硬表）；非白名单 → denied  
4. 未知 class → denied  
5. 改前读本 CONTRACT  

## 5. 错误契约

- `PermissionDenied` 必须包含 **工具名** 与 **class**（审计需要名；裁决逻辑仍不靠名）  

## 6. 开发契约

- 补丁不跨模块  
- 不在此实现工具 body  
- class 枚举变更同步 protocol + tools 目录  

## 7. 相关文档

| 文档 | 说明 |
|------|------|
| [../../tools/CONTRACT.md](../../tools/CONTRACT.md) | D25 目录 |
| [../../protocol/CONTRACT.md](../../protocol/CONTRACT.md) | 类型 |
| [../../design-conventions.md](../../design-conventions.md) | D6 / D25 |

---

本文件作为 workspace/permission 层稳定契约。
