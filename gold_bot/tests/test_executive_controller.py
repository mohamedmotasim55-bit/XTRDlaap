import unittest

import pandas as pd

import config
import executive_controller as ec
import tick_engine as te


class TestExecutiveController(unittest.TestCase):
    def test_base_mode_when_flow_is_weak(self):
        c = ec.ExecutiveController()
        st = c.update(pulse=1.20, spread_points=26.0, equity=10.0)
        self.assertEqual(st["mode"], "BASE")
        self.assertEqual(st["max_slots"], config.MAX_BASE_TRADES)

    def test_high_flow_unlocks_five_slots_without_history(self):
        c = ec.ExecutiveController()
        st = c.update(pulse=1.80, spread_points=26.0, equity=10.0)
        self.assertEqual(st["mode"], "HIGH_FLOW")
        self.assertEqual(st["max_slots"], config.MAX_EXECUTIVE_SLOTS)
        self.assertEqual(st["cooldown_bars"], 1)
        self.assertTrue(st["shield"])

    def test_wide_spread_blocks_high_flow(self):
        c = ec.ExecutiveController()
        st = c.update(pulse=1.80, spread_points=40.0, equity=30.0)
        self.assertEqual(st["mode"], "BASE")
        self.assertFalse(st["shield"])


class TestRealTickFeatures(unittest.TestCase):
    def _bars(self, n=5):
        t0 = pd.Timestamp("2026-09-01 10:00")
        rows = [dict(time=t0 + pd.Timedelta(minutes=i), open=2000, high=2001,
                     low=1999, close=2000) for i in range(n)]
        return pd.DataFrame(rows)

    def test_features_use_real_ticks_and_report_spread(self):
        bars = self._bars()
        t0_ms = int(pd.Timestamp("2026-09-01 10:00").timestamp() * 1000)
        ticks = pd.DataFrame(dict(
            time_msc=[t0_ms + i * 250 for i in range(200)],
            bid=[2000.0 + i * 0.0005 for i in range(200)],
            ask=[2000.26 + i * 0.0005 for i in range(200)],
        ))
        dirs, audit = te.build_bar_tick_features(bars, ticks, point=0.01)
        self.assertEqual(audit["total_ticks"], 200)
        self.assertFalse(audit["synthetic"])
        self.assertAlmostEqual(audit["spread_pts_p50"], 26.0, delta=1.0)
        self.assertLessEqual(audit["median_interval_ms"], 300)
        self.assertEqual(len(dirs), len(bars))
        self.assertIn("bars_with_burst", audit)

    def test_timezone_offset_and_burst_direction(self):
        import numpy as np
        t0 = 1_700_000_000_000
        msc = t0 + np.arange(6000) * 100
        mid = 2000 + np.cumsum(np.random.default_rng(2).normal(0, 0.004, 6000))
        mid[3000:3040] = mid[3000] + np.arange(40) * 0.008
        ticks = pd.DataFrame(dict(time_msc=msc, bid=mid - 0.13, ask=mid + 0.13))
        start = pd.Timestamp(t0, unit="ms", tz="UTC").tz_localize(None) + pd.Timedelta(hours=3)
        bars = pd.DataFrame([dict(time=start + pd.Timedelta(minutes=i), open=2000,
                                  high=2001, low=1999, close=2000) for i in range(12)])
        dirs, audit = te.build_bar_tick_features(bars, ticks, point=0.01)
        self.assertAlmostEqual(audit["offset_minutes"], 180.0, delta=15)
        self.assertGreaterEqual(audit["bar_coverage_pct"], 50.0)
        self.assertGreaterEqual(audit["bars_with_burst"], 1)
        self.assertTrue(any(d in ("BUY", "SELL") for d in dirs))

    def test_no_ticks_means_no_signal(self):
        bars = self._bars()
        dirs, audit = te.build_bar_tick_features(bars, None, point=0.01)
        self.assertEqual(audit["total_ticks"], 0)
        self.assertEqual(dirs, [None] * len(bars))
