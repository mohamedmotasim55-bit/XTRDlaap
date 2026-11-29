# First profitable configuration: +190 % over six months of real gold ticks

`XTRD_RSI_v5.00_Horizon.mq5`, XAUUSD.m, 180 days, real ticks, 26-30 point spread, 15 ms execution,
0.01 lot, no commission.

| Run | Configuration | Trades | Win rate | PF | Avg win | Avg loss | Net | Max DD |
|---|---|---|---|---|---|---|---|---|
| `46308949343` | **TP 800 / SL 800, 4 h cap, 1 entry per 4 h** | 656 | 52.4 % | **1.07** | +7.99 | −8.20 | **+190.17** | 68.7 % |
| `46311795363` | + break-even 300, trail 250 after 400 | 656 | **61.6 %** | **1.10** | +3.85 | −5.64 | +137.09 | **64.6 %** |
| `46310827521` | TP 800 / SL 600 | 656 | 45.0 % | 1.05 | – | – | +116.91 | 68.0 % |
| `46310829902` | TP 600 / SL 600 | 656 | 51.1 % | 1.04 | – | – | +76.98 | 60.7 % |
| `46310832211` | TP 1000 / SL 800 | 656 | 46.0 % | 1.01 | – | – | +42.12 | 95.0 % |
| `46309863258` | TP 1200 / SL 600 | 656 | 35.8 % | 1.01 | – | – | +13.32 | 98.6 % |
| `46309865411` | entry every 2 h (density) | 454 | 49.1 % | 0.95 | – | – | −100.17 | 100 % |
| `46309867580` | RSI 25/75 | 170 | 45.9 % | 0.86 | – | – | −100.21 | 100 % |
| `46311792918` | break-even 300 only | 288 | 38.5 % | 0.85 | – | – | −100.32 | 100 % |

## The study predicted it, the tester paid it
The 180-day horizon study (`46308012055`) measured RSI exhaustion at a four-hour horizon,
TP 800 / SL 800:

```
gross edge           +62.6 points per trade   95 % CI [+2.0, +123.3]
minus 26-point spread  +36.6 points per trade
tester result         +190.17 USD / 656 trades = +29.0 points per trade
```
Predicted 36.6, realised 29.0. The gap is slippage and the fills the study could not model.

## What all of this rejects
- **Density does not pay here.** One entry every two hours instead of four doubles the trade count
  and destroys the account (PF 0.95): the edge lives in rare extremes, and the extra trades are
  the ones that carry no edge.
- **A pure break-even stop kills it** (PF 0.85). Winners need room; moving the stop to entry at
  300 points converts them into scratches.
- **Asymmetric geometry is worse.** 1200/600, 1000/800, 800/600 and 600/600 all lose to symmetric
  800/800. The edge is symmetric, so the payoff must be too.
- **The trailing stop only helps when it starts late.** Trail 250 after +400 raises the win rate
  from 52.4 % to 61.6 % and PF from 1.07 to 1.10 while lowering drawdown — but it also cuts the
  average win from 7.99 to 3.85 and the net from 190 to 137.

## A ten-dollar account cannot hold this
Run `46308951698`, same code, deposit 10 USD: two trades, both stopped, account gone.
An 800-point stop at the minimum 0.01 lot risks 8 USD. The minimum viable deposit for this
configuration is 100 USD, which is what the profitable run used.

## Honest limits
- 656 trades, PF 1.07-1.10 — a thin edge that depends on the gold trend regime of these six months.
- Drawdown 64-68 % is far too high for real money at 0.01 lot on 100 USD.
- Next lever for both: risk-normalised sizing once the deposit allows smaller steps, and joining
  the four-hour tick families (BURST +16.2 pts, PERSIST +14.6 pts at the 10-minute horizon) as a
  second, independent stream.
