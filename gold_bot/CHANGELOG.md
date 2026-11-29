# XTRD Gold Bot — 3-Engine HFT Council Iteration Log

Broker: JustMarkets Standard, XAUUSD, spread ≈ 26 pts, no commission, $10 starting equity,
0.01 lot, 60 days of M1 + real ticks (13–16 M real ticks per run), CI: `goldbot_backtest.yml`.

Engines in the production council (`config.PULSE_MODELS`):

| Engine | Trigger | Geometry |
|---|---|---|
| `Kalman_TickFlow_Oscillator` | 1D Kalman fair value, `|z| >= 1.45`, 55 pt stretch, flow flip toward the mean, M15 ADX < 30 | SL 58, BE 34/10, TP 85–175 (floored by spread economics) |
| `MicroSwing_ExhaustionFade` | M15 ADX < 25, ATR ≥ 85, price ≥ 1.6 ATR from EMA13, RSI 26/74, rejection wick ≥ 42 % | SL 60, BE 35/10, TP 85–180 |
| `Micro_Sweep_FVG_Retest` | M15 ADX 15–38, 10-bar sweep + FVG/VWAP reclaim, no 08:00–09:30 window | SL 60, BE 35/10, TP 95–210 |

`TradingCouncil` (trading_council.py) vetoes conflicting same-bar setups (≥ 0.70 both sides),
boosts TP by 30 % and unlocks a 3rd free-roll slot when 2–3 engines agree, and counts
same-direction engines firing within a 3-minute support window.

---

## Iteration metrics (full 60-day continuous run, dynamic lots)

| Run | CI run | Change | Trades | WR | PF | Net $ | MaxDD % |
|---|---|---|---|---|---|---|---|
| 0 – baseline council | 46193887461 | first council build (TP 85–175 raw) | 30 | 40.0 % | 0.47 | −8.06 | 93.3 |
| 1 – economics | 46197452816 | spread-aware TP floor (RR 1.9), Kalman stretch 40, relaxed sweep | 81 | 32.1 % | 0.82 | −7.84 | 85.7 |
| 2 – strict flow | 46199828711 | RR 2.3, stretch 55, 4-bar TFI flip (bug: `mode="same"` window) | 14 | 7.1 % | 0.19 | −8.37 | 103.0 |
| 3 – TFI fix | 46199828711 (cancel) / 46199828711→46202114781 | trailing TFI window + fast flow | 13 | 7.7 % | 0.18 | −7.78 | 94.6 |
| 4 – regime mirror | 46204437140 | 12-bar flow restored, counter-trend fades mirrored into trend continuation | 55 | 30.9 % | 0.83 | −5.75 | 78.8 |
| 5 – MTF bias | 46207766280 | hard M15+M5 bias filter instead of mirroring | 81 | 32.1 % | 0.83 | −7.81 | 105.6 |

Best variant kept in `main`: **iteration 4 (regime mirror)** — PF 0.83, −$5.75, MaxDD 78.8 %.

Per-engine detail (best run, 60 days):

| Engine | Trades | WR | Net $ |
|---|---|---|---|
| `Kalman_TickFlow_Oscillator` | 41 | 31.7 % | −1.68 |
| `Kalman_TickFlow_Oscillator_TrendContinuation` | 5 | 20.0 % | −3.81 |
| `MicroSwing_ExhaustionFade` | 4 | 50.0 % | +1.72 |
| `MicroSwing_ExhaustionFade_TrendContinuation` | 1 | 0 % | −1.00 |
| `Micro_Sweep_FVG_Retest` | 2 | 0 % | −1.72 |
| `Micro_Sweep_FVG_Retest_TrendContinuation` | 2 | 50 % | +0.74 |

Council agreement never reached 2 simultaneous engines (solo trades only), because the
three setups are mutually exclusive by construction (mean-reversion vs. sweep continuation).

---

## Structural defects found

