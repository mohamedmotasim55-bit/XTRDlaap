"""
kalman_engine.py
================
1D adaptive Kalman filter for high-frequency Gold market making.

``kalman_mean`` is the zero-lag fair value estimate and ``kalman_std`` the
dynamic innovation volatility, so ``z = (price - mean) / std`` measures how far
the tape has stretched from equilibrium. ``TFI`` (tick-flow imbalance) measures
whether the most recent micro-flow has already turned back toward the mean --
the classic market-making reversion trigger.
"""

from __future__ import annotations

import numpy as np
import pandas as pd

import config


class Kalman1D:
    """Scalar Kalman filter (random-walk state, unit measurement)."""

    def __init__(self, q=1e-4, r=1e-2, initial=None):
        self.q = float(q)
        self.r = float(r)
        self.mean = float(initial) if initial is not None else None
        self.p = 1.0

    def update(self, z):
        if self.mean is None:
            self.mean = float(z)
            return self.mean
        self.p += self.q
        k = self.p / (self.p + self.r)
        self.mean += k * (float(z) - self.mean)
        self.p *= (1.0 - k)
        return self.mean


def kalman_series(prices, q=None, r=None, warmup=20):
    """Return ``(mean, std, zscore)`` arrays aligned with ``prices``."""
    q = config.KALMAN_Q if q is None else q
    r = config.KALMAN_R if r is None else r
    prices = np.asarray(prices, dtype="float64")
    n = len(prices)
    mean = np.empty(n)
    std = np.full(n, np.nan)
    zs = np.full(n, np.nan)
    f = Kalman1D(q=q, r=r, initial=prices[0] if n else None)
    resid = np.empty(n)
    for k in range(n):
        m = f.update(prices[k])
        mean[k] = m
        resid[k] = prices[k] - m
    # Dynamic volatility: rolling dispersion of the tape itself, floored so a
    # dead-flat window cannot manufacture an infinite z-score.
    roll = pd.Series(prices).rolling(max(warmup, 5), min_periods=5).std().to_numpy()
    std[:] = np.maximum(np.nan_to_num(roll, nan=config.KALMAN_MIN_STD_USD),
                        config.KALMAN_MIN_STD_USD)
    zs = resid / std
    return mean, std, zs


def tick_flow_imbalance(opens, closes, window=None):
    """Net directional tick pressure over the last ``window`` bars, in [-1, 1]."""
    window = int(window or config.KALMAN_TFI_WINDOW)
    opens = np.asarray(opens, dtype="float64")[-window:]
    closes = np.asarray(closes, dtype="float64")[-window:]
    n = len(closes)
    if n == 0:
        return 0.0
    up = int(np.sum(closes > opens))
    down = int(np.sum(closes < opens))
    return (up - down) / float(n)


KALMAN_DIAG = {k: 0 for k in ("eval", "rej_atr", "rej_adx", "rej_z", "rej_stretch",
                             "rej_tfi", "rej_trend", "rej_pulse", "rej_wick", "fired")}


def tfi_series(opens, closes, window=None):
    """Rolling tick-flow imbalance series over the last ``window`` bars."""
    window = int(window or config.KALMAN_TFI_WINDOW)
    opens = np.asarray(opens, dtype="float64")
    closes = np.asarray(closes, dtype="float64")
    up = (closes > opens).astype("float64")
    down = (closes < opens).astype("float64")
    n = len(closes)
    if n < window:
        return np.zeros(n)
    def trailing(x, w):
        cum = np.concatenate(([0.0], np.cumsum(x)))
        starts = np.maximum(0, np.arange(n) - w + 1)
        return cum[1:] - cum[starts]

    return (trailing(up, window) - trailing(down, window)) / float(window)


