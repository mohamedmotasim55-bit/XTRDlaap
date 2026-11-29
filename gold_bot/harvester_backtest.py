"""
harvester_backtest.py
=====================
Tick-accurate simulator for ``Gold24x7_TrailingHarvester.mq5``.

It replays the exact EA logic on the broker's real ticks:

* 5-second bid displacement >= ``impulse`` points  -> market entry
* protective stop ``sl0`` points, break-even after ``spread + cover`` points
* break-even lock ``lock`` points, then ``trail`` points behind the market
  refreshed every ``step`` points (the only exit -- there is no take profit)
* ``cooldown`` seconds between trades, ``max_spread`` ceiling, optional
  spread <= ``max_spread_atr`` x live M1 ATR, daily loss stop

Everything is expressed in points so the same numbers as the MQL5 inputs.
"""

from __future__ import annotations

import numpy as np


def _atr_lookup(m1, point):
    """Map tick timestamp (seconds) -> 15-bar mean range in points."""
    if m1 is None or len(m1) == 0:
        return None
    t = np.asarray(m1["time"].values, dtype="datetime64[s]").astype(np.int64)
    rng = (np.asarray(m1["high"], dtype="float64") - np.asarray(m1["low"], dtype="float64")) / point
    atr = np.convolve(rng, np.ones(15) / 15.0, mode="same")
    return t, atr