1. **Negative-EV target geometry.** A raw 85-pt TP clears only 59 pts after the 26-pt spread
   while the 58-pt stop costs 84 pts → R:R 0.70. Fixed with
   `MICRO_MIN_RR` floor: `TP >= RR·(SL + spread) + spread`.
2. **Fading a trending tape.** Kalman BUY entries (dip-buying in a falling market) ran at
   15–23 % WR and produced −$13 over 60 days. Fixed with regime mirroring + trend alignment.
3. **`np.convolve(mode="same")` window bug** in the TFI computation — the “rolling” flow was
   centred, not trailing, so the flip trigger looked at future bars. Replaced with a true
   trailing cumulative-sum window.
4. **TFI threshold scale error.** A 12-bar TFI can only change 1/12 per bar, so a 0.20
   delta flip could never fire; the engine went from 67 trades to 9, all low quality.
5. **Blocked M15 macro guard on legacy engines** caused the pulse router to bypass the
   council entirely when only legacy engines were enabled (`PULSE_MODELS` vs
   `ALL_PULSE_ENGINES`); fixed in `generate_signal`.
6. **Sweep engine starved** (0 trades) by requiring FVG *and* M5 alignment *and* ADX 18–36.
   Relaxed to FVG **or** VWAP reclaim with an impulse body filter (now 9/5 trades per month).
7. **No momentum protection.** `MOMENTUM_STALL` cash-out added: bank ≥ 40 pts when volume
   dies (< 0.9 × vol_ma_10) or a ≥ 60 % opposing body prints.
8. **Spread cap too wide** for micro geometry (38 → 34 pts) and no free-roll slot: added
   `COUNCIL_FREE_ROLL_SLOTS = 1` so a risk-free position can unlock a 3rd entry.

9. **Kinematic HFT engine is spread-blind** (separate report, 3 541 trades): it banks at
   32 pts (6 pts net of spread) while a 45-pt stop costs 71 pts → PF 0.50, −$574.
   `KIN_DECEL_PROFIT_POINTS` must be ≥ 3× spread and the lock trigger ≥ 55 pts, or the
   engine should stay disabled in production.

## Verdict

With a 26-pt spread on a $10 account the three-engine council is *net-negative on this
60-day record*: the spread consumes 0.31R per trade. The statistically strongest component
is `MicroSwing_ExhaustionFade` (blind-month PF 6–8, WR 75–80 %), while
`Kalman_TickFlow_Oscillator` and `Micro_Sweep_FVG_Retest` are negative in both months.
Production recommendation: run `MicroSwing_ExhaustionFade` only, or keep the council code
with `MICRO_MIN_RR >= 2.5` and a hard 09:30–17:30 session filter until a positive
out-of-sample month appears.

---

# Step 28 — KinematicHFT retired, 6-engine council, spread-proof geometry

Runs: `46234341307` (28a), `46236454822` (28b), `46239096230` (28c, **shipped**). All three
used 25,000,000 real JustMarkets ticks (`COPY_TICKS_ALL`), `XAUUSD.m`, point 0.01, spread 26 pts.

## Defects fixed

10. **KinematicHFT spread-blind geometry** — disabled permanently (`ENABLE_KINEMATIC_HFT=False`,
    also `KIN_ENABLED`). Workflow now prints `[SKIP] KinematicHFT disabled` instead of burning
    3,541 trades on a 6-pt net edge against a 71-pt loss.
11. **Reversal sweep 0 % WR** — `Micro_Sweep_FVG_Retest` removed from `PULSE_MODELS` (kept in
    `ALL_PULSE_ENGINES` for research). Replaced by `Micro_Sweep_TrendContinuation`, which needs a
    swing sweep + ≥0.55 body impulse + H1 **and** M5 alignment in the trade direction.
12. **Kalman traded M1 noise** — `KALMAN_ENTRY_Z` 1.45 → **2.15** plus `pulse_intensity ≥ 1.50`
    and a ≥0.40 rejection wick. The z-score had to be re-based on the *innovation* residual:
    the old price-dispersion z saturated at ≈1.5, so a 2.15 threshold could never fire.
