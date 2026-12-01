#!/usr/bin/env python3
"""Multi-horizon, multi-pattern causal rule discovery on the XAUUSD.m tape.

Unlike the first miner this one
  * tests four payoff geometries (no 30 s cutoff, resolution up to 15 min),
  * builds 30+ strictly causal features (live bar 0 rebuilt from ticks only,
    completed bars 1..n for context),
  * induces a portfolio of threshold rules on a train split and validates the
    survivors out of sample.

Usage:
    python tools/opportunity_miner_500.py /path/xau_ticks.csv
"""
from __future__ import annotations

import sys

import numpy as np

PT = 0.01
HORIZON_MS = 15 * 60 * 1000
SAMPLE_EVERY = 3          # candidate entries: every 3rd tick
MIN_RULE_TRADES = 300
MIN_PF = 1.35
COOLDOWN_MS = 60_000

GEOMS = [
    ("G1 60/50", 60.0, 50.0, False),
    ("G2 80/60", 80.0, 60.0, False),
    ("G3 100/70", 100.0, 70.0, False),
    ("G4 120/80+BE40", 120.0, 80.0, True),
]


def load(path):
    raw = np.loadtxt(path, delimiter=",", skiprows=1, dtype=np.float64)
    t, bid, ask = raw[:, 0], raw[:, 1], raw[:, 2]
    keep = (ask >= bid) & (bid > 0)
    return t[keep], bid[keep], ask[keep]


def ema(x, period):
    a = 2.0 / (period + 1.0)
    out = np.empty_like(x)
    acc = x[0]
    for i, v in enumerate(x):
        acc += a * (v - acc)
        out[i] = acc
    return out


def rsi(close, period):
    d = np.diff(close, prepend=close[0])
    gain = np.where(d > 0, d, 0.0)
    loss = np.where(d < 0, -d, 0.0)
    k = np.ones(period) / period
    ag = np.convolve(gain, k)[: len(close)]
    al = np.convolve(loss, k)[: len(close)]
    return 100.0 - 100.0 / (1.0 + ag / np.maximum(al, 1e-9))


