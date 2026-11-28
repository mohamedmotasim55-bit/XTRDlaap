"""
trading_council.py
==================
Arbitration layer for the 3-engine HFT council.

Every engine proposes candidates on the same bar; the council:

* vetoes the whole bar when an engine sees an opposing setup that is strong
  enough to be a real conflict (mutual veto protection),
* promotes the strongest proposal to a trade,
* upgrades to ``consensus`` mode when 2+ engines agree in the same direction,
  which expands the target by ``COUNCIL_TP_BOOST`` and unlocks the free-roll
  add-on slot.
"""

from __future__ import annotations

import config


class TradingCouncil:
    def __init__(self, min_veto_confidence=None, tp_boost=None):
        self.min_veto = (config.COUNCIL_MIN_VETO_CONFIDENCE
                         if min_veto_confidence is None else min_veto_confidence)
        self.tp_boost = config.COUNCIL_TP_BOOST if tp_boost is None else tp_boost

    def decide(self, cands):
        """Return a decision dict; ``winner`` is ``None`` when vetoed/empty."""
        if not cands:
            return dict(winner=None, consensus=0, boosted=False, vetoed=False,
                        reason="no candidates")
        buys = [c for c in cands if c["direction"] == "BUY"]
        sells = [c for c in cands if c["direction"] == "SELL"]
        if buys and sells:
            best_buy = max(c["confidence"] for c in buys)
            best_sell = max(c["confidence"] for c in sells)
            if min(best_buy, best_sell) >= self.min_veto:
                return dict(winner=None, consensus=0, boosted=False, vetoed=True,
                            reason=f"mutual veto BUY {best_buy:.2f} vs SELL {best_sell:.2f}")
            pool = buys if best_buy >= best_sell else sells
        else:
            pool = buys or sells

        winner = max(pool, key=lambda x: (x["confidence"], x["strategy"]))
        agree = [c for c in pool if c["strategy"] != winner["strategy"]]
        consensus = 1 + len(agree)
        boosted = consensus >= 2
        return dict(winner=winner, consensus=consensus, boosted=boosted, vetoed=False,
                    reason=f"{winner['strategy']} ({consensus} agree)")

    def apply_boost(self, tp_points):
        return tp_points * (1.0 + self.tp_boost) if tp_points else tp_points
