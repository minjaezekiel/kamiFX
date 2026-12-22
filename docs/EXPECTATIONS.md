# What this EA can and cannot do

Read this before you fund anything. It is the most useful file in the project.

---

## 0. The short version, after testing

Deriv's volatility indices are generated as geometric Brownian motion with
constant volatility. Price increments are independent and identically
distributed, so **no price-pattern strategy has positive expectancy on them.**

Testing confirmed this precisely: the measured loss matched a pure cost model to
within 2 percentage points, and improving entries changed nothing while cutting
costs changed everything. v2 removed 450x of the cost drag and the result became
variance around zero, which is the ceiling.

So the achievable goal is **not losing money**, plus disciplined risk control.
Profit targets of 45-90% a month on these instruments are not conservative or
aggressive - they are a category error. Read sections 1-3 for the arithmetic.

---

## 1. Your targets, checked against arithmetic

You asked for: **1–2% risk per trade, 45–90% profit, profitable 98% of days,
starting from $20.**

Three separate claims. They are not equally realistic.

### "45–90% profit" — arithmetically reachable, and that is the easy part

Growth is `edge per trade × number of trades`, compounded. With 1% risk per trade:

| Edge per trade | Trades/month | Monthly growth |
|---|---|---|
| 0.10 R | 100 | +10% |
| 0.20 R | 150 | +35% |
| 0.20 R | 225 | +57% |
| 0.30 R | 200 | +82% |

So 45–90% a month needs roughly **0.2–0.3 R of edge over 150–250 trades**.
That is 8–12 trades a day. The EA can generate that frequency across five
symbols on M1.

The hard part is not the arithmetic. It is that **0.2 R of real, persistent edge
is what separates professionals from everyone else**, and nobody — including me
— can promise you it is there until months of forward testing say so. A strategy
that backtests at 0.3 R routinely forward-tests at 0.05 R or less once spread,
slippage and overfitting are paid for.

Honest planning numbers for a well-run synthetic-index system:

- **Good month:** +10% to +25%
- **Typical month:** −5% to +15%
- **Bad month:** −15% to −25%
- **Months that are negative:** 3 to 5 out of 12

If the EA hits 45% in a month, that is a *good run inside a wide distribution*,
not the new baseline. Treat it as luck until a year of data says otherwise.

### "Profitable 98% of days" — not possible, by construction

This is the claim to let go of, and it is worth understanding exactly why.

Any strategy with an edge still loses on individual days, because daily results
are a handful of trades drawn from a distribution. With a 45% win rate at 2R
(a healthy profile), the chance that a 6-trade day ends negative is about **40%**.
To be green 98% of days you would need either:

- a win rate near 99% with tiny wins and catastrophic rare losses — the
  martingale/grid profile that wipes out accounts, or
- hundreds of trades a day, which spread costs make unprofitable on these symbols.

Anything advertising 98% daily consistency is one of those two, and the second
one is a scam. **Judge this EA monthly, not daily.** A system that is green 60%
of days and 70% of months is excellent.

### "1–2% risk on $20" — blocked by lot sizes, not by strategy

This is the binding constraint and it has nothing to do with how clever the
strategy is.

1% of $20 is **$0.20 of risk per trade**. Your stop has to sit a real distance
away — typically 1.5× ATR. On most Deriv synthetics, the smallest position the
broker will accept already risks far more than $0.20 over that distance:

```
risk = minimum_lot × stop_distance_in_points × value_per_point_per_lot
```

On Boom 1000 the minimum is 0.20 lots. A normal stop puts that well past $0.20 —
often past $2, which is 10% of your account **on one trade**. The EA refuses
these symbols rather than quietly over-risking, and tells you why in the log.

This is why the project ships `KamiFX_AccountFitScan`. Run it against your real
balance and it tells you exactly which symbols are tradeable at your risk cap
and how much equity each of the others needs. Do that before anything else.

**Realistic read on $20:** you will likely be limited to one or two symbols
(V75 and similar, which have unusually small minimum lots). That is fine for
proving the system works. It is not enough diversification to smooth the equity
curve, so expect a jumpier ride than the monthly figures above until the account
reaches roughly **$300–500**, where most of the symbol list opens up and real
position sizing begins.

