#!/usr/bin/env python3
"""Parse an MT5 strategy tester optimisation XML (Excel SpreadsheetML) and
print the Top N passes ranked by the custom OnTester fitness.

Usage: python parse_opt_xml.py opt1.xml [--top 5] [--by profit]
"""
from __future__ import annotations

import argparse
import sys
import xml.etree.ElementTree as ET

NS = "{urn:schemas-microsoft-com:office:spreadsheet}"
INPUT_PREFIX = "Inp"


def local(tag: str) -> str:
    return tag.split("}")[-1]


def cell_text(cell: ET.Element) -> str:
    for data in cell:
        if local(data.tag) == "Data":
            return (data.text or "").strip()
    return ""


def to_float(value: str) -> float:
    try:
        return float(value.replace(",", "."))
    except (ValueError, AttributeError):
        return 0.0


def parse_table(path: str) -> list[dict]:
    root = ET.parse(path).getroot()
    table = None
    for el in root.iter():
        if local(el.tag) == "Table":
            table = el
            break
    if table is None:
        raise SystemExit("no <Table> in the XML")

    headers: list[str] = []
    records: list[dict] = []
    for row in table:
        if local(row.tag) != "Row":
            continue
        values, idx = [], 0
        for cell in row:
            if local(cell.tag) != "Cell":
                continue
            raw_index = cell.get(f"{NS}Index")
            if raw_index:
                idx = int(raw_index) - 1
                while len(values) < idx:
                    values.append("")
            values.append(cell_text(cell))
            idx += 1
        if not headers:
            headers = values
            continue
        rec = {headers[i]: values[i] for i in range(min(len(headers), len(values)))}
        if rec:
            records.append(rec)
    return records


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("xml")
    ap.add_argument("--top", type=int, default=5)
    ap.add_argument("--by", default="fitness", choices=["fitness", "profit"])
    args = ap.parse_args()

    records = parse_table(args.xml)
    if not records:
        print("no optimisation rows found")
        return 1

    def fitness(r):
        return to_float(r.get("Custom", r.get("Result", "0")))

    def profit(r):
        return to_float(r.get("Profit", "0"))

    key = fitness if args.by == "fitness" else profit
    records.sort(key=key, reverse=True)

    max_trades = max((to_float(r.get("Trades", "0")) for r in records), default=0)
    nonzero = sum(1 for r in records if fitness(r) > 0)

    print("=" * 104)
    print(f"OPTIMISATION RESULT  {args.xml}")
    print(f"passes={len(records)}  passes with fitness>0={nonzero}  max trades in any pass={max_trades:.0f}")
    print("=" * 104)
    print(f"{'#':>2} {'Fitness':>9} {'Profit':>9} {'Trades':>7} {'PF':>6} {'WinRate':>8} "
          f"{'ExpPayoff':>10} {'DD%':>7}")
    print("-" * 104)

    for i, r in enumerate(records[: args.top], start=1):
        trades = to_float(r.get("Trades", "0"))
        wins_raw = r.get("WonTrades", r.get("Profit Trades"))
        win_str = f"{100.0 * to_float(wins_raw) / trades:>7.1f}%" if (wins_raw and trades) else f"{'n/a':>8}"
        print(f"{i:>2} {fitness(r):>9.2f} {profit(r):>9.2f} {trades:>7.0f} "
              f"{to_float(r.get('Profit Factor','0')):>6.2f} {win_str} "
              f"{to_float(r.get('Expected Payoff','0')):>10.2f} "
              f"{to_float(r.get('Equity DD %','0')):>6.2f}%")

    print("-" * 104)
    for i, r in enumerate(records[: args.top], start=1):
        params = "  ".join(f"{k}={v}" for k, v in r.items() if k.startswith(INPUT_PREFIX) and v)
        print(f"#{i} {params}")
    print("=" * 104)
    return 0


if __name__ == "__main__":
    sys.exit(main())
