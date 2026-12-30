#!/usr/bin/env python3
"""AI usage collector for the Quickshell AiPanel.

Reads the same real sources T3 Code uses, in priority order:

1. T3 Code's usage summary cache (buckets per day/provider/model with
   tokens, cost and sessions) — includes OpenCode, Codex, Antigravity
   and Claude Code transcripts T3 has already scanned.
2. Direct fallback scans when that cache is missing:
   - OpenCode: assistant messages in ~/.local/share/opencode/opencode.db
   - Codex: token_count deltas in ~/.codex/sessions/**/*.jsonl
   - Claude Code: usage in ~/.claude/projects/**/*.jsonl

Quota/limit windows come from T3 Code's provider caches
(usageLimits: OpenCode Go session/weekly/monthly, Antigravity
Gemini/Claude-GPT 5h+weekly, ...). Codex limits fall back to the
rate_limits block embedded in its session files.

Emits one JSON object on stdout. Never prints secrets.
"""

import glob
import json
import os
import sqlite3
import sys
from collections import defaultdict
from datetime import datetime, timedelta, timezone

HOME = os.path.expanduser("~")
RANGES = [7, 30, 90, 0]  # 0 = all
PROVIDER_NAMES = {
    "opencode": "OpenCode",
    "codex": "Codex",
    "antigravity": "Antigravity",
    "claude": "Claude Code",
    "gemini": "Gemini",
}


def parse_iso(s):
    if not s:
        return None
    try:
        return datetime.fromisoformat(s.replace("Z", "+00:00"))
    except Exception:
        return None


def bucket_empty():
    return {
        "day": "",
        "provider": "",
        "model": "",
        "uncached": 0,
        "cached": 0,
        "cacheWrite": 0,
        "output": 0,
        "reasoning": 0,
        "cost": 0.0,
        "cacheSavings": 0.0,
        "sessions": 0,
    }


# ---------------------------------------------------------------- candidates

def home_label(path):
    return "cuenta2" if "cuenta2" in path else "main"


def classify_account(source_path, fallback):
    """Which account a transcript dir belongs to (Antigravity has two)."""
    p = source_path or ""
    if "cuenta2" in p or "agy-cuenta2" in p:
        return "cuenta2"
    if "t3home/" in p or ".gemini/antigravity" in p:
        return "main"
    return fallback


def t3_summary_candidates():
    """Yield (readAt, summary_dict, home_label) from every T3 home's cache."""
    paths = sorted(glob.glob(os.path.join(HOME, "Datos", "t3home*", "userdata", "usage-summary-cache-v1.json")))
    for path in paths:
        try:
            with open(path) as f:
                data = json.load(f)
        except Exception:
            continue
        best = None
        for entry in data.get("entries", []):
            s = entry.get("summary") or {}
            read_at = parse_iso(s.get("readAt")) or datetime.min.replace(tzinfo=timezone.utc)
            if best is None or read_at > best[0]:
                best = (read_at, s, home_label(path))
        if best:
            yield best


def buckets_from_t3(summary, account="main"):
    out = []
    for b in summary.get("buckets", []):
        t = b.get("totals", {})
        provider = b.get("provider", "")
        out.append({
            "day": b.get("day", ""),
            "provider": provider,
            "account": classify_account(b.get("sourcePath", ""), account) if provider == "antigravity" else "",
            "sourcePath": b.get("sourcePath", ""),
            "model": b.get("model", ""),
            "uncached": int(t.get("uncachedInputTokens", 0) or 0),
            "cached": int(t.get("cachedInputTokens", 0) or 0),
            "cacheWrite": int(t.get("cacheCreationTokens", 0) or 0),
            "output": int(t.get("outputTokens", 0) or 0),
            "reasoning": int(t.get("reasoningTokens", 0) or 0),
            "cost": float(b.get("costUsd", 0) or 0),
            "cacheSavings": float(b.get("cacheSavingsUsd", 0) or 0),
            "sessions": int(b.get("sessions", 0) or 0),
        })
    return out


def provider_sessions_from_t3(summary, account="main"):
    """Distinct sessions per (provider, account) (exact, for the ALL range)."""
    seen = {}
    for src in summary.get("sources", []):
        fp = src.get("fingerprint") or {}
        prov = fp.get("provider", "")
        n = int(src.get("distinctSessions", 0) or 0)
        if prov and n:
            acct = classify_account(fp.get("resolvedHomePath", ""), account) if prov == "antigravity" else ""
            seen[(prov, acct)] = seen.get((prov, acct), 0) + n
    return seen


