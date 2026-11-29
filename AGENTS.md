# AGENTS.md — repository memory

## Purpose
MT5 backtest laboratory. **No strategies or bots live here.** The owner supplies one EA
file at a time; only that EA is tested.

## Infrastructure
- `.github/workflows/backtest.yml` — installs JustMarkets MT5 on `windows-latest`, compiles
  the EA (the job fails on any compile error), runs the Strategy Tester, uploads artifacts.
- `.github/workflows/dataprep.yml` — downloads / caches one year of real ticks.
- `tools/` — `SymbolScan.mq5`, `DataPrep.mq5`, `mql5_lint.py`, `analyze_backtest.py`,
  `parse_tester_log.py`.

## How to run a backtest
```
gh workflow run backtest.yml --ref <branch> -f ea=<EAName> -f deposit=<usd> -f days=<n> -f tag=<label>
```
The EA must sit in the repository root as `<EAName>.mq5`.

## Locked test conditions
- JustMarkets, Standard account, no commission, spread ≈ 26 points, point = 0.01
- XAUUSD.m, M1, Model=4 (real ticks), ExecutionMode=15 ms, Leverage 1:3000
- Verified data: 2025.11.24 → 2026.11.24, 85,471,198 real ticks

## Rules
- Never modify the owner's EA beyond fixing trivial compile errors.
- Never enable a min-lot override or raise risk without explicit approval.
- Run only the EA the owner names.
- Start from zero on every new request: no strategy, parameter or conclusion is inherited
  from a previous session.

## Safety net
- Tag `pre-reset-2026-11-22` holds every previous strategy/experiment before the purge;
  `git show pre-reset-2026-11-22:<path>` retrieves anything if the owner asks.
