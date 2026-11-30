#!/usr/bin/env python3
"""Deeper rule search on the mined tick rows.

Loads /tmp/xau_mined_rows.npz (written by reverse_tick_miner.py), builds the
side-signed features an EA could actually compute, and searches for threshold
rules that clear WR > 65% and PF > 1.5 at a usable trade count.
"""
from __future__ import annotations

import itertools
import sys

import numpy as np

npz = np.load(sys.argv[1] if len(sys.argv) > 1 else "/tmp/xau_mined_rows.npz")

o, h, l, c = npz["bars_o"], npz["bars_h"], npz["bars_l"], npz["bars_c"]
b = npz["bar_index"].astype(np.int64)
side = npz["side"]
win = npz["win"]
pnl = npz["pnl"]
days = 4.0


def ema(x: np.ndarray, period: int) -> np.ndarray:
    a = 2.0 / (period + 1.0)
    out = np.empty_like(x)
    acc = x[0]
    for i, v in enumerate(x):
        acc += a * (v - acc)
        out[i] = acc
    return out


ema14 = ema(c, 14)
ema50 = ema(c, 50)

delta = np.diff(c, prepend=c[0])
gain = np.where(delta > 0, delta, 0.0)
loss = np.where(delta < 0, -delta, 0.0)
avg_gain = np.convolve(gain, np.ones(7) / 7, mode="full")[: len(c)]
avg_loss = np.convolve(loss, np.ones(7) / 7, mode="full")[: len(c)]
rs = avg_gain / np.maximum(avg_loss, 1e-9)
rsi = 100.0 - 100.0 / (1.0 + rs)

feat = {}
feat["rsi"] = rsi[b]
feat["rsi_side"] = np.where(side > 0, rsi[b], 100.0 - rsi[b])          # low RSI for buys, high for sells
feat["ema_gap"] = (ema14[b] - ema50[b]) / 0.01                        # points
feat["trend_aligned"] = np.sign(ema14[b] - ema50[b]) * side           # +1 aligned, -1 against
feat["dist_ema14"] = (side * (np.where(side > 0, c[b] - ema14[b], ema14[b] - c[b]))) / 0.01
feat["pull_from_extreme"] = np.where(side > 0, npz["dist_high"], npz["dist_low"])
feat["body_align"] = side * npz["body_pts"]
feat["pos_side"] = np.where(side > 0, npz["pos_in_bar"], 1.0 - npz["pos_in_bar"])
feat["run_side"] = side * npz["run"]
feat["disp1_side"] = side * npz["disp_1s"]
feat["disp5_side"] = side * npz["disp_5s"]
feat["disp10_side"] = side * npz["disp_10t"]
for k in ("ticks_1s", "ticks_5s", "spread", "bar_range", "prev_range", "bar_progress",
          "dist_m5_high", "dist_m5_low", "bar_vol", "hour"):
    feat[k] = npz[k]

n = len(pnl)
print(f"rows={n:,}  base WR={100 * win.mean():.1f}%  base PF={(pnl[pnl > 0].sum() / -pnl[pnl <= 0].sum()):.2f}")


def stats(mask):
    if mask.sum() < 50:
        return None
    p = pnl[mask]
    w = p[p > 0]
    lo = -p[p <= 0].sum()
    return {
        "n": int(mask.sum()),
        "wr": 100.0 * len(w) / len(p),
        "pf": (w.sum() / lo) if lo > 0 else float("inf"),
        "net": p.sum(),
    }


def thresholds(v):
    qs = np.quantile(v, [0.02, 0.05, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 0.95, 0.98])
    return sorted(set(np.round(qs, 4)))


names = list(feat)
singles = []
for k in names:
    v = feat[k]
    for thr in thresholds(v):
        for op in (">=", "<="):
            m = v >= thr if op == ">=" else v <= thr
            s = stats(m)
            if s:
                singles.append((s["wr"], s["pf"], f"{k} {op} {thr:g}", s["n"], s["net"], m))

singles.sort(key=lambda x: (x[0], x[1]), reverse=True)
print("\nTOP 10 SINGLE CONDITIONS")
for wr, pf, name, cnt, net, _ in singles[:10]:
    print(f"  {name:<34} n={cnt:>7,}  WR={wr:5.1f}%  PF={pf:5.2f}  net={net:+9.1f}")

# ---- beam search over 2 and 3 conditions
beam = [(s[0], s[1], s[2], s[5]) for s in singles[:14]]
best = []


def expand(node, depth):
    wr, pf, name, mask = node
    out = []
    for k in names:
        if k in name:
            continue
        v = feat[k]
        for thr in thresholds(v)[::2]:
            for op in (">=", "<="):
                m = v >= thr if op == ">=" else v <= thr
                s = stats(mask & m)
                if s and s["n"] >= 150:
                    out.append((s["wr"], s["pf"], f"{name} & {k} {op} {thr:g}", mask & m, s["n"], s["net"]))
    out.sort(key=lambda x: (x[0], x[1]), reverse=True)
    return out[:8]


for depth in (2, 3):
    nxt = []
    for node in beam:
        for cand in expand(node, depth):
            nxt.append(cand)
            best.append(cand)
    nxt.sort(key=lambda x: (x[0], x[1]), reverse=True)
    beam = [(c[0], c[1], c[2], c[3]) for c in nxt[:8]]
    print(f"\nBEST AFTER DEPTH {depth}")
    for wr, pf, name, mask, cnt, net in nxt[:8]:
        print(f"  {name:<70} n={cnt:>6,}  WR={wr:5.1f}%  PF={pf:5.2f}  net={net:+9.1f}")

best.sort(key=lambda x: (x[0], x[1]), reverse=True)
qualified = [r for r in best if r[0] > 65.0 and r[1] > 1.5 and r[4] >= 150]
print("\n" + "=" * 90)
if qualified:
    print(f"QUALIFIED RULES (WR>65%, PF>1.5, n>=150): {len(qualified)}")
    for wr, pf, name, mask, cnt, net in qualified[:6]:
        print(f"  {name}\n     n={cnt:,} ({cnt / days:.0f}/day)  WR={wr:.1f}%  PF={pf:.2f}  net={net:+.1f} USD")
else:
    print("no rule with n>=150 cleared both gates; showing the closest:")
    for wr, pf, name, mask, cnt, net in best[:5]:
        print(f"  {name}  n={cnt:,}  WR={wr:.1f}%  PF={pf:.2f}  net={net:+.1f}")
print("=" * 90)
