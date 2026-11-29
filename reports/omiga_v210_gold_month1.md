# XTRD_OMIGA_HFT_v2.10 — gold, 1 month, 10 USD, 1:3000

XAUUSD.m · M1 · Model=4 real ticks · 12,289,007 ticks · 100 % history quality
2026.10.29 → 2026.11.27 · exec 15 ms
Run `46290227798` (EA verbatim, inputs: `InpEnableTrading=true`, `InpSymbol=XAUUSD.m`)
Audit `46290235866` (shadow, no orders)

## Tester result
| Metric | Value |
|---|---|
| Net | **−2.52 USD** |
| Trades | 3 (2 short) |
| Winners | **0** |
| Largest / average loss | −0.90 / −0.84 |
| Average holding | **23 seconds** |
| Max drawdown | 2.52 (25.2 %) → peak-DD halt (20 %) |

All three entries were stopped out inside half a minute: the 80-point stop is 0.80 USD, and
0.01 lot of gold moves that far in seconds.

## Rejected signals
81,004 candidates in the month; 3 traded, 81,001 refused:

| Class | signals | would have won | WR | hypothetical |
|---|---|---|---|---|
| traded | 5 | 1 | 20 % | −3.26 |
| refused — halted (daily 10 % / peak 20 %) | 80,996 | 36,508 | 45.1 % | −17,750.18 |
| refused — 1 s cooldown | 3 | 0 | 0 % | −2.00 |

**36,509 of the refused signals would have closed green (45 %).** They still lose 3–4× what they
win per trade, because the winners are clipped by the 90-second timer while the losers run to the
80-point stop.

## Root cause specific to gold
`InpMinImpulsePoints = 5` points = **0.05 USD**, while the spread is **0.26 USD** (26 points).
The engine is armed by moves five times smaller than the cost of entering. On GBPJPY the same
input meant 0.03 USD against a 0.21 USD spread — same defect, same result.