def simulate(ticks, m1=None, point=0.01, lot=0.01, initial_balance=100.0,
             max_spread=220, max_spread_atr=0.45, cooldown=15,
             impulse=80, window_sec=5, sl0=150, cover=15, lock=5,
             trail=30, step=5, max_trades_day=80, daily_loss_pct=6.0,
             max_ticks=None):
    """Replay the harvester on real ticks. Returns metrics + trade list."""
    bid = np.asarray(ticks["bid"], dtype="float64")
    ask = np.asarray(ticks["ask"], dtype="float64")
    if "time_msc" in ticks.columns:
        ms = np.asarray(ticks["time_msc"], dtype="int64")
    else:
        ms = np.asarray(ticks["time"], dtype="datetime64[ms]").astype(np.int64)
    ok = (bid > 0) & (ask > 0)
    bid, ask, ms = bid[ok], ask[ok], ms[ok]
    if max_ticks and len(bid) > max_ticks:
        bid, ask, ms = bid[-max_ticks:], ask[-max_ticks:], ms[-max_ticks:]
    n = len(bid)
    if n < 100:
        return dict(trades=[], total_trades=0, note="not enough ticks")

    atr_map = _atr_lookup(m1, point)
    sec = ms // 1000
    day = sec // 86400

    bal = float(initial_balance)
    peak = bal
    max_dd = 0.0
    trades = []
    pos = 0                       # 0 flat, +1 long, -1 short
    entry = sl = 0.0
    entry_i = 0
    best = 0.0                    # max favourable excursion in points
    last_close_s = -10 ** 9
    day_start_bal = bal
    cur_day = day[0]
    trades_today = 0
    j = 0                         # index of the tick that is `window_sec` old
    spreads = []
    s_spread = 0.0

    for i in range(n):
        b = bid[i]
        a = ask[i]
        s = (a - b) / point

        if day[i] != cur_day:
            cur_day = day[i]
            day_start_bal = bal
            trades_today = 0

        # rolling window pointer
        cutoff = ms[i] - window_sec * 1000
        while j < i and ms[j] < cutoff:
            j += 1

        # ---------------- open position management ----------------
        if pos != 0:
            if pos > 0:
                prof = (b - entry) / point
                if prof > best:
                    best = prof
                if b <= sl:
                    pnl = (sl - entry) / point * lot
                    bal += pnl
                    trades.append(dict(side="BUY", entry=round(entry, 3), exit=round(sl, 3),
                                       points=round((sl - entry) / point, 1), pnl=round(pnl, 2),
                                       reason="SL" if sl <= entry else "TRAIL",
                                       mfe=round(best, 1), spread=s_spread, t=int(sec[i])))
                    pos = 0
                    last_close_s = sec[i]
                    continue
                be_trigger = (s + cover) * point
                if prof * point >= be_trigger and sl < entry:
                    sl = entry + lock * point
                elif prof * point > be_trigger and sl >= entry:
                    target = b - trail * point
                    if target - sl >= step * point:
                        sl = target
            else:
                prof = (entry - a) / point
                if prof > best:
                    best = prof
                if a >= sl:
                    pnl = (entry - sl) / point * lot
                    bal += pnl
                    trades.append(dict(side="SELL", entry=round(entry, 3), exit=round(sl, 3),
                                       points=round((entry - sl) / point, 1), pnl=round(pnl, 2),
                                       reason="SL" if sl >= entry else "TRAIL",
                                       mfe=round(best, 1), spread=s_spread, t=int(sec[i])))
                    pos = 0
                    last_close_s = sec[i]
                    continue
                be_trigger = (s + cover) * point
                if prof * point >= be_trigger and (sl > entry or sl == 0.0):
                    sl = entry - lock * point
                elif prof * point > be_trigger and (sl == 0.0 or sl <= entry):
                    target = a + trail * point
                    if sl == 0.0 or sl - target >= step * point:
                        sl = target

        # floating equity (drives the daily stop and the drawdown curve)
        equity = bal
        if pos > 0:
            equity += (b - entry) / point * lot
        elif pos < 0:
            equity += (entry - a) / point * lot
        if equity > peak:
            peak = equity
        if peak - equity > max_dd:
            max_dd = peak - equity

        # ---------------- entries ----------------
        if pos != 0:
            continue
        if sec[i] - last_close_s < cooldown:
            continue
        if trades_today >= max_trades_day:
            continue
        if daily_loss_pct > 0 and bal < day_start_bal * (1.0 - daily_loss_pct / 100.0):
            continue
        if s > max_spread:
            continue
        if atr_map is not None:
            t_arr, atr_arr = atr_map
            k = int(np.searchsorted(t_arr, sec[i], side="right") - 1)
            if 0 <= k < len(atr_arr) and atr_arr[k] > 0 and s > max_spread_atr * atr_arr[k]:
                continue

        move = (b - bid[j]) / point
        if move >= impulse:
            pos, entry, entry_i, best = 1, a, i, 0.0
            sl = a - sl0 * point
            s_spread = s
            trades_today += 1
            spreads.append(s)
        elif move <= -impulse:
            pos, entry, entry_i, best = -1, b, i, 0.0
            sl = b + sl0 * point
            s_spread = s
            trades_today += 1
            spreads.append(s)

    if pos != 0:
        last_b, last_a = bid[-1], ask[-1]
        pnl = ((last_b - entry) if pos > 0 else (entry - last_a)) / point * lot
        bal += pnl
        trades.append(dict(side="BUY" if pos > 0 else "SELL", entry=round(entry, 3),
                           exit=round(last_b if pos > 0 else last_a, 3),
                           points=round(pnl / lot, 1), pnl=round(pnl, 2),
                           reason="EOD", mfe=round(best, 1), spread=s_spread, t=int(sec[-1])))

    wins = [t for t in trades if t["pnl"] > 0]
    losses = [t for t in trades if t["pnl"] < 0]
    gp = sum(t["pnl"] for t in wins)
    gl = -sum(t["pnl"] for t in losses)
    days = max(1.0, (sec[-1] - sec[0]) / 86400.0)
    return dict(
        trades=trades,
        initial_balance=initial_balance,
        final_balance=round(bal, 2),
        net_profit=round(bal - initial_balance, 2),
        total_trades=len(trades),
        win_rate=round(100.0 * len(wins) / len(trades), 1) if trades else 0.0,
        profit_factor=round(gp / gl, 2) if gl > 0 else (float("inf") if gp > 0 else 0.0),
        max_drawdown_usd=round(max_dd, 2),
        max_drawdown_pct=round(100.0 * max_dd / initial_balance, 1),
        trades_per_day=round(len(trades) / days, 2),
        avg_win_points=round(np.mean([t["points"] for t in wins]), 1) if wins else 0.0,
        avg_loss_points=round(np.mean([t["points"] for t in losses]), 1) if losses else 0.0,
        avg_spread=round(float(np.mean(spreads)), 1) if spreads else 0.0,
        exits={r: sum(1 for t in trades if t["reason"] == r)
               for r in ("SL", "TRAIL", "EOD")},
        days=round(days, 1),
    )


def split_ticks(ticks, frac=0.5):
    """Chronological train/validate split (no shuffling)."""
    n = len(ticks)
    cut = int(n * frac)
    return ticks.iloc[:cut].reset_index(drop=True), ticks.iloc[cut:].reset_index(drop=True)


