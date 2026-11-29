# Gold lab restored: XAUUSD.m, 1 full year, real ticks

dataprep run `46288139138` · verification backtest `46289036909` (ea=LabSmoke, places no orders)

## Download (straight from MT5, no transformation)
| Item | Value |
|---|---|
| Window | 2025.11.29 → 2026.11.29 (365 days) |
| Ticks downloaded | **86,513,654** |
| Cache | `mt5data-XAUUSD.m-365-v2` — 437.8 MB (bases + Tester) |
| Rates | M1 100k bars, M5 100k, M15 100k, M30 85,198, H1 44,560, H4 13,106, D1 3,820 |

## Tester verification, 1 month slice (2026.10.29 → 2026.11.27)
```
XAUUSD.m · digits 2 · point 0.01
Ticks             12,289,007
Bars              29,965
History Quality   100% real ticks
Price             open 4067.82 → close 3651.75, range 3426.63 … 4148.47
Spread            min 26 / avg 26.0 / max 60  points  (0.26 / 0.26 / 0.60 USD)
```
Spread by hour: 26.0 in every hour; the widest tick seen in the month was 60 points.
On this broker the gold spread is therefore effectively a constant 26 points with rare
widening — unlike GBPJPY, which moved between 21 and 425.

## What is real and what is configured
- Real: every bid/ask tick, every spread value, the price path, the volume of ticks.
- Configured (not data): deposit 10 USD, leverage 1:3000, execution delay 15 ms, M1 chart.
