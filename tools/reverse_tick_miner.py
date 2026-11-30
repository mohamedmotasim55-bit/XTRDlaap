#!/usr/bin/env python3
"""Reverse tick miner for XAUUSD.m.

Scans the raw tape and answers one question: how often does a 70-point target
beat a 35-point stop inside 30 seconds, net of the live spread, and what does
the tape look like in the ticks *before* those bursts?

Usage:
    python tools/reverse_tick_miner.py /tmp/ticks/xau-ticks/xau_ticks.csv
"""
from __future__ import annotations

import sys
from collections import deque

import numpy as np

POINT = 0.01          # XAUUSD.m, 2 digits
TP_PTS = 70.0
SL_PTS = 35.0
WINDOW_MS = 30_000
HORIZON_TICKS = 500   # pruning horizon, ~30 s of busy gold ticks


def load(path: str):
    raw = np.loadtxt(path, delimiter=",", skiprows=1, dtype=np.float64)
    t = raw[:, 0]
    bid = raw[:, 1]
    ask = raw[:, 2]
    keep = (ask >= bid) & (bid > 0)
    return t[keep], bid[keep], ask[keep]


def rolling_extreme(values: np.ndarray, k: int, is_max: bool) -> np.ndarray:
    """Rolling max/min over the next k samples (index i .. i+k-1)."""
    n = len(values)
    out = np.empty(n)
    dq: deque[int] = deque()
    for i in range(n - 1, -1, -1):
        while dq and dq[0] >= i + k:
            dq.popleft()
        if is_max:
            while dq and values[dq[-1]] <= values[i]:
                dq.pop()
        else:
            while dq and values[dq[-1]] >= values[i]:
                dq.pop()
        dq.append(i)
        out[i] = values[dq[0]]
    return out


def resolve(t, bid, ask, i, j, side):
    """First-touch race for one entry. Returns +1 win, -1 loss, 0 timeout."""
    if side > 0:
        entry = ask[i]
        tp = entry + TP_PTS * POINT
        sl = entry - SL_PTS * POINT
        seg = bid[i + 1:j]
        up = np.flatnonzero(seg >= tp)
        dn = np.flatnonzero(seg <= sl)
        best = seg.max() if seg.size else -1e18
    else:
        entry = bid[i]
        tp = entry - TP_PTS * POINT
        sl = entry + SL_PTS * POINT
        seg = ask[i + 1:j]
        up = np.flatnonzero(seg <= tp)
        dn = np.flatnonzero(seg >= sl)
        best = seg.min() if seg.size else 1e18
    first_up = up[0] if up.size else 10 ** 9
    first_dn = dn[0] if dn.size else 10 ** 9
    if first_up == first_dn == 10 ** 9:
        return 0
    return 1 if first_up < first_dn else -1


