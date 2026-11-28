import os, sys, unittest

import numpy as np
import pandas as pd

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import config
import kinematic_hft as kin

POINT = 0.01


def make_ticks(deltas_points, dt_ms=50, spread_pts=26.0, start_mid=2000.0):
    """Build a tick frame from per-tick mid deltas expressed in points."""
    deltas = np.asarray(deltas_points, dtype=float)
    n = len(deltas)
    steps = np.cumsum(deltas)
    mid = start_mid + steps * POINT
    half = spread_pts * POINT / 2.0
    msc = 1_700_000_000_000 + np.arange(n) * dt_ms
    return pd.DataFrame(dict(time_msc=msc, bid=mid - half, ask=mid + half))


class TestIgnition(unittest.TestCase):
    def test_fast_impulse_ignites(self):
        # 9 flat ticks then 8 strong up changes inside 8*50 = 400 ms
        ticks = make_ticks([0] * 10 + [2.0] * 9, dt_ms=50)
        bid, ask, msc, mid = kin.prepare_ticks(ticks)
        idx, direction, velocity, eff = kin.find_ignitions(bid, ask, msc, mid, POINT)
        self.assertGreaterEqual(len(idx), 1)
        self.assertEqual(int(direction[0]), 1)
        self.assertGreaterEqual(float(velocity[0]), 26.0)
        self.assertGreaterEqual(float(eff[0]), 0.85)

    def test_slow_drift_does_not_ignite(self):
        # same displacement but 8 changes spread over 8*300 ms = 2400 ms
        ticks = make_ticks([0] * 10 + [2.0] * 9, dt_ms=300)
        bid, ask, msc, mid = kin.prepare_ticks(ticks)
        idx, _, _, _ = kin.find_ignitions(bid, ask, msc, mid, POINT)
        self.assertEqual(len(idx), 0)

    def test_wide_spread_blocks_ignition(self):
        ticks = make_ticks([0] * 10 + [2.0] * 9, dt_ms=50, spread_pts=40.0)
        bid, ask, msc, mid = kin.prepare_ticks(ticks)
        idx, _, _, _ = kin.find_ignitions(bid, ask, msc, mid, POINT)
        self.assertEqual(len(idx), 0)

    def test_choppy_path_fails_efficiency(self):
        deltas = [0] * 10 + [6.0, -5.0, 6.0, -5.0, 6.0, -5.0, 6.0, -5.0, 6.0]
        ticks = make_ticks(deltas, dt_ms=50)
        bid, ask, msc, mid = kin.prepare_ticks(ticks)
        idx, _, _, _ = kin.find_ignitions(bid, ask, msc, mid, POINT)
        self.assertEqual(len(idx), 0)


class TestKinematicExits(unittest.TestCase):
    def _sim(self, deltas, dt_ms=50, warm=10):
        ticks = make_ticks([0] * warm + deltas, dt_ms=dt_ms)
        bid, ask, msc, mid = kin.prepare_ticks(ticks)
        idx, direction, velocity, eff = kin.find_ignitions(bid, ask, msc, mid, POINT)
        self.assertGreaterEqual(len(idx), 1)
        return kin.simulate_trades(bid, ask, msc, POINT, idx[:1], direction[:1], velocity[:1])

    def test_deceleration_bank(self):
        # impulse to +40 pts then dead flat (velocity collapses, 2 counter ticks)
        deltas = [2.0] * 9 + [6.0] * 12 + [0.2, -0.2] * 40
        trades = self._sim(deltas)
        self.assertEqual(trades[-1]["exit_reason"], kin.DECEL_EXIT)
        self.assertGreaterEqual(trades[-1]["profit_points"], 30.0)

    def test_trailing_tick_lock(self):
        # run to +70 then give back 12 pts -> trail fires above the +6 lock
        deltas = [2.0] * 9 + [8.0] * 10 + [-4.0] * 12
        trades = self._sim(deltas)
        self.assertIn(trades[-1]["exit_reason"], (kin.TRAIL_EXIT, kin.DECEL_EXIT))
        self.assertGreater(trades[-1]["profit_points"], 0.0)

    def test_micro_stop(self):
        deltas = [2.0] * 9 + [-4.0] * 40
        trades = self._sim(deltas)
        self.assertEqual(trades[-1]["exit_reason"], kin.SL_EXIT)
        self.assertLessEqual(trades[-1]["profit_points"], -40.0)

    def test_time_stop(self):
        # tiny follow-through then a long stall inside the +30 lock window
        deltas = [2.0] * 9 + [1.5] * 30 + [0.2, -0.2] * 1200
        ticks = make_ticks([0] * 10 + deltas, dt_ms=40)
        bid, ask, msc, mid = kin.prepare_ticks(ticks)
        idx, direction, velocity, eff = kin.find_ignitions(bid, ask, msc, mid, POINT)
        trades = kin.simulate_trades(bid, ask, msc, POINT, idx[:1], direction[:1], velocity[:1])
        self.assertEqual(trades[-1]["exit_reason"], kin.TIME_EXIT)
        self.assertLessEqual(trades[-1]["duration_s"], 60.0)

    def test_shorts_are_mirrored(self):
        deltas = [-2.0] * 9 + [-6.0] * 12 + [0.2, -0.2] * 40
        trades = self._sim(deltas)
        self.assertEqual(trades[-1]["direction"], "SELL")
        self.assertGreater(trades[-1]["profit_points"], 0.0)


class TestStats(unittest.TestCase):
    def test_stats_aggregation(self):
        trades = [dict(profit_usd=1.0, duration_s=5.0, exit_reason=kin.DECEL_EXIT),
                  dict(profit_usd=-0.5, duration_s=15.0, exit_reason=kin.SL_EXIT),
                  dict(profit_usd=0.5, duration_s=10.0, exit_reason=kin.TRAIL_EXIT)]
        s = kin.stats(trades)
        self.assertEqual(s["n"], 3)
        self.assertAlmostEqual(s["wr"], 66.7, places=1)
        self.assertAlmostEqual(s["net_usd"], 1.0, places=2)
        self.assertAlmostEqual(s["median_duration_s"], 10.0, places=2)
        self.assertEqual(s["exits"][kin.DECEL_EXIT], 1)

    def test_empty_stats(self):
        s = kin.stats([])
        self.assertEqual(s["n"], 0)
        self.assertEqual(s["net_usd"], 0.0)


if __name__ == "__main__":
    unittest.main()
