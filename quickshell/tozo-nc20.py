#!/usr/bin/env python3
"""TOZO NC20 real info over BLE GATT via BlueZ D-Bus (vendored dbus-fast).

Protocol (from the official TOZO app, BleManagerImpl + DataEncoderImpl):
  write  feature 0000b611 (write-without-response), notify 0000b612
  frame  [cmdGroup, cmdId, payloadLen, payload..., checksum=sum(payload)&0xFF]
  GET = group 0x00, SET = group 0x10, CB (charging case) = group 0x01 (smart cases only)
  unsupported command -> response payload [0xFF]

Usage:
  tozo-nc20.py              full JSON report (battery, states, buttons, EQ, firmware)
  tozo-nc20.py --battery    battery JSON only (for the Quickshell battery panel)
  tozo-nc20.py --set gaming|anc|wear|ldac|adaptive on|off
  tozo-nc20.py --set mode normal|anc|transparency|wind|leisure
  tozo-nc20.py --set eq_preset <name>
Emits one JSON object on stdout. Read-only by default.
"""
import asyncio
import fcntl
import json
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "_vendor"))

from dbus_fast import BusType, Message, MessageType, Variant  # noqa: E402
from dbus_fast.aio import MessageBus  # noqa: E402

MAC = "94:4B:F8:82:9C:03"
DEV_TOKEN = MAC.replace(":", "_").lower()
WRITE_UUID = "0000b611-0000-1000-8000-00805f9b34fb"
NOTIFY_UUID = "0000b612-0000-1000-8000-00805f9b34fb"
IFACE = "org.bluez.GattCharacteristic1"

# cmdId -> (json key, kind)  kind: onoff | raw | special
GETS = {
    1: ("firmware", "raw"),
    2: ("battery", "special"),
    3: ("button_config", "special"),
    4: ("anc_onoff", "onoff"),
    5: ("ht_onoff", "onoff"),
    6: ("gaming_onoff", "onoff"),
    7: ("wind_noise_onoff", "onoff"),
    8: ("leisure_onoff", "onoff"),
    11: ("eq10", "raw"),
    14: ("custom_anc_onoff", "onoff"),
    15: ("custom_anc_level", "raw"),
    17: ("adaptive_onoff", "onoff"),
    18: ("bootup_anc_mode", "raw"),
    19: ("sound_effect_mode", "raw"),
    22: ("wear_detection", "onoff"),
    24: ("senior_eq", "special"),
    37: ("one_to_two", "onoff"),
    38: ("lr_balance", "raw"),
    41: ("ldac_onoff", "onoff"),
    48: ("anc_mode", "raw"),
    49: ("conn_status", "special"),
}
SETS = {  # key -> cmdId in SET group (0x10)
    "gaming": 6,
    "anc": 4,
    "wear": 22,
    "ldac": 41,
    "adaptive": 17,
}
MODE_BITS = {  # mode -> {cmdId: on/off} for anc(4), ht/transparency(5), wind(7), leisure(8)
    "normal": {4: 0, 5: 0, 7: 0, 8: 0},
    "anc": {4: 1, 5: 0, 7: 0, 8: 0},
    "transparency": {4: 0, 5: 1, 7: 0, 8: 0},
    "wind": {4: 0, 5: 0, 7: 1, 8: 0},
    "leisure": {4: 0, 5: 0, 7: 0, 8: 1},
}
# Senior EQ presets: gains in dB per band (DeviceValueContainer in the TOZO app).
EQ_FREQS = [20, 50, 100, 200, 400, 800, 1600, 3200, 6400, 12800]
EQ_Q10 = [5, 6, 7, 8, 10, 12, 14, 16, 18, 20]  # Q x10
EQ_PRESETS = {
    "flat": ("Flat", [0.0] * 10),
    "bass_boost": ("Bass Boost", [2.0, 2.0, 2.0, 2.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0]),
    "bass": ("Bass", [-2.0, -2.0, -2.0, -1.0, -1.0, 0.0, 0.0, 0.0, 0.0, 0.0]),
    "classical": ("Classical", [2.0, 1.5, 1.5, 1.5, -2.0, -2.0, 0.0, 2.0, 3.0, 3.0]),
    "dance": ("Dance", [1.0, 1.0, 1.0, -2.0, -1.0, 1.0, 2.0, 2.0, 1.0, -3.0]),
    "jazz": ("Jazz", [1.0, 1.0, 2.0, 2.0, -2.0, -2.0, 0.0, 2.0, 3.0, 3.0]),
    "vocal": ("Vocal", [-2.0, -2.0, -2.0, -2.0, 1.0, 1.0, 1.0, 1.0, 0.0, -3.0]),
    "treble": ("Treble", [-1.5, -1.5, -1.5, -1.0, -1.0, -1.0, 1.0, 2.0, 3.0, 4.0]),
    "rock": ("Rock", [1.5, 1.5, 1.5, 2.0, 2.0, 2.0, -1.0, -1.0, -2.0, 2.0]),
    "pop": ("Pop", [-1.0, -1.0, 1.0, 3.0, 3.0, 1.0, 0.0, -1.0, -1.0, -3.0]),
    "latin": ("Latin", [0.0, 0.0, 0.0, 0.0, -1.7, -1.7, -1.7, 0.0, 2.5, 4.2]),
    # The user's current custom curve found on the device (800 Hz dip).
    "custom_dip": ("Custom 800Hz −5", [0.0, 0.0, 0.0, 0.0, 0.0, -5.0, 0.0, 0.0, 0.0, 0.0]),
}


