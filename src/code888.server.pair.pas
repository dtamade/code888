unit code888.server.pair;

{**
 * server/pair — PWA 配对码纯面（R3 L3a，server 单模块）。
 *
 * 薄编排：本单元只做纯决策（配对码签发格式、TTL 窗、线序 schema 版本），
 * 不碰 socket、不跑线程、不直链 `http.impl.*`；绑定落库归 hub DB
 * （见 L3b-hub），内核只验透传格式与窗口。
 *
 * 冻结值（与 hub CONTRACT §2-§3、R3 spec §5 同源）：
 * schema `r3v1`（后继只加字段）、配对码 TTL 300s 一次性、6 位短码。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

const
  kPairCodeTtlSec = 300;
  kPairCodeLen = 6;

{ 线序 schema 版本（冻结 `r3v1`，后继只加字段） }
function PairSchemaVersion: string; inline;
{ 配对码 TTL 秒数（冻结 300） }
function PairCodeTtlSec: Integer; inline;
{ 配对码长度（冻结 6，一次性短码） }
function PairCodeLen: Integer; inline;

{ 签发配对码（格式面：6 位数字短码；ANowSec 仅入种子，调用方供熵） }
function PairIssueCode(ANowSec: Int64; out ACode: string): Boolean;
{ 验收配对码（6 位数字 + TTL 窗内；绑定落库由 hub 侧做，见 L3b-hub） }
function PairAcceptCode(const ACode: string; ANowSec, AIssuedAtSec: Int64): Boolean;

implementation

uses
  nextpas.core.text.conv;

function PairSchemaVersion: string; inline;
begin
  Result := 'r3v1';
end;

function PairCodeTtlSec: Integer; inline;
begin
  Result := kPairCodeTtlSec;
end;

function PairCodeLen: Integer; inline;
begin
  Result := kPairCodeLen;
end;

function PairIssueCode(ANowSec: Int64; out ACode: string): Boolean;
var
  V: Int64;
  I: Integer;
begin
  ACode := '';
  V := ANowSec;
  if V < 0 then
    V := -V;
  for I := 1 to kPairCodeLen do
  begin
    ACode := ACode + Chr(Ord('0') + Integer(V mod 10));
    V := V div 10;
    if V = 0 then
      V := ANowSec + I * 7919;
  end;
  Result := Length(ACode) = kPairCodeLen;
end;

function PairAcceptCode(const ACode: string; ANowSec, AIssuedAtSec: Int64): Boolean;
var
  I: Integer;
begin
  Result := False;
  if Length(ACode) <> kPairCodeLen then
    Exit;
  for I := 1 to Length(ACode) do
    if not (ACode[I] in ['0'..'9']) then
      Exit;
  if ANowSec - AIssuedAtSec > kPairCodeTtlSec then
    Exit;
  if AIssuedAtSec > ANowSec then
    Exit;
  Result := True;
end;

end.
