# focused-gate.md

> code888/workspace/permission — 单元门测试（Phase 0）

## 目标

验证 **`Decide` 只按 `PermissionClass` 裁决**、严度与白名单、错误形状，对齐 [CONTRACT.md](../CONTRACT.md) 与 [ARCHITECTURE.md](../ARCHITECTURE.md)。

本门确保：

- Pure…Meta 六类 + 未知类行为完整
- 不看工具名主路径；同 class 异名同策略
- Write/Net 更严；Exec 强制白名单
- PermissionDenied / reason 含工具名与 class
- 无 chdir、无 lifecycle 副作用；与 Cancel/树无关

## 前置条件

- 可编译 `code888.workspace.permission`
- protocol 类型（PermissionClass / ToolSpec）可用或桩
- 不依赖真实网络 / git
- 已读 CONTRACT §3–§4

---

## 1. 编译测试

**TC-COMPILE-001**：permission 模块编译

| 输入 | 预期 |
|------|------|
| 编译 unit | 成功 |

**TC-COMPILE-002**：Decide 符号存在

| 输入 | 预期 |
|------|------|
| `Decide` | 可解析为公开入口 |

**TC-COMPILE-003**：PermissionClass 六成员

| 输入 | 预期 |
|------|------|
| 枚举 | Pure, Read, Write, Exec, Net, Meta |

**TC-COMPILE-004**：无 git/worktree uses

| 输入 | 预期 |
|------|------|
| uses | 无 workspace.git / workspace.worktree 实现依赖 |

---

## 2. 核心功能测试

**TC-FUNC-001**：Pure 自动允许

| 输入 | 预期 |
|------|------|
| class=Pure | allowed=true |

**TC-FUNC-002**：Read 合法路径允许

| 输入 | 预期 |
|------|------|
| class=Read，path 在 logical_root 内 | allowed=true |

**TC-FUNC-003**：Write 合法路径（信任足够）

| 输入 | 预期 |
|------|------|
| class=Write，可写策略满足 | allowed=true |

**TC-FUNC-004**：Exec 白名单命中

| 输入 | 预期 |
|------|------|
| class=Exec，command 在 allowlist | allowed=true |

**TC-FUNC-005**：Exec 白名单未命中

| 输入 | 预期 |
|------|------|
| class=Exec，command 不在列表 | allowed=false；reason 含 name 与 Exec |

**TC-FUNC-006**：Net 白名单未命中默认拒

| 输入 | 预期 |
|------|------|
| class=Net，域名不在更严列表 | allowed=false |

**TC-FUNC-007**：Meta need_confirm 或 trust 门闩

| 输入 | 预期 |
|------|------|
| class=Meta，低信任 | need_confirm=true 或 allowed=false（实现选一，门测锁定文档行为） |

**TC-FUNC-008**：同 class 不同 name 同结果

| 输入 | 预期 |
|------|------|
| class=Read，name=A 与 name=B，其余 ctx 同 | allowed 相同（断言未按 name 分支） |

**TC-FUNC-009**：Decide 为纯查询无写盘

| 输入 | 预期 |
|------|------|
| 多次 Decide | 无文件创建/删除副作用（夹具目录不变） |

---

## 3. 边界测试

**TC-EDGE-001**：未知 class 拒绝

| 输入 | 预期 |
|------|------|
| 非法枚举值 | allowed=false |

**TC-EDGE-002**：Read 路径 `../` 逃逸

| 输入 | 预期 |
|------|------|
| path 逃出 logical_root | allowed=false |

**TC-EDGE-003**：Write 比 Read 更严

| 输入 | 预期 |
|------|------|
| 同一敏感 path：Read vs Write | Write 拒绝而 Read 允许，或两者皆拒但 Write 策略档位更严（表驱动） |

**TC-EDGE-004**：空 Exec 白名单

| 输入 | 预期 |
|------|------|
| allowlist=[]，任意 command | allowed=false |

