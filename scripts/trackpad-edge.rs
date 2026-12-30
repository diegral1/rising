//! Touchpad Edge Controls Daemon (v3 — Rust, kernel-authoritative MT snapshots).
//!
//! Build:
//!   rustc -O -o ~/.local/bin/trackpad-edge ~/PC/scripts/trackpad-edge.rs
//! Test:
//!   rustc --test -o /tmp/trackpad-edge-test ~/PC/scripts/trackpad-edge.rs && /tmp/trackpad-edge-test
//!
//! Gestures (zone decided strictly by touch START position; safety locks gate EXECUTION):
//! - Right edge (X >= 87%): vertical slide -> volume +/- (wpctl) + Quickshell OSD
//! - Left edge  (X <= 13%): vertical slide -> brightness +/- (brightnessctl) + Quickshell OSD
//! - Top edge   (Y <= 16%): horizontal slide -> next/prev track (music-ctl: Spotify Web / allowlisted music only) + Quickshell OSD
//!                          double-tap -> play/pause, scoped ONLY to Spotify Web in Ardia 2 or
//!                          allowlisted music players (same scope as MusicState.qml / cava-music.py)
//!                          + Quickshell OSD; never generic browser videos (YouTube/etc.)
//! - Center: normal cursor use; sliding from center to any edge NEVER triggers a gesture.
//!
//! Why v3 cannot permanently wedge:
//! 1. Strongly typed Linux `struct input_event` with signed `i32` value (fixes v2's unsigned
//!    unpack bug where `ABS_MT_TRACKING_ID = -1` became `4294967295 >= 0` and broke every lift).
//! 2. Tracks active contacts by `tracking_id` across all MT slots, ignoring `MT_TOOL_PALM`
//!    and tainting multi-finger contacts so 2-finger scroll/pinch never fires edge gestures.
//! 3. Queries kernel ground-truth slot state directly via `EVIOCGMTSLOTS` + `EVIOCGABS`:
//!    - On startup
//!    - On `SYN_DROPPED` (code 3)
//!    - When `BTN_TOUCH` goes 0 while any slot still appears active
//!    - After >1.5s event silence while a touch is active (and hard force-end at >4.0s)
//!    - On suspend/resume (detected via `CLOCK_BOOTTIME - CLOCK_MONOTONIC` drift)
//! 4. Dynamic hotplug rescanning every 3s (and immediately on ENODEV/POLLHUP/POLLERR) for
//!    touchpad re-enumeration and USB/Bluetooth keyboards & mice.
//! 5. Dedicated background action worker thread with 2s per-command timeout and direct exec
//!    (no `bash -c`, no zombie processes, never blocks the evdev `poll()` loop).

use std::collections::{HashMap, HashSet};
use std::env;
use std::ffi::CString;
use std::fs;
use std::io::{self, Read, Write};
use std::mem::size_of;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, SyncSender, TrySendError};
use std::thread;
use std::time::{Duration, Instant};

// ============================================================================
// Constants (Linux evdev ABI + Gesture Tuning)
// ============================================================================

const EV_SYN: u16 = 0x00;
const EV_KEY: u16 = 0x01;
const EV_REL: u16 = 0x02;
const EV_ABS: u16 = 0x03;

const SYN_REPORT: u16 = 0;
const SYN_DROPPED: u16 = 3;

const REL_X: u16 = 0x00;
const REL_Y: u16 = 0x01;

const KEY_Q: u16 = 16;
const KEY_A: u16 = 30;
const KEY_SPACE: u16 = 57;

const BTN_LEFT: u16 = 0x110;
const BTN_TOOL_FINGER: u16 = 0x145;
const BTN_TOUCH: u16 = 0x14a;

const ABS_X: u16 = 0x00;
const ABS_Y: u16 = 0x01;
const ABS_MT_SLOT: u16 = 0x2f;
const ABS_MT_POSITION_X: u16 = 0x35;
const ABS_MT_POSITION_Y: u16 = 0x36;
const ABS_MT_TOOL_TYPE: u16 = 0x37;
const ABS_MT_TRACKING_ID: u16 = 0x39;

const MT_TOOL_PALM: i32 = 2;

const KBD_LOCK_SEC: f64 = 3.0;
const MOUSE_LOCK_SEC: f64 = 1.5;

const RIGHT_X: f64 = 0.87;
const LEFT_X: f64 = 0.13;
const TOP_Y: f64 = 0.16;

const EDGE_STEP: f64 = 0.045;
const TOP_SLIDE: f64 = 0.09;
const TOP_TAP_MAX_DIST: f64 = 0.08;
const TOP_TAP_MAX_DUR: f64 = 0.35;
const TOP_DOUBLE_TAP_WINDOW: f64 = 0.45;

const LONG_TOUCH_REANCHOR_SEC: f64 = 20.0;
const SILENCE_RESYNC_SEC: f64 = 1.5;
const SILENCE_FORCE_END_SEC: f64 = 4.0;
const DEV_RESCAN_SEC: f64 = 3.0;
const RESUME_DRIFT_SEC: f64 = 2.0;

static SHUTDOWN: AtomicBool = AtomicBool::new(false);

fn log_line(msg: &str) {
    let mut out = io::stdout().lock();
    let _ = writeln!(out, "{msg}");
    let _ = out.flush();
}

// ============================================================================
// Minimal Linux libc FFI (zero external crates)
// ============================================================================

mod sys {
    use std::ffi::c_void;

    pub const O_RDONLY: i32 = 0;
    pub const O_NONBLOCK: i32 = 0o4000;
    pub const O_CLOEXEC: i32 = 0o2000000;

    pub const POLLIN: i16 = 0x0001;
    pub const POLLERR: i16 = 0x0008;
    pub const POLLHUP: i16 = 0x0010;
    pub const POLLNVAL: i16 = 0x0020;

    pub const EAGAIN: i32 = 11;
    pub const EINTR: i32 = 4;

    pub const CLOCK_MONOTONIC: i32 = 1;
    pub const CLOCK_BOOTTIME: i32 = 7;

    pub const SIGINT: i32 = 2;
    pub const SIGTERM: i32 = 15;

    #[repr(C)]
    #[derive(Clone, Copy, Debug)]
    pub struct PollFd {
        pub fd: i32,
        pub events: i16,
        pub revents: i16,
    }

    #[repr(C)]
    #[derive(Clone, Copy, Debug, Default)]
    pub struct Timespec {
        pub tv_sec: i64,
        pub tv_nsec: i64,
    }

    unsafe extern "C" {
        pub fn open(pathname: *const i8, flags: i32, ...) -> i32;
        pub fn close(fd: i32) -> i32;
        pub fn read(fd: i32, buf: *mut c_void, count: usize) -> isize;
        pub fn ioctl(fd: i32, request: u64, ...) -> i32;
        pub fn poll(fds: *mut PollFd, nfds: u64, timeout: i32) -> i32;
        pub fn clock_gettime(clk_id: i32, tp: *mut Timespec) -> i32;
        pub fn signal(sig: i32, handler: extern "C" fn(i32)) -> usize;
        fn __errno_location() -> *mut i32;
    }

    pub fn last_errno() -> i32 {
        unsafe { *__errno_location() }
    }

    pub fn clock_secs(clk_id: i32) -> f64 {
        let mut ts = Timespec::default();
        let rc = unsafe { clock_gettime(clk_id, &mut ts) };
        if rc == 0 {
            ts.tv_sec as f64 + (ts.tv_nsec as f64) * 1e-9
        } else {
            0.0
        }
    }
}

extern "C" fn handle_signal(_sig: i32) {
    SHUTDOWN.store(true, Ordering::SeqCst);
}