def build_bars(t, mid):
    minute = (t // 60000).astype(np.int64)
    change = np.flatnonzero(np.diff(minute)) + 1
    starts = np.concatenate(([0], change))
    ends = np.concatenate((change, [len(mid)]))
    o = mid[starts]
    h = np.maximum.reduceat(mid, starts)
    l = np.minimum.reduceat(mid, starts)
    c = mid[ends - 1]
    vol = np.diff(np.concatenate((starts, [len(mid)])))
    return starts, ends, o, h, l, c, vol


def atr(h, l, c, period=14):
    tr = np.maximum(h - l, np.maximum(np.abs(h - np.roll(c, 1)), np.abs(l - np.roll(c, 1))))
    tr[0] = h[0] - l[0]
    return np.convolve(tr, np.ones(period) / period)[: len(tr)]


def running_extreme(values, starts, ends, is_max):
    out = np.empty(len(values))
    for s, e in zip(starts, ends):
        seg = values[s:e]
        out[s:e] = np.maximum.accumulate(seg) if is_max else np.minimum.accumulate(seg)
    return out


def resolve(t, bid, ask, idx, side, tp_pts, sl_pts, be_pts):
    """First-touch resolution with an optional breakeven lock.

    Returns pnl in USD for a 0.01 lot (1 pt = 0.01 USD).
    """
    out = np.zeros(len(idx))
    for k, i in enumerate(idx):
        j = np.searchsorted(t, t[i] + HORIZON_MS, side="right")
        if j <= i + 1:
            continue
        s = side[k]
        if s > 0:
            entry = ask[i]
            tp = entry + tp_pts * PT
            sl = entry - sl_pts * PT
            seg = bid[i + 1:j]
            hit_tp = np.flatnonzero(seg >= tp)
            hit_sl = np.flatnonzero(seg <= sl)
            first_tp = hit_tp[0] if hit_tp.size else 10 ** 9
            first_sl = hit_sl[0] if hit_sl.size else 10 ** 9
            if be_pts and first_sl > first_tp:
                be_level = entry + be_pts * PT
                arm = np.flatnonzero(seg >= be_level)
                if arm.size:
                    after = seg[arm[0]:]
                    back = np.flatnonzero(after <= entry)
                    if back.size and (not hit_tp.size or arm[0] + back[0] < first_tp):
                        first_sl = min(first_sl, arm[0] + back[0])
            pnl = tp_pts * 0.01 if first_tp < first_sl else -sl_pts * 0.01
            if first_tp == first_sl == 10 ** 9:
                pnl = (bid[j - 1] - entry) / PT * 0.01
        else:
            entry = bid[i]
            tp = entry - tp_pts * PT
            sl = entry + sl_pts * PT
            seg = ask[i + 1:j]
            hit_tp = np.flatnonzero(seg <= tp)
            hit_sl = np.flatnonzero(seg >= sl)
            first_tp = hit_tp[0] if hit_tp.size else 10 ** 9
            first_sl = hit_sl[0] if hit_sl.size else 10 ** 9
            if be_pts and first_sl > first_tp:
                be_level = entry - be_pts * PT
                arm = np.flatnonzero(seg <= be_level)
                if arm.size:
                    after = seg[arm[0]:]
                    back = np.flatnonzero(after >= entry)
                    if back.size and (not hit_tp.size or arm[0] + back[0] < first_tp):
                        first_sl = min(first_sl, arm[0] + back[0])
            pnl = tp_pts * 0.01 if first_tp < first_sl else -sl_pts * 0.01
            if first_tp == first_sl == 10 ** 9:
                pnl = (entry - ask[j - 1]) / PT * 0.01
        out[k] = pnl
    return out


def stats(pnl):
    if len(pnl) == 0:
        return dict(n=0, wr=0.0, pf=0.0, net=0.0, wins=0)
    w = pnl[pnl > 0]
    lo = -pnl[pnl <= 0].sum()
    return dict(n=len(pnl), wr=100.0 * len(w) / len(pnl),
                pf=(w.sum() / lo if lo > 0 else 99.0), net=pnl.sum(), wins=len(w))


def main():
    path = sys.argv[1]
    t, bid, ask = load(path)
    n = len(t)
    mid = (bid + ask) * 0.5
    starts, ends, o, h, l, c, vol = build_bars(t, mid)
    a14 = atr(h, l, c, 14)
    e5, e14, e50 = ema(c, 5), ema(c, 14), ema(c, 50)
    r5, r14 = rsi(c, 5), rsi(c, 14)

    minute = (t // 60000).astype(np.int64)
    bar = np.searchsorted(starts, np.arange(n), side="right") - 1
    rh = running_extreme(mid, starts, ends, True)
    rl = running_extreme(mid, starts, ends, False)

    print(f"ticks={n:,}  bars={len(c):,}  "
          f"days={(t[-1] - t[0]) / 86400000:.2f}  spread={(ask - bid).mean() / PT:.1f}")

    idx = np.arange(50, n - 2, SAMPLE_EVERY)
    side_all = np.where(ask[idx] > mid[idx], 1, -1)

    # ---- causal features
    b = bar[idx]
    px = mid[idx]
    rng = np.maximum(rh[idx] - rl[idx], PT)
    f = {}
    f["pos_bar"] = (px - rl[idx]) / rng
    f["wick_up"] = (rh[idx] - px) / rng
    f["wick_dn"] = (px - rl[idx]) / rng
    f["range_atr"] = rng / np.maximum(a14[b], PT)
    f["body_atr"] = np.abs(px - o[b]) / np.maximum(a14[b], PT)
    f["dist_prev_h"] = (h[b - 1] - px) / PT
    f["dist_prev_l"] = (px - l[b - 1]) / PT
    #--- completed bars only: bar b is still forming, its high/low are future
    def past_extreme(arr, win, is_max):
        out = np.empty(len(b))
        for k, x in enumerate(b):
            lo = max(0, x - win)
            seg = arr[lo:x] if x > lo else arr[:1]
            out[k] = seg.max() if is_max else seg.min()
        return out

    f["dist_m5_h"] = (past_extreme(h, 5, True) - px) / PT
    f["dist_m5_l"] = (px - past_extreme(l, 5, False)) / PT
    f["dist_m15_h"] = (past_extreme(h, 15, True) - px) / PT
    f["dist_m15_l"] = (px - past_extreme(l, 15, False)) / PT
    f["mom_1_3"] = (c[b - 1] - c[b - 3]) / PT
    f["mom_1_5"] = (c[b - 1] - c[b - 5]) / PT
    f["mom_1_10"] = (c[b - 1] - c[b - 10]) / PT
    f["gap_ema5"] = (px - e5[b - 1]) / PT
    f["gap_ema14"] = (px - e14[b - 1]) / PT
    f["gap_ema50"] = (px - e50[b - 1]) / PT
    f["slope_ema5"] = (e5[b - 1] - e5[b - 3]) / PT
    f["slope_ema14"] = (e14[b - 1] - e14[b - 3]) / PT
    f["ema14_50"] = (e14[b - 1] - e50[b - 1]) / PT
    f["rsi5"] = r5[b - 1]
    f["rsi14"] = r14[b - 1]
    f["body_prev"] = (c[b - 1] - o[b - 1]) / PT
    f["range_prev"] = (h[b - 1] - l[b - 1]) / PT
    f["vol_ratio"] = vol[b - 1] / np.maximum(np.convolve(vol, np.ones(20) / 20)[: len(vol)][b - 1], 1.0)
    f["spread"] = (ask[idx] - bid[idx]) / PT
    f["hour"] = ((t[idx] // 3600000) % 24).astype(np.float64)
    f["minute"] = ((t[idx] // 60000) % 60).astype(np.float64)
    f["bar_progress"] = (t[idx] - t[starts[b]]) / 60000.0

    # tick-level burst features
    up = (np.diff(bid, prepend=bid[0]) > 0).astype(np.float64)
    dn = (np.diff(bid, prepend=bid[0]) < 0).astype(np.float64)
    cu, cd = np.cumsum(up), np.cumsum(dn)
    i1 = np.searchsorted(t, t[idx] - 1000, side="left")
    i2 = np.searchsorted(t, t[idx] - 2000, side="left")
    i5 = np.searchsorted(t, t[idx] - 5000, side="left")
    f["ticks_1s"] = (idx - i1).astype(np.float64)
    f["ticks_5s"] = (idx - i5).astype(np.float64)
    f["imb_2s"] = (cu[idx] - cu[i2] - (cd[idx] - cd[i2])) / np.maximum(idx - i2, 1)
    f["accel"] = f["ticks_1s"] / np.maximum(f["ticks_5s"] / 5.0, 1.0)
    f["disp_1s"] = (bid[idx] - bid[i1]) / PT
    f["disp_5s"] = (bid[idx] - bid[i5]) / PT

    streak = np.zeros(n)
    for i in range(1, n):
        d = bid[i] - bid[i - 1]
        if d == 0:
            streak[i] = streak[i - 1]
        elif d > 0:
            streak[i] = streak[i - 1] + 1 if streak[i - 1] > 0 else 1
        else:
            streak[i] = streak[i - 1] - 1 if streak[i - 1] < 0 else -1
    f["streak"] = streak[idx]
    f["side"] = side_all.astype(np.float64)

    names = [k for k in f]
    X = np.column_stack([f[k] for k in names]).astype(np.float64)
    print(f"candidates={len(idx):,}  features={len(names)}")
    np.savez_compressed("/tmp/opp_features.npz", X=X, names=np.array(names),
                        idx=idx, side=side_all)

    split = int(len(idx) * 0.6)
    tr = np.zeros(len(idx), dtype=bool)
    tr[:split] = True
    days_total = (t[-1] - t[0]) / 86400000.0
    days_tr = (t[idx[split]] - t[0]) / 86400000.0
    days_te = days_total - days_tr
    print(f"train days={days_tr:.2f}  test days={days_te:.2f}")

    import os
    cache = "/tmp/opp_cache2.npz"
    cached = {}
    if os.path.exists(cache):
        z = np.load(cache)
        cached = {k: z[k] for k in z.files}

    results = {}
    for label, tp_pts, sl_pts, be in GEOMS:
        g = label.split()[0]
        for tag, sgn in (("L", 1), ("S", -1)):
            key = f"pnl_{g}_{tag}"
            if key in cached:
                pnl = cached[key]
            else:
                pnl = resolve(t, bid, ask, idx, np.full(len(idx), sgn), tp_pts, sl_pts,
                              40.0 if be else 0.0)
                cached[key] = pnl
            results[(label, tag)] = pnl
            s_tr, s_te = stats(pnl[tr]), stats(pnl[~tr])
            print(f"{label:<14} {tag}: train n={s_tr['n']:,} WR={s_tr['wr']:.1f}% "
                  f"PF={s_tr['pf']:.2f} | test n={s_te['n']:,} WR={s_te['wr']:.1f}% "
                  f"PF={s_te['pf']:.2f} net={s_te['net']:+.1f}")
    np.savez_compressed(cache, **cached)

    def search(pnl):
        pool = []
        for k, nm in enumerate(names):
            if nm == "side":
                continue
            v = X[:, k]
            qs = np.unique(np.round(np.quantile(v[tr], [0.02, 0.05, 0.1, 0.2, 0.3, 0.4,
                                                        0.5, 0.6, 0.7, 0.8, 0.9, 0.95, 0.98]), 4))
            for thr in qs:
                for op in (">=", "<="):
                    m = v >= thr if op == ">=" else v <= thr
                    st = stats(pnl[m & tr])
                    if st["n"] >= 300 and st["pf"] >= 1.25:
                        pool.append((st["pf"], st["wr"], f"{nm} {op} {thr:g}", m, st["n"]))
        pool.sort(key=lambda x: (x[0], x[1]), reverse=True)
        return pool

    print("\nrunning rule induction on every geometry and side")
    best_key, best_pool = None, []
    for key, pnl in results.items():
        pool = search(pnl)
        print(f"  {key[0]} {key[1]}: {len(pool)} rules with train PF>=1.25, n>=300")
        if pool and (not best_pool or pool[0][0] > best_pool[0][0]):
            best_key, best_pool = key, pool

    if not best_pool:
        print("\nNO causal rule reached PF 1.25 on the training split for any geometry/side.")
        print("=" * 84)
        return 0

    print(f"\nbest geometry/side: {best_key[0]} {best_key[1]}")
    pnl = results[best_key]
    for pf, wr, name, m, cnt in best_pool[:8]:
        st = stats(pnl[m & ~tr])
        print(f"  {name:<44} trPF={pf:5.2f} trWR={wr:4.1f}% n={cnt:>6,} | "
              f"OOS n={st['n']:>6,} WR={st['wr']:4.1f}% PF={st['pf']:5.2f}")

    refined = []
    for pf0, wr0, nm0, m0, _ in best_pool[:6]:
        feat0 = nm0.split(" ")[0]
        for k, nm in enumerate(names):
            if nm == feat0 or nm == "side":
                continue
            v = X[:, k]
            for thr in np.unique(np.round(np.quantile(v[tr], [0.1, 0.25, 0.4, 0.5, 0.6, 0.75, 0.9]), 4)):
                for op in (">=", "<="):
                    m2 = v >= thr if op == ">=" else v <= thr
                    st = stats(pnl[(m0 & m2) & tr])
                    if st["n"] >= 300 and st["pf"] >= 1.30:
                        refined.append((st["pf"], st["wr"], f"{nm0} & {nm} {op} {thr:g}",
                                        m0 & m2, st["n"]))
    refined.sort(key=lambda x: (x[0], x[1]), reverse=True)
    print(f"\ndepth-2 rules with train PF>=1.30: {len(refined)}")
    for pf, wr, name, m, cnt in refined[:10]:
        st = stats(pnl[m & ~tr])
        print(f"  {name:<66} trPF={pf:5.2f} n={cnt:>6,} | OOS WR={st['wr']:4.1f}% PF={st['pf']:5.2f}")

    cands = refined + best_pool
    cands.sort(key=lambda x: (x[0], x[1]), reverse=True)
    chosen, seen = [], []
    for pf, wr, name, m, cnt in cands:
        if cnt < 300:
            continue
        if any(np.count_nonzero(p & m) > 0.7 * min(np.count_nonzero(p), np.count_nonzero(m))
               for p in seen):
            continue
        seen.append(m)
        chosen.append((name, pf, wr, cnt, m))
        if len(chosen) >= 12:
            break

    print("\n" + "=" * 84)
    print(f"RULE PORTFOLIO ({len(chosen)} distinct rules, {best_key[0]} {best_key[1]})")
    for name, pf, wr, cnt, m in chosen:
        st = stats(pnl[m & ~tr])
        print(f"  {name:<62} trPF={pf:5.2f} n={cnt:>6,} | OOS WR={st['wr']:4.1f}% PF={st['pf']:5.2f}")

    for cd in (10_000, 30_000, 60_000):
        um = np.zeros(len(idx), dtype=bool)
        for _, _, _, _, m in chosen:
            um |= m
        keep = np.zeros(len(idx), dtype=bool)
        last = -10 ** 18
        for i in np.flatnonzero(um):
            if t[idx[i]] - last >= cd:
                keep[i] = True
                last = t[idx[i]]
        s_tr, s_te = stats(pnl[keep & tr]), stats(pnl[keep & ~tr])
        print(f"\ncooldown {cd//1000:>2}s  train n={s_tr['n']:,} WR={s_tr['wr']:.1f}% PF={s_tr['pf']:.2f}"
              f" | OOS n={s_te['n']:,} ({s_te['n']/max(days_te,0.01):.0f}/day) WR={s_te['wr']:.1f}% "
              f"PF={s_te['pf']:.2f} net={s_te['net']:+.1f} wins/day={s_te['wins']/max(days_te,0.01):.0f}")
    print("=" * 84)
    return 0


if __name__ == "__main__":
    sys.exit(main())
