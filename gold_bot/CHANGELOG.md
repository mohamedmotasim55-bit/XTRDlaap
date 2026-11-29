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