**TC-EDGE-005**：空 name 仍按 class 裁决

| 输入 | 预期 |
|------|------|
| name=''，class=Pure | allowed=true（name 不参与分支） |

**TC-EDGE-006**：Net 空 allowlist

| 输入 | 预期 |
|------|------|
| 默认更严 | 任意域名 deny |

**TC-EDGE-007**：call_input 缺失 path（Read）

| 输入 | 预期 |
|------|------|
| Read 无 path 字段 | deny 或文档规定的安全默认；不崩溃 |

---

## 4. 错误 / 不变量 / 依赖

### 4.1 错误

**TC-ERR-001**：拒绝 reason 含工具名

| 输入 | 预期 |
|------|------|
| Exec deny，name=RunCommand | reason 包含 `RunCommand` |

**TC-ERR-002**：拒绝 reason 含 class

| 输入 | 预期 |
|------|------|
| 同上 | reason 包含 `Exec` 或等价 class 标识 |

**TC-ERR-003**：EPermissionDenied 形状（若抛异常 API）

| 输入 | 预期 |
|------|------|
| 抛错路径 | 异常含 name + class |

### 4.2 不变量

**TC-INV-001**：主路径不读工具名

| 验证 | 预期 |
|------|------|
| 源审或插桩 | Decide 实现无 `spec.name` 相等比较用于 allow |

**TC-INV-002**：不 chdir

| 验证 | 预期 |
|------|------|
| Decide 调用 | 不改变进程 cwd |

**TC-INV-003**：deny 不删树

| 验证 | 预期 |
|------|------|
| Decide deny | 无 RemoveWorktree / 文件系统删 worktree 调用 |

**TC-INV-004**：deny 不杀 Agent

| 验证 | 预期 |
|------|------|
| Decide deny | 无 TerminateAgent 出站 |

**TC-INV-005**：Write/Net 默认更严（文档+表）

| 验证 | 预期 |
|------|------|
| 策略常量/配置默认 | Write>Read 严度；Net 默认 deny-by-default |

**TC-INV-006**：Exec 强制白名单

| 验证 | 预期 |
|------|------|
| 无「Exec 默认全放行」配置作为默认 | 与 CONTRACT 一致 |

### 4.3 依赖

**TC-DEP-001**：依赖 protocol 类型

| 验证 | 预期 |
|------|------|
| uses / registry | protocol 允许 |

**TC-DEP-002**：无 libgit2

| 验证 | 预期 |
|------|------|
| uses | 无 |

**TC-DEP-003**：与父/兄弟文档互链

| 验证 | 预期 |
|------|------|
| README | 链到父 workspace、git、worktree、protocol |

---

## 测试矩阵

| 测试类别 | 用例 ID 前缀 | 用例数 | 优先级 |
|----------|--------------|--------|--------|
| 编译测试 | TC-COMPILE | 4 | P0 |
| 核心功能 | TC-FUNC | 9 | P0 |
| 边界测试 | TC-EDGE | 7 | P1 |
| 错误契约 | TC-ERR | 3 | P0 |
| 不变量 | TC-INV | 6 | P0 |
| 依赖约束 | TC-DEP | 3 | P1 |
| **合计** | — | **32**（设计态；分类行加总 4+9+7+3+6+3=32 自洽） | — |

> **口径注记**：合计 32 = 本门测**规范用例数**（设计态）；实现态执行 = `tests/workspace/permission/test_permission.lpr`（2026-10-15 `grep -c T.Test(` 实测 123：基础 42 + D-Deep1..6 深化 29 + D-Deep7 档位 20 + D-Deep8 git 门 4 + D33 规则层 10 + K 系列 15 = 120，差 3 腿待认领；2026-10-15 实跑 `build/bin/test_permission` 123/0/0（R60 round-60-verify.log）；权威数以 `make test-permission` 输出为准）。两者不混算。

### 覆盖对照

