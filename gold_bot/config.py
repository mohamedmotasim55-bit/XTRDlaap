"""
config.py
=========
Central configuration for the XAUUSD Gold Scalping Bot.

Every tunable parameter lives here; no other module should hard-code
trading values. Import this module and read the constants.

Sessions are expressed in *broker/server time* (the time returned by the
MT5 terminal), not local machine time.
"""

from __future__ import annotations

import os
from datetime import time
from typing import List

# ---------------------------------------------------------------------------
# MT5 / symbol
# ---------------------------------------------------------------------------
# Base symbol name. Brokers often append a suffix (XAUUSDm, XAUUSD.raw, ...).
# The connector will try each candidate below and pick the first one that
# exists on the account.
SYMBOL_BASE: str = "XAUUSD"
SYMBOL_SUFFIX_CANDIDATES: List[str] = [
    "",        # XAUUSD
    "m",       # XAUUSDm
    ".m",      # XAUUSD.m
    ".raw",    # XAUUSD.raw
    "r",       # XAUUSDr
    ".r",      # XAUUSD.r
    "micro",   # XAUUSDmicro
    ".pro",    # XAUUSD.pro
    ".ecn",    # XAUUSD.ecn
]

# Chart timeframe used for signal/candle logic (M1 = 1 minute).
TIMEFRAME_NAME: str = "M1"
CANDLE_LOOKBACK: int = 300  # number of recent candles fetched per call

# Unique identifier so the bot only manages its own orders/positions.
MAGIC_NUMBER: int = 202699

# ---------------------------------------------------------------------------
# Risk / safety
# ---------------------------------------------------------------------------
LOT_SIZE: float = 0.01               # fixed lot for the $10 micro-account

# ---- Step 29: zero-legacy dynamic microstructure mode -------------------
DYNAMIC_ENGINES_ONLY: bool = True
RISK_SCALED_COMPOUNDING: bool = True
RISK_PER_TRADE_PCT: float = 0.06
MAX_TRADES_PER_DAY_DYNAMIC: int = 60
HARVESTER_MAX_TICKS: int = 25_000_000
MAX_SPREAD_POINTS: float = 34.0      # JustMarkets base ~26 pts; 38 tolerates normal vol
MAX_OPEN_TRADES: int = 1             # strict single-position cap to protect $10
DAILY_LOSS_LIMIT_USD: float = 1.50
EARLY_SHIELD_EQUITY_USD: float = 15.0   # below this equity the early account shield applies
DAILY_LOSS_LIMIT_EARLY_USD: float = 1.50
DAILY_LOSS_LIMIT_EXPANDED_USD: float = 2.20
EARLY_TIGHT_SL_POINTS: float = 55.0   # used below the shield equity when pulse < EARLY_TIGHT_SL_PULSE
EARLY_TIGHT_SL_PULSE: float = 1.8
STACK_MAX_POSITIONS: int = 4          # v1.29 zero-risk continuation stacking
STACK_MIN_ADVANCE_ATR: float = 0.25
STACK_RISK_FREE_MIN_POINTS: float = 10.0
MOMENTUM_EXIT_MIN_USD: float = 0.25   # bank tick positions on a core reversal
TICK_MIN_FAST_MOVE_POINTS: float = 18.0
MAX_EXECUTIVE_SLOTS: int = 5
EXEC_PULSE_THRESHOLD: float = 1.50
EXEC_MAX_SPREAD_POINTS: float = 32.0
EXEC_MIN_WIN_RATE: float = 45.0
REALTICK_SL_POINTS: float = 52.0
REALTICK_MAX_HOLD_MINUTES: int = 15
REALTICK_TP_MIN_POINTS: float = 95.0
REALTICK_TP_MAX_POINTS: float = 160.0
REALTICK_BE_TRIGGER: float = 30.0
REALTICK_BE_LOCK: float = 10.0
SWINGSWEEP_LIMIT_TTL_BARS: int = 2   # equity guard; 3-loss pause handles micro-DD
MAX_TRADES_PER_DAY: int = 25         # keep quality high, volume 50-80/week
MAX_DAILY_DRAWDOWN_PCT: float = 4.0  # legacy % cap (superseded by DAILY_LOSS_LIMIT_USD)

