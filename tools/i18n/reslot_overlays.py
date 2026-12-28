#!/usr/bin/env python3
"""Re-number the ten locale overlays (runtime + options) onto the CURRENT
core/locale/enUS.lua and core/locale/options/enUS.lua.

Supports both:
  * ongoing split-to-split re-slotting (reads old runtime + old options from
    `--ref`, preserves every translation even when a key moves between runtime
    and options);
  * one-shot migration from a pre-split monolithic `core/locale/enUS.lua` (when
    `--ref` has no `core/locale/options/enUS.lua`, reads the monolithic enUS +
    monolithic overlays and partitions translations cleanly into runtime +
    options).

All 20 files (10 runtime + 10 options) are read, validated, rendered in memory,
and staged to `<overlay>.reslot-tmp` before atomic `os.replace()`.

Usage:
  python3 tools/i18n/reslot_overlays.py                    # old array from HEAD
  python3 tools/i18n/reslot_overlays.py --ref beta         # from another ref
  python3 tools/i18n/reslot_overlays.py --old-enus F.lua   # from a single file
  python3 tools/i18n/reslot_overlays.py --dry-run          # report, write nothing
"""
import argparse
import os
import signal
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from translate_delta import (  # noqa: E402
    BUCKETS, ENUS, LOCALES, OPTIONS_ENUS, enus_path, keyset_checksum,
    overlay_bytes, overlay_keyset, overlay_path, read_enus_keys, read_overlay,
)

TMP_SUFFIX = ".reslot-tmp"
GENERATOR = "tools/i18n/translate_delta.py"


def git_verify_ref(ref):
    proc = subprocess.run(["git", "rev-parse", "--verify", f"{ref}^{{commit}}"],
                          capture_output=True, text=True, encoding="utf-8")
    if proc.returncode != 0:
        raise SystemExit(f"invalid git ref {ref!r}: {proc.stderr.strip()}")


def git_show_optional(ref, rel_path):
    exists = subprocess.run(["git", "cat-file", "-e", f"{ref}:{rel_path}"],
                            capture_output=True, text=True, encoding="utf-8")
    if exists.returncode != 0:
        return None
    proc = subprocess.run(["git", "show", f"{ref}:{rel_path}"],
                          capture_output=True, text=True, encoding="utf-8")
    if proc.returncode != 0:
        raise SystemExit(f"git show {ref}:{rel_path} failed: {proc.stderr.strip()}")
    return proc.stdout


def keys_from_git_ref(ref, rel_path):
    body = git_show_optional(ref, rel_path)
    if body is None:
        return None
    with tempfile.NamedTemporaryFile("w", suffix=".lua", delete=False,
                                     encoding="utf-8") as tf:
        tf.write(body)
        path = tf.name
    try:
        return read_enus_keys(path)
    finally:
        os.unlink(path)


