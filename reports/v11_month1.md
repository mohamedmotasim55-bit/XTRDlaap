# Gold_MomentumNeural_v11 — 1 month, 10 USD, real ticks

Run `46275356941` · XAUUSD.m M1 · Model=4 · 12,289,007 ticks · 2026.10.29 → 2026.11.28 · exec 15 ms

| Metric | Value |
|---|---|
| Net | **−9.19 USD** (balance 0.81) |
| Trades | 50 (long 25 / short 25) |
| Win rate | **34.0 %** (17 / 50) |
| Profit factor | **0.43** |
| Gross profit / loss | +7.02 / −16.21 |
| Avg win / avg loss | +0.41 / −0.49 |
| Break-even WR needed | **54.4 %** |
| Max equity DD | 92.4 % |

## Two minimal repairs were required (no logic touched)
1. **Compile**: `atrM1 / point`, `emaFast > emaSlow` used arrays without an index → 5 errors.
   Now `atrM1[0]`, `emaFast[0]`, `emaSlow[0]`.
2. **Runtime**: `double tickBids[]` was never allocated, so the very first tick raised
   `array out of range in 'Gold_MomentumNeural_v11.mq5' (113,13)` → `OnTester critical error`,
   0 trades. Added `ArrayResize(tickBids, 64)` in `OnInit`.

## Rejected-signal audit (run `46276344837`)

11,623 distinct opportunities (≥ 120 s apart) where the score reached ≥ 45:

| Gate | opportunities | would-be wins | WR | net points |
|---|---|---|---|---|
| score < 80 (components missing) | 9,286 | 2,735 | 29.5 % | −163,882 |
| 20 s cooldown | 880 | 237 | 26.9 % | −17,947 |
| session guard | 211 | 73 | 34.6 % | −3,372 |
| position busy | 156 | 44 | 28.2 % | −2,866 |
| spread > 32 | 6 | 0 | 0 % | −350 |
| ATR < 1.4 × spread | 3 | 1 | 33.3 % | −61 |
| taken (shadow) | 1,081 | 312 | 28.9 % | −17,822 |

**Winning setups rejected: 3,090** (3,402 wins in total − 312 the bot would have taken).
Fully de-duplicated at tick level the raw count is 25,187.

The spread gate is the only filter with a perfect record (0 wins out of 6). Every other gate
rejects winners and losers at the same 29–35 % rate, i.e. none of them separates edge.
