import os, sys, unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import config
import dynamic_target_engine as dte
from trading_council import TradingCouncil


def cand(name, direction, conf):
    return dict(strategy=name, direction=direction, confidence=conf,
                entry=2000.0, entry_type="MARKET", limit_price=0.0)


class TestCouncil(unittest.TestCase):
    def test_single_engine_standard_mode(self):
        d = TradingCouncil().decide([cand("Kalman_TickFlow_Oscillator", "BUY", 0.78)])
        self.assertFalse(d["vetoed"])
        self.assertEqual(d["consensus"], 1)
        self.assertFalse(d["boosted"])
        self.assertEqual(d["winner"]["strategy"], "Kalman_TickFlow_Oscillator")

    def test_mutual_veto_blocks_opposing_setups(self):
        d = TradingCouncil().decide([
            cand("Kalman_TickFlow_Oscillator", "BUY", 0.78),
            cand("MicroSwing_ExhaustionFade", "SELL", 0.76)])
        self.assertTrue(d["vetoed"])
        self.assertIsNone(d["winner"])

    def test_weak_opposition_does_not_veto(self):
        d = TradingCouncil().decide([
            cand("Kalman_TickFlow_Oscillator", "BUY", 0.78),
            cand("Micro_Sweep_FVG_Retest", "SELL", 0.40)])
        self.assertFalse(d["vetoed"])
        self.assertEqual(d["winner"]["direction"], "BUY")

    def test_two_engine_consensus_boosts_target(self):
        c = TradingCouncil()
        d = c.decide([cand("Kalman_TickFlow_Oscillator", "BUY", 0.78),
                      cand("MicroSwing_ExhaustionFade", "BUY", 0.76)])
        self.assertEqual(d["consensus"], 2)
        self.assertTrue(d["boosted"])
        base = dte.micro_targets("Kalman_TickFlow_Oscillator", 1.9, 90.0)
        boosted = dte.micro_targets("Kalman_TickFlow_Oscillator", 1.9, 90.0,
                                    boost=c.tp_boost, consensus=2)
        self.assertGreater(boosted["tp_points"], base["tp_points"])
        self.assertLessEqual(boosted["tp_points"],
                             base["tp_points"] * (1 + c.tp_boost) + 1.0)

    def test_micro_geometry_ranges(self):
        for engine, sl in (
                ("Kalman_TickFlow_Oscillator", 58.0),
                ("MicroSwing_ExhaustionFade", 60.0),
                ("Micro_Sweep_TrendContinuation", 60.0)):
            for pulse in (1.0, 1.5, 2.0, 4.0):
                t = dte.micro_targets(engine, pulse, 90.0)
                self.assertEqual(t["sl_points"], sl)
                floor = max(config.MICRO_TP_FLOOR_POINTS,
                            config.MICRO_MIN_RR * (sl + config.MICRO_SPREAD_POINTS)
                            + config.MICRO_SPREAD_POINTS)
                self.assertGreaterEqual(t["tp_points"], floor - 1e-6)
                self.assertLessEqual(t["tp_points"], config.MICRO_TP_CEILING_POINTS + 1e-6)
                self.assertEqual(t["be_trigger"], 38.0)
                self.assertEqual(t["be_lock"], 12.0)
                boosted = dte.micro_targets(engine, pulse, 90.0,
                                            boost=config.COUNCIL_TP_BOOST, consensus=2)
                self.assertGreaterEqual(boosted["tp_points"], floor - 1e-6)
                self.assertLessEqual(boosted["tp_points"],
                                     config.MICRO_TP_CEILING_POINTS + 1e-6)


if __name__ == "__main__":
    unittest.main()


class TestExecutionUpgrades(unittest.TestCase):
    def test_momentum_stall_cashout(self):
        import backtest_runner
        row = dict(open=2000.0, high=2001.0, low=1999.0, close=1999.2,
                   tick_volume=50, vol_ma_10=100)
        old = config.DYNAMIC_ENGINES_ONLY
        config.DYNAMIC_ENGINES_ONLY = False
        try:
            self.assertTrue(backtest_runner.BacktestRunner._stall_cashout({}, 50.0, row, "BUY"))
            calm = dict(open=2000.0, high=2001.0, low=1999.0, close=2000.5,
                        tick_volume=120, vol_ma_10=100)
            self.assertFalse(backtest_runner.BacktestRunner._stall_cashout({}, 50.0, calm, "BUY"))
            self.assertFalse(backtest_runner.BacktestRunner._stall_cashout({}, 20.0, row, "BUY"))
        finally:
            config.DYNAMIC_ENGINES_ONLY = old

    def test_dynamic_stall_cashout_respects_spread(self):
        import backtest_runner
        row = dict(open=2000.0, high=2001.0, low=1999.0, close=1999.2,
                   tick_volume=50, vol_ma_10=100)
        pos = dict(entry=2000.0, sl=1999.34)          # 66-point stop
        self.assertFalse(backtest_runner.BacktestRunner._stall_cashout(pos, 30.0, row, "BUY"))
        self.assertTrue(backtest_runner.BacktestRunner._stall_cashout(pos, 60.0, row, "BUY"))

    def test_spread_cap_is_34_points(self):
        self.assertEqual(config.MAX_SPREAD_POINTS, 34.0)

    def test_slot_limits(self):
        self.assertEqual(config.MAX_BASE_TRADES, 2)
        self.assertEqual(config.MAX_BASE_TRADES + config.COUNCIL_FREE_ROLL_SLOTS, 3)
