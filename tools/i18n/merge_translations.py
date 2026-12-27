#!/usr/bin/env python3
"""Merge hand- or agent-supplied translations into a locale overlay.

Produces output byte-identical to a `translate_delta.py` run: it reuses that
module's `write_locale()`, the same `validate_format.lua` parity gate, the same
"prune keys no longer in enUS" rule, and the same `state.json` hash rewrite. Use
this instead of hand-editing an overlay -- a hand-edited overlay drifts from the
generator's formatting and the next real run rewrites it anyway.

  python3 tools/i18n/merge_translations.py <locale> <payload.json>
  python3 tools/i18n/merge_translations.py <locale> <payload.json> --dry-run

The payload is a flat JSON object mapping the exact English key to the
translated value. Keys absent from enUS are a hard error, not a warning: they
mean the payload was written against a stale enUS dump and silently dropping
them would lose work.

SERIALIZE CALLS. `tools/i18n/state.json` is a multi-megabyte read-modify-write,
so two concurrent merges interleave and silently drop hash entries -- nothing
downstream fails, the loss only surfaces later as keys being needlessly
retranslated. Same reason `generate_search_cache.lua` must not run in parallel.

Validation note: `validate_format.lua` is deliberately asymmetric -- it rejects
an ADDED specifier (which risks consuming a nil arg) but tolerates a DROPPED
one, because Lua's string.format ignores surplus args. A translation that
silently loses a `%d` therefore passes that gate. This script adds the stricter
exact-multiset check the gate does not do.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
os.chdir(REPO)
sys.path.insert(0, str(REPO))

from tools.i18n.translate_delta import (  # noqa: E402
    read_enus, read_enus_keys, load_existing, overlay_bytes, overlay_path,
    keyset_checksum, sha1, STATE, LOCALES, lua_bin,
)

# Mirrors validate_format.lua's SPEC pattern (no space-flag, positional kept).
SPEC = re.compile(r"%(?:\d+\$)?[-+#0]*\d*\.?\d*[diouxXeEfgGqscp]")


def specifiers(s):
    """Multiset of printf specifiers, with %% masked out first."""
    masked = s.replace("%%", "\x02\x02")
    out = {}
    for tok in SPEC.findall(masked):
        out[tok] = out.get(tok, 0) + 1
    return out


def escapes(s):
    return (s.count("|c"), s.count("|r"), s.count("|T"), s.count("|H"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("locale", choices=LOCALES)
    ap.add_argument("payload", help="JSON object: {english_key: translated_value}")
    ap.add_argument("--dry-run", action="store_true",
                    help="validate and report, write nothing")
    args = ap.parse_args()
    loc = args.locale

    payload = json.load(open(args.payload, encoding="utf-8"))
    if not isinstance(payload, dict):
        raise SystemExit(f"{args.payload}: expected a JSON object, got {type(payload).__name__}")

    enus = read_enus()
    manifest = {k: sha1(v) for k, v in enus.items()}
    existing = load_existing(loc)

    orphans = [k for k in payload if k not in enus]
    if orphans:
        raise SystemExit(
            f"{loc}: {len(orphans)} key(s) absent from enUS -- payload is stale, refusing:\n  "
            + "\n  ".join(repr(k) for k in orphans[:20]))

    drift = []
    for k, v in payload.items():
        if specifiers(k) != specifiers(v):
            drift.append(f"specifier mismatch: {k!r}\n      -> {v!r}")
        elif escapes(k) != escapes(v):
            drift.append(f"escape mismatch:    {k!r}\n      -> {v!r}")
    if drift:
        raise SystemExit(f"{loc}: {len(drift)} payload entr(y/ies) failed the strict check:\n  "
                         + "\n  ".join(drift[:20]))

    for k, v in payload.items():
        existing[k] = v

    before = len(existing)
    existing = {k: v for k, v in existing.items() if k in enus}
    pruned = before - len(existing)
    missing = [k for k in enus if k not in existing]

    if args.dry_run:
        print(f"{loc}: DRY RUN -- would apply={len(payload)} prune={pruned} "
              f"total={len(existing)} still-missing={len(missing)}")
        return

    # Reuse the Lua validator BEFORE touching any committed overlay file.
    pairs = "return {" + "".join(
        f"[{json.dumps(k, ensure_ascii=False)}]={json.dumps(existing[k], ensure_ascii=False)},"
        for k in existing) + "}"
    with tempfile.NamedTemporaryFile("w", suffix=".lua", delete=False, encoding="utf-8") as tf:
        tf.write(pairs)
        tf_path = tf.name
    try:
        chk = subprocess.run(
            [lua_bin(), "-e",
             'local V=assert(loadfile("tools/i18n/validate_format.lua"))();'
             f'local d=V.validate(assert(loadfile("{tf_path}"))());'
             'if #d>0 then for _,x in ipairs(d) do io.stderr:write(x.key.."\\n") end os.exit(1) end'],
            capture_output=True, text=True)
        if chk.returncode != 0:
            raise SystemExit(f"{loc}: format parity drift:\n{chk.stderr}")

        # Render both overlays to temp files, validate compile + hole-safe slot-by-slot
        # equivalence against `existing`, and only then atomically replace both overlays.
        rt_keys = read_enus_keys(bucket="runtime")
        opt_keys = read_enus_keys(bucket="options")
        buckets_spec = [
            ("runtime", "core/locale/enUS.lua", overlay_path(loc, "runtime"),
             "keys", "active", rt_keys),
            ("options", "core/locale/options/enUS.lua", overlay_path(loc, "options"),
             "optionsKeys", "optionsActive", opt_keys),
        ]
        staged = []
        try:
            os.makedirs(os.path.dirname(overlay_path(loc, "options")), exist_ok=True)
            for bucket, enus_file, target_file, key_field, active_field, bucket_keys in buckets_spec:
                body = overlay_bytes(
                    loc, existing, "tools/i18n/translate_delta.py",
                    keys=bucket_keys, bucket=bucket, warn_orphans=False)
                want_sum = keyset_checksum(sorted(bucket_keys))
                if f"\n-- keyset: {want_sum}\n" not in body:
                    raise SystemExit(f"{loc} ({bucket}): generated overlay missing expected keyset {want_sum}")
                tmp_path = target_file + ".merge-tmp"
                with open(tmp_path, "w", encoding="utf-8") as fh:
                    fh.write(body)
                staged.append((target_file, tmp_path))

                # Hole-safe compile + full slot-by-slot validation in Lua.
                subprocess.run(
                    [lua_bin(), "-e",
                     f'GetLocale = function() return "{loc}" end; QUIDB = nil;'
                     f'local expected = assert(loadfile("{tf_path}"))();'
                     f'local ns = {{}};'
                     f'assert(loadfile("{enus_file}"))("QUI", ns);'
                     f'local keys = ns.LocaleData and ns.LocaleData.{key_field};'
                     f'assert(type(keys) == "table" and #keys > 0, '
                     f'"{enus_file} produced no ns.LocaleData.{key_field} array");'
                     f'assert(loadfile("{tmp_path}"))("QUI", ns);'
                     f'local t = ns.LocaleData and ns.LocaleData.{active_field};'
                     f'assert(type(t) == "table", "{loc} ({bucket}): overlay produced no table");'
                     f'for k, v in pairs(t) do '
                     f'assert(type(k) == "number" and k >= 1 and k <= #keys and k == math.floor(k), '
                     f'"{loc} ({bucket}): invalid overlay key " .. tostring(k)); '
                     f'assert(type(v) == "string", '
                     f'"{loc} ({bucket}): non-string value at slot " .. tostring(k)); '
                     f'end;'
                     f'for i = 1, #keys do '
                     f'local want = expected[keys[i]]; '
                     f'assert(t[i] == want, '
                     f'"{loc} ({bucket}): slot " .. i .. " mismatch for key " .. tostring(keys[i])); '
                     f'end'],
                    check=True)

            for target_file, tmp_path in staged:
                os.replace(tmp_path, target_file)
            staged.clear()
        finally:
            for _, tmp_path in staged:
                if os.path.exists(tmp_path):
                    os.unlink(tmp_path)
    finally:
        if os.path.exists(tf_path):
            os.unlink(tf_path)

    state = json.load(open(STATE)) if os.path.exists(STATE) else {}
    state[loc] = {k: manifest[k] for k in existing}
    json.dump(state, open(STATE, "w"), indent=2, sort_keys=True)

    print(f"{loc}: applied={len(payload)} pruned={pruned} total={len(existing)} "
          f"still-missing={len(missing)}")
    print(f"{loc}: remember to run tools/i18n/gen_all_caches.sh (serially) when all merges are done")


if __name__ == "__main__":
    main()