# ---------------------------------------------------------------- direct scans

def local_day(ts_seconds):
    return datetime.fromtimestamp(ts_seconds).strftime("%Y-%m-%d")


def buckets_from_opencode_db():
    db = os.path.join(HOME, ".local", "share", "opencode", "opencode.db")
    if not os.path.exists(db):
        return []
    out = []
    try:
        con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
        rows = con.execute(
            "SELECT session_id, data FROM message WHERE data LIKE '%\"role\":\"assistant\"%'"
        ).fetchall()
        con.close()
    except Exception:
        return []
    agg = {}
    seen_sessions = defaultdict(set)
    for session_id, raw in rows:
        try:
            d = json.loads(raw)
        except Exception:
            continue
        tok = d.get("tokens") or {}
        cache = tok.get("cache") or {}
        created = ((d.get("time") or {}).get("created") or 0) / 1000.0
        if not created:
            continue
        day = local_day(created)
        model = d.get("modelID", "") or ""
        key = (day, model)
        b = agg.setdefault(key, bucket_empty())
        b.update(day=day, provider="opencode", model=model)
        b["uncached"] += int(tok.get("input", 0) or 0)
        b["cached"] += int(cache.get("read", 0) or 0)
        b["cacheWrite"] += int(cache.get("write", 0) or 0)
        b["output"] += int(tok.get("output", 0) or 0)
        b["reasoning"] += int(tok.get("reasoning", 0) or 0)
        b["cost"] += float(d.get("cost", 0) or 0)
        seen_sessions[key].add(session_id)
    for key, b in agg.items():
        b["sessions"] = len(seen_sessions[key])
        out.append(b)
    return out


def scan_codex():
    """Returns (buckets, last_rate_limits_or_None)."""
    files = glob.glob(os.path.join(HOME, ".codex", "sessions", "**", "*.jsonl"), recursive=True)
    agg = {}
    last_limits = None
    for path in files:
        prev = None
        model = ""
        session_day_counts = defaultdict(set)
        try:
            lines = open(path, encoding="utf-8", errors="ignore")
        except Exception:
            continue
        with lines:
            for line in lines:
                if '"token_count"' not in line:
                    # turn_context carries the model; cheap to catch here
                    if '"turn_context"' in line and not model:
                        try:
                            p = (json.loads(line).get("payload") or {})
                            model = p.get("model", "") or ""
                        except Exception:
                            pass
                    continue
                try:
                    rec = json.loads(line)
                except Exception:
                    continue
                payload = rec.get("payload") or {}
                if payload.get("type") != "token_count":
                    continue
                info = payload.get("info") or {}
                total = info.get("total_token_usage") or {}
                cur = {
                    "input": int(total.get("input_tokens", 0) or 0),
                    "cached": int(total.get("cached_input_tokens", 0) or 0),
                    "cacheWrite": int(total.get("cache_write_input_tokens", 0) or 0),
                    "output": int(total.get("output_tokens", 0) or 0),
                    "reasoning": int(total.get("reasoning_output_tokens", 0) or 0),
                }
                rl = payload.get("rate_limits") or rec.get("rate_limits")
                if rl:
                    last_limits = rl
                ts = parse_iso(rec.get("timestamp", ""))
                if prev is None or ts is None:
                    prev = cur
                    continue
                day = ts.astimezone().strftime("%Y-%m-%d")
                key = (day, model or "codex")
                b = agg.setdefault(key, bucket_empty())
                b.update(day=day, provider="codex", model=model or "codex")
                b["uncached"] += max(0, cur["input"] - cur["cached"] - prev["input"] + prev["cached"])
                b["cached"] += max(0, cur["cached"] - prev["cached"])
                b["cacheWrite"] += max(0, cur["cacheWrite"] - prev["cacheWrite"])
                b["output"] += max(0, cur["output"] - prev["output"])
                b["reasoning"] += max(0, cur["reasoning"] - prev["reasoning"])
                session_day_counts[key].add(path)
                prev = cur
        for key, paths in session_day_counts.items():
            if key in agg:
                agg[key]["sessions"] = len(paths)
    return list(agg.values()), last_limits


