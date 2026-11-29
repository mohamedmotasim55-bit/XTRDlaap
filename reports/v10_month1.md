# Gold_MasterQuant_v10 — 1 month, 10 USD, real ticks

Run `46265991058` · XAUUSD.m M1 · Model=4 · 12,289,007 ticks · 2026.10.29 → 2026.11.28 · exec 15 ms

| Metric | Value |
|---|---|
| Net | **−8.90 USD** (balance 1.10) |
| Trades | 22 (long 9 / short 13) |
| Win rate | **22.7 %** (5 / 22) |
| Profit factor | **0.20** |
| Gross profit / loss | +2.22 / −11.12 |
| Avg win / avg loss | +0.44 / −0.65 |
| Break-even WR for that geometry | **59.6 %** |
| Max equity DD | 89.6 % |
| Avg holding | 18 s (max 1 min 56 s) |

## Rejected-signal audit (run `46267410775`, shadow replica of the same logic)

9,498 candidate setups (rubber-band ≥ 65 pts + snap-back ≥ 12 pts) in the month:

| Class | n | would-be wins | WR | net points |
|---|---|---|---|---|
| filtered by bias only | 1,090 | 448 | 41.1 % | −19,589 |
| filtered by RSI only | 3,088 | 1,238 | 40.1 % | −58,780 |
| filtered by bias + RSI | 4,824 | 1,955 | 40.5 % | −84,309 |
| blocked at execution (busy) | 1 | 0 | 0 % | −68 |
| taken (shadow) | 495 | 187 | 37.8 % | −11,274 |

**Winning setups rejected: 3,641 of 9,002 (40.4 %)** — but the same 9,002 signals net −162,678 points
(−$1,626 at 0.01 lot). The filters were not the leak; they were the only thing limiting the damage.

Caveat: the shadow ignores the equity-based 12 % daily stop, so its trade count (495) is far above
the tester's 22. P&L numbers come from the tester; the audit is used only for win/loss ratios.
