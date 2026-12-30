#!/usr/bin/env python3
"""Scoped CAVA for the Quickshell bar: visualizes ONLY the music stream
resolved by music-ctl (Spotify Web in Ardia 2 + allowlisted music players;
never YouTube/other browser videos, mpv, or vlc).

Loop: ask music-ctl for active playing music + PipeWire sink-input node ->
run cava with source=<that node>. If the stream changes or stops, kill cava
and re-resolve.
--dry-run: resolve once, print player/node, exit.
"""
import json
import os
import signal
import subprocess
import sys
import time

HOME = os.path.expanduser("~")
TEMPLATE = os.path.join(HOME, ".config/quickshell/cava-bar.conf")
MUSIC_CTL = os.path.join(HOME, ".local/bin/music-ctl")
GEN_CONF = "/tmp/qs-cava-music.conf"


def log(*a):
    print("[cava-music]", *a, file=sys.stderr, flush=True)


def resolve_target():
    try:
        out = subprocess.run(
            [MUSIC_CTL, "status"],
            capture_output=True,
            text=True,
            timeout=2.0,
            check=False,
        ).stdout.strip()
        if not out:
            return None, None
        st = json.loads(out)
        if not st.get("active") or not st.get("playing"):
            return None, None
        player = st.get("source") or st.get("identity") or "music"
        node = subprocess.run(
            [MUSIC_CTL, "pipewire-node"],
            capture_output=True,
            text=True,
            timeout=2.0,
            check=False,
        ).stdout.strip() or None
        return player, node
    except Exception:
        return None, None


def write_conf(source):
    with open(TEMPLATE) as f:
        lines = f.readlines()
    out = []
    for ln in lines:
        if ln.strip().startswith("source"):
            out.append(f"source = {source}\n")
        else:
            out.append(ln)
    with open(GEN_CONF, "w") as f:
        f.writelines(out)
    return GEN_CONF


def main():
    dry = "--dry-run" in sys.argv
    child = None
    current = None  # (player, node)

    def stop_child():
        nonlocal child
        if child and child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=2)
            except subprocess.TimeoutExpired:
                child.kill()
        child = None

    def on_term(*_a):
        stop_child()
        sys.exit(0)

    signal.signal(signal.SIGTERM, on_term)
    signal.signal(signal.SIGINT, on_term)

    while True:
        player, node = resolve_target()
        want = (player, node) if player else None
        if dry:
            print(json.dumps({"player": player, "node": node}))
            return
        if want is None:
            stop_child()
            current = None
            time.sleep(1.0)
            continue
        if want != current:
            stop_child()
            conf = write_conf(node or "auto")
            log(f"player={player} source={node or 'auto (fallback)'}")
            child = subprocess.Popen(["cava", "-p", conf])
            current = want
        if child is None or child.poll() is not None:
            current = None
            time.sleep(0.5)
            continue
        time.sleep(1.0)


if __name__ == "__main__":
    main()