def buckets_from_claude():
    files = glob.glob(os.path.join(HOME, ".claude", "projects", "**", "*.jsonl"), recursive=True)
    agg = {}
    seen = defaultdict(set)
    for path in files:
        try:
            lines = open(path, encoding="utf-8", errors="ignore")
        except Exception:
            continue
        with lines:
            for line in lines:
                if '"usage"' not in line:
                    continue
                try:
                    rec = json.loads(line)
                except Exception:
                    continue
                msg = rec.get("message") or {}
                usage = msg.get("usage") or {}
                if not usage:
                    continue
                ts = parse_iso(rec.get("timestamp", ""))
                if ts is None:
                    continue
                day = ts.astimezone().strftime("%Y-%m-%d")
                model = msg.get("model", "") or "claude"
                key = (day, model)
                b = agg.setdefault(key, bucket_empty())
                b.update(day=day, provider="claude", model=model)
                b["uncached"] += int(usage.get("input_tokens", 0) or 0)
                b["cached"] += int(usage.get("cache_read_input_tokens", 0) or 0)
                b["cacheWrite"] += int(usage.get("cache_creation_input_tokens", 0) or 0)
                b["output"] += int(usage.get("output_tokens", 0) or 0)
                if rec.get("sessionId"):
                    seen[key].add(rec["sessionId"])
    for key, b in agg.items():
        b["sessions"] = len(seen[key])
        # cost is priced by T3's rates; direct scan has no price table, leave 0.
    return list(agg.values())


# ---------------------------------------------------------------- limits

KIND_DEFAULT_MINS = {"session": 300, "weekly": 10080, "monthly": 43200}


