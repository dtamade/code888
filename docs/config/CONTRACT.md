# config CONTRACT.md

> code888/config — 配置契约（Phase 0）

## 1. 模块职责

管理 TOML 配置加载、热重载、模块级配置隔离。

## 2. 公开类型

```pascal
type Config = record
  toml   : TomlValue
  watch  : boolean
  onChange : ConfigCallback
end;

type ConfigCallback = (newConfig: Config) -> void
```

## 3. 核心函数契约

```pascal
function LoadConfig(path: string): Config
function Get(key: string): JSONValue?
function Watch(): void
```

## 4. 不变量

1. 配置必须从 TOML 解析
2. 热重载必须触发 ConfigCallback
3. 任何层改动必须先读此 CONTRACT
4. 配置加载不可阻塞 Agent

## 5. 开发契约

- 任何改动前必须先读此 CONTRACT
- 补丁只能在现有模块里加字段/方法，绝不跨模块塞逻辑
- 核心能力若在 nextpas.core 更合适，必须反哺

---

本文件作为 config 层稳定契约。后续所有模块契约都必须与此对齐。