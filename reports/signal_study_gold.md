# Is the OMIGA impulse signal tradeable on gold? Measured, not guessed

Harness: `tools/SignalStudy_v2.mq5`, run `46292399075`, XAUUSD.m, 1 month of real ticks
(2026.10.29 → 2026.11.27, 12,289,007 ticks). 2,928 non-overlapping samples, 600 s each.
For every sample the harness records the **first-passage time** to ±20/40/60/80/120/160/200/260
points, so the outcome of any (target, stop) rule can be replayed offline — order of hits included.
Spread (26 pts) is subtracted from every result.

## Result 1 — every (target, stop) pair loses
| Target | Stop | EV per trade | win rate |
|---|---|---|---|
| 260 | 20 | **−16.0 pts** (best of 64) | 10.9 % |
| 200 | 20 | −16.7 | 13.4 % |
| 120 | 20 | −17.2 | 20.7 % |
| 60 | 20 | −19.8 | 32.8 % |
| 60 | 80 | −27.1 | 56.4 % |
| 40 | 80 | −28.1 | 64.9 % |

95 % confidence interval of the best pair: **[−19.1, −12.9] points** → significantly negative.
Mean result at a 600 s time exit, after spread: **−25.4 pts** — i.e. the average trade keeps
exactly the spread and nothing else.

## Result 2 — reversing the signal does not help
Fading the same triggers (mean-reversion instead of continuation): **0 of 64** (target, stop) pairs
positive, best −17.4 pts.

## Result 3 — no session / score / impulse filter rescues it
Best-of-64 within each hour, |move| bucket, score bucket and imbalance bucket: all negative except
four hour buckets (+0.8, +5.6, +23.1, +12.7 pts with n ≈ 130 each). That is 1,536 tested
combinations; with a standard error of ~8 pts per bucket those four are selection noise, not edge.

## Consequence for "catching all 36,000 rejected signals"
81,004 candidate signals per month × −0.16 to −0.26 USD (0.01 lot) = **−13,000 to −21,000 USD**.
The account is 10 USD. Catching more of these signals multiplies the loss, not the profit.
The 36,509 "would-be winners" are real, but they are 45 % of a population whose average trade is
negative by the spread: 45 % winners of +26 pts against 55 % losers of −60 pts.

## What a bot needs to survive here
Gross drift per trade must exceed the spread: **> +26 points** on gold before any exit rule.
Measured drift of this engine: ~0. That is the number to fix — not the filters.