def senior_eq_payload(gains_db):
    """App compileArray(): [save=1] + per band [freq LE16][gain int8 x10][Q x10]."""
    out = bytearray([1])
    for freq, gain, q10 in zip(EQ_FREQS, gains_db, EQ_Q10):
        out += int(freq).to_bytes(2, "little")
        out.append(max(-128, min(127, round(gain * 10))) & 0xFF)
        out.append(q10 & 0xFF)
    return bytes(out)


def match_eq_preset(bands):
    """Return preset key whose gains match the device bands, else 'custom'."""
    gains = [b["gain_db"] for b in bands]
    for key, (_label, preset) in EQ_PRESETS.items():
        if all(abs(a - b) < 0.051 for a, b in zip(gains, preset)):
            return key
    return "custom"
TOUCH_VALUE = {
    0: "DISABLE", 1: "PLAY/PAUSE", 2: "FORWARD", 3: "BACKWARD", 4: "WAKE_ASSISTANT",
    5: "VOLUME_UP", 6: "VOLUME_DOWN", 7: "GAMING_MODE", 8: "ANC", 9: "TRANSPARENCY",
    10: "ANC_OFF", 11: "TOZO_AI", 12: "BRAGI_AI",
}
TOUCH_SLOTS = ["single_click", "double_click", "triple_click", "long_press"]
CONN_STATE = {0: "disconnected", 3: "connected"}  # new-protocol codes; other nonzero = in_box


def frame(group, cmd_id, payload=()):
    payload = bytes(payload)
    return bytes([group, cmd_id, len(payload)]) + payload + bytes([sum(payload) & 0xFF])


def parse_response(raw):
    """Return payload bytes if frame structure + checksum are valid, else None."""
    raw = bytes(raw)
    if len(raw) < 4:
        return None
    ln = raw[2]
    if len(raw) != ln + 4:
        return None
    payload = raw[3:3 + ln]
    if (sum(payload) & 0xFF) != raw[3 + ln]:
        return None
    return payload