def sweep(ticks, m1=None, grid=None, point=0.01, min_trades=15):
    """Train/validate parameter sweep; returns (rows, best)."""
    grid = grid or dict(
        impulse=[60, 80, 120],
        sl0=[60, 100],
        trail=[40, 80],
    )
    tr, va = split_ticks(ticks)
    rows = []
    for imp in grid["impulse"]:
        for sl0 in grid["sl0"]:
            for tr_d in grid["trail"]:
                kw = dict(impulse=imp, sl0=sl0, trail=tr_d, point=point, m1=m1)
                a = simulate(tr, **kw)
                b = simulate(va, **kw)
                rows.append(dict(impulse=imp, sl0=sl0, trail=tr_d,
                                 tr_trades=a["total_trades"], tr_pf=a["profit_factor"],
                                 tr_wr=a["win_rate"], tr_net=a["net_profit"],
                                 va_trades=b["total_trades"], va_pf=b["profit_factor"],
                                 va_wr=b["win_rate"], va_net=b["net_profit"],
                                 va_dd=b["max_drawdown_pct"]))
    def score(r):
        pf = r["tr_pf"] if r["tr_pf"] != float("inf") else 9.99
        return pf if r["tr_trades"] >= min_trades and r["tr_net"] > 0 else -1.0
    best = max(rows, key=score)
    best["passed"] = score(best) > 0
    return rows, best


def print_sweep(rows, best):
    print("\n" + "=" * 96)
    print("HARVESTER PARAMETER SWEEP  (Month 1 = train, Month 2 = blind validation)")
    print("=" * 96)
    print(f" {'imp':>4} {'sl':>4} {'trail':>6} | {'tr N':>5} {'tr PF':>6} {'tr WR':>6} {'tr net':>8}"
          f" | {'va N':>5} {'va PF':>6} {'va WR':>6} {'va net':>8} {'va DD':>6}")
    for r in sorted(rows, key=lambda x: -(x["tr_pf"] if x["tr_pf"] != float("inf") else 9.99)):
        def f(v):
            return "inf" if v == float("inf") else f"{v:.2f}"
        print(f" {r['impulse']:>4} {r['sl0']:>4} {r['trail']:>6} | {r['tr_trades']:>5} {f(r['tr_pf']):>6}"
              f" {r['tr_wr']:>6} {r['tr_net']:>8.2f} | {r['va_trades']:>5} {f(r['va_pf']):>6}"
              f" {r['va_wr']:>6} {r['va_net']:>8.2f} {r['va_dd']:>6.1f}")
    if best.get("passed"):
        print(f"\n BEST ON TRAIN: impulse={best['impulse']} sl={best['sl0']} trail={best['trail']}"
              f" -> blind month PF {best['va_pf']}, net ${best['va_net']}, {best['va_trades']} trades")
    else:
        print("\n NO CONFIGURATION PASSED THE TRAIN FILTER (PF>1 with >=15 trades).")
        print(" The impulse+trailing family has no measurable edge at this cost structure.")


def print_report(r):
    pf = "inf" if r["profit_factor"] == float("inf") else f"{r['profit_factor']:.2f}"
    print("\n" + "=" * 74)
    print("GOLD 24/7 TRAILING HARVESTER -- TICK-EXACT REPLAY (real JustMarkets ticks)")
    print("=" * 74)
    print(f" ${r['initial_balance']:.2f} -> ${r['final_balance']:.2f}"
          f" | Trades {r['total_trades']} | {r['trades_per_day']}/day | WR {r['win_rate']}%"
          f" | PF {pf}")
    print(f" MaxDD ${r['max_drawdown_usd']:.2f} ({r['max_drawdown_pct']}%)"
          f" | avg win {r['avg_win_points']} pts | avg loss {r['avg_loss_points']} pts"
          f" | spread {r['avg_spread']} pts")
    print(f" Exits: {r['exits']}")
    if r["trades"]:
        mfe = float(np.mean([t["mfe"] for t in r["trades"]]))
        got = float(np.mean([t["points"] for t in r["trades"]]))
        need = (-r["avg_loss_points"]) / (r["avg_win_points"] - r["avg_loss_points"]) * 100.0
        print(f" Average MFE {mfe:.1f} pts | average realised {got:+.1f} pts"
              f" | capture {100.0 * got / mfe if mfe else 0.0:.0f}%")
        print(f" Break-even win rate for this geometry: {need:.1f}% (actual {r['win_rate']}%)")
