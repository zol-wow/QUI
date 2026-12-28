#!/usr/bin/env python3
"""QUI i18n delta translator.

Reads core/locale/enUS.lua (runtime keys) + core/locale/options/enUS.lua
(options-only keys) + tools/i18n/state.json, computes the set of new/changed
keys per locale, translates ONLY those via translate_fn, writes both
core/locale/<loc>.lua (runtime) and core/locale/options/<loc>.lua (options),
and updates state.json.

Usage:
  python3 tools/i18n/translate_delta.py --locales deDE,frFR        # real run
  python3 tools/i18n/translate_delta.py --mock --locales deDE      # offline self-test
The real translator uses the logged-in Codex CLI session.
"""
import argparse, hashlib, json, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from tools.i18n.lua_literal import unescape_lua_string
from tools.i18n.translate_gpt_codex import run_codex

LOCALES = ["deDE","esES","esMX","frFR","itIT","ptBR","ruRU","koKR","zhCN","zhTW"]
ENUS = "core/locale/enUS.lua"
OPTIONS_ENUS = "core/locale/options/enUS.lua"
BUCKETS = ("runtime", "options")
STATE = "tools/i18n/state.json"

# Resolved ONCE, mirroring tools/test.sh and tools/check_compile.sh: $LUA wins,
# then lua5.1, then luajit (5.1-compatible), then a bare `lua`.
#
# The fallback is not cosmetic. CI provisions Lua with leafo/gh-actions-lua,
# which installs `lua` and `luac` and NEVER a `lua5.1` binary -- which is
# exactly why regen-i18n-base.yml and regen-search-cache.yml apt-get install
# lua5.1 for themselves. Hardcoding "lua5.1" here reddens lua-tests.yml on main
# and on every PR, and reddens release.yml's gates barrier, which leaves a tag
# with ZERO published artifacts.
LUA = (
    os.environ.get("LUA")
    or shutil.which("lua5.1")
    or shutil.which("luajit")
    or shutil.which("lua")
)
LUAC = os.environ.get("LUAC") or shutil.which("luac5.1") or shutil.which("luac")


def luac_bin():
    if not LUAC:
        raise SystemExit(
            "no Lua compiler found. Looked at $LUAC, then luac5.1, then luac "
            "on PATH.")
    return LUAC


def lua_bin():
    """The Lua interpreter to shell out to, or a clear error if there is none."""
    if not LUA:
        raise SystemExit(
            "no Lua interpreter found. Looked at $LUA, then lua5.1, luajit, "
            "then lua on PATH. WoW runs Lua 5.1 -- prefer lua5.1/luajit; a 5.4+ "
            "binary named `lua` accepts code that 5.1 rejects (see tools/check_compile.sh).")
    return LUA


def sha1(s): return hashlib.sha1(s.encode("utf-8")).hexdigest()


def enus_path(bucket="runtime"):
    if bucket == "runtime":
        return ENUS
    if bucket == "options":
        return OPTIONS_ENUS
    raise ValueError(f"unknown locale bucket: {bucket!r}")


def overlay_path(loc, bucket="runtime"):
    """Path for a locale overlay chunk in `bucket` ('runtime' or 'options').

    Runtime overlays live in core/locale/<loc>.lua and load in QUI.toc before
    core/locale/locale.lua. Options-only overlays live in
    core/locale/options/<loc>.lua and load on demand via QUI_Options.toc,
    merged in-place into ns.L by core/locale/options/apply.lua.
    """
    if bucket == "runtime":
        return f"core/locale/{loc}.lua"
    if bucket == "options":
        return f"core/locale/options/{loc}.lua"
    raise ValueError(f"unknown locale bucket: {bucket!r}")


def _parse_enus_file(path):
    keys = {}
    txt = open(path, encoding="utf-8").read()
    # re.DOTALL is load-bearing: without it, `.` does not cross a newline.
    for m in re.finditer(r'\n    (["\'])((?:\\.|(?!\1).)*)\1,', txt, re.DOTALL):
        key = unescape_lua_string(m.group(2))
        keys[key] = key  # identity (value == key in enUS)
    return keys