# ---------------------------------------------------------------------------
# Trading sessions (broker / server time)
# ---------------------------------------------------------------------------
# Session windows use EXCLUSIVE end times, so the last active minute is
# (end - 1 minute). This makes the intended ranges inclusive:
#   ASIAN   : 01:00 .. 09:29  -> END = 09:30
#   MOMENTUM: 09:30 .. 21:00  -> END = 21:01
#   STOP    : 21:01 .. 00:59  (everything else)
ASIAN_RANGE_START: time = time(1, 0)
ASIAN_RANGE_END: time = time(8, 0)

# London/NY session -> momentum mode.
MOMENTUM_START: time = time(8, 0)
MOMENTUM_END: time = time(22, 0)

# Canonical session-mode strings returned by safety_guard.check_session().
SESSION_MODE_ASIAN: str = "ASIAN_RANGE"
SESSION_MODE_MOMENTUM: str = "MOMENTUM"
SESSION_MODE_STOP: str = "STOP"

# ---------------------------------------------------------------------------
# Strategy parameters
# ---------------------------------------------------------------------------
ATR_PERIOD: int = 14
MIN_ATR_POINTS: float = 35.0     # skip dead market (spread cannot be covered)
SL_ATR_MULT: float = 0.52        # momentum-mode stop distance (x ATR)
TP_ATR_MULT: float = 2.00        # momentum-mode target distance (x ATR)
COOLDOWN_SECONDS: int = 10       # wait after a close before a new entry

# Hard SL/TP calibration (points) sized for $3770 gold on a $10 account.
MIN_SL_POINTS: float = 45.0
MAX_SL_POINTS: float = 62.0      # max risk $0.62 per 0.01 lot
MIN_TP_POINTS: float = 130.0
MAX_TP_POINTS: float = 210.0
SPREAD_SL_RATIO: float = 0.45    # block if spread > 45% of the SL distance
ATR_SPREAD_MULT: float = 3.8     # require ATR >= 3.8x spread (>=99 pts at 26)
REALTICK_SPREAD_SL_RATIO: float = 0.60   # 52-pt scalp stop with a 26-pt spread
REALTICK_ATR_SPREAD_MULT: float = 2.0    # tick scalps live on tighter ATR

# ---------------------------------------------------------------------------
# Strategy enablement (surgical reversal/liquidity pivot)
# ---------------------------------------------------------------------------
LEGACY_STRATEGIES = (
    "MomentumBreakout", "LiquiditySweep", "BollingerBounce", "EMARibbonPullback",
    "FastMACDCross", "FairValueGapScalp", "MicroEngulfingReversal", "RSISnapback",
    "VWAPReversion",
)
NEW_MODELS = (
    "M1_M5_MomentumLimit", "SessionOpenExpansion", "M15_LiquiditySweep_M1Trigger",
    "M5_OrderBlock_Retest", "VWAP_SessionMagnet", "TickVelocitySurge",
    "FVG_InstitutionalFill", "LondonFixReversal",
)
ALL_STRATEGIES = LEGACY_STRATEGIES + NEW_MODELS
PULSE_MODELS = (
    "DynamicKalmanOscillator", "TickImbalanceImpulseRider",
    "MicroVolatilityVoidSnap", "FractalRegimeAdaptiveEngine",
)
ENABLED_STRATEGIES = PULSE_MODELS
# Step 29: production is 100 % dynamic microstructure.  The Step 27/28 engines
# are kept only so their unit tests and research runs still work.
LEGACY_PULSE_ENGINES = (
    "MicroSwing_ExhaustionFade", "Kalman_TickFlow_Oscillator",
    "Micro_Sweep_TrendContinuation", "Pulse_ExhaustionDivergence",
    "Exhaustion_FOMOFade", "Pulse_ClimaxAbsorption",
    "Micro_Sweep_FVG_Retest", "Session_SwingSweep_Limit", "RealTick_VelocityStacker",
)
ALL_PULSE_ENGINES = PULSE_MODELS + LEGACY_PULSE_ENGINES
# Step 28: the kinematic sub-second engine is dead against a 26 pt spread
# (banks 32 pts = 6 net while a 45 pt stop costs 71). Keep the code for
# research runs only.
ENABLE_KINEMATIC_HFT: bool = False
KALMAN_MIN_STD_USD: float = 0.20
PULSE_MIN_ATR_POINTS: float = 95.0
SCALP_MIN_ATR_POINTS: float = 95.0  # legacy alias
PULSE_SESSION_START: float = 8.0
PULSE_SESSION_END: float = 18.5
MAX_SCALP_HOLD_MINUTES: int = 50

