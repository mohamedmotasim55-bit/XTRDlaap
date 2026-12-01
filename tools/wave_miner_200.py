#!/usr/bin/env python3
"""Medium-wave breakout miner: M5/M15 causal context, 250/140 and 350/180 payoffs.

Completed bars only (1..20). The live bar is rebuilt from ticks so the position
inside it is causal. Resolution runs to first touch with a 60 minute horizon.
"""
from __future__ import annotations

import sys

import numpy as np

PT = 0.01
HORIZON_MS = 60 * 60 * 1000
SAMPLE_EVERY = 40

GEOMS = [("W1 250/140", 250.0, 140.0), ("W2 350/180", 350.0, 180.0)]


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
    g = np.where(d > 0, d, 0.0)
    lo = np.where(d < 0, -d, 0.0)
    k = np.ones(period) / period
    return 100.0 - 100.0 / (1.0 + np.convolve(g, k)[: len(close)] / np.maximum(np.convolve(lo, k)[: len(close)], 1e-9))


def bars(t, mid, minutes):
    bucket = (t // (60000 * minutes)).astype(np.int64)
    chg = np.flatnonzero(np.diff(bucket)) + 1
    st = np.concatenate(([0], chg))
    en = np.concatenate((chg, [len(mid)]))
    o, h, l, c = mid[st], np.maximum.reduceat(mid, st), np.minimum.reduceat(mid, st), mid[en - 1]
    vol = np.diff(np.concatenate((st, [len(mid)])))
    return st, en, o, h, l, c, vol


def run_extreme(vals, st, en, is_max):
    out = np.empty(len(vals))
    for s, e in zip(st, en):
        seg = vals[s:e]
        out[s:e] = np.maximum.accumulate(seg) if is_max else np.minimum.accumulate(seg)
    return out


def past(vals, idx, win, is_max):
    out = np.empty(len(idx))
    for k, x in enumerate(idx):
        lo = max(0, x - win)
        seg = vals[lo:x] if x > lo else vals[:1]
        out[k] = seg.max() if is_max else seg.min()
    return out


def resolve(t, bid, ask, idx, sgn, tp_pts, sl_pts):
    out = np.zeros(len(idx))
    for k, i in enumerate(idx):
        j = np.searchsorted(t, t[i] + HORIZON_MS, side="right")
        if j <= i + 1:
            continue
        if sgn > 0:
            entry = ask[i]
            seg = bid[i + 1:j]
            tp = entry + tp_pts * PT
            sl = entry - sl_pts * PT
            ht = np.flatnonzero(seg >= tp)
            hs = np.flatnonzero(seg <= sl)
            ft = ht[0] if ht.size else 10 ** 9
            fs = hs[0] if hs.size else 10 ** 9
            out[k] = tp_pts * 0.01 if ft < fs else (-sl_pts * 0.01 if fs < 10 ** 9
                                                   else (seg[-1] - entry) / PT * 0.01)
        else:
            entry = bid[i]
            seg = ask[i + 1:j]
            tp = entry - tp_pts * PT
            sl = entry + sl_pts * PT
            ht = np.flatnonzero(seg <= tp)
            hs = np.flatnonzero(seg >= sl)
            ft = ht[0] if ht.size else 10 ** 9
            fs = hs[0] if hs.size else 10 ** 9
            out[k] = tp_pts * 0.01 if ft < fs else (-sl_pts * 0.01 if fs < 10 ** 9
                                                   else (entry - seg[-1]) / PT * 0.01)
    return out


def stats(p):
    if len(p) == 0:
        return dict(n=0, wr=0.0, pf=0.0, net=0.0, wins=0)
    w = p[p > 0]
    lo = -p[p <= 0].sum()
    return dict(n=len(p), wr=100.0 * len(w) / len(p),
                pf=(w.sum() / lo if lo > 0 else 99.0), net=p.sum(), wins=len(w))


def main():
    path = sys.argv[1]
    t, bid, ask = load(path)
    mid = (bid + ask) * 0.5

    st5, en5, o5, h5, l5, c5, v5 = bars(t, mid, 5)
    st15, en15, o15, h15, l15, c15, v15 = bars(t, mid, 15)
    b5 = np.searchsorted(st5, np.arange(len(t)), side="right") - 1
    b15 = np.searchsorted(st15, np.arange(len(t)), side="right") - 1
    e20_5, e50_5 = ema(c5, 20), ema(c5, 50)
    e20_15, e50_15 = ema(c15, 20), ema(c15, 50)
    r14_5 = rsi(c5, 14)
    tr5 = np.maximum(h5 - l5, np.maximum(np.abs(h5 - np.roll(c5, 1)), np.abs(l5 - np.roll(c5, 1))))
    a14_5 = np.convolve(tr5, np.ones(14) / 14)[: len(tr5)]
    rng5 = h5 - l5
    avg_rng5 = np.convolve(rng5, np.ones(10) / 10)[: len(rng5)]
    rhi5 = run_extreme(mid, st5, en5, True)
    rlo5 = run_extreme(mid, st5, en5, False)

    print(f"ticks={len(t):,} M5 bars={len(c5):,} M15 bars={len(c15):,} "
          f"days={(t[-1]-t[0])/86400000:.2f}")

    idx = np.arange(200, len(t) - 2, SAMPLE_EVERY)
    b = b5[idx]
    px = mid[idx]
    f = {}
    f["m15_gap"] = (e20_15[np.maximum(b15[idx] - 1, 0)] - e50_15[np.maximum(b15[idx] - 1, 0)]) / PT
    f["m15_slope"] = (e20_15[np.maximum(b15[idx] - 1, 0)] - e20_15[np.maximum(b15[idx] - 3, 0)]) / PT
    f["m5_gap"] = (e20_5[np.maximum(b - 1, 0)] - e50_5[np.maximum(b - 1, 0)]) / PT
    f["m5_slope"] = (e20_5[np.maximum(b - 1, 0)] - e20_5[np.maximum(b - 3, 0)]) / PT
    f["m5_range_exp"] = rng5[np.maximum(b - 1, 0)] / np.maximum(avg_rng5[np.maximum(b - 1, 0)], 1.0)
    hi3 = past(h5, b, 3, True)
    lo3 = past(l5, b, 3, False)
    f["brk_up"] = (px - hi3) / PT
    f["brk_dn"] = (lo3 - px) / PT
    f["dist_h5"] = (h5[np.maximum(b - 1, 0)] - px) / PT
    f["dist_l5"] = (px - l5[np.maximum(b - 1, 0)]) / PT
    f["pos_m5"] = (px - rlo5[idx]) / np.maximum(rhi5[idx] - rlo5[idx], PT)
    f["rsi14_5"] = r14_5[np.maximum(b - 1, 0)]
    f["atr_ratio"] = (rhi5[idx] - rlo5[idx]) / np.maximum(a14_5[np.maximum(b - 1, 0)], PT)
    f["hour"] = ((t[idx] // 3600000) % 24).astype(float)
    f["minute"] = ((t[idx] // 60000) % 5).astype(float)
    f["bar_progress"] = (t[idx] - t[st5[b]]) / 300000.0
    f["spread"] = (ask[idx] - bid[idx]) / PT

    up = (np.diff(bid, prepend=bid[0]) > 0).astype(float)
    dn = (np.diff(bid, prepend=bid[0]) < 0).astype(float)
    cu, cd = np.cumsum(up), np.cumsum(dn)
    i5 = np.searchsorted(t, t[idx] - 5000, side="left")
    i30 = np.searchsorted(t, t[idx] - 30000, side="left")
    f["ticks_5s"] = (idx - i5).astype(float)
    f["imb_30s"] = (cu[idx] - cu[i30] - (cd[idx] - cd[i30])) / np.maximum(idx - i30, 1)
    f["disp_30s"] = (bid[idx] - bid[i30]) / PT
    f["disp_5m"] = (px - c5[np.maximum(b - 1, 0)]) / PT

    names = list(f)
    X = np.column_stack([f[k] for k in names])
    n = len(idx)
    split = int(n * 0.6)
    tr = np.zeros(n, bool)
    tr[:split] = True
    days = (t[-1] - t[0]) / 86400000.0
    d_te = days - (t[idx[split]] - t[0]) / 86400000.0
    print(f"candidates={n:,} features={len(names)} train days="
          f"{(t[idx[split]]-t[0])/86400000:.2f} test days={d_te:.2f}")

    results = {}
    for label, tp_pts, sl_pts in GEOMS:
        for tag, sgn in (("L", 1), ("S", -1)):
            pnl = resolve(t, bid, ask, idx, sgn, tp_pts, sl_pts)
            results[(label, tag)] = pnl
            a, bst = stats(pnl[tr]), stats(pnl[~tr])
            print(f"{label:<12} {tag}: train n={a['n']:,} WR={a['wr']:.1f}% PF={a['pf']:.2f} | "
                  f"OOS n={bst['n']:,} WR={bst['wr']:.1f}% PF={bst['pf']:.2f} net={bst['net']:+.1f}")

    def search(pnl, min_pf=1.30, min_n=150):
        pool = []
        for k, nm in enumerate(names):
            v = X[:, k]
            for thr in np.unique(np.round(np.quantile(v[tr], [0.05, 0.1, 0.2, 0.3, 0.4, 0.5,
                                                              0.6, 0.7, 0.8, 0.9, 0.95]), 4)):
                for op in (">=", "<="):
                    m = v >= thr if op == ">=" else v <= thr
                    s = stats(pnl[m & tr])
                    if s["n"] >= min_n and s["pf"] >= min_pf:
                        pool.append((s["pf"], s["wr"], f"{nm} {op} {thr:g}", m, s["n"]))
        pool.sort(key=lambda x: (x[0], x[1]), reverse=True)
        return pool

    best_key, best_pool = None, []
    for key, pnl in results.items():
        pool = search(pnl)
        print(f"  {key[0]} {key[1]}: {len(pool)} rules trainPF>=1.30 n>=150")
        if pool and (not best_pool or pool[0][0] > best_pool[0][0]):
            best_key, best_pool = key, pool

    if not best_pool:
        print("\nNO medium-wave rule reached PF 1.30 on train.")
        return 0

    print(f"\nbest: {best_key[0]} {best_key[1]}")
    pnl = results[best_key]
    for pf, wr, nm, m, cnt in best_pool[:8]:
        s = stats(pnl[m & ~tr])
        print(f"  {nm:<40} trPF={pf:5.2f} trWR={wr:4.1f}% n={cnt:>5,} | "
              f"OOS n={s['n']:>5,} WR={s['wr']:4.1f}% PF={s['pf']:5.2f} net={s['net']:+.1f}")

    refined = []
    for pf0, wr0, nm0, m0, _ in best_pool[:5]:
        f0 = nm0.split(" ")[0]
        for k, nm in enumerate(names):
            if nm == f0:
                continue
            v = X[:, k]
            for thr in np.unique(np.round(np.quantile(v[tr], [0.2, 0.4, 0.5, 0.6, 0.8]), 4)):
                for op in (">=", "<="):
                    m2 = v >= thr if op == ">=" else v <= thr
                    s = stats(pnl[(m0 & m2) & tr])
                    if s["n"] >= 150 and s["pf"] >= 1.30:
                        refined.append((s["pf"], s["wr"], f"{nm0} & {nm} {op} {thr:g}", m0 & m2, s["n"]))
    refined.sort(key=lambda x: (x[0], x[1]), reverse=True)
    print(f"\ndepth-2 rules trainPF>=1.30: {len(refined)}")
    for pf, wr, nm, m, cnt in refined[:10]:
        s = stats(pnl[m & ~tr])
        print(f"  {nm:<64} trPF={pf:5.2f} n={cnt:>5,} | OOS WR={s['wr']:4.1f}% PF={s['pf']:5.2f}")

    cands = refined + best_pool
    cands.sort(key=lambda x: (x[0], x[1]), reverse=True)
    chosen, seen = [], []
    for pf, wr, nm, m, cnt in cands:
        if cnt < 150:
            continue
        if any(np.count_nonzero(p & m) > 0.7 * min(np.count_nonzero(p), np.count_nonzero(m)) for p in seen):
            continue
        seen.append(m)
        chosen.append((nm, pf, wr, cnt, m))
        if len(chosen) >= 6:
            break

    um = np.zeros(n, bool)
    for _, _, _, _, m in chosen:
        um |= m
    keep = np.zeros(n, bool)
    last = -10 ** 18
    for i in np.flatnonzero(um):
        if t[idx[i]] - last >= 300_000:
            keep[i] = True
            last = t[idx[i]]
    s_tr, s_te = stats(pnl[keep & tr]), stats(pnl[keep & ~tr])
    print("\n" + "=" * 84)
    print(f"PORTFOLIO {best_key[0]} {best_key[1]} ({len(chosen)} rules, 5 min cooldown)")
    for nm, pf, wr, cnt, m in chosen:
        s = stats(pnl[m & ~tr])
        print(f"  {nm:<64} trPF={pf:5.2f} | OOS WR={s['wr']:4.1f}% PF={s['pf']:5.2f}")
    print(f"train n={s_tr['n']:,} WR={s_tr['wr']:.1f}% PF={s_tr['pf']:.2f} net={s_tr['net']:+.1f}")
    print(f"OOS   n={s_te['n']:,} ({s_te['n']/max(d_te,0.01):.1f}/day) WR={s_te['wr']:.1f}% "
          f"PF={s_te['pf']:.2f} net={s_te['net']:+.1f} wins/day={s_te['wins']/max(d_te,0.01):.1f}")
    print("=" * 84)
    return 0


if __name__ == "__main__":
    sys.exit(main())
