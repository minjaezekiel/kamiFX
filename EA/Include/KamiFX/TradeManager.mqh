//+------------------------------------------------------------------+
//|  TradeManager.mqh - execution, partials, break-even, trailing      |
//+------------------------------------------------------------------+
#include <Trade/Trade.mqh>
#include <Trade/PositionInfo.mqh>
#include "Core.mqh"
#include "SymbolProfile.mqh"

#define KFX_MAX_TRACKED 64

//+------------------------------------------------------------------+
struct KfxTradeState
  {
   ulong             ticket;
   string            symbol;
   ENUM_KFX_DIR      dir;
   double            entry;
   double            initialSL;
   double            rDistance;      // |entry - initialSL| in price
   double            initialVolume;
   double            tp1;
   bool              partialDone;
   bool              beDone;
   datetime          opened;
   double            peakR;          // best R reached, for reporting
  };

//+------------------------------------------------------------------+
struct KfxManageParams
  {
   double            partialPct;      // % of volume to close at tp1 (0 = off)
   double            breakEvenR;      // move SL to BE at this R (0 = off)
   double            beLockR;         // lock this much R when moving to BE
   double            trailStartR;     // begin trailing at this R (0 = off)
   double            trailAtrMult;    // trail distance in ATR
   int               trailAtrPeriod;
   ENUM_TIMEFRAMES   trailTf;
   bool              trailByStructure;// also ratchet behind swing points
   int               maxPosPerSymbol;
   int               maxPosTotal;
   int               slippagePoints;
   long              magic;
   double            timeStopHours;   // close a stagnant trade after N hours (0 = off)
   double            timeStopMinR;    // ... only if it has not reached this R
  };

void KfxManageDefaults(KfxManageParams &p)
  {
   p.partialPct=50.0; p.breakEvenR=1.0; p.beLockR=0.1;
   p.trailStartR=1.2; p.trailAtrMult=2.0; p.trailAtrPeriod=14; p.trailTf=PERIOD_M5;
   p.trailByStructure=true;
   p.maxPosPerSymbol=1; p.maxPosTotal=3; p.slippagePoints=20; p.magic=778899;
   p.timeStopHours=0; p.timeStopMinR=0.5;
  }

