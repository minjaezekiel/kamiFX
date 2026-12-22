# How the EA decides

Three engines. The EA reads each symbol's name and broker specs at startup and
assigns the right one automatically — you never pick.

| Family | Engine |
|---|---|
| Volatility 10/25/50/75/100 (incl. 1s), Jump 10–100, forex/metals | `SMC` |
| Boom 300/500/1000, Crash 300/500/1000 | `SPIKE` |
| Step Index, Range Break 100/200 | `RANGE` |

Everything below runs on **closed bars only**. No decision is ever made from a
forming candle, which is what makes backtest and live behaviour agree.

---

## SMC engine — structure, order blocks, displacement

Source: [`SmcEngine.mqh`](../EA/Include/KamiFX/SmcEngine.mqh)

### Step 1 — bias, from structure on the higher timeframe (default M15)

Swing points are **fractals**: a high with N lower highs on both sides (N =
`SwingStrength`, default 2). The last N bars are never treated as confirmed
swings, so a swing cannot be revised after the EA has acted on it.

From the swing sequence:
- higher highs **and** higher lows → bullish structure
- lower highs **and** lower lows → bearish structure

Then the more decisive statement: a **close** beyond the last confirmed swing.
- in the same direction as the previous break → **BOS** (continuation)
- against it → **CHOCH** (character change)

A confirmed break overrides the swing sequence, because it is newer information.

### Step 2 — order blocks, strictly defined

A box drawn on "the last opposite-coloured candle" is not an order block; it is a
candle. This EA requires all of:

1. The candle is the last one against the move that follows it.
2. The leg that follows displaces at least `ObMinDisplaceATR` ATRs (default 1.2)
   away from the block, within `obImpulseBars` bars.
3. That leg **breaks a prior swing** — displacement without a structure break is
   just noise.
4. The leg never closed back through the block while forming it.

Optional quality flags, both scored:
- **FVG** — a fair value gap inside the leg (`low[i-2] > high[i]` for bullish).
- **Sweep** — the block formed right after price took out a local extreme and
  closed back inside it, i.e. stops were harvested first.

A block is **mitigated and retired** once a candle *closes* through its far side.
Wicks through it do not kill it.

### Step 3 — entry, on the lower timeframe (default M1)

Price must be trading inside an unmitigated block aligned with the HTF bias.
Then the last closed M1 bar must confirm, via one of:

- **engulfing** — closes beyond the prior bar's extreme, prior bar opposite colour
- **rejection wick** — over half the bar's range is the wick into the zone
- **momentum shift** — closes beyond the prior bar with body > 55% of range

Blocked if RSI is already at an extreme against the trade (default: no buying
above 72, no selling below 28). You cannot buy a zone that has already run.

### Step 4 — stop, targets, score

- **Stop:** beyond the zone's far edge plus `SlAtrBuffer` ATRs (default 0.35),
  widened if the broker's minimum stop distance demands it.
- **TP1:** 1R, where `PartialPct` of the position is closed.
- **Runner:** the liquidity pool the move is hunting — the nearest untouched
  swing on the other side — or the next thin shelf in the volume profile.
  Falls back to an R multiple if neither is far enough away.

Quality score, 0–100, thresholded by `SmcMinQuality` (default 55):

| Input | Contribution |
|---|---|
| base | 35 |
| displacement strength | up to +20 |
| FVG present | +10 |
| formed on a liquidity sweep | +12 |
| break agrees with the trade | +8 |
| CHOCH in our direction | +5 |
| confirmation type | +4 to +6 |
| volume-profile confluence | −12 to +12 |
| target ≥ 2R away | +6 |

The score is written into the trade comment (`KFX|SMC|Q72`), so
`kamifx_performance` can later tell you whether high scores actually earned more
than low ones. **If they don't, the scoring is wrong and should be changed.**

---

## SPIKE engine — Boom and Crash

Source: [`SpikeEngine.mqh`](../EA/Include/KamiFX/SpikeEngine.mqh)

### The one rule that matters

**Boom spikes up. Crash spikes down. Only ever trade in the spike direction.**

Selling the Boom drip wins 95% of the time and still blows the account, because
the 5% is a single candle that erases hundreds of wins. The EA hard-codes
direction from the symbol family. There is no input to override it. This is
deliberate.

### Learning the instrument

On startup, and hourly after, the engine scans up to 4,000 M1 bars and measures:

- median candle range — the baseline for "normal"
- every candle whose excursion in the spike direction exceeds
  `SpikeMultiple` × that median (default 4×) — these are the spikes
- **median spike size** — used to set the target
- **median bars between spikes** — used for timing
- bars since the most recent spike

