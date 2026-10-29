#!/usr/bin/env python3
"""E-EDITOR3 page-frame fixture generator (Python 3 stdlib only).

Produces deterministic Pascal-style source at an exact byte budget:
  python3 tests/tui/fixtures/gen_page_frame_fixture.py \
      --lines 10000 --bytes 249856 --out build/fixtures/e3-10k-244k.txt

Contract:
  - exactly --lines LF-terminated UTF-8 lines, no BOM, no CR;
  - total file bytes == --bytes (the +/-2% gate is still asserted);
  - every line <= 4096 bytes, most lines < 200 bytes, a few long lines
    including 4096-byte extremes for column-mapping windows;
  - same inputs => same sha256 on every run.
"""

from __future__ import annotations

import argparse
import hashlib
import sys
from pathlib import Path

DEFAULT_LINES = 10000
DEFAULT_SEED = 20261019
DEFAULT_TOLERANCE = 0.02
MAX_LINE_BYTES = 4096

MASK64 = (1 << 64) - 1
GOLDEN = 0x9E3779B97F4A7C15


def splitmix64(value: int) -> int:
    z = (value + GOLDEN) & MASK64
    z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & MASK64
    z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & MASK64
    return (z ^ (z >> 31)) & MASK64


class Rng:
    """SplitMix64 wrapper; avoids version-dependent ``random`` streams."""

    def __init__(self, seed: int) -> None:
        self._state = seed & MASK64

    def below(self, bound: int) -> int:
        if bound <= 1:
            return 0
        self._state = (self._state + GOLDEN) & MASK64
        return splitmix64(self._state) % bound


HEADER_LINES = [
    "unit e3_page_frame_fixture;",
    "{ Deterministic page-frame fixture for E-EDITOR3 performance gates. }",
    "interface",
    "uses",
    "  nextpas.core.io;",
    "const",
    "  FixtureSeed = {seed};",
    "type",
    "  TFixtureKind = (fkShort, fkLong, fkUnicode);",
    "var",
    "  FixtureValue: Int64;",
    "  FixtureName: String;",
    "{ Highlight surface keywords: begin end if then else for to do while repeat until case of record class function procedure; }",
    "{ Literals: 42 $FF 16#1F 1.5e-3 'alpha' 'fixture' 'it''s ok'; types: Integer Int64 Boolean String TObject; }",
    "{ Operators: := + - * / = <> <= >= and or xor shl shr @Buffer P^; CJK 合成夹具; emoji 😀 🚀 ✅ }",
    "implementation",
]

TEMPLATES = [
    "x",
    "x;",
    "nil",
    "True",
    "False",
    "end;",
    "begin",
    "else",
    "try",
    "finally",
    "repeat",
    "  x := 0;",
    "  Inc(x);",
    "  Dec(x);",
    "  Exit;",
    "  // ok",
    "  { note }",
    "  (* note *)",
    "  x: Integer;",
    "  y: Boolean;",
    "  z: String;",
    "  Value := 42;",
    "  Count := $FF;",
    "  Ratio := 1.5e-3;",
    "  Mask := 16#1F;",
    "  Name := 'fixture';",
    "  Name := 'it''s ok';",
    "  Value := Value + 1;",
    "  Value := (A * B) div 7;",
    "  Value := A xor B;",
    "  Value := A shl 2;",
    "  Value := A shr 1;",
    "  Value := @Buffer;",
    "  P^ := 1.5e-3;",
    "  if Flag then",
    "  for I := 0 to 9 do",
    "  while Flag do",
    "  case Kind of",
    "  if (A >= 1) and (B <> 2) then",
    "  Result := Compute(Value, $FF);",
    "  Text := 'A synthetic Pascal line';",
    "procedure P1;",
    "function F1(A: Integer): Integer;",
    "procedure P1(const A: String);",
    "  // keywords: begin end if then else",
    "  { keywords: for to do while repeat until }",
    "  (* types: Integer Int64 Boolean String TObject *)",
    "  // numbers: 42 $FF 16#1F 1.5e-3; operators: := + - * / <> <= >= and or xor shl shr @ ^",
    "  Text := 'strings: alpha beta; Pascal fixture line for highlight engines';",
]

LONG_LENGTHS = [4096, 2048, 3072, 1024, 3584, 1536, 2560, 4095, 2048, 3072, 1024, 3584]


