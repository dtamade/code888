unit code888.version;
{**
 * code888 版本常量（Phase 1 空壳）。
 *}

{$mode objfpc}{$H+}

interface

const
  CODE888_NAME = 'code888';
  CODE888_VERSION_MAJOR = 0;
  CODE888_VERSION_MINOR = 1;
  CODE888_VERSION_PATCH = 0;
  CODE888_VERSION = '0.1.0';
  CODE888_PHASE = 'phase1';

function Code888VersionLine: string;

implementation

function Code888VersionLine: string;
begin
  Result := CODE888_NAME + ' ' + CODE888_VERSION + ' (' + CODE888_PHASE + ')';
end;

end.
