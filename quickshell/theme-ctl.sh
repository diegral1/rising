#!/usr/bin/env bash
set -euo pipefail

QS_DIR="$HOME/.config/quickshell"
THEME_FILE="$QS_DIR/theme.json"
BLACKOUT_STATE="$QS_DIR/blackout-state.json"
HYPRLOCK_COLORS="$HOME/.config/hypr/theme-colors.conf"
KBD_LED="/sys/class/leds/msi::kbd_backlight"
MOUSE_LED="/sys/class/leds/razer::logo_backlight"
RGB_PROFILE="$HOME/.local/share/rgb-backlight/rgb-profile.sh"

mkdir -p "$QS_DIR" "$HOME/.config/hypr"

# Read current syncRgb & wallpaper from existing theme.json if present
cur_sync="true"
cur_wall=""
if [ -f "$THEME_FILE" ]; then
  cur_sync=$(jq -r 'if has("syncRgb") then .syncRgb else true end' "$THEME_FILE" 2>/dev/null || echo "true")
  cur_wall=$(jq -r '.wallpaper // ""' "$THEME_FILE" 2>/dev/null || echo "")
fi

apply_rgb_color() {
  local c1="${1#\#}"
  # Always use single color (c1) for both primary & secondary so Breathing stays single-color
  if [ -w "$KBD_LED/colors" ]; then
    printf '%s,%s' "$c1" "$c1" > "$KBD_LED/colors" 2>/dev/null || true
  fi
  if [ -w "$MOUSE_LED/color" ]; then
    printf '%s' "$c1" > "$MOUSE_LED/color" 2>/dev/null || true
  fi
  if [ -w "$MOUSE_LED/color2" ]; then
    printf '%s' "$c1" > "$MOUSE_LED/color2" 2>/dev/null || true
  fi
  [ -x "$RGB_PROFILE" ] && "$RGB_PROFILE" save all >/dev/null 2>&1 || true
}


# Sync the GNOME portal accent with the Quickshell theme accent (nearest
# GNOME enum by hue; slate when the accent is near-grey). Apps that follow
# the portal accent-color then track the global theme. Hex's dictation HUD
# does NOT read this (its colors are shader constants), but GTK4/libadwaita
# apps do.
write_gnome_accent() {
  local acc="$1"
  command -v gsettings >/dev/null 2>&1 || return 0
  local chosen
  chosen=$(python3 - "$acc" <<'PYEOF' 2>/dev/null
import colorsys, sys
h = sys.argv[1].lstrip('#')
r, g, b = (int(h[i:i+2], 16) / 255 for i in (0, 2, 4))
hh, ll, ss = colorsys.rgb_to_hls(r, g, b)
deg = hh * 360
if ss < 0.18:
    print("slate")
elif deg < 15 or deg >= 345:
    print("red")
elif deg < 45:
    print("orange")
elif deg < 75:
    print("yellow")
elif deg < 165:
    print("green")
elif deg < 195:
    print("teal")
elif deg < 255:
    print("blue")
elif deg < 315:
    print("purple")
else:
    print("pink")
PYEOF
)
  [ -n "$chosen" ] && gsettings set org.gnome.desktop.interface accent-color "$chosen" 2>/dev/null || true
  gsettings set org.gnome.desktop.interface color-scheme "prefer-dark" 2>/dev/null || true
}

write_hyprlock_colors() {
  local bg="${1#\#}"
  local accent="${2#\#}"
  local text="${3#\#}"
  local wall="${4:-}"
  cat > "$HYPRLOCK_COLORS" <<EOF
\$bg = rgb($bg)
\$accent = rgb($accent)
\$text = rgb($text)
\$wallpaper = $wall
EOF
}


# Recolor Meteocons SVGs (assets/weather-icons/src) into themed/ copies:
# saturated warm colors -> accent, saturated cool colors -> accent2,
# neutrals (cloud whites/grays) unchanged. Calendar card drifts several
# themed instances across itself; QT's SVG renderer is static, motion
# comes from QML position bindings, not from the SVG.
write_weather_icons() {
  local acc="$1" acc2="$2"
  local src_dir="$QS_DIR/assets/weather-icons/src"
  local out_dir="$QS_DIR/assets/weather-icons/themed"
  [ -d "$src_dir" ] || return 0
  mkdir -p "$out_dir"
  python3 - "$src_dir" "$out_dir" "$acc" "$acc2" <<'PYEOF' 2>/dev/null || true
import colorsys, os, re, sys
src_dir, out_dir, acc, acc2 = sys.argv[1:5]
def themed(hexcol):
    h = hexcol.lstrip('#')
    r, g, b = (int(h[i:i+2], 16) / 255 for i in (0, 2, 4))
    hh, ll, ss = colorsys.rgb_to_hls(r, g, b)
    if ss < 0.25 or ll > 0.85 or ll < 0.15:
        return hexcol
    deg = hh * 360
    return acc if (deg < 75 or deg >= 330) else acc2
for name in os.listdir(src_dir):
    if not name.endswith('.svg'):
        continue
    txt = open(os.path.join(src_dir, name), encoding='utf-8').read()
    out = re.sub(r'#[0-9A-Fa-f]{6}\b', lambda m: themed(m.group(0)), txt)
    tmp = os.path.join(out_dir, '.' + name + '.tmp')
    with open(tmp, 'w', encoding='utf-8') as f:
        f.write(out)
    os.replace(tmp, os.path.join(out_dir, name))

PYEOF
  # Regenerate animated GIFs from the freshly themed SVGs in the background
  # (Chromium frame capture via render-weather-gifs.py; skipped silently
  # when playwright is unavailable so theme apply never blocks on it).
  if [ -f "$QS_DIR/render-weather-gifs.py" ] && python3 -c "import playwright" 2>/dev/null; then
    nohup python3 "$QS_DIR/render-weather-gifs.py" >/dev/null 2>&1 &
  fi
}

write_ghostty_theme() {
  local bg="$1" surf="$2" surfH="$3" acc="$4" acc2="$5" txt="$6" mut="$7" danger="$8" success="$9"
  mkdir -p "$HOME/.config/ghostty/themes"
  cat > "$HOME/.config/ghostty/themes/quickshell" <<EOF
background = $bg
foreground = $txt
cursor-color = $acc
cursor-text = $bg
selection-background = $surfH
selection-foreground = $txt
palette = 0=$surf
palette = 1=$danger
palette = 2=$success
palette = 3=#facc15
palette = 4=$acc
palette = 5=$acc2
palette = 6=#38bdf8
palette = 7=$txt
palette = 8=$mut
palette = 9=$danger
palette = 10=$success
palette = 11=#fde047
palette = 12=$acc
palette = 13=$acc2
palette = 14=#7dd3fc
palette = 15=#ffffff
EOF
  pkill -USR2 ghostty 2>/dev/null || true
}

write_btop_theme() {
  local bg="$1" surf="$2" bord="$3" acc="$4" acc2="$5" txt="$6" mut="$7" danger="$8" success="$9"
  mkdir -p "$HOME/.config/btop/themes"
  cat > "$HOME/.config/btop/themes/.quickshell.theme.tmp.$$" <<EOF
theme[main_bg]="$bg"
theme[main_fg]="$txt"
theme[title]="$txt"
theme[hi_fg]="$acc"
theme[selected_bg]="$surf"
theme[selected_fg]="$acc"
theme[inactive_fg]="$mut"
theme[graph_text]="$mut"
theme[meter_bg]="$surf"
theme[proc_misc]="$acc2"
theme[cpu_box]="$bord"
theme[mem_box]="$bord"
theme[net_box]="$bord"
theme[proc_box]="$bord"
theme[div_line]="$bord"
theme[temp_start]="$success"
theme[temp_mid]="$acc"
theme[temp_end]="$danger"
theme[cpu_start]="$acc"
theme[cpu_mid]="$acc2"
theme[cpu_end]="$danger"
theme[free_start]="$success"
theme[free_mid]="$acc"
theme[free_end]="$acc2"
theme[cached_start]="$acc2"
theme[cached_mid]="$acc"
theme[cached_end]="$success"
theme[available_start]="$success"
theme[available_mid]="$acc"
theme[available_end]="$acc2"
theme[used_start]="$acc"
theme[used_mid]="$acc2"
theme[used_end]="$danger"
theme[download_start]="$success"
theme[download_mid]="$acc"
theme[download_end]="$acc2"
theme[upload_start]="$acc2"
theme[upload_mid]="$acc"
theme[upload_end]="$danger"
theme[process_start]="$acc"
theme[process_mid]="$acc2"
theme[process_end]="$danger"
EOF
  mv "$HOME/.config/btop/themes/.quickshell.theme.tmp.$$" "$HOME/.config/btop/themes/quickshell.theme"
  pkill -USR2 -x btop 2>/dev/null || true
}

