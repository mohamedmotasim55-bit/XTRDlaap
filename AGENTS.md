# XTRDlaap — MT5 test lab (XAUUSD.m, 1 year of real ticks)

## Hard rules (owner)
1. One EA at a time, delivered verbatim. Run **1 month** unless told otherwise.
2. Deposit **10 USD**, leverage 1:3000, JustMarkets-Demo, Model=4 real ticks, ExecutionMode=15 ms.
3. Never change EA logic. Only repairs that make it compile or run at all, each disclosed.
4. Every answer ships tester numbers **and** the audited count of winning setups the EA rejected,
   produced by a separate diagnostic EA in `tools/`.

## Environment (measured)
- **XAUUSD.m** — 2 digits, point 0.01, contract 100 oz. 0.01 lot = 1 oz.
- Spread: 26 pts constant, max 60 seen in a month → 0.26 USD round turn per 0.01 lot.
- 0.01 lot with an 80-point stop = **0.80 USD risk = 8 % of a 10 USD account**.
- Year data: 86,513,654 ticks, 2025.11.29 → 2026.11.29, cache `mt5data-XAUUSD.m-365-v2` (438 MB).

## Workflows
- `dataprep.yml` — `-f symbol=XAUUSD.m -f window_days=365 -f download_ticks=true`.
- `backtest.yml` — `-f ea=<Name>` (root or `tools/`); artifacts: report, compile.log, metrics.json,
  symbols.csv and every `Common\Files\*.csv`.

## State (2026-11-29)
- GBPJPY lab purged again (caches, artifacts, reports). GBPJPY EAs stay in git history only.
- Verified: LabSmoke on gold, 12.29 M ticks, 100 % history quality, 0 trades.
