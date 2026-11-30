#!/usr/bin/env python3
"""Forensic diff of two MT5 tester reports: winners vs losers, side bias,
trade duration, and the exact clusters where losses pile up.

Usage: python forensic_diff.py report4.htm report5.htm
"""
from __future__ import annotations

import html
import re
import sys
from collections import Counter, defaultdict
from datetime import datetime


def read_report(path: str) -> str:
    raw = open(path, "rb").read()
    for enc in ("utf-16", "utf-8-sig", "cp1252", "utf-8"):
        try:
            return raw.decode(enc)
        except UnicodeDecodeError:
            continue
    return raw.decode("latin-1", errors="replace")


def num(value: str) -> float:
    if not value:
        return 0.0
    m = re.search(r"[-+]?\d[\d\s]*(?:[.,]\d+)?", value.replace("\u2212", "-"))
    if not m:
        return 0.0
    try:
        return float(m.group(0).replace(" ", "").replace(",", "."))
    except ValueError:
        return 0.0


TIME = re.compile(r"^(\d{4})\.(\d{2})\.(\d{2})\s+(\d{2}):(\d{2})(?::(\d{2}))?$")


def parse_deals(path: str) -> list[dict]:
    doc = read_report(path)
    rows = []
    for tr in re.findall(r"<tr[^>]*>(.*?)</tr>", doc, flags=re.S | re.I):
        cells = [html.unescape(re.sub(r"<[^>]+>", " ", c)).strip()
                 for c in re.findall(r"<t[dh][^>]*>(.*?)</t[dh]>", tr, flags=re.S | re.I)]
        if len(cells) >= 12 and TIME.match(cells[0]) and cells[4].lower() in ("in", "out", "out by"):
            rows.append(cells)

    deals = []
    for c in rows:
        m = TIME.match(c[0])
        ts = datetime(int(m.group(1)), int(m.group(2)), int(m.group(3)),
                      int(m.group(4)), int(m.group(5)), int(m.group(6) or 0))
        deals.append({
            "time": ts,
            "type": c[3].lower(),
            "direction": c[4].lower(),
            "price": num(c[6]),
            "profit": num(c[10]),
            "comment": c[12] if len(c) > 12 else "",
        })
    return deals


def pair_trades(deals: list[dict]) -> list[dict]:
    trades, open_leg = [], None
    for d in deals:
        if d["direction"] == "in":
            open_leg = d
        elif open_leg is not None:
            trades.append({
                "side": open_leg["type"],
                "open": open_leg["time"],
                "close": d["time"],
                "seconds": max(0, int((d["time"] - open_leg["time"]).total_seconds())),
                "pnl": d["profit"],
                "exit": d["comment"].split()[0] if d["comment"] else "",
            })
            open_leg = None
    return trades


def side_stats(trades: list[dict], side: str) -> tuple[int, int]:
    sub = [t for t in trades if t["side"] == side]
    return len(sub), sum(1 for t in sub if t["pnl"] > 0)


def loss_clusters(trades: list[dict], min_run: int = 3) -> list[tuple]:
    clusters, run = [], []
    for t in trades:
        if t["pnl"] < 0:
            run.append(t)
        else:
            if len(run) >= min_run:
                clusters.append((run[0]["close"], run[-1]["close"], len(run), sum(x["pnl"] for x in run)))
            run = []
    if len(run) >= min_run:
        clusters.append((run[0]["close"], run[-1]["close"], len(run), sum(x["pnl"] for x in run)))
    return clusters