def build_m1(t, bid, ask):
    mid = (bid + ask) * 0.5
    minute = (t // 60000).astype(np.int64)
    change = np.flatnonzero(np.diff(minute)) + 1
    starts = np.concatenate(([0], change))
    ends = np.concatenate((change, [len(mid)]))
    o = mid[starts]
    h = np.maximum.reduceat(mid, starts)
    l = np.minimum.reduceat(mid, starts)
    c = mid[ends - 1]
    vol = np.diff(np.concatenate((starts, [len(mid)])))
    return minute[starts], o, h, l, c, vol


def features(t, bid, ask, mid, i, m1_idx, bars, bar_starts):
    """Causal pre-entry fingerprint: only data known at tick i is used.

    The forming M1 bar is rebuilt from the ticks seen so far, never from its
    finished high/low/close, so nothing leaks from the future.
    """
    _, o, h, l, c, vol = bars
    b = m1_idx[i]
    px = ask[i]
    bs = bar_starts[b]

    def back_ms(ms):
        j = np.searchsorted(t, t[i] - ms, side="left")
        return i - j

    n1 = back_ms(1000)
    n5 = back_ms(5000)
    n10 = min(10, i)
    d1 = (bid[i] - bid[i - n1]) / POINT if n1 > 0 else 0.0
    d5 = (bid[i] - bid[i - n5]) / POINT if n5 > 0 else 0.0
    d10 = (bid[i] - bid[i - n10]) / POINT if n10 > 0 else 0.0

    steps = np.diff(bid[max(0, i - 20):i + 1])
    run = 0
    for s in steps[::-1]:
        if s == 0:
            break
        if run == 0:
            run = 1 if s > 0 else -1
        elif (s > 0) == (run > 0):
            run += int(np.sign(s))
        else:
            break

    seg = mid[bs:i + 1]
    p_open = seg[0]
    p_high = seg.max()
    p_low = seg.min()
    p_close = seg[-1]
    rng = max(p_high - p_low, POINT)
    body = (p_close - p_open) / POINT
    pos_in_bar = (px - p_low) / rng
    dist_high = (p_high - px) / POINT
    dist_low = (px - p_low) / POINT

    prev_range = (h[b - 1] - l[b - 1]) / POINT if b > 0 else 0.0
    prev_body = (c[b - 1] - o[b - 1]) / POINT if b > 0 else 0.0
    bar_progress = (t[i] - t[bs]) / 60000.0

    #--- M5 built from the forming five minutes only
    b5_first = max(0, b - 4)
    m5_start = bar_starts[b5_first]
    seg5 = mid[m5_start:i + 1]
    h5 = seg5.max()
    l5 = seg5.min()

    return {
        "ticks_1s": n1,
        "ticks_5s": n5,
        "disp_1s": d1,
        "disp_5s": d5,
        "disp_10t": d10,
        "run": run,
        "spread": (ask[i] - bid[i]) / POINT,
        "body_pts": body,
        "bar_range": rng / POINT,
        "pos_in_bar": pos_in_bar,
        "dist_high": dist_high,
        "dist_low": dist_low,
        "prev_range": prev_range,
        "prev_body": prev_body,
        "bar_progress": bar_progress,
        "dist_m5_high": (h5 - px) / POINT,
        "dist_m5_low": (px - l5) / POINT,
        "hour": int((t[i] // 3600000) % 24),
        "minute": int((t[i] // 60000) % 60),
        "bar_vol": float(vol[b]),
    }


def stats(pnl: np.ndarray) -> dict:
    wins = pnl[pnl > 0]
    losses = pnl[pnl <= 0]
    gp = wins.sum()
    gl = -losses.sum()
    return {
        "n": len(pnl),
        "wr": 100.0 * len(wins) / len(pnl) if len(pnl) else 0.0,
        "pf": (gp / gl) if gl > 0 else float("inf"),
        "net": pnl.sum(),
        "avg": pnl.mean() if len(pnl) else 0.0,
    }


def rule_report(name, mask, pnl, days):
    if mask.sum() < 30:
        return None
    s = stats(pnl[mask])
    s["name"] = name
    s["per_day"] = s["n"] / days
    return s


def main() -> int:
    path = sys.argv[1]
    t, bid, ask = load(path)
    n = len(t)
    span_days = (t[-1] - t[0]) / 86_400_000.0
    print(f"ticks={n:,}  span={span_days:.2f} days  "
          f"spread avg={(ask - bid).mean() / POINT:.1f} pts  "
          f"ticks/s avg={n / (span_days * 86400):.2f}")

    j_idx = np.searchsorted(t, t + WINDOW_MS, side="right")

    rmax = rolling_extreme(bid, HORIZON_TICKS, True)
    rmin = rolling_extreme(ask, HORIZON_TICKS, False)

    long_cand = np.flatnonzero(rmax >= ask + TP_PTS * POINT)
    short_cand = np.flatnonzero(rmin <= bid - TP_PTS * POINT)
    print(f"candidates: long={len(long_cand):,}  short={len(short_cand):,}")

    bars = build_m1(t, bid, ask)
    minute_starts = bars[0]
    m1_idx = np.searchsorted(minute_starts, (t // 60000).astype(np.int64), side="right") - 1
    bar_starts = np.searchsorted((t // 60000).astype(np.int64), minute_starts, side="left")
    mid = (bid + ask) * 0.5

    rows = []
    for side, cands in ((1, long_cand), (-1, short_cand)):
        for i in cands:
            j = j_idx[i]
            if j <= i + 1:
                continue
            out = resolve(t, bid, ask, i, j, side)
            if out == 0:
                continue
            f = features(t, bid, ask, mid, i, m1_idx, bars, bar_starts)
            f["_b"] = float(m1_idx[i])
            f["side"] = side
            f["win"] = 1 if out > 0 else 0
            f["pnl"] = TP_PTS * 0.01 if out > 0 else -SL_PTS * 0.01
            rows.append(f)

    if not rows:
        print("no resolved opportunities")
        return 1

    np.savez_compressed("/tmp/xau_mined_rows.npz",
                        bars_o=bars[1], bars_h=bars[2], bars_l=bars[3],
                        bars_c=bars[4], bars_vol=bars[5],
                        bar_index=np.array([r["_b"] for r in rows], dtype=np.float64),
                        **{k: np.array([r[k] for r in rows], dtype=np.float64) for k in rows[0]})

    keys = list(rows[0].keys())
    data = {k: np.array([r[k] for r in rows], dtype=np.float64) for k in keys}
    pnl = data["pnl"]
    win = data["win"]
    days = max(span_days, 1.0)

    base = stats(pnl)
    print("\n" + "=" * 78)
    print(f"ALL RESOLVED OPPORTUNITIES: {base['n']:,} in {days:.1f} days "
          f"({base['n'] / days:.0f}/day)")
    print(f"  win rate {base['wr']:.1f}%   PF {base['pf']:.2f}   net {base['net']:+.2f} USD "
          f"(0.01 lot)   avg {base['avg']:+.3f}/trade")
    print("=" * 78)

    print("\nWINNERS vs LOSERS (means)")
    print(f"{'feature':<16}{'winners':>12}{'losers':>12}{'delta':>12}")
    for k in keys:
        if k in ("win", "pnl", "side", "_b"):
            continue
        w = data[k][win == 1].mean()
        l = data[k][win == 0].mean()
        print(f"{k:<16}{w:>12.3f}{l:>12.3f}{w - l:>+12.3f}")

    for side, label in ((1, "LONG"), (-1, "SHORT")):
        m = data["side"] == side
        if m.sum():
            s = stats(pnl[m])
            print(f"\n{label}: n={s['n']:,}  WR={s['wr']:.1f}%  PF={s['pf']:.2f}  net={s['net']:+.2f}")

    # ---- greedy threshold rule search
    feats = [k for k in keys if k not in ("win", "pnl", "side", "hour", "minute", "_b")]
    best_rules = []
    for k in feats:
        v = data[k]
        for q in (0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9):
            thr = np.quantile(v, q)
            for op in (">=", "<="):
                mask = (v >= thr) if op == ">=" else (v <= thr)
                r = rule_report(f"{k} {op} {thr:.3f}", mask, pnl, days)
                if r:
                    best_rules.append(r)
    best_rules.sort(key=lambda r: (r["wr"], r["pf"]), reverse=True)
    print("\nTOP SINGLE-FEATURE RULES (by win rate, n>=30)")
    print(f"{'rule':<40}{'n':>7}{'/day':>7}{'WR%':>7}{'PF':>7}{'net':>9}")
    for r in best_rules[:8]:
        print(f"{r['name']:<40}{r['n']:>7.0f}{r['per_day']:>7.0f}{r['wr']:>7.1f}{r['pf']:>7.2f}{r['net']:>+9.2f}")

    # ---- two-condition refinement on the best three seeds
    print("\nTWO-CONDITION RULES")
    print(f"{'rule':<62}{'n':>7}{'/day':>7}{'WR%':>7}{'PF':>7}{'net':>9}")
    combos = []
    for seed in best_rules[:3]:
        k1, op1, thr1 = seed["name"].split(" ")
        thr1 = float(thr1)
        m1 = (data[k1] >= thr1) if op1 == ">=" else (data[k1] <= thr1)
        for k in feats:
            if k == k1:
                continue
            v = data[k]
            for q in (0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9):
                thr = np.quantile(v, q)
                for op in (">=", "<="):
                    m2 = (v >= thr) if op == ">=" else (v <= thr)
                    r = rule_report(f"{seed['name']} & {k} {op} {thr:.3f}", m1 & m2, pnl, days)
                    if r:
                        combos.append(r)
    combos.sort(key=lambda r: (r["wr"], r["pf"]), reverse=True)
    for r in combos[:10]:
        print(f"{r['name']:<62}{r['n']:>7.0f}{r['per_day']:>7.0f}{r['wr']:>7.1f}{r['pf']:>7.2f}{r['net']:>+9.2f}")

    good = [r for r in combos if r["wr"] > 65.0 and r["pf"] > 1.5 and r["n"] >= 100]
    print("\n" + "=" * 78)
    if good:
        print(f"RULES MEETING WR>65% AND PF>1.5 (n>=100): {len(good)}")
        for r in good[:5]:
            print(f"  {r['name']}  ->  WR {r['wr']:.1f}%  PF {r['pf']:.2f}  "
                  f"{r['n']:.0f} trades ({r['per_day']:.0f}/day)  net {r['net']:+.2f}")
    else:
        print("NO RULE REACHED WR>65% AND PF>1.5 with n>=100 on this sample.")
    print("=" * 78)
    return 0


if __name__ == "__main__":
    sys.exit(main())
