#!/usr/bin/env python3
"""Locale overlays (runtime + options) must be byte-identical to what their writer emits.

Run: python3 tools/i18n/test_overlay_roundtrip.py
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from translate_delta import (  # noqa: E402
    BUCKETS, LOCALES, overlay_path, overlay_source, read_enus_keys, read_overlay,
)


def main():
    failures = []
    for bucket in BUCKETS:
        enus_keys = read_enus_keys(bucket=bucket)
        for loc in LOCALES:
            path = overlay_path(loc, bucket)
            if not os.path.exists(path):
                failures.append(f"{path}: missing ({bucket} overlay)")
                continue

            committed = open(path, encoding="utf-8").read()
            translations = read_overlay(loc, enus_keys, bucket=bucket)
            if not translations:
                failures.append(f"{path}: no translations parsed")
                continue

            table = {k: translations.get(k) for k in enus_keys}
            regenerated = overlay_source(loc, table, "tools/i18n/translate_delta.py", bucket=bucket)
            if regenerated == committed:
                print(f"  ok  {path} ({len(translations)} translated / "
                      f"{len(enus_keys)} slots)")
                continue

            detail = f"{path}: differs from what overlay_source emits"
            a, b = committed.splitlines(), regenerated.splitlines()
            for i in range(min(len(a), len(b))):
                if a[i] != b[i]:
                    detail += (f"\n        first diff at line {i + 1}"
                               f"\n          committed: {a[i][:90]}"
                               f"\n          writer   : {b[i][:90]}")
                    break
            else:
                detail += f"\n        line counts differ: committed {len(a)}, writer {len(b)}"
            failures.append(detail)

    if failures:
        for failure in failures:
            sys.stderr.write("FAIL: " + failure + "\n")
        sys.stderr.write(
            "\nThe committed overlays and tools/i18n/translate_delta.py:overlay_source "
            "have drifted.\nFix the writer, or re-emit the files through it.\n")
        return 1

    print(f"OK: all {len(LOCALES) * len(BUCKETS)} locale overlays (runtime + options) "
          f"match their writer byte for byte")
    return 0


if __name__ == "__main__":
    sys.exit(main())
