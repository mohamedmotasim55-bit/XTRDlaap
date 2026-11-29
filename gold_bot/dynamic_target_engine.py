"""Dynamic SL/TP calibrated for medium and explosive Gold waves.

SL: clamp(0.58 * ATR, 55, 74) pts -> max $0.74 risk per 0.01 lot.
TP: 145-420 pts, scaled by pulse intensity, M5 ADX and ATR expansion,
    while keeping Reward/Risk inside 2.4x-5.5x.
"""
from __future__ import annotations

import config


def _clamp(x, lo, hi):
    return max(lo, min(hi, x))


MICRO_SPECS = {
    "Kalman_TickFlow_Oscillator": ("KALMAN_SL_POINTS", "KALMAN_TP_MIN",
                                   "KALMAN_TP_MAX", "KALMAN_BE_TRIGGER", "KALMAN_BE_LOCK"),
    "MicroSwing_ExhaustionFade": ("MICRO_SWING_SL_POINTS", "MICRO_SWING_TP_MIN",
                                  "MICRO_SWING_TP_MAX", "MICRO_SWING_BE_TRIGGER",
                                  "MICRO_SWING_BE_LOCK"),
    "Micro_Sweep_FVG_Retest": ("MICRO_SWEEP_SL_POINTS", "MICRO_SWEEP_TP_MIN",
                               "MICRO_SWEEP_TP_MAX", "MICRO_SWEEP_BE_TRIGGER",
                               "MICRO_SWEEP_BE_LOCK"),
    "Micro_Sweep_TrendContinuation": ("MICRO_SWEEP_SL_POINTS", "MICRO_SWEEP_TP_MIN",
                                      "MICRO_SWEEP_TP_MAX", "MICRO_SWEEP_BE_TRIGGER",
                                      "MICRO_SWEEP_BE_LOCK"),
}


def dynamic_geometry(micro_atr, spread, sl_atr=1.10, tp_atr=2.40, tp_rr=2.20,
                     be_frac=0.42, lock_frac=0.14, trail_frac=0.55,
                     equity=None, risk_pct=None, min_lot=0.01):
    """Step 29: SL/TP/BE/trail as pure multiples of live micro_atr + spread.

    No constant is expressed in points: scaling ``micro_atr`` or ``spread``
    moves every level proportionally, and the target always clears spread
    friction by construction (``tp = max(tp_atr*atr, tp_rr*sl + spread)``).
    """
    atr = max(float(micro_atr or 0.0), 1e-9)
    spread = max(float(spread or 0.0), 0.0)
    sl = max(sl_atr * atr + 0.25 * spread, 0.35 * spread)
    if equity and risk_pct:
        # The minimum lot is the only size available to a micro account, so the
        # stop distance *is* the risk control: never let one stop cost more than
        # the per-trade risk budget (XAUUSD: 0.01 lot = $0.01 per point).
        budget_pts = float(equity) * float(risk_pct) / (float(min_lot) * 1.0)
        floor = max(0.35 * atr, 2.2 * spread)
        sl = min(sl, max(floor, budget_pts))
    # reward/risk is measured *net* of the spread round-trip
    tp = max(tp_atr * atr, tp_rr * (sl + spread) + spread)
    tp = min(tp, 5.0 * sl)
    # BE/trail are fractions of the *target*: protecting 14 % of a 3R target
    # still books a real profit, whereas protecting 14 % of the stop books the
    # spread.  Both are floored so they always clear the spread round-trip.
    be_trigger = max(be_frac * tp, 3.0 * spread)
    be_lock = max(lock_frac * tp, 1.25 * spread)
    trail_start = max(trail_frac * tp, 3.4 * spread)
    net_rr = (tp - spread) / (sl + spread)
    score = _clamp((net_rr - 1.0) / 3.0, 0.0, 1.0)
    return dict(sl_points=round(sl, 1), tp_points=round(tp, 1),
                be_trigger=round(be_trigger, 1),
                be_lock=round(be_lock, 1),
                trail_start=round(trail_start, 1),
                net_rr=round(net_rr, 3), score=score)