write_fastfetch_accent() {
  local acc="$1" acc2="$2" txt="$3" mut="$4"
  local ff="$HOME/.config/fastfetch/config.jsonc"
  cat > "$ff" <<EOF
{
  "\$schema": "https://github.com/fastfetch-cli/fastfetch/raw/dev/doc/json_schema.json",
  "logo": {
    "source": "cachyos",
    "color": {
      "1": "blue",
      "2": "magenta",
      "3": "90"
    }
  },
  "display": {
    "color": {
      "keys": "blue",
      "title": "magenta",
      "output": "white",
      "separator": "90"
    }
  },
  "modules": [
    "break",
    "break",
    "break",
    "title",
    "os",
    "host",
    "kernel",
    "shell",
    "de",
    "wm",
    "localip",
    "break",
    "uptime",
    "cpu",
    "gpu",
    "memory",
    {
      "type": "disk",
      "key": "Disk",
      "format": "{name} ({size-used} / {size-total} - {size-percentage})"
    },
    "battery",
    "break",
    "colors"
  ]
}
EOF
}

# Palette-index color names on purpose (blue=palette4=accent, black=palette0=surface,
# white=palette7=text, red=palette1=danger in the Ghostty theme): indexed cells are
# recolored live by Ghostty on palette reload, unlike hex truecolor which stays
# baked into already-printed prompt text.
write_starship_theme() {
  local bg="$1" surf="$2" acc="$3" acc2="$4" txt="$5" danger="$6"
  cat > "$HOME/.config/starship.toml" <<EOF
format = """
[](bg:none fg:blue)\\
\$username\\
[](bg:black fg:blue)\\
\$directory\\
[ ](fg:black)\\
"""

[username]
show_always = true
style_user = "bg:blue fg:black bold"
style_root = "bg:red fg:black bold"
format = '[ \$user](\$style)'

[directory]
style = "bg:black fg:white bold"
format = "[\$path](\$style)"
truncation_length = 3
fish_style_pwd_dir_length = 2
EOF
}

hex_to_rgb() {
  local h="${1#\#}"
  printf '%d, %d, %d' "$((16#${h:0:2}))" "$((16#${h:2:2}))" "$((16#${h:4:2}))"
}


write_zapfast_theme() {
  local bg="$1" surf="$2" surfH="$3" bord="$4" acc="$5" acc2="$6" txt="$7" mut="$8" danger="$9"
  local dir="$HOME/.config/zapfast/themes"
  [ -d "$HOME/.config/zapfast" ] || return 0
  mkdir -p "$dir"
  cat > "$dir/.Quickshell.json.tmp.$$" <<EOF
{
  "base": "dark",
  "colors": {
    "window": "${bg}",
    "panel": "${surf}",
    "surface": "${surf}",
    "surface_hover": "${surfH}",
    "surface_active": "${bord}",
    "outline": "${bord}",
    "text": "${txt}",
    "secondary": "${mut}",
    "dim": "${mut}aa",
    "accent": "${acc}",
    "accent_hover": "${acc2}",
    "on_accent": "${bg}",
    "danger": "${danger}",
    "warning": "#facc15",
    "overlay": "${bg}dd",
    "shadow": "#00000088"
  }
}
EOF
  mv "$dir/.Quickshell.json.tmp.$$" "$dir/Quickshell.json"
  # Select dark + Quickshell.json for the next launch. A running ZapFast keeps
  # its in-memory selection until restarted or picked once in Settings >
  # Appearance; once active, reload-themes and its Linux file watcher apply
  # every later change live.
  if [ -f "$HOME/.config/zapfast/settings.json" ]; then
    local tmp
    tmp=$(mktemp)
    if jq --arg t "Quickshell.json" 'if .theme == "dark" and .custom_theme == $t then empty else .theme = "dark" | .custom_theme = $t end' "$HOME/.config/zapfast/settings.json" > "$tmp" 2>/dev/null; then
      if [ -s "$tmp" ]; then
        mv "$tmp" "$HOME/.config/zapfast/settings.json"
      else
        rm -f "$tmp"
      fi
    else
      rm -f "$tmp"
    fi
  fi
  if pgrep -x zapfast >/dev/null 2>&1; then
    timeout 5 zapfast reload-themes >/dev/null 2>&1 || true
  fi
}

write_spotifast_theme() {
  local bg="$1" surf="$2" surfH="$3" bord="$4" acc="$5" acc2="$6" txt="$7" mut="$8" danger="$9"
  local dir="$HOME/.config/spotifast/themes"
  mkdir -p "$dir"
  cat > "$dir/Quickshell.json" <<EOF
{
  "base": "dark",
  "colors": {
    "window": "${bg}",
    "panel": "${surf}",
    "surface": "${surf}",
    "surface_hover": "${surfH}",
    "surface_active": "${bord}",
    "outline": "${bord}",
    "text": "${txt}",
    "secondary": "${mut}",
    "dim": "${mut}aa",
    "accent": "${acc}",
    "accent_hover": "${acc2}",
    "on_accent": "${bg}",
    "danger": "${danger}",
    "warning": "#facc15",
    "overlay": "${bg}dd",
    "shadow": "#00000088",
    "tint": "${acc}22"
  }
}
EOF
  if pgrep -x spotifast >/dev/null 2>&1; then
    spotifast reload-themes >/dev/null 2>&1 || true
  fi
}

write_gtk4_glass_theme() {
  local bg="$1" surf="$2" surfH="$3" bord="$4" acc="$5" txt="$6" mut="$7" danger="$8" success="$9"
  local bg_rgb surf_rgb surfH_rgb bord_rgb
  bg_rgb=$(hex_to_rgb "$bg")
  surf_rgb=$(hex_to_rgb "$surf")
  surfH_rgb=$(hex_to_rgb "$surfH")
  bord_rgb=$(hex_to_rgb "$bord")
  mkdir -p "$HOME/.config/gtk-4.0"
  cat > "$HOME/.config/gtk-4.0/quickshell-glass.css" <<EOF
@define-color accent_color $acc;
@define-color accent_bg_color $acc;
@define-color accent_fg_color $bg;
@define-color destructive_color $danger;
@define-color destructive_bg_color $danger;
@define-color destructive_fg_color $bg;
@define-color success_color $success;
@define-color success_bg_color $success;
@define-color success_fg_color $bg;

@define-color window_bg_color rgba($bg_rgb, 0.76);
@define-color window_fg_color $txt;
@define-color view_bg_color rgba($bg_rgb, 0.68);
@define-color view_fg_color $txt;
@define-color headerbar_bg_color rgba($surf_rgb, 0.60);
@define-color headerbar_fg_color $txt;
@define-color headerbar_backdrop_color rgba($surf_rgb, 0.54);
@define-color headerbar_border_color rgba($bord_rgb, 0.35);
@define-color sidebar_bg_color rgba($surf_rgb, 0.60);
@define-color sidebar_fg_color $txt;
@define-color sidebar_backdrop_color rgba($surf_rgb, 0.54);
@define-color secondary_sidebar_bg_color rgba($surf_rgb, 0.58);
@define-color card_bg_color rgba($surf_rgb, 0.68);
@define-color card_fg_color $txt;
@define-color dialog_bg_color rgba($bg_rgb, 0.88);
@define-color dialog_fg_color $txt;
@define-color popover_bg_color rgba($surf_rgb, 0.90);
@define-color popover_fg_color $txt;

/* Libadwaita 1.6+ / GNOME 51 CSS Custom Properties
 * Two-tone glass: darker main content (0.76), slightly lighter top/side bars (0.60)
 */
:root {
  --accent-bg-color: $acc;
  --accent-fg-color: $bg;
  --accent-color: $acc;
  --window-bg-color: rgba($bg_rgb, 0.76);
  --window-fg-color: $txt;
  --view-bg-color: transparent;
  --view-fg-color: $txt;
  --headerbar-bg-color: rgba($surf_rgb, 0.60);
  --headerbar-fg-color: $txt;
  --headerbar-backdrop-color: rgba($surf_rgb, 0.54);
  --sidebar-bg-color: rgba($surf_rgb, 0.60);
  --sidebar-fg-color: $txt;
  --sidebar-backdrop-color: rgba($surf_rgb, 0.54);
  --secondary-sidebar-bg-color: rgba($surf_rgb, 0.58);
  --card-bg-color: rgba($surf_rgb, 0.68);
  --dialog-bg-color: rgba($bg_rgb, 0.88);
  --popover-bg-color: rgba($surf_rgb, 0.90);
}

window.background {
  background-color: rgba($bg_rgb, 0.76);
}

headerbar,
.top-bar,
toolbarview > .top-bar {
  background-color: rgba($surf_rgb, 0.60);
  background-image: none;
  box-shadow: none;
}

/* GNOME Text Editor: darker frosted-glass canvas + lighter frosted-glass left line-number gutter */
textview,
textview text {
  background-color: transparent;
  color: $txt;
}

textview border.left,
textview border,
gutter,
.gutter {
  background-color: rgba($surf_rgb, 0.60);
  color: $mut;
}

/* Loupe (GNOME Image Viewer 51): transparent frosted-glass viewport behind images */
.image-view,
.image-view > widget,
.content-pane,
overlay-split-view > .content-pane,
toolbarview,
carousel,
lpimage,
lpimageview,
.transparent-bg {
  background-color: transparent;
  background-image: none;
}
EOF
}

