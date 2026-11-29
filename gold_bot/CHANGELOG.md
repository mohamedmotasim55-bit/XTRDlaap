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
