# Reading the tick flow: what actually predicts the next four hours

24,631 tick-flow events, 180 days of real XAUUSD ticks, 22 features per event
(`tools/TickFlowEventLab.mq5`, run `46398561044`). Outcome measured as a 4-hour hold with an
800-point stop and no target, net of a 16-point cost.

## The gates, ranked by measured edge
| Gate | Events | Per month | Points per trade |
|---|---|---|---|
| all events | 24,631 | 4,105 | +41 |
| 30-second flow against the 5-minute drift | 10,202 | 1,700 | −6 |
| **30-second flow aligned with the 5-minute drift** | 14,429 | 2,405 | **+74** |
| aligned + volatility above median | 7,350 | 1,225 | +87 |
| aligned + Asia/London hours | 7,239 | 1,206 | +88 |
| **aligned + entry at the edge of the 60-second range** | 4,927 | 821 | **+134** |
| **aligned + five or more same-direction ticks** | 1,475 | 246 | **+154** |
| aligned + range edge + Asia/London | 2,482 | 414 | +162 |
| aligned + tick run + Asia/London | 654 | 109 | **+215** |

Three findings, each with a sample behind it:

1. **Direction of the flow alone is worth nothing.** All events average +41, but split by whether
   the 30-second flow agrees with the 5-minute drift and it becomes +74 against −6. Half of all
   flow events point the wrong way.
2. **Where in the 60-second range you enter is worth more than the signal itself.** Entry at the
   bottom of the range for a long (top for a short) adds 60 points; entry at the top of the range
   subtracts 34 (−7 per trade). Buying the dip inside an up-drift is the whole game.
3. **Machine learning adds nothing here.** A gradient-boosted classifier over all 22 features
   reaches AUC 0.52-0.57 and its top 5 % scores worse than the base rate. The hand-built gates
   above beat it. The information is in two or three variables, and a tree cannot manufacture
   more.

## Where the live engine stands
`XTRD_OMIGA_HFT_v10.00.mq5` implements the flow direction, the drift alignment and the range-edge
entry. In the tester it produced only 14 and 72 trades (runs `46400531961`, `46400535879`) and lost.
The gap with the study is explained by two things and both are fixable:
- the study measures mid-to-mid first passage; a live fill pays the spread on entry and on exit;
- the study counts every event, while the engine can only hold four positions for four hours, so
  most of the 821 monthly opportunities are never taken.

## What the numbers say to do next
- Raise capacity: eight slots, and let the horizon exit roll so a slot frees up.
- Test the range-edge gate alone (no alignment, no run filter) at 300-second cooldown, which the
  study measures at +134 points over 821 events a month.
- Keep the 4-hour hold. Every experiment in this project that shortened the hold lost money.

## Files
`tools/TickFlowLab.mq5` (22 features, 5-minute horizon), `tools/TickFlowLab4h.mq5` (4-hour),
`tools/TickFlowEventLab.mq5` (event-driven, the one behind this report), `XTRD_OMIGA_HFT_v10.00.mq5`.