| 来源条款 | 覆盖用例 |
|----------|----------|
| CONTRACT 只认 PermissionClass 不看工具名 | TC-FUNC-008, TC-INV-001, TC-EDGE-005 |
| Write/Net 更严；Exec 白名单 | TC-FUNC-005/006, TC-EDGE-003/004/006, TC-INV-005/006 |
| PermissionDenied 含工具名和 class | TC-ERR-001..003, TC-FUNC-005 |
| Decide 主入口；六 class | TC-COMPILE-002/003, TC-FUNC-001..007 |
| 未知 class deny | TC-EDGE-001 |
| 不 chdir；与 Cancel/树分离 | TC-INV-002..004 |
| 无 git/worktree 耦合 | TC-COMPILE-004, TC-DEP-002/003 |
| ARCHITECTURE 裁决矩阵 / 纯性 | TC-FUNC-009, TC-EDGE-002/007, 矩阵全表 |
| D6 并行提示（只读映射可选） | 可由 TC-FUNC-001/002 vs Write/Exec 文档断言扩展 |
| D-Deep7 三档 + 写白名单（CONTRACT §4.7） | 档位解析/整类拒/派生/白名单/full-access/优先级 20 项 |
| D-Deep8 git 风险门（CONTRACT §4.8） | 风险矩阵/`-C` 词法链/Exec 门/配置条目谓词 4 项 |
| D33 规则层（CONTRACT §4.9） | 通配/last-match/档位底线/confirm/学习/越界/doom 10 项 |
| K 系列（CONTRACT §4.7/§4.10） | fetch 三道闸 6 + 沙箱/consent/hook 6 + SSRF 字面量 1 + 缺键告警 1 + 脱敏 1 |

---

### 深化覆盖（实现已加）

| 主题 | 门测要点 |
|------|----------|
| Exec 命令主名 | 白名单匹配 Input 首 token/base，**不**匹配 Spec.Name；JSON `command` |
| Net host | 精确/子域；查询串子串不放行；`notexample.com` 拒 |
| 空 path | schema 空对象 / `path:""` → deny |
| CallInput path | JSON `path` 优先于 Spec.Input |
| Helpers | `CheckPath` / `CheckExecAllowlist` / `CheckNetAllowlist` |
| D6 | `PermissionClassAllowsParallel` Pure/Read 可并行 |

### 二次深化覆盖（D-Deep1..3）

| 主题 | 门测要点 |
|------|----------|
| 命令链 fail-closed（D-Deep1） | `&`/`;`/`\|`/`>`/`$()`/反引号 → deny，即使首段在 allowlist（`&` 蕴含 `&&`） |
| deny 优先于 allow（D-Deep2） | `exec_denylist`/`net_denylist` 命中即拒，与 allowlist 无关 |
| JSON 经 core.json（D-Deep3） | 转义引号正确提取；非字符串 path → deny；`call_input` 优先于 `Spec.Input` |

### 三次深化覆盖（D-Deep4）

| 主题 | 门测要点 |
|------|----------|
| 受保护元数据（D-Deep4） | `.git/config` Write → deny；`.code888/state` Write → deny；嵌套 `sub/.git/hooks` Write → deny；Read 不受限；前缀名 `gitignore` 不误判 |

### 四次深化覆盖（D-Deep5）

| 主题 | 门测要点 |
|------|----------|
| Net endpoint 三元组 | `scheme://host:port` 正确提取；host 小写归一；缺 port/scheme 回退空 |
| deny port 精确 | `deny example.com:8080` 只拒 8080，不拒 443 |
| deny scheme 精确 | `deny http://evil.com` 只拒 http，不拒 https |
| allow host-only 兼容 | `allow example.com` 放行任意 port/scheme（向后兼容） |
| deny host-only 全拒 | `deny evil.com` 拒所有 port/scheme（宽松 deny） |
| reason 含三元组 | deny reason 含 scheme+host+port |