# Indicator periods
EMA_FAST: int = 9
EMA_MID: int = 21
EMA_SLOW: int = 50
RSI_PERIOD: int = 7
BB_PERIOD: int = 20
BB_STD: float = 2.0
VOL_MA_PERIOD: int = 10
SWING_LOOKBACK: int = 15

# Range-mode (Asian) tighter targets
RANGE_SL_ATR_MULT: float = 0.52
RANGE_TP_ATR_MULT: float = 2.00

# ---------------------------------------------------------------------------
# Execution & trade management
# ---------------------------------------------------------------------------
ENABLE_LIVE_TRADING: bool = True        # master switch: send real/demo orders to MT5
DEVIATION_POINTS: int = 20              # max allowed slippage (points)
LIMIT_TTL_SECONDS: int = 45             # micro-limit order lifetime
LIMIT_OFFSET_MIN_POINTS: float = 12.0   # min price improvement vs trigger close
LIMIT_OFFSET_MAX_POINTS: float = 16.0
BREAKEVEN_TRIGGER_POINTS: float = 38.0  # Step 28: 38/12 two-stage BE
BREAKEVEN_LOCK_POINTS: float = 12.0     # lock this many points beyond entry at BE
TRAILING_START_POINTS: float = 115.0    # only trail after +115 pts (room for TP)
TRAILING_ATR_MULT: float = 0.85         # trailing distance = mult * current ATR
MIN_FREE_MARGIN_USD: float = 1.20       # realistic 1:3000 free-margin buffer
SL_SAFETY_BUFFER_POINTS: float = 5.0    # extra SL distance beyond broker stops_level
TRAIL_MIN_STEP_POINTS: float = 3.0      # ignore SL moves smaller than this (avoid spam)

# ---------------------------------------------------------------------------
# News filter & resilience
# ---------------------------------------------------------------------------
ENABLE_NEWS_FILTER: bool = True     # block entries around High-Impact USD news
NEWS_PAUSE_BEFORE_MIN: int = 15     # stop entering this many minutes BEFORE a release
NEWS_PAUSE_AFTER_MIN: int = 15      # resume this many minutes AFTER a release
NEWS_FORCE_CLOSE_MIN: int = 5       # close open positions if a release is this close
CONSECUTIVE_LOSS_COOLDOWN_MIN: int = 30  # pause after 2 consecutive losses
CONSECUTIVE_LOSS_TRIGGER: int = 2
ANALYTICS_PRINT_INTERVAL_SEC: int = 900  # 15 minutes

# ---------------------------------------------------------------------------
# Friday / weekend shield
# ---------------------------------------------------------------------------
FRIDAY_STOP_HOUR: int = 19
FRIDAY_STOP_MINUTE: int = 30
FRIDAY_FORCE_CLOSE_HOUR: int = 20
FRIDAY_FORCE_CLOSE_MINUTE: int = 15
SESSION_MODE_WEEKEND_CLOSE: str = "WEEKEND_CLOSE"
SESSION_MODE_WEEKEND_SLEEP: str = "WEEKEND_SLEEP"

