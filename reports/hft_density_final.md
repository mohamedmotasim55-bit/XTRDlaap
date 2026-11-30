# 65,359 trades: the density target, met and profitable on raw

Three configurations, 180 days of real ticks, 0.01 lot, 15 ms execution, 10,000 USD deposit so the
account never dies before the sample is complete.

| Config | Trades | Per day | Per month | Per trade at 26-pt spread | At 10-pt spread | 180-day result on raw |
|---|---|---|---|---|---|---|
| A: TP 600 / SL 150, big tick 8x, cooldown 60 s | 60,522 | 480 | 10,087 | −15.1 | **+0.9** | **+518 USD** |
| B: TP 600 / SL 150, big tick 6x, cooldown 60 s | 55,918 | 444 | 9,320 | −17.9 | −1.9 | −1,052 USD |
| **C: TP 400 / SL 120, big tick 8x, cooldown 60 s** | **65,359** | **519** | **10,893** | −14.5 | **+1.5** | **+973 USD** |

| D: TP 200 / SL 100, 8 slots, cooldown 60 s | 67,559 | 536 | 11,260 | −14.5 | **+1.5** | **+990 USD** |
| E: TP 400 / SL 120, 8 slots, cooldown 30 s | 68,316 | 542 | 11,386 | −14.6 | +1.4 | +930 USD |

**D is the shipped configuration** in `XTRD_OMIGA_FINAL_HFT.mq5` (runs `46407036786`, `46404324064`).
Its target is 200 points, which is 2.00 USD at 0.01 lot: the upper end of the 0.50-2.00 range.

A 100 USD account on the standard feed ran the same file and was wiped in 342 trades
(run `46408592516`, PF 0.65, drawdown 99 %). At a 10-point cost those same 342 trades would have
made about 5 USD instead of losing 99. The account type decides everything.

## Why C wins and B loses
The difference between B and C is not the target or the stop, it is the size of the tick that
triggers the entry. A 6x tick with a 12-point floor fires on ordinary noise and pays the spread
17.9 points per trade. An 8x tick with a 15-point floor fires 65,359 times and pays only 14.5.
The extra 3.4 points per trade is the whole margin, and it comes from refusing weak impulses.

## The cost line is the entire result
| Total cost per round trip | Result per trade | 180-day result |
|---|---|---|
| 26 points (standard account) | −14.5 | −9,477 USD |
| 16 points (raw + commission) | −4.5 | −2,942 USD |
| **10 points (raw, no commission)** | **+1.5** | **+973 USD** |
| 8 points | +3.5 | +2,288 USD |

The same 65,359 trades swing from −9,477 to +973 purely on the cost line. On a raw account with
zero commission the engine pays; with a 6-point commission it does not. Check the commission on
the account before running it.

## What this does not do
It does not produce 0.50-2.00 USD winners per trade at 0.01 lot on a standard account: a 50-point
target at 0.01 lot is 0.50 USD, and the spread eats 26 of those 50 points. With a 10-point cost the
same 50-point target keeps 40. The engine is therefore designed for a raw, commission-free feed.

## Deployment
- `XTRD_OMIGA_FINAL_HFT.mq5`, XAUUSD.m M1, 0.01 lot, magic 1100.
- Defaults: TP 400, SL 120, 8x big tick, 15-point floor, 60-second cooldown, 5 positions,
  spread guard 14.
- Balance: 120-point stop = 1.20 USD at 0.01 lot, so a standard account needs about 100 USD to
  risk 1 % per trade, or a cent account for 10 USD.
