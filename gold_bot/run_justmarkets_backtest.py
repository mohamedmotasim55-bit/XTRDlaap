"""
run_justmarkets_backtest.py
===========================
Live JustMarkets 60-day verification run (Step 29).

Fetches 80,000 M1 (~60 days), 16,000 M5 candles and 25M real ticks, then runs
the two-stage evolutionary coach over the four pure-dynamic microstructure
engines and prints the full coaching transcript plus the unified benchmark.
"""
from __future__ import annotations

import os
import sys

import config

import quant_coach
from mt5_connector import MT5Connector, MT5ConnectionError

M1_BARS = 80000
M5_BARS = 16000


def _split_months(m1, m5, days=30):
    import pandas as pd
    cut = pd.Timestamp(m1["time"].iloc[0]) + pd.Timedelta(days=days)
    mask1 = pd.to_datetime(m1["time"]) < cut
    mask5 = pd.to_datetime(m5["time"]) < cut
    return (m1[mask1].reset_index(drop=True), m1[~mask1].reset_index(drop=True),
            m5[mask5].reset_index(drop=True), m5[~mask5].reset_index(drop=True), cut)


def main() -> int:
    print("Connecting to JustMarkets MT5 ...")
    conn = MT5Connector()
    try:
        conn.initialize()
    except MT5ConnectionError as exc:
        print(f"[ABORT] MT5 unavailable: {exc}")
        return 1

    try:
        info = conn.symbol_info()
        spread = conn.current_spread_points()
        print(f"Symbol={info['symbol']} point={info['point']} "
              f"tick_value={info['tick_value']} stops={info['stops_level']} "
              f"spread={spread:.1f}pts")
        m1 = conn.get_candles(count=M1_BARS, timeframe_name="M1")
        m5 = conn.get_candles(count=M5_BARS, timeframe_name="M5")
        print(f"Fetched M1={len(m1)} bars, M5={len(m5)} bars "
              f"({m1['time'].iloc[0]} -> {m1['time'].iloc[-1]})")

        ticks = None
        try:
            import pandas as _pd
            start = _pd.Timestamp(m1["time"].iloc[0]).to_pydatetime()
            end = _pd.Timestamp(m1["time"].iloc[-1]).to_pydatetime() + _pd.Timedelta(minutes=1)
            ticks = conn.get_real_ticks(start, end, day_chunk=1,
                                        max_ticks=config.KIN_MAX_TICKS)
            print(f"Real ticks loaded: {len(ticks)} (COPY_TICKS_ALL, no synthetic data)")
            import tick_engine as _te
            _dirs, _audit = _te.build_bar_tick_features(m1, ticks, info["point"])
            print("========== TICK DATA AUTHENTICITY AUDIT ==========")
            print(f" total real ticks      : {_audit['total_ticks']}")
            print(f" median tick interval  : {_audit['median_interval_ms']} ms")
            print(f" spread bid/ask p25/50/75 : "
                  f"{_audit['spread_p25']:.3f} / {_audit['spread_p50']:.3f} / {_audit['spread_p75']:.3f} USD")
            print(f" median spread (points)   : {_audit['spread_pts_p50']}")
            print(f" genuine quote changes    : {_audit['quote_changes']}")
            print(f" M1 bars with real burst  : {_audit['bars_with_burst']}")
            print(f" server->UTC offset       : {_audit['offset_minutes']} min")
            print(f" M1 bar tick coverage     : {_audit['bar_coverage_pct']}%")
            print(f" synthetic ticks          : {_audit['synthetic']}")
            print("=================================================")
            if config.ENABLE_KINEMATIC_HFT:
                import kinematic_hft
                kinematic_hft.run(ticks, point=info["point"],
                                  lot=0.01, verbose=True)
            else:
                print("[SKIP] KinematicHFT disabled (spread-blind geometry, Step 28).")
        except Exception as exc:  # noqa: BLE001
            print(f"[WARN] real ticks unavailable: {exc}")
    except MT5ConnectionError as exc:
        print(f"[ABORT] data fetch failed: {exc}")
        return 1

    mode = os.environ.get("GOLDBOT_MODE", "all").lower()

    if mode in ("all", "harvester"):
        import harvester_backtest
        print("\n########## GOLD 24/7 TRAILING HARVESTER (tick-exact replay) ##########")
        res = harvester_backtest.simulate(
            ticks, m1=m1, point=info["point"],
            max_ticks=config.HARVESTER_MAX_TICKS)
        harvester_backtest.print_report(res)
        rows, best = harvester_backtest.sweep(ticks, m1=m1, point=info["point"])
        harvester_backtest.print_sweep(rows, best)
        try:
            import pandas as _pd
            _pd.DataFrame(res.get("trades", [])).to_csv(
                "logs/harvester_trades.csv", index=False)
        except Exception as exc:  # noqa: BLE001
            print(f"[warn] harvester csv: {exc}")

    if mode == "harvester":
        return 0

    if not config.DYNAMIC_ENGINES_ONLY:
        from alpha_lab import run_tournament
        run_tournament(m1, m5, spread=spread, point=info["point"], ticks=ticks)
    else:
        m1a, m1b, m5a, m5b, _cut = _split_months(m1, m5)
        print(f"Month 1: {m1a['time'].iloc[0]} -> {m1a['time'].iloc[-1]} ({len(m1a)} bars)")
        print(f"Month 2: {m1b['time'].iloc[0]} -> {m1b['time'].iloc[-1]} ({len(m1b)} bars)")
        quant_coach.run_pipeline(m1a, m5a, m1b, m5b, spread=spread,
                                 point=info["point"], ticks=ticks)
    conn.shutdown()
    return 0


if __name__ == "__main__":
    sys.exit(main())
