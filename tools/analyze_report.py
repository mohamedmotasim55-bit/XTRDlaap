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


def flat_text(doc: str) -> str:
    text = re.sub(r"<script.*?</script>", " ", doc, flags=re.S | re.I)
    text = re.sub(r"<style.*?</style>", " ", text, flags=re.S | re.I)
    text = re.sub(r"<[^>]+>", " ", text)
    text = html.unescape(text)
    return re.sub(r"\s+", " ", text)


def field(text: str, key: str, default: str = "") -> str:
    m = re.search(re.escape(key) + r"\s*:?\s*([^:]{0,60})", text)
    if not m:
        return default
    return m.group(1).strip()


def num(value: str) -> float:
    if not value:
        return 0.0
    cleaned = re.sub(r"[^0-9,.\-]", "", value).replace(",", "")
    if cleaned in ("", "-", ".", "-."):
        return 0.0
    try:
        return float(cleaned)
    except ValueError:
        return 0.0


def rows(doc: str) -> list[list[str]]:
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


DEAL_TIME = re.compile(r"^(\d{4})\.(\d{2})\.(\d{2})\s+(\d{2}):(\d{2})(?::(\d{2}))?$")


def parse_deals(doc: str) -> list[dict]:
    deals = []
    for cells in rows(doc):
        if len(cells) < 11:
            continue
        m = DEAL_TIME.match(cells[0])
        if not m:
            continue
        kind = cells[3].lower()
        if kind not in ("buy", "sell", "balance"):
            continue
        if kind == "balance":
            continue
        direction = cells[4].lower() if len(cells) > 4 else ""
        try:
            volume = float(cells[5])
            price = float(cells[6])
        except (ValueError, IndexError):
            continue
        commission = num(cells[8]) if len(cells) > 8 else 0.0
        swap = num(cells[9]) if len(cells) > 9 else 0.0
        profit = num(cells[10]) if len(cells) > 10 else 0.0
        ts = datetime(int(m.group(1)), int(m.group(2)), int(m.group(3)),
                      int(m.group(4)), int(m.group(5)), int(m.group(6) or 0))
        deals.append({
            "time": ts,
            "kind": kind,
            "direction": direction,
            "volume": volume,
            "price": price,
            "commission": commission,
            "swap": swap,
            "profit": profit,
            "net": profit + commission + swap,
        })
    return deals


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("report")
    ap.add_argument("--json", default="")
    args = ap.parse_args()

    doc = read_report(args.report)
    text = flat_text(doc)

    initial = num(field(text, "Initial Deposit"))
    net = num(field(text, "Total Net Profit"))
    final = num(field(text, "Balance"))
    trades = int(num(field(text, "Total Trades")))
    profit_trades = int(num(field(text, "Profit Trades")))
    loss_trades = int(num(field(text, "Loss Trades")))
    pf = num(field(text, "Profit Factor"))
    dd_equity_pct = num(field(text, "Equity Drawdown Relative"))
    dd_equity_abs = num(field(text, "Equity Drawdown Maximal"))
    period = field(text, "Period", "")

    deals = parse_deals(doc)
    closed = [d for d in deals if d["direction"] in ("out", "out by") or abs(d["profit"]) > 0]

    per_hour = defaultdict(float)
    per_hour_count = defaultdict(int)
    days = set()
    for d in closed:
        per_hour[d["time"].hour] += d["net"]
        per_hour_count[d["time"].hour] += 1
        days.add(d["time"].date())

    trading_days = len(days) if days else 1
    win_rate = (100.0 * profit_trades / trades) if trades else 0.0
    wins_per_day = (profit_trades / trading_days) if trading_days else 0.0
    net_per_day = (net / trading_days) if trading_days else 0.0

    ordered = sorted(per_hour.items(), key=lambda kv: kv[1], reverse=True)
    best = ordered[:3]
    worst = list(reversed(ordered))[:3]

    summary = {
        "report": args.report,
        "period": period,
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
        "best_hours": [{"hour": h, "net": round(v, 2), "trades": per_hour_count[h]} for h, v in best],
        "worst_hours": [{"hour": h, "net": round(v, 2), "trades": per_hour_count[h]} for h, v in worst],
        "parsed_deals": len(deals),
        "closed_deals": len(closed),
    }

    print("=" * 62)
    print("GOLD_HFT_500 — STRATEGY TESTER ANALYSIS")
    print("=" * 62)
    print(f"Period                 : {period}")
    print(f"Initial deposit        : {initial:.2f}")
    print(f"Final balance          : {final:.2f}")
    print(f"Net profit             : {net:.2f}  ({net_per_day:+.2f}/day)")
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
            json.dump(summary, fh, indent=2)
        print(f"JSON written to {args.json}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
