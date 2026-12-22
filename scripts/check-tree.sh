#!/usr/bin/env bash
# Verify repository tree invariants for pure-MoonBit mbt-concurrent:
#   (a) Every @Pkg. reference in non-test *.mbt has a matching moon.pkg import.
#   (b) Zero raw `extern` declarations in zero-FFI native+wasm+js packages
#       (SqlSqlite is the documented host-engine FFI exception).
#   (c) Strict `moonbitlang/core/async` isolation: Concurrent/, Data/, Config/, Stm/, Schema/, Protobuf/, Crypto/, Cbor/, Asn1/ MUST NOT import it.
#   (d) Zero stray .ts/.js/.mts/.cjs sources tracked/unignored in the repo.
#   (e) moon.mod depends on nothing but moonbitlang/x (the only allowed external module).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

python3 - <<'PY'
import glob
import os
import re
import subprocess
import sys

root = os.path.abspath(".")
errors = []

def parse_moon_pkg_non_test_imports(pkg_file):
    aliases = set()
    imported_pkgs = set()
    with open(pkg_file, "r", encoding="utf-8") as f:
        text = f.read()
    for m in re.finditer(r'import\s*\{(.*?)\}(\s*for\s*"[^"]+")?', text, re.S):
        if m.group(2):
            continue
        for line in m.group(1).splitlines():
            line = re.sub(r"//.*", "", line).strip()
            if not line:
                continue
            am = re.match(r'"([^"]+)"\s+(?:as\s+)?@?([A-Za-z_][A-Za-z0-9_]*)', line)
            if am:
                imported_pkgs.add(am.group(1))
                aliases.add(am.group(2))
                continue
            pm = re.match(r'"([^"]+)"', line)
            if pm:
                imported_pkgs.add(pm.group(1))
                aliases.add(pm.group(1).rsplit("/", 1)[-1])
    return aliases, imported_pkgs, text

pkg_files = sorted(
    p for p in glob.glob("**/moon.pkg", recursive=True)
    if not any(seg in p.split(os.sep) for seg in ("_build", "_cache", "_release", ".mooncakes", "node_modules", "upstream-repros"))
)

pure_sync_pkgs = {"Concurrent", "Stm", "Data", "Config", "Schema", "Protobuf", "Crypto", "Cbor", "Asn1"}
# SqlSqlite, SqlD1, and PlatformCloudflare are the only packages allowed to use host-engine FFI (extern "c" / "js" / wasm imports).
ffi_allowed_pkgs = {"SqlSqlite", "SqlD1", "PlatformCloudflare"}
# Platform/child_process_live.mbt uses #cfg(target="native") libc kill(2) after MoonBit 1.0 RC made CancellationHandler opaque.
ffi_allowed_files = {"Platform/child_process_live.mbt"}
mbt_count = 0
for pkg_file in pkg_files:
    pkg_dir = os.path.dirname(pkg_file)
    aliases, imported_pkgs, pkg_text = parse_moon_pkg_non_test_imports(pkg_file)
    is_pure_multi = 'supported_targets = "native+wasm+js"' in pkg_text
    if not is_pure_multi:
        errors.append(f'{pkg_file}: expected supported_targets = "native+wasm+js"')
    if pkg_dir in pure_sync_pkgs:
        for imp in imported_pkgs:
            if imp == "moonbitlang/core/async" or imp.startswith("moonbitlang/core/async/"):
                errors.append(f"{pkg_file}: pure sync package MUST NOT import {imp}")
    for mbt in sorted(glob.glob(os.path.join(pkg_dir, "*.mbt"))):
        base = os.path.basename(mbt)
        if base.endswith("_test.mbt") or base.endswith("_wbtest.mbt"):
            continue
        mbt_count += 1
        src = open(mbt, encoding="utf-8").read()
        for raw_line in src.splitlines():
            line = raw_line.split("//", 1)[0]
            if is_pure_multi and pkg_dir not in ffi_allowed_pkgs and mbt not in ffi_allowed_files and re.search(r'\bextern\s+"', line):
                errors.append(f"{mbt}: raw extern declaration forbidden in pure native+wasm+js package")
            if pkg_dir in ("SqlD1", "PlatformCloudflare") and not base.endswith("_js.mbt") and re.search(r'\bextern\s+"', line):
                errors.append(f"{mbt}: extern declaration in FFI-bridged package must live strictly inside *_js.mbt")
            for m in re.finditer(r'(?<![A-Za-z0-9_])@([A-Za-z_][A-Za-z0-9_]*)\.', line):
                alias = m.group(1)
                if alias not in aliases and alias not in ("builtin", "json", "debug"):
                    errors.append(f"{mbt}: @{alias}. referenced without import in {pkg_file}")

mod_text = open("moon.mod", encoding="utf-8").read()
for m in re.finditer(r'^import\s*\{(.*?)\}', mod_text, re.S | re.M):
    for dep in re.findall(r'"([^"]+)"', m.group(1)):
        if not dep.startswith("moonbitlang/x@"):
            errors.append(f"moon.mod: external dependency {dep} is not allowed (only moonbitlang/x)")

stray = subprocess.check_output(
    ["git", "ls-files", "--cached", "--others", "--exclude-standard", "--", "*.ts", "*.js", "*.mts", "*.cts", "*.mjs"],
    cwd=root,
    text=True,
).splitlines()
for f in stray:
    if os.path.exists(f) and not f.startswith("scripts/"):
        errors.append(f"{f}: unexpected TS/JS source file in pure-MoonBit repo")

if errors:
    for e in errors:
        print(f"FAIL: {e}", file=sys.stderr)
    sys.exit(1)

print(f"check-tree: ok ({mbt_count} non-test .mbt files across {len(pkg_files)} packages, 0 FFI leaks, strict async isolation, only moonbitlang/x external, 0 stray TS/JS files)")
PY