write_swayimg_theme() {
  local bg="${1#\#}" surf="${2#\#}" surfH="${3#\#}" acc="${4#\#}" txt="${5#\#}"
  mkdir -p "$HOME/.config/swayimg"
  cat > "$HOME/.config/swayimg/init.lua" <<EOF
-- Synced automatically by Quickshell theme-ctl.sh (0.76 frosted glass)
swayimg.viewer.set_window_background(0xc2${bg})
swayimg.viewer.set_image_chessboard(16, 0x44${surf}, 0x22${bg})
swayimg.viewer.set_default_scale("optimal")
swayimg.viewer.set_drag_button("MouseLeft")
swayimg.viewer.set_text("topleft", { "{name}", "{size}", "{scale}" })
swayimg.viewer.set_text("topright", { "{list.index}/{list.total}" })

swayimg.text.font = "JetBrainsMono Nerd Font"
swayimg.text.size = 13
swayimg.text.color = 0xff${txt}
swayimg.text.background = 0x99${bg}
swayimg.text.shadow = 0x66000000
swayimg.text.padding = 10
swayimg.text.timeout = 4

swayimg.gallery.window_color = 0xc2${bg}
swayimg.gallery.border_color = 0xff${acc}
swayimg.gallery.selected_color = 0xcc${surfH}
swayimg.gallery.unselected_color = 0x99${surf}
swayimg.gallery.hover = true
EOF
}

