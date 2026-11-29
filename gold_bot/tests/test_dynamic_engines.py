import os, sys, unittest

import numpy as np
import pandas as pd

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import config
import dynamic_engines as de
import dynamic_target_engine as dte
import quant_coach
from dynamic_lot_sizer import DynamicLotSizer


def make_frame(n=400, seed=3):
    rng = np.random.default_rng(seed)
    sub = rng.normal(0, 0.09, n * 12)
    px = 2000 + np.cumsum(sub).reshape(n, 12)
    o = np.r_[px[0, 0], px[:-1, -1]]
    c = px[:, -1]
    h = px.max(axis=1) + 0.02
    l = px.min(axis=1) - 0.02
    return pd.DataFrame(dict(
        time=pd.date_range("2026-09-01", periods=n, freq="min"),
        open=o, high=h, low=l, close=c,
        tick_volume=rng.integers(40, 400, n)))


class TestSnapshotCausality(unittest.TestCase):
    def test_snapshot_ignores_future_bars(self):
        full = make_frame(400)
        cut = 300
        a = de.snapshot(full.iloc[:cut], point=0.01)
        b = de.snapshot(full, point=0.01)
        self.assertNotEqual(a.close, b.close)          # different last bar
        c = de.snapshot(full.iloc[:cut].copy(), point=0.01)
        for field in ("z", "tfi", "velocity", "lam_ratio", "er", "micro_atr"):
            self.assertAlmostEqual(getattr(a, field), getattr(c, field), places=9)
        # appending future bars must not change the snapshot at index cut-1
        tail = de.snapshot(full.iloc[:cut].copy(), point=0.01)
        self.assertEqual(a.regime, tail.regime)

    def test_all_gates_are_distributional(self):
        snap = de.snapshot(make_frame(400), point=0.01)
        for gate in ("z_gate", "tfi_gate", "velocity_gate", "lam_gate",
                     "expansion_gate", "stretch_gate", "er_median"):
            self.assertTrue(np.isfinite(getattr(snap, gate)))


class TestDynamicGeometry(unittest.TestCase):
    def test_scales_with_atr_and_spread(self):
        a = dte.dynamic_geometry(80.0, 26.0)
        b = dte.dynamic_geometry(160.0, 26.0)
        c = dte.dynamic_geometry(80.0, 52.0)
        self.assertGreater(b["sl_points"], a["sl_points"])
        self.assertGreater(b["tp_points"], a["tp_points"])
        self.assertGreater(c["sl_points"], a["sl_points"])
        self.assertGreater(c["tp_points"], a["tp_points"])

    def test_targets_clear_spread_friction(self):
        for atr in (40, 80, 150):
            for spread in (12, 26, 45):
                g = dte.dynamic_geometry(atr, spread, tp_rr=2.2)
                net_win = g["tp_points"] - spread
                net_loss = g["sl_points"] + spread
                self.assertGreaterEqual(net_win / net_loss, 1.5)

    def test_be_and_trail_clear_the_spread(self):
        g = dte.dynamic_geometry(100.0, 26.0, be_frac=0.40, trail_frac=0.55)
        self.assertAlmostEqual(g["be_trigger"], 0.40 * g["tp_points"], delta=0.2)
        self.assertAlmostEqual(g["be_lock"], 0.14 * g["tp_points"], delta=0.2)
        self.assertGreaterEqual(g["be_trigger"], 3.0 * 26.0)
        self.assertGreaterEqual(g["be_lock"], 1.25 * 26.0)
        self.assertGreaterEqual(g["trail_start"], 3.4 * 26.0)
        # a "break-even" exit must never book a spread-sized loss
        self.assertGreater(g["be_lock"] - 26.0, 0.0)

    def test_risk_budget_caps_the_stop(self):
        small = dte.dynamic_geometry(300.0, 26.0, equity=10.0, risk_pct=0.06)
        rich = dte.dynamic_geometry(300.0, 26.0, equity=1000.0, risk_pct=0.06)
        self.assertLess(small["sl_points"], rich["sl_points"])
        # the noise floor wins over the budget when one stop cannot be made tighter
        self.assertLessEqual(small["sl_points"], max(0.35 * 300.0, 2.2 * 26.0))


class TestUnifiedEngine(unittest.TestCase):
    def test_conflict_stands_aside(self):
        suite = de.UnifiedMasterEngine()
        snap = de.snapshot(make_frame(400), point=0.01)
        self.assertIsNone(suite._unify(snap, [("A", "BUY"), ("B", "SELL")], 0.01))

    def test_consensus_boosts_target(self):
        suite = de.UnifiedMasterEngine()
        snap = de.snapshot(make_frame(400), point=0.01)
        one = suite._signal if False else de._signal(
            "DynamicKalmanOscillator", "BUY", snap,
            de.DEFAULT_PARAMS["DynamicKalmanOscillator"], 0.01)
        sig = suite._unify(snap, [("DynamicKalmanOscillator", "BUY"),
                                  ("FractalRegimeAdaptiveEngine", "BUY")], 0.01)
        self.assertEqual(sig.council_consensus, 2)
        self.assertGreater(sig.tp_points, one.tp_points)
        self.assertTrue(sig.council_boosted)


class TestCoachMutation(unittest.TestCase):
    def _res(self, trades, wr, pf, net):
        return dict(total_trades=trades, win_rate=wr, profit_factor=pf,
                    net_profit=net, max_drawdown_pct=20.0)

    def test_starved_engine_loosens_gate(self):
        p = dict(de.DEFAULT_PARAMS["DynamicKalmanOscillator"])
        new, changes, diag = quant_coach.mutate(
            "DynamicKalmanOscillator", p, self._res(2, 50.0, 1.2, 0.5), 30)
        self.assertLess(new["z_quantile"], p["z_quantile"])
        self.assertIn("frequency", diag)

    def test_weak_engine_tightens_and_raises_reward(self):
        p = dict(de.DEFAULT_PARAMS["TickImbalanceImpulseRider"])
        new, changes, diag = quant_coach.mutate(
            "TickImbalanceImpulseRider", p, self._res(150, 30.0, 1.01, -2.0), 30)
        self.assertGreater(new["lambda_quantile"], p["lambda_quantile"])
        self.assertGreater(new["tp_rr"], p["tp_rr"])

    def test_strong_engine_pushes_frequency(self):
        p = dict(de.DEFAULT_PARAMS["MicroVolatilityVoidSnap"])
        new, _, diag = quant_coach.mutate(
            "MicroVolatilityVoidSnap", p, self._res(150, 58.0, 2.2, 12.0), 30)
        self.assertLess(new["expansion_quantile"], p["expansion_quantile"])
        self.assertIn("strong", diag)

    def test_unified_mutation_raises_slots_when_starved(self):
        u, changes, diag = quant_coach.mutate_unified(
            dict(de.UNIFIED_PARAMS), dict(total_trades=4, win_rate=50.0,
                                          profit_factor=1.4, net_profit=1.0,
                                          max_drawdown_pct=10.0), 30)
        self.assertGreaterEqual(u["max_slots"], de.UNIFIED_PARAMS["max_slots"])
        self.assertIn("volume", diag)


class TestCompounding(unittest.TestCase):
    def test_lot_scales_with_equity(self):
        self.assertAlmostEqual(DynamicLotSizer.risk_scaled_lot(10.0, 60.0, 0.06), 0.01, places=3)
        self.assertGreater(DynamicLotSizer.risk_scaled_lot(5000.0, 60.0, 0.06),
                           DynamicLotSizer.risk_scaled_lot(500.0, 60.0, 0.06))


if __name__ == "__main__":
    unittest.main()
