# Backtesting, and how not to fool yourself

## Running one

MetaTrader must be **closed** — the tester is driven from the command line and
needs exclusive use of the data folder.

```bash
cd /path/to/kamiFX
python3 mcp/kamifx_mcp.py --call kamifx_backtest '{
  "symbol": "Volatility 75 Index",
  "from_date": "2026.06.01",
  "to_date": "2026.12.15",
  "period": "M1",
  "model": 1,
  "deposit": 500,
  "params": {"InpSymbols": "Volatility 75 Index", "InpRiskPercent": 1.0}
}'
```

It writes a config, launches the terminal, waits for the run, stops it, finds the
HTML report and prints the headline figures.

`model`: `0` every tick, `1` one-minute OHLC (default, fast, adequate for
bar-close strategies like this one), `2` open prices only.

## Five rules this project learned the hard way

**1. Always pass `params`.** MetaTrader remembers the last inputs used for an
expert and silently reapplies them. A backtest without an explicit parameter
file may be testing settings from a run you have forgotten. `kamifx_backtest`
writes a `.set` for every run for this reason — including an empty one, which
forces compiled defaults.

**2. One symbol per run.** The tester only models the chart symbol properly;
other symbols come back as `symbol synchronization error`. The EA detects tester
mode and ignores the symbol list, testing the chart symbol alone, and says so in
the log. Backtest the basket one symbol at a time.

**3. Choose a deposit that does not pin you to the minimum lot.** On $20 the EA
correctly refuses nearly everything, so you measure the lot constraint rather
than the strategy. To judge the *strategy*, use a deposit where risk sizing is
free (Volatility 75 needs about $200 before 2% risk is even expressible), then
re-run at your real balance to see what you can actually deploy. These are two
different questions and both matter.

**4. Zero trades means read the log, not re-run.** The EA tallies every
rejection reason and prints a summary when it stops:

```
--- Volatility 250 (1s) Index: 63344 evaluations, 0 signals, 0 trades ---
     67 x  spread 0.00179 too wide vs ATR 0.00144
```

That one line explained a symbol that looked affordable and was not. Find it with:

```bash
python3 mcp/kamifx_mcp.py --call kamifx_tester_log '{"lines":120}'
```

Note that **expert logs and terminal logs are different files**: terminal events
in `logs/`, EA output in `MQL5/Logs/`, tester runs in
`Tester/Agent-*/logs/`.

**5. Judge on profit factor, not net profit.** Net profit scales with deposit
and risk and tells you nothing portable. Profit factor below about 1.1 is noise
plus costs however good the equity curve looks.

## Reading a result

| Figure | What it means | What to want |
|---|---|---|
| Profit factor | gross win ÷ gross loss | > 1.15, ideally > 1.3 |
| Expected payoff | money per trade | positive, and stable across periods |
| Total trades | sample size | 200+ before believing anything |
| Balance drawdown maximal | the worst stretch | under 25% at 1–2% risk |
| Maximal consecutive losses | what you must sit through | multiply by your risk and ask if you could stand it |

A 10-loss streak at 2% risk is −20%. The backtests here show 9–11 streaks
routinely. Any plan that assumes daily profits has not accounted for this.

## Walk-forward, before you believe a parameter

The parameter sweep in [FINDINGS.md](FINDINGS.md) tuned exits on one symbol over
one period. That is in-sample fitting, and it is how backtests lie.

Before trusting any setting:

1. Tune on the first half of the data only.
2. Run the chosen settings, untouched, on the second half.
3. If the second half disagrees, the setting is noise. Discard it.

A parameter that only works on the period it was chosen on is not a parameter,
it is a memory of that period.

## Then forward test

Backtests on synthetic indices are generated from the same process that
generates live prices, which makes them more honest than forex backtests — but
they still exclude live spread variation, slippage, requotes and connection
gaps. A month on demo with the real feed is the real test. You said January; use
January for this.