write_ardia_theme() {
  local bg="$1" surf="$2" surfH="$3" bord="$4" acc="$5" acc2="$6" txt="$7" mut="$8"
  local dir="$HOME/.config/ardia/config/themes"
  mkdir -p "$dir"
  cat > "$dir/.custom.json.tmp.$$" <<EOF
{
  "\$schema": "../theme.schema.json",
  "layout": {
    "hide": [
      "newTab"
    ]
  },
  "dark": {
    "accent": "$acc",
    "onAccent": "$bg",
    "panel": "${bg}40",
    "panelBorder": "${bord}88",
    "card": "${surf}99",
    "tabHover": "${surf}aa",
    "tabSelected": "${surfH}cc",
    "tabSelectedBorder": ["${bord}aa", "${bord}aa"],
    "tabSelectedText": "$txt",
    "textPrimary": "$txt",
    "textSecondary": "$mut",
    "textTab": "$txt"
  }
}
EOF

  mv "$dir/.custom.json.tmp.$$" "$dir/custom.json"

  # Sync Ardia Profile 2-color gradient stops: live via control socket
  # when running, or directly in linux-session.json when Ardia is closed.
  # Ardia 0.2.52+ moved the control socket from ~/.config/ardia/ArdiaControl.sock
  # to ~/.local/share/ardia-gpui/.acs*/s, and ~/.local/bin/ardia may point to
  # .browser-launcher rather than the CLI binary.
  local sock="$HOME/.local/share/ardia-gpui/ArdiaControl.sock"
  [ -S "$sock" ] || sock="$HOME/.config/ardia/ArdiaControl.sock"
  local sess="$HOME/.local/share/ardia-gpui/session.json"
  [ -f "$sess" ] || sess="$HOME/.config/ardia/Default/Ardia/linux-session.json"
  local ardia_cli="$HOME/.local/share/ardia/cli/current/bin/ardia"
  [ -x "$ardia_cli" ] || ardia_cli="ardia"
  local ardia_live=0
  if [ -S "$sock" ]; then
    ardia_live=1
  fi
  if [ "$ardia_live" -eq 1 ]; then
    (
      python3 - "$ardia_cli" "$bg" "$acc" "$acc2" <<'PYEOF' 2>/dev/null || true
import colorsys, json, subprocess, sys
ardia_cli, bg_h, acc_h, acc2_h = sys.argv[1:5]
def h2f(h):
    h = h.lstrip('#')
    return (int(h[0:2],16)/255.0, int(h[2:4],16)/255.0, int(h[4:6],16)/255.0)
def hls_rgba(h, l, s):
    r, g, b = colorsys.hls_to_rgb(h, l, s)
    return {"r": r, "g": g, "b": b, "a": 1.0}
def build_theme(acc_h):
    r, g, b = h2f(acc_h)
    h, _, s = colorsys.rgb_to_hls(r, g, b)
    if s < 0.25:
        strong = hls_rgba(h, 0.24, s)
        dark = hls_rgba(h, 0.08, s)
    else:
        strong = hls_rgba(h, 0.24, max(s, 0.80))
        dark = hls_rgba(h, 0.09, max(s * 0.7, 0.50))
    return {
        "mode": "auto",
        "angle": 0,
        "texture": "grain",
        "grain": 0.06,
        "intensity": 1.0,
        "translucency": 1,
        "stops": [
            {"color": strong, "x": 0.15, "y": 0.25},
            {"color": dark, "x": 0.85, "y": 0.80},
        ],
    }

theme_obj = build_theme(acc_h)
r = subprocess.run([ardia_cli, "call", "profiles.list", "--json", "--timeout", "4"], capture_output=True, text=True, timeout=6)
pids = ["default"]
if r.returncode == 0:
    try:
        pids = [p["id"] for p in json.loads(r.stdout) if isinstance(p, dict) and p.get("id")] or pids
    except Exception:
        pass
for pid in pids:
    subprocess.run([ardia_cli, "call", "profiles.setLook", "--params", json.dumps({"profile": pid, "theme": theme_obj}), "--timeout", "4"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=6)
subprocess.run([ardia_cli, "theme", "use", "custom"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)
PYEOF
    ) &
  elif [ -f "$sess" ]; then
    python3 - "$sess" "$bg" "$acc" "$acc2" <<'PYEOF' 2>/dev/null || true
import colorsys, json, sys
path, bg_h, acc_h, acc2_h = sys.argv[1:5]
def h2f(h):
    h = h.lstrip('#')
    return (int(h[0:2],16)/255.0, int(h[2:4],16)/255.0, int(h[4:6],16)/255.0)
def hls_rgba(h, l, s):
    r, g, b = colorsys.hls_to_rgb(h, l, s)
    return {"r": r, "g": g, "b": b, "a": 1.0}
r, g, b = h2f(acc_h)
h, _, s = colorsys.rgb_to_hls(r, g, b)
if s < 0.25:
    stops = [
        {"color": hls_rgba(h, 0.24, s), "x": 0.15, "y": 0.25},
        {"color": hls_rgba(h, 0.08, s), "x": 0.85, "y": 0.80},
    ]
else:
    stops = [
        {"color": hls_rgba(h, 0.24, max(s, 0.80)), "x": 0.15, "y": 0.25},
        {"color": hls_rgba(h, 0.09, max(s * 0.7, 0.50)), "x": 0.85, "y": 0.80},
    ]
with open(path, 'r', encoding='utf-8') as f:
    data = json.load(f)
for prof in data.get("profiles", {}).values():
    if not isinstance(prof, dict):
        continue
    cur_color = prof.get("color", "yellow")
    theme_obj = prof.get("theme")
    if isinstance(theme_obj, dict):
        theme_obj["mode"] = "auto"
        theme_obj["angle"] = 0
        theme_obj["stops"] = stops
        theme_obj["intensity"] = 1.0
        theme_obj["translucency"] = 1
        theme_obj["grain"] = 0.06
    presets = prof.get("presetThemes")
    if isinstance(presets, dict) and isinstance(presets.get(cur_color), dict):
        presets[cur_color]["mode"] = "auto"
        presets[cur_color]["angle"] = 0
        presets[cur_color]["stops"] = stops
        presets[cur_color]["intensity"] = 1.0
        presets[cur_color]["translucency"] = 1
        presets[cur_color]["grain"] = 0.06
    tmp = path + ".tmp"
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(data, f, indent=2)
    import os
    os.replace(tmp, path)
PYEOF
  fi
}

write_t3code_theme() {
  local bg="$1" surf="$2" surfH="$3" bord="$4" acc="$5" acc2="$6" txt="$7" mut="$8" danger="$9" success="${10}" wallpaper="${11:-}"
  if [ -z "$wallpaper" ] && [ -f "$THEME_FILE" ]; then
    wallpaper="$(jq -r '.wallpaper // ""' "$THEME_FILE" 2>/dev/null || true)"
  fi
  cat > "$QS_DIR/t3code-theme.json" <<EOF
{
  "name": "Quickshell Dark",
  "type": "dark",
  "appearance": "dark",
  "colors": {
    "foreground": "$txt",
    "descriptionForeground": "$mut",
    "focusBorder": "$acc",
    "editor.background": "$bg",
    "editor.foreground": "$txt",
    "editorLineNumber.foreground": "$mut",
    "editor.selectionBackground": "${acc}38",
    "editor.lineHighlightBackground": "${surf}99",
    "sideBar.background": "$bg",
    "sideBar.foreground": "$txt",
    "sideBar.border": "$bord",
    "sideBarSectionHeader.background": "$surf",
    "sideBarSectionHeader.foreground": "$acc",
    "activityBar.background": "$bg",
    "activityBar.foreground": "$acc",
    "activityBar.inactiveForeground": "$mut",
    "activityBar.border": "$bord",
    "titleBar.activeBackground": "$bg",
    "titleBar.activeForeground": "$txt",
    "titleBar.inactiveBackground": "$bg",
    "titleBar.border": "$bord",
    "panel.background": "$bg",
    "panel.border": "$bord",
    "statusBar.background": "$surf",
    "statusBar.foreground": "$txt",
    "statusBar.border": "$bord",
    "tab.activeBackground": "$surf",
    "tab.activeForeground": "$txt",
    "tab.inactiveBackground": "$bg",
    "tab.inactiveForeground": "$mut",
    "tab.border": "$bord",
    "input.background": "$surf",
    "input.foreground": "$txt",
    "input.border": "$bord",
    "input.placeholderForeground": "$mut",
    "button.background": "$acc",
    "button.foreground": "$bg",
    "button.hoverBackground": "$acc2",
    "badge.background": "$acc",
    "badge.foreground": "$bg",
    "list.activeSelectionBackground": "$surfH",
    "list.activeSelectionForeground": "$txt",
    "list.hoverBackground": "$surf",
    "list.inactiveSelectionBackground": "$surf",
    "textLink.foreground": "$acc",
    "textLink.activeForeground": "$acc2",
    "editorError.foreground": "$danger",
    "terminal.background": "$bg",
    "terminal.foreground": "$txt",
    "terminal.ansiGreen": "$success",
    "terminal.ansiRed": "$danger",
    "terminal.ansiMagenta": "$acc",
    "terminal.ansiCyan": "$acc2"
  }
}
EOF
  # Publish a server environment theme for T3 Code (hot-linked): T3 clients
  # that select "quickshell" track updates of this file automatically.
  # Uses the real active wallpaper (gently softened + darkened) with frosted glass
  # matching the right details panel on both the sidebar and composer.
  # Written atomically (temp + rename) so clients never read a partial file.
  # Sync both Profile 1 (~/.t3) and Profile 2 (~/.t3-cuenta2).
  python3 - "$wallpaper" "$bg" "$surf" "$surfH" "$bord" "$acc" "$acc2" "$txt" "$mut" "$danger" "$success" "$HOME/.t3" "$HOME/.t3-cuenta2" <<'PYEOF'
import json, os, sys

wallpaper, bg, surf, surfH, bord, acc, acc2, txt, mut, danger, success, *t3bases = sys.argv[1:]

def hex_to_rgb(h):
    h = h.lstrip("#")
    return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16))

def rgb_to_hex(rgb):
    return "#{:02x}{:02x}{:02x}".format(*(max(0, min(255, int(round(c)))) for c in rgb))

def mix(a, b, t):
    ra, ga, ba = hex_to_rgb(a)
    rb, gb, bb = hex_to_rgb(b)
    return rgb_to_hex((ra * (1 - t) + rb * t, ga * (1 - t) + gb * t, ba * (1 - t) + bb * t))

def rgba(h, a):
    r, g, b = hex_to_rgb(h)
    return f"rgba({r},{g},{b},{a})"

sidebar_bg = mix(bg, surf, 0.80)
surface_overlay = mix(surfH, bord, 0.35)
input_bg = mix(surfH, bord, 0.55)
accent_surface = mix(bg, acc, 0.18)
accent_surface_fg = mix(acc, txt, 0.55)
msg_action_hover = mix(acc, txt, 0.25)
code_bg = mix(bg, surf, 0.35)

# Darkened tint for gradient overlays, bubble, composer, and codeblock
ov_hex = mix(bg, "#000000", 0.45)
bubble_hex = mix(surf, surfH, 0.45)
composer_hex = mix(bg, surf, 0.35)
code_rgba_hex = mix(bg, "#000000", 0.25)

# Unified viewport-locked background using the real wallpaper (cover preserves
# aspect ratio with no distortion and zero seams across sidebar, header, chat).
bg_img = 'var(--theme-background-image) center / cover no-repeat fixed'
bg_grad = f'linear-gradient({rgba(ov_hex, 0.42)}, {rgba(ov_hex, 0.56)}) 0 0 / 100vw 100vh no-repeat fixed'
panel_bg = rgba(surf, 0.54)
panel_border = rgba(bord, 0.52)
panel_blur = 'blur(8px)'

css = "\n".join([
    f'[data-workspace-area="conversation"] {{ position: relative; isolation: isolate; overflow: hidden; background: {bg} !important; }}',
    f'[data-workspace-area="conversation"]::before {{ content: ""; position: absolute; inset: 0; z-index: -1; pointer-events: none; background: {bg_grad}, {bg_img}; }}',
    '[data-slot="sidebar"] { background: transparent !important; }',
    f'[data-slot="sidebar-inner"] {{ position: relative; isolation: isolate; overflow: hidden; background: transparent !important; border-right: 1px solid {panel_border} !important; }}',
    f'[data-slot="sidebar-inner"]::before {{ content: ""; position: absolute; inset: 0; z-index: -2; pointer-events: none; background: {bg_grad}, {bg_img}; }}',
    f'[data-slot="sidebar-inner"]::after {{ content: ""; position: absolute; inset: 0; z-index: -1; pointer-events: none; background: {panel_bg}; backdrop-filter: {panel_blur}; -webkit-backdrop-filter: {panel_blur}; }}',
    f'[data-chat-header] {{ background: {bg_grad}, {bg_img} !important; border-bottom-color: {panel_border} !important; box-shadow: none !important; }}',
    '.messages-timeline-scroll, [data-timeline-row-kind] { background: transparent !important; }',
    '.chat-markdown { text-shadow: 0 1px 2px rgba(0,0,0,0.55); }',
    f'[data-user-message-bubble] {{ background: {rgba(bubble_hex, 0.58)} !important; backdrop-filter: {panel_blur}; -webkit-backdrop-filter: {panel_blur}; border-color: {panel_border} !important; }}',
    '[data-slot="composer-shell"], [data-chat-composer-form], [data-chat-composer-main-surface] { background: transparent !important; border-color: transparent !important; box-shadow: none !important; --chat-composer-glass-surface: transparent !important; }',
    '[data-slot="composer-shell"]::before, [data-slot="composer-host"]::before, [data-slot="composer-host"]::after { content: none !important; display: none !important; background: none !important; }',
    f'[data-slot="composer-host"] {{ background: {panel_bg} !important; backdrop-filter: {panel_blur} !important; -webkit-backdrop-filter: {panel_blur} !important; border: 1px solid {panel_border} !important; border-radius: 1rem !important; box-shadow: none !important; }}',
    '[data-slot="composer-context-strip"], [data-slot="composer-context-strip"]::before, [data-slot="composer-context-strip"]::after { background: transparent !important; background-image: none !important; border-color: transparent !important; box-shadow: none !important; backdrop-filter: none !important; -webkit-backdrop-filter: none !important; }',
    '[data-slot="composer-context-strip"] { text-shadow: 0 1px 2px rgba(0,0,0,0.65); padding-top: 0.45rem !important; }',
    f'[data-thread-details-card] {{ background: {panel_bg} !important; backdrop-filter: {panel_blur} !important; -webkit-backdrop-filter: {panel_blur} !important; border-color: {panel_border} !important; box-shadow: none !important; }}',
    f'.chat-markdown-codeblock {{ background: {rgba(code_rgba_hex, 0.78)} !important; }}',
])

theme_obj = {
    "version": 1,
    "name": "Quickshell Dark",
    "appearance": "dark",
    "canvas": bg,
    "accent": acc,
    "colors": {
        "sidebar": sidebar_bg,
        "chrome": sidebar_bg,
        "toolbar": sidebar_bg,
        "sidebarBorder": "#ffffff14",
        "sidebarRowHover": f"{acc}14",
        "sidebarRowActive": f"{acc}24",
        "sidebarRowSelected": f"{acc}2e",
        "sidebarControlSurface": "#ffffff12",
        "surface": surf,
        "surfaceRaised": surfH,
        "surfaceOverlay": surface_overlay,
        "border": bord,
        "input": input_bg,
        "text": txt,
        "textMuted": mut,
        "accentForeground": bg,
        "focus": acc,
        "secondary": acc2,
        "accentSurface": accent_surface,
        "accentSurfaceForeground": accent_surface_fg,
        "messageAction": acc,
        "messageActionForeground": bg,
        "messageActionHover": msg_action_hover,
        "codeBackground": code_bg,
        "terminalBackground": bg,
        "terminalCursor": acc,
        "error": danger,
        "warning": acc2,
    },
    "css": css,
}

# Apply a light blur to the active wallpaper so it stays clearly recognizable
# while softening harsh details behind the chat and panels.
img_bytes = None
if wallpaper and os.path.isfile(wallpaper):
    try:
        import io
        from PIL import Image, ImageFilter

        im = Image.open(wallpaper).convert("RGB")
        im.thumbnail((2560, 2560), Image.Resampling.LANCZOS)
        im = im.filter(ImageFilter.GaussianBlur(radius=3))
        buf = io.BytesIO()
        im.save(buf, "JPEG", quality=90, optimize=True)
        img_bytes = buf.getvalue()
    except Exception:
        try:
            with open(wallpaper, "rb") as f:
                img_bytes = f.read()
        except Exception:
            img_bytes = None

pid = os.getpid()
payload = json.dumps(theme_obj, indent=2) + "\n"
for t3base in t3bases:
    if not os.path.isdir(t3base):
        continue
    t3dir = os.path.join(t3base, "userdata", "themes")
    os.makedirs(t3dir, exist_ok=True)
    if img_bytes is not None:
        tmp_img = os.path.join(t3dir, f".quickshell.jpg.tmp.{pid}")
        with open(tmp_img, "wb") as f:
            f.write(img_bytes)
        os.replace(tmp_img, os.path.join(t3dir, "quickshell.jpg"))
    tmp_json = os.path.join(t3dir, f".quickshell.json.tmp.{pid}")
    with open(tmp_json, "w", encoding="utf-8") as f:
        f.write(payload)
    os.replace(tmp_json, os.path.join(t3dir, "quickshell.json"))
PYEOF
}

