#!/usr/bin/env bash
set -euo pipefail

PREFIX="${PREFIX:-/usr/local}"
if [ "$(id -u)" -ne 0 ]; then
  printf 'Запусти удаление: sudo %s\n' "$0" >&2
  exit 1
fi

rm -f "$PREFIX/bin/max-browser" "$PREFIX/share/applications/max-browser.desktop"
rm -f "$PREFIX/share/doc/max-browser/README.md"
rm -rf "$PREFIX/share/max-browser"
rmdir "$PREFIX/share/doc/max-browser" 2>/dev/null || true
printf 'max-browser удалён из %s\n' "$PREFIX"
