# Lab data: GBPJPY.m, 5 months, real ticks

`dataprep` run `46279851795` · verification backtest `46280552482` (ea=LabSmoke, no orders)

| Item | Value |
|---|---|
| Window | 2026.07.01 → 2026.11.28 (150 days) |
| Bars (M1) | 154,979 |
| Ticks | **40,932,902** |
| History quality | **100 % real ticks** |
| Digits / point | 3 / 0.001 |
| Spread min / avg / max | 21 / **32.2** / 425 points |
| Price range | 206.875 → 219.603 (open 215.353, close 208.936) |
| Cache | `mt5data-GBPJPY.m-150-v2`, 189 MB |

Spread by server hour (points): 00 → 222, 01 → 138, 02 → 33, 03–21 → 28.3–29.7,
22 → 41, 23 → 44.

Implication: with a 0.01 lot the round turn costs ≈ $0.64 at the 32-point average spread, so
any strategy must clear more than that per trade before commission (there is none).