write_vscode_theme() {
  local bg="$1" surf="$2" surfH="$3" bord="$4" acc="$5" acc2="$6" txt="$7" mut="$8" danger="$9" success="${10}"
  local cfg="$HOME/.config/Code/User/settings.json"
  [ -d "$HOME/.config/Code/User" ] || return 0
  python3 - "$cfg" "$bg" "$surf" "$surfH" "$bord" "$acc" "$acc2" "$txt" "$mut" "$danger" "$success" <<'PYEOF' 2>/dev/null || true
import json, os, sys
cfg, bg, surf, surfH, bord, acc, acc2, txt, mut, danger, success = sys.argv[1:12]
data = {}
if os.path.exists(cfg):
    try:
        with open(cfg, 'r', encoding='utf-8') as f:
            data = json.load(f)
        if not isinstance(data, dict):
            data = {}
    except Exception:
        data = {}
data["workbench.colorCustomizations"] = {
    "foreground": txt,
    "descriptionForeground": mut,
    "focusBorder": acc,
    "editor.background": bg,
    "editor.foreground": txt,
    "editorLineNumber.foreground": mut,
    "editor.selectionBackground": f"{acc}38",
    "editor.lineHighlightBackground": f"{surf}99",
    "sideBar.background": bg,
    "sideBar.foreground": txt,
    "sideBar.border": bord,
    "sideBarSectionHeader.background": surf,
    "sideBarSectionHeader.foreground": acc,
    "activityBar.background": bg,
    "activityBar.foreground": acc,
    "activityBar.inactiveForeground": mut,
    "activityBar.border": bord,
    "titleBar.activeBackground": bg,
    "titleBar.activeForeground": txt,
    "titleBar.inactiveBackground": bg,
    "titleBar.border": bord,
    "panel.background": bg,
    "panel.border": bord,
    "statusBar.background": surf,
    "statusBar.foreground": txt,
    "statusBar.border": bord,
    "tab.activeBackground": surf,
    "tab.activeForeground": txt,
    "tab.inactiveBackground": bg,
    "tab.inactiveForeground": mut,
    "tab.border": bord,
    "input.background": surf,
    "input.foreground": txt,
    "input.border": bord,
    "button.background": acc,
    "button.foreground": bg,
    "button.hoverBackground": acc2,
    "badge.background": acc,
    "badge.foreground": bg,
    "list.activeSelectionBackground": surfH,
    "list.activeSelectionForeground": txt,
    "list.hoverBackground": surf,
    "list.inactiveSelectionBackground": surf,
    "textLink.foreground": acc,
    "textLink.activeForeground": acc2,
    "terminal.background": bg,
    "terminal.foreground": txt,
    "terminal.ansiGreen": success,
    "terminal.ansiRed": danger,
    "terminal.ansiMagenta": acc,
    "terminal.ansiCyan": acc2,
}
tmp = cfg + ".tmp"
with open(tmp, 'w', encoding='utf-8') as f:
    json.dump(data, f, indent=2)
os.replace(tmp, cfg)
PYEOF
}