def read_enus(bucket=None):
    """Parse generated enUS key rows into an identity dict {key: key}.

    When `bucket` is None (default), returns the union across both the runtime
    file (core/locale/enUS.lua) and the options file
    (core/locale/options/enUS.lua, when present). Pass `bucket="runtime"` or
    `bucket="options"` to read a single bucket.

    Do NOT use this for positional ID order -- use read_enus_keys(), which
    loads the file through real Lua.
    """
    if bucket is not None:
        return _parse_enus_file(enus_path(bucket))
    keys = _parse_enus_file(ENUS)
    if os.path.exists(OPTIONS_ENUS):
        keys.update(_parse_enus_file(OPTIONS_ENUS))
    return keys


def read_enus_keys(path=None, bucket="runtime"):
    """The ordered key array from an enUS.lua (runtime or options).

    This is the ID assignment: translation N belongs to keys[N]. Loaded by
    actually running the file through Lua with a non-enUS GetLocale stub so the
    enUS fast-path gate does not skip unpacking.

    `path` defaults to enus_path(bucket). tools/i18n/reslot_overlays.py passes
    an OLD copy (extracted from a git ref) to recover the key order the
    committed overlays were written against.
    """
    if path is None:
        path = enus_path(bucket)
    quoted = lua_escape(path)
    proc = subprocess.run(
        [lua_bin(), "-e",
         'GetLocale = function() return "__extract__" end; QUIDB = nil;'
         f'local ns = {{}}; assert(loadfile("{quoted}"))("QUI", ns);'
         'local keys = ns.LocaleData and (ns.LocaleData.keys or ns.LocaleData.optionsKeys);'
         f'assert(type(keys) == "table" and #keys > 0, '
         f'"{quoted}: ns.LocaleData.keys/optionsKeys is missing or empty -- run '
         f'tools/i18n/extract_strings.lua");'
         'for i = 1, #keys do '
         'assert(not keys[i]:find("\\0", 1, true), "a key contains a literal NUL byte");'
         'io.write(keys[i], "\\0") '
         'end'],
        capture_output=True, text=True, encoding="utf-8")
    if proc.returncode != 0:
        raise SystemExit(f"reading {path} keys via {lua_bin()} failed:\n{proc.stderr}")
    keys = proc.stdout.split("\0")
    if keys and keys[-1] == "":
        keys.pop()
    return keys


# The `-- keyset: <hex>` line every overlay and enUS base carries.
OVERLAY_KEYSET = re.compile(r"\n-- keyset: ([0-9a-f]+)\n")


def overlay_keyset(loc, bucket="runtime"):
    """The checksum an overlay claims its slots are numbered against, or None."""
    path = overlay_path(loc, bucket)
    if not os.path.exists(path):
        return None
    m = OVERLAY_KEYSET.search(open(path, encoding="utf-8").read())
    return m.group(1) if m else None


