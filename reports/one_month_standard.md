# One month on the standard account, both engines, same data

30 days of real ticks, XAUUSD.m, 15 ms execution, 0.01 lot, 1,000 USD start.

| Engine | Trades | Winners | Win rate | Net | Per month on 1,000 |
|---|---|---|---|---|---|
| Dense HFT (`XTRD_OMIGA_FINAL_HFT`, TP 200 / SL 100) | 6,397 | **1,854** | 29.0 % | **−999.55** | −100 % |
| Four-hour (`XTRD_OMIGA_FINAL`, SL 800) | 125 | **39** | 31.2 % | **+298.10** | **+29.8 %** |

Runs `46413286624` and `46413290869`.

## The answer to "how many profitable trades would you make with the spread"
On the standard feed the dense engine wins **1,854 trades a month** and still loses the account:
the average winner is 2.06 USD and the average loser is 1.06 USD, but 71 % of the trades lose, and
the 26-point spread sits inside every one of them. Winning trades are not the same thing as profit.

The four-hour engine wins only **39 trades a month** and makes **+29.8 %**. Same market, same
period, same account: fewer trades, bigger winners (24.70 average), and the spread is 26 points
against an average gain of 2,470.

## What each engine is worth on a raw feed (same trades, 16 points cheaper)
| Engine | Per month at 10-point cost | Note |
|---|---|---|
| Dense HFT | **+96 USD** (6,397 trades × 1.5 points) | density, thin edge |
| Four-hour | **+182 USD** (125 trades × 146 points) | fewer trades, 5× the money |

## Conclusion for a standard account
Run the four-hour engine. It is the only one that pays after the spread, and it paid 29.8 % in the
last 30 days. The dense engine needs a raw feed to break even and a commission-free one to earn.

## Balance requirement
- Four-hour engine: 800-point stop = 8.00 USD at 0.01 lot. On 100 USD that is 8 % per trade;
  on 10 USD it is 80 % and the account dies.
- Dense engine on raw: 100-point stop = 1.00 USD; needs about 100 USD or a cent account.
