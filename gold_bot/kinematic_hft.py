"""
kinematic_hft.py
================
Sub-second kinematic scalping on authentic broker ticks.

The engine ignores candles and moving averages entirely: it reads raw
``time_msc``/``bid``/``ask`` quote changes and trades the physics of the
impulse itself (arrival shock, path monotonicity, deceleration).

Ignition (all three, on the last ``KIN_TICKS`` genuine quote changes):
    1. arrival shock   -- the 8 changes span <= 450 ms  (lambda >= 4*lambda0)
    2. velocity/monotonicity -- |displacement| >= 12 pts with >= 7/8 ticks in
       the impulse direction and path efficiency >= 0.85
    3. spread stability -- live ask-bid <= 28 pts

Exit (kinematic, 3-30 s typical):
    * micro stop 45 pts, locked at entry+6 once +30 pts is reached,
      then trailed 10 pts behind the peak every tick
    * deceleration bank once profit >= +32 pts and velocity collapses below
      25% of ignition velocity or two counter ticks print
    * hard 45 s time stop
"""

from __future__ import annotations

import numpy as np
import pandas as pd

import config

IGNITION = "Ignition"
SL_EXIT = "SL"
TRAIL_EXIT = "Tick_Trail"
DECEL_EXIT = "Deceleration Bank"
TIME_EXIT = "45s Time-Stop"


def prepare_ticks(ticks):
    """Return clean ``(bid, ask, msc, mid)`` numpy arrays.

    Heartbeat quotes (unchanged bid *and* ask) are dropped so every step is a
    genuine quote change; the first tick is always kept.
    """
    bid = pd.to_numeric(ticks["bid"], errors="coerce").to_numpy(dtype="float64")
    ask = pd.to_numeric(ticks["ask"], errors="coerce").to_numpy(dtype="float64")
    msc = pd.to_numeric(ticks["time_msc"], errors="coerce").to_numpy(dtype="int64")
    ok = (bid > 0) & (ask > 0) & (ask >= bid)
    bid, ask, msc = bid[ok], ask[ok], msc[ok]
    if len(bid):
        change = np.ones(len(bid), dtype=bool)
        change[1:] = (bid[1:] != bid[:-1]) | (ask[1:] != ask[:-1])
        bid, ask, msc = bid[change], ask[change], msc[change]
    mid = (bid + ask) / 2.0
    return bid, ask, msc, mid


def find_ignitions(bid, ask, msc, mid, point):
    """Vectorized ignition scan. Returns ``(idx, direction, velocity, eff)``."""
    window = int(config.KIN_TICKS)
    n = len(msc)
    if n <= window:
        empty = np.empty(0)
        return empty, empty, empty, empty

    diff = np.diff(mid, prepend=mid[0])
    cum_abs = np.cumsum(np.abs(diff))
    cum_up = np.cumsum(diff > 0.0)

    i = np.arange(window, n)
    tail = i - window
    span_ms = msc[i] - msc[tail]
    disp_pts = (mid[i] - mid[tail]) / point
    path = cum_abs[i] - cum_abs[tail]
    up_ticks = cum_up[i] - cum_up[tail]
    down_ticks = window - up_ticks

    with np.errstate(divide="ignore", invalid="ignore"):
        eff = np.where(path > 0, np.abs(disp_pts) * point / path, 0.0)
        velocity = np.where(span_ms > 0, np.abs(disp_pts) / (span_ms / 1000.0), 0.0)

    monotonic = np.where(disp_pts > 0, up_ticks >= window - 1, down_ticks >= window - 1)
    spread_pts = (ask[i] - bid[i]) / point
    qualify = ((span_ms <= config.KIN_MAX_SPAN_MS)
               & (np.abs(disp_pts) >= config.KIN_MIN_DISPLACEMENT_PTS)
               & (eff >= config.KIN_MIN_EFFICIENCY)
               & monotonic
               & (spread_pts <= config.KIN_MAX_SPREAD_PTS))

    idx = i[qualify]
    direction = np.where(disp_pts[qualify] > 0, 1, -1)
    return idx, direction, velocity[qualify], eff[qualify]