def read_overlay(loc, enus_keys=None, bucket="runtime"):
    """Read one bucket's POSITIONAL overlay back into a {english key: translation} dict.

    REFUSES unless the overlay's own `-- keyset:` line matches `enus_keys`.
    """
    keys = enus_keys if enus_keys is not None else read_enus_keys(bucket=bucket)
    path = overlay_path(loc, bucket)
    if not os.path.exists(path):
        return {}

    want = keyset_checksum(sorted(keys))
    got = overlay_keyset(loc, bucket)
    if got != want:
        raise SystemExit(
            f"{path}: keyset {got or '<absent>'} does not match the key array it is "
            f"being read against ({want}).\n"
            f"  Its slots are numbered for a DIFFERENT enUS key set, so zipping them "
            f"here would silently re-label every translation past the first added or "
            f"removed key.\n"
            f"  Fix: python3 tools/i18n/reslot_overlays.py  (re-numbers all overlays "
            f"onto the current runtime + options enUS files, preserving every "
            f"translation).")

    field = "active" if bucket == "runtime" else "optionsActive"
    quoted = lua_escape(path)
    proc = subprocess.run(
        [lua_bin(), "-e",
         f'GetLocale = function() return "{loc}" end; QUIDB = nil;'
         f'local ns = {{}}; assert(loadfile("{quoted}"))("QUI", ns);'
         f'local a = ns.LocaleData and ns.LocaleData.{field};'
         f'assert(type(a) == "table", "{quoted}: produced no ns.LocaleData.{field} table");'
         f'for i = 1, {len(keys)} do local v = a[i]; if v ~= nil then '
         'assert(not v:find("\\0", 1, true), "a translation contains a literal NUL byte");'
         'io.write(i, "\\0", v, "\\0") end end'],
        capture_output=True, text=True, encoding="utf-8")
    if proc.returncode != 0:
        raise SystemExit(f"reading {path} via {lua_bin()} failed:\n{proc.stderr}")
    fields = proc.stdout.split("\0")
    if fields and fields[-1] == "":
        fields.pop()
    out = {}
    for i in range(0, len(fields), 2):
        out[keys[int(fields[i]) - 1]] = fields[i + 1]
    return out


def lua_escape(s):
    return (
        s.replace("\\", "\\\\")
         .replace('"', '\\"')
         .replace("\n", "\\n")
         .replace("\r", "\\r")
         .replace("\t", "\\t")
    )


def keyset_checksum(sorted_keys):
    """Stable fingerprint of the ID assignment.

    Overlays are positional: value N belongs to sorted_keys[N]. Any insertion
    or deletion shifts every later ID, so enUS and all ten overlays in a bucket
    must carry the SAME checksum or the mapping is corrupt.
    """
    h = hashlib.sha256()
    for k in sorted_keys:
        h.update(k.encode("utf-8"))
        h.update(b"\0")
    return h.hexdigest()[:16]


def overlay_source(loc, table, generator, bucket="runtime"):
    """Emit one overlay chunk: locale gate, then the table as a compiled-on-demand string.

    `bucket` is 'runtime' (core/locale/<loc>.lua -> ns.LocaleData.active) or
    'options' (core/locale/options/<loc>.lua -> ns.LocaleData.optionsActive).
    """
    path = overlay_path(loc, bucket)
    lines = [
        'local want = (QUIDB and QUIDB.global and QUIDB.global.selectedLocale) or GetLocale()',
        f'if want ~= "{loc}" then return end',
        "local ADDON_NAME, ns = ...",
        f"-- GENERATED by {generator} — do not edit by hand.",
        f"-- keyset: {keyset_checksum(sorted(table))}",
    ]
    if bucket == "runtime":
        lines.append("ns.LocaleData = ns.LocaleData or {}")
        lines.append('ns.LocaleData.active = assert(loadstring("return " .. [==[')
    else:
        lines.extend([
            "local data = ns.LocaleData",
            "if not data then",
            "    data = {}",
            "    ns.LocaleData = data",
            "end",
            'data.optionsActive = assert(loadstring("return " .. [==[',
        ])
    lines.append("{")
    for k in sorted(table):
        v = table.get(k)
        if v is None:
            lines.append("    nil,")
            continue
        value = lua_escape(v)
        assert "]==]" not in value, f"{loc}: {k!r} contains the long-bracket delimiter"
        lines.append(f'    "{value}",')
    lines.append("}")
    lines.append(f']==], "@{path}"))()\n')
    return "\n".join(lines)


