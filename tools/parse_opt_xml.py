#!/usr/bin/env python3
"""Parse an MT5 strategy tester optimisation XML and print the Top N passes.

Usage: python parse_opt_xml.py opt1.xml [--top 5]
"""
from __future__ import annotations

import argparse
import sys
import xml.etree.ElementTree as ET


def to_float(value: str | None) -> float:
    if not value:
        return 0.0
    try:
        return float(str(value).strip().replace(",", "."))
    except ValueError:
        return 0.0


def local(tag: str) -> str:
    return tag.split("}")[-1]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("xml")
    ap.add_argument("--top", type=int, default=5)
    args = ap.parse_args()

    tree = ET.parse(args.xml)
    root = tree.getroot()

    passes = []
    for row in root.iter():
        if local(row.tag) != "Row":
            continue
        rec: dict[str, float] = {}
        inputs: dict[str, str] = {}
        for child in row:
            name = local(child.tag)
            if name == "Inputs":
                for inp in child:
                    fields = {local(f.tag): (f.text or "") for f in inp}
                    key = fields.get("Name") or fields.get("name")
                    if key:
                        inputs[key] = (fields.get("Value") or fields.get("value") or "").strip()
            else:
                rec[name] = to_float(child.text)
        if not rec:
            continue
        rec["_inputs"] = inputs  # type: ignore[assignment]
        passes.append(rec)

    if not passes:
        print("No <Row> passes found in the XML.")
        return 1

    def result_of(p):
        return p.get("Result", p.get("result", 0.0))

    passes.sort(key=result_of, reverse=True)

    print("=" * 118)
    print(f"TOP {args.top} PASSES BY OnTester FITNESS   (file: {args.xml}, {len(passes)} passes)")
    print("=" * 118)
    header = (f"{'#':>2} {'Fitness':>10} {'Profit':>9} {'Trades':>7} {'PF':>6} "
              f"{'WinRate':>8} {'ExpPayoff':>10} {'MaxDD%':>7}")
    print(header)
    print("-" * 118)

    for i, p in enumerate(passes[: args.top], start=1):
        trades = p.get("Trades", p.get("trades", 0.0))
        profit = p.get("Profit", p.get("profit", 0.0))
        pf = p.get("ProfitFactor", p.get("profitfactor", 0.0))
        wr = p.get("WonTrades", p.get("wontrades", 0.0))
        win_rate = (100.0 * wr / trades) if trades else 0.0
        payoff = p.get("ExpectedPayoff", p.get("expectedpayoff", 0.0))
        dd = p.get("DrawdownRelative", p.get("drawdownrelative", 0.0))
        print(f"{i:>2} {result_of(p):>10.2f} {profit:>9.2f} {trades:>7.0f} {pf:>6.2f} "
              f"{win_rate:>7.1f}% {payoff:>10.2f} {dd:>6.2f}%")

    print("-" * 118)
    for i, p in enumerate(passes[: args.top], start=1):
        params = "  ".join(f"{k}={v}" for k, v in sorted(p["_inputs"].items()) if v != "")
        print(f"#{i} {params}")

    print("=" * 118)
    return 0


if __name__ == "__main__":
    sys.exit(main())
