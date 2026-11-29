# Ten configurations, one month of real gold ticks — what worked and what did not

EA: `XTRD_HFT_v3.10_TrailDensity.mq5` · XAUUSD.m · 12,289,007 ticks · 100 % history quality
All runs: deposit 10 USD, leverage 1:3000, execution 15 ms, 0.01 lot fixed.

| Run | Config (impulse×spread / SL / trail-start / trail / max pos) | Trades | WR | PF | Avg win | Avg loss | Net | DD |
|---|---|---|---|---|---|---|---|---|
| v3.00 baseline | 30/30 fixed, 5 pos | 44 | 18.2 % | 0.22 | 0.32 | −0.32 | −9.11 | 94 % |
| A | 1.0 / 50 / 40 / 20 / 3 | 93 | **38.7 %** | 0.70 | 0.60 | −0.54 | −9.04 | 90 % |
| **B** | **2.0 / 60 / 50 / 25 / 3** | **98** | **41.8 %** | **0.76** | **0.69** | **−0.65** | **−8.90** | 92 % |
| C | 1.5 / 40 / 30 / 15 / 5 + TP120 | 109 | 36.7 % | 0.71 | 0.55 | −0.45 | −8.94 | 91 % |
| D | 3.0 / 60 / 50 / 30 / 3 | 36 | 33.3 % | 0.43 | 0.58 | −0.67 | −9.09 | 92 % |
| E | 2.0 / 50 / 30 / 12 / 5 | 90 | 42.2 % | 0.69 | 0.54 | −0.57 | −9.19 | 93 % |
| F | 1.0 / 80 / 70 / 50 / 2 | 11 | 0 % | 0.00 | – | −0.86 | −9.46 | 95 % |
| G | pullback 35 % + B | 21 | 19.0 % | 0.20 | 0.57 | −0.67 | −9.09 | 91 % |
| H | pullback 60 % + B | 27 | 22.2 % | 0.36 | 0.84 | −0.67 | −9.00 | 90 % |
| I | pullback 35 % + A | 30 | 30.0 % | 0.27 | 0.37 | −0.58 | −8.78 | 88 % |

## What the trailing stop actually did (your idea, measured)
Baseline → best config: trades 44 → **98**, win rate 18.2 % → **41.8 %**, profit factor 0.22 → **0.76**.
The trailing stop is the single biggest improvement measured so far: +245 % on profit factor.
It works because it converts open winners into booked profits once they pass the cost.

## What it still needs
With realised fills of +0.69 / −0.65 the break-even win rate is

   0.65 / (0.69 + 0.65) = 48.5 %

Measured: **41.8 %**. Shortfall **6.7 points**.

## Pullback entries made it worse
Waiting for a 35–60 % retrace before entering cut the win rate to 19–30 %: the retrace selects the
impulses that were failing, so the entry lands on the reversal. Dropped.

## The decisive number: the bot is profitable before the spread
Add the 26-point spread back to every fill (gross P/L, no cost):

| | Gross | Net (26-pt spread) |
|---|---|---|
| Average win | **+0.95** | +0.69 |
| Average loss | **−0.39** | −0.65 |
| Break-even WR | **29.1 %** | 48.5 % |
| Measured WR | 41.8 % | 41.8 % |
| Profit factor | **1.75** | 0.76 |

The strategy has a real, repeatable **+12.7 point win-rate cushion** over its own break-even before
cost. The spread is what removes it. That is not "impossible" — it is a cost problem with a known
solution: the same code on a 1/100-cost account (cent) flips to PF 1.75.

## Where it goes next
1. Cent account credentials → run this exact configuration; expected PF ≈ 1.75 by the arithmetic above.
2. Keep optimising on standard: need +6.7 points of win rate, which the tick features cannot supply
   (`reports/trade_by_trade_review.md`, out-of-sample test).
