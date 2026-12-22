//+------------------------------------------------------------------+
//|  RiskManager.mqh - sizing, loss caps, equity protection           |
//+------------------------------------------------------------------+
#include "Core.mqh"
#include "SymbolProfile.mqh"

//+------------------------------------------------------------------+
class CKfxRisk
  {
private:
   ENUM_KFX_RISKMODE m_mode;
   double            m_riskPct;          // per trade
   double            m_fixedLot;
   double            m_maxDailyLossPct;  // stop trading for the day past this
   double            m_maxDDPct;         // stop trading entirely past this
   double            m_profitTargetPct;  // optional: stop for the day once hit
   int               m_maxLossStreak;
   int               m_cooldownMin;
   double            m_maxTotalRiskPct;  // sum of open risk
   bool              m_allowMinLotOverride; // let min lot exceed riskPct?

   double            m_dayStartEquity;
   double            m_peakEquity;
   datetime          m_dayStamp;
   int               m_lossStreak;
   datetime          m_cooldownUntil;
   bool              m_haltedForever;
   bool              m_haltedToday;
   bool              m_permanentHalt;
   string            m_haltReason;

   datetime  DayStamp(const datetime t) const
     {
      MqlDateTime d; TimeToStruct(t,d);
      d.hour=0; d.min=0; d.sec=0;
      return StructToTime(d);
     }

public:
   CKfxRisk(void)
     {
      m_mode=KFX_RISK_PERCENT; m_riskPct=1.0; m_fixedLot=0.0;
      m_maxDailyLossPct=5.0; m_maxDDPct=25.0; m_profitTargetPct=0.0;
      m_maxLossStreak=4; m_cooldownMin=60; m_maxTotalRiskPct=3.0;
      m_allowMinLotOverride=false;
      m_dayStartEquity=0; m_peakEquity=0; m_dayStamp=0;
      m_lossStreak=0; m_cooldownUntil=0;
      m_haltedForever=false; m_haltedToday=false; m_permanentHalt=false;
      m_haltReason="";
     }

   void Configure(const ENUM_KFX_RISKMODE mode,const double riskPct,const double fixedLot,
                  const double maxDailyLossPct,const double maxDDPct,
                  const double profitTargetPct,const int maxLossStreak,
                  const int cooldownMin,const double maxTotalRiskPct,
                  const bool allowMinLotOverride,const bool permanentHalt=false)
     {
      m_mode=mode; m_riskPct=riskPct; m_fixedLot=fixedLot;
      m_maxDailyLossPct=maxDailyLossPct; m_maxDDPct=maxDDPct;
      m_profitTargetPct=profitTargetPct; m_maxLossStreak=maxLossStreak;
      m_cooldownMin=cooldownMin; m_maxTotalRiskPct=maxTotalRiskPct;
      m_allowMinLotOverride=allowMinLotOverride;
      m_permanentHalt=permanentHalt;
     }

   void Init(void)
     {
      double eq=AccountInfoDouble(ACCOUNT_EQUITY);
      m_dayStartEquity=eq;
      m_peakEquity=MathMax(eq,AccountInfoDouble(ACCOUNT_BALANCE));
      m_dayStamp=DayStamp(TimeCurrent());
     }

   //--- call every tick: rolls the trading day, tracks the equity peak
   void Refresh(void)
     {
      double eq=AccountInfoDouble(ACCOUNT_EQUITY);
      //--- the high-water mark follows REALISED balance, so one trade's adverse
      //    excursion is not mistaken for account-level drawdown
      double bal=AccountInfoDouble(ACCOUNT_BALANCE);
      if(bal>m_peakEquity) m_peakEquity=bal;

      datetime d=DayStamp(TimeCurrent());
      if(d!=m_dayStamp)
        {
         m_dayStamp=d;
         m_dayStartEquity=eq;
         m_lossStreak=0;
         m_cooldownUntil=0;
         if(m_haltedToday)
           {
            m_haltedToday=false;
            m_peakEquity=MathMax(eq,bal);   // re-baseline after a halted day
            KFX_WARN("drawdown halt lifted for the new day, peak re-baselined");
           }
         KFX_INFO(StringFormat("new trading day, baseline equity %.2f",eq));
        }
      if(m_dayStartEquity<=0) m_dayStartEquity=eq;
      if(m_peakEquity<=0)     m_peakEquity=eq;
     }

   //--- results feedback
   void OnTradeClosed(const double profit)
     {
      if(profit<0)
        {
         m_lossStreak++;
         if(m_maxLossStreak>0 && m_lossStreak>=m_maxLossStreak && m_cooldownMin>0)
           {
            m_cooldownUntil=(datetime)((long)TimeCurrent()+(long)m_cooldownMin*60);
            KFX_WARN(StringFormat("%d losses in a row -> cooling down until %s",
                     m_lossStreak,TimeToString(m_cooldownUntil,TIME_MINUTES)));
            m_lossStreak=0;
           }
        }
      else if(profit>0) m_lossStreak=0;
     }

   //--- gates ---------------------------------------------------------
   double DailyPnLPct(void)
     {
      if(m_dayStartEquity<=0) return 0;
      return 100.0*(AccountInfoDouble(ACCOUNT_EQUITY)-m_dayStartEquity)/m_dayStartEquity;
     }

   double DrawdownPct(void)
     {
      if(m_peakEquity<=0) return 0;
      return 100.0*(m_peakEquity-AccountInfoDouble(ACCOUNT_EQUITY))/m_peakEquity;
     }

   bool CanTrade(string &why)
     {
      why="";
      if(m_haltedForever) { why="halted: "+m_haltReason; return false; }
      if(m_haltedToday)    { why="halted for today: "+m_haltReason; return false; }

      if(m_maxDDPct>0 && DrawdownPct()>=m_maxDDPct)
        {
         m_haltReason=StringFormat("max drawdown %.2f%% reached (peak %.2f, equity %.2f)",
                                   DrawdownPct(),m_peakEquity,
                                   AccountInfoDouble(ACCOUNT_EQUITY));
         if(m_permanentHalt)
           {
            m_haltedForever=true;
            why="halted: "+m_haltReason+" - clear it with reset_halt once you have "
                "reviewed what went wrong";
           }
         else
           {
            m_haltedToday=true;
            why="halted for today: "+m_haltReason+" - trading resumes tomorrow";
           }
         KFX_ERR(why);
         return false;
        }

      double dp=DailyPnLPct();
      if(m_maxDailyLossPct>0 && dp<=-m_maxDailyLossPct)
        { why=StringFormat("daily loss limit hit (%.2f%%)",dp); return false; }

      if(m_profitTargetPct>0 && dp>=m_profitTargetPct)
        { why=StringFormat("daily profit target reached (%.2f%%) - banking it",dp); return false; }

      if(m_cooldownUntil>0 && TimeCurrent()<m_cooldownUntil)
        { why=StringFormat("cooldown until %s",TimeToString(m_cooldownUntil,TIME_MINUTES)); return false; }

      if(!AccountInfoInteger(ACCOUNT_TRADE_ALLOWED))
        { why="trading not allowed on account"; return false; }

      return true;
     }

   //--- how much open risk is already committed, in % of equity
   bool RoomForMoreRisk(const double openRiskPct,const double newRiskPct,string &why)
     {
      if(m_maxTotalRiskPct<=0) return true;
      if(openRiskPct+newRiskPct>m_maxTotalRiskPct+1e-9)
        {
         why=StringFormat("portfolio risk cap: open %.2f%% + new %.2f%% > %.2f%%",
                          openRiskPct,newRiskPct,m_maxTotalRiskPct);
         return false;
        }
      return true;
     }

   //--- position sizing -------------------------------------------------
   // stopPoints: distance between entry and stop, in points
   // returns 0 when the trade cannot be taken within the risk budget
   double Lots(const KfxSymbolProfile &p,const double stopPoints,string &why)
     {
      why="";
      if(stopPoints<=0)                { why="stop distance is zero"; return 0; }
      if(p.valuePerPointPerLot<=0)     { why="no point value for "+p.name; return 0; }

      double eq=AccountInfoDouble(ACCOUNT_EQUITY);
      double lot=0;

      if(m_mode==KFX_RISK_FIXEDLOT)      lot=m_fixedLot;
      else if(m_mode==KFX_RISK_MINLOT)   lot=p.volMin;
      else
        {
         double budget=eq*m_riskPct/100.0;
         lot=budget/(stopPoints*p.valuePerPointPerLot);
        }

      //--- snap to broker volume grid
      if(p.volStep>0) lot=MathFloor(lot/p.volStep+1e-9)*p.volStep;
      lot=NormalizeDouble(lot,8);

      //--- below minimum?
      if(lot<p.volMin-1e-9)
        {
         double minRisk=p.volMin*stopPoints*p.valuePerPointPerLot;
         double minRiskPct=(eq>0?100.0*minRisk/eq:999.0);
         if(!m_allowMinLotOverride)
           {
            why=StringFormat("min lot %.4f on %s would risk $%.2f (%.2f%% of $%.2f) "
                             "> cap %.2f%% - skipped",
                             p.volMin,p.name,minRisk,minRiskPct,eq,m_riskPct);
            return 0;
           }
         lot=p.volMin;
         KFX_WARN(StringFormat("min-lot override on %s: risking %.2f%% instead of %.2f%%",
                  p.name,minRiskPct,m_riskPct));
        }

      if(lot>p.volMax) lot=p.volMax;

      //--- margin check (leave 50% free)
      double marg=0;
      double price=SymbolInfoDouble(p.name,SYMBOL_ASK);
      if(OrderCalcMargin(ORDER_TYPE_BUY,p.name,lot,price,marg))
        {
         double freeMargin=AccountInfoDouble(ACCOUNT_MARGIN_FREE);
         while(lot>=p.volMin && marg>freeMargin*0.5)
           {
            lot-=p.volStep;
            if(lot<p.volMin) break;
            if(!OrderCalcMargin(ORDER_TYPE_BUY,p.name,lot,price,marg)) break;
           }
         if(lot<p.volMin-1e-9)
           { why="not enough free margin even for minimum lot"; return 0; }
        }

      return NormalizeDouble(lot,8);
     }

   //--- what a given lot/stop actually risks, in % of equity
   double RiskPctOf(const KfxSymbolProfile &p,const double lot,const double stopPoints)
     {
      double eq=AccountInfoDouble(ACCOUNT_EQUITY);
      if(eq<=0) return 0;
      return 100.0*lot*stopPoints*p.valuePerPointPerLot/eq;
     }

   //--- accessors
   double RiskPct(void)        const { return m_riskPct; }
   double DayStartEquity(void) const { return m_dayStartEquity; }
   double PeakEquity(void)     const { return m_peakEquity; }
   bool   Halted(void)         const { return m_haltedForever||m_haltedToday; }
   bool   HaltedForever(void)  const { return m_haltedForever; }
   string HaltReason(void)     const { return m_haltReason; }
   datetime CooldownUntil(void)const { return m_cooldownUntil; }
   void   ClearHalt(void)            { m_haltedForever=false; m_haltedToday=false;
                                       m_haltReason=""; m_cooldownUntil=0;
                                       m_peakEquity=MathMax(AccountInfoDouble(ACCOUNT_EQUITY),
                                                            AccountInfoDouble(ACCOUNT_BALANCE)); }
   void   Halt(const string reason)  { m_haltedForever=true; m_haltReason=reason; }
  };
