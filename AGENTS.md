# XTRDlaap — MT5 test lab (GBPJPY.m)

## Hard rules (owner)
1. One EA at a time, delivered verbatim. Run it **1 month** unless told otherwise.
2. **Deposit 10 USD**, leverage 1:3000, JustMarkets-Demo, Model=4 real ticks, ExecutionMode=15 ms.
3. Never change the EA's logic. Only repairs that make it compile or run at all, each one
   disclosed in the answer (e.g. `ArrayResize` on an unallocated ring buffer).
4. Every answer must include the tester numbers **and** the audited count of winning setups the
   EA rejected — computed by a separate diagnostic EA in `tools/`, never by editing the strategy.

## Environment
- Symbol **GBPJPY.m** — 3 digits, point 0.001, contract 100 000.
- Measured on real ticks (2026.07.01 → 2026.11.28, 40.9 M ticks): avg spread **32.2 pts** (0.032),
  min 21, max 425. Session profile: 28.3–29.7 pts from 02:00 to 21:00; rollover spikes
  01:00 = 138 pts, 00:00 = 222 pts, 22:00 = 41, 23:00 = 44 (server time).
- Any EA must clear at least ~35 points of spread before it can be profitable at 0.01 lot.

## Workflows
- `dataprep.yml` — `-f symbol=GBPJPY.m -f window_days=150 -f download_ticks=true`; caches
  `C:\mt5\bases` + `C:\mt5\Tester` (189 MB). Coverage report lands as artifact `dataprep-<sym>-<d>d`.
- `backtest.yml` — `-f ea=<Name>`; EA may live at the root or in `tools/` (auto-copied).
  Artifacts: `backtest_report.htm`, `compile.log`, `metrics.json`, `symbols.csv`, plus every
  `Common\Files\*.csv`.
- Cache keys: `mt5-justmarkets-v2` (install), `mt5data-GBPJPY.m-150-v2` (ticks).

## GitHub CLI
`TOK=$(git remote get-url origin | sed -E 's#^https://([^@]+)@.*#\1#'); export GH_TOKEN="$TOK"`

## State (2026-11-29)
- Every XAUUSD artefact purged: 4 gold caches deleted, 211 run artifacts deleted, all gold EAs,
  reports and gold-specific audit tools removed from the tree (still in git history).
- `tools/` keeps: DataPrep.mq5, SymbolScan.mq5, LabSmoke.mq5 (data-flow verifier), python analysers.
- Verified: `LabSmoke` backtest on GBPJPY.m, 5 months, 100 % history quality, 0 trades.