### 五次深化覆盖（D-Deep6）

| 主题 | 门测要点 |
|------|----------|
| 符号链接双拼写 | `canonical_root` 提供时双前缀检查；空时退化为 lexical；`CheckPath` 三参数 helper |

### 六次深化覆盖（D-Deep7，2026-08-15 落地）

| 主题 | 门测要点 |
|------|----------|
| 档位解析 | 空→ppUnspecified（未启用）；三档大小写不敏感；非法→ppReadOnly（fail-closed） |
| read-only 整类拒 | Write/Exec/Net deny（白名单命中与 trust=true 均不豁免）；Read/Meta need_confirm（trust 被覆盖） |
| workspace 派生 | trust=true：Write 根内直放、Meta 免确认、Exec/Net 仍守白名单（R-B23：allowlist 缺失时 Exec 用默认只读集） |
| 写白名单 | workspace：前缀内放行/外拒（对照 codex `writable_roots`）；相对条目按逻辑根解析（`WriteAllowRoot`） |
| full-access | 根内全量（无视写白名单）；**仍**拒 `.git` 等受保护元数据；Exec 仍守白名单（R-B23：缺失时默认只读集；写/构建需显式加） |
| 优先级 | `--allow` 显式授权在 read-only 整类拒之上（deny override 仍最先）；缺省 ppUnspecified 兼容旧 64 门测 |

### 七次深化覆盖（D-Deep8，2026-08-20 落地 · 刀 42/43）

| 主题 | 门测要点 |
|------|----------|
| 风险矩阵 | 21 只读动词精确命中；缩写/大小写变体/path-qualified → grUnsafe；5 危险选项 + 唯一缩写前缀 → grUnsafe；`-c`/`--git-dir` 等未建模全局参数 → grUnsafe |
| `-C` 词法链 | 多 `-C` 顺序拼接（绝对重置）；裸 `-C`/非静态操作数（`$`/反引号/`-` 开头）→ grUnsafe |
| Exec git 门 | grUnsafe 强制确认（即使 Trusted）；grReadOnly 需 `gcsClean` 才免确认；带 `-C` 查逐目标表，缺条 fail-closed |
| 配置条目谓词 | `core.fsmonitor` 非布尔值/`diff.external`/`diff.<x>.command`/`alias.<只读动词>=!` → 风险 |

### 八次深化覆盖（D33，2026-09-12 落地）

| 主题 | 门测要点 |
|------|----------|
| 规则形状 | `*`/`?` 通配（Tool 大小写不敏感、Match 敏感）；last-match-wins；Learned 后于静态 |
| 档位底线 | allow 不得放宽 read-only 档 Write/Exec/Net；deny 即拒；confirm 即放行待确认 |
| 学习与导出 | 同 Tool+Match 去重覆盖；`ExportPermRules` 行协议含 `profile_status` 审计行 |
| 安全阀 | `ExternalAsk` 关时根外仍拒；doom 同调用达阈值强制确认；默认全关零行为变化 |

### K 系列覆盖（2026-09-29 落地）

| 主题 | 门测要点 |
|------|----------|
| K3 fetch 三道闸 | deny 先行；空表即拒；userinfo 剥离后判 host；非 http(s) 拒 |
| K4 沙箱/consent/hook | 三档→五档纯映射；deny 命中查询；标题 ≤78 列/正文 ≤2000B 且 ≤12 行；非 full-access 写拒 |
| K12 SSRF 字面量 | IPv4/IPv6 字面量内网段快拒；DNS 名走域控（本门 False） |
| K1.1 缺键告警 | ppUnspecified 携 `ProfileDeprecated` + 迁移截止文面，裁决零变化 |
| K1.3a 脱敏 | secret 键值/Bearer/PEM 整块 → `[redacted]`（session.export 单源转发） |

本文件作为 workspace/permission focused gate。P0 通过前不得引入按工具名 ACL 主路径。
