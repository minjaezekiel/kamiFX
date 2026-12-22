//+------------------------------------------------------------------+
//|  FitScan.mqh - which symbols a given account size can actually     |
//|  trade inside a risk cap. Shared by the script and the headless EA.|
//+------------------------------------------------------------------+
#include "Core.mqh"
#include "SymbolProfile.mqh"

//+------------------------------------------------------------------+
double KfxAtrOf(const string sym,const ENUM_TIMEFRAMES tf,const int period)
  {
   int h=iATR(sym,tf,period);
   if(h==INVALID_HANDLE) return 0;
   double a[];
   int tries=0;
   // history for a symbol we have never charted arrives asynchronously; wait a
   // bounded time for it. Sleep() is illegal in the tester, so never loop there.
   int maxTries=(MQLInfoInteger(MQL_TESTER)?1:12);
   while(CopyBuffer(h,0,1,1,a)<1 && tries<maxTries && !IsStopped())
     {
      if(MQLInfoInteger(MQL_TESTER)) break;
      Sleep(100);
      tries++;
     }
   double v=(ArraySize(a)>0?a[0]:0);
   IndicatorRelease(h);
   return v;
  }

//+------------------------------------------------------------------+
//| Scans the symbol list and writes kamifx/account_fit.csv.           |
//| Returns the number of affordable symbols.                          |
//+------------------------------------------------------------------+
int KfxRunFitScan(const double equity,const double riskPct,
                  const double stopAtrMult,const ENUM_TIMEFRAMES atrTf,
                  const int atrPeriod,const bool onlySynthetic,
                  const bool watchlistOnly)
  {
   int total=(watchlistOnly ? SymbolsTotal(true) : SymbolsTotal(false));
   KFX_INFO(StringFormat("scanning %d symbols against equity $%.2f at %.2f%% risk, "
                         "stop = %.1f x ATR(%d) on %s",
            total,equity,riskPct,stopAtrMult,atrPeriod,EnumToString(atrTf)));

   FolderCreate("kamifx",0);
   int fh=FileOpen("kamifx\\account_fit.csv",
                   FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_SHARE_READ);
   if(fh!=INVALID_HANDLE)
      FileWriteString(fh,"symbol,family,engine,digits,point,min_lot,lot_step,"
                         "value_per_point_per_lot,atr,stop_points,stops_level,"
                         "spread_points,spread_pct_of_stop,min_risk_money,"
                         "min_risk_pct,lot_ok,spread_ok,tradeable,"
                         "required_equity_for_risk_cap\n");

   int affordable=0, checked=0;
   string best[]; double bestPct[];
   ArrayResize(best,0); ArrayResize(bestPct,0);

   //--- Pass 1: shortlist the symbols we care about and kick off their history
   //    downloads without waiting. Requesting them all up front lets the
   //    terminal fetch concurrently; waiting on each in turn takes 15-20s per
   //    symbol and turns a 2 minute scan into half an hour.
   string list[];
   ArrayResize(list,0);
   for(int i=0;i<total;i++)
     {
      string sym=SymbolName(i,watchlistOnly);
      if(sym=="") continue;
      int tg; bool os1;
      ENUM_KFX_FAMILY fm=KfxClassify(sym,tg,os1);
      if(onlySynthetic && fm==KFX_FAM_FOREX) continue;
      if(fm==KFX_FAM_UNKNOWN) continue;
      if(!SymbolSelect(sym,true)) continue;
      int k=ArraySize(list); ArrayResize(list,k+1); list[k]=sym;
      MqlRates kick[];
      CopyRates(sym,atrTf,0,atrPeriod+2,kick);   // fire and forget
     }
   KFX_INFO(StringFormat("shortlisted %d symbols; waiting for history",
            ArraySize(list)));

   if(!MQLInfoInteger(MQL_TESTER))
      for(int w=0;w<60 && !IsStopped();w++) Sleep(500);   // up to 30s of fetching

   //--- Pass 2: measure
   for(int i=0;i<ArraySize(list);i++)
     {
      if(IsStopped()) { KFX_WARN("scan interrupted"); break; }
      string sym=list[i];

      int tag; bool onesec;
      ENUM_KFX_FAMILY fam=KfxClassify(sym,tag,onesec);

      double atr=KfxAtrOf(sym,atrTf,atrPeriod);
      if(atr<=0)
        {
         KFX_WARN(StringFormat("skip  %-30s no history yet",sym));
         continue;
        }
      double pt=SymbolInfoDouble(sym,SYMBOL_POINT);
      double stopPoints=(atr>0 && pt>0 ? (atr*stopAtrMult)/pt : 0);
      if((i%15)==0)
         KFX_INFO(StringFormat("... %d/%d measured",i,ArraySize(list)));

      //--- a stop can never be tighter than the broker allows
      double minStop=(double)SymbolInfoInteger(sym,SYMBOL_TRADE_STOPS_LEVEL)*1.5;
      if(stopPoints>0 && stopPoints<minStop) stopPoints=minStop;

      KfxSymbolProfile p;
      if(!KfxLoadProfile(sym,p,stopPoints,equity)) continue;
      checked++;

      //--- lot size is only half the question. If the spread eats a large share
      //    of the stop, the symbol is uneconomic however small the lot is: you
      //    pay the spread on every trade and it comes straight off the edge.
      double spreadPts=(double)SymbolInfoInteger(sym,SYMBOL_SPREAD);
      if(spreadPts<=0 && pt>0)
         spreadPts=(SymbolInfoDouble(sym,SYMBOL_ASK)
                   -SymbolInfoDouble(sym,SYMBOL_BID))/pt;
      double spreadPctOfStop=(stopPoints>0 ? 100.0*spreadPts/stopPoints : 999.0);

      bool lotOk   =(stopPoints>0 && p.minRiskPct>0 && p.minRiskPct<=riskPct);
      bool spreadOk=(spreadPctOfStop<=10.0);
      bool fits=(lotOk && spreadOk);
      double needEq=(p.minRiskMoney>0 ? p.minRiskMoney*100.0/riskPct : 0);

      if(fh!=INVALID_HANDLE)
         FileWriteString(fh,StringFormat(
            "\"%s\",%s,%s,%d,%g,%g,%g,%.8f,%.5f,%.1f,%d,%.1f,%.2f,"
            "%.4f,%.2f,%s,%s,%s,%.2f\n",
            sym,KfxFamilyStr(p.family),KfxEngineStr(p.engine),p.digits,p.point,
            p.volMin,p.volStep,p.valuePerPointPerLot,atr,stopPoints,
            (int)p.stopsLevel,spreadPts,spreadPctOfStop,
            p.minRiskMoney,p.minRiskPct,
            (lotOk?"YES":"no"),(spreadOk?"YES":"no"),(fits?"YES":"no"),needEq));

      if(fits)
        {
         affordable++;
         int k=ArraySize(best);
         ArrayResize(best,k+1);    best[k]=sym;
         ArrayResize(bestPct,k+1); bestPct[k]=p.minRiskPct;
         KFX_INFO(StringFormat("FITS  %-30s %-11s minLot=%-8g stop=%7.0f pts "
                               "spread=%.0f (%.1f%% of stop) minRisk=$%.4f (%.2f%%)",
                  sym,KfxFamilyStr(p.family),p.volMin,stopPoints,
                  spreadPts,spreadPctOfStop,p.minRiskMoney,p.minRiskPct));
        }
      else if(stopPoints>0)
        {
         string why=(!lotOk ? StringFormat("minRisk=$%-8.3f (%6.2f%%) needs $%.0f",
                                           p.minRiskMoney,p.minRiskPct,needEq)
                            : StringFormat("lot fine but spread is %.1f%% of the stop",
                                           spreadPctOfStop));
         KFX_INFO(StringFormat("over  %-30s %s",sym,why));
        }
     }

   if(fh!=INVALID_HANDLE) FileClose(fh);

   //--- cheapest first
   for(int a=0;a<ArraySize(bestPct);a++)
      for(int b=a+1;b<ArraySize(bestPct);b++)
         if(bestPct[b]<bestPct[a])
           {
            double tp=bestPct[a]; bestPct[a]=bestPct[b]; bestPct[b]=tp;
            string ts=best[a];    best[a]=best[b];       best[b]=ts;
           }

   KFX_INFO("--------------------------------------------------------");
   KFX_INFO(StringFormat("%d of %d synthetic symbols are tradeable with $%.2f "
                         "at a %.2f%% risk cap",affordable,checked,equity,riskPct));
   for(int i=0;i<ArraySize(best) && i<15;i++)
      KFX_INFO(StringFormat("   %2d. %-30s %.2f%% minimum risk",
               i+1,best[i],bestPct[i]));
   if(affordable==0)
      KFX_INFO("none fit - the broker's minimum lot, not the strategy, is the "
               "binding constraint here");
   KFX_INFO("full table: MQL5/Files/kamifx/account_fit.csv");

   //--- marker file: lets an external launcher know the scan is complete
   int dh=FileOpen("kamifx\\account_fit.done",
                   FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_SHARE_READ);
   if(dh!=INVALID_HANDLE)
     {
      FileWriteString(dh,StringFormat(
         "{\"finished\":\"%s\",\"equity\":%.2f,\"risk_pct\":%.2f,"
         "\"scanned\":%d,\"affordable\":%d}\n",
         TimeToString(TimeCurrent(),TIME_DATE|TIME_SECONDS),
         equity,riskPct,checked,affordable));
      FileClose(dh);
     }
   return affordable;
  }
