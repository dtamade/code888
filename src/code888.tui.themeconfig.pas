unit code888.tui.themeconfig;

{**
 * P2-165 主题持久化（app-only，单键补丁）。
 *
 * 归属：`/theme <别名>` 与主题 picker 的 Enter 落盘面；唯一写用户配置
 * `$CODE888_HOME/config.toml`（缺省 `~/.code888/config.toml`）的 `tui.theme`。
 *
 * 设计取舍（三仓对照，2026-10-30）：
 *   - codex `/theme`：读原文 → span 级只改目标值 → 原子写；注释/键序/未知键
 *     全保留。本单元照此。
 *   - opencode `/themes`：jsonc 全文重写 + 每次移动即落盘。重写会丢注释，
 *     每次移动落盘把预览变成写盘风暴——两点均拒绝。
 *   - grok-build：preview/commit 分离（借），但落盘走整篇
 *     `toml::to_string_pretty`（注释/顺序丢失，拒）；坏配置拒绝启动（拒：
 *     本仓 fail-soft，内存生效 + 状态行提示，不阻断 UI）。
 *
 * 约束：
 *   - 读改写走 core `nextpas.core.toml.TomlSetStringValue`（span 级补丁，
 *     保留注释/顺序/CRLF；不手写第二套 TOML 编辑器）。
 *   - 原子写走 core `nextpas.core.fs.WriteAtomic`（同目录临时 + fsync +
 *     rename）；已有文件权限沿 `Stat.Permission`，新文件 `PermDefault`。
 *   - 全程不抛（fail-soft）：失败只回 AError，调用方保留内存生效 + 回执。
 *   - 文件不存在 = 空文档起步；目录缺失先 `MkdirAll`。
 *}

{$I nextpas.core.settings.inc}

interface

{ 用户配置绝对路径（`$CODE888_HOME/config.toml`；与 cli 发现链同源）。 }
function TuiThemeConfigPath: string;

{ 把 `tui.theme` 写成 AName（调用方保证已是规范别名）。
  成功 True + AError=''；失败 False + AError=原因（不抛）。 }
function TuiThemePersist(const AName: string; out AError: string): Boolean;

implementation

uses
  nextpas.core.base,
  nextpas.core.bytes,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.toml,
  code888.session.core;

function TuiThemeConfigPath: string;
begin
  Result := PathJoinN([Code888Home, 'config.toml']);
end;

function TuiThemePersist(const AName: string; out AError: string): Boolean;
var
  LPath, LText, LOut, LEditErr: string;
  LPerm: TFilePermission;
  LInfo: TFileInfo;
begin
  AError := '';
  Result := False;
  if AName = '' then
  begin
    AError := 'empty theme name';
    Exit;
  end;
  LPath := TuiThemeConfigPath;
  try
    LPerm := PermDefault;
    LText := '';
    if Exists(LPath) then
    begin
      LInfo := Stat(LPath);
      LPerm := LInfo.Permission;
      LText := ReadFileText(LPath);
    end
    else
      { 目录可能整个不存在（首装）；已存在时 MkdirAll 幂等。 }
      MkdirAll(Code888Home, PermDirDefault);
    if not TomlSetStringValue(LText, 'tui.theme', AName, LOut, LEditErr) then
    begin
      AError := 'config patch failed: ' + LEditErr;
      Exit;
    end;
    WriteAtomic(LPath, StringToBytes(LOut), LPerm);
    Result := True;
  except
    on E: Exception do
    begin
      AError := 'config write failed: ' + E.Message;
      Result := False;
    end;
  end;
end;

end.
