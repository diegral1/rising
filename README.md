# PC — CachyOS + Niri + Custom Quickshell Setup

Personal Linux workstation configuration running **CachyOS (`x86-64-v4`)** on an **MSI Pulse GL66** (Intel Core i7-11800H + NVIDIA GeForce RTX 3070 Mobile) with **UEFI Secure Boot enabled** (via Microsoft-signed `shim` + enrolled personal MOK and automated `pacman` kernel-signing hook).

---

## Stack Overview

| Layer | Software |
|---|---|
| **OS & Kernel** | CachyOS (`x86-64-v4` repos), `linux-cachyos` + `linux-cachyos-lts` backup |
| **GPU Drivers** | `linux-cachyos-nvidia-open` + `nvidia-utils` + `libva-nvidia-driver` (RTX 3070 Mobile) |
| **Compositor** | [Niri](https://github.com/YaLTeR/niri) (scrollable-tiling Wayland compositor with native GPU blur) |
| **Desktop Shell** | Custom modular [Quickshell](https://quickshell.outfoxxed.me/) (`quickshell/`) |
| **Login & Lock** | `greetd` + `greetd-regreet` (on `cage` with `pam_kwallet5`) & `hyprlock` (wallpaper-only) |
| **Wallpapers & Theme** | `awww` (animated transitions) + `matugen` (dynamic dark palettes) + unified theme engine (`theme-ctl.sh`) |
| **RGB Hardware** | Custom `rgb-backlight` DKMS kernel module (MSI MysticLight keyboard + Razer Viper Mini) |
| **Terminal & Prompt** | `ghostty` + `starship` + `fastfetch` (CachyOS ASCII) + `btop` — all dynamically theme-synced |
| **Voice Dictation** | `hex` (`hex-bin`) + `hex-ptt.py` (Shift+Space push-to-talk with reactive RGB blackout) |
| **Browser & Apps** | Ardia Browser (stable), Spotifast, ZapFast, YapFast (Rust Discord client, ~60 MB RAM), Draw, Crypt (Anomaly local-first email client, tracked in the Software Center from Anomaly's signed release feed), T3 Code |

---

## Custom Quickshell Architecture (`quickshell/`)

- **`Bar.qml`** — Floating frosted-glass top bar with Niri workspace dots, active app icon, collapsible System Tray (with native right-click menus), 2-line stacked clock, music-only ghost Media Viewer with live `cava` audio visualizer behind the thumbnail/title, compact RAM-chip monitor icon, Theme/RGB button, compact horizontal battery icon, and Home gear button. The visualizer is scoped to the music player's own audio stream by `cava-music.py` (not the whole-system monitor).
- **`DropPanel.qml`** — Seamless curved dropdown wrapper connected flush to the bar with native Niri GPU glass blur, scale-from-origin animations, horizontal two-finger trackpad section swiping, and 550ms mouse-leave auto-close.
- **`HomePanel.qml`** — Toggled with a pure **`Super`** tap (`super-tap.py`): rounded wallpaper hero card with user/shell + power icons, Volume slider with expandable Output/Input/Per-App mixer, Brightness slider with conditional multi-monitor support, and expandable toggles for **Bluetooth**, **Tailscale VPN**, **Network**, **RGB**, **LocalSend**, and **Headphones** (TOZO NC20 controls, see below).
- **`MonitorPanel.qml`** — Circular CPU & GPU arc gauges with live temperatures, RAM/VRAM bars, NVMe disk bar + temp, smooth dual CPU/GPU history chart, and a 2nd-page **Task Manager** with process kill (`✕`).
- **`ThemeRgbPanel.qml`** — Dark-only curated presets (*Amethyst*, *Midnight*, *Glass*, *Tokyo*, *Mocha*), animated wallpaper picker, RGB sync toggle, interactive hue picker, exact hardware RGB modes (*Off*, *Static*, *Breath*, *Cycle*), and smooth sliders.
- **`MediaPanel.qml`** — Music-only MPRIS dropdown (Spotifast / ZapFast / Spotify — ignores browser videos) with album art, progress bar, and playback controls.
- **`BatteryPanel.qml`** — Laptop battery hero (level, rate, health), MSI-EC performance/fan/charge-limit controls, and a **TOZO NC20 exact-battery card** (real % per bud from the vendor protocol, not the coarse headset indicator).
- **`AiPanel.qml`** — AI usage/limits panel (concentric rings: session/5h inside, weekly/monthly outside, white pace tick), cost+tokens chart, per-provider breakdown; data from T3/provider caches via `ai-usage.py`.
- **`CalendarPopup.qml`** — One-section calendar (two-finger horizontal swipe or chevrons change month) with a vertical animated weather card on the right (real animated icons per condition, themed, low opacity behind text).
- **`ColorPicker.qml`** — Full-screen darkened overlay with a crisp circular `11×11` pixel-grid magnifying loupe, live `#HEX` preview, clipboard copy, and audio chime.
- **`Launcher.qml`** — Centered app launcher with fuzzy search and inline calculator (`=2+2`).
- **`Clipboard.qml`** — Cursor-anchored `cliphist` history with real image thumbnail previews.
- **`Notifications.qml` & `Osd.qml`** — Connected top-right notification stack and floating bottom-center OSD (Volume, Brightness, and live D-Bus Bluetooth connect/disconnect).
- **`theme-ctl.sh`** — Single source of truth that updates Quickshell, `hyprlock`, `ghostty` (live `SIGUSR2` reload), `btop` (`SIGUSR2`), `fastfetch`, `starship`, keyboard/mouse RGB, and syncs the theme to T3 Code, ZapFast, Ardia, and YapFast (hot-applied live via a `--theme-dev` folder + user-local desktop entry) simultaneously.

---

## Keybindings

| Shortcut | Action |
|---|---|
| `Super` (tap) | Toggle Home / Control Hub (`HomePanel`) |
| `Alt + Space` | App Launcher (+ inline calculator `=...`) |
| `Super + T` | Open Ghostty terminal |
| `Super + V` | Clipboard History at cursor (text + images) |
| `Super + Shift + S` | Instant drag-and-release region screenshot + shutter sound |
| `Print` | Fullscreen screenshot + shutter sound |
| `Super + Shift + A` | Pixel-grid Color Picker + copy `#HEX` + chime |
| `Super + Shift + T` | Screen OCR (`tesseract` eng+spa) + copy text + chime |
| `Super + L` | Lock screen (`hyprlock` with current wallpaper) |
| `Ctrl + Alt + Delete` | Power / Session Menu |
| `Shift + Space` (hold) | Hex voice dictation (turns RGB off while speaking) |

---

## TOZO NC20 Headphones (`tozo-nc20.py`)

Real control of the buds over BLE GATT vendor protocol — no phone app needed.

- **Transport:** characteristic `B611` (write, no response) / `B612` (notify). Frame: `[group, cmd, len, payload..., checksum = sum(payload) & 0xFF]`. GET group `0x00`, SET group `0x10`. Unsupported commands answer payload `[0xFF]`.
- **Hard-won lessons:** the signal match (`AddMatch`) and `StartNotify` must live on the **same D-Bus connection** (otherwise notifications are silently dropped — this hid the protocol for days); match responses **by command id** (buds push spontaneous full-state dumps); wait **~1.2s after connecting** before trusting mode bits (firmware settles after its boot dump).
- **Usage:** `tozo-nc20.py` (full JSON map), `--battery` (fast, battery panel), `--state` (subset for Home), `--set mode normal|anc|transparency|wind|leisure`, `--set gaming|wear|ldac|adaptive on|off`, `--set eq_preset <name>`, `--fast` (skip verify re-reads). Uses the vendored pure-Python `dbus_fast` in `_vendor/` so system `python3` works.
- **Verified live on this unit** (apply → re-read from buds → restore): listening modes (Off/ANC/Transparency/Wind/Leisure, with matching derived `anc_mode` 0–4), wear detection, EQ presets (Senior EQ: 10 bands, freq/gain/Q), LDAC (applies but drops the LE link each flip — manual reconnect needed).
- **Quirks:** Gaming (low-latency) only applies with **both buds out of the case** (~2s delayed) and never in single-bud mode. Adaptive ANC applies erratically (can take >8s) — kept out of the panel. There is **no tone/beep command** in the protocol: GATT changes are silent (the audible prompt only comes from touch gestures). Case (CB group) commands answer `FF` — no smart-case data from the buds. Exact battery is per-bud (payload `[L, R]`; `0` = bud absent) and drifts ±1% across reconnects.
- **Home panel:** the Headphones drawer shows mode segmented pills, Gaming + Wear toggles, EQ preset dropdown, and read-only touch gestures. Battery % lives only in `BatteryPanel.qml`.

---

## Clip Queue (`scripts/clip-queue-rs/`)

Purely event-driven paste queue: consecutive copies (text or screenshots, in any mix) accumulate into a queue, then `Ctrl+V` `Ctrl+V` `Ctrl+V` pastes them in order. Single Rust daemon (`wayland-client` + `wlr-data-control`, ~3–5 MB RSS, 0% CPU idle): watches selection events directly with exact private-MIME self-recognition, uses non-blocking pipe I/O for multi-MB screenshots, stores payloads on disk to keep idle heap usage near zero, ignores background clipboard managers (`cliphist`), and starts a fresh burst after a 15s idle gap. The Clipboard panel shows a "ráfaga ×N" badge and masks secret-looking previews (tokens/keys) as `abcd••••••••••`.

## Repository Layout

```text
PC/
├── quickshell/     # Modular QML shell, theme-ctl.sh, cava-bar.conf
├── niri/           # Niri compositor config (blur, keybinds, rules)
├── hypr/           # hyprlock configuration
├── ghostty/        # Ghostty terminal configs
├── btop/           # btop configuration
├── fastfetch/      # Fastfetch CachyOS ASCII config
├── starship.toml   # Theme-synced Starship prompt
├── scripts/        # Screenshot, Color Picker, OCR, Super-tap, Hex PTT, Ardia updater, trackpad-edge (edge gestures)
└── systemd-user/   # User services (quickshell, awww, cliphist, super-tap, hex-ptt, rgb)
```
