#!/usr/bin/env python3
"""gen-sbom.py — 生成 CycloneDX 1.5 JSON SBOM（发布旁车，不手工维护）。"""
import json
import pathlib
import re
import subprocess
import sys

root = pathlib.Path(__file__).resolve().parent.parent
version = re.search(r"CODE888_VERSION = '([^']+)'", (root / "src/code888.version.pas").read_text()).group(1)
pkg = root / "build" / f"code888-{version}.tar.gz"
out = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path(str(pkg) + ".sbom.json")
core_rev = ""
rev = root / "NEXTPAS_CORE.rev"
if rev.exists():
    m = re.search(r"^rev=([0-9a-f]{40})$", rev.read_text(), re.M)
    if m:
        core_rev = m.group(1)
try:
    fpc = subprocess.check_output(["fpc", "-iV"], text=True).strip()
except Exception:
    fpc = "unknown"
components = [
    {"type": "library", "name": "nextpas.core", "version": core_rev[:12] or "unknown",
     "purl": f"pkg:generic/nextpas.core@{core_rev or 'unknown'}", "licenses": [{"license": {"id": "MIT"}}]},
    {"type": "application", "name": "free-pascal-compiler", "version": fpc,
     "purl": f"pkg:generic/fpc@{fpc}", "licenses": [{"license": {"id": "GPL-2.0-or-later"}}]},
]
sbom = {
    "bomFormat": "CycloneDX",
    "specVersion": "1.5",
    "version": 1,
    "metadata": {
        "component": {"type": "application", "name": "code888", "version": version,
                      "licenses": [{"license": {"id": "Apache-2.0"}}]},
        "tools": [{"vendor": "code888", "name": "gen-sbom.py", "version": "1"}],
    },
    "components": components,
}
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text(json.dumps(sbom, indent=2) + "\n")
print(f"PASS: SBOM -> {out}")
