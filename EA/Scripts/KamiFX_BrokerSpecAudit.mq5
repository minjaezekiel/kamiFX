//+------------------------------------------------------------------+
//|  KamiFX_BrokerSpecAudit.mq5                                       |
//|                                                                    |
//|  Checks whether your broker's SYMBOL_TRADE_TICK_VALUE agrees with   |
//|  what the terminal's own profit calculation says a point is worth.  |
//|                                                                    |
//|  They should agree. On Deriv's Volatility 75 Index they differ by   |
//|  100x, which makes any EA that sizes positions from TICK_VALUE open  |
//|  lots 100x too large - silently, with no error and no rejected       |
//|  order. Run this before trusting any EA with your money, including  |
//|  one you paid for.                                                  |
//|                                                                    |
//|  Output: Experts tab + MQL5/Files/kamifx/broker_spec_audit.csv      |
//+------------------------------------------------------------------+
#property copyright "KamiFX"
#property version   "1.00"
#property script_show_inputs
#property description "Audits broker point-value reporting. Places no orders."

input string InpSymbols = "";    // Symbols, comma separated. Blank = whole Market Watch
input double InpWarnRatio = 1.5; // Flag when the two methods differ by more than this

//+------------------------------------------------------------------+
//| Value of one point per 1.0 lot, from the terminal's own profit     |
//| calculation - the routine that actually settles the trade.         |
//+------------------------------------------------------------------+
double PointValuePerLot(const string symbol)
  {
   double point=SymbolInfoDouble(symbol,SYMBOL_POINT);
   if(point<=0.0) return 0.0;

   double price=SymbolInfoDouble(symbol,SYMBOL_ASK);
   if(price<=0.0) price=SymbolInfoDouble(symbol,SYMBOL_BID);
   if(price<=0.0) return 0.0;

   // Price a 1000-point move and scale back: one point can round to zero
   // in the account currency on low-digit symbols.
   double span=point*1000.0;
   double profit=0.0;
   if(OrderCalcProfit(ORDER_TYPE_BUY,symbol,1.0,price,price+span,profit)
      && profit>0.0)
      return profit/1000.0;

   return 0.0;
  }

//+------------------------------------------------------------------+
double LegacyPointValue(const string symbol)
  {
   double point=SymbolInfoDouble(symbol,SYMBOL_POINT);
   double tv   =SymbolInfoDouble(symbol,SYMBOL_TRADE_TICK_VALUE);
   double ts   =SymbolInfoDouble(symbol,SYMBOL_TRADE_TICK_SIZE);
   if(ts<=0.0 || point<=0.0) return 0.0;
   return tv*(point/ts);
  }

//+------------------------------------------------------------------+
void OnStart(void)
  {
   string list[];
   int n=0;

   string src=InpSymbols;
   StringTrimLeft(src); StringTrimRight(src);
   if(StringLen(src)>0)
     {
      string parts[];
      int c=StringSplit(src,',',parts);
      for(int i=0;i<c;i++)
        {
         string s=parts[i];
         StringTrimLeft(s); StringTrimRight(s);
         if(StringLen(s)==0) continue;
         ArrayResize(list,n+1); list[n]=s; n++;
        }
     }
   else
     {
      int total=SymbolsTotal(true);
      for(int i=0;i<total;i++)
        {
         string s=SymbolName(i,true);
         if(s=="") continue;
         ArrayResize(list,n+1); list[n]=s; n++;
        }
     }

   PrintFormat("Broker spec audit: %s, build %d, account currency %s",
               AccountInfoString(ACCOUNT_SERVER),
               (int)TerminalInfoInteger(TERMINAL_BUILD),
               AccountInfoString(ACCOUNT_CURRENCY));
   Print("Comparing SYMBOL_TRADE_TICK_VALUE against OrderCalcProfit(). "
         "A ratio other than 1.0 means EAs sizing from TICK_VALUE are wrong "
         "by that factor.");

   FolderCreate("kamifx",0);
   int fh=FileOpen("kamifx\\broker_spec_audit.csv",
                   FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_SHARE_READ);
   if(fh!=INVALID_HANDLE)
      FileWriteString(fh,"symbol,digits,point,tick_size,tick_value,contract_size,"
                         "tickvalue_method,ordercalcprofit,ratio,verdict\n");

   int bad=0, checked=0;
   for(int i=0;i<n;i++)
     {
      string s=list[i];
      if(!SymbolSelect(s,true)) { PrintFormat("  %-28s unavailable",s); continue; }

      double legacy=LegacyPointValue(s);
      double truth =PointValuePerLot(s);
      if(truth<=0.0) { PrintFormat("  %-28s no price yet, skipped",s); continue; }
      checked++;

      double ratio=(legacy>0.0 ? truth/legacy : 0.0);
      bool mismatch=(legacy<=0.0 || ratio>InpWarnRatio || ratio<1.0/InpWarnRatio);
      if(mismatch) bad++;

      PrintFormat("  %-28s tickValue %.8f | OrderCalcProfit %.8f | ratio %7.1fx %s",
                  s,legacy,truth,ratio,(mismatch?"  <== MISMATCH":""));

      if(fh!=INVALID_HANDLE)
         FileWriteString(fh,StringFormat("\"%s\",%d,%g,%g,%g,%g,%.8f,%.8f,%.4f,%s\n",
            s,(int)SymbolInfoInteger(s,SYMBOL_DIGITS),
            SymbolInfoDouble(s,SYMBOL_POINT),
            SymbolInfoDouble(s,SYMBOL_TRADE_TICK_SIZE),
            SymbolInfoDouble(s,SYMBOL_TRADE_TICK_VALUE),
            SymbolInfoDouble(s,SYMBOL_TRADE_CONTRACT_SIZE),
            legacy,truth,ratio,(mismatch?"MISMATCH":"ok")));
     }

   if(fh!=INVALID_HANDLE) FileClose(fh);

   Print("----------------------------------------------------------");
   PrintFormat("%d of %d symbols disagree between the two methods.",bad,checked);
   if(bad>0)
      Print("On any symbol marked MISMATCH, an EA that sizes positions from "
            "SYMBOL_TRADE_TICK_VALUE risks the ratio shown times what you told "
            "it to. Derive point value with OrderCalcProfit() instead.");
   else
      Print("No disagreement found on these symbols - TICK_VALUE can be trusted here.");
   Print("Full table: MQL5/Files/kamifx/broker_spec_audit.csv");
  }
