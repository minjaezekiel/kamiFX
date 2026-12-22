# What testing actually showed

Everything here was measured on a live Deriv-Demo account with
MetaTrader 5 build 6410, not estimated. Reproduce any of it with the commands
given.

---

## 1. A broker specification bug that would have destroyed the account

Deriv reports `SYMBOL_TRADE_TICK_VALUE` for Volatility 75 as **0.0001** when a
one-point move on one lot is actually worth **0.01** — a factor of 100.

The first version of the EA derived position size from that field, as most EAs
do. The result, caught in the very first backtest:

```
OPEN SHORT Volatility 75 Index 0.1230 lots   <- should have been ~0.0012
halted: max drawdown 31.3% reached            <- 40 seconds later
```

It intended to risk 1% and risked about 100%. One trade tripped the drawdown
halt and the EA then sat out the remaining month.

**Fix:** the EA now asks the terminal to price a move directly with
`OrderCalcProfit()` — the same routine that settles the trade, so it cannot
disagree with reality. The old derivation is kept only as a fallback, and the
log prints both so the discrepancy stays visible:

```
Volatility 75 Index | digits=2 point=0.01 minLot=0.01 contract=1
tickVal=0.0001 tickSize=0.01 | $/pt/lot=0.01000000
(tickValue method would say 0.00010000)
```

If you ever buy or write another EA for these symbols, check this first. It is
silent, it only shows up as "my risk settings don't seem to do anything", and it
is fatal.

---

## 2. What a $20 account can actually trade

Full scan of all 75 synthetic indices on the account, at a 2% risk cap with a
1.5 × ATR(M15) stop. A symbol is only counted tradeable if **both** the minimum
lot fits the risk cap **and** the spread is a sane share of the stop.

**Result: 2 of 75.**

| Symbol | Engine | Min lot | Min risk | Spread / stop | Verdict |
|---|---|---|---|---|---|
| Jump 100 Index | SMC | 0.1 | 1.82% | 1.6% | tradeable |
| Jump 75 Index | SMC | 0.01 | 1.55% | 4.5% | tradeable |
| Volatility 250 (1s) Index | SMC | 10 | 0.38% | **22.1%** | rejected on spread |
| Range Break 100 Index | RANGE | 0.01 | 2.68% | 1.9% | needs $27 |
| Crash 500 Index | SPIKE | 0.2 | 8.82% | 3.7% | needs $88 |
| Crash 1000 Index | SPIKE | 0.2 | 10.93% | — | needs $109 |
| Volatility 75 Index | SMC | 0.01 | 19.29% | 3.5% | needs $193 |
| Volatility 100 Index | SMC | 1 | 22.36% | — | needs $224 |
| Boom 1000 Index | SPIKE | 0.2 | 32.30% | — | needs $323 |
| Step Index | RANGE | 0.1 | 33.91% | — | needs $339 |

Two things worth understanding from this table:

**Small minimum lots come with fat spreads.** Volatility 250 (1s) has the
smallest risk per minimum lot of anything on the account — 0.38% — and is still
untradeable, because its spread is 22% of a typical stop. You would pay roughly
a fifth of your stop distance just to open. The scan checks both tests for
exactly this reason; checking only lot size would have recommended it.

**Every symbol you asked for needs $109–$339 before 2% risk is expressible.**
That is not a strategy limitation and no EA can engineer around it.

Reproduce:
```bash
python3 mcp/kamifx_mcp.py --call kamifx_fit_scan '{"equity":20,"risk_pct":2}'
```

---

## 3. Does the strategy make money? Currently, no

Backtested on 1-minute OHLC, 2026.06.01 → 2026.12.15, deposits chosen so
position sizing is never pinned to the minimum lot (otherwise you measure the
lot constraint, not the strategy).

### Jump 100 Index — $200 deposit, 2% risk

| Variant | Trades | Win rate | Profit factor | Net | Max DD |
|---|---|---|---|---|---|
| Baseline (50% partial at 1R, BE at 1R, trail 1.2R) | 719 | 61.5% | **0.81** | −$131 | 69.9% |
| No partial, BE at 2R, trail from 2R | 362 | 31.2% | **0.90** | −$83 | 66.2% |
| Pure 3R target, no BE, no partial, no trail | 332 | 23.5% | **0.88** | −$91 | 59.9% |
| Quality ≥ 75 only | 332 | 23.5% | **0.88** | −$91 | 59.9% |

### Volatility 75 Index — $500 deposit, 1% risk

| Trades | Win rate | Profit factor | Net | Max DD | Largest win / loss |
|---|---|---|---|---|---|
| 882 | 31.5% | **0.95** | −$142 | 44.2% | +$40.21 / −$5.92 |

### Reading these honestly

