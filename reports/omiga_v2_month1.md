# XTRD_OMIGA_HFT_v2.00_GBPJPY — 1 month, 10 USD, real ticks

GBPJPY.m · M1 · Model=4 · 8,387,920 ticks · 2026.10.29 → 2026.11.27 · exec 15 ms · 1:3000

## Repair needed to compile
`Clamp()` is not an MQL5 function but the EA calls it on lines 312, 329, 408 → 20 compiler errors.
Added a one-line helper `double Clamp(double v,double lo,double hi)`. No logic touched.

## Run A — EA as delivered (`InpEnableTrading=true` only)
**0 trades.** Risk budget = 0.5 % × $10 = **$0.05**; the smallest possible risk on GBPJPY
(0.01 lot × 80-point stop) = **$0.52**. `CalcLot()` returns 0 → every entry is refused:
`Entry skipped: broker minimum lot exceeds risk budget`.

## Run B — inputs scaled to the account (risk 10 %, daily 50 %, peak DD 85 %)

| Metric | Value |
|---|---|
| Net | **−5.19 USD** |
| Trades | 29 |
| Win rate | **27.6 %** (8 / 29) |
| Profit factor | 0.16 |
| Gross profit / loss | +1.02 / −6.21 |
| Largest win | 0.30 (= the $0.30 net-target cap) |
| Avg win | 0.13 |
| Avg holding | 2 min 37 s (max 3:01 = the 180 s timer) |
| Max DD | 51.9 % |

Geometry: max possible win $0.30 vs stop $0.52 → the EA needs 63 % wins; it produced 27.6 %.

## Rejected signals
Journal: **1,002,074** `Entry skipped` events between 2026.11.02 and 2026.11.12 before the account
hit the drawdown halt. Shadow replay (`tools/RejectAudit_OMIGA_v2.mq5`, run `46283066169`) collapses
that tick flood into **14,525 distinct opportunities**:

| Engine | signals | would-be wins | WR | shadow net |
|---|---|---|---|---|
| 1 SweepReversal | 8,127 | 1,797 | 22.1 % | −1,365.80 |
| 4 MeanReversion | 5,752 | 1,580 | 27.5 % | −975.39 |
| 3 VolatilityBurst | 489 | 158 | 32.3 % | −88.84 |
| 0 MicroMomentum | 155 | 45 | 29.0 % | −33.00 |
| 2 MicroPullback | 2 | 0 | 0 % | −0.78 |
| **total** | **14,525** | **3,580 (24.6 %)** | | **−2,463.81** |

So 3,580 of the refused signals would have closed green — but the refused stream is net negative
by a wide margin. Widening the risk budget does not recover the account; it accelerates the decay.

## Cost reality (correction of an earlier note)
0.01 lot GBPJPY = 1,000 GBP → 1 point (0.001) = 1 JPY ≈ **$0.0064**. The 32-point average spread
therefore costs ≈ **$0.21** round turn, not $0.64 as I said before. The EA's own estimate of
$0.16 + $0.03 slippage is therefore realistic.