def enrich_window(provider, provider_name, w, checked_at):
    used = float(w.get("usedPercent", 0) or 0)
    resets = parse_iso(w.get("resetsAt", ""))
    mins = w.get("windowDurationMins") or KIND_DEFAULT_MINS.get(w.get("kind", ""), 0)
    now = datetime.now(timezone.utc)
    pace = None
    reset_in = None
    if resets and mins:
        start = resets - timedelta(minutes=float(mins))
        if start <= now < resets:
            pace = round((now - start).total_seconds() / (float(mins) * 60) * 100, 2)
        reset_in = max(0, int((resets - now).total_seconds() // 60))
    return {
        "provider": provider,
        "providerName": provider_name,
        "id": w.get("id", ""),
        "label": w.get("label", "") or w.get("id", ""),
        "kind": w.get("kind", ""),
        "usedPercent": round(used, 2),
        "remainingPercent": round(max(0.0, 100.0 - used), 2),
        "resetsAt": w.get("resetsAt", ""),
        "windowMins": int(mins or 0),
        "pacePercent": pace,
        "resetInMins": reset_in,
        "checkedAt": checked_at or "",
    }


def limits_from_t3_caches():
    out = []
    seen = {}
    for path in sorted(glob.glob(os.path.join(HOME, "Datos", "t3home*", "caches", "*.json"))):
        try:
            with open(path) as f:
                d = json.load(f)
        except Exception:
            continue
        if not isinstance(d, dict):
            continue
        ul = d.get("usageLimits") or {}
        windows = ul.get("windows") or []
        if not windows:
            continue
        stem = os.path.basename(path)[:-5].lower()
        provider = {
            "opencode": "opencode",
            "antigravity": "antigravity",
            "codex": "codex",
            "claudeagent": "claude",
        }.get(stem, stem)
        acct = home_label(path) if provider == "antigravity" else ""
        name = PROVIDER_NAMES.get(provider, d.get("displayName") or provider)
        if provider == "antigravity" and acct == "cuenta2":
            name = "Antigravity cuenta2"
        checked = ul.get("checkedAt", "")
        checked_dt = parse_iso(checked)
        for w in windows:
            enriched = enrich_window(provider, name, w, checked)
            enriched["account"] = acct
            # Antigravity: keep both accounts. Others (same shared paths in
            # every T3 home): dedupe identical windows across homes.
            key = (provider, acct, enriched["id"]) if provider == "antigravity" else (
                provider, enriched["id"], w.get("label", ""))
            prev = seen.get(key)
            if prev is None or (checked_dt and prev[0] and checked_dt > prev[0]):
                seen[key] = (checked_dt, enriched)
    out = [v[1] for v in seen.values()]
    out.sort(key=lambda x: (x["provider"], 0 if x.get("account", "") in ("", "main") else 1, x["label"]))
    return out


def codex_limits_from_sessions(rl):
    if not rl:
        return []
    out = []
    for slot in ("primary", "secondary"):
        w = rl.get(slot)
        if not w:
            continue
        mins = w.get("window_minutes") or 0
        kind = "session" if mins and mins <= 300 else ("weekly" if mins and mins <= 10080 else "monthly")
        resets_at = ""
        if w.get("resets_at"):
            try:
                resets_at = datetime.fromtimestamp(float(w["resets_at"]), tz=timezone.utc).isoformat()
            except Exception:
                resets_at = ""
        out.append(enrich_window("codex", "Codex", {
            "id": f"codex-{slot}",
            "label": f"Codex · {kind.capitalize()}",
            "kind": kind,
            "usedPercent": w.get("used_percent", 0),
            "resetsAt": resets_at,
            "windowDurationMins": mins,
        }, ""))
    return out


# ---------------------------------------------------------------- aggregation

def tokens_of(b):
    # T3 "processed tokens": uncached + cached + output (reasoning ⊆ output).
    return b["uncached"] + b["cached"] + b["output"]


def aggregate(buckets, days, max_day, provider_sessions_exact=None):
    if days:
        start = max_day - timedelta(days=days - 1)
        rows = [b for b in buckets if b["day"] >= start.strftime("%Y-%m-%d")]
        first_day, last_day = start, max_day
    else:
        rows = buckets
        days_list = sorted({b["day"] for b in buckets if b["day"]})
        first_day = datetime.strptime(days_list[0], "%Y-%m-%d").date() if days_list else max_day
        last_day = max_day

    cost = sum(b["cost"] for b in rows)
    tokens = sum(tokens_of(b) for b in rows)
    sessions = sum(b["sessions"] for b in rows)
    savings = sum(b["cacheSavings"] for b in rows)
    inp = sum(b["uncached"] for b in rows)
    cached = sum(b["cached"] for b in rows)
    output = sum(b["output"] for b in rows)

    providers = {}
    models = {}
    daily_map = {}
    for b in rows:
        acct = b.get("account", "") or ""
        pid = (b["provider"] or "other") + (("#2") if b["provider"] == "antigravity" and acct == "cuenta2" else "")
        pname = PROVIDER_NAMES.get(b["provider"], b["provider"] or "Other")
        if b["provider"] == "antigravity" and acct == "cuenta2":
            pname = "Antigravity cuenta2"
        p = providers.setdefault(pid, {
            "id": pid,
            "name": pname,
            "cost": 0.0, "tokens": 0, "sessions": 0, "input": 0, "cached": 0, "output": 0,
        })
        p["cost"] += b["cost"]
        p["tokens"] += tokens_of(b)
        p["sessions"] += b["sessions"]
        p["input"] += b["uncached"]
        p["cached"] += b["cached"]
        p["output"] += b["output"]

        mkey = (b["provider"], b["model"])
        m = models.setdefault(mkey, {
            "provider": b["provider"], "id": mkey[0],
            "name": PROVIDER_NAMES.get(mkey[0], mkey[0]),
            "model": b["model"], "cost": 0.0, "tokens": 0,
        })
        m["cost"] += b["cost"]
        m["tokens"] += tokens_of(b)

        d = daily_map.setdefault(b["day"], {"day": b["day"], "cost": 0.0, "tokens": 0})
        d["cost"] += b["cost"]
        d["tokens"] += tokens_of(b)

    if not days and provider_sessions_exact:
        for p in providers.values():
            base = p["id"][:-2] if p["id"].endswith("#2") else p["id"]
            acct = "cuenta2" if p["id"].endswith("#2") else ("main" if base == "antigravity" else "")
            exact = provider_sessions_exact.get((base, acct))
            if exact:
                p["sessions"] = exact
        sessions = sum(p["sessions"] for p in providers.values())

    daily = []
    cur = first_day
    while cur <= last_day:
        ds = cur.strftime("%Y-%m-%d")
        daily.append(daily_map.get(ds, {"day": ds, "cost": 0.0, "tokens": 0}))
        cur += timedelta(days=1)

    prov_list = sorted(providers.values(), key=lambda p: -(p["cost"] + p["tokens"] / 1e9))
    model_list = sorted(models.values(), key=lambda m: -(m["cost"] + m["tokens"] / 1e9))[:8]

    return {
        "days": days,
        "cost": round(cost, 2),
        "tokens": tokens,
        "sessions": sessions,
        "cacheSavings": round(savings, 2),
        "input": inp,
        "cached": cached,
        "output": output,
        "providers": prov_list,
        "models": model_list,
        "daily": daily,
    }


def main():
    now = datetime.now(timezone.utc)
    buckets = []
    source = "none"
    read_at = None
    exact_sessions = None

    candidates = list(t3_summary_candidates())
    if candidates:
        # Merge every T3 home (both agy accounts), deduping buckets that
        # come from shared transcript dirs (OpenCode DB, ~/.codex, …).
        seen_keys = set()
        exact_sessions = {}
        for cand_read_at, summary, acct in candidates:
            if read_at is None or cand_read_at > read_at:
                read_at = cand_read_at
            for k, v in provider_sessions_from_t3(summary, acct).items():
                exact_sessions[k] = exact_sessions.get(k, 0) + v
            for b in buckets_from_t3(summary, acct):
                key = (b["day"], b["provider"], b["model"], b["sourcePath"],
                       b["uncached"], b["cached"], b["output"], b["cost"], b["sessions"])
                if key in seen_keys:
                    continue
                seen_keys.add(key)
                buckets.append(b)
        # Exact sessions: dedupe by resolved transcript dir first (shared
        # dirs appear in every home's summary), then sum per provider/account.
        by_path = {}
        for cand_read_at, summary, acct in candidates:
            for src in summary.get("sources", []):
                fp = src.get("fingerprint") or {}
                prov = fp.get("provider", "")
                rpath = fp.get("resolvedHomePath", "")
                n = int(src.get("distinctSessions", 0) or 0)
                if not prov or not n:
                    continue
                skey = (prov, rpath)
                if skey not in by_path or n > by_path[skey][1]:
                    key_acct = classify_account(rpath, acct) if prov == "antigravity" else ""
                    by_path[skey] = ((prov, key_acct), n)
        exact_sessions = {}
        for (prov, key_acct), n in by_path.values():
            exact_sessions[(prov, key_acct)] = exact_sessions.get((prov, key_acct), 0) + n
        source = "t3cache"

    codex_rl = None
    if not buckets:
        buckets = buckets_from_opencode_db() + buckets_from_claude()
        direct, codex_rl = scan_codex()
        buckets += direct
        source = "direct"
    else:
        # Cheap Codex limit fallback only when T3 reports no Codex windows.
        pass

    limits = limits_from_t3_caches()
    if codex_rl is None and not any(l["provider"] == "codex" for l in limits):
        _, codex_rl = scan_codex()
        if codex_rl:
            limits += codex_limits_from_sessions(codex_rl)
            if source == "t3cache":
                source = "t3cache+codex"

    days_present = [b["day"] for b in buckets if b["day"]]
    if days_present:
        max_day = datetime.strptime(max(days_present), "%Y-%m-%d").date()
    else:
        max_day = now.date()

    ranges = {}
    for r in RANGES:
        ranges[str(r)] = aggregate(buckets, r, max_day, exact_sessions if r == 0 else None)

    # The panel's "updated" label refers to the LIMITS data, whose real
    # check time is each window's checkedAt (when T3 last fetched that
    # provider) — not read_at, which is only when T3 last rebuilt its
    # usage-summary cache and can lag hours behind fresh limit checks.
    checked_dts = [parse_iso(lim.get("checkedAt", "")) for lim in limits]
    checked_dts = [d for d in checked_dts if d is not None]
    limits_checked_at = max(checked_dts) if checked_dts else None

    shown_at = limits_checked_at or read_at
    stale = True
    if shown_at:
        stale = (now - shown_at).total_seconds() > 24 * 3600

    # Group limits per provider/account for the panel's Limits page.
    limit_groups = []
    group_idx = {}
    for lim in limits:
        gkey = (lim["provider"], lim.get("account", ""))
        if gkey not in group_idx:
            group_idx[gkey] = len(limit_groups)
            cid = lim["provider"] + ("#2" if lim.get("account") == "cuenta2" else "")
            limit_groups.append({
                "id": cid,
                "name": lim["providerName"],
                "windows": [],
            })
        limit_groups[group_idx[gkey]]["windows"].append(lim)

    print(json.dumps({
        "generatedAt": now.isoformat(),
        "source": source,
        "readAt": read_at.isoformat() if read_at else "",
        "limitsCheckedAt": limits_checked_at.isoformat() if limits_checked_at else "",
        "stale": stale,
        "ranges": ranges,
        "limits": limits,
        "limitGroups": limit_groups,
        "hasData": bool(buckets),
    }))


if __name__ == "__main__":
    main()
