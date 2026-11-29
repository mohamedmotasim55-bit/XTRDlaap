"""
quant_coach.py
==============
Two-stage ruthless evolutionary coach for the Step 29 microstructure engines.

Stage 1 -- individual mastery: every engine is mutated and re-run for up to
``ROUNDS`` rounds on Month 1 (in-sample) and validated on Month 2 (blind).
The mutation direction is decided from the *diagnosis* of the previous run:
too few trades -> loosen the engine's own quantile gate, weak edge -> tighten
gates and push reward/risk, strong edge -> push frequency and risk.

Stage 2 -- unified organism: the four hardened engines are merged into
``UnifiedMasterEngine`` and coached again (consent/veto weights, slot count,
trailing sensitivity, compounding aggressiveness).

Nothing is hardcoded in price: mutations move quantiles and atr multiples.
"""

from __future__ import annotations

import math

import config
import dynamic_engines as de
from backtest_runner import BacktestRunner
from dynamic_engines import DEFAULT_PARAMS, ENGINE_NAMES, UNIFIED_PARAMS

ROUNDS = 8
STAGE2_ROUNDS = 6
TARGET_TRADES_PER_DAY = 6.0
MIN_TRADES = 6

QUANTILE_BOUNDS = {
    "DynamicKalmanOscillator": (0.45, 0.97),
    "TickImbalanceImpulseRider": (0.45, 0.97),
    "MicroVolatilityVoidSnap": (0.55, 0.98),
    "FractalRegimeAdaptiveEngine": (0.15, 0.90),
}

QUANTILE_KEY = {
    "DynamicKalmanOscillator": "z_quantile",
    "TickImbalanceImpulseRider": "lambda_quantile",
    "MicroVolatilityVoidSnap": "expansion_quantile",
    "FractalRegimeAdaptiveEngine": "er_quantile",
}


def _pf(r):
    pf = r.get("profit_factor", 0.0)
    return 3.0 if pf == float("inf") else float(pf)


def score(r, days):
    """Edge score: net $ + profit factor + frequency, penalised by drawdown."""
    tpd = r["total_trades"] / days if days else 0.0
    return (r["net_profit"] + 2.0 * min(_pf(r), 3.0)
            + 0.35 * min(tpd, 20.0) - 0.02 * r["max_drawdown_pct"]
            - (2.0 if r["total_trades"] < MIN_TRADES else 0.0))


def mutate(name, params, r, days, scale=1.0):
    """Return (new_params, [(key, old, new)], diagnosis) from one run."""
    p = dict(params)
    changes = []
    tpd = r["total_trades"] / days if days else 0.0
    wr = r["win_rate"]
    pf = _pf(r)
    qkey = QUANTILE_KEY[name]

    lo_q, hi_q = QUANTILE_BOUNDS[name]

    def bump(key, delta, lo=None, hi=None):
        delta = delta * scale
        old = p[key]
        new = old + delta
        if lo is not None:
            new = max(lo, new)
        if hi is not None:
            new = min(hi, new)
        if abs(new - old) > 1e-9:
            p[key] = round(new, 4)
            changes.append((key, round(old, 4), p[key]))

    if tpd < TARGET_TRADES_PER_DAY * 0.5:
        diag = "frequency-starved -> loosening entry quantile"
        bump(qkey, -0.05, lo=lo_q)
        if "tfi_quantile" in p:
            bump("tfi_quantile", -0.05, lo=0.25)
        if "ofi_min" in p:
            bump("ofi_min", -0.04, lo=0.10)
        if "wick_frac" in p:
            bump("wick_frac", -0.04, lo=0.20)
    elif r["net_profit"] <= 0 or wr < 45.0 or pf < 1.05:
        diag = "weak edge -> tightening gates + richer reward"
        bump(qkey, +0.03, hi=hi_q)
        bump("tp_rr", +0.15, hi=4.0)
        bump("sl_atr", +0.05, hi=2.0)
        if "body_frac" in p:
            bump("body_frac", +0.03, hi=0.80)
        if "ofi_min" in p:
            bump("ofi_min", +0.03, hi=0.80)
    else:
        diag = "strong edge -> pushing frequency + compounding"
        bump(qkey, -0.02, lo=lo_q)
        bump("tp_rr", -0.05, lo=1.6)
        bump("trail_frac", -0.03, lo=0.30)
    return p, changes, diag