13. **MicroSwing starved** (5 trades / month) — session widened to 08:30–18:30, M15 ADX < 26,
    pulse gate 1.45 → 1.20 (RSI 7 <26/>74 + wick ≥0.42 + 10-pt micro-limit unchanged).
14. **Negative-expectancy targets** — TP 85 pts cleared 59 pts while stops cost 84.
    Now `MICRO_MIN_RR=2.4` **and** a hard floor `MICRO_TP_FLOOR_POINTS=175`, ceiling 420,
    SL clamped 58–74, BE 38/12, momentum-stall cash-out raised 40 → 45 pts.
15. **Council only had 3 engines** — Core-3 pulse winners (`Pulse_ExhaustionDivergence`,
    `Exhaustion_FOMOFade`, `Pulse_ClimaxAbsorption`) are back in `PULSE_MODELS` (6 total),
    with TP +25 % on 2+ agreement and the free-roll slot unlocked at BE.
16. **BUY side bled** — strict triple-timeframe guard: BUY needs `H1 EMA50`, `M15 EMA21 > EMA50`
    and `M5 ADX > 25`. Trend-continuation engines are exempt (they already require alignment).
17. **`_ROW_CACHE` returned stale rows** — `market_pulse._row` keyed by `id(frame)+len`, so a
    recycled object id could hand back another frame's bar (silent wrong-trade risk). Cache removed.

## Numeric history (real-tick 60 days, $10 account, 0.01 lot base)

| Run | Change | T | WR | PF | Net $ | MaxDD |
|---|---|---|---|---|---|---|
| 27 best | 3-engine council | 55 | 30.9 % | 0.83 | −5.75 | 78.8 % |
| 28a | 6 engines + spread-proof geometry | 16* | 62.5 % | 3.32 | +11.96 | 20.0 % |
| 28b | production = full council, swing pulse 1.20 | 37 | 37.8 % | 1.37 | +6.74 | 63.4 % |
| **28c** | **triple-TF BUY guard + 0.55 impulse** | **35** | **45.7 %** | **1.90** | **+13.95** | **62.0 %** |

\* 28a ran only the auto-selected dual-month winner (`Pulse_ExhaustionDivergence`), not the council.

## Step 28c engine-by-engine (full 60 days, council run)

| Engine | T | WR | PF | Net $ |
|---|---|---|---|---|
| Pulse_ExhaustionDivergence | 8 | 62.5 % | 3.02 | +6.06 |
| MicroSwing_ExhaustionFade | 14 | 42.9 % | 1.69 | +4.72 |
| Exhaustion_FOMOFade | 2 | 100 % | inf | +4.11 |
| Micro_Sweep_TrendContinuation | 7 | 28.6 % | 1.01 | +0.05 |
| Pulse_ClimaxAbsorption | 4 | 25.0 % | 0.16 | −1.02 |
| Kalman_TickFlow_Oscillator | 0 | — | — | 0.00 |

Month 1: 19 T, 42.1 % WR, PF 1.31, +$2.71 · Month 2 (blind): 19 T, 42.1 % WR, PF 1.60, +$5.78.
Solo PF 2.01 vs consensus PF 1.38. BUY −$1.13 (5 T, 20 % WR) vs SELL +$15.05 (30 T, 50 % WR).

## Open defects (Step 29 backlog)

18. `Kalman_TickFlow_Oscillator` fires 2 times but never trades: `rej_pulse = 25,342 / 36,218`
    evaluations. Either the pulse gate (1.50) is beyond XAUUSD M1 volume distribution or the
    engine needs a z-only branch. Decide: lower to 1.30 or retire.
19. MaxDD 62 % comes from an early 4-loss streak before the account compounds; needs a
    session-level loss brake or a trade-count ramp (first 10 trades at half risk).
20. BUY remains negative (−$1.13) even with triple alignment → test SELL-only variant.

---

# Step 29 — 180° reset: 4 pure-dynamic microstructure engines + 2-stage evolutionary coach

