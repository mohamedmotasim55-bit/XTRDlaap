# Density ceiling on gold: how many trades can 10 USD carry?

`XTRD_HFT_v3.00_Density.mq5` · run `46294438376` · XAUUSD.m · 1 month real ticks (12,289,007)
No indicators: 5-tick imbalance + 1-point impulse, 200 ms cooldown, 30/30 target-stop, 30 s time
exit, up to 5 simultaneous positions, 0.01 lot each.

## Result
| Metric | Value |
|---|---|
| Trades | **44** (in 30 days) |
| Winners | 8 (18.2 %) |
| Net | **−9.11 USD** (−91 %) |
| Average hold | **4 seconds** |
| Avg win / avg loss | 0.32 / −0.32 |
| Max drawdown | 9.42 (94.2 %) |
| Spread paid | 44 × 0.26 = **11.44 USD** |
| Gross loss | −11.69 USD |

The gross profit (2.58) is smaller than the spread bill (11.44). Every entry opens 26 points
behind: buy at ask, and the bid has to travel 26 points before the position is flat.

## Why density is not the lever
- A 30-point stop and a 30-point target are both *inside* the 26-point spread. The stop is reached
  by the spread itself before price moves. Win rate collapses to 18 %.
- 44 trades were enough to destroy 91 % of a 10 USD account. More trades per day would have done it
  in hours, not weeks.

## The arithmetic for 35,000 winning trades
| Item | Value |
|---|---|
| Round-turn cost, 0.01 lot (minimum) | 0.26 USD |
| 35,000 trades | **9,100 USD** in spread alone |
| Trades needed at a 50 % win rate for 35,000 winners | ≥ 70,000 → **18,200 USD** |
| Account | 10 USD |

So the target is 910× the account in transaction costs before any edge is even considered. No
placement, no filter, no exit rule changes that: it is capital, not code.

## Minimum viable geometry on this broker
- Stop ≥ 60 points (2.3× spread), target ≥ 90 points, holding minutes not seconds.
- Frequency at that geometry: a few trades per day, not thousands.
- And still: gross drift per trade must exceed +26 points. Measured drift of the tick-imbalance
  family: ~0 (`reports/signal_study_gold.md`).