def overlay_bytes(loc, table, generator="tools/i18n/translate_delta.py", keys=None,
                  bucket="runtime", warn_orphans=True):
    """Render one bucket overlay's complete source text, without touching the disk."""
    keys = keys if keys is not None else read_enus_keys(bucket=bucket)
    key_set = set(keys)
    if warn_orphans:
        orphans = sorted(k for k in table if k not in key_set)
        if orphans:
            print(f"{loc} ({bucket}): WARNING dropping {len(orphans)} translation(s) whose "
                  f"English key is no longer in {enus_path(bucket)} (no ID to hold them):",
                  file=sys.stderr)
            for k in orphans[:10]:
                print(f"    {k!r}", file=sys.stderr)
            if len(orphans) > 10:
                print(f"    ... and {len(orphans) - 10} more", file=sys.stderr)

    positional = {k: table.get(k) for k in keys}
    return overlay_source(loc, positional, generator, bucket=bucket)


def write_locale(loc, table, generator="tools/i18n/translate_delta.py",
                 runtime_keys=None, options_keys=None):
    """Render in memory, stage to temp files, and atomically write both overlays for `loc`."""
    rt_keys = runtime_keys if runtime_keys is not None else read_enus_keys(bucket="runtime")
    opt_keys = options_keys if options_keys is not None else read_enus_keys(bucket="options")
    all_keys = set(rt_keys) | set(opt_keys)
    orphans = sorted(k for k in table if k not in all_keys)
    if orphans:
        print(f"{loc}: WARNING dropping {len(orphans)} translation(s) whose English key "
              f"is no longer in runtime or options enUS (no ID to hold them):", file=sys.stderr)
        for k in orphans[:10]:
            print(f"    {k!r}", file=sys.stderr)
        if len(orphans) > 10:
            print(f"    ... and {len(orphans) - 10} more", file=sys.stderr)

    # Render both overlays completely in memory BEFORE touching disk so any assertion
    # (e.g. a translation containing `]==]`) never leaves either file truncated.
    rt_body = overlay_bytes(loc, table, generator, keys=rt_keys, bucket="runtime", warn_orphans=False)
    opt_body = overlay_bytes(loc, table, generator, keys=opt_keys, bucket="options", warn_orphans=False)

    os.makedirs(os.path.dirname(overlay_path(loc, "options")), exist_ok=True)
    targets = [
        (overlay_path(loc, "runtime"), rt_body),
        (overlay_path(loc, "options"), opt_body),
    ]
    temp_files = []
    staged = []
    backups = []
    preserved_backups = set()
    try:
        for target, body in targets:
            tmp = target + ".write-tmp"
            temp_files.append(tmp)
            with open(tmp, "w", encoding="utf-8") as fh:
                fh.write(body)
                fh.flush()
                os.fsync(fh.fileno())
            staged.append((target, tmp))

        for target, _ in staged:
            if os.path.exists(target):
                # Allocate an exclusive backup path so retries never overwrite an earlier
                # preserved recovery backup from a prior failed rollback.
                bak = None
                seq = 0
                while True:
                    cand = f"{target}.write-bak" if seq == 0 else f"{target}.write-bak.{seq}"
                    try:
                        fd = os.open(cand, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644)
                        bak = cand
                        break
                    except FileExistsError:
                        seq += 1
                temp_files.append(bak)
                with os.fdopen(fd, "wb") as dst, open(target, "rb") as src:
                    dst.write(src.read())
                    dst.flush()
                    os.fsync(dst.fileno())
                backups.append((target, bak))
            else:
                backups.append((target, None))

        replaced = []
        rollback_errors = []
        try:
            for idx, (target, tmp) in enumerate(staged):
                os.replace(tmp, target)
                replaced.append(backups[idx])
        except BaseException as exc:
            for target, bak in reversed(replaced):
                try:
                    if bak is not None and os.path.exists(bak):
                        os.replace(bak, target)
                    elif bak is None and os.path.exists(target):
                        os.unlink(target)
                except OSError as rb_exc:
                    if bak is not None:
                        preserved_backups.add(bak)
                        rollback_errors.append(f"restore {target} from {bak}: {rb_exc}")
                    else:
                        rollback_errors.append(f"remove {target}: {rb_exc}")
            if rollback_errors:
                suffix = " (recovery backup(s) preserved)" if preserved_backups else ""
                raise RuntimeError(
                    f"write_locale({loc}) failed ({exc!r}); rollback also failed{suffix}: "
                    f"{'; '.join(rollback_errors)}"
                ) from exc
            raise
    finally:
        for path in temp_files:
            if path in preserved_backups:
                continue
            if os.path.exists(path):
                try:
                    os.unlink(path)
                except OSError:
                    pass