Runs on 25,000,000 real JustMarkets `XAUUSD.m` ticks (`COPY_TICKS_ALL`, spread 26.0 pts,
point 0.01): `46247534026` (29a, first geometry) and `46250790548` (29b, risk-budgeted
geometry — **current main**). Both completed green with 191 unit tests.

## What was built

| Piece | File | Content |
|---|---|---|
| 4 dynamic engines | `dynamic_engines.py` | `DynamicKalmanOscillator`, `TickImbalanceImpulseRider`, `MicroVolatilityVoidSnap`, `FractalRegimeAdaptiveEngine`; every gate is a **percentile rank** inside a rolling 300-bar window |
| Unified organism | `dynamic_engines.UnifiedMasterEngine` | consent/veto merging, TP boost on agreement, parallel slots |
| 100 % dynamic geometry | `dynamic_target_engine.dynamic_geometry()` | SL/TP/BE/trail as multiples of `micro_atr`, spread and **equity risk budget**; no point constant anywhere |
| Exponential compounding | `dynamic_lot_sizer.risk_scaled_lot()` | `lot = equity * risk_pct / sl_points` (fraction of equity, not a dollar amount) |
| Two-stage coach | `quant_coach.py` | Stage 1: 4 engines × 8 rounds (train M1, validate M2); Stage 2: `UnifiedMasterEngine` × 6 rounds; transcript printed every round |
| Legacy purge | `config.py` | `PULSE_MODELS` = the 4 dynamic engines; Step 27/28 engines moved to `LEGACY_PULSE_ENGINES` (research only) |

## Defects found *inside* Step 29 and fixed before shipping 29b

21. **Quadratic cost in the snapshot** (825 µs/bar): converting whole sliced columns each bar
    plus `np.quantile`. Replaced with zero-copy frame arrays + kth-selection quantiles (35 µs/bar).
22. **Engines were not isolated in Stage 1** — every round backtested all four engines, so each
    "engine" showed identical metrics. Fixed with `DynamicEngineSuite(engines=(name,))`.
23. **Rejected mutations were re-proposed verbatim** forever. The coach now escalates the step
    (`scale = 1 + 0.75 × rejects`) so it explores instead of looping.
24. **`be_lock` (12 pts) < spread (26 pts)**: a "risk-free" exit booked a guaranteed
    -14 pt loss. BE/trail are now fractions of the **target**, floored at 1.25×/3.4× spread.
25. **Min-lot risk = 19 % per trade**: with SL ≈ 190 pts on a $10 account a 4-loss streak
    was fatal (benchmark died at $1.90 after 4 trades). Stops are now capped by
    `equity × risk_pct / 0.01` with a noise floor of `max(0.35·atr, 2.2·spread)`.
26. **Static `MAX_SPREAD_POINTS`/`ATR_SPREAD_MULT`** (98-pt ATR requirement) silently rejected
    100 % of dynamic signals in dynamic mode. Replaced by a dynamic friction test
    (`spread ≤ 0.6·sl`).
27. **Duplicate `RISK_PER_TRADE_PCT`** in `config.py` (the second value, 1.0, silently won).
28. **Chasing extended moves**: added a percentile `chase_cap` so impulse/void/fractal engines
    refuse entries already in the top 18 % of stretch.

## Stage 1 transcript (run 29b, Month 1 train / Month 2 blind)

| Engine | Hardened params | M1 (30 d) | M2 blind (48 d) |
|---|---|---|---|
| DynamicKalmanOscillator | z_q 0.90→0.80, tfi_q 0.55→0.45 | 11 T, 54.5 %, PF 2.75, +$9.49 | 26 T, 34.6 %, PF 0.72, −$4.58 |
| TickImbalanceImpulseRider | λ_q 0.90→0.85, ofi 0.30→0.26 | 13 T, 15.4 %, PF 0.22, −$7.67 | 93 T, 36.6 %, PF 0.85, −$7.93 |
| MicroVolatilityVoidSnap | exp_q 0.92→0.87, wick 0.38→0.34 | 22 T, 27.3 %, PF 0.48, −$7.54 | 33 T, 33.3 %, PF 0.58, −$7.81 |
| FractalRegimeAdaptiveEngine | er_q 0.50→0.45 | 22 T, 18.2 %, PF 0.56, −$7.47 | 19 T, 21.1 %, PF 0.41, −$8.09 |