//+------------------------------------------------------------------+
class CKfxTradeManager
  {
private:
   CTrade            m_trade;
   CPositionInfo     m_pos;
   KfxManageParams   m_p;
   KfxTradeState     m_st[KFX_MAX_TRACKED];
   int               m_n;
   double            m_realisedToday;
   int               m_winsToday, m_lossesToday;

   int Find(const ulong ticket) const
     {
      for(int i=0;i<m_n;i++) if(m_st[i].ticket==ticket) return i;
      return -1;
     }
   void Remove(const int i)
     {
      if(i<0||i>=m_n) return;
      for(int k=i;k<m_n-1;k++) m_st[k]=m_st[k+1];
      m_n--;
     }
   double Atr(const string sym)
     {
      int h=iATR(sym,m_p.trailTf,m_p.trailAtrPeriod);
      if(h==INVALID_HANDLE) return 0;
      double a[];
      double v=(CopyBuffer(h,0,1,1,a)>0 ? a[0] : 0);
      IndicatorRelease(h);
      return v;
     }

public:
   CKfxTradeManager(void)
     { m_n=0; m_realisedToday=0; m_winsToday=0; m_lossesToday=0; KfxManageDefaults(m_p); }

   void Configure(const KfxManageParams &p)
     {
      m_p=p;
      m_trade.SetExpertMagicNumber((ulong)p.magic);
      m_trade.SetDeviationInPoints((ulong)p.slippagePoints);
      m_trade.SetTypeFillingBySymbol(_Symbol);
      m_trade.SetAsyncMode(false);
     }

   long   Magic(void) const { return m_p.magic; }
   int    Tracked(void) const { return m_n; }
   double RealisedToday(void) const { return m_realisedToday; }
   int    WinsToday(void) const { return m_winsToday; }
   int    LossesToday(void) const { return m_lossesToday; }
   void   ResetDaily(void) { m_realisedToday=0; m_winsToday=0; m_lossesToday=0; }
   bool   State(const int i,KfxTradeState &out) const
     { if(i<0||i>=m_n) return false; out=m_st[i]; return true; }

   //--- counts ---------------------------------------------------------
   int CountPositions(const string sym="")
     {
      int c=0;
      for(int i=PositionsTotal()-1;i>=0;i--)
        {
         ulong t=PositionGetTicket(i);
         if(t==0 || !PositionSelectByTicket(t)) continue;
         if(PositionGetInteger(POSITION_MAGIC)!=m_p.magic) continue;
         if(sym!="" && PositionGetString(POSITION_SYMBOL)!=sym) continue;
         c++;
        }
      return c;
     }

   //--- total open risk as % of equity (distance to stop, worst case)
   double OpenRiskPct(void)
     {
      double eq=AccountInfoDouble(ACCOUNT_EQUITY);
      if(eq<=0) return 0;
      double risk=0;
      for(int i=PositionsTotal()-1;i>=0;i--)
        {
         ulong t=PositionGetTicket(i);
         if(t==0 || !PositionSelectByTicket(t)) continue;
         if(PositionGetInteger(POSITION_MAGIC)!=m_p.magic) continue;
         string sym=PositionGetString(POSITION_SYMBOL);
         double sl=PositionGetDouble(POSITION_SL);
         double op=PositionGetDouble(POSITION_PRICE_OPEN);
         double vol=PositionGetDouble(POSITION_VOLUME);
         double pt=SymbolInfoDouble(sym,SYMBOL_POINT);
         double tv=SymbolInfoDouble(sym,SYMBOL_TRADE_TICK_VALUE);
         double ts=SymbolInfoDouble(sym,SYMBOL_TRADE_TICK_SIZE);
         if(pt<=0||ts<=0) continue;
         double vpp=tv*(pt/ts);
         if(sl<=0) { risk+=vol*(MathAbs(op)*0.01)/pt*vpp*0; continue; } // no stop: unmeasurable
         double pts=MathAbs(op-sl)/pt;
         risk+=vol*pts*vpp;
        }
      return 100.0*risk/eq;
     }

   //+---------------------------------------------------------------+
   //| Open a position from a signal.                                  |
   //+---------------------------------------------------------------+
   bool Open(const KfxSymbolProfile &sp,const KfxSignal &sig,const double lots,
             const string tagText)
     {
      if(lots<=0) { KFX_WARN("Open rejected: lot size 0"); return false; }
      if(m_p.maxPosPerSymbol>0 && CountPositions(sp.name)>=m_p.maxPosPerSymbol)
        { KFX_DBG("Open skipped: per-symbol cap on "+sp.name); return false; }
      if(m_p.maxPosTotal>0 && CountPositions()>=m_p.maxPosTotal)
        { KFX_DBG("Open skipped: total position cap"); return false; }

      m_trade.SetTypeFillingBySymbol(sp.name);

      double price=(sig.dir==KFX_DIR_LONG ? SymbolInfoDouble(sp.name,SYMBOL_ASK)
                                          : SymbolInfoDouble(sp.name,SYMBOL_BID));
      string cmt=StringFormat("KFX|%s|Q%.0f",tagText,sig.quality);
      if(StringLen(cmt)>31) cmt=StringSubstr(cmt,0,31);

      bool ok=false;
      if(sig.dir==KFX_DIR_LONG)
         ok=m_trade.Buy(lots,sp.name,0.0,sig.sl,sig.tp,cmt);
      else
         ok=m_trade.Sell(lots,sp.name,0.0,sig.sl,sig.tp,cmt);

      if(!ok)
        {
         KFX_ERR(StringFormat("order failed on %s: retcode=%d %s",
                 sp.name,m_trade.ResultRetcode(),m_trade.ResultRetcodeDescription()));
         return false;
        }

      ulong ticket=m_trade.ResultOrder();
      double fill=m_trade.ResultPrice();
      if(fill<=0) fill=price;

      //--- resolve the position ticket (hedging: deal creates a position)
      ulong posTicket=ticket;
      if(!PositionSelectByTicket(posTicket))
        {
         for(int i=PositionsTotal()-1;i>=0;i--)
           {
            ulong t=PositionGetTicket(i);
            if(t==0||!PositionSelectByTicket(t)) continue;
            if(PositionGetInteger(POSITION_MAGIC)==m_p.magic &&
               PositionGetString(POSITION_SYMBOL)==sp.name)
              { posTicket=t; break; }
           }
        }

      if(m_n<KFX_MAX_TRACKED)
        {
         m_st[m_n].ticket=posTicket;
         m_st[m_n].symbol=sp.name;
         m_st[m_n].dir=sig.dir;
         m_st[m_n].entry=fill;
         m_st[m_n].initialSL=sig.sl;
         m_st[m_n].rDistance=MathAbs(fill-sig.sl);
         m_st[m_n].initialVolume=lots;
         m_st[m_n].tp1=sig.tp1;
         m_st[m_n].partialDone=false;
         m_st[m_n].beDone=false;
         m_st[m_n].opened=TimeCurrent();
         m_st[m_n].peakR=0;
         m_n++;
        }

      KFX_INFO(StringFormat("OPEN %s %s %.4f lots @ %.*f SL %.*f TP %.*f | %s",
               KfxDirStr(sig.dir),sp.name,lots,sp.digits,fill,
               sp.digits,sig.sl,sp.digits,sig.tp,sig.reason));
      return true;
     }

   //+---------------------------------------------------------------+
   //| Per-tick management of every tracked position.                  |
   //+---------------------------------------------------------------+
   void Manage(void)
     {
      //--- drop states whose position is gone
      for(int i=m_n-1;i>=0;i--)
         if(!PositionSelectByTicket(m_st[i].ticket)) Remove(i);

      for(int i=PositionsTotal()-1;i>=0;i--)
        {
         ulong t=PositionGetTicket(i);
         if(t==0 || !PositionSelectByTicket(t)) continue;
         if(PositionGetInteger(POSITION_MAGIC)!=m_p.magic) continue;

         string sym=PositionGetString(POSITION_SYMBOL);
         long   type=PositionGetInteger(POSITION_TYPE);
         double open=PositionGetDouble(POSITION_PRICE_OPEN);
         double sl  =PositionGetDouble(POSITION_SL);
         double tp  =PositionGetDouble(POSITION_TP);
         double vol =PositionGetDouble(POSITION_VOLUME);
         int    dg  =(int)SymbolInfoInteger(sym,SYMBOL_DIGITS);
         double pt  =SymbolInfoDouble(sym,SYMBOL_POINT);
         bool   isLong=(type==POSITION_TYPE_BUY);
         double cur =(isLong? SymbolInfoDouble(sym,SYMBOL_BID)
                            : SymbolInfoDouble(sym,SYMBOL_ASK));

         int si=Find(t);
         if(si<0)
           {
            //--- adopt an untracked position (EA restart)
            if(m_n>=KFX_MAX_TRACKED) continue;
            m_st[m_n].ticket=t; m_st[m_n].symbol=sym;
            m_st[m_n].dir=(isLong?KFX_DIR_LONG:KFX_DIR_SHORT);
            m_st[m_n].entry=open; m_st[m_n].initialSL=sl;
            m_st[m_n].rDistance=(sl>0?MathAbs(open-sl):0);
            m_st[m_n].initialVolume=vol; m_st[m_n].tp1=0;
            m_st[m_n].partialDone=true;      // unknown: don't re-partial
            m_st[m_n].beDone=false; m_st[m_n].opened=(datetime)PositionGetInteger(POSITION_TIME);
            m_st[m_n].peakR=0;
            si=m_n; m_n++;
            KFX_WARN("adopted untracked position #"+(string)t+" on "+sym);
           }

         double R=m_st[si].rDistance;
         if(R<=0) continue;

         double moved=(isLong? cur-m_st[si].entry : m_st[si].entry-cur);
         double rNow=moved/R;
         if(rNow>m_st[si].peakR) m_st[si].peakR=rNow;

         //--- 1) partial at tp1 -------------------------------------
         if(!m_st[si].partialDone && m_p.partialPct>0 && m_st[si].tp1>0)
           {
            bool hit=(isLong? cur>=m_st[si].tp1 : cur<=m_st[si].tp1);
            if(hit)
              {
               double vmin=SymbolInfoDouble(sym,SYMBOL_VOLUME_MIN);
               double vstp=SymbolInfoDouble(sym,SYMBOL_VOLUME_STEP);
               double closeVol=vol*m_p.partialPct/100.0;
               if(vstp>0) closeVol=MathFloor(closeVol/vstp+1e-9)*vstp;
               double remain=vol-closeVol;
               if(closeVol>=vmin-1e-9 && remain>=vmin-1e-9)
                 {
                  m_trade.SetTypeFillingBySymbol(sym);
                  if(m_trade.PositionClosePartial(t,closeVol))
                    {
                     KFX_INFO(StringFormat("PARTIAL %.4f/%.4f on %s at %.1fR",
                              closeVol,vol,sym,rNow));
                     m_st[si].partialDone=true;
                    }
                 }
               else
                 {
                  // cannot split (min lot): let the runner rules handle it
                  m_st[si].partialDone=true;
                  KFX_DBG("partial skipped on "+sym+": volume cannot be split");
                 }
              }
           }

         //--- 2) break-even ------------------------------------------
         if(!m_st[si].beDone && m_p.breakEvenR>0 && rNow>=m_p.breakEvenR)
           {
            double lock=m_st[si].entry+(isLong?1:-1)*R*m_p.beLockR;
            lock=NormalizeDouble(lock,dg);
            bool better=(isLong? (sl<lock-pt*0.5) : (sl>lock+pt*0.5 || sl==0));
            if(better && SafeStop(sym,isLong,lock,cur))
              {
               m_trade.SetTypeFillingBySymbol(sym);
               if(m_trade.PositionModify(t,lock,tp))
                 { m_st[si].beDone=true;
                   KFX_INFO(StringFormat("BREAK-EVEN+%.2fR on %s (SL -> %.*f)",
                            m_p.beLockR,sym,dg,lock)); }
              }
           }

         //--- 3) trailing --------------------------------------------
         if(m_p.trailStartR>0 && rNow>=m_p.trailStartR)
           {
            double atr=Atr(sym);
            double newSL=sl;

            if(atr>0 && m_p.trailAtrMult>0)
              {
               double cand=(isLong? cur-atr*m_p.trailAtrMult : cur+atr*m_p.trailAtrMult);
               if(isLong && cand>newSL) newSL=cand;
               if(!isLong && (cand<newSL || newSL==0)) newSL=cand;
              }

            if(m_p.trailByStructure)
              {
               MqlRates r[]; ArraySetAsSeries(r,true);
               if(CopyRates(sym,m_p.trailTf,0,6,r)>=5)
                 {
                  double sw=(isLong? MathMin(MathMin(r[1].low,r[2].low),r[3].low)
                                   : MathMax(MathMax(r[1].high,r[2].high),r[3].high));
                  double buf=(atr>0?atr*0.2:pt*10);
                  double cand=(isLong? sw-buf : sw+buf);
                  if(isLong && cand>newSL) newSL=cand;
                  if(!isLong && (cand<newSL || newSL==0)) newSL=cand;
                 }
              }

            newSL=NormalizeDouble(newSL,dg);
            bool improves=(isLong? newSL>sl+pt*0.5 : (newSL<sl-pt*0.5 || sl==0));
            if(improves && SafeStop(sym,isLong,newSL,cur))
              {
               m_trade.SetTypeFillingBySymbol(sym);
               if(m_trade.PositionModify(t,newSL,tp))
                  KFX_DBG(StringFormat("TRAIL %s SL -> %.*f (%.2fR)",sym,dg,newSL,rNow));
              }
           }

         //--- 4) time stop on dead trades -----------------------------
         if(m_p.timeStopHours>0)
           {
            double hrs=(double)(TimeCurrent()-m_st[si].opened)/3600.0;
            if(hrs>=m_p.timeStopHours && m_st[si].peakR<m_p.timeStopMinR)
              {
               m_trade.SetTypeFillingBySymbol(sym);
               if(m_trade.PositionClose(t))
                  KFX_INFO(StringFormat("TIME STOP on %s after %.1fh (peak %.2fR)",
                           sym,hrs,m_st[si].peakR));
              }
           }
        }
     }

   //--- is the proposed stop legal (beyond broker freeze/stops level)?
   bool SafeStop(const string sym,const bool isLong,const double stop,const double cur)
     {
      long lvl=SymbolInfoInteger(sym,SYMBOL_TRADE_STOPS_LEVEL);
      long frz=SymbolInfoInteger(sym,SYMBOL_TRADE_FREEZE_LEVEL);
      double pt=SymbolInfoDouble(sym,SYMBOL_POINT);
      double need=(double)MathMax(lvl,frz)*pt;
      if(need<=0) need=pt;
      if(isLong)  return (cur-stop>need);
      return (stop-cur>need);
     }

   //--- kill switch -----------------------------------------------------
   int CloseAll(const string sym="")
     {
      int closed=0;
      for(int i=PositionsTotal()-1;i>=0;i--)
        {
         ulong t=PositionGetTicket(i);
         if(t==0||!PositionSelectByTicket(t)) continue;
         if(PositionGetInteger(POSITION_MAGIC)!=m_p.magic) continue;
         string s=PositionGetString(POSITION_SYMBOL);
         if(sym!="" && s!=sym) continue;
         m_trade.SetTypeFillingBySymbol(s);
         if(m_trade.PositionClose(t)) closed++;
        }
      if(closed>0) KFX_WARN(StringFormat("closed %d position(s) on request",closed));
      return closed;
     }

   //--- called from OnTradeTransaction when a deal closes out volume
   void RegisterClosedDeal(const double profit)
     {
      m_realisedToday+=profit;
      if(profit>0) m_winsToday++; else if(profit<0) m_lossesToday++;
     }
  };
