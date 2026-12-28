#!/usr/bin/env python3
"""Every enUS parser must agree with a real Lua load across runtime + options.

Run: python3 tools/i18n/test_enus_parser_agreement.py
"""
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from assemble_mt import read_enus as read_assemble      # noqa: E402
from translate_delta import (                           # noqa: E402
    BUCKETS, enus_path, lua_bin, read_enus as read_delta, read_enus_keys,
)
from translate_gpt_codex import read_enus as read_codex  # noqa: E402


LUA_COUNT_BUCKET = r'''
GetLocale = function() return "__extract__" end
QUIDB = nil
local ns = {}
assert(loadfile("%s"))("QUI", ns)
local d = ns.LocaleData and (ns.LocaleData.keys or ns.LocaleData.optionsKeys or ns.LocaleData.enUS)
assert(type(d) == "table", "missing key table")
local n = 0
for _ in pairs(d) do n = n + 1 end
print(n)
'''


def main():
    failures = []
    truth_total = 0
    bucket_sets = {}

    for bucket in BUCKETS:
        path = enus_path(bucket)
        truth = int(subprocess.run(
            [lua_bin(), "-e", LUA_COUNT_BUCKET % path],
            capture_output=True, text=True, check=True,
        ).stdout.strip())
        truth_total += truth

        delta_bucket = read_delta(bucket=bucket)
        lua_keys = read_enus_keys(bucket=bucket)
        bucket_sets[bucket] = set(lua_keys)

        if len(delta_bucket) != truth:
            failures.append(
                f"translate_delta.read_enus(bucket={bucket!r}) -> {len(delta_bucket)}, real Lua -> {truth}")
        if set(delta_bucket.keys()) != set(lua_keys):
            failures.append(f"translate_delta.read_enus(bucket={bucket!r}) key set differs from Lua load")

    overlap = bucket_sets["runtime"] & bucket_sets["options"]
    if overlap:
        failures.append(f"runtime and options buckets overlap on {len(overlap)} key(s)")

    delta_all = len(read_delta())
    assemble_all = len(read_assemble())
    codex_all = len(read_codex())

    if delta_all != truth_total:
        failures.append(f"translate_delta.read_enus() -> {delta_all}, real Lua -> {truth_total}")
    if assemble_all != truth_total:
        failures.append(f"assemble_mt.read_enus() -> {assemble_all}, real Lua -> {truth_total}")
    if codex_all != truth_total:
        failures.append(f"translate_gpt_codex.read_enus() -> {codex_all}, real Lua -> {truth_total}")

    if failures:
        print("FAIL: enUS parsers disagree with a real Lua load", file=sys.stderr)
        for f in failures:
            print("  " + f, file=sys.stderr)
        return 1

    print(f"OK: test_enus_parser_agreement ({truth_total} keys = "
          f"{len(bucket_sets['runtime'])} runtime + {len(bucket_sets['options'])} options, all parsers agree)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