def micro_targets(engine, pulse_intensity, atr_points, boost=0.0, consensus=1):
    """Fast micro-scalp geometry for the 3 council engines."""
    sl_key, tp_min_key, tp_max_key, be_key, lock_key = MICRO_SPECS[engine]
    sl = _clamp(float(getattr(config, sl_key)),
                config.MICRO_SL_MIN_POINTS, config.MICRO_SL_MAX_POINTS)
    tp_min, tp_max = float(getattr(config, tp_min_key)), float(getattr(config, tp_max_key))
    pulse = _clamp(float(pulse_intensity or 0.0), 1.0, 4.0)
    mix = _clamp((pulse - 1.45) / 1.55, 0.0, 1.0)
    tp = tp_min + (tp_max - tp_min) * mix
    # A 26-pt spread makes anything under ~175 pts negative-EV: enforce the
    # hard point floor *and* a net reward/risk floor of MICRO_MIN_RR.
    spread = float(getattr(config, "MICRO_SPREAD_POINTS", 26.0))
    floor = max(config.MICRO_TP_FLOOR_POINTS,
                config.MICRO_MIN_RR * (sl + spread) + spread)
    floor = min(floor, config.MICRO_TP_CEILING_POINTS)
    tp = max(tp, floor)
    if consensus >= 2:
        tp = max(tp * (1.0 + boost), floor)
    tp = min(tp, config.MICRO_TP_CEILING_POINTS)
    return dict(tier="SCALP", score=round(mix, 4), consensus=int(consensus),
                tp_points=round(tp, 1), sl_points=round(sl, 1),
                be_trigger=float(getattr(config, be_key)),
                be_lock=float(getattr(config, lock_key)),
                trail_start=float(getattr(config, be_key)) + 10.0,
                max_hold_minutes=config.MICRO_MAX_HOLD_MINUTES)


def select_targets(pulse_intensity, atr_points, m5_adx=0.0, atr_ratio=1.0,
                   m5_aligned=False, consensus=0, momentum=False,
                   tight=False) -> dict:
    pulse = _clamp(float(pulse_intensity or 0.0), 1.0, 4.0)
    atr_points = float(atr_points or 0.0)
    if tight:
        sl = config.REALTICK_SL_POINTS
    else:
        sl = _clamp(0.58 * atr_points, 58.0, 74.0)

    pulse_s = _clamp((pulse - 1.45) / 1.55, 0.0, 1.0)
    adx_s = _clamp((float(m5_adx or 0.0) - 21.0) / 20.0, 0.0, 1.0)
    atr_s = _clamp((float(atr_ratio or 1.0) - 0.9) / 0.6, 0.0, 1.0)
    mix = 0.5 * pulse_s + 0.3 * adx_s + 0.2 * atr_s

    tp = 145.0 + 275.0 * mix
    if m5_aligned:
        tp += 15.0
    if consensus >= 3:
        tp += 15.0

    if tight:
        # v1.29 fast-scalp geometry: ~2.0R on a 52-point stop, cash out in minutes.
        tp = _clamp(tp, config.REALTICK_TP_MIN_POINTS, config.REALTICK_TP_MAX_POINTS)
        tier = "SCALP"
        return dict(tier=tier, score=round(_clamp(mix, 0.0, 1.0), 4),
                    consensus=int(consensus), tp_points=round(tp, 1),
                    sl_points=round(sl, 1),
                    be_trigger=config.REALTICK_BE_TRIGGER,
                    be_lock=config.REALTICK_BE_LOCK,
                    trail_start=config.REALTICK_BE_TRIGGER + 10.0,
                    max_hold_minutes=config.REALTICK_MAX_HOLD_MINUTES)

    tp = _clamp(tp, 200.0, 420.0)
    tp = max(tp, 2.4 * sl)
    tp = min(tp, 5.5 * sl, 420.0)

    tier = "T1" if tp < 220.0 else ("T2" if tp < 320.0 else "T3")
    return dict(tier=tier, score=round(_clamp(mix, 0.0, 1.0), 4),
                consensus=int(consensus), tp_points=round(tp, 1),
                sl_points=round(sl, 1), be_trigger=38.0, be_lock=12.0,
                trail_start=65.0, max_hold_minutes=config.MAX_SCALP_HOLD_MINUTES)