# ---------------------------------------------------------------------------
# Regime thresholds
# ---------------------------------------------------------------------------
ADX_TREND_THRESHOLD: float = 25.0
ATR_SPIKE_FACTOR: float = 1.4

# ---------------------------------------------------------------------------
# Adaptive brain
# ---------------------------------------------------------------------------
ROLLING_WINDOW: int = 20
STRATEGY_MUTE_MINUTES: int = 45
MIN_CONFIDENCE_TO_TRADE: float = 0.55
REGIME_BOOST: float = 0.15
CONF_MULT_FLOOR: float = 0.90      # never decay a valid signal below 90%
MUTE_MIN_TRADES: int = 6           # need 6 completed trades before muting
CONSECUTIVE_LOSS_TRIGGER: int = 2
CONSECUTIVE_LOSS_PAUSE_MIN: int = 60

# ---------------------------------------------------------------------------
# Zero-risk pyramiding
# ---------------------------------------------------------------------------
MAX_BASE_TRADES: int = 2
MAX_TOTAL_TRADES_WITH_PYRAMID: int = 4
ENABLE_ZERO_RISK_PYRAMID: bool = True

# ---------------------------------------------------------------------------
# Daily profit ratchet (equity lock)
# ---------------------------------------------------------------------------
PROFIT_RATCHET_START_USD: float = 3.00
PROFIT_RATCHET_KEEP_PCT: float = 0.70

# ---------------------------------------------------------------------------
# Dynamic lot sizing / compounding
# ---------------------------------------------------------------------------
MAX_LOT_SIZE: float = 0.50
COMPOUND_EQUITY_STEP_USD: float = 20.0
LOT_SCHEDULE = ()  # Step 22 rule: flat 0.01 until $25, then +0.01 per $20
COMPOUND_START_EQUITY_USD: float = 25.0
DD_THROTTLE_PCT: float = 0.07
DD_RECOVER_PCT: float = 0.03
MARGIN_FREE_FRACTION: float = 0.40
ACCOUNT_LEVERAGE: int = 3000
CONTRACT_SIZE: float = 100.0

# ---------------------------------------------------------------------------
# State persistence / log rotation
# ---------------------------------------------------------------------------
STATE_SAVE_INTERVAL_SEC: int = 30
LOG_ROTATE_MAX_BYTES: int = 5 * 1024 * 1024

# ---------------------------------------------------------------------------
# Loop / logging
# ---------------------------------------------------------------------------
LOOP_INTERVAL_SEC: float = 1.0
LOG_LEVEL: str = os.getenv("GOLD_BOT_LOG_LEVEL", "INFO").upper()

# ---- Step 27: kinematic sub-second HFT scalping -------------------------
KIN_TICKS: int = 8                    # quote changes in an ignition window
KIN_MAX_SPAN_MS: int = 450            # arrival shock (lambda >= 4*lambda0)
KIN_MIN_DISPLACEMENT_PTS: float = 12.0
KIN_MIN_EFFICIENCY: float = 0.85      # >= 7 of 8 ticks in impulse direction
KIN_MAX_SPREAD_PTS: float = 28.0
KIN_ENABLED: bool = False
KIN_SL_POINTS: float = 45.0
KIN_SL_SLIPPAGE_POINTS: float = 10.0
KIN_LOCK_TRIGGER_POINTS: float = 30.0
KIN_LOCK_OFFSET_POINTS: float = 6.0
KIN_TRAIL_BEHIND_POINTS: float = 10.0
KIN_DECEL_PROFIT_POINTS: float = 32.0
KIN_DECEL_VEL_RATIO: float = 0.25
KIN_DECEL_COUNTER_TICKS: int = 2
KIN_MAX_HOLD_SECONDS: int = 45
KIN_MAX_TICKS: int = 25_000_000

