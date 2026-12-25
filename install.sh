#!/usr/bin/env bash
set -euo pipefail

PREFIX="${PREFIX:-/usr/local}"
ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"

if [ "$(id -u)" -ne 0 ]; then
  printf 'Запусти установку: sudo %s\n' "$0" >&2
  exit 1
fi

install -Dm755 "$ROOT/max-browser" "$PREFIX/bin/max-browser"
install -Dm644 "$ROOT/README.md" "$PREFIX/share/doc/max-browser/README.md"
install -Dm755 "$ROOT/examples/domain_strategy.py" "$PREFIX/share/max-browser/examples/domain_strategy.py"
install -Dm644 "$ROOT/max-browser.desktop" "$PREFIX/share/applications/max-browser.desktop"
printf 'Установлено: %s/bin/max-browser\n' "$PREFIX"