def _close_trade(state, price, point, reason, msc, lot):
    sign = 1 if state["dir"] == "BUY" else -1
    profit_pts = (price - state["entry"]) / point * sign
    return dict(direction=state["dir"],
                entry_msc=int(state["entry_msc"]),
                exit_msc=int(msc),
                entry_price=round(state["entry"], 3),
                exit_price=round(price, 3),
                duration_s=round((msc - state["entry_msc"]) / 1000.0, 2),
                peak_points=round(state["peak"], 1),
                profit_points=round(profit_pts, 1),
                profit_usd=round(profit_pts * lot, 2),
                ignition_velocity=round(state["ign_velocity"], 1),
                exit_reason=reason)


def simulate_trades(bid, ask, msc, point, idx, direction, velocity,
                    lot=0.01, cooldown_ms=1000):
    """Replay ticks tick-by-tick and return ``(trades, open_skipped)``."""
    trades = []
    free_from = 0
    counter_needed = int(config.KIN_DECEL_COUNTER_TICKS)

    for k in range(len(idx)):
        i = int(idx[k])
        if i < free_from or i + 2 >= len(msc):
            continue
        sign = int(direction[k])
        entry = ask[i] if sign > 0 else bid[i]
        state = dict(dir="BUY" if sign > 0 else "SELL", entry=entry,
                     entry_msc=int(msc[i]), peak=0.0, ign_velocity=float(velocity[k]))
        ignition_v = max(float(velocity[k]), 1e-9)
        lock_level = None
        counter = 0
        prev_profit = 0.0
        exit_trade = None

        for j in range(i + 1, len(msc)):
            price = bid[j] if sign > 0 else ask[j]
            profit = (price - entry) / point * sign
            elapsed_s = (msc[j] - msc[i]) / 1000.0
            if profit > state["peak"]:
                state["peak"] = profit

            if profit <= -config.KIN_SL_POINTS:
                # A stop cannot fill worse than the stop price plus a small
                # slippage allowance, even if the tape gaps through it.
                worst = -(config.KIN_SL_POINTS + config.KIN_SL_SLIPPAGE_POINTS)
                fill = price if profit >= worst else entry - sign * (-worst) * point
                exit_trade = _close_trade(state, fill, point, SL_EXIT, msc[j], lot)
                break

            if state["peak"] >= config.KIN_LOCK_TRIGGER_POINTS:
                trail = max(config.KIN_LOCK_OFFSET_POINTS,
                            state["peak"] - config.KIN_TRAIL_BEHIND_POINTS)
                lock_level = trail if lock_level is None else max(lock_level, trail)
                if profit <= lock_level:
                    exit_trade = _close_trade(state, price, point, TRAIL_EXIT, msc[j], lot)
                    break

            if profit >= config.KIN_DECEL_PROFIT_POINTS:
                counter = counter + 1 if profit < prev_profit else 0
                back = min(j, 2)
                dt_s = max((msc[j] - msc[j - back]) / 1000.0, 1e-6)
                inst_v = abs(price - (bid[j - back] if sign > 0 else ask[j - back])) / point / dt_s
                if counter >= counter_needed or inst_v < config.KIN_DECEL_VEL_RATIO * ignition_v:
                    exit_trade = _close_trade(state, price, point, DECEL_EXIT, msc[j], lot)
                    break

            if elapsed_s >= config.KIN_MAX_HOLD_SECONDS:
                exit_trade = _close_trade(state, price, point, TIME_EXIT, msc[j], lot)
                break

            prev_profit = profit

        if exit_trade is not None:
            trades.append(exit_trade)
            free_from = j + 1
            while free_from < len(msc) and msc[free_from] < msc[j] + cooldown_ms:
                free_from += 1
    return trades