# ---- Trading council ---------------------------------------------------
COUNCIL_MIN_VETO_CONFIDENCE: float = 0.70
COUNCIL_TP_BOOST: float = 0.25
COUNCIL_SUPPORT_WINDOW_MINUTES: float = 3.0
MICRO_TREND_ALIGN: bool = False
MICRO_TREND_ALIGN_ADX: float = 22.0
MICRO_REGIME_MIRROR: bool = False
MICRO_BIAS_FILTER: bool = False
COUNCIL_FREE_ROLL_SLOTS: int = 1

# ---- Micro-engine #1: Kalman tick-flow oscillator ----------------------
KALMAN_Q: float = 1e-4
KALMAN_R: float = 1e-2
KALMAN_STD_SCALE: float = 4.0
KALMAN_WARMUP: int = 30
KALMAN_TFI_WINDOW: int = 12
KALMAN_TFI_FLIP: float = 0.10
KALMAN_TFI_FAST: int = 4
KALMAN_ENTRY_Z: float = 2.15
KALMAN_MIN_PULSE: float = 1.50
KALMAN_MIN_WICK: float = 0.40
KALMAN_MIN_STRETCH_POINTS: float = 40.0
KALMAN_MIN_ATR_POINTS: float = 80.0
KALMAN_MAX_M15_ADX: float = 30.0
KALMAN_SL_POINTS: float = 58.0
KALMAN_TP_MIN: float = 175.0
KALMAN_TP_MAX: float = 340.0
KALMAN_BE_TRIGGER: float = 38.0
KALMAN_BE_LOCK: float = 12.0

# ---- Micro-engine #2: swing exhaustion fade ----------------------------
MICRO_SWING_MAX_M15_ADX: float = 26.0
MICRO_SWING_MIN_ATR: float = 85.0
MICRO_SWING_STRETCH_ATR: float = 1.6
MICRO_SWING_MIN_PULSE: float = 1.20
MICRO_SWING_SESSION_START: float = 8.5
MICRO_SWING_SESSION_END: float = 18.5
MICRO_SWING_SL_POINTS: float = 60.0
MICRO_SWING_TP_MIN: float = 175.0
MICRO_SWING_TP_MAX: float = 340.0
MICRO_SWING_BE_TRIGGER: float = 38.0
MICRO_SWING_BE_LOCK: float = 12.0

# ---- Micro-engine #3: sweep + FVG retest -------------------------------
MICRO_SWEEP_MIN_M15_ADX: float = 15.0
MICRO_SWEEP_MAX_M15_ADX: float = 38.0
MICRO_SWEEP_BLOCK_START: float = 8.0
MICRO_SWEEP_BLOCK_END: float = 9.5
MICRO_SWEEP_SL_POINTS: float = 60.0
MICRO_SWEEP_TP_MIN: float = 175.0
MICRO_SWEEP_TP_MAX: float = 340.0
MICRO_SWEEP_BE_TRIGGER: float = 38.0
MICRO_SWEEP_BE_LOCK: float = 12.0
MICRO_SWEEP_TC_MIN_M15_ADX: float = 18.0
MICRO_SWEEP_TC_MAX_M15_ADX: float = 45.0
MICRO_SWEEP_TC_MIN_PULSE: float = 1.30
MICRO_SWEEP_LIMIT_TTL_BARS: int = 2
MICRO_MAX_HOLD_MINUTES: int = 30
MICRO_MIN_RR: float = 2.40          # net win / net loss floor after spread
MICRO_TP_FLOOR_POINTS: float = 175.0   # hard floor: $1.75 per 0.01 lot
MICRO_TP_CEILING_POINTS: float = 420.0
MICRO_SL_MIN_POINTS: float = 58.0
MICRO_SL_MAX_POINTS: float = 74.0
MICRO_SPREAD_POINTS: float = 26.0

# ---- Execution upgrades ------------------------------------------------
MACRO_GUARD_M15_ADX: float = 28.0
MOMENTUM_STALL_PROFIT_POINTS: float = 45.0
MOMENTUM_STALL_VOL_RATIO: float = 0.90
FREE_ROLL_RISK_FREE_POINTS: float = 10.0