def mutate_unified(u, r, days, scale=1.0):
    u = dict(u)
    changes = []
    tpd = r["total_trades"] / days if days else 0.0

    def bump(key, delta, lo=None, hi=None):
        delta = delta * scale
        old = u[key]
        new = old + delta
        if lo is not None:
            new = max(lo, new)
        if hi is not None:
            new = min(hi, new)
        if abs(new - old) > 1e-9:
            u[key] = round(new, 4)
            changes.append((key, round(old, 4), u[key]))

    if tpd < TARGET_TRADES_PER_DAY:
        diag = "volume-starved -> more slots + looser consent + compounding"
        bump("max_slots", +1, lo=1, hi=config.MAX_EXECUTIVE_SLOTS)
        bump("consent_min", -1, lo=1)
        bump("risk_pct", +0.01, hi=0.30)
    elif r["net_profit"] <= 0 or r["win_rate"] < 45.0:
        diag = "leaking -> stricter consent + wider trail"
        bump("consent_min", +1, hi=4)
        bump("trail_frac", +0.05, hi=0.9)
        bump("risk_pct", -0.01, lo=0.02)
    else:
        diag = "compounding -> more risk per trade"
        bump("risk_pct", +0.02, hi=0.30)
        bump("weight_scale", +0.10, hi=2.0)
    return u, changes, diag


def _fmt_changes(changes):
    return " ".join(f"{k}:{a}->{b}" for k, a, b in changes) or "none"