write_yapfast_theme() {
  local bg="$1" surf="$2" surfH="$3" bord="$4" acc="$5" acc2="$6" txt="$7" mut="$8" danger="$9" success="${10}"
  local dir="$HOME/.local/share/yapfast"
  [ -d "$dir" ] || return 0
  local layout="$dir/layout.json"
  local pkgdir="$dir/themes-dev/quickshell"
  mkdir -p "$pkgdir"
  python3 - "$layout" "$bg" "$surf" "$surfH" "$bord" "$acc" "$acc2" "$txt" "$mut" "$danger" "$success" "$pkgdir/theme.json" <<'PYEOF' 2>/dev/null || true
import json, os, sys
path = sys.argv[1]
pkgpath = sys.argv[12]
bg, surf, surfH, bord, acc, acc2, txt, mut, danger, success = sys.argv[2:12]
def rgb(c):
    h = c.lstrip('#').lower()
    return tuple(int(h[i:i+2], 16) for i in (0, 2, 4))
def mix(a, b, t):
    A, B = rgb(a), rgb(b)
    return '#%02x%02x%02x' % tuple(round(A[i] + (B[i] - A[i]) * t) for i in range(3))
def light(c, t):
    return mix(c, '#ffffff', t)
colours = {
    "rail": bg, "sidebar": bg, "panel": surf, "chat": surf, "stage": surf,
    "raised": surfH, "field": surfH, "sunken": bg, "hover": surfH,
    "active": bord, "row-hover": surf, "line": bord, "edge": bg,
    "outline": bord, "outline-chat": bord, "outline-field": bord,
    "text": txt, "secondary": mix(txt, mut, 0.35), "muted": mut,
    "faint": mix(mut, bg, 0.30), "accent": acc, "accent-hover": light(acc, 0.18),
    "on-accent": bg, "accent-soft": "#" + acc.lstrip('#').lower() + "26",
    "danger": danger, "danger-hover": light(danger, 0.15), "on-danger": bg,
    "live": success, "loud": mix(danger, acc2, 0.4), "link": acc2,
    "button-default": surfH, "button-default-hover": bord,
    "overlay": "#ffffff", "shimmer": "#ffffff10", "reply-spine": bord,
    "tooltip": bg, "avatar": mut,
}
layout = {}
if os.path.exists(path):
    try:
        with open(path) as f:
            layout = json.load(f)
    except Exception:
        layout = {}
customs = layout.get("custom_themes") or []
entry = next((c for c in customs if isinstance(c, dict) and c.get("name") == "Quickshell"), None)
if entry is None:
    nums = []
    for c in customs:
        if isinstance(c, dict) and str(c.get("id", "")).startswith("custom:"):
            try:
                nums.append(int(str(c["id"]).split(":", 1)[1]))
            except Exception:
                pass
    entry = {"id": f"custom:{max(nums) + 1 if nums else 0}", "name": "Quickshell",
             "base": "yap", "dark": True, "colours": colours}
    customs.append(entry)
else:
    entry.update({"base": "yap", "dark": True, "colours": colours})
layout["custom_themes"] = customs
layout["theme"] = entry["id"]
tmp = path + ".tmp"
with open(tmp, "w") as f:
    json.dump(layout, f)
os.replace(tmp, path)
# Hot-reload package for `yapfast --theme-dev`: the running window re-reads
# this folder on every save and repaints live, no restart needed.
pkg_colours = dict(colours)
pkg_colours.update({
    "accent-text": acc, "members": surf, "selection": "#" + acc.lstrip('#').lower() + "66",
    "focus-ring": acc, "scrollbar": "#" + mut.lstrip('#').lower() + "b3",
    "scrollbar-track": "#" + bg.lstrip('#').lower() + "10", "placeholder": mut,
    "code": bg, "embed": surf,
})
pkg = {
    "theme_api": 1, "id": "local.quickshell", "name": "Quickshell",
    "version": "1.0.0", "description": "Synced from the Quickshell global theme by theme-ctl.sh.",
    "authors": ["theme-ctl"], "license": "CC0-1.0", "source": "",
    "variants": {"dark": {"base": "yap", "colours": pkg_colours}},
}
ptmp = pkgpath + ".tmp"
with open(ptmp, "w") as f:
    json.dump(pkg, f, indent=2)
os.replace(ptmp, pkgpath)
PYEOF
  # Launch Yapfast in --theme-dev mode (user-local desktop entry wins over
  # the system one) so the folder above hot-applies on every theme change.
  local desk="$HOME/.local/share/applications/io.github.yapfast.Yapfast.desktop"
  mkdir -p "$(dirname "$desk")"
  if [ -f /usr/share/applications/io.github.yapfast.Yapfast.desktop ]; then
    sed "s|^Exec=.*|Exec=yapfast --theme-dev $pkgdir --open-link %u|" /usr/share/applications/io.github.yapfast.Yapfast.desktop > "$desk"
  fi
}

write_draw_glass_css() {
  local bg="$1" surf="$2"
  local bg_rgb surf_rgb
  bg_rgb=$(hex_to_rgb "$bg")
  surf_rgb=$(hex_to_rgb "$surf")
  mkdir -p "$HOME/.config/tldraw-studio"
  cat > "$HOME/.config/tldraw-studio/glass.css" <<EOF
/* Synced automatically by Quickshell theme-ctl.sh — SINGLE-LAYER 0.76 frosted glass */
html {
  background: transparent !important;
  background-color: transparent !important;
}
body {
  background: rgba($bg_rgb, 0.76) !important;
  background-color: rgba($bg_rgb, 0.76) !important;
}
#root, .tl-container, .tl-canvas, .tl-background {
  background: transparent !important;
  background-color: transparent !important;
  --color-background: transparent !important;
}
.tl-theme__dark {
  --color-background: transparent !important;
  --color-panel: rgba($surf_rgb, 0.88) !important;
}
EOF
}

write_luciole_theme() {
  local bg="$1" surf="$2" surfH="$3" bord="$4" acc="$5" acc2="$6" txt="$7" mut="$8" danger="$9"
  mkdir -p "$HOME/.config/luciole"
  cat > "$HOME/.config/luciole/colors.toml" <<EOF
[colors]
primary = "$acc"
on_primary = "$bg"
primary_container = "$surfH"
on_primary_container = "$txt"

secondary = "$acc2"
on_secondary = "$bg"
secondary_container = "$surf"
on_secondary_container = "$txt"

tertiary = "$acc2"
on_tertiary = "$bg"
tertiary_container = "$surfH"
on_tertiary_container = "$txt"

surface = "$bg"
on_surface = "$txt"
on_surface_variant = "$mut"

surface_container_low = "$bg"
surface_container = "$surf"
surface_container_high = "$surfH"
surface_container_highest = "$bord"

outline_variant = "$bord"
shadow = "$bg"
scrim = "#000000"
hover = "$acc"
on_hover = "$bg"

error = "$danger"
on_error = "$bg"
error_container = "$surfH"
on_error_container = "$danger"
EOF
}

