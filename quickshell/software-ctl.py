#!/usr/bin/env python3
"""Software Manager backend for the Quickshell panel.

Subcommands:
  status [--fast]        JSON snapshot of curated installed apps (+ available updates)
  update <id|all>        pacman/paru update, streamed to stdout
  switch-channel <id> <stable|nightly>
  launch <id>
"""
import argparse
import fcntl
import hashlib
import json
import os
import platform
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

HOME = Path.home()

# Curated apps, shown in this order. Only installed apps are reported.
# channelPkgs maps channel -> package explicitly (never positional).
APPS = [
    {
        "id": "ardia",
        "name": "Ardia Browser",
        "pkgs": ["ardia-bin"],
        "launchCmd": "ardia",
        "iconNames": ["ardia"],
        "availableChannels": ["stable", "nightly"],
        "fallbackGlyph": "\U000F05DF",  # browser
    },
    {
        "id": "t3code",
        "name": "T3 Code",
        "pkgs": ["t3code-nightly-bin", "t3code-bin"],
        "channelPkgs": {"stable": "t3code-bin", "nightly": "t3code-nightly-bin"},
        "launchCmd": str(HOME / ".local/bin/t3code"),
        "iconNames": ["t3code-nightly", "t3code"],
        "availableChannels": ["stable", "nightly"],
        "fallbackGlyph": "\U000F0130",  # code-braces
    },
    {
        "id": "opencode",
        "name": "OpenCode",
        "pkgs": ["opencode-desktop"],
        "updatePkgs": ["opencode-desktop", "opencode"],
        "launchCmd": "opencode-desktop",
        "iconNames": ["ai.opencode.desktop", "opencode"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F0618",  # terminal
    },
    {
        "id": "spotifast",
        "name": "Spotifast",
        "pkgs": ["spotifast"],
        "launchCmd": "spotifast",
        "iconNames": ["spotifast"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F0147",  # spotify
    },
    {
        "id": "zapfast",
        "name": "ZapFast",
        "pkgs": ["zapfast"],
        "launchCmd": "zapfast",
        "iconNames": ["zapfast"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F0106",  # music-note-ish
    },
    {
        "id": "yapfast",
        "name": "Yapfast",
        "pkgs": ["yapfast-bin", "yapfast-nightly-bin"],
        "channelPkgs": {"stable": "yapfast-bin", "nightly": "yapfast-nightly-bin"},
        "launchCmd": "yapfast",
        "iconNames": ["io.github.yapfast.Yapfast", "yapfast"],
        "availableChannels": ["stable", "nightly"],
        "fallbackGlyph": "\U000F036F",  # message
    },
    {
        "id": "nuvio",
        "name": "Nuvio",
        "pkgs": ["nuvio-desktop-bin"],
        "launchCmd": "/opt/nuvio/bin/Nuvio",
        "iconNames": ["nuvio", "/opt/nuvio/lib/Nuvio.png"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F00B6",  # play
    },
    {
        "id": "ghostty",
        "name": "Ghostty",
        "pkgs": ["ghostty"],
        "launchCmd": "ghostty",
        "iconNames": ["com.mitchellh.ghostty", "ghostty"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F0618",  # terminal
    },
    {
        "id": "obsidian",
        "name": "Obsidian",
        "pkgs": ["obsidian"],
        "launchCmd": "obsidian",
        "iconNames": ["obsidian"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F0193",  # gem-ish
    },
    {
        "id": "vscode",
        "name": "VS Code",
        "pkgs": ["visual-studio-code-bin"],
        "launchCmd": "code",
        "iconNames": ["visual-studio-code", "code", "vscode", "com.microsoft.VSCode"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F04C5",  # vscode-ish
    },
    {
        "id": "onlyoffice",
        "name": "ONLYOFFICE",
        "pkgs": ["onlyoffice-bin"],
        "launchCmd": "onlyoffice-desktopeditors",
        "iconNames": ["onlyoffice-desktopeditors", "onlyoffice"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F0219",  # document-ish
    },
    {
        "id": "openscreen",
        "name": "Openscreen",
        "pkgs": ["openscreen"],
        "launchCmd": str(HOME / ".local/bin/openscreen"),
        "iconNames": ["openscreen"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F04A9",  # monitor-record-ish
    },
    {
        "id": "hex",
        "name": "Hex",
        "pkgs": ["hex-bin"],
        "launchCmd": "hex",
        "iconNames": ["anomaly.hex", "hex"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F0493",  # hexagon
    },
    {
        "id": "luciole",
        "name": "Luciole",
        "pkgs": ["luciole"],
        "launchCmd": "luciole",
        "iconNames": ["dev.noctalia.luciole", "luciole"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F04C4",  # firefly-ish
    },
    {
        "id": "haruna",
        "name": "Haruna",
        "pkgs": ["haruna"],
        "launchCmd": "haruna",
        "iconNames": ["haruna", "org.kde.haruna"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F057C",  # play
    },
    {
        "id": "papers",
        "name": "Papers",
        "pkgs": ["papers"],
        "launchCmd": "papers",
        "iconNames": ["org.gnome.Papers", "papers"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F022A",  # book-ish
    },
    {
        "id": "darkline",
        "name": "Darkline",
        "pkgs": ["darkline-bin", "darkline-git"],
        "launchCmd": "darkline-desktop",
        "iconNames": ["anomaly.darkline", "darkline"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F0226",  # file-pdf-box
    },
    {
        # Local pacman package built from Anomaly's signed Linux .deb
        # (no AUR/repo package exists); updates go through update_crypt().
        "id": "crypt",
        "name": "Crypt",
        "description": "Local-first email client (Anomaly)",
        "pkgs": ["crypt-bin"],
        "launchCmd": "crypt",
        "iconNames": ["ly.anoma.inbox", "/usr/share/crypt/web/icon.png"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F01EE",  # email
    },
    {
        "id": "epic",
        "name": "Epic Games",
        "pkgs": ["epic-games-launcher-bin"],
        "launchCmd": "EpicGamesLauncher",
        "iconNames": ["EpicGamesLauncher", "epic-games-launcher"],
        "availableChannels": [],
        "fallbackGlyph": "\U000F0298",  # gamepad
    },
    {
        "id": "niri",
        "name": "Niri",
        "description": "Scrollable-tiling Wayland compositor",
        "pkgs": ["niri", "niri-git"],
        "channelPkgs": {"stable": "niri", "git": "niri-git"},
        "launchCmd": "niri-session",
        "iconNames": [
            "niri",
            str(HOME / ".local/share/icons/hicolor/scalable/apps/niri.svg"),
        ],
        "availableChannels": ["stable", "git"],
        "fallbackGlyph": "\U000F04A9",  # monitor
    },
]

APPS_BY_ID = {a["id"]: a for a in APPS}

ICON_DIRS = [
    "/usr/share/icons/hicolor/256x256/apps",
    "/usr/share/icons/hicolor/128x128/apps",
    "/usr/share/icons/hicolor/512x512/apps",
    "/usr/share/icons/hicolor/64x64/apps",
    "/usr/share/icons/hicolor/48x48/apps",
    "/usr/share/icons/hicolor/scalable/apps",
    "/usr/share/pixmaps",
]

# Static repo labels for known repo packages (no pacman -Si on the status path).
STATIC_REPO = {
    "opencode-desktop": "cachyos-extra-v4",
    "opencode": "cachyos-extra-v4",
    "ghostty": "cachyos-extra-v4",
    "obsidian": "extra",
    "onlyoffice-bin": "cachyos",
    "luciole": "cachyos-extra-v4",
    "haruna": "cachyos-extra-v4",
    "papers": "cachyos-extra-v4",
    "epic-games-launcher-bin": "cachyos",
    "niri": "cachyos-extra-v4",
    "niri-git": "cachyos",
}

# Foreign (AUR) packages among the curated list. pacman -Qm takes ~300ms on
# this machine (it diffs the local db against every sync db), so the status
# path uses this static set instead and reserves pacman for real installs.
AUR_PKGS = {
    "t3code-nightly-bin",
    "t3code-bin",
    "yapfast-bin",
    "yapfast-nightly-bin",
    "nuvio-desktop-bin",
    "visual-studio-code-bin",
    "openscreen",
    "hex-bin",
    "darkline-bin",
    "darkline-git",
}


def run_capture(cmd, timeout=12):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        return r.returncode, r.stdout or ""
    except Exception:
        return 1, ""


# ---------------------------------------------------------------- status

def installed_map():
    code, out = run_capture(["pacman", "-Q"], timeout=10)
    m = {}
    if code == 0:
        for line in out.splitlines():
            parts = line.split()
            if len(parts) >= 2:
                m[parts[0]] = parts[1]
    return m


def local_installed(pkgs):
    """{name: version} for pkgs read straight from the local db
    (/var/lib/pacman/local/<name>-<version>/desc). Measured ~1ms, vs
    ~100ms wall for pacman -Q here. Returns None if the db is unreadable
    (callers fall back to pacman -Q). The digit check after "<pkg>-"
    prevents prefix false hits like ghostty matching
    ghostty-shell-integration."""
    root = "/var/lib/pacman/local"
    try:
        entries = os.listdir(root)
    except OSError:
        return None
    found = {}
    for pkg in pkgs:
        pref = pkg + "-"
        for entry in entries:
            if entry.startswith(pref):
                rest = entry[len(pref):]
                if not rest or not rest[0].isdigit():
                    continue
                version = rest
                try:
                    lines = Path(root, entry, "desc").read_text(errors="ignore").splitlines()
                except OSError:
                    lines = []
                for i, line in enumerate(lines):
                    if line == "%VERSION%" and i + 1 < len(lines):
                        version = lines[i + 1].strip()
                        break
                found[pkg] = version
                break
    return found


def repo_of(pkg):
    """Sync-db repository name for pkg, or None when it is not in repos.
    Used only by the update path (single package); never by status."""
    code, out = run_capture(["pacman", "-Si", pkg], timeout=10)
    if code != 0:
        return None
    for line in out.splitlines():
        if line.startswith("Repository"):
            return line.split(":", 1)[1].strip()
    return None


def ardia_channel():
    try:
        conf = Path("/etc/pacman.conf").read_text(errors="ignore")
    except OSError:
        return None
    if "[ardia-nightly]" in conf:
        return "nightly"
    if re.search(r"(?m)^\[ardia\]\s*$", conf):
        return "stable"
    return None


def static_source(pkg, app_id, channel):
    """Derive the display source without any pacman -Si/-Qm lookup."""
    if app_id == "ardia":
        return f"ardia-{channel}" if channel else "ardia"
    if app_id == "crypt":
        # Built locally from Anomaly's .deb (see update_crypt); never in
        # a repo or the AUR, so it cannot be labelled either.
        return "local"
    if pkg in ("spotifast", "zapfast"):
        return "plenty"
    if pkg in AUR_PKGS:
        return "AUR"
    return STATIC_REPO.get(pkg, "extra")


def resolve_icon(names):
    for name in names:
        if name.startswith("/") and os.path.isfile(name):
            return name
    for name in names:
        if "/" in name:
            continue
        for d in ICON_DIRS:
            for ext in (".png", ".svg"):
                p = os.path.join(d, name + ext)
                if os.path.isfile(p):
                    return p
    return None


def parse_updates(text):
    """'name old -> new' lines -> {name: new}."""
    out = {}
    for line in text.splitlines():
        parts = line.strip().split()
        if len(parts) >= 4 and parts[2] == "->":
            out[parts[0]] = parts[3]
        elif len(parts) >= 2 and parts[0] and not line.startswith(("::", " ")):
            # tolerate plain 'name new' style output
            out[parts[0]] = parts[-1]
    return out


def _which(name):
    for d in os.environ.get("PATH", "").split(":"):
        if d and os.path.isfile(os.path.join(d, name)) and os.access(os.path.join(d, name), os.X_OK):
            return True
    return False


def _repo_updates_fakeroot(timeout=20):
    """Sync pacman repo databases into a private temp dbpath via fakeroot
    (same mechanism as pacman-contrib's checkupdates) so repo updates like
    ardia-bin are detected even when /var/lib/pacman/sync is stale and
    checkupdates is not installed."""
    if not _which("fakeroot"):
        return None
    uid = os.getuid()
    db_dir = Path(tempfile.gettempdir()) / f"quickshell-checkupdates-{uid}"
    lock_path = Path(tempfile.gettempdir()) / f"quickshell-checkupdates-{uid}.lock"
    try:
        with open(lock_path, "w") as lf:
            fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
            sync_dir = db_dir / "sync"
            sync_dir.mkdir(parents=True, exist_ok=True)
            local_link = db_dir / "local"
            if not local_link.exists() and not local_link.is_symlink():
                os.symlink("/var/lib/pacman/local", local_link)
            lck = db_dir / "db.lck"
            if lck.exists():
                try:
                    lck.unlink()
                except OSError:
                    pass
            # Seed missing .db files from system sync dir to speed up initial sync.
            sys_sync = Path("/var/lib/pacman/sync")
            if sys_sync.is_dir():
                for src in sys_sync.glob("*.db"):
                    dst = sync_dir / src.name
                    if not dst.exists():
                        try:
                            shutil.copy2(src, dst)
                        except OSError:
                            pass
            rc, _ = run_capture(
                [
                    "fakeroot", "--", "pacman", "-Sy",
                    "--dbpath", str(db_dir),
                    "--logfile", "/dev/null",
                    "--disable-sandbox",
                ],
                timeout=timeout,
            )
            if rc != 0:
                return None
            _c, out = run_capture(
                ["pacman", "-Qu", "--dbpath", str(db_dir)],
                timeout=10,
            )
            return parse_updates(out)
    except OSError:
        return None


CRYPT_FEED_URL = "https://anoma.ly/release/crypt/desktop/stable.json"
DARKLINE_FEED_URL = "https://anoma.ly/release/darkline/desktop/stable.json"


def _version_newer(candidate, installed):
    """True when dotted numeric candidate > installed (ignores v prefix/pkgrel)."""
    def parse(v):
        base = (v or "").lstrip("v").split("-", 1)[0]
        parts = base.split(".")
        if not parts or not all(p.isdigit() for p in parts):
            return None
        return tuple(int(p) for p in parts)

    c, i = parse(candidate), parse(installed)
    if c is None or i is None:
        return False
    n = max(len(c), len(i))
    return c + (0,) * (n - len(c)) > i + (0,) * (n - len(i))


def _darkline_arch():
    """(release feed target key, Arch pkgarch) for this machine, or Nones."""
    m = platform.machine().lower()
    if m in ("x86_64", "amd64"):
        return "linux-x64", "x86_64"
    if m in ("aarch64", "arm64"):
        return "linux-arm64", "aarch64"
    return None, None


def _darkline_feed(timeout=10):
    """(stable version, linux-x64/arm64 target) from Anomaly's release feed,
    or (None, None) on any failure. The AUR darkline-bin package can lag
    upstream stable releases, so the feed is the update source of truth."""
    key, _arch = _darkline_arch()
    if not key:
        return None, None
    try:
        with urllib.request.urlopen(DARKLINE_FEED_URL, timeout=timeout) as r:
            feed = json.load(r)
    except Exception:
        return None, None
    if (
        feed.get("schema") != 1
        or feed.get("app") != "darkline"
        or feed.get("artifact") != "desktop"
        or feed.get("channel") != "stable"
    ):
        return None, None
    release = feed.get("release") or {}
    version = release.get("version") or ""
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        return None, None
    target = (release.get("targets") or {}).get(key) or {}
    if not re.fullmatch(
        r"/release/darkline/files/[0-9a-f]{64}/[A-Za-z0-9._-]+", target.get("url", "")
    ):
        return version, None
    return version, target


def _crypt_feed(timeout=10):
    """(stable version, linux-x64-deb target) from Anomaly's release feed,
    or (None, None) on any failure. The feed is the same one Crypt's own
    built-in updater polls; target carries url/size/sha256 of the .deb."""
    try:
        with urllib.request.urlopen(CRYPT_FEED_URL, timeout=timeout) as r:
            feed = json.load(r)
    except Exception:
        return None, None
    if feed.get("schema") != 1 or feed.get("app") != "crypt":
        return None, None
    release = feed.get("release") or {}
    version = release.get("version") or ""
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        return None, None
    target = (release.get("targets") or {}).get("linux-x64-deb") or {}
    if not re.fullmatch(
        r"/release/crypt/files/[0-9a-f]{64}/[A-Za-z0-9._-]+", target.get("url", "")
    ):
        return version, None
    return version, target


def collect_updates(fast, want_crypt=False, want_darkline=False):
    if fast:
        return {}, {}, None, None

    def _repo_updates():
        if _which("checkupdates"):
            _c, out = run_capture(["checkupdates"], timeout=20)
            return parse_updates(out)
        fresh = _repo_updates_fakeroot(timeout=20)
        if fresh is not None:
            return fresh
        _c, out = run_capture(["pacman", "-Qu"], timeout=12)
        return parse_updates(out)

    def _aur_updates():
        if not _which("paru"):
            return {}
        _c, out = run_capture(["paru", "-Qua"], timeout=20)
        return parse_updates(out)

    # Repo, AUR and Crypt-feed checks are independent waits: run in parallel.
    with ThreadPoolExecutor(max_workers=4) as ex:
        f_repo = ex.submit(_repo_updates)
        f_aur = ex.submit(_aur_updates)
        f_crypt = ex.submit(lambda: _crypt_feed(timeout=8)[0]) if want_crypt else None
        f_darkline = ex.submit(lambda: _darkline_feed(timeout=8)[0]) if want_darkline else None
        try:
            repo_updates = f_repo.result(timeout=25)
        except Exception:
            repo_updates = {}
        try:
            aur_updates = f_aur.result(timeout=25)
        except Exception:
            aur_updates = {}
        crypt_latest = None
        if f_crypt is not None:
            try:
                crypt_latest = f_crypt.result(timeout=12)
            except Exception:
                crypt_latest = None
        darkline_latest = None
        if f_darkline is not None:
            try:
                darkline_latest = f_darkline.result(timeout=12)
            except Exception:
                darkline_latest = None
    return repo_updates, aur_updates, crypt_latest, darkline_latest


def build_status(fast):
    wanted = []
    for spec in APPS:
        for cand in list(spec["pkgs"]) + list(spec.get("updatePkgs", [])):
            if cand not in wanted:
                wanted.append(cand)
    installed = local_installed(wanted)
    if installed is None:
        full = installed_map()
        installed = {p: full[p] for p in wanted if p in full}
    ardia_ch = ardia_channel()
    repo_updates, aur_updates, crypt_latest, darkline_latest = collect_updates(
        fast,
        want_crypt="crypt-bin" in installed,
        want_darkline="darkline-bin" in installed,
    )
    # paru -Qua also lists repo pkgs queued for the -Syu it implies; keep
    # repo detection authoritative there, AUR only for non-repo pkgs.
    apps = []
    for spec in APPS:
        pkg = next((p for p in spec["pkgs"] if p in installed), spec["pkgs"][0])
        version = installed.get(pkg, "")
        is_installed = pkg in installed
        if not is_installed:
            # Only installed apps are shown (no fake "No instalado" rows).
            # A mid-channel-switch app reappears on the next status once
            # its target package finishes installing.
            continue

        channel_pkgs = spec.get("channelPkgs") or {}
        if spec["id"] == "ardia":
            channel = ardia_ch
        elif channel_pkgs:
            channel = next(
                (ch for ch, ch_pkg in channel_pkgs.items() if ch_pkg == pkg),
                None,
            )
        else:
            channel = None
        source = static_source(pkg, spec["id"], channel)

        candidates = list(spec["pkgs"])
        for extra in spec.get("updatePkgs", []):
            if extra not in candidates:
                candidates.append(extra)

        latest = None
        upd_source = None
        for cand in candidates:
            if cand in repo_updates:
                latest, upd_source = repo_updates[cand], "repo"
                break
            if cand in aur_updates and source == "AUR":
                latest, upd_source = aur_updates[cand], "aur"
                break
        # OpenCode desktop tracks the CLI package too: surface its update.
        if latest is None and spec["id"] == "opencode":
            for cand in candidates:
                if cand in aur_updates:
                    latest, upd_source = aur_updates[cand], "aur"
                    break
        # The AUR darkline-bin package can lag upstream stable releases; use
        # Anomaly's feed when it carries a newer version and rebuild the
        # local package from the release tarball on update.
        if (
            spec["id"] == "darkline"
            and pkg == "darkline-bin"
            and darkline_latest
            and _version_newer(darkline_latest, version)
            and (latest is None or _version_newer(darkline_latest, latest))
        ):
            latest, upd_source = darkline_latest, "local"
        # Crypt is a local .deb-built package; its latest stable version
        # comes from Anomaly's release feed, not pacman/paru. Compare
        # against the pkgver without pkgrel: the feed version has none
        # while the local db reports e.g. "0.2.2-1".
        if latest is None and spec["id"] == "crypt" and crypt_latest:
            installed_base = version.rsplit("-", 1)[0] if "-" in version else version
            if crypt_latest != installed_base:
                latest, upd_source = crypt_latest, "local"
        has_update = bool(latest and latest != version)

        apps.append({
            "id": spec["id"],
            "name": spec["name"],
            "description": spec.get("description", ""),
            "pkg": pkg,
            "installed": is_installed,
            "version": version,
            "latestVersion": latest if has_update else (latest if not fast else None),
            "hasUpdate": has_update,
            "source": source,
            "channel": channel,
            "availableChannels": list(spec["availableChannels"]),
            "iconPath": resolve_icon(spec["iconNames"]),
            "fallbackGlyph": spec["fallbackGlyph"],
            "launchCmd": spec["launchCmd"],
            "_updSource": upd_source if has_update else None,
        })

    repo_n = sum(1 for a in apps if a["hasUpdate"] and a["_updSource"] == "repo")
    aur_n = sum(1 for a in apps if a["hasUpdate"] and a["_updSource"] == "aur")
    local_n = sum(1 for a in apps if a["hasUpdate"] and a["_updSource"] == "local")
    for a in apps:
        a.pop("_updSource", None)
    return {
        "apps": apps,
        "totalUpdates": sum(1 for a in apps if a["hasUpdate"]),
        "repoUpdates": repo_n,
        "aurUpdates": aur_n,
        "localUpdates": local_n,
        "checkedAt": datetime.now(timezone.utc).isoformat(),
    }


# ---------------------------------------------------------------- actions

def run_stream(cmd, cwd=None):
    print("\n$ " + shlex.join(cmd), flush=True)
    try:
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             text=True, bufsize=1, cwd=cwd)
    except OSError as e:
        print(f"error: cannot run {cmd[0]}: {e}", flush=True)
        return 1
    assert p.stdout is not None
    for line in p.stdout:
        print(line, end="" if line.endswith("\n") else "\n", flush=True)
    return p.wait()


def is_repo_pkg(pkg):
    return repo_of(pkg) is not None


def resolve_pkg(spec):
    installed = installed_map()
    return next((p for p in spec["pkgs"] if p in installed), spec["pkgs"][0])


CRYPT_PKGBUILD = """pkgname=crypt-bin
pkgver=__VERSION__
pkgrel=1
pkgdesc="Crypt desktop email client (Anomaly)"
arch=('x86_64')
url="https://anoma.ly/crypt/"
license=('custom')
depends=('glibc' 'dbus' 'fontconfig' 'freetype2' 'harfbuzz' 'libxcb'
         'libxkbcommon' 'libxkbcommon-x11' 'openssl' 'sqlite' 'wayland'
         'xdg-utils')
optdepends=('vulkan-icd-loader: Vulkan rendering'
            'libglvnd: OpenGL rendering')
source=("Crypt-linux-x64.deb")
sha256sums=('__SHA256SUM__')
noextract=("Crypt-linux-x64.deb")

package() {
    local data
    data=$(bsdtar -tf "$startdir/Crypt-linux-x64.deb" | grep -E '^data\\.tar\\.' | head -n 1)
    bsdtar -xOf "$startdir/Crypt-linux-x64.deb" "$data" | bsdtar -xpf - -C "$pkgdir"
    ln -s inbox "$pkgdir/usr/bin/crypt"
}
"""


DARKLINE_PKGBUILD = r"""pkgname=darkline-bin
pkgver=__VERSION__
pkgrel=1
pkgdesc='Native PDF reader, editor, and CLI built in Rust'
arch=('__ARCH__')
url='https://github.com/anomalyco/darkline'
license=('MIT OR Apache-2.0')
depends=('glibc' 'libgcc' 'hicolor-icon-theme')
optdepends=('vulkan-icd-loader: GPU-accelerated PDF rendering'
            'vulkan-driver: Vulkan GPU driver for GPU-accelerated rendering'
            'wayland: Wayland display support'
            'libxkbcommon: keyboard input on Wayland and X11'
            'libxkbcommon-x11: keyboard input on X11'
            'fontconfig: system font discovery'
            'libx11: X11 display support'
            'libxcursor: X11 cursor themes'
            'xdg-desktop-portal: native file dialogs and printing')
provides=("darkline=${pkgver}")
conflicts=('darkline')
options=('!strip' '!debug')
source=('__ASSET__')
sha256sums=('__SHA256SUM__')

package() {
    install -Dm755 "${srcdir}/darkline" "${pkgdir}/usr/bin/darkline"
    install -Dm755 "${srcdir}/darkline-desktop" "${pkgdir}/usr/bin/darkline-desktop"
    install -dm755 "${pkgdir}/usr/share/icons"
    cp -r "${srcdir}/icons/hicolor" "${pkgdir}/usr/share/icons/"
    sed -e 's|@GENERIC@|PDF Reader|' -e 's|@COMMENT@|A fast PDF reader|' \
        "${srcdir}/anomaly.darkline.desktop" |
        install -Dm644 /dev/stdin "${pkgdir}/usr/share/applications/anomaly.darkline.desktop"
}
"""


def update_darkline():
    """Update Darkline (stable) from Anomaly's release feed.

    The AUR darkline-bin package can lag upstream, so download the official
    tarball, verify size/SHA-256 against the feed, rebuild it as a local
    darkline-bin package and install it over the current one with pacman.
    """
    version, target = _darkline_feed(timeout=15)
    if not version or not target:
        print("error: could not read the Darkline release feed (anoma.ly)", flush=True)
        return 1
    sha256 = target.get("sha256", "")
    size = target.get("size", 0)
    if not re.fullmatch(r"[0-9a-f]{64}", sha256) or not isinstance(size, int) or size <= 0:
        print("error: malformed Darkline feed target", flush=True)
        return 1
    feed_key, pkg_arch = _darkline_arch()
    if not feed_key or not pkg_arch:
        print(f"error: unsupported architecture for Darkline: {platform.machine()}", flush=True)
        return 1
    installed_ver = installed_map().get("darkline-bin", "")
    if not _version_newer(version, installed_ver):
        print(f"Darkline {version} is already the latest stable.", flush=True)
        return 0
    print(f"Updating Darkline ({installed_ver or '?'} -> {version})…", flush=True)
    tmp = Path(tempfile.mkdtemp(prefix="darkline-update-"))
    try:
        asset = f"darkline-{version}-{feed_key}.tar.gz"
        tarball = tmp / asset
        url = "https://anoma.ly" + target["url"]
        rc = run_stream(["curl", "-fSL", "--retry", "3", "-o", str(tarball), url])
        if rc != 0:
            return rc
        if tarball.stat().st_size != size:
            print(
                f"error: Darkline archive size mismatch ({tarball.stat().st_size} != {size})",
                flush=True,
            )
            return 1
        h = hashlib.sha256()
        with tarball.open("rb") as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                h.update(chunk)
        digest = h.hexdigest()
        if digest != sha256:
            print(f"error: Darkline archive SHA-256 mismatch ({digest} != {sha256})", flush=True)
            return 1
        pkgbuild = tmp / "PKGBUILD"
        pkgbuild.write_text(
            DARKLINE_PKGBUILD.replace("__VERSION__", version)
            .replace("__ARCH__", pkg_arch)
            .replace("__ASSET__", asset)
            .replace("__SHA256SUM__", sha256)
        )
        rc = run_stream(["makepkg", "-f", "--noconfirm"], cwd=str(tmp))
        if rc != 0:
            return rc
        built = sorted(tmp.glob(f"darkline-bin-{version}-1-*.pkg.tar.zst"))
        if not built:
            print("error: makepkg did not produce the darkline-bin package", flush=True)
            return 1
        return run_stream(["sudo", "-n", "pacman", "-U", "--noconfirm", str(built[0])])
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def update_crypt():
    """Update Crypt (stable) from Anomaly's signed release feed.

    Crypt ships no Arch package (no repo/AUR entry), so — like the original
    manual install — download the official linux-x64 .deb, verify it
    against the feed's size/SHA-256, rebuild it as a local pacman package
    with makepkg (bsdtar unpacks the .deb's data.tar.*, no dpkg-deb
    needed) and install it with pacman -U. Anomaly's own in-app updater
    never overwrites package-manager installs, so this is the update path.
    """
    version, target = _crypt_feed(timeout=15)
    if not version or not target:
        print("error: could not read the Crypt release feed (anoma.ly)", flush=True)
        return 1
    sha256 = target.get("sha256", "")
    size = target.get("size", 0)
    if not re.fullmatch(r"[0-9a-f]{64}", sha256) or not isinstance(size, int) or size <= 0:
        print("error: malformed Crypt feed target", flush=True)
        return 1
    installed_ver = installed_map().get("crypt-bin", "")
    installed_base = installed_ver.rsplit("-", 1)[0] if "-" in installed_ver else installed_ver
    if installed_base == version:
        print(f"Crypt {version} is already the latest stable.", flush=True)
        return 0
    print(f"Updating Crypt ({installed_ver or '?'} -> {version})…", flush=True)
    tmp = Path(tempfile.mkdtemp(prefix="crypt-update-"))
    try:
        deb = tmp / "Crypt-linux-x64.deb"
        url = "https://anoma.ly" + target["url"]
        rc = run_stream(["curl", "-fSL", "--retry", "3", "-o", str(deb), url])
        if rc != 0:
            return rc
        if deb.stat().st_size != size:
            print(f"error: Crypt .deb size mismatch ({deb.stat().st_size} != {size})", flush=True)
            return 1
        digest = hashlib.sha256(deb.read_bytes()).hexdigest()
        if digest != sha256:
            print(f"error: Crypt .deb SHA-256 mismatch ({digest} != {sha256})", flush=True)
            return 1
        pkgbuild = tmp / "PKGBUILD"
        pkgbuild.write_text(
            CRYPT_PKGBUILD.replace("__VERSION__", version).replace("__SHA256SUM__", sha256)
        )
        rc = run_stream(["makepkg", "-f", "--noconfirm"], cwd=str(tmp))
        if rc != 0:
            return rc
        built = sorted(tmp.glob(f"crypt-bin-{version}-1-*.pkg.tar.zst"))
        if not built:
            print("error: makepkg did not produce the crypt-bin package", flush=True)
            return 1
        return run_stream(["sudo", "-n", "pacman", "-U", "--noconfirm", str(built[0])])
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def cmd_update(target):
    if target == "all":
        print("Updating system and AUR (paru -Syu)…", flush=True)
        return run_stream(["paru", "-Syu", "--noconfirm", "--skipreview"])
    spec = APPS_BY_ID.get(target)
    if not spec:
        print(f"error: unknown app: {target}", flush=True)
        return 1
    if spec["id"] == "opencode":
        installed = installed_map()
        targets = [p for p in ("opencode-desktop", "opencode") if p in installed]
        if not targets:
            targets = ["opencode-desktop"]
        print(f"Updating {spec['name']} ({', '.join(targets)})…", flush=True)
        repo_targets = [p for p in targets if is_repo_pkg(p)]
        aur_targets = [p for p in targets if p not in repo_targets]
        if repo_targets:
            rc = run_stream(["sudo", "-n", "pacman", "-Sy", "--noconfirm"])
            if rc != 0:
                return rc
            rc = run_stream(["sudo", "-n", "pacman", "-S", "--noconfirm", *repo_targets])
            if rc != 0:
                return rc
        for one in aur_targets:
            rc = run_stream(["paru", "-S", "--noconfirm", "--skipreview", one])
            if rc != 0:
                return rc
        return 0
    if spec["id"] == "crypt":
        return update_crypt()
    if spec["id"] == "darkline":
        installed = installed_map()
        if "darkline-bin" in installed:
            feed_version, _target = _darkline_feed(timeout=15)
            if feed_version and _version_newer(feed_version, installed["darkline-bin"]):
                return update_darkline()
    pkg = resolve_pkg(spec)
    print(f"Updating {spec['name']} ({pkg})…", flush=True)
    if is_repo_pkg(pkg):
        rc = run_stream(["sudo", "-n", "pacman", "-Sy", "--noconfirm"])
        if rc != 0:
            return rc
        return run_stream(["sudo", "-n", "pacman", "-S", "--noconfirm", pkg])
    return run_stream(["paru", "-S", "--noconfirm", "--skipreview", pkg])


def switch_ardia(channel):
    conf_path = Path("/etc/pacman.conf")
    conf = conf_path.read_text(errors="ignore")
    prev_channel = ardia_channel()
    prev_version = installed_map().get("ardia-bin", "")
    if channel == "nightly":
        section = "[ardia-nightly]\nServer = https://ardia.dev/arch/nightly/$arch"
    else:
        section = "[ardia]\nServer = https://ardia.dev/arch/stable/$arch"
    pat = re.compile(
        r"\[ardia(?:-nightly)?\]\s*\nServer = https://ardia\.dev/arch/(?:stable|nightly)/\$arch"
    )
    if pat.search(conf):
        new_conf = pat.sub(section, conf, count=1)
    elif section.splitlines()[0] in conf:
        new_conf = conf
    else:
        print("error: Ardia repo block not found in /etc/pacman.conf", flush=True)
        return 1
    if new_conf != conf:
        tmp = None
        try:
            with tempfile.NamedTemporaryFile("w", delete=False, dir="/tmp") as f:
                f.write(new_conf)
                tmp = f.name
            try:
                os.chmod(tmp, 0o644)
            except OSError:
                pass
            # install -m 644 (not cp): the temp file is 0600 and must never
            # land on /etc/pacman.conf, or non-root pacman reads break.
            rc = run_stream(["sudo", "-n", "install", "-m", "644", tmp, "/etc/pacman.conf.new"])
            if rc != 0:
                return rc
            rc = run_stream(["sudo", "-n", "mv", "/etc/pacman.conf.new", "/etc/pacman.conf"])
            if rc != 0:
                return rc
            rc_chmod = run_stream(["sudo", "-n", "chmod", "644", "/etc/pacman.conf"])
            if rc_chmod != 0:
                print("warning: failed to chmod 644 /etc/pacman.conf", flush=True)
        finally:
            if tmp:
                try:
                    os.unlink(tmp)
                except OSError:
                    pass
        print(f"Ardia channel set to: {channel}", flush=True)
    else:
        print(f"Ardia is already on {channel}", flush=True)
    rc = run_stream(["sudo", "-n", "pacman", "-Sy", "--noconfirm"])
    if rc != 0:
        return rc
    rc = run_stream(["sudo", "-n", "pacman", "-S", "--noconfirm", "ardia-bin"])
    if rc != 0:
        return rc
    if prev_channel == "nightly" and channel == "stable":
        now_version = installed_map().get("ardia-bin", "")
        if prev_version and now_version == prev_version:
            print("Note: ardia-bin stayed on the newer nightly build; pacman will "
                  "switch once Stable catches up (avoids breaking your Chromium profile).",
                  flush=True)
    return 0


def switch_pkg_pair(spec, channel):
    channel_pkgs = spec.get("channelPkgs") or {}
    if channel not in channel_pkgs:
        print(f"error: {spec['id']} has no package for channel '{channel}'", flush=True)
        return 1
    target = channel_pkgs[channel]
    installed = installed_map()
    others = [p for ch, p in channel_pkgs.items() if ch != channel and p in installed]
    for other in others:
        print(f"Removing {other} (conflicts with {target})…", flush=True)
        rc = run_stream(["sudo", "-n", "pacman", "-R", "--noconfirm", other])
        if rc != 0:
            return rc
    print(f"Installing {target}…", flush=True)
    # --ask=4 flips alpm's conflict question (bit 1<<2) to "yes", so switching
    # between mutually conflicting channel packages never blocks on stdin.
    rc = run_stream([
        "paru", "-S", "--noconfirm", "--skipreview", "--ask=4", target,
    ])
    if rc != 0:
        return rc
    if spec["id"] == "t3code":
        launcher = HOME / ".local/bin/t3code"
        exec_target = "/usr/bin/t3code-nightly" if channel == "nightly" else "/usr/bin/t3code"
        try:
            text = launcher.read_text()
            new_text = re.sub(r"/usr/bin/t3code(?:-nightly)?", exec_target, text)
            if new_text != text:
                fd, tmp = tempfile.mkstemp(dir=str(launcher.parent), prefix=".t3code.")
                try:
                    with os.fdopen(fd, "w") as f:
                        f.write(new_text)
                    os.chmod(tmp, 0o755)
                    os.replace(tmp, launcher)
                except BaseException:
                    try:
                        os.unlink(tmp)
                    except OSError:
                        pass
                    raise
                print(f"Launcher updated -> {exec_target}", flush=True)
        except OSError as e:
            print(f"error: failed to update ~/.local/bin/t3code: {e}", flush=True)
            return 1
    return 0


def cmd_switch_channel(app_id, channel):
    spec = APPS_BY_ID.get(app_id)
    if not spec:
        print(f"error: unknown app: {app_id}", flush=True)
        return 1
    if channel not in spec["availableChannels"]:
        print(f"error: {app_id} does not support channel '{channel}'", flush=True)
        return 1
    print(f"Switching {spec['name']} to {channel}…", flush=True)
    if app_id == "ardia":
        return switch_ardia(channel)
    return switch_pkg_pair(spec, channel)


def cmd_launch(app_id):
    spec = APPS_BY_ID.get(app_id)
    if not spec:
        print(f"error: unknown app: {app_id}", flush=True)
        return 1
    argv = shlex.split(spec["launchCmd"])
    if not argv:
        return 1
    try:
        subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, start_new_session=True)
    except OSError as e:
        print(f"error: failed to launch {spec['name']}: {e}", flush=True)
        return 1
    print(f"Launching {spec['name']}…", flush=True)
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(prog="software-ctl")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_status = sub.add_parser("status")
    p_status.add_argument("--fast", action="store_true")

    p_update = sub.add_parser("update")
    p_update.add_argument("target")

    p_switch = sub.add_parser("switch-channel")
    p_switch.add_argument("app_id")
    p_switch.add_argument("channel")

    p_launch = sub.add_parser("launch")
    p_launch.add_argument("app_id")

    args = ap.parse_args(argv)
    if args.cmd == "status":
        print(json.dumps(build_status(args.fast)))
        return 0
    if args.cmd == "update":
        return cmd_update(args.target)
    if args.cmd == "switch-channel":
        return cmd_switch_channel(args.app_id, args.channel)
    if args.cmd == "launch":
        return cmd_launch(args.app_id)
    return 1


if __name__ == "__main__":
    sys.exit(main())
