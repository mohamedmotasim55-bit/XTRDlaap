import os, sys, unittest

import numpy as np
import pandas as pd

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import config
import kalman_engine as ke


class Ctx:
    def __init__(self, atr_points=120.0, m15_adx=22.0, pulse=1.60,
                 wick_high=0.60, wick_low=0.60, rng=1.25):
        self.atr_points = atr_points
        self.m15_adx = m15_adx
        self.pulse = pulse
        self.wick_high = wick_high
        self.wick_low = wick_low
        self.range = rng
        self.point = 0.01
        self.m5_slope = None
        self.m15_close = None
        self.m15_ema50 = None


def frame(closes):
    closes = np.asarray(closes, dtype="float64")
    return pd.DataFrame(dict(open=closes, close=closes, high=closes + 0.05,
                             low=closes - 0.05, time=pd.date_range("2026-01-05", periods=len(closes), freq="min")))


class TestKalman(unittest.TestCase):
    def test_filter_tracks_trend_with_lag_free_estimate(self):
        prices = 2000 + np.linspace(0, 5, 200)
        mean, std, z = ke.kalman_series(prices)
        self.assertLess(abs(mean[-1] - prices[-1]), 0.5)
        self.assertTrue(np.isfinite(std[-1]))
        self.assertLess(abs(z[-1]), config.KALMAN_ENTRY_Z)

    def test_stretch_produces_high_zscore(self):
        prices = np.r_[2000 + np.zeros(80), 2000 + np.linspace(0, 2.0, 30)]
        z = ke.innovation_z(prices)
        self.assertGreaterEqual(z[-1], config.KALMAN_ENTRY_Z)
        self.assertLess(abs(ke.innovation_z(np.full(120, 2000.0))[-1]), 1e-9)

    def test_tfi_fast_window_flip(self):
        opens = np.ones(20)
        closes = np.ones(20)
        closes[:16] = 2.0
        closes[16:] = 0.5  # four down bars at the end -> fast flow flipped short
        fast = ke.tfi_series(opens, closes, config.KALMAN_TFI_FAST)
        self.assertLessEqual(fast[-1], -config.KALMAN_TFI_FLIP)

    def test_tfi_bounds(self):
        opens = np.array([1.0] * 10 + [2.0] * 2)
        closes = np.array([2.0] * 10 + [1.0] * 2)
        self.assertAlmostEqual(ke.tick_flow_imbalance(opens, closes, 12), 0.667, 2)
        self.assertEqual(ke.tick_flow_imbalance(np.ones(12), np.ones(12) + 1, 12), 1.0)
        self.assertEqual(ke.tick_flow_imbalance(np.ones(12) + 1, np.ones(12), 12), -1.0)

    def test_evaluate_requires_flip_toward_mean(self):
        # price stretched far ABOVE the kalman mean, but TFI still buying -> no trade
        closes = np.r_[2000 + np.zeros(80), 2000 + np.linspace(0, 2.0, 40)]
        df = frame(closes)
        df.loc[df.index[-1], "open"] = df["close"].iloc[-1] - 0.2  # bullish micro bar
        df.loc[df.index[-2], "open"] = df["close"].iloc[-2] - 0.2
        self.assertIsNone(ke.evaluate(df, Ctx()))

    def test_evaluate_fires_on_reversion_flip(self):
        closes = np.r_[2000 + np.zeros(80), 2000 + np.linspace(0, 2.0, 30)]
        df = frame(closes)
        # last two bars close down while price is stretched high -> TFI flips negative
        for k in (-3, -2, -1):
            df.loc[df.index[k], "open"] = closes[k] + 0.60
            df.loc[df.index[k], "high"] = closes[k] + 1.20
        res = ke.evaluate(df, Ctx())
        self.assertIsNotNone(res)
        self.assertEqual(res["direction"], "SELL")
        self.assertGreaterEqual(res["zscore"], config.KALMAN_ENTRY_Z)

    def test_atr_and_adx_gates(self):
        closes = np.r_[2000 + np.zeros(80), 2000 + np.linspace(0, 2.0, 30)]
        df = frame(closes)
        df.loc[df.index[-1], "open"] = closes[-1] + 0.60
        df.loc[df.index[-2], "open"] = closes[-2] + 0.60
        df.loc[df.index[-1], "high"] = closes[-1] + 1.20
        df.loc[df.index[-2], "high"] = closes[-2] + 1.20
        self.assertIsNone(ke.evaluate(df, Ctx(atr_points=50.0)))
        self.assertIsNone(ke.evaluate(df, Ctx(m15_adx=40.0)))
        self.assertIsNone(ke.evaluate(df, Ctx(pulse=1.0)))


if __name__ == "__main__":
    unittest.main()
