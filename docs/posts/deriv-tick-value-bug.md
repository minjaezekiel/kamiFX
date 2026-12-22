# Deriv reports TICK_VALUE 100× too small on Volatility 75 — your EA's risk setting may mean nothing

**TL;DR:** On Deriv's Volatility 75 Index, `SYMBOL_TRADE_TICK_VALUE` returns
`0.0001` while one point of movement on one lot is actually worth `0.01`. Any EA
that computes lot size from `TICK_VALUE / TICK_SIZE` will open positions **100×
larger than intended**. It fails silently — no error, no rejected order, just a
risk setting that has quietly stopped meaning anything. Derive the value with
`OrderCalcProfit()` instead. A copy-paste function is at the bottom.

---

## How I found it

I was testing an EA configured to risk 1% per trade on a $20 account. First
backtest, 40 seconds in:

```
OPEN SHORT Volatility 75 Index 0.1230 lots @ 39685.79 SL 39847.34
[ERR] halted: max drawdown 31.3% reached
```

0.123 lots. It should have been about 0.0012. One trade put roughly 100% of the
account at risk, tripped the EA's drawdown halt, and the rest of the month
showed no trades at all.

The sizing formula was the standard one, the one you will find in most EAs and
in a lot of tutorial code:

```mql5
// the usual approach - and the bug
double valuePerPoint = tickValue * (point / tickSize);
double lots = (equity * riskPercent / 100.0) / (stopPoints * valuePerPoint);
```

Nothing is wrong with the algebra. The inputs are wrong.

## The numbers

Printed straight from `SymbolInfoDouble` on Deriv-Demo, MT5 build 6410:

| Field | Value |
|---|---|
| `SYMBOL_DIGITS` | 2 |
| `SYMBOL_POINT` | 0.01 |
| `SYMBOL_TRADE_TICK_SIZE` | 0.01 |
| `SYMBOL_TRADE_CONTRACT_SIZE` | 1 |
| `SYMBOL_TRADE_TICK_VALUE` | **0.0001** |

Tick size equals point, so `tickValue * (point / tickSize)` reduces to
`tickValue`, i.e. **0.0001 per point per lot**.

Now the same question asked of the terminal's own profit calculation:

```mql5
double profit = 0.0;
OrderCalcProfit(ORDER_TYPE_BUY, "Volatility 75 Index", 1.0,
                price, price + 10.0, profit);   // a 10.00 price move
// profit == 10.00  ->  1.00 per price unit  ->  0.01 per point
```

**0.01, not 0.0001. A factor of 100.**

Which is right? The trades settle it. From the same backtest, a closing deal:

```
CLOSED buy Volatility 75 Index 0.0610 lots @ 39495.04 -> 11.64 USD
entry 39685.79, exit 39495.04  ->  190.75 price units
11.64 / (0.061 × 190.75) = 1.00 USD per price unit per lot
```

$1.00 per price unit per lot is $0.01 per point per lot. `OrderCalcProfit()` is
correct. `TICK_VALUE` is wrong by 100×, and `contractSize × point` (= 0.01)
agrees with `OrderCalcProfit()`, which suggests `TICK_VALUE` is simply populated
with the wrong scale rather than meaning something subtle.

## Why this is nastier than a normal bug

It is **silent and directional**. There is no error code and the order is
accepted, because an oversized lot is perfectly legal. Specifically:

- A too-small `TICK_VALUE` makes the EA believe each point is cheap, so it buys
  **more** lots. The error is always toward over-risking, never under.
- Your backtest may look *excellent* before it looks catastrophic. 100× size on a
  winning run produces a beautiful equity curve, which is precisely the thing
  that gets published in a screenshot.
- It defeats the usual sanity check. "Does my 1% risk setting work?" normally
  gets tested by changing 1% to 2% and seeing the lot size double. It does
  double. The ratio is right; the scale is wrong.
- It is per-symbol. On Jump 100 Index the same account reports
  `tickVal=0.01, tickSize=0.01` and both methods agree at `0.01`. So the symbol
  you tested on may be fine while the one you deploy on is not.

If you have ever run an EA on these symbols and wondered why your drawdown was
far worse than the position size implied, this is a candidate.

## The fix

Stop deriving the value and ask the terminal to price a move. `OrderCalcProfit()`
is the routine the server uses to settle the trade, so it cannot disagree with
reality:

```mql5
//+------------------------------------------------------------------+
//| Value of one point, per 1.0 lot, in account currency.             |
//| Does not trust SYMBOL_TRADE_TICK_VALUE, which some brokers         |
//| populate at the wrong scale.                                       |
//+------------------------------------------------------------------+
double PointValuePerLot(const string symbol)
  {
   double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
   if(point <= 0.0) return 0.0;

   double price = SymbolInfoDouble(symbol, SYMBOL_ASK);
   if(price <= 0.0) price = SymbolInfoDouble(symbol, SYMBOL_BID);
   if(price <= 0.0) return 0.0;

   // Price a 1000-point move and scale back: a single point can round to
   // zero in the account currency on low-digit symbols.
   double span   = point * 1000.0;
   double profit = 0.0;
   if(OrderCalcProfit(ORDER_TYPE_BUY, symbol, 1.0, price, price + span, profit)
      && profit > 0.0)
      return profit / 1000.0;

   // Fallbacks, in descending order of trustworthiness.
   double tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize  = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickValue > 0.0 && tickSize > 0.0)
      return tickValue * (point / tickSize);

   double contract = SymbolInfoDouble(symbol, SYMBOL_TRADE_CONTRACT_SIZE);
   if(contract > 0.0) return contract * point;

   return 0.0;   // refuse to trade rather than guess
  }
```

Two notes on the implementation:

1. **Price 1000 points, then divide.** Asking for a single point can round to
   zero in the account currency and send you down the fallback path
   unnecessarily.
2. **Return 0 and refuse to trade** when nothing works. An EA that declines to
   open is strictly better than one that guesses at position size.

## Check your own broker in 30 seconds

A ready-to-run version is in the repo as
[`KamiFX_BrokerSpecAudit.mq5`](../../EA/Scripts/KamiFX_BrokerSpecAudit.mq5) —
drop it in `MQL5/Scripts`, run it on your Market Watch, and it writes a CSV
flagging every mismatch. Or paste this minimal version:

```mql5
void OnStart()
  {
   string symbols[] = {"Volatility 75 Index", "Volatility 100 Index",
                       "Step Index", "Boom 1000 Index", "Crash 1000 Index"};
   for(int i = 0; i < ArraySize(symbols); i++)
     {
      string s = symbols[i];
      if(!SymbolSelect(s, true)) continue;

      double point = SymbolInfoDouble(s, SYMBOL_POINT);
      double tv    = SymbolInfoDouble(s, SYMBOL_TRADE_TICK_VALUE);
      double ts    = SymbolInfoDouble(s, SYMBOL_TRADE_TICK_SIZE);
      double legacy = (ts > 0 ? tv * (point / ts) : 0);
      double truth  = PointValuePerLot(s);

      PrintFormat("%-24s tickValue method %.8f | OrderCalcProfit %.8f | ratio %.1fx",
                  s, legacy, truth, (legacy > 0 ? truth / legacy : 0));
     }
  }
```

Actual output from my Deriv-Demo account:

```
Volatility 75 Index   tickValue 0.00010000 | OrderCalcProfit 0.01000000 | ratio 100.0x  <== MISMATCH
Jump 100 Index        tickValue 0.01000000 | OrderCalcProfit 0.01000000 | ratio   1.0x
Crash Boom Flip 150   tickValue 0.00010000 | OrderCalcProfit 0.00010000 | ratio   1.0x
```

Same account, same build, same account currency — one symbol wrong by 100×, the
others fine. That is what makes it dangerous: testing on one symbol tells you
nothing about the next.

## Scope, and what I have not established

Measured on **one** Deriv-Demo account, MT5 build 6410, account currency USD.
I have confirmed:

- Volatility 75 Index: `TICK_VALUE` understated 100×, verified against realised
  deal P&L from a closed position, not just against `OrderCalcProfit()`.
- Jump 100 Index and Crash Boom Flip 150: both methods agree exactly.

I have **not** established whether this affects live accounts identically,
whether it varies by account currency, or which other symbols are affected. If
you run the script above, posting your broker, build and output would be useful —
especially from a live account or a non-USD one.

## The wider lesson

Position sizing is the one calculation an EA cannot afford to get wrong, and it
is usually built on broker-reported fields that nobody verifies. If a value can
be obtained from the terminal's own settlement routine instead of reconstructed
from specification fields, prefer the settlement routine — and have your EA log
both, so a disagreement is visible rather than silent.

My EA now prints this on every startup:

```
Volatility 75 Index | digits=2 point=0.01 minLot=0.01 contract=1
tickVal=0.0001 tickSize=0.01 | $/pt/lot=0.01000000
(tickValue method would say 0.00010000) | minRisk=$3.8576 (19.29%)
```

The discrepancy is impossible to miss now, which is the point.

---

*Code and the full write-up, including the backtest logs this came from, are
Apache-2.0 licensed. The EA it was found in is unprofitable and says so in its
README — this bug is the genuinely reusable part.*