def describe(path: str) -> dict:
    trades = pair_trades(parse_deals(path))
    wins = [t for t in trades if t["pnl"] > 0]
    losses = [t for t in trades if t["pnl"] <= 0]

    def avg(items, key):
        return sum(i[key] for i in items) / len(items) if items else 0.0

    buys, buy_wins = side_stats(trades, "buy")
    sells, sell_wins = side_stats(trades, "sell")
    hours = Counter(t["close"].hour for t in trades)
    loss_hours = Counter(t["close"].hour for t in losses)
    exits = Counter(t["exit"] for t in losses)

    return {
        "path": path,
        "trades": len(trades),
        "wins": len(wins),
        "losses": len(losses),
        "avg_win": avg(wins, "pnl"),
        "avg_loss": avg(losses, "pnl"),
        "avg_win_sec": avg(wins, "seconds"),
        "avg_loss_sec": avg(losses, "seconds"),
        "buy_n": buys,
        "buy_wr": 100.0 * buy_wins / buys if buys else 0.0,
        "sell_n": sells,
        "sell_wr": 100.0 * sell_wins / sells if sells else 0.0,
        "hours": hours,
        "loss_hours": loss_hours,
        "loss_exits": exits,
        "clusters": loss_clusters(trades),
        "net": sum(t["pnl"] for t in trades),
    }


def print_block(s: dict) -> None:
    print("=" * 78)
    print(f"{s['path']}")
    print("=" * 78)
    print(f"Trades            : {s['trades']}  (wins {s['wins']} / losses {s['losses']})")
    print(f"Net from deals    : {s['net']:+.2f}")
    print(f"Avg win / loss    : {s['avg_win']:+.2f} / {s['avg_loss']:+.2f}  "
          f"(ratio {abs(s['avg_win'] / s['avg_loss']) if s['avg_loss'] else 0:.2f})")
    print(f"Avg duration      : winners {s['avg_win_sec']:.0f}s vs losers {s['avg_loss_sec']:.0f}s")
    print(f"Buy  side         : {s['buy_n']:>3} trades, win rate {s['buy_wr']:5.1f}%")
    print(f"Sell side         : {s['sell_n']:>3} trades, win rate {s['sell_wr']:5.1f}%")
    print(f"Loss exit reasons : {dict(s['loss_exits'])}")
    print("Trades per hour   : " + ", ".join(f"{h:02d}:{c}" for h, c in sorted(s['hours'].items())))
    print("Losses per hour   : " + ", ".join(f"{h:02d}:{c}" for h, c in sorted(s['loss_hours'].items())))
    if s["clusters"]:
        print(f"Loss clusters >=3 : {len(s['clusters'])}")
        for start, end, n, pnl in s["clusters"][:6]:
            print(f"   {start} -> {end}  {n} losses  {pnl:+.2f}")
    print()


def main() -> int:
    paths = sys.argv[1:]
    if len(paths) < 2:
        print(__doc__)
        return 1
    stats = [describe(p) for p in paths]
    for s in stats:
        print_block(s)

    a, b = stats[0], stats[1]
    print("=" * 78)
    print(f"DELTA  {a['path'].split('/')[-1]}  ->  {b['path'].split('/')[-1]}")
    print("=" * 78)
    print(f"{'metric':<26}{'report A':>14}{'report B':>14}{'change':>14}")
    rows = [
        ("trades", a["trades"], b["trades"]),
        ("win rate %", 100 * a["wins"] / a["trades"] if a["trades"] else 0,
         100 * b["wins"] / b["trades"] if b["trades"] else 0),
        ("avg win $", a["avg_win"], b["avg_win"]),
        ("avg loss $", a["avg_loss"], b["avg_loss"]),
        ("avg win seconds", a["avg_win_sec"], b["avg_win_sec"]),
        ("avg loss seconds", a["avg_loss_sec"], b["avg_loss_sec"]),
        ("buy win rate %", a["buy_wr"], b["buy_wr"]),
        ("sell win rate %", a["sell_wr"], b["sell_wr"]),
        ("net $", a["net"], b["net"]),
    ]
    for name, x, y in rows:
        print(f"{name:<26}{x:>14.2f}{y:>14.2f}{y - x:>+14.2f}")
    print("=" * 78)
    return 0


if __name__ == "__main__":
    sys.exit(main())
