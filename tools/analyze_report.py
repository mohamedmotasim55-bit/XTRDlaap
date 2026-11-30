#!/usr/bin/env python3
"""Parse an MT5 Strategy Tester HTML report and print a deep summary.

Usage: python analyze_report.py <report.htm> [--json out.json]
"""
from __future__ import annotations

import argparse
import html
import json
import re
import sys
from collections import defaultdict
from datetime import datetime


def read_report(path: str) -> str:
    raw = open(path, "rb").read()
    for enc in ("utf-16", "utf-8-sig", "cp1252", "utf-8"):
        try:
            return raw.decode(enc)
        except UnicodeDecodeError:
            continue
    return raw.decode("latin-1", errors="replace")


def table_rows(doc: str) -> list[list[str]]:
    out = []
    for tr in re.findall(r"<tr[^>]*>(.*?)</tr>", doc, flags=re.S | re.I):
        cells = re.findall(r"<t[dh][^>]*>(.*?)</t[dh]>", tr, flags=re.S | re.I)
        if not cells:
            continue
        clean = []
        for c in cells:
            c = re.sub(r"<[^>]+>", " ", c)
            clean.append(html.unescape(re.sub(r"\s+", " ", c)).strip())
        out.append(clean)
    return out


def num(value: str) -> float:
    if not value:
        return 0.0
    m = re.search(r"[-+]?\d[\d\s]*(?:[.,]\d+)?", value.replace("\u2212", "-"))
    if not m:
        return 0.0
    cleaned = m.group(0).replace(" ", "").replace(",", ".")
    try:
        return float(cleaned)
    except ValueError:
        return 0.0


def build_summary(rows: list[list[str]]) -> dict[str, str]:
    """Collect 'Label:' -> value pairs from the report header tables."""
    out: dict[str, str] = {}
    for cells in rows:
        for i, cell in enumerate(cells[:-1]):
            if cell.endswith(":"):
                key = cell[:-1].strip()
                value = cells[i + 1].strip()
                if value and key and key not in out:
                    out[key] = value
    return out


DEAL_TIME = re.compile(r"^(\d{4})\.(\d{2})\.(\d{2})\s+(\d{2}):(\d{2})(?::(\d{2}))?$")
DEAL_DIRECTIONS = ("in", "out", "in/out", "out by")


def parse_deals(rows: list[list[str]]) -> list[dict]:
    """Deals table: Time, Deal, Symbol, Type, Direction, Volume, Price,
    Order, Commission, Swap, Profit, Balance, Comment."""
    deals = []
    for cells in rows:
        if len(cells) < 12:
            continue
        m = DEAL_TIME.match(cells[0])
        if not m:
            continue
        if cells[3].lower() not in ("buy", "sell"):
            continue
        if cells[4].lower() not in DEAL_DIRECTIONS:
            continue
        try:
            volume = float(cells[5])
            price = float(cells[6])
        except ValueError:
            continue
        ts = datetime(int(m.group(1)), int(m.group(2)), int(m.group(3)),
                      int(m.group(4)), int(m.group(5)), int(m.group(6) or 0))
        deals.append({
            "time": ts,
            "kind": cells[3].lower(),
            "direction": cells[4].lower(),
            "volume": volume,
            "price": price,
            "commission": num(cells[8]),
            "swap": num(cells[9]),
            "profit": num(cells[10]),
            "balance": num(cells[11]),
        })
    return deals


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("report")
    ap.add_argument("--json", default="")
    args = ap.parse_args()

    doc = read_report(args.report)
    rows = table_rows(doc)
    summary = build_summary(rows)

    initial = num(summary.get("Initial Deposit", "0"))
    net = num(summary.get("Total Net Profit", "0"))
    trades = int(num(summary.get("Total Trades", "0")))
    profit_trades = int(num(summary.get("Profit Trades (% of total)", "0")))
    loss_trades = int(num(summary.get("Loss Trades (% of total)", "0")))
    pf = num(summary.get("Profit Factor", "0"))
    dd_equity_pct = num(summary.get("Equity Drawdown Relative", "0"))
    dd_equity_abs = num(summary.get("Equity Drawdown Maximal", "0"))
    dd_balance_pct = num(summary.get("Balance Drawdown Relative", "0"))
    period = summary.get("Period", "")
    history = summary.get("History Quality", "")

    deals = parse_deals(rows)
    closed = [d for d in deals if d["direction"] in ("out", "out by")]
    final = closed[-1]["balance"] if closed else initial + net

    per_hour = defaultdict(float)
    per_hour_count = defaultdict(int)
    days = set()
    for d in closed:
        per_hour[d["time"].hour] += d["profit"] + d["commission"] + d["swap"]
        per_hour_count[d["time"].hour] += 1
        days.add(d["time"].date())

    trading_days = len(days) if days else 1
    win_rate = (100.0 * profit_trades / trades) if trades else 0.0
    wins_per_day = profit_trades / trading_days
    net_per_day = net / trading_days

    ordered = sorted(per_hour.items(), key=lambda kv: kv[1], reverse=True)
    best = ordered[:3]
    worst = list(reversed(ordered))[:3]

    out = {
        "report": args.report,
        "period": period,
        "history_quality": history,
        "initial_deposit": initial,
        "final_balance": final,
        "net_profit": net,
        "net_per_day": round(net_per_day, 2),
        "total_trades": trades,
        "winning_trades": profit_trades,
        "losing_trades": loss_trades,
        "win_rate_pct": round(win_rate, 2),
        "trading_days": trading_days,
        "avg_wins_per_day": round(wins_per_day, 2),
        "profit_factor": pf,
        "max_equity_dd_pct": dd_equity_pct,
        "max_equity_dd_abs": dd_equity_abs,
        "max_balance_dd_pct": dd_balance_pct,
        "best_hours": [{"hour": h, "net": round(v, 2), "trades": per_hour_count[h]} for h, v in best],
        "worst_hours": [{"hour": h, "net": round(v, 2), "trades": per_hour_count[h]} for h, v in worst],
        "deals_parsed": len(deals),
        "closed_deals": len(closed),
    }

    print("=" * 62)
    print("GOLD_HFT_500 - STRATEGY TESTER ANALYSIS")
    print("=" * 62)
    print(f"Period                 : {period}  [{history}]")
    print(f"Initial deposit        : {initial:.2f}")
    print(f"Final balance          : {final:.2f}")
    print(f"Net profit             : {net:+.2f}  ({net_per_day:+.2f}/day)")
    print(f"Total trades           : {trades}")
    print(f"Winning trades         : {profit_trades}")
    print(f"Losing trades          : {loss_trades}")
    print(f"Win rate               : {win_rate:.2f}%")
    print(f"Trading days           : {trading_days}")
    print(f"Avg wins per day       : {wins_per_day:.2f}")
    print(f"Profit factor          : {pf:.3f}")
    print(f"Max equity DD          : {dd_equity_pct:.2f}%  ({dd_equity_abs:.2f})")
    print("-" * 62)
    print("Top 3 hours by net PnL:")
    for h, v in best:
        print(f"  {h:02d}:00  {v:+9.2f}  ({per_hour_count[h]} deals)")
    print("Worst 3 hours by net PnL:")
    for h, v in worst:
        print(f"  {h:02d}:00  {v:+9.2f}  ({per_hour_count[h]} deals)")
    print("-" * 62)
    print(f"Deals parsed: {len(deals)} (closed {len(closed)})")
    print("=" * 62)

    if args.json:
        with open(args.json, "w", encoding="utf-8") as fh:
            json.dump(out, fh, indent=2)
        print(f"JSON written to {args.json}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
