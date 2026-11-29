# Seven entry ideas tested on one month of real gold ticks — one has a measurable edge

Harness `tools/StrategyStudy.mq5`, run `46301957933`, XAUUSD.m, 12,289,007 ticks, 8,558 samples.
Every sample carries its first-passage times, so all 64 (target, stop) pairs are replayed per
strategy. Restricting to stops a broker can actually fill (≥ 60 points):

| Strategy | samples | best TP/SL | gross EV per trade | 95 % CI | net @ 26 pts | net @ 16 pts | net @ 10 pts |
|---|---|---|---|---|---|---|---|
| **RSI_REV** | 658 | 260 / 60 | **+21.3** | **[+10.7, +32.0]** | −4.7 | **+5.3** | **+11.3** |
| BB_REV | 1,278 | 200 / 60 | +12.3 | [+5.9, +18.7] | −13.7 | −3.7 | +2.3 |
| TICK_IMB | 1,985 | 260 / 80 | +10.1 | [+3.6, +16.6] | −15.9 | −5.9 | +0.1 |
| EMA_X | 965 | 260 / 200 | +4.9 | [−8.9, +18.8] | −21.1 | −11.1 | −5.1 |
| ATR_BRK | 2,153 | 260 / 260 | +4.6 | [−5.8, +14.9] | −21.4 | −11.4 | −5.4 |
| DONCH | 1,519 | 200 / 60 | +1.0 | [−4.5, +6.6] | −25.0 | −15.0 | −9.0 |
| MACD | 0 | — | — | — | — | — | — |

MACD produced no samples (histogram flips were filtered by the cooldown), EMA/ATR/Donchian CIs
include zero — no evidence. Only **RSI exhaustion reversal** has an interval that excludes zero:
buy RSI(14) < 30, sell > 70, target 260 points, stop 60 points.

## Live confirmation: `XTRD_RSI_v4.00_Gold.mq5`, run `46302885253`
| Metric | Value |
|---|---|
| Trades | 59 (cooldown 120 s, 3 positions, 600 s cap) |
| Winners | 9 (15.25 %) |
| Average win / loss | **+2.68 / −0.66 USD** (4:1) |
| Gross profit / loss | +24.09 / −33.00 |
| Net | −8.96 |

The win/loss structure you asked for exists here: winners are four times the losers. The count is
what kills it — 15.25 % against the 12.0 % gross break-even is a +3.25 point margin, but the 26-point
spread costs 0.26 USD per trade against a gross edge of 0.11 USD.

## Correction of an earlier claim
I said a cent account would flip the result to PF 1.75. That was wrong: returns are scale invariant,
and a cent account keeps the same spread in points. Only a **smaller spread in points** (Raw/ECN
style: ~5–10 points spread + ~6 points commission ≈ 16 points effective) or a **bigger gross edge**
changes the sign. At 16 points the same configuration is +5.3 points per trade.

## Cost thresholds, in points
| Account type | effective cost | RSI net per trade |
|---|---|---|
| JustMarkets Standard | 26 | −4.7 |
| Raw / ECN | ~16 | **+5.3** |
| Zero-spread + commission | ~10 | **+11.3** |