def stats(trades):
    """Aggregate physics/performance telemetry for the HFT pod."""
    if not trades:
        return dict(n=0, wr=0.0, pf=0.0, net_usd=0.0, max_dd_usd=0.0, max_dd_pct=0.0,
                    avg_duration_s=0.0, median_duration_s=0.0, exits={}, equity=[], best=0.0,
                    worst=0.0, avg_win=0.0, avg_loss=0.0)
    pnl = np.array([t["profit_usd"] for t in trades], dtype="float64")
    wins, losses = pnl[pnl > 0], pnl[pnl < 0]
    gross_win, gross_loss = float(wins.sum()), float(-losses.sum())
    equity = np.cumsum(pnl) + 10.0
    peak = np.maximum.accumulate(equity)
    dd = peak - equity
    durations = np.array([t["duration_s"] for t in trades], dtype="float64")
    exits = {}
    for t in trades:
        exits[t["exit_reason"]] = exits.get(t["exit_reason"], 0) + 1
    return dict(n=len(trades),
                wr=round(100.0 * len(wins) / len(trades), 1),
                pf=round(gross_win / gross_loss, 2) if gross_loss > 0 else float("inf"),
                net_usd=round(float(pnl.sum()), 2),
                max_dd_usd=round(float(dd.max()), 2),
                max_dd_pct=round(100.0 * float((dd / peak).max()), 1),
                avg_duration_s=round(float(durations.mean()), 2),
                median_duration_s=round(float(np.median(durations)), 2),
                exits=dict(sorted(exits.items(), key=lambda kv: -kv[1])),
                equity=[round(float(v), 2) for v in equity],
                best=round(float(pnl.max()), 2),
                worst=round(float(pnl.min()), 2),
                avg_win=round(float(wins.mean()), 2) if len(wins) else 0.0,
                avg_loss=round(float(losses.mean()), 2) if len(losses) else 0.0)


def run(ticks, point=None, lot=0.01, verbose=True):
    """Full HFT pod over a raw tick frame. Returns the telemetry dict."""
    point = float(point or getattr(config, "POINT_SIZE", 0.01))
    bid, ask, msc, mid = prepare_ticks(ticks)
    idx, direction, velocity, eff = find_ignitions(bid, ask, msc, mid, point)
    trades = simulate_trades(bid, ask, msc, point, idx, direction, velocity, lot=lot)
    report = stats(trades)
    report.update(quote_changes=int(len(msc)), ignitions=int(len(idx)),
                  avg_ignition_velocity=round(float(velocity.mean()), 1) if len(velocity) else 0.0,
                  avg_efficiency=round(float(eff.mean()), 3) if len(eff) else 0.0,
                  spread_p50_pts=round(float(np.median((ask - bid) / point)) if len(bid) else 0.0, 1))
    report["trades"] = trades
    if verbose:
        print_report(report)
    return report


def print_report(report):
    print("\n########## KINEMATIC HFT PHYSICS REPORT ##########")
    print(f" quote changes / ignitions : {report['quote_changes']:,} / {report['ignitions']:,}"
          f"  (avg v={report['avg_ignition_velocity']} pts/s, eta={report['avg_efficiency']})")
    print(f" spread p50 (points)       : {report['spread_p50_pts']}")
    print(f" HFT trades                : {report['n']}")
    if report["n"]:
        print(f" Win rate                  : {report['wr']}%")
        print(f" Profit factor             : {report['pf']}")
        print(f" Net profit                : ${report['net_usd']}")
        print(f" Max drawdown              : ${report['max_dd_usd']} ({report['max_dd_pct']}%)")
        print(f" Avg / median duration     : {report['avg_duration_s']}s / {report['median_duration_s']}s")
        print(f" Avg win / avg loss        : ${report['avg_win']} / ${report['avg_loss']}")
        print(f" Best / worst trade        : ${report['best']} / ${report['worst']}")
        print(" Exit reasons              :")
        for reason, count in report["exits"].items():
            print(f"   {reason:<20} {count}")
    print("##################################################\n")