## Stage 2 (UnifiedMasterEngine, 6 rounds) and benchmark

Best Stage 2 config: slots 5, consent 1, risk 7 % → M1 24 T, 20.8 % WR, PF 0.59, −$7.57;
M2 21 T, 23.8 %, PF 0.49, −$7.80.

Full 60-day benchmark (25 M real ticks):
`Initial $10.00 -> Final $1.90 (−81.0 %) | 25 trades | WR 20.0 % | PF 0.57 | MaxDD 114.7 %`
UP 14 trades −$6.00 · DOWN 10 trades −$1.27 · SIDEWAYS 1 trade −$0.83.

## The decisive measurement (1,567 coached trades)

| Metric | Value |
|---|---|
| Win rate | **24.4 %** |
| Average win | +146.9 pts |
| Average loss | −94.5 pts |
| Required WR to break even at this geometry | **39.1 %** |
| Expectancy | **−35.6 pts/trade** |
| Exits | SL 1,228 · stall/BE 216 (+101.5 pts avg) · TP 123 (+260.1 pts avg) |

The engines are *negatively selective*: their entries hit the stop 78 % of the time while the
geometry needs 61 %. This is an **entry-edge** failure, not a geometry failure — the coach
proved it by moving every quantile, multiplier and risk fraction without ever reaching PF ≥ 1
out of sample.

## Verdict

* Step 29 delivers the requested architecture (4 orthogonal dynamic engines, 100 % dynamic
  targets, risk-scaled compounding, two-stage coach with full transcripts) and it runs end-to-end
  on real ticks — but it is **not profitable**: PF 0.57, −81 % on the benchmark.
* The only genuinely profitable real-tick configuration we have measured remains **Step 28c**
  (`Exhaustion_FOMOFade` + `Pulse_ExhaustionDivergence` + `MicroSwing_ExhaustionFade` +
  `Micro_Sweep_TrendContinuation`): 35 trades, 45.7 % WR, **PF 1.90, +$13.95 (+139.5 %)**.
* Production switch: `config.DYNAMIC_ENGINES_ONLY = False` restores the 28c council. Keep it
  `True` only for research runs of the dynamic suite.

## Step 30 backlog (highest expected value first)

28. **Entry selectivity**: require 2-engine consent inside the dynamic suite *as a hard floor*
    (29b's coach lowered consent to 1 because volume was starved — the opposite of what the
    statistics demand).
29. **Session/liquidity filter**: 26 pts of spread on a ~57-pt M1 ATR consumes 46 % of the
    stop; the same logic applied only in the London/NY overlap (ATR ≈ 120–180 pts) cuts that
    to ~20 %.
30. **Two-sided participation**: 78 % of the losses are single-bar stop-outs; require the entry
    bar to close back inside the prior range (rejection) instead of at its extreme.
31. Keep the Step 28c council live until the dynamic suite shows PF ≥ 1.2 on the blind month.

---

# Step 30 — Gold24x7_TrailingHarvester.mq5: audit + tick-exact verdict

Source added as `mql5/Gold24x7_TrailingHarvester.mq5` (v2.10), replayed by
`harvester_backtest.py` on the same 25 M real JustMarkets ticks (run `46256066911`,
`GOLDBOT_MODE=harvester`).

## Defects found in the submitted EA (fixed in v2.10)

32. **`ArrayRemove(ticks,0,cut)` on every tick** — O(n²) buffer shifting; replaced by a fixed
    4096-slot ring plus a single compaction pass.
33. **No stops-level check** — `PositionModify` with a BE/TP inside `SYMBOL_TRADE_STOPS_LEVEL`
    is rejected by the server and the EA never looked at `ResultRetcode()`. Now every modify
    goes through `StopsDistanceOk()` + `ModifySafe()` with retcode diagnostics, and prices are
    normalised to `SYMBOL_TRADE_TICK_SIZE`.
