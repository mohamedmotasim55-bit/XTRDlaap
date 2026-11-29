import os, sys, unittest

import numpy as np
import pandas as pd

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import harvester_backtest as hb

POINT = 0.01
SPREAD = 0.26


def ticks_from(path, step_ms=100, start_ms=0):
    path = np.asarray(path, dtype="float64")
    ms = (start_ms + np.arange(len(path)) * step_ms).astype("int64")
    return pd.DataFrame(dict(bid=path, ask=path + SPREAD, time_msc=ms))


class TestHarvesterReplay(unittest.TestCase):
    def test_impulse_entry_and_stop_loss(self):
        # flat, then a 120-point surge in <1 s, then a collapse through the stop
        flat = [2000.0] * 200
        surge = list(np.linspace(2000.0, 2001.2, 10))
        collapse = list(np.linspace(2001.2, 1998.6, 10))
        r = hb.simulate(ticks_from(flat + surge + collapse), max_ticks=10 ** 6)
        self.assertEqual(r["total_trades"], 1)
        t = r["trades"][0]
        self.assertEqual(t["side"], "BUY")
        self.assertIn(t["reason"], ("SL", "TRAIL"))
        self.assertLess(t["points"], 0)

    def test_downside_impulse_goes_short(self):
        flat = [2000.0] * 200
        drop = list(np.linspace(2000.0, 1998.8, 10))
        bounce = list(np.linspace(1998.8, 2000.4, 10))
        r = hb.simulate(ticks_from(flat + drop + bounce), max_ticks=10 ** 6)
        self.assertEqual(r["total_trades"], 1)
        self.assertEqual(r["trades"][0]["side"], "SELL")

    def test_cooldown_blocks_immediate_reentry(self):
        flat = [2000.0] * 200
        surge = list(np.linspace(2000.0, 2001.2, 10))
        back = list(np.linspace(2001.2, 1999.0, 10))
        surge2 = list(np.linspace(1999.0, 2000.3, 5))   # re-impulse < 15 s later
        r = hb.simulate(ticks_from(flat + surge + back + surge2), max_ticks=10 ** 6)
        self.assertLessEqual(r["total_trades"], 2)

    def test_wide_spread_blocks_entries(self):
        flat = [2000.0] * 200
        surge = list(np.linspace(2000.0, 2001.2, 10))
        df = ticks_from(flat + surge)
        df["ask"] = df["bid"] + 250 * POINT           # 250 pts > 220 ceiling
        r = hb.simulate(df, max_ticks=10 ** 6)
        self.assertEqual(r["total_trades"], 0)

    def test_below_impulse_never_trades(self):
        flat = [2000.0] * 200
        tiny = list(np.linspace(2000.0, 2000.5, 10))  # 50 pts < 80
        r = hb.simulate(ticks_from(flat + tiny), max_ticks=10 ** 6)
        self.assertEqual(r["total_trades"], 0)

    def test_trailing_locks_profit(self):
        flat = [2000.0] * 200
        surge = list(np.linspace(2000.0, 2001.2, 10))     # entry ~2001.2
        run = list(np.linspace(2001.2, 2005.0, 60))       # +380 pts
        fade = list(np.linspace(2005.0, 2003.0, 60))      # trails out
        r = hb.simulate(ticks_from(flat + surge + run + fade), max_ticks=10 ** 6)
        self.assertEqual(r["total_trades"], 1)
        t = r["trades"][0]
        self.assertEqual(t["reason"], "TRAIL")
        self.assertGreater(t["points"], 0)
        self.assertGreater(t["mfe"], t["points"])        # gave some back, but banked


if __name__ == "__main__":
    unittest.main()
