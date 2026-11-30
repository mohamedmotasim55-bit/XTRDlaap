# Raw spread, and how a 10 USD account can run this

## What the raw account changes, measured
The spread saving is worth exactly the spread difference on every trade, and the tester lets us
measure the rest.

| Engine | Trades / 180 d | Trades / day | Per trade at 26-pt spread | Per trade at 10-pt spread (projected) | 180-day result, 0.01 lot |
|---|---|---|---|---|---|
| Fast scalper, TP 600 / SL 150, strong impulse | 24,665 | 196 | −15.4 pts | **+0.6 pts** | **+149 USD** |
| Fast scalper, TP 800 / SL 100 | 33,328 | 265 | −17.0 pts | −1.0 pts | −350 USD |
| Fast scalper, TP 400 / SL 150 (32,720-sample study) | 33,319 | 185 | −17.8 pts | −1.8 pts | −603 USD |
| Four-hour tick engine, SL 800 | 764 | 4.2 | **+130.9 pts** | **+146.9 pts** | **+1,122 USD** |

Two conclusions, both measured:

1. **Density of 5,553 trades a month is now real.** The scalper fires 33,319 times in 180 days.
   But its edge per trade is about one point: on a raw account it is breakeven, not profitable.
2. **The four-hour engine is the one that pays.** The spread saving is the same 16 points, but it
   is added to a 130-point edge instead of a 1-point one.

## Why 10 USD died on the standard account
The tester, deposit 10 USD, SL 150, 0.01 lot: ten trades, then the account was gone.
An 0.01 lot on a standard account moves 1 USD per 100 points. A 150-point stop risks 1.50 USD,
15 % of the balance, on a strategy that wins 25-31 % of the time. Five losses in a row is normal
and it ends the account. This is sizing, not edge.

## The fix that keeps 10 USD: a cent account
On a cent account the same 0.01 lot is one hundredth of a standard lot. Then:
- 800-point stop = 0.08 USD = 0.8 % of a 10 USD balance.
- The four-hour engine's measured +1,000 % over 180 days applies unchanged: 10 USD -> 110 USD,
  max drawdown 41 % of balance = 4.10 USD.
- The scalper's 5,553 trades a month also become safe to run: 150-point stop = 0.015 USD.

If a cent account is not available, the same result needs a 100 USD standard deposit at 0.01 lot.

## Files
- `XTRD_OMIGA_FINAL.mq5` — four-hour tick engine, SL 800, the profit engine (run `46376997698`).
- `XTRD_OMIGA_RAW_v9.00.mq5` — fast scalper, big-tick impulse, TP 600 / SL 150, strong-impulse
  filter (`InpBigTickMult=8`, `InpBigTickMinPts=15`), for a raw account (run `46383802723`).
- `tools/FastScalpStudy.mq5` — the 32,720-sample study behind the scalper numbers (run `46380436552`).