34. **`InpMaxSpread = 220` points = 8.5× the broker's 26-point spread**: the gate never fired, so
    the EA traded through news-spike spreads. Added a relative gate
    `spread <= 0.45 × live M1 ATR` next to the absolute ceiling.
35. **No daily risk stop and no trade-count cap** — a bad session could burn the account in
    minutes. Added `InpDailyLossStopPct = 6 %` (measured against the day's opening equity) and
    `InpMaxTradesPerDay = 80`.
36. **`GetRecentMovePoints()` compared against `ticks[0]`** which, after the trim, could be
    arbitrarily old. The buffer now keeps exactly the `InpImpulseWindowSec` window.

## Tick-exact replay of the default settings (60 days, 581 trades, $100)

| Metric | Value |
|---|---|
| Net | **−$100.22 (account destroyed)** |
| Win rate | 61.6 % |
| Profit factor | **0.70** |
| Average win / loss | **+65.4 / −150.0 pts** |
| Break-even WR for that geometry | **69.6 %** |
| Max drawdown | 105.8 % |
| Exits | SL 223 · trailing 358 · EOD 0 |
| Average spread paid | 26.1 pts/trade → **$151 of pure cost** on 581 trades |

## Train/validate sweep (12 configurations, month 1 = train, month 2 = blind)

| imp | sl | trail | train N | train PF | blind N | blind PF | blind net |
|---|---|---|---|---|---|---|---|
| 120 | 60 | 80 | 874 | 0.85 | 963 | 0.90 | −$34.44 |
| 80 | 100 | 80 | 779 | 0.84 | 1299 | **1.01** | **+$6.55** |
| 60 | 60 | 40 | 827 | 0.76 | 1240 | 0.90 | −$41.88 |
| 80 | 60 | 40 | 668 | 0.68 | 912 | 0.80 | −$62.33 |

**No configuration passes the train filter** (PF > 1 with ≥ 15 trades). The single blind
PF > 1 (1.01, +$6.55) is overfit noise: it loses $54.79 in-sample and its trades/day (21)
pays ~$270 of spread over two months on a $100 account.

## Verdict

The impulse + micro-trailing family is **structurally unprofitable** at 26 pts spread on a
$100 account: the average win (+65 pts) is only 2.5× the spread, so the required win rate
(69.6 %) exceeds what a 5-second displacement can predict (61.6 %). Cost is not a detail here —
it is 151 % of the account. Any variant must first cut trades/day by ~10× and raise the average
win above ~6× spread before the geometry can work.

## Independent confirmation — MT5 Strategy Tester (run `46257385781`)

The owner's **unmodified** EA (root `Gold24x7_TrailingHarvester.mq5`, compiled 0 errors,
0 warnings) on the same account settings:

```
JustMarkets-Demo | XAUUSD.m M1 | real ticks | 60,277 bars | 22,585,833 ticks
Deposit 100.00 USD | Leverage 1:3000 | Execution delay 15 ms
Total Net Profit      -97.91        Profit Factor        0.62
Gross Profit          160.71        Gross Loss        -258.62
Expected Payoff       -0.21         Sharpe              -5.00
Max equity DD          99.97 (97.95 %)
Total Trades 456 | Profit 282 (61.84 %) | Loss 174 (38.16 %)
Long 235 (64.26 % won) | Short 221 (59.28 % won)
Largest profit 2.84 | Largest loss -2.13 | Average profit trade 0.57
```

Two independent engines (MT5 tester and the Python tick replay) agree: 456 vs 581 trades,
WR 61.8 % vs 61.6 %, PF 0.62 vs 0.70, ≈ −$98 vs −$100 on a $100 account.

The failure is arithmetic, not luck: average win $0.57 against a $0.26 spread means the edge
before costs is ~$0.31, while the 38 % of trades that hit the 150-point stop cost $1.50 each.