def innovation_z(prices, window=None):
    """Z-score of the last residual versus its own recent dispersion.

    Standardising by the price dispersion (as ``kalman_series`` does) caps the
    score near 1.5 for any sustained stretch, so an institutional 2.15-sigma
    entry could never trigger. Dividing the residual by the residual volatility
    gives the classical innovation z-score instead.
    """
    window = int(window or config.KALMAN_WARMUP)
    mean, _, _ = kalman_series(prices)
    resid = np.asarray(prices, dtype="float64") - mean
    n = len(resid)
    if n < window:
        return np.zeros(n)
    out = np.zeros(n)
    floor = float(config.KALMAN_MIN_STD_USD)
    for i in range(window - 1, n):
        sd = float(np.std(resid[i - window + 1:i + 1]))
        out[i] = resid[i] / max(sd, floor)
    return out


def evaluate(df, ctx):
    """Kalman + TFI ignition check on the last closed M1 bar."""
    KALMAN_DIAG["eval"] += 1
    if df is None or len(df) < max(config.KALMAN_WARMUP, config.KALMAN_TFI_WINDOW + 2):
        return None
    if ctx.atr_points is None or ctx.atr_points < config.KALMAN_MIN_ATR_POINTS:
        KALMAN_DIAG["rej_atr"] += 1
        return None
    if ctx.m15_adx is not None and ctx.m15_adx >= config.KALMAN_MAX_M15_ADX:
        KALMAN_DIAG["rej_adx"] += 1
        return None
    pulse = float(getattr(ctx, "pulse", 0.0) or 0.0)
    if pulse < config.KALMAN_MIN_PULSE:
        KALMAN_DIAG["rej_pulse"] += 1
        return None

    closes = df["close"].to_numpy(dtype="float64")
    mean, std, zs = kalman_series(closes)
    z = float(innovation_z(closes)[-1])
    if not np.isfinite(z) or abs(z) < config.KALMAN_ENTRY_Z:
        KALMAN_DIAG["rej_z"] += 1
        return None

    opens = df["open"].to_numpy()
    tfi = tick_flow_imbalance(opens, closes)
    fast = tfi_series(opens, closes, config.KALMAN_TFI_FAST)[-1]
    # Reversion trigger: 12-bar order flow must already lean back toward the
    # mean (fast 4-bar flow is reported for diagnostics only).
    if z > 0 and tfi > -config.KALMAN_TFI_FLIP:
        KALMAN_DIAG["rej_tfi"] += 1
        return None
    if z < 0 and tfi < config.KALMAN_TFI_FLIP:
        KALMAN_DIAG["rej_tfi"] += 1
        return None

    direction = "SELL" if z > 0 else "BUY"
    overshoot = float(mean[-1] - closes[-1])
    point = getattr(ctx, "point", 0.01) or 0.01
    stretch_points = abs(overshoot) / point
    if stretch_points < config.KALMAN_MIN_STRETCH_POINTS:
        KALMAN_DIAG["rej_stretch"] += 1
        return None
    # Institutional extremes print a rejection wick; without one the stretch
    # is just M1 noise and the spread eats the trade.
    rng = float(getattr(ctx, "range", 0.0) or 0.0) or 1e-9
    wick = (getattr(ctx, "wick_high", 0.0) if direction == "SELL"
            else getattr(ctx, "wick_low", 0.0)) or 0.0
    if wick < config.KALMAN_MIN_WICK * rng:
        KALMAN_DIAG["rej_wick"] += 1
        return None
    # Do not fade into an actively trending tape: buying a dip is only a
    # reversion trade while the macro leg is not still accelerating lower.
    m5_slope = getattr(ctx, "m5_slope", None)
    m15_close = getattr(ctx, "m15_close", None)
    m15_ema50 = getattr(ctx, "m15_ema50", None)
    if m5_slope is not None and m15_close is not None and m15_ema50 is not None:
        if direction == "BUY" and m5_slope < 0 and m15_close < m15_ema50:
            KALMAN_DIAG["rej_trend"] += 1
            return None
        if direction == "SELL" and m5_slope > 0 and m15_close > m15_ema50:
            KALMAN_DIAG["rej_trend"] += 1
            return None
    KALMAN_DIAG["fired"] += 1
    return dict(direction=direction, zscore=round(z, 2), tfi=round(tfi, 2),
                tfi_fast=round(float(fast), 2),
                kalman_mean=float(mean[-1]), kalman_std=float(std[-1]),
                reversion_points=abs(overshoot))