These statistics are visible in `kamifx_status`, so you can confirm the engine
has correctly characterised the instrument before trusting it.

### Entry conditions — all must hold

1. **Not immediately after a spike.** `PostSpikeCooldown` bars (default 15);
   price typically gives a spike back.
2. **Statistically due.** Bars since the last spike exceeds the
   `SpikeDueQuantile` percentile of historical intervals (default 45th).
3. **Deep in the drip.** Price is at least `SpikeMinDripATR` ATRs (default 1.5)
   the wrong side of the 50-EMA.
4. **Momentum extreme.** RSI below 30 on Boom, above 70 on Crash.
5. **The drip has stalled.** Last closed bar took out the prior bar's extreme and
   closed back the other way.
6. **Attempt cap.** At most `SpikeMaxAttempts` tries (default 3) per drip cycle,
   reset when a spike actually fires.

Stop is `SpikeSlAtr` ATRs (default 1.6) — tight, because the thesis is "a spike
happens soon", and if it doesn't, the thesis is wrong. Target is
`SpikeTpFraction` of the median spike (default 0.55), which given spike sizes
usually lands at 4–8R. No partial exit: a spike is one event, you are in or out.

### Be clear-eyed about condition 2

Spike timing on these feeds is close to **memoryless** — "a spike is due" is a
genuinely weak signal, in the same way a coin that has landed heads nine times
is not due for tails. Conditions 3–5 are doing most of the real work, by
locating overextension rather than predicting a clock. Expect **70–80% of these
trades to lose.** That is the design, not a malfunction. The engine is profitable
only if the 4–8R winners arrive often enough, and whether they do is exactly
what forward testing is for.

---

## RANGE engine — Step Index, Range Break

Source: [`RangeEngine.mqh`](../EA/Include/KamiFX/RangeEngine.mqh)

ADX picks the regime (`AdxTrendLevel`, default 28).

**Quiet regime — fade the value-area edges.** Price pushes past VAH/VAL by
`RangeEdgePush` ATRs and closes back inside, with RSI confirming. Target is
`tpPocFraction` of the way back to the POC (default 80%), stop beyond the
rejection extreme. High win rate, roughly 1R payoff.

**Trending regime — trade the breakout instead.** Price closes beyond the
profile's range edge by `breakoutAtr` ATRs with structure agreeing. Target 2R.
The regime switch exists so the engine does not spend a trend repeatedly fading
it, which is how mean-reversion systems die.

Step Index is near a random walk with a fixed step and a very tight spread.
There is no directional edge to extract; the distributional structure is all
there is. Keep expectations correspondingly small, and see
[EXPECTATIONS.md](EXPECTATIONS.md#4-honest-notes-on-each-engine).

---

## Shared: position management

Source: [`TradeManager.mqh`](../EA/Include/KamiFX/TradeManager.mqh)

This is where the expectancy actually comes from.

1. **Partial at TP1** — close `PartialPct` (default 50%) at 1R. Skipped
   automatically when the broker's minimum lot means the position cannot be
   split, which is common on a small account.
2. **Break-even** — at `BreakEvenR` (default 1.0), the stop moves to entry plus
   `BeLockR` (default 0.1R), so the trade can no longer lose.
3. **Trailing** — from `TrailStartR` (default 1.2R), the stop trails at
   `TrailAtrMult` ATRs (default 2.0) and, with `TrailStructure` on, also ratchets
   behind the last three bars' extreme. It only ever moves favourably.
4. **Time stop** — optional; closes a trade that has gone nowhere after N hours.

Every stop modification is checked against the broker's stops and freeze levels
first, so the EA does not spam rejected modify requests.

## Shared: risk gates

Source: [`RiskManager.mqh`](../EA/Include/KamiFX/RiskManager.mqh)

Checked before every entry. Any one of them blocks the trade, and the reason is
written to `state.json` where `kamifx_status` will show it.

| Gate | Default | Effect |
|---|---|---|
| risk per trade | 1% | position size derived from the actual stop distance |
| min-lot guard | on | **refuses** a trade whose minimum lot exceeds the cap |
| daily loss limit | 5% | no new entries for the rest of the day |
| drawdown halt | 20% | halts the EA entirely until you clear it |
| portfolio risk cap | 3% | caps combined open risk across all symbols |
| loss-streak cooldown | 4 losses | 90-minute pause |
| daily profit target | off | optional: bank the day and stop |

The min-lot guard is the one that matters on $20. It is why the EA may announce
at startup that it is trading fewer symbols than you listed — see
[EXPECTATIONS.md](EXPECTATIONS.md#1-2-risk-on-20--blocked-by-lot-sizes-not-by-strategy).