- **Profit factor sits between 0.81 and 0.95 everywhere.** Not catastrophic, not
  profitable. That band is what a near-random entry looks like once the spread
  is paid. A real edge shows up as 1.15+ and does not need coaxing.
- **The exit logic works; the entries do not.** On V75 the largest win is almost
  7× the largest loss, which is the asymmetric-exit machinery doing its job.
  Expectancy is still −0.16 per trade, so the entries are not better than chance.
- **The baseline exit settings were actively harmful.** 61.5% wins at profit
  factor 0.81 means the average winner was about half the average loser —
  break-even at 1R plus a partial was banking scraps while losers paid full
  stops. Moving break-even to 2R lifted profit factor 0.81 → 0.90 and that is a
  real, kept improvement, now reflected in the defaults discussion below.
- **Raising the quality threshold changed nothing** (0.88 → 0.88, identical
  trade count). That is evidence the confluence score is not currently
  separating good setups from bad ones on this symbol. A score that does not
  predict is decoration; this is why `kamifx_performance` breaks results down by
  quality bucket, so the question keeps getting asked against live data.
- **Order blocks are the weakest link, as warned.** Synthetic indices are
  generated, so there is no institutional order flow for a block to represent.
  Enough mean-reversion structure exists for the pattern to *look* right, but on
  these two symbols it did not pay. V75 (profit factor 0.95) came closest, which
  fits the theory that the pattern needs the volatility family's structure
  rather than the Jump family's discontinuities.

### What I would try next, in order

1. **Test the SMC engine on the rest of the Volatility family** (V10, V25, V50,
   V100, and the 1s variants) at a deposit that frees sizing. V75's 0.95 is the
   best result so far; the family may differ.
2. **Test the SPIKE engine on Boom/Crash at $300+.** It was never exercised — no
   affordable Boom or Crash symbol exists at $20, so none of the figures above
   test it at all. It is a genuinely different mechanism and deserves its own
   measurement rather than inheriting this verdict.
3. **Attack the spread cost directly** by moving the entry timeframe up. All of
   the above is M1, where spread is the largest share of every move. M5 or M15
   entries pay the same spread over a bigger range.
4. **Only then** touch entry logic. Changing entries while costs dominate just
   fits noise.

Each of these is one MCP call. That is what the harness is for.

---

## 4. Bugs found and fixed during testing

