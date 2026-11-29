# XTRD_OMIGA_HFT_v2.10_GBPJPY — 1 month, 10 USD, 1:3000, real ticks

GBPJPY.m · M1 · Model=4 (every tick based on real ticks) · 8,387,920 ticks · 100 % history quality
Window 2026.10.29 → 2026.11.27 · exec 15 ms · deposit 10 USD · leverage 1:3000
Run: EA `46285558318` (verbatim code + `InpEnableTrading=true` only) · audit `46287007124`

## Tester result (MT5, real recorded ticks)

| Metric | Value |
|---|---|
| Net profit | **−2.33 USD** (10.00 → 7.67) |
| Total trades | 12 (5 short, 0 short winners) |
| Win rate | **8.3 %** (1 / 12) |
| Profit factor | 0.08 |
| Gross profit / loss | +0.21 / −2.54 |
| Largest win | 0.21 |
| Average win / loss | 0.21 / −0.23 |
| Average holding | 1 min 30 s (hard cap 90 s) |
| Max drawdown | 2.33 (23.3 %) → peak-DD halt (20 %) reached |

Nothing hit the $0.30 target; every exit came from the 90-second timer or the stop.

## Rejected / missed signals (shadow replay of the same engine)

5,721 distinct candidates in the month; the EA traded 10 of them (shadow), refused 5,711:

| Class | signals | would have won | WR | hypothetical net |
|---|---|---|---|---|
| **traded** | 10 | 0 | 0.0 % | −2.11 |
| refused — halted (daily loss / 20 % peak DD) | 5,705 | 561 | 9.8 % | −2,064.49 |
| refused — 1 s signal cooldown | 5 | 0 | 0 % | −1.22 |
| refused — spread > 35 pts | 1 | 0 | 0 % | −1.29 |
| **total** | **5,721** | **561 (9.8 %)** | | **−2,069** |

**561 signals would have closed green.** But the whole refused population is 9.8 % winners and
loses four times what the traded set lost, so the gates were not the leak — the signal is.

## Robustness of the same idea across months (v2.00 identical engine family)
| Month | Net | Trades | PF | Max DD |
|---|---|---|---|---|
| 2026.08 | −5.07 | 36 | 0.37 | 51.6 % |
| 2026.09 | −5.06 | 27 | 0.17 | 50.6 % |
| 2026.10/11 | −5.19 | 29 | 0.16 | 51.9 % |

Three independent months, the same outcome: the account halves.