class Tozo:
    def __init__(self):
        self.bus = None
        self.write_path = None
        self.notify_path = None
        self.queue = asyncio.Queue()

    def _on_msg(self, msg):
        if msg.member != "PropertiesChanged":
            return
        try:
            _iface, changed, _inv = msg.body
            if "Value" in changed:
                self.queue.put_nowait(bytes(changed["Value"].value))
        except Exception:
            pass

    async def _call(self, path, method, *args, sig="", iface=IFACE):
        args = tuple(bytes(a) if isinstance(a, list) else a for a in args)
        reply = await self.bus.call(Message(
            destination="org.bluez", path=path, interface=iface, member=method,
            signature=sig, body=list(args)))
        if reply.message_type == MessageType.ERROR:
            raise RuntimeError(f"{method} {path}: {reply.error_name} {reply.body}")
        return reply

    async def connect(self, settle_s=1.2):
        self.bus = MessageBus(bus_type=BusType.SYSTEM)
        await self.bus.connect()
        dev_fallback = "/org/bluez/hci0/" + ("dev_" + MAC.replace(":", "_"))

        async def _discover():
            dp = None
            self.write_path = self.notify_path = None
            le_up = None
            managed = (await self._call("/", "GetManagedObjects", iface="org.freedesktop.DBus.ObjectManager")).body[0]
            for path, ifaces in managed.items():
                if DEV_TOKEN in path.lower():
                    if "org.bluez.Device1" in ifaces:
                        dp = path
                        le = ifaces.get("org.bluez.Bearer.LE1")
                        if le and "Connected" in le and hasattr(le["Connected"], "value"):
                            le_up = bool(le["Connected"].value)
                    gatt = ifaces.get(IFACE, {})
                    uuid_variant = gatt.get("UUID")
                    uuid = uuid_variant.value.lower() if uuid_variant is not None and hasattr(uuid_variant, "value") else ""
                    if uuid == WRITE_UUID:
                        self.write_path = path
                    elif uuid == NOTIFY_UUID:
                        self.notify_path = path
            return dp, le_up

        # Only call Device1.Connect when the LE bearer is actually down or GATT
        # paths are missing; unconditional Connect() triggers BlueZ policy
        # reconnect_timeout loops on an already-connected headset.
        dev_path, le_up = await _discover()
        connect_called = False
        if not (self.write_path and self.notify_path) or le_up is False:
            connect_called = True
            try:
                await self._call(dev_path or dev_fallback, "Connect", iface="org.bluez.Device1")
            except Exception:
                pass
            for _attempt in range(6):
                dev_path, le_up = await _discover()
                if self.write_path and self.notify_path:
                    break
                await asyncio.sleep(0.8)
        if not self.write_path or not self.notify_path:
            raise RuntimeError("NC20 GATT characteristics not found (device not connected?)")
        # Signal match + notify MUST live on this same connection.
        p = dev_path or dev_fallback
        rule = f"type='signal',sender='org.bluez',path_namespace='{p}'"
        await self.bus.call(Message(
            destination="org.freedesktop.DBus", path="/org/freedesktop/DBus",
            interface="org.freedesktop.DBus", member="AddMatch", signature="s", body=[rule]))
        self.bus.add_message_handler(self._on_msg)
        for _attempt in range(5):
            try:
                await self._call(self.notify_path, "StartNotify")
                break
            except Exception:
                if not connect_called:
                    connect_called = True
                    try:
                        await self._call(p, "Connect", iface="org.bluez.Device1")
                    except Exception:
                        pass
                if _attempt == 4:
                    raise
                await asyncio.sleep(0.8)
        # The buds push a full-state dump + settle internal state for ~1s after
        # a fresh GATT connection; GETs issued immediately can return stale
        # bits (e.g. anc_onoff=0 while anc_mode already reports ANC).
        # Battery reads are not affected by the stale window, so --battery
        # passes a shorter settle to stay fast.
        await asyncio.sleep(settle_s)

    async def transact(self, group, cmd_id, payload=(), wait=2.5):
        """Write frame and wait for the response *with matching cmd id*.

        The buds spontaneously push full state dumps ({0,x} for many commands)
        and change-notifications ({32,x}); matching by cmd id prevents a dump
        frame from being misattributed to the command we just sent.
        """
        while not self.queue.empty():
            self.queue.get_nowait()
        await self._call(self.write_path, "WriteValue", frame(group, cmd_id, payload),
                         {"type": Variant("s", "command")}, sig="aya{sv}")
        loop = asyncio.get_running_loop()
        deadline = loop.time() + wait
        while True:
            remaining = deadline - loop.time()
            if remaining <= 0:
                return None
            try:
                raw = await asyncio.wait_for(self.queue.get(), timeout=remaining)
            except asyncio.TimeoutError:
                return None
            if len(raw) >= 2 and raw[0] == group and raw[1] == cmd_id:
                parsed = parse_response(raw)
                if parsed is not None:
                    return parsed
            # duplicate / dump / push frame for another command: keep waiting

    async def close(self):
        try:
            await self._call(self.notify_path, "StopNotify")
        except Exception:
            pass
        try:
            self.bus.disconnect()
        except Exception:
            pass