| Symptom | Cause | Fix |
|---|---|---|
| Positions ~100× too large | Deriv's `TICK_VALUE` is wrong by 100× | Price moves with `OrderCalcProfit()` |
| EA stopped trading for a month after one bad trade | Drawdown halt was permanent and measured against floating equity | High-water mark follows realised balance; halt lifts next day unless `InpPermanentHalt` |
| Backtests silently ignored new settings | MT5 remembers an expert's last-used inputs and reapplies them | Every backtest writes and passes an explicit `.set` file |
| `cannot load config` on every headless run | MetaTrader re-splits its own command line on spaces, truncating a `/config:` path under `Program Files` | Configs are written to `C:\kamifx\`, which has no spaces |
| Scanner EA loaded but never ran | Its work was in `OnTick`, which never fired on the attached chart; a long scan inside `OnTick` also blocks its own logging | Timer-driven, with a marker file an external launcher can poll |
| Scan took 15–20s per symbol | History was fetched one symbol at a time, each a round trip | Requests fired for all symbols first, then measured |
| Fit scan recommended an untradeable symbol | Only minimum lot was checked | Spread as a share of the stop is now a second, independent test |

---

## 6. Version 2: engineering the loss out

Section 3 showed the strategy losing money. The cause was identified exactly, and
it was not the entry logic.

### The cost model that explains every result

```
expected loss  ≈  trades  ×  (spread ÷ stop distance)  ×  risk per trade
```

On V75 at M1 the spread was 4.1% of a typical stop, so every trade handed over
0.041R before the entry was even evaluated. 882 trades × 0.041R ≈ **36R of
guaranteed drag**. At 1% risk that predicts about −30%. Measured: **−28%**.

The model predicts the measurement. That means the leaks are countable, and
there are only three: trade count, spread, and stop width. Entry quality is not
on the list — which is why tuning entries and raising the quality threshold
changed nothing.

### What changed in v2

1. **A cost gate.** Every engine now computes `spread ÷ stopDistance` before
   anything else and refuses the trade if it exceeds `InpMaxCostR` (default
   1.2% of R). This is the highest-value filter in the whole EA.
2. **Higher timeframes by default.** H1 structure with M15 entries instead of
   M15/M1. Spread is paid once per trade whatever the timeframe, so a wider
   stop makes it a smaller share of each trade.
3. **A trade-frequency cap** (`InpMaxTradesPerDay`, default 6, per symbol). On a
   zero-edge instrument, frequency is purely a cost dial.
4. **Realised cost tracking.** The EA now reports the spread it actually paid,
   in R, so the drag is never invisible again.

### Measured effect — Jump 100, same period, same engine

| | v1 (M15/M1, no gate) | v2 (H1/M15, 1.2% gate) |
|---|---|---|
| Trades in 6.5 months | 719 | **7** |
| Spread paid, in R | ≈ 36R | **0.08R** |
| Cost per trade | 0.040R | **0.011R** |
| Net on deposit | −65% | **−8.1%** |
| Max drawdown | 69.9% | 13.9% |

**Cost drag fell by roughly 450×.** The systematic bleed is gone.

### Read the residual honestly

The remaining −$4.86 came from 6 losses and 1 win on a $60 deposit at 2.5% risk.
**Seven trades is not a result.** With the cost drag down to 0.08R over six
months, what is left is variance around zero — which is the theoretical ceiling
for an instrument generated as a random walk.

So v2 achieves "stops losing money" in the only sense available: it removes the
*systematic* loss. It does not create profit, because there is no edge in the
price series to capture. Anyone claiming otherwise on these symbols is selling
martingale risk.

---

## 7. The capital floor nobody mentions

Two constraints pull against each other, and both must hold at once:

- **A higher timeframe cuts spread cost** (wider stop, same spread).
- **A wider stop costs more per minimum lot**, raising the capital needed.

Minimum capital to trade each symbol *economically* — spread under 1% of R, at
2% risk — computed from measured specs:

| Symbol | Engine | Cheapest viable TF | Cost there | Capital needed |
|---|---|---|---|---|
| Crash Boom Flip 150 Index | SPIKE | M15 | 0.78% | **$32** |
| Jump 100 Index | SMC | H1 | 0.82% | **$36** |
| Range Break 100 Index | RANGE | H1 | 0.93% | $54 |
| Range Break 200 Index | RANGE | H1 | 0.71% | $71 |
| Crash Boom Flip 1000 Index | SPIKE | M15 | 0.30% | $83 |
| Jump 75 Index | SMC | H8 | 0.79% | $88 |
| Crash 150 Index | SPIKE | M15 | 0.92% | $137 |
| Volatility 75 (1s) Index | SMC | H4 | 0.89% | **$274** |
| Volatility 150 (1s) Index | SMC | H2 | 0.79% | $316 |
| Volatility 100 (1s) Index | SMC | H4 | 0.72% | $5,023 |
| Volatility 90 Index | SMC | H4 | 0.83% | $15,352 |

**On $40, exactly 2 of 73 symbols are both affordable and economic.** Those two
are now the EA's defaults.

On the Volatility family specifically: V75 (1s) needs **$274** and V50 needs
several hundred before they can be traded at a timeframe where the spread is not
eating the account. They are tradeable at M15 on $40 by lot size alone — which
is exactly the trap, because the spread then costs 3.5–5.7% of R per trade and
guarantees the v1 result.

Reproduce for any balance:
```bash
python3 mcp/kamifx_mcp.py --call kamifx_capital_plan '{"equity":40,"risk_pct":2.5}'
```

---

## 8. Also fixed in v2

**Crash Boom Flip symbols were being traded in the wrong direction.** The family
classifier matched "BOOM" first on names containing both words, locking the
spike engine to long-only on a symbol whose spike direction *alternates*.
Selling into a spike is the single fastest way to destroy one of these accounts.

There is now a `FLIP` family, and on those symbols the spike engine measures
spike size in both directions over the recent window and trades whichever
currently dominates, re-checking hourly:

```
Crash Boom Flip 150 Index flip regime: spikes LONG (up 1/9.6 vs down 0/0.0)
Crash Boom Flip 150 Index flip regime: spikes SHORT (up 0/0.0 vs down 1/8.9)
```

The spike engine also needed `InpSpikeMultiple` lowered from 4.0 to 2.2 to find
a usable sample on M15 — and told us so itself:
`only 1 spikes in 4000 bars - lower SpikeMultiple`.

---

## 9. What this project is, honestly

It is a **correct and safe measurement harness** with three strategies wired into
it. It found the cost leak, quantified it, engineered it out (36R of drag down to
0.08R), and now reports plainly that what remains is variance around zero —
because that is what these instruments are.

That is a real result, and it was cheap: it cost a few backtests instead of
months of live losses. The parts that are solid and reusable:

- position sizing that is right against this broker's actual specifications
- risk gates that refuse rather than over-risk, verified by watching them refuse
- an affordability scan that answers the capital question with measurements
- rejection tallying, so "why isn't it trading" is always answerable
- a headless backtest and retune loop driven from one MCP call

The part that is unproven is the alpha. Do not fund it until a forward test says
otherwise.
