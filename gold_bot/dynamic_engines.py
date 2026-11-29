"""
dynamic_engines.py
==================
Four pure-microstructure engines with **zero fixed price thresholds**.

Every gate is a quantile of a live rolling distribution (90th/92nd/95th
percentile of the engine's own recent signal), and every stop/target is an
adaptive multiple of the rolling ``micro_atr`` and the live spread.  Nothing
is expressed in points or dollars.

Engines
-------
``DynamicKalmanOscillator``   adaptive Kalman fair value + innovation z
                              percentile + tick-flow-imbalance reversal
``TickImbalanceImpulseRider`` tick arrival rate (lambda) + order-flow
                              imbalance + directional path velocity
``MicroVolatilityVoidSnap``   range expansion percentile: burst follow and
                              liquidity-void snap-back
``FractalRegimeAdaptiveEngine`` rolling fractal efficiency ratio above/below
                              its own median: trend stacking vs fade

The module also exposes :class:`UnifiedMasterEngine`, which merges the four
engines with coach-tuned consent weights.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field

import numpy as np
import pandas as pd

import config
import dynamic_target_engine as dte
from strategy_engine import Signal

ENGINE_NAMES = (
    "DynamicKalmanOscillator",
    "TickImbalanceImpulseRider",
    "MicroVolatilityVoidSnap",
    "FractalRegimeAdaptiveEngine",
)

# Every number below is either a quantile, a multiple of micro_atr/spread, or a
# window length -- never a price/point threshold.
DEFAULT_PARAMS = {
    "DynamicKalmanOscillator": dict(
        z_quantile=0.90, tfi_quantile=0.55, velocity_cap_q=0.80,
        sl_atr=1.15, tp_atr=1.90, tp_rr=1.90, be_frac=0.40, lock_frac=0.22,
        trail_frac=0.55, limit_frac=0.12, max_hold=28,
    ),
    "TickImbalanceImpulseRider": dict(
        lambda_quantile=0.90, ofi_min=0.30, velocity_quantile=0.70, chase_cap=0.80,
        sl_atr=0.95, tp_atr=1.70, tp_rr=1.80, be_frac=0.40, lock_frac=0.22,
        trail_frac=0.50, limit_frac=0.00, max_hold=20,
    ),
    "MicroVolatilityVoidSnap": dict(
        expansion_quantile=0.92, wick_frac=0.38, body_frac=0.45, chase_cap=0.85,
        sl_atr=1.05, tp_atr=1.80, tp_rr=1.90, be_frac=0.38, lock_frac=0.22,
        trail_frac=0.45, limit_frac=0.00, max_hold=18,
    ),
    "FractalRegimeAdaptiveEngine": dict(
        er_quantile=0.50, stretch_quantile=0.85, wick_frac=0.38, body_frac=0.40,
        chase_cap=0.82,
        sl_atr=1.10, tp_atr=2.00, tp_rr=2.00, be_frac=0.45, lock_frac=0.22,
        trail_frac=0.60, limit_frac=0.10, max_hold=30,
    ),
}

UNIFIED_PARAMS = dict(
    consent_min=2, veto_weight=0.55, weight_scale=1.0,
    max_slots=4, trail_frac=0.55, risk_pct=0.06, free_roll=True,
)

_WINDOW = 300
_EPS = 1e-12


def deep_copy(params):
    return {k: dict(v) for k, v in params.items()}


def _pct(values, v):
    """Empirical percentile rank of ``v`` inside the rolling window."""
    arr = np.asarray(values, dtype="float64")
    arr = arr[np.isfinite(arr)]
    if arr.size == 0:
        return 0.0
    return float(np.count_nonzero(arr <= v) / arr.size)


def _q(values, q):
    """Fast quantile via kth selection (np.quantile is ~20x slower)."""
    arr = np.asarray(values, dtype="float64")
    arr = arr[np.isfinite(arr)]
    if arr.size == 0:
        return float("inf")
    k = int(q * (arr.size - 1))
    return float(np.partition(arr, k)[k])


@dataclass
class Snapshot:
    """Causal microstructure snapshot of the last bar."""

    micro_atr: float
    spread: float
    z: float
    z_gate: float
    tfi: float
    tfi_gate: float
    velocity: float
    velocity_gate: float
    lam_ratio: float
    lam_gate: float
    ofi: float
    expansion: float
    expansion_gate: float
    er: float
    er_median: float
    stretch: float
    stretch_gate: float
    body: float
    wick_hi: float
    wick_lo: float
    rng: float
    trend: int
    direction_bias: int
    regime: str
    close: float
    ema: float = 0.0
    z_pct: float = 0.0
    velocity_pct: float = 0.0
    lam_pct: float = 0.0
    tfi_pct: float = 0.0
    expansion_pct: float = 0.0
    er_pct: float = 0.0
    stretch_pct: float = 0.0
    weights: dict = field(default_factory=dict)


def _series(df):
    return (df["open"].to_numpy(dtype="float64"),
            df["high"].to_numpy(dtype="float64"),
            df["low"].to_numpy(dtype="float64"),
            df["close"].to_numpy(dtype="float64"))


def _roll_mean(a, k):
    if len(a) < k:
        return np.array([a.mean()]) if len(a) else np.array([])
    return np.convolve(a, np.ones(k) / k, mode="valid")


def _roll_std(a, k):
    if len(a) < k:
        return np.array([a.std()]) if len(a) else np.array([])
    win = np.lib.stride_tricks.sliding_window_view(a, k)
    return win.std(axis=1)


_ARRAYS: dict = {}


def set_frame_arrays(df):
    """Cache the raw numeric columns of a backtest frame (called once per run)."""
    _ARRAYS.clear()
    if df is None or len(df) == 0:
        return
    _ARRAYS.update(
        n=len(df),
        o=df["open"].to_numpy(dtype="float64"),
        h=df["high"].to_numpy(dtype="float64"),
        l=df["low"].to_numpy(dtype="float64"),
        c=df["close"].to_numpy(dtype="float64"),
        v=(df["tick_volume"].to_numpy(dtype="float64")
           if "tick_volume" in df.columns else np.ones(len(df))),
        atr=(df["atr_points"].to_numpy(dtype="float64")
             if "atr_points" in df.columns else None))


def snapshot(df, point=0.01, spread=None) -> Snapshot | None:
    """All dynamic gates from the last ``_WINDOW`` bars, numpy-only (causal)."""
    n = len(df)
    if n < 80:
        return None
    w = min(n, _WINDOW)
    a = _ARRAYS
    if a and n <= a["n"]:
        stop = n
        o = a["o"][stop - w:stop]; h = a["h"][stop - w:stop]
        l = a["l"][stop - w:stop]; c = a["c"][stop - w:stop]
        vol = a["v"][stop - w:stop]
        atr_col = None if a["atr"] is None else a["atr"][stop - w:stop]
    else:
        o = df["open"].to_numpy(dtype="float64")[-w:]
        h = df["high"].to_numpy(dtype="float64")[-w:]
        l = df["low"].to_numpy(dtype="float64")[-w:]
        c = df["close"].to_numpy(dtype="float64")[-w:]
        vol = (df["tick_volume"].to_numpy(dtype="float64")[-w:]
               if "tick_volume" in df.columns else np.ones(w))
        atr_col = (df["atr_points"].to_numpy(dtype="float64")[-w:]
                   if "atr_points" in df.columns else None)
    spread = float(config.MICRO_SPREAD_POINTS if spread is None else spread)

    rng_pts = (h - l) / point
    micro_atr = float(np.nanmean(atr_col[-20:])) if atr_col is not None else float(np.nanmean(rng_pts[-20:]))
    micro_atr = max(micro_atr, spread)

    k_fast = 12
    fair = np.full(w, c[0])
    if w >= k_fast:
        fair[k_fast - 1:] = _roll_mean(c, k_fast)
    resid = c - fair
    k_sd = 30
    sd = np.full(w, np.nan)
    if w >= k_sd:
        sd[k_sd - 1:] = _roll_std(resid, k_sd)
    with np.errstate(divide="ignore", invalid="ignore"):
        z_series = resid / np.where((sd > 0) & np.isfinite(sd), sd, np.nan)
    z_gate = _q(np.abs(z_series[:-1]), 0.90)

    flow = (c - o) / np.maximum(h - l, _EPS)
    tfi_s = np.full(w, np.nan)
    if w >= 3:
        tfi_s[2:] = _roll_mean(flow, 3)
    tfi = float(tfi_s[-1]) if np.isfinite(tfi_s[-1]) else 0.0
    tfi_gate = _q(np.abs(tfi_s[:-1]), 0.55)

    k = 5
    vel = np.zeros(w)
    if w > k:
        vel[k:] = (c[k:] - c[:-k]) / k / point
    velocity = float(vel[-1])
    velocity_gate = _q(np.abs(vel[:-1]), 0.70)

    vol_med = np.full(w, np.nan)
    if w >= 10:
        vol_med[9:] = _roll_mean(vol, 10)
    lam = vol / np.maximum(vol_med, 1.0)
    lam_ratio = float(lam[-1]) if np.isfinite(lam[-1]) else 1.0
    lam_gate = _q(lam[:-1], 0.90)

    k_ofi = 5
    signed = np.sign(c - o) * vol
    ofi = float(np.nansum(signed[-k_ofi:]) / max(1.0, np.nansum(vol[-k_ofi:])))

    rng_med = np.full(w, np.nan)
    if w >= 10:
        rng_med[9:] = _roll_mean(rng_pts, 10)
    expansion_series = rng_pts / np.maximum(rng_med, _EPS)
    expansion = float(expansion_series[-1]) if np.isfinite(expansion_series[-1]) else 1.0
    expansion_gate = _q(expansion_series[:-1], 0.92)

    k_er = 20
    abs_diff = np.abs(np.diff(c))
    csum = np.r_[0.0, np.cumsum(abs_diff)]
    den = np.full(w, np.nan)
    for i in range(k_er, w):
        den[i] = csum[i] - csum[i - k_er]
    num = np.full(w, np.nan)
    num[k_er:] = np.abs(c[k_er:] - c[:-k_er])
    with np.errstate(divide="ignore", invalid="ignore"):
        er_series = num / np.maximum(den, _EPS)
    er = float(er_series[-1]) if np.isfinite(er_series[-1]) else 0.0
    er_median = _q(er_series[:-1], 0.50)

    stretch_s = np.abs((c - fair) / point)
    stretch = float(stretch_s[-1])
    stretch_gate = _q(stretch_s[:-1], 0.85)

    body = abs(float(c[-1] - o[-1]))
    wick_hi = float(h[-1] - max(o[-1], c[-1]))
    wick_lo = float(min(o[-1], c[-1]) - l[-1])
    bar_rng = max(float(h[-1] - l[-1]), _EPS)

    slope = float(fair[-1] - fair[-min(w, 21)])
    trend = 1 if slope > 0 else (-1 if slope < 0 else 0)
    if er <= er_median:
        regime = "SIDEWAYS"
    elif trend > 0:
        regime = "UP"
    elif trend < 0:
        regime = "DOWN"
    else:
        regime = "SIDEWAYS"

    return Snapshot(
        micro_atr=micro_atr, spread=spread,
        z=float(z_series[-1]) if np.isfinite(z_series[-1]) else 0.0, z_gate=z_gate,
        tfi=tfi, tfi_gate=tfi_gate,
        velocity=velocity, velocity_gate=velocity_gate,
        lam_ratio=lam_ratio, lam_gate=lam_gate, ofi=ofi,
        expansion=expansion, expansion_gate=expansion_gate,
        er=er, er_median=er_median, stretch=stretch, stretch_gate=stretch_gate,
        body=body, wick_hi=wick_hi, wick_lo=wick_lo, rng=bar_rng,
        trend=trend, direction_bias=0, regime=regime,
        close=float(c[-1]), ema=float(fair[-1]),
        z_pct=_pct(np.abs(z_series[:-1]), abs(z_series[-1]) if np.isfinite(z_series[-1]) else 0.0),
        velocity_pct=_pct(np.abs(vel[:-1]), abs(velocity)),
        lam_pct=_pct(lam[:-1], lam_ratio),
        tfi_pct=_pct(np.abs(tfi_s[:-1]), abs(tfi)),
        expansion_pct=_pct(expansion_series[:-1], expansion),
        er_pct=_pct(er_series[:-1], er),
        stretch_pct=_pct(stretch_s[:-1], stretch),
    )


def _signal(name, direction, s: Snapshot, params, point, equity=None, risk_pct=None):
    """Build a Signal whose SL/TP/BE/trail are adaptive multiples."""
    geom = dte.dynamic_geometry(
        s.micro_atr, s.spread, sl_atr=params["sl_atr"], tp_atr=params["tp_atr"],
        tp_rr=params["tp_rr"], be_frac=params["be_frac"],
        lock_frac=params["lock_frac"], trail_frac=params["trail_frac"],
        equity=equity, risk_pct=risk_pct)
    entry = s.close
    if direction == "BUY":
        sl, tp = entry - geom["sl_points"] * point, entry + geom["tp_points"] * point
        limit = entry - params.get("limit_frac", 0.0) * s.micro_atr * point
    else:
        sl, tp = entry + geom["sl_points"] * point, entry - geom["tp_points"] * point
        limit = entry + params.get("limit_frac", 0.0) * s.micro_atr * point
    limit_frac = params.get("limit_frac", 0.0)
    return Signal(
        signal=direction, strategy=name, entry=round(entry, 5),
        sl=round(sl, 5), tp=round(tp, 5), atr_points=round(s.micro_atr, 1),
        confidence_score=round(min(0.99, 0.60 + 0.10 * geom["score"]), 3),
        regime=s.regime, reason=f"{name} er={s.er:.2f} z={s.z:.2f} lam={s.lam_ratio:.2f}",
        entry_type="LIMIT" if limit_frac > 0 else "MARKET",
        limit_price=round(limit, 5) if limit_frac > 0 else 0.0,
        tp_points=geom["tp_points"], sl_points=geom["sl_points"],
        be_trigger=geom["be_trigger"], be_lock=geom["be_lock"],
        trail_start=geom["trail_start"], max_hold_minutes=int(params["max_hold"]),
        tier="SCALP", score=round(geom["score"], 4),
        council_consensus=1, council_boosted=False,
    )


# ---------------------------------------------------------------------------
# Engine 1 -- Kalman oscillator
# ---------------------------------------------------------------------------
def kalman_oscillator(s: Snapshot, p):
    if s.z_pct < p["z_quantile"]:
        return None
    if s.velocity_pct > p["velocity_cap_q"]:
        return None                      # a real impulse, not an oscillation
    if s.tfi_pct < p["tfi_quantile"]:
        return None
    if s.z > 0 and s.tfi > 0:            # flow must already turn back
        return None
    if s.z < 0 and s.tfi < 0:
        return None
    return "SELL" if s.z > 0 else "BUY"


# ---------------------------------------------------------------------------
# Engine 2 -- tick imbalance impulse rider
# ---------------------------------------------------------------------------
def impulse_rider(s: Snapshot, p):
    if s.lam_pct < p["lambda_quantile"] or s.lam_ratio < 1.0:
        return None
    if abs(s.ofi) < p["ofi_min"]:
        return None
    if s.velocity_pct < p["velocity_quantile"]:
        return None
    if s.stretch_pct > p["chase_cap"]:
        return None                      # never chase an already-extended move
    if math.copysign(1.0, s.ofi) != math.copysign(1.0, s.velocity):
        return None
    return "BUY" if s.ofi > 0 else "SELL"


# ---------------------------------------------------------------------------
# Engine 3 -- volatility void / snap-back
# ---------------------------------------------------------------------------
def void_snap(s: Snapshot, p):
    if s.expansion_pct < p["expansion_quantile"]:
        return None
    if s.body >= p["body_frac"] * s.rng:
        if s.stretch_pct > p["chase_cap"]:
            return None                  # the burst is already stretched
        return "BUY" if s.close > s.ema else "SELL"
    if s.wick_hi >= p["wick_frac"] * s.rng and s.close < s.ema:
        return "SELL"                   # long upper wick into the void
    if s.wick_lo >= p["wick_frac"] * s.rng and s.close > s.ema:
        return "BUY"
    return None


# ---------------------------------------------------------------------------
# Engine 4 -- fractal regime chameleon
# ---------------------------------------------------------------------------
def fractal_regime(s: Snapshot, p):
    if s.er_pct >= p["er_quantile"]:
        # efficiency high = trend tape: stack with the mean slope
        if s.stretch_pct > p["chase_cap"]:
            return None
        if s.trend > 0 and s.close >= s.ema and s.body >= p["body_frac"] * s.rng:
            return "BUY"
        if s.trend < 0 and s.close <= s.ema and s.body >= p["body_frac"] * s.rng:
            return "SELL"
        return None
    if s.stretch_pct < p["stretch_quantile"]:
        return None
    if s.close > s.ema and s.wick_hi >= p["wick_frac"] * s.rng:
        return "SELL"
    if s.close < s.ema and s.wick_lo >= p["wick_frac"] * s.rng:
        return "BUY"
    return None


ENGINE_FNS = {
    "DynamicKalmanOscillator": kalman_oscillator,
    "TickImbalanceImpulseRider": impulse_rider,
    "MicroVolatilityVoidSnap": void_snap,
    "FractalRegimeAdaptiveEngine": fractal_regime,
}


class DynamicEngineSuite:
    """Runs the configured engines on the last bar and returns one Signal."""

    def __init__(self, params=None, unified=None, engines=None):
        self.params = deep_copy(params or DEFAULT_PARAMS)
        self.engines = tuple(engines or ENGINE_NAMES)
        self.unified = dict(UNIFIED_PARAMS)
        if unified:
            self.unified.update(unified)
        self.point = 0.01
        self.equity = None
        self.risk_pct = None
        self.last_snapshot = None
        self.fires = {k: 0 for k in ENGINE_NAMES}

    def candidates(self, df, point=0.01, spread=None):
        snap = snapshot(df, point=point, spread=spread)
        if snap is None:
            return None, []
        self.last_snapshot = snap
        out = []
        for name in self.engines:
            d = ENGINE_FNS[name](snap, self.params[name])
            if d:
                self.fires[name] += 1
                out.append((name, d))
        return snap, out

    def signal(self, df, point=0.01, spread=None):
        snap, cands = self.candidates(df, point=point, spread=spread)
        if not cands:
            return None
        if len(cands) == 1:
            name, direction = cands[0]
            sig = _signal(name, direction, snap, self.params[name], point,
                          self.equity, self.risk_pct)
            sig.council_consensus = 1
            return sig
        return self._unify(snap, cands, point)

    def _unify(self, snap, cands, point):
        buys = [c for c in cands if c[1] == "BUY"]
        sells = [c for c in cands if c[1] == "SELL"]
        w = self.unified
        if buys and sells:
            if min(len(buys), len(sells)) >= w["consent_min"]:
                return None                     # genuine conflict -> stand aside
            pool = buys if len(buys) >= len(sells) else sells
        else:
            pool = buys or sells
        if len(pool) < w["consent_min"] and len(pool) < len(cands):
            return None
        name, direction = max(pool, key=lambda c: self.params[c[0]]["tp_rr"])
        sig = _signal(name, direction, snap, self.params[name], point,
                      self.equity, self.risk_pct)
        sig.council_consensus = len(pool)
        sig.confidence_score = round(min(0.99, sig.confidence_score
                                        + 0.05 * (len(pool) - 1) * w["weight_scale"]), 3)
        if len(pool) >= w["consent_min"]:
            sig.council_boosted = True
            sig.tp_points = round(min(sig.tp_points * 1.25,
                                      sig.sl_points * 6.0), 1)
            if direction == "BUY":
                sig.tp = round(sig.entry + sig.tp_points * point, 5)
            else:
                sig.tp = round(sig.entry - sig.tp_points * point, 5)
        return sig


class UnifiedMasterEngine(DynamicEngineSuite):
    """Single organism: same 4 engines, coach-tuned consent/veto/slots."""


_ACTIVE = {"suite": None}


def set_active(suite: DynamicEngineSuite | None):
    _ACTIVE["suite"] = suite


def active_suite() -> DynamicEngineSuite | None:
    if _ACTIVE["suite"] is None:
        _ACTIVE["suite"] = DynamicEngineSuite()
    return _ACTIVE["suite"]


def enabled() -> bool:
    return bool(getattr(config, "DYNAMIC_ENGINES_ONLY", False))
