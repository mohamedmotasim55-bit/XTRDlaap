#!/usr/bin/env python3
"""Print the hourly XAUUSD liquidity x-ray produced by MarketXray.mq5.

Usage: python market_xray.py market_xray.csv
"""
from __future__ import annotations

import argparse
import csv
import sys


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("csv_path")
    args = ap.parse_args()

    with open(args.csv_path, newline="", encoding="utf-8-sig") as fh:
        rows = [r for r in csv.DictReader(fh) if r.get("hour", "").strip() != ""]

    def f(row, key):
        try:
            return float(row[key])
        except (KeyError, ValueError):
            return 0.0

    print("=" * 84)
    print("XAUUSD.m HOURLY X-RAY  (server time, points)")
    print("=" * 84)
    print(f"{'Hour':>4} {'Spread(M1)':>11} {'Spread(tick)':>13} {'MaxTick':>9} "
          f"{'M1 Range':>9} {'Range/Spr':>10} {'Verdict':>12}")
    print("-" * 84)

    good = []
    for row in rows:
        hour = int(row["hour"])
        spr = f(row, "avg_spread_m1")
        tick = f(row, "avg_spread_tick")
        mx = f(row, "max_spread_tick")
        rng = f(row, "avg_range_m1")
        ratio = f(row, "ratio_range_spread")
        if ratio >= 4.0:
            verdict = "EXCELLENT"
            good.append(hour)
        elif ratio >= 2.5:
            verdict = "GOOD"
            good.append(hour)
        elif ratio >= 1.5:
            verdict = "MARGINAL"
        else:
            verdict = "DEAD"
        print(f"{hour:>4} {spr:>11.2f} {tick:>13.2f} {mx:>9.2f} {rng:>9.2f} "
              f"{ratio:>10.2f} {verdict:>12}")

    print("-" * 84)
    if good:
        print(f"Hours with Range/Spread >= 2.5 : {', '.join(f'{h:02d}' for h in sorted(good))}")
    else:
        print("No hour reaches a 2.5 range/spread ratio.")
    best = max(rows, key=lambda r: f(r, "ratio_range_spread"), default=None)
    if best:
        print(f"Best hour: {int(best['hour']):02d}:00  ratio={f(best, 'ratio_range_spread'):.2f}  "
              f"range={f(best, 'avg_range_m1'):.2f}  spread={f(best, 'avg_spread_m1'):.2f}")
    print("=" * 84)
    return 0


if __name__ == "__main__":
    sys.exit(main())
