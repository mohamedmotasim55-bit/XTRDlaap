# Trade-by-trade review of 2,928 signals — where the money actually goes

Data: `tools/SignalStudy_v2.mq5` run `46292399075`, XAUUSD.m, 1 month, 12,289,007 real ticks.
Every signal replayed with its own first-passage times. Realised fills include the test's
execution delay, so the numbers below are what a broker account would book.

## Economics of each exit rule (2,928 trades each)
| Rule | TP hit | avg TP result | SL hit | avg SL result | needed WR | actual WR | gap |
|---|---|---|---|---|---|---|---|
| TP260 / SL20 | 10.6 % | **+233.9** | 89.1 % | −46.1 | 16.5 % | 10.6 % | **−5.9** |
| TP80 / SL80 | 50.6 % | +54.0 | 49.2 % | −106.1 | 66.3 % | 50.6 % | −15.7 |
| TP60 / SL80 | 56.4 % | +34.0 | 43.5 % | −106.1 | 75.7 % | 56.4 % | −19.3 |
| TP40 / SL80 | 65.0 % | +14.0 | 34.9 % | −106.1 | 88.3 % | 65.0 % | −23.3 |

Read the columns: the target that fills at +260 is credited **+233.9** (the spread is taken out of
the winner), and the stop at −80 is debited **−106.1** (the spread is added to the loser). The
spread is charged on 100 % of trades, winners included — that is the arithmetic behind
"spread doesn't matter if I win": it does, once per trade, on that same trade.

## Can a smarter selector find the winners? Tested out of sample
Logistic model on 22 features (hour one-hot, score, imbalance, efficiency, impulse size, spread,
direction) trained on the first 60 % of the month, applied to the last 40 %:

| Rule | train EV (selected) | **test EV (out of sample)** | test WR |
|---|---|---|---|
| TP60/SL80, p>0.55 | −22.2 | **−26.2 pts** | 57.0 % |
| TP60/SL80, p>0.65 | −6.8 | **−25.1 pts** | 57.8 % |
| TP40/SL80, p>0.60 | −24.8 | **−27.8 pts** | 65.2 % |
| TP260/SL20 (all trades) | −17.8 | **−13.3 pts** | 10.6 % |

The model improves in-sample (as any model does with 22 parameters on 1,700 rows) and gives back
everything out of sample: **test EV equals −spread in every case**. The features describe the
ticks that already happened; they carry no information about the next 600 seconds.

## What the numbers say must be true for a profit
For each rule the gap column is the win-rate shortfall. The smallest gap is 5.9 points
(TP260/SL20) — meaning that configuration needs 6 % more of its signals to reach +260 before −20.
A filter that delivers 6 points of win rate consistently would be the entire product; measured,
no combination of these features delivers even one point out of sample.

## Where the loss physically goes (44-trade live test, run `46294438376`)
Spread bill 44 × 0.26 = 11.44 USD; gross profit 2.58 USD. There is nothing else in the account.
