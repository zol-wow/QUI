#!/usr/bin/env bash
# Regenerate core/locale/enUS.lua (runtime), core/locale/options/enUS.lua
# (options-only), and the single English search cache.
set -euo pipefail
LUA_BIN="${LUA:-$(command -v lua5.1 || command -v lua || command -v luajit)}"
LOCALES="deDE esES esMX frFR itIT ptBR ruRU koKR zhCN zhTW"

"${LUA_BIN}" tools/i18n/extract_strings.lua                      # runtime + options enUS.lua
python3 tools/i18n/stamp_enus_keyset.py                          # keyset lines on both buckets
"${LUA_BIN}" tools/generate_search_cache.lua                     # the one English cache

# Overlays are not generated here, but a missing one is a packaging bug worth
# catching early: QUI.toc and QUI_Options.toc list all ten unconditionally.
missing=""
for loc in ${LOCALES}; do
  [ -f "core/locale/${loc}.lua" ] || missing="${missing} runtime:${loc}"
  [ -f "core/locale/options/${loc}.lua" ] || missing="${missing} options:${loc}"
done
if [ -n "${missing}" ]; then
  echo "ERROR: TOCs list locale overlays that do not exist:${missing}" >&2
  echo "Restore them or run tools/i18n/reslot_overlays.py / tools/i18n/translate_delta.py." >&2
  exit 1
fi

echo "generated runtime + options enUS.lua + search cache; all ${LOCALES} overlays present"
