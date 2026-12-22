# KamiFX

**MetaTrader 5 risk tooling and automation** — a broker specification auditor, a
position-sizing and cost analyser, headless MT5 control on macOS, and an MCP
server that lets an AI assistant drive all of it.

Ships with a three-engine Expert Advisor for Deriv synthetic indices as a worked
example. **The example loses money, and its results are published in full.** The
tooling that proved it does is the part worth having.

Built and tested against **MetaTrader 5 build 6410 on Deriv**, under the Wine
wrapper on macOS.

[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
![MQL5](https://img.shields.io/badge/MQL5-MetaTrader%205-orange)
![Python](https://img.shields.io/badge/python-3.9%2B-green)
![Dependencies](https://img.shields.io/badge/dependencies-none-brightgreen)

> **Start here if you are evaluating this repo.** The bundled strategies tested
> at profit factor 0.81–0.95 — consistently unprofitable — and
> [docs/FINDINGS.md](docs/FINDINGS.md) publishes every number, including the ones
> that make the work look bad. Reach for this project to find out *what your
> account can actually trade* and *why a strategy is losing*, not to generate
> income. Three things here you probably cannot get elsewhere:
>
> 1. **A broker specification audit.** Deriv reports `SYMBOL_TRADE_TICK_VALUE`
>    for Volatility 75 **100× smaller** than a point is really worth. Every EA
>    that sizes from that field silently over-risks by 100×. Check yours.
>    → [docs/posts/deriv-tick-value-bug.md](docs/posts/deriv-tick-value-bug.md)
> 2. **A cost model that predicts your losses.**
>    `loss ≈ trades × (spread ÷ stop) × risk` matched a measured result to within
>    2 percentage points. If your EA loses roughly what that predicts, your
>    entries are not the problem.
> 3. **MetaTrader under AI or CI control** — 13 MCP tools and headless
>    compile/backtest/attach on macOS, standard library only.

---

## Before you install: what this does and does not do

Deriv's volatility indices are generated as geometric Brownian motion with
constant volatility — price increments are independent and identically
distributed. There is no mean reversion, no momentum and no autocorrelation to
exploit, so **no price-pattern strategy has positive expectancy on them.**

What that means in practice, measured on a real account:

```
expected loss  ≈  trades  ×  (spread ÷ stop distance)  ×  risk per trade
```

This EA's job is therefore **not losing money**: it drives that equation toward
zero by refusing expensive trades, trading higher timeframes where the same
spread is a smaller share of each move, and capping trade frequency. Its risk
controls then keep a bad run from becoming a terminal one.

**Realistic ceiling: around breakeven.** If you were told an EA on these symbols
delivers stable daily profit, what was being sold to you was martingale risk.
See [docs/EXPECTATIONS.md](docs/EXPECTATIONS.md) and
[docs/FINDINGS.md](docs/FINDINGS.md) for the full numbers.

---

## What this project is good for

Short version: **the measurement tooling is the product; the strategies are the
worked example.** If you came looking for a profitable EA, read
[docs/FINDINGS.md](docs/FINDINGS.md) first and save yourself the money.

### If you trade Deriv synthetics

**Find out what your account can actually trade, before you lose money finding
out.** One command returns, for every symbol on your account, the minimum
achievable risk per trade, the spread as a share of a realistic stop, and the
capital needed to trade it economically. Most people discover the minimum-lot
wall by blowing an account into it.

**Audit your broker's numbers.** Deriv reports `SYMBOL_TRADE_TICK_VALUE` for
Volatility 75 as 100× smaller than a point is actually worth. Any EA sizing from
that field over-risks by 100× and fails silently — your risk setting simply
stops meaning anything. This EA derives point value from `OrderCalcProfit()` and
prints both numbers side by side so the discrepancy is visible. **Run it against
your broker before trusting any EA you own, including ones you paid for.**

**Understand why your EA loses.** The cost model here explains losses to within
2 percentage points:
`expected loss ≈ trades × (spread ÷ stop) × risk`. If your strategy loses about
what that predicts, your entries are not the problem and no amount of indicator
tuning will help.

### If you build MQL5 EAs

Reusable, broker-verified components, independent of the strategies:

| Module | What it solves |
|---|---|
| `SymbolProfile.mqh` | Broker-truthful point value, family classification, affordability |
| `RiskManager.mqh` | Fractional sizing with a min-lot guard that **refuses** rather than over-risks; daily loss cap, recoverable drawdown halt, loss-streak cooldown, portfolio risk cap |
| `TradeManager.mqh` | Partial exits, break-even, ATR + structure trailing, all stop changes pre-validated against stops/freeze levels |
| `MarketStructure.mqh` | Fractal swings, BOS/CHOCH, liquidity sweeps — confirmed swings only, never revised after the fact |
| `OrderBlocks.mqh` | Order blocks defined by measured displacement + structure break + FVG, with mitigation tracking — not "the last opposite candle" |
| `VolumeProfile.mqh` | Fixed-range profile, POC/value area/low-volume nodes |
| `StateBridge.mqh` | File-based IPC so an external process can read state and send commands to a live EA |

**Rejection tallying** is the feature worth stealing. The EA counts every reason
it declined to trade and prints a ranked summary when it stops:

```
--- Jump 100 Index: 18875 evaluations, 11 signals, 7 trades,
    0.08R paid in spread (0.011R per trade) ---
    20414 x  cost 3.40% of R too high (cap 1.20%)
     8871 x  price not in an aligned order block
```

"Why isn't my EA trading?" stops being guesswork. So does "what is this costing
me?"

### If you want MetaTrader under AI or CI control

This is the part with the least prior art.

- **An MCP server for MetaTrader** (13 tools, Python standard library only, no
  dependencies) exposing live state, trade analytics, risk controls, compile,
  deploy and backtest.
- **Headless MT5 on macOS via the Wine wrapper** — compile with MetaEditor, run
  the Strategy Tester, and attach an EA to a live chart unattended, all from the
  command line. Several non-obvious traps are already solved: MetaTrader
  re-splits its own command line on spaces so a `/config:` path under
  `Program Files` is silently truncated; live charts read inputs from
  `MQL5/Presets` while the tester reads `MQL5/Profiles/Tester`; MT5 reuses an
  expert's last-used inputs unless you pass an explicit `.set`; expert, terminal
  and tester logs live in three different directories.
- **Reproducible backtests** driven from one call, with parameters pinned.

If you are wiring MetaTrader to an agent, a CI pipeline or a research loop,
`mcp/kamifx_mcp.py` and `tools/` are probably what you want, and the strategies
are irrelevant to you.

### What it will not do

- **It will not make money.** Measured: profit factor 0.81–0.95, consistently
  negative. See [docs/FINDINGS.md](docs/FINDINGS.md).
- **It will not find an edge in a random walk**, because there isn't one to find.
- **It is not a signal service, a martingale, or a grid.** There is deliberately
  no averaging-down and no recovery multiplier anywhere in it.

---

## Part 1 — Installation

### What you need

- MetaTrader 5 (build 6400+), logged into a Deriv account
- Python 3.9 or newer (for the MCP server only; the EA needs nothing)
- macOS with the official MT5 Wine wrapper, or Windows

### Step 1: find your MT5 data folder

In MetaTrader: **File ▸ Open Data Folder**. That folder contains `MQL5`.

On macOS with the Wine wrapper it is usually:

```
$HOME/Library/Application Support/net.metaquotes.wine.metatrader5/drive_c/Program Files/MetaTrader 5
```

If MT5 runs in portable mode (a `portable.txt` next to `terminal64.exe`), the
data folder is the install folder itself, as above. Otherwise it is under
`AppData/Roaming/MetaQuotes/Terminal/<ID>`.

### Step 2: copy the files in

**macOS, automatic:**

```bash
cd /path/to/kamiFX
./tools/deploy.sh
```

Set `MT5_ROOT` first if your install differs:

```bash
MT5_ROOT="/your/data/folder/MetaTrader 5" ./tools/deploy.sh
```

**Any platform, by hand** — copy into the data folder, keeping the structure:

| From the project | Into the data folder |
|---|---|
| `EA/KamiFX_Synthetics.mq5` | `MQL5/Experts/KamiFX/` |
| `EA/KamiFX_FitScanEA.mq5` | `MQL5/Experts/KamiFX/` |
| `EA/Scripts/KamiFX_AccountFitScan.mq5` | `MQL5/Scripts/KamiFX/` |
| `EA/Include/KamiFX/*.mqh` (12 files) | `MQL5/Include/KamiFX/` |

The `Include/KamiFX/` folder is required — the EA will not compile without it.

### Step 3: compile

**In MetaEditor (any platform):** open
`MQL5/Experts/KamiFX/KamiFX_Synthetics.mq5` and press **F7**. Expect
`0 errors, 0 warnings`. Repeat for `KamiFX_FitScanEA.mq5` and
`Scripts/KamiFX/KamiFX_AccountFitScan.mq5`.

**macOS, automatic:**

```bash
./tools/compile.sh
```

### Step 4: turn on algo trading

Two separate switches, and both must be on:

1. **The toolbar button** labelled *Algo Trading* — it must be green.
2. **Tools ▸ Options ▸ Expert Advisors ▸ Allow algorithmic trading** — ticked.

If the EA shows a sad face on the chart, one of these is off. Leave *Allow DLL
imports* **off**; this EA never needs it.

### Step 5: restart MetaTrader

In the Navigator you should now see **Expert Advisors ▸ KamiFX ▸
KamiFX_Synthetics**. If not, right-click Navigator ▸ **Refresh**.

---

## Part 2 — Setting it up for your account size

This step is not optional. On a small account the broker's **minimum lot size**,
not the strategy, decides what you can trade.

### Run the affordability scan

**From MetaTrader:** Navigator ▸ Scripts ▸ KamiFX ▸ double-click
**KamiFX_AccountFitScan**. Set `InpEquity` to your real balance and `InpRiskPct`
to your risk cap, then OK. Results appear in the **Experts** tab (the Toolbox at
the bottom) and in `MQL5/Files/kamifx/account_fit.csv`.

**Or headlessly, with MetaTrader closed:**

```bash
python3 mcp/kamifx_mcp.py --call kamifx_fit_scan '{"equity":40,"risk_pct":3}'
```

A symbol is only reported tradeable when **both** tests pass: the minimum lot
fits your risk cap, **and** the spread is a sane share of the stop. Checking
only lot size will recommend symbols that are uneconomic to trade.

### What the scan found on a real Deriv account

| Starting balance | Symbols that are affordable **and** economic to trade |
|---|---|
| $20 | none, at a sane cost per trade |
| $40 | Crash Boom Flip 150 (M15), Jump 100 (H1) — **2 of 73** |
| $90 | the above plus Range Break 100/200, Crash Boom Flip 1000, Jump 75 |
| $300+ | Volatility 75 (1s), Volatility 150 (1s), Crash/Boom proper |
| $1000+ | comfortable choice across the whole list |

"Economic" is the important word. Many symbols pass the lot-size test at $40 and
are still a guaranteed loss, because the spread eats 3–6% of every stop. Get the
combined answer with:

```bash
python3 mcp/kamifx_mcp.py --call kamifx_capital_plan '{"equity":40,"risk_pct":2.5}'
```

Measured minimums, so you can plan:

| Symbol | Min risk on $20 | Min risk on $40 | Needs for 2% risk |
|---|---|---|---|
| Jump 100 Index | 1.8% | 0.9% | $18 |
| Jump 75 Index | 1.6% | 0.8% | $16 |
| Volatility 75 (1s) Index | 6.9% | 3.4% | $69 |
| Volatility 50 Index | 9.2% | 4.6% | $92 |
| Crash 1000 Index | 10.9% | 5.5% | $109 |
| Volatility 75 Index | 19.3% | 9.6% | $193 |
| Volatility 100 Index | 22.4% | 11.2% | $224 |
| Boom 1000 Index | 32.3% | 16.2% | $323 |
| Step Index | 33.9% | 17.0% | $339 |

Note that **Volatility 250 (1s)** has the smallest risk per minimum lot of
anything on the account (0.38% on $20) and is still rejected — its spread is 22%
of a typical stop, so you would pay a fifth of your stop just to open.

### Set your symbol list

Put what the scan approved into `InpSymbols`, comma separated:

```
Crash Boom Flip 150 Index,Jump 100 Index
```

Spelling must match the broker exactly, including `Index` and any `(1s)`.
Copy the names from Market Watch.

---

## Part 3 — Running it

### Attaching the EA

Open **one** chart of any symbol in your list, then drag
**KamiFX_Synthetics** onto it. The EA trades the whole list from that single
chart — you do not need a chart per symbol.

Recommended chart timeframe: **M15**, matching the default entry timeframe.

In the dialog that opens:

- **Common** tab: tick *Allow Algo Trading*.
- **Inputs** tab: set `InpSymbols` and `InpRiskPercent`, leave the rest.

A **smiling face** in the top-right of the chart means it is live. The on-chart
panel then shows equity, daily P&L, drawdown, open risk and a line per symbol
explaining what each engine is currently waiting for.

### Settings that matter most

| Input | Default | What it does |
|---|---|---|
| `InpSymbols` | `Crash Boom Flip 150 Index,Jump 100 Index` | What to trade. Set from the scan. |
| `InpRiskPercent` | 2.5 | Risk per trade, % of equity |
| `InpSkipUnaffordable` | true | **Leave on.** Refuses symbols whose min lot breaks the cap |
| `InpAllowMinLotOverride` | false | Turning this on knowingly over-risks |
| `InpMaxCostR` | 0.012 | **The decisive setting.** Max spread as a share of the stop. Raising it is how accounts bleed |
| `InpMaxTradesPerDay` | 6 | Per symbol. Frequency is a cost dial |
| `InpMaxDailyLossPct` | 5.0 | Stops new entries for the day |
| `InpMaxDrawdownPct` | 20.0 | Halts; resumes next day unless `InpPermanentHalt` |
| `InpMaxTotalRiskPct` | 3.0 | Cap on combined open risk |
| `InpSmcHTF` / `InpSmcLTF` | H1 / M15 | Structure and entry timeframes |
| `InpEnableBridge` | true | Required for the MCP server to see anything |

Every input is documented in [docs/STRATEGY.md](docs/STRATEGY.md).

### Checking it is working

Three places to look:

1. **The chart panel** — live state and per-symbol reasoning.
2. **Toolbox ▸ Experts tab** — startup report, every order, every rejection with
   its reason.
3. **`MQL5/Files/kamifx/`** — `state.json` refreshed every 5s, `events.log`,
   and `trades.csv` once trades close.

Normal startup looks like this:

```
=== KamiFX Synthetics 1.0.0 starting ===
account <account> on Deriv-Demo, equity 40.00 USD, leverage 1:500
Jump 100 Index | JUMP/SMC | digits=2 point=0.01 minLot=0.1 ...
   $/pt/lot=0.01000000 | minRisk=$0.5287 (1.32%)
armed Jump 100 Index with the SMC engine
ready: 1 symbol(s) armed, 0 skipped
```

**"no tradeable symbols after screening"** is the commonest message and it is
not a fault — your symbols cost more than your risk cap allows. Run the scan,
pick affordable symbols, or raise `InpRiskPercent` deliberately.

### If it never trades

By design it trades rarely. Before changing anything, read the reason tally the
EA prints when it stops, which names the exact gate doing the rejecting:

```
--- Jump 100 Index: 63344 evaluations, 0 signals, 0 trades,
    0.00R paid in spread ---
    20414 x  cost 3.40% of R too high (cap 1.00%)
     8871 x  price not in an aligned order block
     3002 x  in zone, waiting for LTF confirmation
```

That first line tells you to raise `InpMaxCostR` or move to a higher timeframe.
Guessing is unnecessary — the EA always explains itself.

---

## Part 4 — The MCP server (optional)

Lets an AI assistant read the EA's state, analyse performance, change risk
settings, compile and backtest. Pure Python standard library, nothing to install.

Already registered for this folder in `.mcp.json`. To add it elsewhere:

```bash
claude mcp add kamifx -- python3 /path/to/kamiFX/mcp/kamifx_mcp.py
```

Or call any tool straight from a shell:

```bash
python3 mcp/kamifx_mcp.py --selftest                  # health check, start here
python3 mcp/kamifx_mcp.py --call kamifx_status '{}'
python3 mcp/kamifx_mcp.py --call kamifx_performance '{}'
python3 mcp/kamifx_mcp.py --call kamifx_control '{"action":"pause"}'
```

12 tools: status, performance, control, events, fit_scan, account_fit, backtest,
compile, deploy, terminal_log, tester_log, paths. Full list in
[docs/MCP.md](docs/MCP.md).

`kamifx_backtest` and `kamifx_fit_scan` need **MetaTrader closed** — they drive
the terminal themselves. Everything else needs it **open**.

---

## Part 5 — Before you risk money

1. **Demo for a month minimum.** Backtests exclude live spread variation,
   slippage and connection gaps.
2. **Judge monthly, never daily.** With any realistic win rate, individual days
   are coin flips. A 10-loss streak at 2% risk is −20%, and the backtests show
   9–11 streaks routinely.
3. **Judge on profit factor, not net profit.** Below about 1.1 is noise plus
   costs, however good the curve looks.
4. **Never raise risk to make the numbers bigger.** At 10% per trade a normal
   six-loss streak costs you 47% of the account.

---

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `cannot open file Include/KamiFX/Core.mqh` | The include folder was not copied. Re-run `deploy.sh`, or copy all 12 `.mqh` files to `MQL5/Include/KamiFX/`. |
| Sad face on the chart | Algo Trading off. Check both the toolbar button and Tools ▸ Options. |
| `no tradeable symbols after screening` | Your symbols need more capital than you have. Run the scan. |
| EA runs but never trades | Read the reason tally in the Experts tab; usually `InpMaxCostR` or the timeframe. |
| Position sizes look wrong | Check the startup log's `$/pt/lot` line. Deriv misreports `TICK_VALUE` by 100× on some symbols; this EA works around it. |
| Backtest ignores your settings | MT5 reuses an expert's last-used inputs. Pass `params` to `kamifx_backtest`, or re-set them in the tester dialog. |
| Backtest `symbol synchronization error` | The tester models one symbol only. Test the list one symbol at a time. |
| MCP tool says `state.json not found` | EA not attached, or `InpEnableBridge` is false. |

---

## Documentation

| | |
|---|---|
| [docs/FINDINGS.md](docs/FINDINGS.md) | What testing showed, with reproducible numbers |
| [docs/EXPECTATIONS.md](docs/EXPECTATIONS.md) | What is achievable, and the arithmetic behind it |
| [docs/STRATEGY.md](docs/STRATEGY.md) | How each engine decides; every risk gate |
| [docs/MCP.md](docs/MCP.md) | The control bridge and its tools |
| [docs/BACKTESTING.md](docs/BACKTESTING.md) | Testing properly, and five ways backtests lie |
| [docs/posts/deriv-tick-value-bug.md](docs/posts/deriv-tick-value-bug.md) | Write-up: Deriv reports `TICK_VALUE` 100x too small on Volatility 75 |

---

## License and contributing

Licensed under the **Apache License 2.0** — see [LICENSE](LICENSE) and
[NOTICE](NOTICE). You may use, modify and redistribute this commercially,
provided you keep the copyright notice and state your changes. It includes an
express patent grant, which matters for anything you might build on top.

**Please read [NOTICE](NOTICE) before deploying.** It carries the trading risk
notice, including the authors' own finding that the bundled strategies are
unprofitable.

Contributions welcome, particularly:

- Broker specification audits — does your broker also misreport `TICK_VALUE`?
  Add results for other brokers and symbol families.
- Cost analysis for instruments beyond Deriv synthetics.
- Additional MCP tools, or support for MetaTrader on Windows and Linux.

If you submit a strategy, **submit the backtest with it, including the losing
configurations.** A result without a method is not a result. If this repository
is useful to you mainly because of the MCP server and the headless automation,
that is the expected outcome and worth saying in an issue.