def choose_template(target_bytes: int, rng: Rng) -> str:
    if target_bytes <= 0:
        return ""
    fitting = [t for t in TEMPLATES if len(t.encode("utf-8")) <= target_bytes]
    if not fitting:
        return "x"
    lower = max(1, (target_bytes * 55) // 100)
    near = [t for t in fitting if len(t.encode("utf-8")) >= lower]
    return (near or fitting)[rng.below(len(near or fitting))]


def pad_ascii(content: str, target_bytes: int, rng: Rng) -> bytes:
    raw = content.encode("utf-8")
    if len(raw) > target_bytes:
        raise ValueError(f"line template exceeds target: {len(raw)} > {target_bytes}")
    remaining = target_bytes - len(raw)
    if remaining == 0:
        return raw
    if remaining < 5 or rng.below(4) == 0:
        return raw + b" " * remaining
    fill_len = remaining - 5
    fill = (b"pad " * ((fill_len // 4) + 1))[:fill_len]
    return raw + b" { " + fill + b" }"


def fit_bytes(prefix: bytes, suffix: bytes, unit: bytes, length: int) -> bytes:
    avail = length - len(prefix) - len(suffix)
    if avail < 0:
        raise ValueError(f"long-line skeleton exceeds {length} bytes")
    body = unit * (avail // len(unit))
    body += b" " * (avail - len(body))
    return prefix + body + suffix


def build_long_line(index: int, length: int, variant: int) -> bytes:
    tag = f"{index:04d}"
    if variant == 0:
        return fit_bytes(
            f"  LongText{tag} := '".encode(),
            b"';",
            b"code888 deterministic fixture padding ",
            length,
        )
    if variant == 1:
        return fit_bytes(
            f"  LongToken{tag} := '".encode(), b"';", b"A", length
        )
    if variant == 2:
        return fit_bytes(
            f"// 长行 CJK 注释 {tag}: ".encode("utf-8"),
            b"",
            "合成夹具😀 ".encode("utf-8"),
            length,
        )
    if variant == 3:
        return fit_bytes(
            f"  {{ long block comment {tag}: ".encode(),
            b" }",
            b"deterministic filler ",
            length,
        )
    return fit_bytes(
        f"  LongUnicode{tag} := '".encode(),
        b"';",
        "编辑器😀".encode("utf-8"),
        length,
    )


def unicode_comment(index: int, style: int) -> str:
    if style == 0:
        return f"// 合成夹具：第 {index:06d} 行（CJK 注释）"
    if style == 1:
        return f"// emoji 断言：😀 🚀 ✅ 第 {index:06d} 行"
    return f"// 混合：Pascal 关键字 begin/end；中文注释；😀 第 {index:06d} 行"


def allocate_lengths(count: int, budget: int) -> list[int]:
    """Spread ``budget`` content bytes over ``count`` lines, 1..4096 each."""
    if count <= 0:
        raise ValueError("no flexible lines to allocate")
    if budget < count:
        raise ValueError("byte budget too small for line count")
    base = budget // count
    if base > MAX_LINE_BYTES:
        raise ValueError(
            f"target needs >{MAX_LINE_BYTES} bytes/line; use more --lines"
        )
    factors = [100, 70, 90, 115, 80, 105, 60, 125, 95, 110, 75, 100]
    lengths = [
        max(1, (base * factors[i % len(factors)]) // 100) for i in range(count)
    ]
    diff = budget - sum(lengths)
    if diff > 0:
        quotient, remainder = divmod(diff, count)
        for i in range(count):
            lengths[i] += quotient
        for i in range(remainder):
            lengths[i] += 1
    elif diff < 0:
        need = -diff
        cursor = 0
        while need > 0:
            idx = cursor % count
            if lengths[idx] > 1:
                lengths[idx] -= 1
                need -= 1
            cursor += 1
            if cursor > count * 8 and need > 0:
                raise ValueError("could not reduce line lengths to fit budget")
    if any(length < 1 or length > MAX_LINE_BYTES for length in lengths):
        raise ValueError("allocated line length outside 1..4096")
    return lengths


def generate(lines_count: int, target_bytes: int, seed: int) -> bytes:
    if lines_count <= len(HEADER_LINES):
        raise ValueError(f"--lines must be > {len(HEADER_LINES)}")
    if target_bytes < lines_count:
        raise ValueError("--bytes must be at least --lines")

    fixed: dict[int, bytes] = {}
    header = [line.replace("{seed}", str(seed)) for line in HEADER_LINES]
    for index, line in enumerate(header):
        fixed[index] = line.encode("utf-8")
    fixed[lines_count - 1] = b"end."

    long_count = max(4, min(len(LONG_LENGTHS), lines_count // 1000))
    step = lines_count // long_count
    for k in range(long_count):
        index = step // 2 + k * step
        if index in fixed:
            continue
        length = LONG_LENGTHS[k % len(LONG_LENGTHS)]
        fixed[index] = build_long_line(index, length, k % 5)

    unicode_positions = list(range(333, lines_count - 1, 1000))
    for seq, index in enumerate(unicode_positions):
        if index in fixed:
            continue
        content = unicode_comment(index, seq % 3).encode("utf-8")
        if len(content) > MAX_LINE_BYTES:
            raise ValueError("unicode comment exceeds line cap")
        fixed[index] = content

    for index in range(lines_count):
        if index in fixed:
            continue
        if index % 101 == 50:
            fixed[index] = b""
        elif index % 127 == 60:
            fixed[index] = b"begin"
        elif index % 131 == 70:
            fixed[index] = b"end;"

    content_budget = target_bytes - lines_count
    fixed_bytes = sum(len(content) for content in fixed.values())
    flexible_indices = [i for i in range(lines_count) if i not in fixed]
    if not flexible_indices:
        raise ValueError("no room for flexible lines")
    flexible_budget = content_budget - fixed_bytes
    lengths = allocate_lengths(len(flexible_indices), flexible_budget)

    out = [b""] * lines_count
    for index, content in fixed.items():
        out[index] = content
    for index, length in zip(flexible_indices, lengths):
        rng = Rng(splitmix64(seed ^ (index * 0xD1B54A32D192ED03)))
        out[index] = pad_ascii(choose_template(length, rng), length, rng)

    data = b"\n".join(out) + b"\n"
    assert len(out) == lines_count
    assert data.count(b"\n") == lines_count
    if len(data) != target_bytes:
        raise ValueError(f"internal byte accounting: {len(data)} != {target_bytes}")
    max_line = max(len(line) for line in out)
    if max_line > MAX_LINE_BYTES:
        raise ValueError(f"line cap exceeded: {max_line} > {MAX_LINE_BYTES}")
    return data


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def describe(data: bytes, target_bytes: int, tolerance: float) -> dict[str, object]:
    lines = data.count(b"\n")
    max_line = max((len(line) for line in data.split(b"\n")[:-1]), default=0)
    deviation = (len(data) - target_bytes) / target_bytes if target_bytes else 0.0
    return {
        "lines": lines,
        "bytes": len(data),
        "max_line_bytes": max_line,
        "sha256": sha256_hex(data),
        "deviation": deviation,
        "within_tolerance": abs(deviation) <= tolerance,
    }


def run_generate(args: argparse.Namespace) -> int:
    if args.out is None:
        print("error: --out is required unless --check is used", file=sys.stderr)
        return 2
    if args.bytes is None:
        print("error: --bytes is required", file=sys.stderr)
        return 2
    try:
        first = generate(args.lines, args.bytes, args.seed)
        second = generate(args.lines, args.bytes, args.seed)
        info = describe(first, args.bytes, args.tolerance)
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    deterministic = sha256_hex(first) == sha256_hex(second) and first == second
    if info["lines"] != args.lines or not info["within_tolerance"] or not deterministic:
        status = "FAIL"
    else:
        status = "PASS"

    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    if deterministic and info["within_tolerance"]:
        out_path.write_bytes(first)

    print(f"path: {out_path.resolve()}")
    print(f"lines: {info['lines']} (target {args.lines})")
    print(
        "bytes: {bytes} (target {target}, deviation {dev:+.2f}%, "
        "tolerance +/-{tol:.2f}%)".format(
            bytes=info["bytes"],
            target=args.bytes,
            dev=info["deviation"] * 100.0,
            tol=args.tolerance * 100.0,
        )
    )
    print(f"sha256: {info['sha256']}")
    print(f"max-line-bytes: {info['max_line_bytes']} (cap {MAX_LINE_BYTES})")
    print(f"deterministic: {'PASS' if deterministic else 'FAIL'}")
    print(
        "within-tolerance: {ok} ({status})".format(
            ok="PASS" if info["within_tolerance"] else "FAIL", status=status
        )
    )
    return 0 if status == "PASS" else 1


def run_check(args: argparse.Namespace) -> int:
    if args.bytes is None:
        print("error: --bytes is required with --check", file=sys.stderr)
        return 2
    path = Path(args.check)
    if not path.is_file():
        print(f"error: fixture not found: {path}", file=sys.stderr)
        return 1
    try:
        expected = generate(args.lines, args.bytes, args.seed)
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    actual = path.read_bytes()
    actual_info = describe(actual, args.bytes, args.tolerance)
    expected_sha = sha256_hex(expected)
    actual_sha = sha256_hex(actual)

    line_ok = actual_info["lines"] == args.lines
    bytes_ok = bool(actual_info["within_tolerance"])
    sha_ok = actual_sha == expected_sha
    utf8_ok = True
    try:
        actual.decode("utf-8")
    except UnicodeDecodeError:
        utf8_ok = False
    bom_ok = not actual.startswith(b"\xef\xbb\xbf")
    cr_ok = b"\r" not in actual
    cap_ok = int(actual_info["max_line_bytes"]) <= MAX_LINE_BYTES
    status = all([line_ok, bytes_ok, sha_ok, utf8_ok, bom_ok, cr_ok, cap_ok])

    print(f"path: {path.resolve()}")
    print(
        "lines: {actual} (target {target}) {status}".format(
            actual=actual_info["lines"], target=args.lines,
            status="PASS" if line_ok else "FAIL",
        )
    )
    print(
        "bytes: {actual} (target {target}, deviation {dev:+.2f}%, "
        "tolerance +/-{tol:.2f}%) {status}".format(
            actual=actual_info["bytes"],
            target=args.bytes,
            dev=actual_info["deviation"] * 100.0,
            tol=args.tolerance * 100.0,
            status="PASS" if bytes_ok else "FAIL",
        )
    )
    print(f"sha256: {actual_sha} {('PASS' if sha_ok else 'FAIL')}")
    if not sha_ok:
        print(f"sha256-expected: {expected_sha}")
    print(f"utf8: {'PASS' if utf8_ok else 'FAIL'}")
    print(f"bom: {'PASS' if bom_ok else 'FAIL'}")
    print(f"crlf: {'PASS' if cr_ok else 'FAIL'}")
    print(
        "max-line-bytes: {actual} (cap {cap}) {status}".format(
            actual=actual_info["max_line_bytes"],
            cap=MAX_LINE_BYTES,
            status="PASS" if cap_ok else "FAIL",
        )
    )
    print(f"result: {'PASS' if status else 'FAIL'}")
    return 0 if status else 1


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Generate or verify the deterministic E-EDITOR3 page-frame fixture."
    )
    parser.add_argument("--lines", type=int, default=DEFAULT_LINES,
                        help=f"line count (default {DEFAULT_LINES})")
    parser.add_argument("--bytes", type=int, default=None,
                        help="target total file bytes (required)")
    parser.add_argument("--out", type=Path, default=None,
                        help="output path for generation")
    parser.add_argument("--seed", type=int, default=DEFAULT_SEED,
                        help=f"deterministic seed (default {DEFAULT_SEED})")
    parser.add_argument("--tolerance", type=float, default=DEFAULT_TOLERANCE,
                        help=f"byte tolerance (default {DEFAULT_TOLERANCE})")
    parser.add_argument("--check", type=Path, default=None,
                        help="verify an existing fixture instead of writing")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    if args.lines <= 0:
        print("error: --lines must be positive", file=sys.stderr)
        return 2
    if args.bytes is not None and args.bytes <= 0:
        print("error: --bytes must be positive", file=sys.stderr)
        return 2
    if not 0.0 <= args.tolerance <= 1.0:
        print("error: --tolerance must be in [0, 1]", file=sys.stderr)
        return 2
    if args.check is not None:
        if args.out is not None:
            print("error: --check and --out are mutually exclusive", file=sys.stderr)
            return 2
        return run_check(args)
    return run_generate(args)


if __name__ == "__main__":
    raise SystemExit(main())