write_crypt_theme() {
  local bg="$1" surf="$2" surfH="$3" bord="$4" acc="$5" acc2="$6" txt="$7" mut="$8"
  local dir="$HOME/.local/share/ly.anoma.inbox/themes"
  local out="$dir/quickshell.json"
  mkdir -p "$dir"

  # Ensure readable contrast on primary buttons for both pastel and dark accents
  local hex="${acc#\#}" on_pri="$bg"
  if [[ ${#hex} -eq 6 ]]; then
    local r=$((16#${hex:0:2})) g=$((16#${hex:2:2})) b=$((16#${hex:4:2}))
    (( r*299 + g*587 + b*114 < 128000 )) && on_pri="$txt"
  fi

  local tokens
  tokens=$(cat <<EOF
    "page": "$surf",
    "sidebar": "$bg",
    "raised": "$surfH",
    "text": "$txt",
    "body": "$txt",
    "muted": "$mut",
    "faint": "${mut}a6",
    "rule": "${bord}b3",
    "edge": "$bord",
    "accent": "$acc",
    "hover": "$surfH",
    "list_cursor": "${acc}24",
    "cursor": "$acc",
    "selection": "${acc}40",
    "pressed": "${acc}33",
    "avatar": "$surfH",
    "avatar_text": "$acc2",
    "turn_tint": "${surfH}80",
    "track": "$bord",
    "chosen": "${acc}2b",
    "chosen_edge": "${acc}88",
    "primary": "$acc",
    "on_primary": "$on_pri",
    "primary_edge": "$acc2"
EOF
)

  cat > "${out}.tmp" <<EOF
{
  "name": "Quickshell",
  "extends": "opencode",
  "dark": {
$tokens
  },
  "light": {
$tokens
  }
}
EOF
  mv -f "${out}.tmp" "$out"
}

write_theme() {
  local name="$1" bg="$2" bgAlpha="$3" surface="$4" surfaceHover="$5"
  local border="$6" accent="$7" accent2="$8" text="$9" textMuted="${10}"
  local danger="${11}" success="${12}" wall="${13}" syncRgb="${14}"

  jq -n \
    --arg name "$name" \
    --arg bg "$bg" \
    --argjson bgAlpha "$bgAlpha" \
    --arg surface "$surface" \
    --arg surfaceHover "$surfaceHover" \
    --arg border "$border" \
    --arg accent "$accent" \
    --arg accent2 "$accent2" \
    --arg text "$text" \
    --arg textMuted "$textMuted" \
    --arg danger "$danger" \
    --arg success "$success" \
    --arg wallpaper "$wall" \
    --argjson syncRgb "$syncRgb" \
    '{
      name: $name,
      bg: $bg,
      bgAlpha: $bgAlpha,
      surface: $surface,
      surfaceHover: $surfaceHover,
      border: $border,
      accent: $accent,
      accent2: $accent2,
      text: $text,
      textMuted: $textMuted,
      danger: $danger,
      success: $success,
      wallpaper: $wallpaper,
      syncRgb: $syncRgb
    }' > "${THEME_FILE}.tmp" && mv "${THEME_FILE}.tmp" "$THEME_FILE"

  write_hyprlock_colors "$bg" "$accent" "$text" "$wall"
  write_ghostty_theme "$bg" "$surface" "$surfaceHover" "$accent" "$accent2" "$text" "$textMuted" "$danger" "$success"
  write_weather_icons "$accent" "$accent2"
  write_btop_theme "$bg" "$surface" "$border" "$accent" "$accent2" "$text" "$textMuted" "$danger" "$success"
  write_fastfetch_accent "$accent" "$accent2" "$text" "$textMuted"
  write_starship_theme "$bg" "$surface" "$accent" "$accent2" "$text" "$danger"
  write_luciole_theme "$bg" "$surface" "$surfaceHover" "$border" "$accent" "$accent2" "$text" "$textMuted" "$danger"
  write_spotifast_theme "$bg" "$surface" "$surfaceHover" "$border" "$accent" "$accent2" "$text" "$textMuted" "$danger"
  write_zapfast_theme "$bg" "$surface" "$surfaceHover" "$border" "$accent" "$accent2" "$text" "$textMuted" "$danger"
  write_gtk4_glass_theme "$bg" "$surface" "$surfaceHover" "$border" "$accent" "$text" "$textMuted" "$danger" "$success"
  write_swayimg_theme "$bg" "$surface" "$surfaceHover" "$accent" "$text"
  write_ardia_theme "$bg" "$surface" "$surfaceHover" "$border" "$accent" "$accent2" "$text" "$textMuted"
  write_draw_glass_css "$bg" "$surface"
  write_t3code_theme "$bg" "$surface" "$surfaceHover" "$border" "$accent" "$accent2" "$text" "$textMuted" "$danger" "$success" "$wall"
  write_vscode_theme "$bg" "$surface" "$surfaceHover" "$border" "$accent" "$accent2" "$text" "$textMuted" "$danger" "$success"
  write_yapfast_theme "$bg" "$surface" "$surfaceHover" "$border" "$accent" "$accent2" "$text" "$textMuted" "$danger" "$success"
  write_crypt_theme "$bg" "$surface" "$surfaceHover" "$border" "$accent" "$accent2" "$text" "$textMuted"
  write_gnome_accent "$accent"

  if [ "$syncRgb" = "true" ]; then
    apply_rgb_color "$accent" "$accent2"
  fi
}

enter_blackout() {
  if [ ! -f "$BLACKOUT_STATE" ]; then
    local cur_b max_b cur_v
    cur_b=$(brightnessctl -d intel_backlight get 2>/dev/null || echo "")
    max_b=$(brightnessctl -d intel_backlight max 2>/dev/null || echo "96000")
    if [ -z "$cur_b" ] || [ "$cur_b" -le 0 ] 2>/dev/null; then
      cur_b=$((max_b / 2))
    fi
    cur_v=$(wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null | awk '{print $2}')
    [ -n "$cur_v" ] || cur_v="0.50"
    jq -n --argjson b "$cur_b" --arg v "$cur_v" '{brightness: $b, volume: $v}' > "${BLACKOUT_STATE}.tmp" && mv "${BLACKOUT_STATE}.tmp" "$BLACKOUT_STATE"
  fi
  brightnessctl -d intel_backlight set 0 >/dev/null 2>&1 || true
  wpctl set-volume @DEFAULT_AUDIO_SINK@ 0 >/dev/null 2>&1 || true
}

wake_blackout() {
  local mode="${1:-clear}"
  if [ -f "$BLACKOUT_STATE" ]; then
    local saved_b saved_v
    saved_b=$(jq -r '.brightness // empty' "$BLACKOUT_STATE" 2>/dev/null || true)
    saved_v=$(jq -r '.volume // empty' "$BLACKOUT_STATE" 2>/dev/null || true)
    if [ -n "$saved_b" ] && [ "$saved_b" -gt 0 ] 2>/dev/null; then
      brightnessctl -d intel_backlight set "$saved_b" >/dev/null 2>&1 || true
    fi
    if [ -n "$saved_v" ]; then
      wpctl set-volume @DEFAULT_AUDIO_SINK@ "$saved_v" >/dev/null 2>&1 || true
    fi
    [ "$mode" = "clear" ] && rm -f "$BLACKOUT_STATE"
  fi
}

cmd="${1:-preset}"
shift || true

case "$cmd" in
  reapply)
    write_theme \
      "$(jq -r .name "$THEME_FILE")" \
      "$(jq -r .bg "$THEME_FILE")" \
      "$(jq -r .bgAlpha "$THEME_FILE")" \
      "$(jq -r .surface "$THEME_FILE")" \
      "$(jq -r .surfaceHover "$THEME_FILE")" \
      "$(jq -r .border "$THEME_FILE")" \
      "$(jq -r .accent "$THEME_FILE")" \
      "$(jq -r .accent2 "$THEME_FILE")" \
      "$(jq -r .text "$THEME_FILE")" \
      "$(jq -r .textMuted "$THEME_FILE")" \
      "$(jq -r .danger "$THEME_FILE")" \
      "$(jq -r .success "$THEME_FILE")" \
      "$(jq -r .wallpaper "$THEME_FILE")" \
      "$(jq -r .syncRgb "$THEME_FILE")"
    ;;
  t3-export)
    write_t3code_theme \
      "$(jq -r .bg "$THEME_FILE")" \
      "$(jq -r .surface "$THEME_FILE")" \
      "$(jq -r .surfaceHover "$THEME_FILE")" \
      "$(jq -r .border "$THEME_FILE")" \
      "$(jq -r .accent "$THEME_FILE")" \
      "$(jq -r .accent2 "$THEME_FILE")" \
      "$(jq -r .text "$THEME_FILE")" \
      "$(jq -r .textMuted "$THEME_FILE")" \
      "$(jq -r .danger "$THEME_FILE")" \
      "$(jq -r .success "$THEME_FILE")" \
      "$(jq -r .wallpaper "$THEME_FILE")"
    ;;
  wake-blackout)
    wake_blackout "keep"
    ;;
  enter-blackout)
    enter_blackout
    ;;
  preset)
    wake_blackout "clear"
    p="${1:-amethyst}"
    case "$p" in
      amethyst)
        write_theme "amethyst" "#0b0a0f" 1.0 "#14121b" "#1d1a27" "#2d283b" "#a994d6" "#c98fb0" "#e6e4ed" "#9791a6" "#d98282" "#7ac49a" "$cur_wall" "$cur_sync"
        ;;
      midnight)
        write_theme "midnight" "#090c11" 1.0 "#11161f" "#18202c" "#263142" "#84a9d9" "#7ab3cc" "#e4e8ef" "#8f9aa8" "#d98282" "#6eb89c" "$cur_wall" "$cur_sync"
        ;;
      obsidian)
        write_theme "obsidian" "#0b0c0e" 1.0 "#15171b" "#1f2228" "#2e323a" "#c5cad3" "#adb4c0" "#eceef2" "#949aa6" "#d49494" "#8fbfa3" "$cur_wall" "$cur_sync"
        ;;
      tokyo)
        write_theme "tokyo" "#0b0c10" 1.0 "#13151d" "#1b1e29" "#2a2e3f" "#8ba4d6" "#ad98cf" "#dfe3f0" "#8c92a6" "#d68393" "#94b87d" "$cur_wall" "$cur_sync"
        ;;
      catppuccin)
        write_theme "catppuccin" "#0b0b10" 1.0 "#14141d" "#1d1d29" "#2d2d3d" "#b59fd9" "#92add6" "#e2e5f0" "#9497a8" "#d98b9e" "#94c493" "$cur_wall" "$cur_sync"
        ;;
      *)
        echo "Unknown preset: $p" >&2
        exit 1
        ;;
    esac
    ;;

  wallpaper)
    img="${1:-}"
    [ -f "$img" ] || { echo "Wallpaper not found: $img" >&2; exit 1; }
    # Swap underlying wallpaper cleanly (WallpaperCarousel renders the 144fps center-diagonal split on top)
    if pgrep -x awww-daemon >/dev/null 2>&1; then
      awww img "$img" --transition-type none >/dev/null 2>&1 &
    fi
    # Look up handcrafted theme + saved RGB profile for this wallpaper (NO matugen auto-gen)
    WT_FILE="$QS_DIR/wallpaper-themes.json"
    wkey=$(basename "$img" | sed 's/\.[^.]*$//' | tr '[:upper:]' '[:lower:]')
    if [ -f "$WT_FILE" ]; then
      if ! jq -e --arg k "$wkey" 'has($k)' "$WT_FILE" >/dev/null 2>&1; then
        wkey="default"
      fi
      bg=$(jq -r --arg k "$wkey" '.[$k].bg' "$WT_FILE")
      bgA=$(jq -r --arg k "$wkey" '.[$k].bgAlpha' "$WT_FILE")
      surf=$(jq -r --arg k "$wkey" '.[$k].surface' "$WT_FILE")
      surfH=$(jq -r --arg k "$wkey" '.[$k].surfaceHover' "$WT_FILE")
      bord=$(jq -r --arg k "$wkey" '.[$k].border' "$WT_FILE")
      acc=$(jq -r --arg k "$wkey" '.[$k].accent' "$WT_FILE")
      acc2=$(jq -r --arg k "$wkey" '.[$k].accent2' "$WT_FILE")
      txt=$(jq -r --arg k "$wkey" '.[$k].text' "$WT_FILE")
      mut=$(jq -r --arg k "$wkey" '.[$k].textMuted' "$WT_FILE")
      dang=$(jq -r --arg k "$wkey" '.[$k].danger' "$WT_FILE")
      succ=$(jq -r --arg k "$wkey" '.[$k].success' "$WT_FILE")

      # Write theme WITHOUT overriding RGB with accent color (we apply exact saved RGB below!)
      write_theme "$wkey" "$bg" "$bgA" "$surf" "$surfH" "$bord" "$acc" "$acc2" "$txt" "$mut" "$dang" "$succ" "$img" "false"

      # Apply wallpaper's exact saved hardware RGB profile
      km=$(jq -r --arg k "$wkey" '.[$k].rgb.kbdMode // 1' "$WT_FILE")
      ks=$(jq -r --arg k "$wkey" '.[$k].rgb.kbdSpeed // 0' "$WT_FILE")
      kb=$(jq -r --arg k "$wkey" '.[$k].rgb.kbdBright // 9' "$WT_FILE")
      kc=$(jq -r --arg k "$wkey" '.[$k].rgb.kbdColor // "7e26ff"' "$WT_FILE")
      me=$(jq -r --arg k "$wkey" '.[$k].rgb.mouseEffect // 1' "$WT_FILE")
      ms=$(jq -r --arg k "$wkey" '.[$k].rgb.mouseSpeed // 0' "$WT_FILE")
      mb=$(jq -r --arg k "$wkey" '.[$k].rgb.mouseBright // 100' "$WT_FILE")
      mc=$(jq -r --arg k "$wkey" '.[$k].rgb.mouseColor // "7e26ff"' "$WT_FILE")

      [ -w "$KBD_LED/mode" ] && printf '%s' "$km" > "$KBD_LED/mode" 2>/dev/null || true
      [ -w "$KBD_LED/speed" ] && printf '%s' "$ks" > "$KBD_LED/speed" 2>/dev/null || true
      busctl --system call org.freedesktop.UPower /org/freedesktop/UPower/KbdBacklight org.freedesktop.UPower.KbdBacklight SetBrightness i "$kb" >/dev/null 2>&1 || true
      [ -w "$KBD_LED/colors" ] && printf '%s,%s' "${kc#\#}" "${kc#\#}" > "$KBD_LED/colors" 2>/dev/null || true

      [ -w "$MOUSE_LED/effect" ] && printf '%s' "$me" > "$MOUSE_LED/effect" 2>/dev/null || true
      [ -w "$MOUSE_LED/speed" ] && printf '%s' "$ms" > "$MOUSE_LED/speed" 2>/dev/null || true
      [ -w "$MOUSE_LED/brightness" ] && printf '%s' "$mb" > "$MOUSE_LED/brightness" 2>/dev/null || true
      [ -w "$MOUSE_LED/color" ] && printf '%s' "${mc#\#}" > "$MOUSE_LED/color" 2>/dev/null || true
      [ -w "$MOUSE_LED/color2" ] && printf '%s' "${mc#\#}" > "$MOUSE_LED/color2" 2>/dev/null || true
      [ -x "$RGB_PROFILE" ] && "$RGB_PROFILE" save all >/dev/null 2>&1 || true
      if [ "$wkey" = "black" ]; then
        enter_blackout
      else
        wake_blackout "clear"
      fi
    fi
    ;;

  save-wallpaper-rgb)
    # save-wallpaper-rgb <kbdMode> <kbdSpeed> <kbdBright> <kbdHex> <mouseEffect> <mouseSpeed> <mouseBright> <mouseHex>
    WT_FILE="$QS_DIR/wallpaper-themes.json"
    wkey=$(basename "$cur_wall" 2>/dev/null | sed 's/\.[^.]*$//' | tr '[:upper:]' '[:lower:]')
    [ -n "$wkey" ] || wkey="default"
    if [ -f "$WT_FILE" ]; then
      jq --arg k "$wkey" \
        --argjson km "$1" --argjson ks "$2" --argjson kb "$3" --arg kc "${4#\#}" \
        --argjson me "$5" --argjson ms "$6" --argjson mb "$7" --arg mc "${8#\#}" \
        'if has($k) then . else .[$k] = .default end |
         .[$k].rgb = {kbdMode:$km, kbdSpeed:$ks, kbdBright:$kb, kbdColor:$kc, mouseEffect:$me, mouseSpeed:$ms, mouseBright:$mb, mouseColor:$mc}' \
        "$WT_FILE" > "${WT_FILE}.tmp" && mv "${WT_FILE}.tmp" "$WT_FILE"
    fi
    ;;

  sync-rgb)
    val="${1:-true}"
    jq --argjson s "$val" '.syncRgb = $s' "$THEME_FILE" > "${THEME_FILE}.tmp" && mv "${THEME_FILE}.tmp" "$THEME_FILE"
    if [ "$val" = "true" ]; then
      acc=$(jq -r '.accent' "$THEME_FILE")
      acc2=$(jq -r '.accent2' "$THEME_FILE")
      apply_rgb_color "$acc" "$acc2"
    fi
    ;;

  rgb-set)
    # rgb-set <kbd|mouse> <mode|effect> <speed> <brightness> [hex1] [hex2]
    dev="$1"; mode="$2"; speed="$3"; bright="$4"; hex1="${5:-}"; hex2="${6:-}"
    if [ "$dev" = "kbd" ]; then
      [ -w "$KBD_LED/mode" ] && printf '%s' "$mode" > "$KBD_LED/mode" 2>/dev/null || true
      [ -w "$KBD_LED/speed" ] && printf '%s' "$speed" > "$KBD_LED/speed" 2>/dev/null || true
      busctl --system call org.freedesktop.UPower /org/freedesktop/UPower/KbdBacklight org.freedesktop.UPower.KbdBacklight SetBrightness i "$bright" >/dev/null 2>&1 || true
      if [ -n "$hex1" ] && [ -w "$KBD_LED/colors" ]; then
        printf '%s,%s' "${hex1#\#}" "${hex2#\#}" > "$KBD_LED/colors" 2>/dev/null || true
      fi
    elif [ "$dev" = "mouse" ]; then
      [ -w "$MOUSE_LED/effect" ] && printf '%s' "$mode" > "$MOUSE_LED/effect" 2>/dev/null || true
      [ -w "$MOUSE_LED/speed" ] && printf '%s' "$speed" > "$MOUSE_LED/speed" 2>/dev/null || true
      [ -w "$MOUSE_LED/brightness" ] && printf '%s' "$bright" > "$MOUSE_LED/brightness" 2>/dev/null || true
      if [ -n "$hex1" ] && [ -w "$MOUSE_LED/color" ]; then
        printf '%s' "${hex1#\#}" > "$MOUSE_LED/color" 2>/dev/null || true
      fi
      if [ -n "$hex2" ] && [ -w "$MOUSE_LED/color2" ]; then
        printf '%s' "${hex2#\#}" > "$MOUSE_LED/color2" 2>/dev/null || true
      fi
    fi
    [ -x "$RGB_PROFILE" ] && "$RGB_PROFILE" save all >/dev/null 2>&1 || true
    ;;

  *)
    echo "Usage: $0 {preset <name>|wallpaper <path>|sync-rgb <true|false>|rgb-set ...}" >&2
    exit 1
    ;;
esac