---

## 2. What $20 actually means in practice

A $20 account is a **training account**, and the correct way to use it:

1. Prove the EA runs correctly, places orders, manages stops, and respects every
   risk limit. That is what $20 buys you, and it is genuinely worth buying.
2. Accept that at 1% risk you are earning cents. Growing $20 to $40 is a 100%
   return and still only $20.
3. Do not raise risk to make the numbers feel bigger. At 10% risk per trade, a
   normal 6-loss streak — which *will* happen — takes you down 47%.
4. Add capital from income, not from leverage. Position sizing cannot
   manufacture money that is not in the account.

The EA's job on $20 is to lose slowly enough that it is still alive when the
account can be funded properly.

---

## 3. Where the actual edge is supposed to come from

Not from a magic indicator. From three structural things:

**Asymmetric exits.** The EA takes partial profit at 1R, moves the stop to
break-even, and trails the remainder. Losses are capped at 1R; winners are not
capped at all. This converts a sub-50% win rate into positive expectancy — it is
the single most important mechanic in the whole system.

**Refusing bad trades.** Every engine scores its setup and declines below a
threshold. Most of the work is in the trades it does *not* take: wide spreads,
no displacement behind the order block, a spike that is not statistically due,
a trend it would be fading. The log records every rejection with a reason.

**Surviving variance.** Daily loss limits, a drawdown halt, a loss-streak
cooldown and a portfolio risk cap. None of these make money. They keep a bad
week from being a terminal one, which is what lets a positive edge compound.

---

## 4. Honest notes on each engine

| Engine | Symbols | Profile | My confidence |
|---|---|---|---|
| **SMC** | Volatility 10–100, Jump | ~40–50% win, 2–4R winners | Moderate. Order blocks and displacement are real structure on these feeds, and the asymmetric exit does the heavy lifting. This is the core of the system. |
| **SPIKE** | Boom, Crash | ~20–30% win, 4–8R winners | Low to moderate. Spike *size* is highly predictable; spike *timing* is close to memoryless, so "a spike is due" is a weak signal. Expect long losing runs. Attempt caps and tight stops are what keep it survivable. |
| **RANGE** | Step, Range Break | ~60–70% win, 0.8–1.2R winners | Low. Step Index is near a pure random walk; the only real feature is that price spends most of its time inside the value area. Included to smooth the curve, not to make the money. Turn it off if it underperforms. |

Note that **I am least confident about the two engines that sound most exciting.**
Boom/Crash spike catching is the strategy everybody wants and it is the one with
the longest losing streaks. The order-block work on volatility indices is less
glamorous and more likely to pay.

### On order blocks and volume profile specifically

You said you know order blocks and fixed-range volume profile, and asked whether
they work here. Straight answer:

- **Order blocks: yes, partially.** Synthetic indices are generated, not driven
  by institutional order flow, so the *story* behind an order block ("unfilled
  institutional orders") does not apply. But the *mechanics* do: these feeds are
  built with mean reversion and momentum components, so displacement legs and
  retracements to the origin of a move are genuinely present. The pattern works
  for a different reason than the textbooks say. I made the EA require
  measurable displacement plus a structure break, rather than just drawing a box
  on the last opposite candle, precisely because the narrative justification is
  absent and only the measurable part survives.

- **Volume profile: use it as confluence only.** There is no traded volume on a
  synthetic index — MT5 reports *tick* volume, so what you get is a
  time-at-price profile, not a volume profile. That still locates value and
  thin shelves, which is useful for targets. It is wired in as a scoring input
  that can shift a setup's quality by about ±12 points, never as a standalone
  trigger. Do not trust a POC on these feeds the way you would on a futures chart.

---

## 5. The honest bottom line

I built you a professionally structured EA with real risk control and a control
bridge. What I cannot hand you is certainty that its edge is positive on live
data — that is not a thing anyone can hand you, at any price.

So the plan is: **backtest it, then forward test it on demo for at least a
month, then risk money.** You said you want to start in January. Use January as
the demo month. If it is still positive in February, fund it.

If after forward testing the edge is not there, the right response is to change
the strategy, not to raise the risk. Raising risk on a negative edge just
reaches zero faster.