def main():
    ap = argparse.ArgumentParser(
        description="Re-number the runtime + options locale overlays onto the current enUS key arrays.")
    ap.add_argument("--ref", default="HEAD",
                    help="git ref to read the OLD enUS key arrays from (default HEAD)")
    ap.add_argument("--old-enus", metavar="PATH",
                    help="read the OLD monolithic/runtime key array from this file instead of a git ref")
    ap.add_argument("--old-options-enus", metavar="PATH",
                    help="OLD options key array file (required with --old-enus when split options overlays exist)")
    ap.add_argument("--from-monolithic", action="store_true",
                    help="explicitly migrate from pre-split monolithic overlays (allows missing old options enUS)")
    ap.add_argument("--dry-run", action="store_true",
                    help="report what would change, write nothing")
    args = ap.parse_args()

    new_rt = read_enus_keys(bucket="runtime")
    new_opt = read_enus_keys(bucket="options")
    overlap = sorted(set(new_rt) & set(new_opt))
    if overlap:
        raise SystemExit(
            f"runtime and options enUS buckets overlap on {len(overlap)} key(s) "
            f"(first: {overlap[0]!r}) -- refusing to reslot")

    any_options_exist = any(os.path.exists(overlay_path(loc, "options")) for loc in LOCALES)
    if args.old_enus:
        if not args.old_options_enus and any_options_exist and not args.from_monolithic:
            raise SystemExit(
                "split options overlays exist under core/locale/options/, so --old-enus "
                "requires --old-options-enus <path> (or pass --from-monolithic only if "
                "re-migrating from a pre-split monolithic enUS.lua).")
        old_rt = read_enus_keys(args.old_enus)
        old_opt = read_enus_keys(args.old_options_enus) if args.old_options_enus else None
        source = args.old_enus + (f" + {args.old_options_enus}" if args.old_options_enus else " (monolithic)")
    else:
        git_verify_ref(args.ref)
        old_rt = keys_from_git_ref(args.ref, ENUS)
        if old_rt is None:
            raise SystemExit(f"{args.ref}:{ENUS} not found")
        old_opt = keys_from_git_ref(args.ref, OPTIONS_ENUS)
        if old_opt is None and any_options_exist and not args.from_monolithic:
            raise SystemExit(
                f"{args.ref} has no {OPTIONS_ENUS}, but split options overlays exist on disk. "
                f"Pass --from-monolithic if migrating from a pre-split ref (or pass a split ref).")
        source = f"{args.ref}:{ENUS}" + (f" + {args.ref}:{OPTIONS_ENUS}" if old_opt else " (pre-split)")

    if old_opt is None and any_options_exist:
        # Guard against misusing --from-monolithic with a split runtime-only enUS.lua,
        # which would otherwise match 0 options keys and wipe every options translation.
        opt_overlap = len(set(old_rt) & set(new_opt))
        min_expected = max(1, len(new_opt) // 4)
        if opt_overlap < min_expected:
            raise SystemExit(
                f"--from-monolithic refused: {source} matches only {opt_overlap}/{len(new_opt)} "
                f"options keys (need >= {min_expected}). It appears to be a split runtime "
                f"enUS.lua rather than a genuine pre-split monolithic catalog. Supply "
                f"--old-options-enus or a genuine pre-split ref.")

    new_rt_sum = keyset_checksum(sorted(new_rt))
    new_opt_sum = keyset_checksum(sorted(new_opt))
    old_rt_sum = keyset_checksum(sorted(old_rt))
    old_opt_sum = keyset_checksum(sorted(old_opt)) if old_opt is not None else None

    print(f"old keys: runtime={len(old_rt)} ({old_rt_sum})"
          + (f", options={len(old_opt)} ({old_opt_sum})" if old_opt is not None else " [monolithic]")
          + f"  ({source})")
    print(f"new keys: runtime={len(new_rt)} ({new_rt_sum}), "
          f"options={len(new_opt)} ({new_opt_sum})")

    all_options_exist = all(os.path.exists(overlay_path(loc, "options")) for loc in LOCALES)
    if (old_opt is not None and old_rt_sum == new_rt_sum and old_opt_sum == new_opt_sum
            and all_options_exist):
        print("\nThe runtime and options key arrays are identical — nothing to re-slot.")
        for loc in LOCALES:
            print(f"    {loc}: runtime={overlay_keyset(loc, 'runtime') or '<absent>'} "
                  f"options={overlay_keyset(loc, 'options') or '<absent>'}")
        return 0

    old_all = set(old_rt) | (set(old_opt) if old_opt is not None else set())
    new_all = set(new_rt) | set(new_opt)
    added = sorted(new_all - old_all)
    removed = sorted(old_all - new_all)
    print(f"\nkeys added: {len(added)}   keys removed: {len(removed)}")
    for k in added[:10]:
        print(f"    + {k!r}")
    for k in removed[:10]:
        print(f"    - {k!r}")

    # PASS 1 -- read, validate, and RENDER all 20 files in memory.
    rendered = {}  # (loc, bucket) -> source_text
    stats = {}
    for loc in LOCALES:
        rt_path = overlay_path(loc, "runtime")
        if not os.path.exists(rt_path):
            print(f"{loc}: MISSING {rt_path} — QUI.toc lists all ten runtime overlays",
                  file=sys.stderr)
            return 1

        table = read_overlay(loc, old_rt, bucket="runtime")
        if old_opt is not None:
            opt_path = overlay_path(loc, "options")
            if not os.path.exists(opt_path):
                print(f"{loc}: MISSING {opt_path} — QUI_Options.toc lists all ten options overlays",
                      file=sys.stderr)
                return 1
            table.update(read_overlay(loc, old_opt, bucket="options"))

        dropped = sorted(k for k in table if k not in new_all)
        if dropped:
            print(f"{loc}: dropping {len(dropped)} translation(s) whose English key is "
                  f"gone from enUS:", file=sys.stderr)
            for k in dropped[:10]:
                print(f"    {k!r}", file=sys.stderr)
            if len(dropped) > 10:
                print(f"    ... and {len(dropped) - 10} more", file=sys.stderr)

        kept = {k: v for k, v in table.items() if k in new_all}
        rt_kept = sum(1 for k in new_rt if k in kept)
        opt_kept = sum(1 for k in new_opt if k in kept)
        rendered[(loc, "runtime")] = overlay_bytes(
            loc, kept, GENERATOR, keys=new_rt, bucket="runtime", warn_orphans=False)
        rendered[(loc, "options")] = overlay_bytes(
            loc, kept, GENERATOR, keys=new_opt, bucket="options", warn_orphans=False)
        stats[loc] = (rt_kept, opt_kept, len(dropped))
        print(f"{loc}: runtime {rt_kept}/{len(new_rt)}, options {opt_kept}/{len(new_opt)}, "
              f"dropped {len(dropped)}")

    if args.dry_run:
        print("\nDRY RUN — nothing written. All 20 overlays read and rendered cleanly.")
        return 0

    os.makedirs("core/locale/options", exist_ok=True)

    # PASS 2a -- stage every file next to its target.
    targets = [(loc, bucket) for loc in LOCALES for bucket in BUCKETS]
    staged = []
    try:
        for loc, bucket in targets:
            target_path = overlay_path(loc, bucket)
            tmp = target_path + TMP_SUFFIX
            with open(tmp, "w", encoding="utf-8") as fh:
                fh.write(rendered[(loc, bucket)])
                fh.flush()
                os.fsync(fh.fileno())
            staged.append((target_path, tmp))
    except BaseException as err:
        for _, tmp in staged:
            try:
                os.unlink(tmp)
            except OSError:
                pass
        print(f"\nstaging failed before any overlay was replaced: {err!r}", file=sys.stderr)
        return 1

    # PASS 2b -- publish via atomic os.replace() with SIGINT deferred.
    interrupted = []
    previous = None
    try:
        previous = signal.signal(signal.SIGINT, lambda *a: interrupted.append(a))
    except ValueError:
        pass
    try:
        for index, (target_path, tmp) in enumerate(staged):
            try:
                os.replace(tmp, target_path)
            except OSError as err:
                print(f"\n{target_path}: replace failed after {index} of {len(staged)}: {err}",
                      file=sys.stderr)
                for _, rest_tmp in staged[index:]:
                    try:
                        os.unlink(rest_tmp)
                    except OSError:
                        pass
                return 1
    finally:
        if previous is not None:
            signal.signal(signal.SIGINT, previous)

    for loc in LOCALES:
        rt_kept, opt_kept, dropped_n = stats[loc]
        print(f"{loc}: wrote runtime={rt_kept}/{len(new_rt)}, "
              f"options={opt_kept}/{len(new_opt)}, dropped={dropped_n}")

    if interrupted:
        print("\n(^C deferred while publishing overlays; all 20 files updated.)",
              file=sys.stderr)

    print("\nNow verify:  python3 tools/i18n/test_overlay_roundtrip.py"
          "  &&  python3 tools/i18n/test_enus_parser_agreement.py")
    return 0


if __name__ == "__main__":
    sys.exit(main())