STATE_GETS = {  # subset the Quickshell panels actually need (fast refresh)
    2: ("battery", "special"), 3: ("button_config", "special"),
    4: ("anc_onoff", "onoff"), 5: ("ht_onoff", "onoff"),
    6: ("gaming_onoff", "onoff"),
    7: ("wind_noise_onoff", "onoff"), 8: ("leisure_onoff", "onoff"),
    22: ("wear_detection", "onoff"), 24: ("senior_eq", "special"),
    48: ("anc_mode", "raw"), 49: ("conn_status", "special"),
}
BATTERY_GETS = {2: ("battery", "special"), 49: ("conn_status", "special")}


async def read_all(t, gets=None):
    gets = gets or GETS
    out = {"device": "TOZO NC20", "mac": MAC, "states": {}, "unsupported": []}
    for cmd_id, (key, kind) in gets.items():
        payload = await t.transact(0x00, cmd_id)
        if payload is None:
            out["unsupported"].append(key)
            continue
        if len(payload) == 1 and payload[0] == 0xFF:
            out["unsupported"].append(key)
            continue
        if key == "battery":
            if len(payload) == 1:
                out["battery"] = {"single": payload[0], "payload": list(payload)}
            elif len(payload) == 2:
                out["battery"] = {"left": payload[0], "right": payload[1], "payload": list(payload)}
            else:
                out["battery"] = {"payload": list(payload)}
        elif key == "conn_status":
            if len(payload) == 2:
                out["conn_status"] = {
                    "left_raw": payload[0], "right_raw": payload[1],
                    "left": CONN_STATE.get(payload[0], "in_box"),
                    "right": CONN_STATE.get(payload[1], "in_box"),
                }
            else:
                out["conn_status"] = {"payload": list(payload)}
        elif key == "button_config":
            def side(b):
                return {slot: TOUCH_VALUE.get(b[i], f"?{b[i]}") for i, slot in enumerate(TOUCH_SLOTS) if i < len(b)}
            cfg = {"payload": list(payload)}
            if len(payload) >= 10:
                cfg["left"] = side(payload[0:5])
                cfg["right"] = side(payload[5:10])
            elif len(payload) >= 5:
                cfg["left"] = side(payload[0:5])
            out["button_config"] = cfg
        elif key == "senior_eq":
            # Per band: [freq LE16][gain int8/10 dB][Q x10] (DeviceDataEncoder.parseSeniorEqGain)
            bands = []
            for i in range(0, len(payload) - 3, 4):
                gain_raw = payload[i + 2] - 256 if payload[i + 2] > 127 else payload[i + 2]
                bands.append({
                    "freq_hz": payload[i] | (payload[i + 1] << 8),
                    "gain_db": gain_raw / 10,
                    "q": payload[i + 3] / 10,
                })
            out["senior_eq"] = {"bands": bands, "payload_hex": payload.hex(' '), "preset": match_eq_preset(bands)}
        elif key == "firmware":
            fw = {"payload": list(payload), "payload_hex": payload.hex(' ')}
            if len(payload) == 6:
                fw["left_parsed"] = f"{payload[0]}.{payload[1]}.{payload[2]}"
                fw["right_parsed"] = f"{payload[3]}.{payload[4]}.{payload[5]}"
            out["firmware"] = fw
        elif key == "eq10":
            out["eq10"] = {"gains": list(payload[:10]), "q": list(payload[10:20]), "payload_hex": payload.hex(' ')}
        elif kind == "onoff":
            out["states"][key] = bool(payload[0]) if payload else None
        else:
            out["states"][key] = list(payload)
    # Cross-reference battery with conn status for a clean display value.
    bat = out.get("battery", {})
    conn = out.get("conn_status", {})
    if "left" in bat and "right" in bat:
        bat["left_connected"] = conn.get("left") == "connected"
        bat["right_connected"] = conn.get("right") == "connected"
    return out


