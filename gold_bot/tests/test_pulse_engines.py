import os, sys, unittest
import pandas as pd
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import adaptive_trailing, config, dynamic_target_engine, indicators, strategy_engine


def build_climax_frame():
    base = pd.Timestamp("2026-01-05 09:00")
    rows = []
    for i in range(90):
        c = 2000.0 - i * 0.05
        rows.append(dict(time=base + pd.Timedelta(minutes=i), open=c + 0.02,
                         high=c + 0.6, low=c - 0.6, close=c, tick_volume=100))
    c = 2000.0 - 90 * 0.05
    rows.append(dict(time=base + pd.Timedelta(minutes=90), open=c - 0.05,
                     high=c + 0.25, low=c - 0.65, close=c, tick_volume=500))
    df = indicators.add_indicators(pd.DataFrame(rows))
    # Bullish HTF context required by the production BUY gate (h1_up + m5_adx>25).
    df["ema_21"] = df["ema_50"] * 1.001
    df["m5_adx_14"] = 30.0
    return df


class TestDynamicTargets(unittest.TestCase):
    def test_sl_clamped(self):
        self.assertEqual(dynamic_target_engine.select_targets(2.0, 50)["sl_points"], 58.0)
        self.assertEqual(dynamic_target_engine.select_targets(2.0, 500)["sl_points"], 74.0)
        self.assertAlmostEqual(dynamic_target_engine.select_targets(2.0, 100)["sl_points"], 58.0, 1)

    def test_tp_floor_and_cap(self):
        lo = dynamic_target_engine.select_targets(1.0, 80)
        hi = dynamic_target_engine.select_targets(4.0, 80, m5_aligned=True, consensus=3)
        self.assertGreaterEqual(lo["tp_points"], 200.0)
        self.assertLessEqual(hi["tp_points"], 420.0)
        self.assertGreater(hi["tp_points"], lo["tp_points"])

    def test_reward_risk_band(self):
        for pulse in (1.2, 1.8, 2.5, 3.5):
            for atr in (90, 110, 130):
                t = dynamic_target_engine.select_targets(pulse, atr)
                rr = t["tp_points"] / t["sl_points"]
                self.assertGreaterEqual(rr, 2.4 - 1e-6)
                self.assertLessEqual(rr, 5.5 + 1e-6)

    def test_hold_time(self):
        self.assertEqual(dynamic_target_engine.select_targets(2.0, 100)["max_hold_minutes"], 50)


class TestAdaptiveTrailing(unittest.TestCase):
    def test_ladder(self):
        self.assertEqual(adaptive_trailing.lock_points("BUY", 45, 100, 50, 50, 100, 100, 20), 12.0)
        self.assertEqual(adaptive_trailing.lock_points("BUY", 100, 100, 50, 50, 100, 100, 20), 45.0)
        self.assertEqual(adaptive_trailing.lock_points("BUY", 170, 100, 50, 50, 100, 100, 20), 100.0)

    def test_squeeze(self):
        self.assertEqual(adaptive_trailing.lock_points("BUY", 70, 100, 45, 55, 100, 100, 20), 62.0)

    def test_breathing(self):
        self.assertEqual(adaptive_trailing.lock_points("BUY", 150, 100, 60, 50, 200, 100, 30), 75.0)


class TestRegistry(unittest.TestCase):
    def test_council_three_engine_registry(self):
        self.assertEqual(len(config.PULSE_MODELS), 4)
        for name in ("DynamicKalmanOscillator", "TickImbalanceImpulseRider",
                     "MicroVolatilityVoidSnap", "FractalRegimeAdaptiveEngine"):
            self.assertIn(name, config.PULSE_MODELS)
        # Step 29: legacy engines are research-only again
        for retired in ("Micro_Sweep_FVG_Retest", "MicroSwing_ExhaustionFade",
                        "Pulse_ClimaxAbsorption"):
            self.assertNotIn(retired, config.PULSE_MODELS)
            self.assertIn(retired, config.ALL_PULSE_ENGINES)
        for retired in ("Pulse_LiquiditySweep_Snap", "InstantMomentum_SqueezeBreak",
                        "InstantMomentum_TickAcceleration", "GoldImpulse_PullbackSniper",
                        "MicroKeltner_SnapLimit", "Intraday_Level_RejectionPulse",
                        "M5_VWAP_ElasticAbsorption", "Exhaustion_MultiBarStretch",
                        "M5_Absorption_M1Trigger", "H1_Trend_Pullback_Limit",
                        "M5_OrderBlock_Rebound"):
            self.assertNotIn(retired, config.PULSE_MODELS)
        self.assertNotIn("RealTick_VelocityStacker", config.PULSE_MODELS)
        self.assertFalse(config.ENABLE_KINEMATIC_HFT)
        self.assertEqual(config.MAX_BASE_TRADES, 2)
        self.assertEqual(config.MAX_TOTAL_TRADES_WITH_PYRAMID, 4)
        self.assertEqual(config.MAX_EXECUTIVE_SLOTS, 5)


