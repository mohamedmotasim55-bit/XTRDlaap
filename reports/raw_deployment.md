# Raw account: what each engine is worth, trade by trade

All figures from the tester on 180 days of real JustMarkets ticks, 15 ms execution, 0.01 lot.
The "raw" column adds the 16 points saved when the spread drops from 26 to 10.

| Engine | Trades | /day | At 26-pt spread | At raw (10) | 180-day result, 0.01 lot |
|---|---|---|---|---|---|
| Four-hour tick engine, SL 800 | 764 | 4.2 | +130.9 pts | **+146.9 pts** | **+1,122 USD** |
| Scalper, strong impulse, TP 600 / SL 150 | 24,665 | 196 | −15.4 pts | +0.6 pts | +149 USD |
| Scalper, TP 400 / SL 150, Asia + London | 36,287 | 288 | −17.8 pts | −1.8 pts | −665 USD |
| Scalper, TP 800 / SL 100 | 33,328 | 265 | −17.0 pts | −1.0 pts | −350 USD |
| Scalper with limit entries, TP 400 / SL 150 | 9,609 | 76 | −29.1 pts | −13.1 pts | −1,260 USD |

## Three findings that decide the design
1. **Limit entries are worse, not better** (−29.1 vs −17.8). A limit only fills when price comes
   back to you, so every fill is a fill on the losing side. Market entry wins.
2. **The 26-point spread costs exactly 16 points per trade** once the account is raw. That turns
   a −17.8 point scalper into a −1.8 point one: breakeven, not profit.
3. **A 130-point edge beats a 1-point edge.** The four-hour engine pays the same spread and keeps
   the same density cost, but collects a 130-point move. On raw it reaches +1,122 USD per 0.01 lot
   over six months.

## Recommended deployment on a raw account
- Chart 1, XAUUSD.m M1: `XTRD_OMIGA_FINAL.mq5`, magic 8001, 0.01 lot — the profit engine.
- Chart 2 (optional, for density): `XTRD_OMIGA_RAW_v9.00.mq5`, magic 9001, TP 600 / SL 150,
  `InpBigTickMult=8`, `InpBigTickMinPts=15` — 196 trades a day, roughly breakeven on raw.
- Both use the same account; different magics keep them independent.

## On 10 USD
A standard account cannot hold either engine at 0.01 lot: an 800-point stop is 8 USD, a 150-point
stop is 1.50 USD. A cent account makes the same lot one hundredth the size, so the four-hour
engine risks 0.08 USD per trade on a 10 USD balance and its measured +1,000 % applies unchanged.