GET_BY_KEY = {"gaming": 6, "anc": 4, "wear": 22, "ldac": 41, "adaptive": 17}


async def main():
    args = sys.argv[1:]
    fast = "--fast" in args  # skip verify re-reads (panel re-reads itself)
    args = [a for a in args if a != "--fast"]
    # Serialize GATT sessions: a --state from Home overlapping a --battery
    # from the Battery panel makes the buds drop one side's responses.
    # Wait up to ~12s for the lock, then proceed unlocked (better than never).
    lock_f = open("/tmp/tozo-nc20.lock", "w")
    for _attempt in range(60):
        try:
            fcntl.flock(lock_f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except OSError:
            await asyncio.sleep(0.2)
    t = Tozo()
    await t.connect(settle_s=0.4 if args[:1] == ["--battery"] else 1.2)
    try:
        if args[:1] == ["--set"] and len(args) == 3 and args[1] == "mode" and args[2] in MODE_BITS:
            bits = MODE_BITS[args[2]]
            acks = {}
            for cmd_id in sorted(bits, key=lambda c: bits[c]):  # offs first, target on last
                acks[cmd_id] = await t.transact(0x10, cmd_id, [bits[cmd_id]])
            verified = {}
            if not fast:
                for cmd_id in (4, 5, 7, 8):
                    p = await t.transact(0x00, cmd_id)
                    verified[cmd_id] = bool(p[0]) if p else None
            print(json.dumps({"set": "mode", "value": args[2],
                              "acks": {str(k): (list(v) if v is not None else None) for k, v in acks.items()},
                              "verified_bits": verified}))
            return
        if args[:1] == ["--set"] and len(args) == 3 and args[1] == "eq_preset" and args[2] in EQ_PRESETS:
            _label, gains = EQ_PRESETS[args[2]]
            ack = await t.transact(0x10, 24, senior_eq_payload(gains))
            after_gains, ok = None, None
            if not fast:
                after = await t.transact(0x00, 24)
                if after and len(after) == 40:
                    after_gains = [((after[i + 2] - 256) if after[i + 2] > 127 else after[i + 2]) / 10
                                   for i in range(0, 40, 4)]
                ok = after_gains is not None and all(abs(a - b) < 0.051 for a, b in zip(after_gains, gains))
            print(json.dumps({"set": "eq_preset", "value": args[2],
                              "ack_payload": list(ack) if ack is not None else None,
                              "verified_gains": after_gains, "verified": ok}))
            return
        if args[:1] == ["--set"] and len(args) == 3 and args[1] in SETS:
            key, val = args[1], 1 if args[2] == "on" else 0
            resp = await t.transact(0x10, SETS[key], [val])
            after = None if fast else await t.transact(0x00, GET_BY_KEY[key])
            print(json.dumps({"set": key, "value": bool(val),
                              "ack_payload": list(resp) if resp is not None else None,
                              "verified": (bool(after[0]) if after else None)}))
            return
        if args[:1] == ["--state"]:
            info = await read_all(t, STATE_GETS)
            print(json.dumps(info))
            return
        if args[:1] == ["--battery"]:
            info = await read_all(t, BATTERY_GETS)
            if not info.get("battery"):  # dump window right after (re)connect
                await asyncio.sleep(1.2)
                info = await read_all(t, BATTERY_GETS)
            print(json.dumps({"battery": info.get("battery"), "conn_status": info.get("conn_status")}))
            return
        info = await read_all(t)
        if "--compact" in args:
            print(json.dumps(info))
        else:
            print(json.dumps(info, indent=1))
    finally:
        await t.close()


if __name__ == "__main__":
    asyncio.run(main())