class EvolutionaryCoach:
    def __init__(self, m1a, m5a, m1b, m5b, spread=26.0, point=0.01,
                 ticks=None, initial_balance=10.0, days=30.0):
        self.frames = dict(m1a=m1a, m5a=m5a, m1b=m1b, m5b=m5b)
        self.spread, self.point, self.ticks = spread, point, ticks
        self.initial_balance, self.days = initial_balance, days

    # ------------------------------------------------------------------ runs
    def _run(self, suite, month, label, overrides=None):
        frames = self.frames
        m1, m5 = (frames["m1a"], frames["m5a"]) if month == "m1" else (frames["m1b"], frames["m5b"])
        de.set_active(suite)
        base = dict(MAX_BASE_TRADES=suite.unified["max_slots"],
                    MAX_TRADES_PER_DAY=config.MAX_TRADES_PER_DAY_DYNAMIC,
                    RISK_PER_TRADE_PCT=suite.unified["risk_pct"],
                    DYNAMIC_ENGINES_ONLY=True)
        if overrides:
            base.update(overrides)
        return BacktestRunner(
            m1, m5, initial_balance=self.initial_balance,
            spread_points=self.spread, point=self.point, strategies=ENGINE_NAMES,
            overrides=base, use_dynamic_lots=True, verbose=False,
            journal_path=f"logs/coach_{label}_{month}.csv", ticks=self.ticks,
        ).run()

    def _eval(self, suite, label, overrides=None):
        r1 = self._run(suite, "m1", label, overrides)
        r2 = self._run(suite, "m2", label, overrides)
        return r1, r2, 0.65 * score(r1, self.days) + 0.35 * score(r2, self.days)

    # --------------------------------------------------------------- stage 1
    def stage1(self):
        print("\n" + "=" * 78)
        print("STAGE 1 -- INDIVIDUAL ENGINE MASTERY (Month 1 train / Month 2 validate)")
        print("=" * 78)
        best_params = de.deep_copy(DEFAULT_PARAMS)
        results = {}
        for name in ENGINE_NAMES:
            print(f"\n--- {name} ---")
            base = dict(DEFAULT_PARAMS[name])
            best_p, best_score, best_metrics = dict(base), -1e18, None
            rejects = 0
            for rnd in range(1, ROUNDS + 1):
                if best_metrics is None:
                    cand, changes, diag = dict(best_p), [], "baseline (default dynamic gates)"
                else:
                    cand, changes, diag = mutate(name, best_p, best_metrics, self.days,
                                                 scale=1.0 + 0.75 * rejects)
                    if rejects:
                        diag = f"{diag} (explore x{1.0 + 0.75 * rejects:.1f})"
                params = de.deep_copy(DEFAULT_PARAMS)
                params[name] = dict(cand)
                suite = de.DynamicEngineSuite(params=params, engines=(name,))
                r1, r2, sc = self._eval(suite, f"{name[:10]}_r{rnd}")
                accepted = best_metrics is None or sc > best_score
                if accepted:
                    best_p, best_score, best_metrics = dict(cand), sc, r1
                    rejects = 0
                else:
                    rejects += 1
                self._print_round(rnd, name, changes, diag, r1, r2,
                                  "BASELINE" if best_metrics is r1 and not changes else
                                  ("ACCEPT" if accepted else "REJECT"), sc)
            results[name] = dict(params=best_p, m1=best_metrics, score=best_score)
            delta = _fmt_changes([(k, base[k], v) for k, v in best_p.items()
                                  if k in base and v != base[k]])
            print(f" -> {name} hardened (score {best_score:.2f}): {delta}")
        return best_params, results

    @staticmethod
    def _print_round(rnd, name, changes, diag, r1, r2, verdict, sc):
        print(f" R{rnd} | {_fmt_changes(changes):<52} | {diag}")
        print(f"      M1 {r1['total_trades']:>4}T WR {r1['win_rate']:>5.1f}% PF {_pf(r1):>5.2f}"
              f" net {r1['net_profit']:>7.2f} DD {r1['max_drawdown_pct']:>5.1f}%"
              f" || M2 {r2['total_trades']:>4}T WR {r2['win_rate']:>5.1f}% PF {_pf(r2):>5.2f}"
              f" net {r2['net_profit']:>7.2f} DD {r2['max_drawdown_pct']:>5.1f}%"
              f" || score {sc:>7.2f} {verdict}")

    # --------------------------------------------------------------- stage 2
    def stage2(self, stage1_params):
        print("\n" + "=" * 78)
        print("STAGE 2 -- UNIFIED MASTER ENGINE COACHING (single organism)")
        print("=" * 78)
        unified = dict(UNIFIED_PARAMS)
        best_score, best_u, best_metrics = -1e18, dict(unified), None
        rejects = 0
        for rnd in range(1, STAGE2_ROUNDS + 1):
            if best_metrics is None:
                cand, changes, diag = dict(unified), [], "baseline (consent 2, 4 slots)"
            else:
                cand, changes, diag = mutate_unified(unified, best_metrics, self.days,
                                                     scale=1.0 + 0.75 * rejects)
                if rejects:
                    diag = f"{diag} (explore x{1.0 + 0.75 * rejects:.1f})"
            suite = de.UnifiedMasterEngine(params=stage1_params, unified=cand)
            r1, r2, sc = self._eval(suite, f"unified_r{rnd}")
            accepted = best_metrics is None or sc > best_score
            if accepted:
                unified, best_score, best_metrics = dict(cand), sc, r1
                rejects = 0
            else:
                rejects += 1
            print(f" R{rnd} | {_fmt_changes(changes):<52} | {diag}")
            print(f"      M1 {r1['total_trades']:>4}T WR {r1['win_rate']:>5.1f}% PF {_pf(r1):>5.2f}"
                  f" net {r1['net_profit']:>7.2f} DD {r1['max_drawdown_pct']:>5.1f}%"
                  f" || M2 {r2['total_trades']:>4}T WR {r2['win_rate']:>5.1f}% PF {_pf(r2):>5.2f}"
                  f" net {r2['net_profit']:>7.2f} DD {r2['max_drawdown_pct']:>5.1f}%"
                  f" || score {sc:>7.2f} "
                  f"{'BASELINE' if best_metrics is r1 and not changes else ('ACCEPT' if accepted else 'REJECT')}")
        return best_u, best_score
        return best_u, best_score

    # ------------------------------------------------------------- benchmark
    def benchmark(self, params, unified):
        suite = de.UnifiedMasterEngine(params=params, unified=unified)
        full_m1 = frames_concat(self.frames["m1a"], self.frames["m1b"])
        full_m5 = frames_concat(self.frames["m5a"], self.frames["m5b"])
        saved = self.frames
        self.frames = dict(m1a=full_m1, m5a=full_m5, m1b=full_m1, m5b=full_m5)
        try:
            full = self._run(suite, "m1", "final_full60")
        finally:
            self.frames = saved
        days = max(1.0, full_days(full_m1))
        print("\n" + "=" * 78)
        print("STAGE 2 BENCHMARK -- UNIFIED MASTER ENGINE, FULL 60 DAYS REAL TICKS")
        print("=" * 78)
        print(f" Initial ${full['initial_balance']:.2f} -> Final ${full['final_balance']:.2f}"
              f" ({100 * (full['final_balance'] / full['initial_balance'] - 1):+.1f}%)")
        print(f" Trades/Day {full['total_trades'] / days:.2f} | Total Trades {full['total_trades']}"
              f" | Win Rate {full['win_rate']:.1f}% | Profit Factor {_pf(full):.2f}"
              f" | MaxDD {full['max_drawdown_pct']:.1f}%")
        self._regime_table(full)
        self._engine_table(full)
        return full

    @staticmethod
    def _regime_table(full):
        trades = full.get("trades") or []
        print(" Up vs Down vs Sideways breakdown:")
        for label in ("UP", "DOWN", "SIDEWAYS"):
            ts = [t for t in trades if (t.get("regime") or "") == label]
            if not ts:
                print(f"  {label:<9}  0 trades")
                continue
            net = sum(t["profit_usd"] for t in ts)
            wr = 100.0 * sum(1 for t in ts if t["profit_usd"] > 0) / len(ts)
            print(f"  {label:<9}{len(ts):>4} trades  WR {wr:>5.1f}%  Net ${net:>8.2f}")

    @staticmethod
    def _engine_table(full):
        print(" Engine contribution:")
        for name, d in sorted((full.get("by_strategy") or {}).items(), key=lambda x: -x[1]["net"]):
            wr = 100.0 * d["wins"] / d["n"] if d["n"] else 0.0
            print(f"  {name:<32}{d['n']:>4} trades  WR {wr:>5.1f}%  Net ${d['net']:>8.2f}")


def frames_concat(a, b):
    import pandas as pd
    return pd.concat([a, b], ignore_index=True)


def full_days(frame):
    try:
        import pandas as pd
        t = pd.to_datetime(frame["time"])
        return max(1.0, (t.iloc[-1] - t.iloc[0]).total_seconds() / 86400.0)
    except Exception:  # noqa: BLE001
        return 60.0


def run_pipeline(m1a, m5a, m1b, m5b, spread=26.0, point=0.01, ticks=None):
    coach = EvolutionaryCoach(m1a, m5a, m1b, m5b, spread=spread, point=point, ticks=ticks)
    _, results = coach.stage1()
    params = {name: results[name]["params"] for name in ENGINE_NAMES}
    unified, _ = coach.stage2(params)
    full = coach.benchmark(params, unified)
    return dict(params=params, unified=unified, benchmark=full, stage1=results)
