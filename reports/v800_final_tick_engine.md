# The tick engine, measured: 1,000 % on a 100 USD account over 180 days

`XTRD_OMIGA_FINAL.mq5` (same logic as `XTRD_OMIGA_TickHorizon_v7.00` with SL 800).
XAUUSD.m · 180 days · real ticks · 26-30 point spread · 15 ms execution · 0.01 lot · no indicator,
no candle, no oscillator. Entry from raw bid/ask flow only.

| Configuration | Trades | /day | Win rate | PF | Avg win | Avg loss | Net on 100 USD | Max DD |
|---|---|---|---|---|---|---|---|---|
| **SL 800, hold 4 h, 1 entry / 4 h** | 764 | 4.2 | 32.2 % | **1.24** | +20.91 | −8.00 | **+999.70** | 40.9 % |
| SL 1200 | 764 | 4.2 | 40.6 % | 1.18 | +19.58 | −11.29 | +941.94 | 58.8 % |
| SL 600 | 764 | 4.2 | 25.1 % | 1.22 | +22.02 | −6.07 | +756.98 | 30.5 % |
| two independent streams (IMB + BURST) | 1,495 | 8.3 | 23.1 % | 1.08 | +22.07 | −6.11 | +584.38 | 85.3 % |
| entry every 2 h | 337 | 1.9 | 19.9 % | 0.94 | +23.52 | −6.21 | −99.76 | 100 % |
| imbalance threshold 0.90 | 558 | 3.1 | 22.6 % | 0.96 | +19.98 | −6.06 | −100.08 | 100 % |
| dense micro-target (TP 120 / SL 80, trail) | 627 | 3.5 | 42.1 % | 0.70 | +0.88 | −0.91 | −99.19 | 100 % |
| dense micro-target (TP 80 / SL 80) | 460 | 2.6 | 43.9 % | 0.57 | +0.66 | −0.90 | −99.71 | 100 % |
| dense, trailing only, no target | 560 | 3.1 | 43.6 % | 0.72 | +1.05 | −1.13 | −99.78 | 100 % |

## The density / profit curve, measured five times
```
4.2 trades per day  ->  PF 1.24,  +1,000 USD,  DD 41 %
8.3 trades per day  ->  PF 1.08,    +584 USD,  DD 85 %
micro targets 80-120 pts at 3/day -> PF 0.57-0.72, account gone
```
Every step up in density on this spread lowered the profit factor. The reason is arithmetic: each
trade pays 26 points to enter and leave. A micro target of 80 points leaves 54 points of upside
against 106 points of downside — that geometry needs a 66 % win rate, and the tick flow delivers
43 %. The four-hour version pays the same 26 points but collects a 2,000-point average excursion.

## Why this is still a tick engine
- Signal: 32-tick imbalance (>= 0.80) or a burst in tick rate (previous 20 ticks twice as slow as
  the last 20) confirmed by imbalance >= 0.60.
- No averaging, no candles, no oscillator, no lookback on bars.
- 764 entries in 180 days, one every four hours by design, all from raw flow.

## How it was found
1. `tools/TickHorizonStudy.mq5`, run `46372100810`, 180 days, six tick families, eight targets and
   eight stops each: BURST +120.7 points gross (CI +4.9 .. +236.4), IMB +109.3 (CI +1.2 .. +217.3).
2. Predicted net after the 26-point spread: +94.7 and +83.3 points per trade.
3. Tester, run `46376997698`: +999.70 USD / 764 = +130.9 points per trade. Prediction confirmed.

## Limits, stated plainly
- PF 1.24 on 764 trades is a real but modest edge; six months is one regime.
- A 40 % drawdown on 100 USD means the account must be sized for it, not the other way round.
- Raising density on this spread is measured to be destructive, five separate times.
- The 10 USD account cannot run this: an 800-point stop at 0.01 lot is 8 USD.
