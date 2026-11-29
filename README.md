# MT5 Test Lab

A clean, single-purpose laboratory for testing **one** MetaTrader 5 Expert Advisor at a time
on real JustMarkets tick data. No strategies, no bots, no inherited code.

## How to test an EA

1. Put the EA in the repository root as `<Name>.mq5` (it must compile as-is).
2. Run:

```
gh workflow run backtest.yml \
  -f ea=<Name> \
  -f deposit=10 \
  -f days=30 \
  -f model=4 \
  -f execution_mode=15 \
  -f tag=<label> \
  -f symbol=GBPJPY.m
```

3. Download the artifacts:

```
gh run download <run-id> -D out
```

`out/backtest-<tag>/` contains:
- `compile.log` — MetaEditor output; the job fails on **any** compile error
- `backtest_report.htm` — full MT5 Strategy Tester report
- `metrics.json` — parsed summary (net profit, PF, WR, DD, per-strategy, per-exit reason)
- `symbols.csv` — symbol scan used to auto-detect the traded symbol

## Locked test conditions

| Item | Value |
|---|---|
| Broker | JustMarkets, Standard account, no commission |
| Symbol | GBPJPY.m (point 0.001, spread 21/32/425 pts min/avg/max) |
| Period / model | M1 / Model=4 — every tick based on real ticks |
| Leverage | 1:3000 |
| Execution | ExecutionMode=15 ms (stress mode) |
| Deposit | parameterised (default 10 USD) |

## Data

`dataprep.yml` downloads **5 months (150 days)** of real GBPJPY ticks and caches them, so every
test reuses the same data: 40,932,902 ticks, 2026.07.01 → 2026.11.28, 100 % history quality
(see `reports/lab_gbpjpy.md`). All XAUUSD caches, reports and EAs were deleted on 2026-11-29.

```
gh workflow run dataprep.yml -f symbol=GBPJPY.m -f window_days=150 -f download_ticks=true
```

## Rules

- The owner supplies one EA file at a time; **only that EA is tested**.
- The repository harness never modifies the EA beyond trivial compile fixes.
- No minimum-lot override, no risk increase, no extra inputs unless explicitly requested.