def real_translate(loc, items):
    # items: list[str] English -> list[str] translations (order-preserved).
    args = argparse.Namespace(
        model=os.environ.get("QUI_I18N_MODEL", "gpt-5.6-luna"),
        reasoning_effort=os.environ.get("QUI_I18N_REASONING_EFFORT", "low"),
        timeout_seconds=int(os.environ.get("QUI_I18N_TIMEOUT_SECONDS", "900")),
    )
    out, BATCH = [], 60
    for i in range(0, len(items), BATCH):
        chunk = items[i:i + BATCH]
        translated = run_codex(loc, chunk, args)
        out.extend(translated[item] for item in chunk)
    return out


def mock_translate(loc, items):
    return [f"[{loc}] {s}" for s in items]   # deterministic, offline


def load_existing(loc, runtime_keys=None, options_keys=None):
    """Translations already committed for `loc` across runtime + options buckets."""
    existing = read_overlay(loc, enus_keys=runtime_keys, bucket="runtime")
    if os.path.exists(overlay_path(loc, "options")) and os.path.exists(OPTIONS_ENUS):
        existing.update(read_overlay(loc, enus_keys=options_keys, bucket="options"))
    return existing


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--locales", default=",".join(LOCALES))
    ap.add_argument("--mock", action="store_true")
    args = ap.parse_args()
    translate = mock_translate if args.mock else real_translate
    rt_keys = read_enus_keys(bucket="runtime")
    opt_keys = read_enus_keys(bucket="options")
    enus = {k: k for k in rt_keys}
    enus.update({k: k for k in opt_keys})
    manifest = {k: sha1(v) for k, v in enus.items()}
    state = json.load(open(STATE)) if os.path.exists(STATE) else {}
    for loc in [l for l in args.locales.split(",") if l]:
        prev = state.get(loc, {})
        existing = load_existing(loc, runtime_keys=rt_keys, options_keys=opt_keys)
        # new or changed (hash differs) OR missing from the locale file (self-heal
        # if state.json and the locale file ever drift out of sync)
        delta = [k for k in enus if prev.get(k) != manifest[k] or k not in existing]
        if delta:
            translations = translate(loc, [enus[k] for k in delta])
            for k, tv in zip(delta, translations):
                existing[k] = tv
        # drop keys no longer in enUS
        existing = {k: v for k, v in existing.items() if k in enus}

        # Format/escape parity gate BEFORE publishing either overlay.
        pairs = "return {" + "".join(
            f'[{json.dumps(k, ensure_ascii=False)}]={json.dumps(existing[k], ensure_ascii=False)},' for k in existing) + "}"
        with tempfile.NamedTemporaryFile("w", suffix=".lua", delete=False, encoding="utf-8") as tf:
            tf.write(pairs); tf_path = tf.name
        try:
            chk = subprocess.run([lua_bin(),"-e",
                f'local V=assert(loadfile("tools/i18n/validate_format.lua"))();'
                f'local d=V.validate(assert(loadfile("{tf_path}"))());'
                f'if #d>0 then for _,x in ipairs(d) do io.stderr:write(x.key.."\\n") end os.exit(1) end'],
                capture_output=True, text=True)
        finally:
            os.unlink(tf_path)
        if chk.returncode != 0:
            raise SystemExit(f"{loc}: format parity drift:\n{chk.stderr}")

        write_locale(loc, existing, runtime_keys=rt_keys, options_keys=opt_keys)

        state[loc] = {k: manifest[k] for k in existing}
        print(f"{loc}: {len(delta)} translated, {len(existing)} total", file=sys.stderr)
    json.dump(state, open(STATE,"w"), indent=2, sort_keys=True)


if __name__ == "__main__":
    main()