class TestPulseEngines(unittest.TestCase):
    def test_climax_absorption_fires(self):
        df = build_climax_frame()
        old = config.ENABLED_STRATEGIES
        old_guard = config.MACRO_GUARD_M15_ADX
        old_align = config.MICRO_TREND_ALIGN
        config.ENABLED_STRATEGIES = ("Pulse_ClimaxAbsorption",)
        config.MACRO_GUARD_M15_ADX = 100.0
        config.MICRO_TREND_ALIGN = False
        try:
            sig = strategy_engine.generate_signal(df, config.SESSION_MODE_MOMENTUM, df, df_m15=df)
        finally:
            config.ENABLED_STRATEGIES = old
            config.MACRO_GUARD_M15_ADX = old_guard
            config.MICRO_TREND_ALIGN = old_align
        self.assertIsNotNone(sig)
        self.assertEqual(sig.strategy, "Pulse_ClimaxAbsorption")
        self.assertEqual(sig.signal, "BUY")
        self.assertEqual(sig.max_hold_minutes, 50)
        self.assertGreaterEqual(sig.tp_points, 200.0)
        self.assertLessEqual(sig.tp_points, 420.0)

    def test_session_gate_blocks_offhours(self):
        df = build_climax_frame()
        df["time"] = df["time"] + pd.Timedelta(hours=12)
        df = indicators.add_indicators(df)
        old = config.ENABLED_STRATEGIES
        config.ENABLED_STRATEGIES = ("MicroSwing_ExhaustionFade",)
        try:
            sig = strategy_engine.generate_signal(df, config.SESSION_MODE_MOMENTUM, df, df_m15=df)
        finally:
            config.ENABLED_STRATEGIES = old
        self.assertEqual(sig.signal, "NONE")


if __name__ == "__main__":
    unittest.main(verbosity=2)


def build_sweep_frame(h1_bullish=True, hour=10):
    """Sweep of the prior swing low with a bullish impulse body."""
    base = pd.Timestamp("2026-01-05 00:00")
    rows = []
    for i in range(120):
        c = 2000.0 + (i % 5) * 0.1
        rows.append(dict(time=base + pd.Timedelta(minutes=i), open=c,
                         high=c + 0.3, low=c - 0.3, close=c, tick_volume=100))
    c = rows[-1]["close"]
    rows.append(dict(time=base + pd.Timedelta(minutes=120, hours=hour), open=c - 0.2,
                     high=c + 1.4, low=c - 1.0, close=c + 1.2, tick_volume=600))
    df = indicators.add_indicators(pd.DataFrame(rows))
    df["swing_low_15"] = c + 0.05        # last bar trades below it
    df["swing_high_15"] = c + 3.0
    df["pulse_intensity"] = 1.60
    df["session_pulse_active"] = 1
    df["atr_points"] = 110.0
    df["atr_14"] = 1.10
    m5 = pd.DataFrame([dict(close=c + 1.2, m5_ema_21=c - 0.5, m5_adx_14=30.0,
                            m5_ema21_slope=0.2)])
    m15 = pd.DataFrame([dict(close=c + 1.2, ema_21=c + 0.5, ema_50=c - 0.5,
                             adx_14=25.0, h1_close=(c + 2.0 if h1_bullish else c - 2.0),
                             h1_ema_50=c)])
    return df, m5, m15


class TestStep28Council(unittest.TestCase):
    def test_sweep_trend_continuation_requires_h1_alignment(self):
        old = config.ENABLED_STRATEGIES
        config.ENABLED_STRATEGIES = ("Micro_Sweep_TrendContinuation",)
        try:
            df, m5, m15 = build_sweep_frame(h1_bullish=True)
            sig = strategy_engine.generate_signal(df, "PULSE", m5, None, m15)
            self.assertEqual(sig.strategy, "Micro_Sweep_TrendContinuation", sig.reason)
            self.assertEqual(sig.signal, "BUY")

            df2, m52, m152 = build_sweep_frame(h1_bullish=False)
            sig2 = strategy_engine.generate_signal(df2, "PULSE", m52, None, m152)
            self.assertNotEqual(sig2.strategy, "Micro_Sweep_TrendContinuation")
        finally:
            config.ENABLED_STRATEGIES = old

    def test_kinematic_retired_and_reversal_sweep_retired(self):
        self.assertFalse(config.ENABLE_KINEMATIC_HFT)
        self.assertNotIn("Micro_Sweep_FVG_Retest", config.PULSE_MODELS)

    def test_geometry_is_spread_proof(self):
        t = dynamic_target_engine.micro_targets("MicroSwing_ExhaustionFade", 1.6, 110.0)
        net_win = t["tp_points"] - config.MICRO_SPREAD_POINTS
        net_loss = t["sl_points"] + config.MICRO_SPREAD_POINTS
        self.assertGreaterEqual(t["tp_points"], config.MICRO_TP_FLOOR_POINTS)
        self.assertGreaterEqual(net_win / net_loss, config.MICRO_MIN_RR - 1e-6)
        self.assertEqual((t["be_trigger"], t["be_lock"]), (38.0, 12.0))