// ============================================================================
// Evdev ABI, Kernel Queries, and Device Discovery
// ============================================================================

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct InputEvent {
    tv_sec: i64,
    tv_usec: i64,
    kind: u16,
    code: u16,
    value: i32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
struct InputAbsInfo {
    value: i32,
    minimum: i32,
    maximum: i32,
    fuzz: i32,
    flat: i32,
    resolution: i32,
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct Bounds {
    xmin: i32,
    xmax: i32,
    ymin: i32,
    ymax: i32,
}

impl Bounds {
    fn norm_x(&self, raw: i32) -> f64 {
        let span = (self.xmax - self.xmin).max(1) as f64;
        ((raw - self.xmin) as f64 / span).clamp(0.0, 1.0)
    }

    fn norm_y(&self, raw: i32) -> f64 {
        let span = (self.ymax - self.ymin).max(1) as f64;
        ((raw - self.ymin) as f64 / span).clamp(0.0, 1.0)
    }
}

fn eviocgabs(axis: u16) -> u64 {
    0x8018_4540u64 + (axis as u64)
}

fn eviocgmtslots(byte_len: usize) -> u64 {
    0x8000_450au64 | ((byte_len as u64) << 16)
}

fn eviocgbit(ev: u16, byte_len: usize) -> u64 {
    0x8000_4520u64 | ((ev as u64) & 0xff) | ((byte_len as u64) << 16)
}

fn eviocgname(byte_len: usize) -> u64 {
    0x8000_4506u64 | ((byte_len as u64) << 16)
}

fn open_nonblock(path: &Path) -> Option<i32> {
    let cpath = CString::new(path.as_os_str().as_bytes()).ok()?;
    let fd = unsafe { sys::open(cpath.as_ptr(), sys::O_RDONLY | sys::O_NONBLOCK | sys::O_CLOEXEC) };
    if fd >= 0 { Some(fd) } else { None }
}

fn get_abs_info(fd: i32, axis: u16) -> Option<InputAbsInfo> {
    let mut info = InputAbsInfo::default();
    let rc = unsafe { sys::ioctl(fd, eviocgabs(axis), &mut info as *mut InputAbsInfo) };
    if rc >= 0 { Some(info) } else { None }
}

fn get_mt_slots(fd: i32, code: u16, num_slots: usize) -> Option<Vec<i32>> {
    let mut buf = vec![0i32; 1 + num_slots];
    buf[0] = code as i32;
    let byte_len = buf.len() * size_of::<i32>();
    let rc = unsafe { sys::ioctl(fd, eviocgmtslots(byte_len), buf.as_mut_ptr()) };
    if rc >= 0 {
        Some(buf[1..].to_vec())
    } else {
        None
    }
}

fn get_bits(fd: i32, ev: u16, byte_len: usize) -> Vec<u8> {
    let mut buf = vec![0u8; byte_len];
    let rc = unsafe { sys::ioctl(fd, eviocgbit(ev, byte_len), buf.as_mut_ptr()) };
    if rc >= 0 { buf } else { Vec::new() }
}

fn has_bit(bits: &[u8], bit: u16) -> bool {
    let idx = (bit as usize) / 8;
    let off = (bit as usize) % 8;
    idx < bits.len() && (bits[idx] & (1u8 << off)) != 0
}

fn get_device_name(fd: i32, path: &Path) -> String {
    let mut buf = [0u8; 256];
    let rc = unsafe { sys::ioctl(fd, eviocgname(buf.len()), buf.as_mut_ptr()) };
    if rc > 0 {
        let end = buf.iter().position(|&b| b == 0).unwrap_or(buf.len());
        let s = String::from_utf8_lossy(&buf[..end]).trim().to_string();
        if !s.is_empty() {
            return s;
        }
    }
    if let Some(base) = path.file_name().and_then(|s| s.to_str()) {
        let sys_path = format!("/sys/class/input/{base}/device/name");
        if let Ok(s) = fs::read_to_string(sys_path) {
            return s.trim().to_string();
        }
    }
    String::new()
}

fn is_touchpad_related_name(name: &str) -> bool {
    const MARKERS: &[&str] = &[
        "Touchpad",
        "ETPS",
        "SynPS",
        "ELAN",
        "FocalTech",
        "MSFT",
        "PNP0C50",
        "SYNA",
    ];
    MARKERS.iter().any(|m| name.contains(m))
}

#[derive(Debug, Clone)]
struct DiscoveredTouchpad {
    path: PathBuf,
    name: String,
    bounds: Bounds,
    num_slots: usize,
}

#[derive(Debug, Clone)]
struct DiscoveredAux {
    path: PathBuf,
    name: String,
    is_kbd: bool,
    is_mouse: bool,
}

fn probe_touchpad(path: &Path) -> Option<DiscoveredTouchpad> {
    let fd = open_nonblock(path)?;
    let name = get_device_name(fd, path);
    let ev_bits = get_bits(fd, 0, 8);
    let has_abs = has_bit(&ev_bits, EV_ABS);
    let abs_bits = if has_abs { get_bits(fd, EV_ABS, 16) } else { Vec::new() };
    let key_bits = if has_bit(&ev_bits, EV_KEY) { get_bits(fd, EV_KEY, 96) } else { Vec::new() };

    let res = if has_bit(&abs_bits, ABS_MT_POSITION_X) && has_bit(&abs_bits, ABS_MT_POSITION_Y) {
        let xinfo = get_abs_info(fd, ABS_MT_POSITION_X);
        let yinfo = get_abs_info(fd, ABS_MT_POSITION_Y);
        let slot_info = get_abs_info(fd, ABS_MT_SLOT);
        let is_tp = is_touchpad_related_name(&name) || has_bit(&key_bits, BTN_TOOL_FINGER);
        if let (Some(xi), Some(yi)) = (xinfo, yinfo) {
            if is_tp && xi.maximum > xi.minimum + 100 && yi.maximum > yi.minimum + 100 {
                let num_slots = slot_info
                    .map(|s| (s.maximum - s.minimum + 1).clamp(1, 64) as usize)
                    .unwrap_or(5);
                Some(DiscoveredTouchpad {
                    path: path.to_path_buf(),
                    name,
                    bounds: Bounds {
                        xmin: xi.minimum,
                        xmax: xi.maximum,
                        ymin: yi.minimum,
                        ymax: yi.maximum,
                    },
                    num_slots,
                })
            } else {
                None
            }
        } else {
            None
        }
    } else {
        None
    };

    unsafe { sys::close(fd) };
    res
}

fn list_event_nodes() -> Vec<PathBuf> {
    let mut nodes = Vec::new();
    if let Ok(rd) = fs::read_dir("/dev/input") {
        for entry in rd.flatten() {
            let name = entry.file_name();
            if let Some(s) = name.to_str() {
                if s.starts_with("event") && s[5..].chars().all(|c| c.is_ascii_digit()) {
                    nodes.push(entry.path());
                }
            }
        }
    }
    nodes.sort();
    nodes
}

fn find_i2c_touchpad_candidates() -> Vec<PathBuf> {
    let mut out = Vec::new();
    if let Ok(rd) = fs::read_dir("/dev/input/by-path") {
        let mut links: Vec<PathBuf> = rd
            .flatten()
            .map(|e| e.path())
            .filter(|p| {
                let s = p.file_name().and_then(|n| n.to_str()).unwrap_or("");
                s.contains("i2c") && s.ends_with("event-mouse")
            })
            .collect();
        links.sort();
        for link in links {
            if let Ok(real) = fs::canonicalize(&link) {
                out.push(real);
            }
        }
    }
    out
}

fn discover_devices() -> (Option<DiscoveredTouchpad>, Vec<DiscoveredAux>) {
    let mut tp: Option<DiscoveredTouchpad> = None;

    // 1. Prefer I2C precision touchpad node.
    for cand in find_i2c_touchpad_candidates() {
        if let Some(found) = probe_touchpad(&cand) {
            tp = Some(found);
            break;
        }
    }

    let all_nodes = list_event_nodes();

    // 2. Fallback to any touchpad event node.
    if tp.is_none() {
        for node in &all_nodes {
            if let Some(found) = probe_touchpad(node) {
                tp = Some(found);
                break;
            }
        }
    }

    // 3. Discover keyboards and external mice (excluding touchpad & companion nodes).
    let tp_path = tp.as_ref().map(|t| t.path.clone());
    let mut aux = Vec::new();
    for node in all_nodes {
        if tp_path.as_ref() == Some(&node) {
            continue;
        }
        let Some(fd) = open_nonblock(&node) else {
            continue;
        };
        let name = get_device_name(fd, &node);
        let ev_bits = get_bits(fd, 0, 8);
        let key_bits = if has_bit(&ev_bits, EV_KEY) { get_bits(fd, EV_KEY, 96) } else { Vec::new() };
        let rel_bits = if has_bit(&ev_bits, EV_REL) { get_bits(fd, EV_REL, 8) } else { Vec::new() };
        let abs_bits = if has_bit(&ev_bits, EV_ABS) { get_bits(fd, EV_ABS, 16) } else { Vec::new() };
        unsafe { sys::close(fd) };

        let is_tp_node = is_touchpad_related_name(&name)
            || has_bit(&key_bits, BTN_TOOL_FINGER)
            || (has_bit(&abs_bits, ABS_MT_POSITION_X) && has_bit(&abs_bits, ABS_MT_POSITION_Y));
        if is_tp_node {
            continue;
        }

        let is_kbd = has_bit(&key_bits, KEY_A)
            && has_bit(&key_bits, KEY_Q)
            && has_bit(&key_bits, KEY_SPACE);
        let is_mouse = has_bit(&rel_bits, REL_X)
            && has_bit(&rel_bits, REL_Y)
            && has_bit(&key_bits, BTN_LEFT);

        if is_kbd || is_mouse {
            aux.push(DiscoveredAux {
                path: node,
                name,
                is_kbd,
                is_mouse,
            });
        }
    }

    (tp, aux)
}

// ============================================================================
// Multi-Touch Slot Tracker (Event Stream + Kernel Authoritative Sync)
// ============================================================================

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct SlotState {
    tracking_id: i32,
    x: Option<i32>,
    y: Option<i32>,
    tool_type: i32,
}

impl SlotState {
    fn empty() -> Self {
        Self {
            tracking_id: -1,
            x: None,
            y: None,
            tool_type: 0,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct Finger {
    tracking_id: i32,
    x: f64,
    y: f64,
}

#[derive(Clone, Debug, Default, PartialEq)]
struct FrameSnapshot {
    fingers: Vec<Finger>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum MtSignal {
    None,
    FrameReady,
    SynDropped,
    /// BTN_TOUCH went 0 while local slots still show an active contact -> caller should resync.
    BtnTouchMismatch,
}

struct MtTracker {
    bounds: Bounds,
    slots: Vec<SlotState>,
    cur_slot: usize,
    has_mt_tracking: bool,
    btn_touch: bool,
    btn_touch_just_lifted: bool,
}

impl MtTracker {
    fn new(bounds: Bounds, num_slots: usize) -> Self {
        Self {
            bounds,
            slots: vec![SlotState::empty(); num_slots.max(1)],
            cur_slot: 0,
            has_mt_tracking: false,
            btn_touch: false,
            btn_touch_just_lifted: false,
        }
    }

    /// Synchronize slot state directly from the Linux kernel via EVIOCGMTSLOTS + EVIOCGABS.
    fn sync_from_kernel(&mut self, fd: i32) -> bool {
        let n = self.slots.len();
        if let Some(slot_info) = get_abs_info(fd, ABS_MT_SLOT) {
            let s = slot_info.value.max(0) as usize;
            if s < n {
                self.cur_slot = s;
            }
        }
        let ids = get_mt_slots(fd, ABS_MT_TRACKING_ID, n);
        let xs = get_mt_slots(fd, ABS_MT_POSITION_X, n);
        let ys = get_mt_slots(fd, ABS_MT_POSITION_Y, n);
        let tools = get_mt_slots(fd, ABS_MT_TOOL_TYPE, n);

        if let Some(ids) = ids {
            self.has_mt_tracking = true;
            for i in 0..n {
                self.slots[i].tracking_id = ids[i];
                if let Some(ref xv) = xs {
                    self.slots[i].x = Some(xv[i]);
                }
                if let Some(ref yv) = ys {
                    self.slots[i].y = Some(yv[i]);
                }
                if let Some(ref tv) = tools {
                    self.slots[i].tool_type = tv[i];
                }
            }
            self.btn_touch = ids.iter().any(|&id| id >= 0);
            self.btn_touch_just_lifted = false;
            true
        } else {
            // Fallback for devices without EVIOCGMTSLOTS: clear local state cleanly.
            for slot in &mut self.slots {
                *slot = SlotState::empty();
            }
            self.btn_touch = false;
            self.btn_touch_just_lifted = false;
            false
        }
    }

    fn feed_event(&mut self, ev: InputEvent) -> MtSignal {
        match ev.kind {
            EV_SYN => {
                if ev.code == SYN_DROPPED {
                    self.btn_touch_just_lifted = false;
                    return MtSignal::SynDropped;
                }
                if ev.code == SYN_REPORT {
                    let mismatch = self.btn_touch_just_lifted
                        && self.has_mt_tracking
                        && self.slots.iter().any(|s| s.tracking_id >= 0);
                    self.btn_touch_just_lifted = false;
                    if mismatch {
                        return MtSignal::BtnTouchMismatch;
                    }
                    return MtSignal::FrameReady;
                }
            }
            EV_ABS => match ev.code {
                ABS_MT_SLOT => {
                    if ev.value >= 0 && (ev.value as usize) < self.slots.len() {
                        self.cur_slot = ev.value as usize;
                    }
                }
                ABS_MT_TRACKING_ID => {
                    self.has_mt_tracking = true;
                    if let Some(slot) = self.slots.get_mut(self.cur_slot) {
                        slot.tracking_id = ev.value;
                        if ev.value < 0 {
                            slot.tool_type = 0;
                        }
                    }
                }
                ABS_MT_POSITION_X => {
                    if let Some(slot) = self.slots.get_mut(self.cur_slot) {
                        slot.x = Some(ev.value);
                    }
                }
                ABS_MT_POSITION_Y => {
                    if let Some(slot) = self.slots.get_mut(self.cur_slot) {
                        slot.y = Some(ev.value);
                    }
                }
                ABS_MT_TOOL_TYPE => {
                    if let Some(slot) = self.slots.get_mut(self.cur_slot) {
                        slot.tool_type = ev.value;
                    }
                }
                ABS_X if !self.has_mt_tracking => {
                    self.slots[0].x = Some(ev.value);
                }
                ABS_Y if !self.has_mt_tracking => {
                    self.slots[0].y = Some(ev.value);
                }
                _ => {}
            },
            EV_KEY if ev.code == BTN_TOUCH => {
                let down = ev.value != 0;
                if self.btn_touch && !down {
                    self.btn_touch_just_lifted = true;
                }
                self.btn_touch = down;
            }
            _ => {}
        }
        MtSignal::None
    }

    fn snapshot(&self) -> FrameSnapshot {
        let mut fingers = Vec::new();
        if self.has_mt_tracking {
            for slot in &self.slots {
                if slot.tracking_id >= 0 && slot.tool_type != MT_TOOL_PALM {
                    if let (Some(rx), Some(ry)) = (slot.x, slot.y) {
                        fingers.push(Finger {
                            tracking_id: slot.tracking_id,
                            x: self.bounds.norm_x(rx),
                            y: self.bounds.norm_y(ry),
                        });
                    }
                }
            }
        } else if self.btn_touch {
            if let (Some(rx), Some(ry)) = (self.slots[0].x, self.slots[0].y) {
                fingers.push(Finger {
                    tracking_id: 0,
                    x: self.bounds.norm_x(rx),
                    y: self.bounds.norm_y(ry),
                });
            }
        }
        FrameSnapshot { fingers }
    }
}

// ============================================================================
// Pure Gesture State Machine (Zero I/O, Fully Deterministic)
// ============================================================================

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Zone {
    Top,
    Right,
    Left,
    Center,
}

impl Zone {
    fn as_str(self) -> &'static str {
        match self {
            Zone::Top => "top",
            Zone::Right => "right",
            Zone::Left => "left",
            Zone::Center => "center",
        }
    }

    fn classify(x: f64, y: f64) -> Self {
        if y <= TOP_Y {
            Zone::Top
        } else if x >= RIGHT_X {
            Zone::Right
        } else if x <= LEFT_X {
            Zone::Left
        } else {
            Zone::Center
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Action {
    VolumeUp,
    VolumeDown,
    BrightnessUp,
    BrightnessDown,
    MediaNext,
    MediaPrev,
    MediaPlayPause,
}

impl Action {
    fn label(self) -> &'static str {
        match self {
            Action::VolumeUp => "volume +3%",
            Action::VolumeDown => "volume -3%",
            Action::BrightnessUp => "brightness +4%",
            Action::BrightnessDown => "brightness -4%",
            Action::MediaNext => "media next",
            Action::MediaPrev => "media prev",
            Action::MediaPlayPause => "media play-pause",
        }
    }
}

#[derive(Clone, Debug)]
struct TouchSession {
    tracking_id: i32,
    zone: Zone,
    start_time: f64,
    start_x: f64,
    start_y: f64,
    last_x: f64,
    last_y: f64,
    last_step_y: f64,
    top_fired: bool,
}

#[derive(Clone, Debug, Default)]
struct EngineOutput {
    actions: Vec<Action>,
    logs: Vec<String>,
}

struct GestureEngine {
    last_kbd: Option<f64>,
    last_mouse: Option<f64>,
    session: Option<TouchSession>,
    /// Tracking IDs that were part of multi-touch, pre-existing at startup/resync, or timed out.
    /// They cannot initiate an edge gesture until they lift and a new tracking_id appears.
    tainted_ids: Vec<i32>,
    last_top_tap: Option<f64>,
}

impl GestureEngine {
    fn new() -> Self {
        Self {
            last_kbd: None,
            last_mouse: None,
            session: None,
            tainted_ids: Vec::new(),
            last_top_tap: None,
        }
    }

    fn on_keyboard(&mut self, now: f64) {
        self.last_kbd = Some(now);
    }

    fn on_external_mouse(&mut self, now: f64) {
        self.last_mouse = Some(now);
    }

    fn has_active_session(&self) -> bool {
        self.session.is_some()
    }

    fn kbd_age(&self, now: f64) -> Option<f64> {
        self.last_kbd.map(|t| (now - t).max(0.0))
    }

    fn mouse_age(&self, now: f64) -> Option<f64> {
        self.last_mouse.map(|t| (now - t).max(0.0))
    }

    fn is_unlocked(&self, now: f64) -> bool {
        let kbd_ok = self.kbd_age(now).map_or(true, |age| age >= KBD_LOCK_SEC);
        let mouse_ok = self.mouse_age(now).map_or(true, |age| age >= MOUSE_LOCK_SEC);
        kbd_ok && mouse_ok
    }

    fn taint_all(&mut self, snap: &FrameSnapshot) {
        for f in &snap.fingers {
            if !self.tainted_ids.contains(&f.tracking_id) {
                self.tainted_ids.push(f.tracking_id);
            }
        }
    }

    fn prune_tainted(&mut self, snap: &FrameSnapshot) {
        self.tainted_ids
            .retain(|id| snap.fingers.iter().any(|f| f.tracking_id == *id));
    }

    fn end_session(&mut self, now: f64, reason: &str, allow_top_tap: bool, out: &mut EngineOutput) {
        let Some(s) = self.session.take() else {
            return;
        };
        if allow_top_tap && s.zone == Zone::Top && !s.top_fired && self.is_unlocked(now) {
            let dx = (s.last_x - s.start_x).abs();
            let dy = (s.last_y - s.start_y).abs();
            let dur = (now - s.start_time).max(0.0);
            if dx < TOP_TAP_MAX_DIST && dy < TOP_TAP_MAX_DIST && dur < TOP_TAP_MAX_DUR {
                if let Some(prev) = self.last_top_tap {
                    if (now - prev) < TOP_DOUBLE_TAP_WINDOW {
                        out.actions.push(Action::MediaPlayPause);
                        self.last_top_tap = None;
                    } else {
                        self.last_top_tap = Some(now);
                    }
                } else {
                    self.last_top_tap = Some(now);
                }
            }
        }
        if s.zone != Zone::Center || reason != "lift" {
            out.logs.push(format!(
                "touch end zone={} id={} reason={} dur={:.2}s",
                s.zone.as_str(),
                s.tracking_id,
                reason,
                (now - s.start_time).max(0.0)
            ));
        }
    }

    /// Called on startup, SYN_DROPPED, BTN_TOUCH mismatch resync, or resume from suspend.
    /// Ends any active session safely and taints currently-down fingers whose origin is unknown.
    fn on_resync(&mut self, snap: &FrameSnapshot, now: f64, reason: &str) -> EngineOutput {
        let mut out = EngineOutput::default();
        self.end_session(now, reason, false, &mut out);
        self.tainted_ids.clear();
        self.taint_all(snap);
        out.logs.push(format!(
            "self-recovery: {} (active_fingers={})",
            reason,
            snap.fingers.len()
        ));
        out
    }

    /// Called when no touchpad events have arrived for >= SILENCE_RESYNC_SEC while a session is active.
    fn on_silence_check(
        &mut self,
        kernel_snap: &FrameSnapshot,
        now: f64,
        silence_dur: f64,
    ) -> EngineOutput {
        let mut out = EngineOutput::default();
        let Some(active_id) = self.session.as_ref().map(|s| s.tracking_id) else {
            return out;
        };
        let still_down = kernel_snap.fingers.iter().any(|f| f.tracking_id == active_id);
        if !still_down {
            out.logs.push(format!(
                "self-recovery: kernel resync detected missed lift for id={} after {:.2}s silence",
                active_id, silence_dur
            ));
            self.end_session(now, "kernel_resync_lift", false, &mut out);
            self.prune_tainted(kernel_snap);
        } else if silence_dur >= SILENCE_FORCE_END_SEC {
            out.logs.push(format!(
                "self-recovery: force touch-up id={} after {:.2}s silence (kernel still reports down)",
                active_id, silence_dur
            ));
            if !self.tainted_ids.contains(&active_id) {
                self.tainted_ids.push(active_id);
            }
            self.end_session(now, "silence_timeout", false, &mut out);
        }
        out
    }

    fn on_frame(&mut self, snap: &FrameSnapshot, now: f64) -> EngineOutput {
        let mut out = EngineOutput::default();
        self.prune_tainted(snap);

        match snap.fingers.len() {
            0 => {
                self.end_session(now, "lift", true, &mut out);
                return out;
            }
            n if n >= 2 => {
                self.taint_all(snap);
                self.last_mouse = Some(now);
                self.end_session(now, "multitouch", false, &mut out);
                return out;
            }
            _ => {}
        }

        let f = snap.fingers[0];

        if self.tainted_ids.contains(&f.tracking_id) {
            self.last_mouse = Some(now);
            self.end_session(now, "tainted", false, &mut out);
            return out;
        }

        // If tracking_id changed without an empty frame in between, we missed a lift.
        if let Some(ref s) = self.session {
            if s.tracking_id != f.tracking_id {
                self.end_session(now, "tracking_id_changed", false, &mut out);
            }
        }

        // Start a brand-new session if none is active.
        if self.session.is_none() {
            let zone = Zone::classify(f.x, f.y);
            let kbd_age = self.kbd_age(now).map_or_else(|| "inf".to_string(), |a| format!("{a:.2}"));
            let mouse_age = self.mouse_age(now).map_or_else(|| "inf".to_string(), |a| format!("{a:.2}"));
            let locked = !self.is_unlocked(now);
            out.logs.push(format!(
                "zone {} id={} x={:.2} y={:.2} kbd_age={} mouse_age={} locked={}",
                zone.as_str(),
                f.tracking_id,
                f.x,
                f.y,
                kbd_age,
                mouse_age,
                locked
            ));
            self.session = Some(TouchSession {
                tracking_id: f.tracking_id,
                zone,
                start_time: now,
                start_x: f.x,
                start_y: f.y,
                last_x: f.x,
                last_y: f.y,
                last_step_y: f.y,
                top_fired: false,
            });
        }

        let unlocked = self.is_unlocked(now);
        let Some(s) = self.session.as_mut() else {
            return out;
        };

        s.last_x = f.x;
        s.last_y = f.y;

        if now - s.start_time > LONG_TOUCH_REANCHOR_SEC {
            out.logs.push(format!(
                "self-recovery: long touch >{:.0}s in zone={}, re-anchoring",
                LONG_TOUCH_REANCHOR_SEC,
                s.zone.as_str()
            ));
            s.start_time = now;
            s.start_x = f.x;
            s.start_y = f.y;
            s.last_step_y = f.y;
            s.top_fired = false;
        }

        // CRITICAL SAFETY RULE: touches starting in center NEVER fire gestures.
        if s.zone == Zone::Center {
            self.last_mouse = Some(now);
            return out;
        }

        // Safety locks gate execution only; keep step anchor following finger while locked
        // so unlocking mid-slide resumes smoothly without firing a sudden burst.
        if !unlocked {
            s.last_step_y = f.y;
            return out;
        }

        match s.zone {
            Zone::Right => {
                let dy = s.last_step_y - f.y;
                if dy.abs() >= EDGE_STEP {
                    out.actions
                        .push(if dy > 0.0 { Action::VolumeUp } else { Action::VolumeDown });
                    s.last_step_y = f.y;
                }
            }
            Zone::Left => {
                let dy = s.last_step_y - f.y;
                if dy.abs() >= EDGE_STEP {
                    out.actions.push(if dy > 0.0 {
                        Action::BrightnessUp
                    } else {
                        Action::BrightnessDown
                    });
                    s.last_step_y = f.y;
                }
            }
            Zone::Top => {
                if !s.top_fired {
                    let dx = f.x - s.start_x;
                    if dx >= TOP_SLIDE {
                        out.actions.push(Action::MediaNext);
                        s.top_fired = true;
                        self.last_top_tap = None;
                    } else if dx <= -TOP_SLIDE {
                        out.actions.push(Action::MediaPrev);
                        s.top_fired = true;
                        self.last_top_tap = None;
                    }
                }
            }
            Zone::Center => {}
        }

        out
    }
}

// ============================================================================
// Non-Blocking Action Worker (Direct Exec, Timeout-Guarded, Zero Zombies)
// ============================================================================

fn run_cmd_timeout(prog: &str, args: &[&str], timeout: Duration) -> bool {
    let Ok(mut child) = Command::new(prog)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
    else {
        log_line(&format!("action error: failed to spawn {prog}"));
        return false;
    };

    let deadline = Instant::now() + timeout;
    loop {
        match child.try_wait() {
            Ok(Some(status)) => return status.success(),
            Ok(None) => {
                if Instant::now() >= deadline {
                    let _ = child.kill();
                    let _ = child.wait();
                    log_line(&format!("action timeout: killed {prog} after {:?}", timeout));
                    return false;
                }
                thread::sleep(Duration::from_millis(10));
            }
            Err(_) => {
                let _ = child.kill();
                let _ = child.wait();
                return false;
            }
        }
    }
}

/// Capture stdout with the same timeout discipline as `run_cmd_timeout`.
/// A reader thread drains the pipe so a chatty child cannot deadlock it.
fn run_cmd_capture(prog: &str, args: &[&str], timeout: Duration) -> Option<String> {
    let mut child = Command::new(prog)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let mut pipe = child.stdout.take()?;
    let (tx, rx) = mpsc::channel::<String>();
    thread::spawn(move || {
        let mut s = String::new();
        let _ = pipe.read_to_string(&mut s);
        let _ = tx.send(s);
    });

    let deadline = Instant::now() + timeout;
    loop {
        match child.try_wait() {
            Ok(Some(status)) => {
                if !status.success() {
                    let _ = rx.recv_timeout(Duration::from_millis(200));
                    return None;
                }
                let remaining = deadline.saturating_duration_since(Instant::now());
                return rx.recv_timeout(remaining).ok();
            }
            Ok(None) => {
                if Instant::now() >= deadline {
                    let _ = child.kill();
                    let _ = child.wait();
                    log_line(&format!("action timeout: killed {prog} after {:?}", timeout));
                    return None;
                }
                thread::sleep(Duration::from_millis(10));
            }
            Err(_) => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
        }
    }
}

// ============================================================================
// Music-only player resolution (top-edge double-tap play/pause)
// Scope mirrors Bar.qml `activeMedia` / MediaPanel.qml `player` and
// cava-music.py: browsers, mpv and vlc are denied; only allowlisted music
// players are eligible. Generic `playerctl` (first available player) must
// never be toggled by the double-tap -- it would hit a browser video.
// ============================================================================

const MUSIC_DENY: &[&str] = &["chrom", "ardia", "firefox", "brave", "zen", "mpv", "vlc"];
const MUSIC_ALLOW: &[&str] = &[
    "spotifast", "zapfast", "spotify", "mpd", "music", "cider", "amberol", "rhythmbox",
];

fn is_music_player_name(name: &str) -> bool {
    let low = name.to_lowercase();
    if MUSIC_DENY.iter().any(|d| low.contains(d)) {
        return false;
    }
    MUSIC_ALLOW.iter().any(|a| low.contains(a))
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct PlayerInfo {
    name: String,
    status: String,
    title: String,
}

/// Mirror Bar.qml `activeMedia`: first Playing music player wins, else the
/// first music player with a track title. Denied/generic players never win.
fn pick_music_player(players: &[PlayerInfo]) -> Option<&str> {
    let mut first_with_track: Option<&str> = None;
    for p in players {
        if !is_music_player_name(&p.name) {
            continue;
        }
        if p.status == "Playing" {
            return Some(&p.name);
        }
        if first_with_track.is_none() && !p.title.trim().is_empty() {
            first_with_track = Some(&p.name);
        }
    }
    first_with_track
}

fn resolve_music_player(timeout: Duration) -> Option<String> {
    let list = run_cmd_capture("playerctl", &["-l"], timeout)?;
    let mut infos = Vec::new();
    for name in list.lines() {
        let name = name.trim();
        if name.is_empty() || !is_music_player_name(name) {
            continue;
        }
        let status =
            run_cmd_capture("playerctl", &["-p", name, "status"], timeout).unwrap_or_default();
        let title = run_cmd_capture(
            "playerctl",
            &["-p", name, "metadata", "--format", "{{title}}"],
            timeout,
        )
        .unwrap_or_default();
        infos.push(PlayerInfo {
            name: name.to_string(),
            status: status.trim().to_string(),
            title,
        });
    }
    pick_music_player(&infos).map(|s| s.to_string())
}

fn music_ctl_path() -> Option<String> {
    let home = env::var("HOME").ok()?;
    let p = PathBuf::from(home).join(".local/bin/music-ctl");
    if p.is_file() {
        p.to_str().map(|s| s.to_string())
    } else {
        None
    }
}

fn run_music_action(action: &str, timeout: Duration) -> bool {
    if let Some(ctl) = music_ctl_path() {
        let ok = run_cmd_timeout(&ctl, &[action], timeout);
        if ok {
            log_line(&format!("action: media {action} -> music-ctl"));
        } else {
            log_line(&format!("action: media {action} skipped (no Spotify Web / music player)"));
        }
        return ok;
    }
    match resolve_music_player(timeout) {
        Some(player) => {
            log_line(&format!("action: media {action} -> {player}"));
            run_cmd_timeout("playerctl", &["-p", &player, action], timeout)
        }
        None => {
            log_line(&format!("action: media {action} skipped (no music player)"));
            false
        }
    }
}

fn execute_action(act: Action) {
    let timeout = Duration::from_secs(2);
    log_line(&format!("action: {}", act.label()));
    match act {
        Action::VolumeUp => {
            if run_cmd_timeout("wpctl", &["set-volume", "@DEFAULT_AUDIO_SINK@", "3%+", "-l", "1.0"], timeout) {
                run_cmd_timeout("qs", &["ipc", "call", "shell", "osdVolume"], timeout);
            }
        }
        Action::VolumeDown => {
            if run_cmd_timeout("wpctl", &["set-volume", "@DEFAULT_AUDIO_SINK@", "3%-", "-l", "1.0"], timeout) {
                run_cmd_timeout("qs", &["ipc", "call", "shell", "osdVolume"], timeout);
            }
        }
        Action::BrightnessUp => {
            if run_cmd_timeout("brightnessctl", &["-d", "intel_backlight", "set", "4%+"], timeout) {
                run_cmd_timeout("qs", &["ipc", "call", "shell", "osdBrightness"], timeout);
            }
        }
        Action::BrightnessDown => {
            if run_cmd_timeout("brightnessctl", &["-d", "intel_backlight", "set", "4%-"], timeout) {
                run_cmd_timeout("qs", &["ipc", "call", "shell", "osdBrightness"], timeout);
            }
        }
        Action::MediaNext => {
            if run_music_action("next", timeout) {
                run_cmd_timeout("qs", &["ipc", "call", "shell", "mediaAction", "next"], timeout);
            }
        }
        Action::MediaPrev => {
            if run_music_action("previous", timeout) {
                run_cmd_timeout("qs", &["ipc", "call", "shell", "mediaAction", "prev"], timeout);
            }
        }
        Action::MediaPlayPause => {
            if run_music_action("play-pause", timeout) {
                run_cmd_timeout("qs", &["ipc", "call", "shell", "mediaAction", "play"], timeout);
            }
        }
    }
}

fn spawn_action_worker() -> SyncSender<Action> {
    let (tx, rx) = mpsc::sync_channel::<Action>(12);
    thread::spawn(move || {
        while let Ok(act) = rx.recv() {
            execute_action(act);
        }
    });
    tx
}

// ============================================================================
// Daemon Main Loop (poll + Hotplug + Kernel Resync + Suspend/Resume)
// ============================================================================

struct OpenAux {
    fd: i32,
    path: PathBuf,
    name: String,
    is_kbd: bool,
    is_mouse: bool,
}

struct OpenTouchpad {
    fd: i32,
    info: DiscoveredTouchpad,
    tracker: MtTracker,
}

impl Drop for OpenTouchpad {
    fn drop(&mut self) {
        unsafe { sys::close(self.fd) };
    }
}

struct Daemon {
    tp: Option<OpenTouchpad>,
    aux: HashMap<PathBuf, OpenAux>,
    engine: GestureEngine,
    tx: SyncSender<Action>,
    last_tp_event: f64,
    last_rescan: f64,
    last_boot_offset: f64,
}

impl Daemon {
    fn new(tx: SyncSender<Action>) -> Self {
        let now = sys::clock_secs(sys::CLOCK_MONOTONIC);
        let boot = sys::clock_secs(sys::CLOCK_BOOTTIME);
        Self {
            tp: None,
            aux: HashMap::new(),
            engine: GestureEngine::new(),
            tx,
            last_tp_event: now,
            last_rescan: 0.0,
            last_boot_offset: boot - now,
        }
    }

    fn dispatch(&self, out: EngineOutput) {
        for line in out.logs {
            log_line(&line);
        }
        for act in out.actions {
            if let Err(TrySendError::Full(_)) = self.tx.try_send(act) {
                log_line(&format!("action dropped (queue full): {}", act.label()));
            }
        }
    }

    fn close_all_aux(&mut self) {
        for (_, a) in self.aux.drain() {
            unsafe { sys::close(a.fd) };
        }
    }

    fn rescan_devices(&mut self, now: f64, reason: &str) {
        let (found_tp, found_aux) = discover_devices();

        // Update touchpad if missing or path changed.
        let need_reopen_tp = match (&self.tp, &found_tp) {
            (None, Some(_)) => true,
            (Some(cur), Some(new)) => cur.info.path != new.path,
            (Some(_), None) => true,
            (None, None) => false,
        };

        if need_reopen_tp {
            self.tp = None;
            if let Some(info) = found_tp {
                if let Some(fd) = open_nonblock(&info.path) {
                    let mut tracker = MtTracker::new(info.bounds, info.num_slots);
                    let synced = tracker.sync_from_kernel(fd);
                    let snap = tracker.snapshot();
                    log_line(&format!(
                        "touchpad opened ({}): {} [{}] bounds=({}..{}, {}..{}) slots={} kernel_sync={}",
                        reason,
                        info.path.display(),
                        info.name,
                        info.bounds.xmin,
                        info.bounds.xmax,
                        info.bounds.ymin,
                        info.bounds.ymax,
                        info.num_slots,
                        synced
                    ));
                    let out = self.engine.on_resync(&snap, now, "startup_sync");
                    self.dispatch(out);
                    self.last_tp_event = now;
                    self.tp = Some(OpenTouchpad { fd, info, tracker });
                }
            } else {
                log_line(&format!("touchpad unavailable ({reason}), waiting..."));
            }
        }

        // Sync auxiliary keyboards & external mice dynamically.
        let desired_paths: HashSet<PathBuf> = found_aux.iter().map(|a| a.path.clone()).collect();
        let removed: Vec<PathBuf> = self
            .aux
            .keys()
            .filter(|p| !desired_paths.contains(*p))
            .cloned()
            .collect();
        for p in removed {
            if let Some(a) = self.aux.remove(&p) {
                log_line(&format!("aux removed: {} [{}]", a.path.display(), a.name));
                unsafe { sys::close(a.fd) };
            }
        }
        for a in found_aux {
            if self.aux.contains_key(&a.path) {
                continue;
            }
            if let Some(fd) = open_nonblock(&a.path) {
                let role = match (a.is_kbd, a.is_mouse) {
                    (true, true) => "kbd+mouse",
                    (true, false) => "kbd",
                    (false, true) => "mouse",
                    (false, false) => "aux",
                };
                log_line(&format!("aux added ({role}): {} [{}]", a.path.display(), a.name));
                self.aux.insert(
                    a.path.clone(),
                    OpenAux {
                        fd,
                        path: a.path,
                        name: a.name,
                        is_kbd: a.is_kbd,
                        is_mouse: a.is_mouse,
                    },
                );
            }
        }
    }

    fn handle_touchpad_read(&mut self, now: f64) -> bool {
        let mut buf = [InputEvent::default(); 64];
        let byte_cap = buf.len() * size_of::<InputEvent>();

        loop {
            let fd = match self.tp.as_ref() {
                Some(tp) => tp.fd,
                None => return false,
            };
            let n = unsafe { sys::read(fd, buf.as_mut_ptr() as *mut _, byte_cap) };
            if n < 0 {
                let err = sys::last_errno();
                if err == sys::EAGAIN || err == sys::EINTR {
                    return true;
                }
                log_line(&format!("self-recovery: touchpad read error errno={err}, reopening"));
                self.tp = None;
                return false;
            }
            if n == 0 {
                log_line("self-recovery: touchpad EOF, reopening");
                self.tp = None;
                return false;
            }

            let count = (n as usize) / size_of::<InputEvent>();
            for &ev in &buf[..count] {
                let sig = self.tp.as_mut().unwrap().tracker.feed_event(ev);
                match sig {
                    MtSignal::None => {}
                    MtSignal::FrameReady => {
                        self.last_tp_event = now;
                        let snap = self.tp.as_ref().unwrap().tracker.snapshot();
                        let out = self.engine.on_frame(&snap, now);
                        self.dispatch(out);
                    }
                    MtSignal::SynDropped => {
                        self.last_tp_event = now;
                        let tp = self.tp.as_mut().unwrap();
                        tp.tracker.sync_from_kernel(tp.fd);
                        let snap = tp.tracker.snapshot();
                        let out = self.engine.on_resync(&snap, now, "syn_dropped");
                        self.dispatch(out);
                    }
                    MtSignal::BtnTouchMismatch => {
                        self.last_tp_event = now;
                        let tp = self.tp.as_mut().unwrap();
                        tp.tracker.sync_from_kernel(tp.fd);
                        let snap = tp.tracker.snapshot();
                        let out = self.engine.on_resync(&snap, now, "btn_touch_lift_resync");
                        self.dispatch(out);
                    }
                }
            }
        }
    }

    fn handle_aux_read(&mut self, path: &Path, now: f64) {
        let mut buf = [InputEvent::default(); 64];
        let byte_cap = buf.len() * size_of::<InputEvent>();
        let (fd, is_kbd, is_mouse) = match self.aux.get(path) {
            Some(a) => (a.fd, a.is_kbd, a.is_mouse),
            None => return,
        };

        loop {
            let n = unsafe { sys::read(fd, buf.as_mut_ptr() as *mut _, byte_cap) };
            if n < 0 {
                let err = sys::last_errno();
                if err == sys::EAGAIN || err == sys::EINTR {
                    return;
                }
                if let Some(a) = self.aux.remove(path) {
                    log_line(&format!(
                        "self-recovery: aux read error errno={err}, dropping {} [{}]",
                        a.path.display(),
                        a.name
                    ));
                    unsafe { sys::close(a.fd) };
                }
                return;
            }
            if n == 0 {
                if let Some(a) = self.aux.remove(path) {
                    unsafe { sys::close(a.fd) };
                }
                return;
            }
            let count = (n as usize) / size_of::<InputEvent>();
            for &ev in &buf[..count] {
                if is_kbd && ev.kind == EV_KEY && (ev.value == 1 || ev.value == 2) {
                    self.engine.on_keyboard(now);
                }
                if is_mouse && (ev.kind == EV_REL || (ev.kind == EV_KEY && ev.value == 1)) {
                    self.engine.on_external_mouse(now);
                }
            }
        }
    }

    fn run(&mut self) {
        log_line("trackpad-edge v3 starting");
        let now = sys::clock_secs(sys::CLOCK_MONOTONIC);
        self.rescan_devices(now, "startup");
        self.last_rescan = now;

        while !SHUTDOWN.load(Ordering::SeqCst) {
            let mut pfds: Vec<sys::PollFd> = Vec::with_capacity(1 + self.aux.len());
            let mut aux_paths: Vec<PathBuf> = Vec::with_capacity(self.aux.len());

            let has_tp = if let Some(ref tp) = self.tp {
                pfds.push(sys::PollFd {
                    fd: tp.fd,
                    events: sys::POLLIN,
                    revents: 0,
                });
                true
            } else {
                false
            };

            for (path, a) in &self.aux {
                pfds.push(sys::PollFd {
                    fd: a.fd,
                    events: sys::POLLIN,
                    revents: 0,
                });
                aux_paths.push(path.clone());
            }

            if pfds.is_empty() {
                thread::sleep(Duration::from_secs(1));
                let now = sys::clock_secs(sys::CLOCK_MONOTONIC);
                self.rescan_devices(now, "retry");
                self.last_rescan = now;
                continue;
            }

            let rc = unsafe { sys::poll(pfds.as_mut_ptr(), pfds.len() as u64, 250) };
            let now = sys::clock_secs(sys::CLOCK_MONOTONIC);
            let boot = sys::clock_secs(sys::CLOCK_BOOTTIME);

            // Detect suspend/resume via CLOCK_BOOTTIME vs CLOCK_MONOTONIC jump.
            let boot_offset = boot - now;
            let drift = (boot_offset - self.last_boot_offset).abs();
            self.last_boot_offset = boot_offset;
            if drift >= RESUME_DRIFT_SEC {
                log_line(&format!(
                    "self-recovery: suspend/resume detected (drift={drift:.1}s), resyncing devices and slots"
                ));
                self.rescan_devices(now, "resume");
                if let Some(ref mut tp) = self.tp {
                    tp.tracker.sync_from_kernel(tp.fd);
                    let snap = tp.tracker.snapshot();
                    let out = self.engine.on_resync(&snap, now, "resume");
                    self.dispatch(out);
                }
                self.last_rescan = now;
                continue;
            }

            if rc < 0 {
                let err = sys::last_errno();
                if err != sys::EINTR {
                    log_line(&format!("self-recovery: poll error errno={err}, rescanning"));
                    self.tp = None;
                    self.rescan_devices(now, "poll_error");
                }
                continue;
            }

            if rc > 0 {
                let aux_offset = usize::from(has_tp);
                if has_tp {
                    let rev = pfds[0].revents;
                    if (rev & (sys::POLLERR | sys::POLLHUP | sys::POLLNVAL)) != 0 {
                        log_line("self-recovery: touchpad hangup/error, reopening");
                        self.tp = None;
                    } else if (rev & sys::POLLIN) != 0 {
                        self.handle_touchpad_read(now);
                    }
                }
                for (i, path) in aux_paths.iter().enumerate() {
                    let rev = pfds[aux_offset + i].revents;
                    if (rev & (sys::POLLERR | sys::POLLHUP | sys::POLLNVAL)) != 0 {
                        if let Some(a) = self.aux.remove(path) {
                            log_line(&format!("aux disconnected: {} [{}]", a.path.display(), a.name));
                            unsafe { sys::close(a.fd) };
                        }
                    } else if (rev & sys::POLLIN) != 0 {
                        self.handle_aux_read(path, now);
                    }
                }
            }

            // Silence watchdog: verify active touch against kernel ground truth via EVIOCGMTSLOTS.
            if self.engine.has_active_session() {
                let silence = (now - self.last_tp_event).max(0.0);
                if silence >= SILENCE_RESYNC_SEC {
                    if let Some(ref mut tp) = self.tp {
                        tp.tracker.sync_from_kernel(tp.fd);
                        let ksnap = tp.tracker.snapshot();
                        let out = self.engine.on_silence_check(&ksnap, now, silence);
                        self.dispatch(out);
                    }
                }
            }

            // Periodic hotplug / re-enumeration check.
            if now - self.last_rescan >= DEV_RESCAN_SEC {
                self.last_rescan = now;
                self.rescan_devices(now, "periodic");
            }
        }

        log_line("trackpad-edge v3 shutting down cleanly");
        self.tp = None;
        self.close_all_aux();
    }
}

fn cmd_list_devices() {
    let (tp, aux) = discover_devices();
    match tp {
        Some(t) => {
            let sync_str = if let Some(fd) = open_nonblock(&t.path) {
                let ids = get_mt_slots(fd, ABS_MT_TRACKING_ID, t.num_slots);
                unsafe { sys::close(fd) };
                format!("{ids:?}")
            } else {
                "open-failed".to_string()
            };
            println!(
                "TOUCHPAD: {} [{}] bounds=({}..{}, {}..{}) slots={} tracking_ids={}",
                t.path.display(),
                t.name,
                t.bounds.xmin,
                t.bounds.xmax,
                t.bounds.ymin,
                t.bounds.ymax,
                t.num_slots,
                sync_str
            );
        }
        None => println!("TOUCHPAD: none"),
    }
    for a in aux {
        let role = match (a.is_kbd, a.is_mouse) {
            (true, true) => "KBD+MOUSE",
            (true, false) => "KBD",
            (false, true) => "MOUSE",
            (false, false) => "AUX",
        };
        println!("{role}: {} [{}]", a.path.display(), a.name);
    }
}

fn main() {
    let args: Vec<String> = env::args().collect();
    if args.iter().any(|a| a == "--list-devices") {
        cmd_list_devices();
        return;
    }
    if args.iter().any(|a| a == "--print-music-player") {
        match resolve_music_player(Duration::from_secs(2)) {
            Some(p) => println!("{p}"),
            None => println!("none"),
        }
        return;
    }

    unsafe {
        sys::signal(sys::SIGINT, handle_signal);
        sys::signal(sys::SIGTERM, handle_signal);
    }

    let tx = spawn_action_worker();
    let mut daemon = Daemon::new(tx);
    daemon.run();
}

// ============================================================================
// Comprehensive Headless Unit Test Suite
// ============================================================================

#[cfg(test)]
mod tests {
    use super::*;

    const TEST_BOUNDS: Bounds = Bounds {
        xmin: 0,
        xmax: 3220,
        ymin: 0,
        ymax: 1952,
    };

    fn ev(kind: u16, code: u16, value: i32) -> InputEvent {
        InputEvent {
            tv_sec: 0,
            tv_usec: 0,
            kind,
            code,
            value,
        }
    }

    fn snap1(id: i32, x: f64, y: f64) -> FrameSnapshot {
        FrameSnapshot {
            fingers: vec![Finger { tracking_id: id, x, y }],
        }
    }

    fn snap2(id1: i32, x1: f64, y1: f64, id2: i32, x2: f64, y2: f64) -> FrameSnapshot {
        FrameSnapshot {
            fingers: vec![
                Finger { tracking_id: id1, x: x1, y: y1 },
                Finger { tracking_id: id2, x: x2, y: y2 },
            ],
        }
    }

    fn empty_snap() -> FrameSnapshot {
        FrameSnapshot { fingers: Vec::new() }
    }

    #[test]
    fn abi_input_event_size_and_signed_negative_one() {
        // Guard against the exact v2 bug where -1 was unpacked as unsigned 4294967295.
        assert_eq!(size_of::<InputEvent>(), 24);
        let mut raw = [0u8; 24];
        raw[16..18].copy_from_slice(&EV_ABS.to_ne_bytes());
        raw[18..20].copy_from_slice(&ABS_MT_TRACKING_ID.to_ne_bytes());
        raw[20..24].copy_from_slice(&(-1i32).to_ne_bytes());
        let parsed: InputEvent = unsafe { std::ptr::read(raw.as_ptr() as *const InputEvent) };
        assert_eq!(parsed.kind, EV_ABS);
        assert_eq!(parsed.code, ABS_MT_TRACKING_ID);
        assert_eq!(parsed.value, -1);
    }

    #[test]
    fn mt_tracker_handles_touch_down_move_and_signed_lift() {
        let mut mt = MtTracker::new(TEST_BOUNDS, 5);
        assert_eq!(mt.feed_event(ev(EV_ABS, ABS_MT_SLOT, 0)), MtSignal::None);
        assert_eq!(mt.feed_event(ev(EV_ABS, ABS_MT_TRACKING_ID, 42)), MtSignal::None);
        assert_eq!(mt.feed_event(ev(EV_ABS, ABS_MT_POSITION_X, 3000)), MtSignal::None);
        assert_eq!(mt.feed_event(ev(EV_ABS, ABS_MT_POSITION_Y, 1000)), MtSignal::None);
        assert_eq!(mt.feed_event(ev(EV_KEY, BTN_TOUCH, 1)), MtSignal::None);
        assert_eq!(mt.feed_event(ev(EV_SYN, SYN_REPORT, 0)), MtSignal::FrameReady);

        let s = mt.snapshot();
        assert_eq!(s.fingers.len(), 1);
        assert_eq!(s.fingers[0].tracking_id, 42);
        assert!(s.fingers[0].x > 0.90);

        // Lift with tracking_id = -1
        assert_eq!(mt.feed_event(ev(EV_ABS, ABS_MT_TRACKING_ID, -1)), MtSignal::None);
        assert_eq!(mt.feed_event(ev(EV_KEY, BTN_TOUCH, 0)), MtSignal::None);
        assert_eq!(mt.feed_event(ev(EV_SYN, SYN_REPORT, 0)), MtSignal::FrameReady);
        assert!(mt.snapshot().fingers.is_empty());
    }

    #[test]
    fn mt_tracker_detects_btn_touch_mismatch_on_lost_tracking_id_lift() {
        let mut mt = MtTracker::new(TEST_BOUNDS, 5);
        mt.feed_event(ev(EV_ABS, ABS_MT_TRACKING_ID, 7));
        mt.feed_event(ev(EV_ABS, ABS_MT_POSITION_X, 3000));
        mt.feed_event(ev(EV_ABS, ABS_MT_POSITION_Y, 900));
        mt.feed_event(ev(EV_KEY, BTN_TOUCH, 1));
        assert_eq!(mt.feed_event(ev(EV_SYN, SYN_REPORT, 0)), MtSignal::FrameReady);

        // Lost ABS_MT_TRACKING_ID = -1, but BTN_TOUCH = 0 arrived!
        mt.feed_event(ev(EV_KEY, BTN_TOUCH, 0));
        assert_eq!(mt.feed_event(ev(EV_SYN, SYN_REPORT, 0)), MtSignal::BtnTouchMismatch);
    }

    #[test]
    fn mt_tracker_ignores_palm_tool_type() {
        let mut mt = MtTracker::new(TEST_BOUNDS, 5);
        mt.feed_event(ev(EV_ABS, ABS_MT_TRACKING_ID, 10));
        mt.feed_event(ev(EV_ABS, ABS_MT_TOOL_TYPE, MT_TOOL_PALM));
        mt.feed_event(ev(EV_ABS, ABS_MT_POSITION_X, 3100));
        mt.feed_event(ev(EV_ABS, ABS_MT_POSITION_Y, 900));
        assert_eq!(mt.feed_event(ev(EV_SYN, SYN_REPORT, 0)), MtSignal::FrameReady);
        assert!(mt.snapshot().fingers.is_empty());
    }

    #[test]
    fn right_edge_volume_up_and_down() {
        let mut eng = GestureEngine::new();
        assert!(eng.on_frame(&snap1(1, 0.92, 0.50), 10.0).actions.is_empty());
        // Slide up (y decreases by 0.05 >= 0.045)
        let o1 = eng.on_frame(&snap1(1, 0.92, 0.45), 10.1);
        assert_eq!(o1.actions, vec![Action::VolumeUp]);
        // Small move (< step)
        assert!(eng.on_frame(&snap1(1, 0.92, 0.43), 10.2).actions.is_empty());
        // Slide down (y increases by 0.06 from anchor 0.45 -> 0.51)
        let o2 = eng.on_frame(&snap1(1, 0.92, 0.51), 10.3);
        assert_eq!(o2.actions, vec![Action::VolumeDown]);
        // Lift
        assert!(eng.on_frame(&empty_snap(), 10.4).actions.is_empty());
        assert!(!eng.has_active_session());
    }

    #[test]
    fn left_edge_brightness_up_and_down() {
        let mut eng = GestureEngine::new();
        assert!(eng.on_frame(&snap1(2, 0.08, 0.60), 10.0).actions.is_empty());
        assert_eq!(
            eng.on_frame(&snap1(2, 0.08, 0.55), 10.1).actions,
            vec![Action::BrightnessUp]
        );
        assert_eq!(
            eng.on_frame(&snap1(2, 0.08, 0.60), 10.2).actions,
            vec![Action::BrightnessDown]
        );
        eng.on_frame(&empty_snap(), 10.3);
    }

    #[test]
    fn top_edge_horizontal_slide_fires_once_per_touch() {
        let mut eng = GestureEngine::new();
        assert!(eng.on_frame(&snap1(3, 0.50, 0.08), 10.0).actions.is_empty());
        assert_eq!(
            eng.on_frame(&snap1(3, 0.60, 0.08), 10.1).actions,
            vec![Action::MediaNext]
        );
        // Further sliding in same touch must NOT re-fire
        assert!(eng.on_frame(&snap1(3, 0.75, 0.08), 10.2).actions.is_empty());
        eng.on_frame(&empty_snap(), 10.3);

        // New touch sliding left -> MediaPrev
        eng.on_frame(&snap1(4, 0.50, 0.08), 11.0);
        assert_eq!(
            eng.on_frame(&snap1(4, 0.40, 0.08), 11.1).actions,
            vec![Action::MediaPrev]
        );
        eng.on_frame(&empty_snap(), 11.2);
    }

    #[test]
    fn top_edge_double_tap_play_pause() {
        let mut eng = GestureEngine::new();
        // First tap
        eng.on_frame(&snap1(10, 0.50, 0.05), 10.0);
        assert!(eng.on_frame(&empty_snap(), 10.10).actions.is_empty());
        // Second tap within 0.45s
        eng.on_frame(&snap1(11, 0.51, 0.06), 10.25);
        assert_eq!(
            eng.on_frame(&empty_snap(), 10.32).actions,
            vec![Action::MediaPlayPause]
        );
        // Third tap immediately after should NOT fire again (reset last_top_tap)
        eng.on_frame(&snap1(12, 0.50, 0.05), 10.45);
        assert!(eng.on_frame(&empty_snap(), 10.50).actions.is_empty());
    }

    #[test]
    fn critical_safety_center_to_edge_never_fires() {
        let mut eng = GestureEngine::new();
        // Start in center
        assert!(eng.on_frame(&snap1(20, 0.50, 0.50), 10.0).actions.is_empty());
        // Slide into right edge and move vertically wildly
        assert!(eng.on_frame(&snap1(20, 0.95, 0.50), 10.1).actions.is_empty());
        assert!(eng.on_frame(&snap1(20, 0.95, 0.30), 10.2).actions.is_empty());
        assert!(eng.on_frame(&snap1(20, 0.95, 0.80), 10.3).actions.is_empty());
        // Slide into left edge
        assert!(eng.on_frame(&snap1(20, 0.05, 0.20), 10.4).actions.is_empty());
        // Slide into top edge and horizontally
        assert!(eng.on_frame(&snap1(20, 0.20, 0.05), 10.5).actions.is_empty());
        assert!(eng.on_frame(&snap1(20, 0.80, 0.05), 10.6).actions.is_empty());
        // Lift
        assert!(eng.on_frame(&empty_snap(), 10.7).actions.is_empty());
    }

    #[test]
    fn keyboard_lock_blocks_3s_and_mouse_lock_blocks_1_5s() {
        let mut eng = GestureEngine::new();
        eng.on_keyboard(10.0);

        // At t=12.0 (2.0s after kbd), blocked
        eng.on_frame(&snap1(30, 0.92, 0.60), 12.0);
        assert!(eng.on_frame(&snap1(30, 0.92, 0.50), 12.5).actions.is_empty());
        // At t=13.05 (3.05s after kbd), unlocked mid-slide; anchor followed finger to 0.50,
        // so moving to 0.44 fires cleanly (1 step, no burst!)
        assert_eq!(
            eng.on_frame(&snap1(30, 0.92, 0.44), 13.05).actions,
            vec![Action::VolumeUp]
        );
        eng.on_frame(&empty_snap(), 13.1);

        // External mouse lock: 1.5s
        eng.on_external_mouse(20.0);
        eng.on_frame(&snap1(31, 0.08, 0.60), 21.0);
        assert!(eng.on_frame(&snap1(31, 0.08, 0.50), 21.4).actions.is_empty());
        assert_eq!(
            eng.on_frame(&snap1(31, 0.08, 0.44), 21.6).actions,
            vec![Action::BrightnessUp]
        );
    }

    #[test]
    fn multitouch_taints_contacts_and_prevents_accidental_edge_gesture() {
        let mut eng = GestureEngine::new();
        // Two fingers down (one on right edge, one in center)
        assert!(eng.on_frame(&snap2(40, 0.92, 0.50, 41, 0.50, 0.50), 10.0).actions.is_empty());
        // Center finger lifts, leaving edge finger 40 still down
        assert!(eng.on_frame(&snap1(40, 0.92, 0.40), 10.1).actions.is_empty());
        assert!(eng.on_frame(&snap1(40, 0.92, 0.30), 10.2).actions.is_empty());
        // All lift
        eng.on_frame(&empty_snap(), 10.3);
        // After mouse lock (1.5s) expires, a fresh single-finger touch on right edge works!
        eng.on_frame(&snap1(42, 0.92, 0.50), 12.0);
        assert_eq!(
            eng.on_frame(&snap1(42, 0.92, 0.44), 12.1).actions,
            vec![Action::VolumeUp]
        );
    }

    #[test]
    fn missed_lift_heals_via_tracking_id_change_and_kernel_resync() {
        let mut eng = GestureEngine::new();
        // Touch 50 starts in center
        eng.on_frame(&snap1(50, 0.50, 0.50), 10.0);
        // Lift for 50 is LOST! Touch 51 starts on right edge 2s later (after 1.5s mouse lock).
        eng.on_frame(&snap1(51, 0.92, 0.50), 12.0);
        assert_eq!(
            eng.on_frame(&snap1(51, 0.92, 0.44), 12.1).actions,
            vec![Action::VolumeUp]
        );

        // Now lift for 51 is LOST, silence hits 1.6s, kernel says empty!
        let out = eng.on_silence_check(&empty_snap(), 13.7, 1.6);
        assert!(!eng.has_active_session());
        assert!(out.logs.iter().any(|l| l.contains("kernel resync detected missed lift")));
    }

    #[test]
    fn syn_dropped_and_silence_timeout_never_wedge() {
        let mut eng = GestureEngine::new();
        eng.on_frame(&snap1(60, 0.92, 0.50), 10.0);
        assert!(eng.has_active_session());

        // SYN_DROPPED while finger 60 still down -> ends session and taints 60
        let out = eng.on_resync(&snap1(60, 0.92, 0.50), 10.1, "syn_dropped");
        assert!(!eng.has_active_session());
        assert!(out.logs.iter().any(|l| l.contains("syn_dropped")));

        // Finger 60 lifts, fresh finger 61 after 1.6s works cleanly
        eng.on_frame(&empty_snap(), 10.2);
        eng.on_frame(&snap1(61, 0.92, 0.50), 12.0);
        assert_eq!(
            eng.on_frame(&snap1(61, 0.92, 0.44), 12.1).actions,
            vec![Action::VolumeUp]
        );

        // Silence timeout >4s even if kernel still reports 61 down -> force-ends & taints 61
        let out2 = eng.on_silence_check(&snap1(61, 0.92, 0.44), 16.2, 4.1);
        assert!(!eng.has_active_session());
        assert!(out2.logs.iter().any(|l| l.contains("force touch-up")));
    }

    fn player(name: &str, status: &str, title: &str) -> PlayerInfo {
        PlayerInfo {
            name: name.to_string(),
            status: status.to_string(),
            title: title.to_string(),
        }
    }

    #[test]
    fn pick_music_player_ignores_playing_browser_video() {
        // Live case: chromium video Playing must never win over the
        // paused music player shown in the Media Viewer.
        let players = vec![
            player("chromium.instance1084769", "Playing", "some video"),
            player("spotifast", "Paused", "Be My Lover"),
        ];
        assert_eq!(pick_music_player(&players), Some("spotifast"));
    }

    #[test]
    fn pick_music_player_playing_wins_else_first_with_track() {
        // A later Playing music player beats an earlier paused one with a track.
        let players = vec![
            player("spotify", "Paused", "old track"),
            player("zapfast", "Playing", "current track"),
        ];
        assert_eq!(pick_music_player(&players), Some("zapfast"));

        // Nobody playing: fall back to first music player with a title
        // (so the double-tap can resume what the Media Viewer shows).
        let players = vec![
            player("mpv", "Playing", "movie"),
            player("spotifast", "Paused", "Be My Lover"),
            player("spotify", "Paused", "other track"),
        ];
        assert_eq!(pick_music_player(&players), Some("spotifast"));
    }

    #[test]
    fn pick_music_player_none_when_no_music_player_with_track() {
        // Only denied players.
        let players = vec![
            player("chromium", "Playing", "video"),
            player("vlc", "Playing", "movie"),
        ];
        assert_eq!(pick_music_player(&players), None);

        // Allowlisted but no track loaded and not playing -> nothing to toggle.
        let players = vec![player("spotifast", "Stopped", "")];
        assert_eq!(pick_music_player(&players), None);

        // Deny beats allow on the same name, matching Bar.qml order.
        let players = vec![player("chrom-music", "Playing", "video")];
        assert_eq!(pick_music_player(&players), None);
    }

    #[test]
    fn pick_music_player_allowlist_is_case_insensitive() {
        let players = vec![player("Spotify", "Playing", "song")];
        assert_eq!(pick_music_player(&players), Some("Spotify"));
        assert!(is_music_player_name("org.mpris.Spotifast"));
        assert!(!is_music_player_name("firefox.instance1"));
    }
}
