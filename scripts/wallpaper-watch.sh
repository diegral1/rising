#!/usr/bin/env bash
set -u

WALL_DIR="$HOME/Wallpapers"
mkdir -p "$WALL_DIR"
last_sig=""

while true; do
  target="$(find "$WALL_DIR" -maxdepth 1 -type f -iname 'main.*' 2>/dev/null | head -n 1 || true)"
  if [ -n "$target" ] && [ -f "$target" ]; then
    sig="$(stat -c '%n:%Y:%s' "$target" 2>/dev/null || true)"
    if [ -n "$last_sig" ] && [ "$sig" != "$last_sig" ]; then
      # Pequeña pausa para asegurar que la copia/descarga terminó de escribirse
      sleep 0.35
      "$HOME/.config/quickshell/theme-ctl.sh" wallpaper "$target" >/dev/null 2>&1 || true
    fi
    last_sig="$sig"
  fi
  sleep 1
done
