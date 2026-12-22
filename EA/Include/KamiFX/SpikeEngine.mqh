//+------------------------------------------------------------------+
//|  SpikeEngine.mqh - Boom / Crash spike catcher                     |
//|                                                                   |
//|  Boom  indices: price drips DOWN slowly, then spikes UP hard.      |
//|  Crash indices: price drips UP slowly, then spikes DOWN hard.      |
//|                                                                   |
//|  So we only ever trade in the spike direction: long on Boom,       |
//|  short on Crash. Selling the Boom drip looks like free money and   |
//|  is how these accounts die - one spike erases hundreds of wins.    |
//|                                                                   |
//|  This is a LOW win-rate, HIGH reward-to-risk engine by design.     |
//|  Expect to lose most attempts for small amounts and win big on     |
//|  the ones that connect. Sizing and attempt caps are what make it   |
//|  survivable.                                                      |
//+------------------------------------------------------------------+
#include "Core.mqh"
#include "SymbolProfile.mqh"

//+------------------------------------------------------------------+
struct KfxSpikeParams
  {
   ENUM_TIMEFRAMES   tf;
   int               statBars;          // history scanned for spike stats
   double            spikeMultiple;     // range > N x median range = a spike
   int               atrPeriod;
   int               slowMaPeriod;      // the drip reference
   int               rsiPeriod;
   double            rsiTrigger;        // oversold (boom) / overbought (crash)
   double            minDripATR;        // how far into the drip before we try
   double            dueQuantile;       // bars-since-spike percentile to arm
   double            slAtrMult;         // stop = N x ATR
   double            tpSpikeFraction;   // take profit = N x median spike size
   double            minRR;             // reject if the geometry is worse
   int               postSpikeCooldown; // bars to stand aside after a spike
   int               maxAttemptsPerDrip;
   double            maxSpreadATR;
   double            maxCostR;         // reject if spread/stopDistance exceeds this
  };

void KfxSpikeDefaults(KfxSpikeParams &p)
  {
   p.tf=PERIOD_M1; p.statBars=4000; p.spikeMultiple=4.0;
   p.atrPeriod=14; p.slowMaPeriod=50; p.rsiPeriod=14; p.rsiTrigger=30.0;
   p.minDripATR=1.5; p.dueQuantile=0.45;
   p.slAtrMult=1.6; p.tpSpikeFraction=0.55; p.minRR=2.0;
   p.postSpikeCooldown=15; p.maxAttemptsPerDrip=3;
   p.maxSpreadATR=0.5;
   p.maxCostR=0.010;
  }

//+------------------------------------------------------------------+
class CKfxSpikeEngine
  {
private:
   string            m_sym;
   KfxSpikeParams    m_p;
   ENUM_KFX_DIR      m_dir;            // fixed by family, or learned when flipping
   bool              m_flip;           // direction alternates: measure, do not assume
   int               m_atrH, m_maH, m_rsiH;

   //--- learned statistics
   double            m_medRange;
   double            m_medSpike;       // median spike excursion (price units)
   double            m_p25Spike;
   double            m_medInterval;    // median bars between spikes
   double            m_armInterval;    // dueQuantile of intervals
   int               m_spikeCount;
   datetime          m_lastSpikeTime;
   int               m_barsSinceSpike;
   bool              m_statsReady;
   datetime          m_statsStamp;

   int               m_attemptsThisDrip;
   datetime          m_lastSignalBar;
   string            m_note;

   double Buf(const int h,const int shift=1)
     {
      double a[];
      if(h==INVALID_HANDLE) return 0;
      if(CopyBuffer(h,0,shift,1,a)<1) return 0;
      return a[0];
     }

public:
   CKfxSpikeEngine(void)
     {
      m_sym=""; m_dir=KFX_DIR_NONE; m_flip=false;
      m_atrH=INVALID_HANDLE; m_maH=INVALID_HANDLE; m_rsiH=INVALID_HANDLE;
      m_medRange=0; m_medSpike=0; m_p25Spike=0; m_medInterval=0; m_armInterval=0;
      m_spikeCount=0; m_lastSpikeTime=0; m_barsSinceSpike=0;
      m_statsReady=false; m_statsStamp=0;
      m_attemptsThisDrip=0; m_lastSignalBar=0; m_note="";
      KfxSpikeDefaults(m_p);
     }
   ~CKfxSpikeEngine(void)
     {
      if(m_atrH!=INVALID_HANDLE) IndicatorRelease(m_atrH);
      if(m_maH !=INVALID_HANDLE) IndicatorRelease(m_maH);
      if(m_rsiH!=INVALID_HANDLE) IndicatorRelease(m_rsiH);
     }

   string Note(void) const { return m_note; }
   bool   StatsReady(void) const { return m_statsReady; }
   double MedianSpike(void) const { return m_medSpike; }
   double MedianInterval(void) const { return m_medInterval; }
   int    BarsSinceSpike(void) const { return m_barsSinceSpike; }
   int    SpikeCount(void) const { return m_spikeCount; }
   ENUM_KFX_DIR Direction(void) const { return m_dir; }

   bool Init(const string sym,const ENUM_KFX_FAMILY fam,const KfxSpikeParams &p)
     {
      m_sym=sym; m_p=p;
      m_flip=(fam==KFX_FAM_FLIP);
      m_dir=(fam==KFX_FAM_BOOM ? KFX_DIR_LONG : KFX_DIR_SHORT);
      m_atrH=iATR(sym,p.tf,p.atrPeriod);
      m_maH =iMA (sym,p.tf,p.slowMaPeriod,0,MODE_EMA,PRICE_CLOSE);
      m_rsiH=iRSI(sym,p.tf,p.rsiPeriod,PRICE_CLOSE);
      if(m_atrH==INVALID_HANDLE||m_maH==INVALID_HANDLE||m_rsiH==INVALID_HANDLE)
        { KFX_ERR("Spike: indicator handles failed on "+sym); return false; }
      return true;
     }

   //+---------------------------------------------------------------+
   //| Learn spike size and frequency from history.                    |
   //| Refreshed every hour - the generator is stationary, so this is  |
   //| cheap and stable.                                               |
   //+---------------------------------------------------------------+
   bool BuildStats(const bool force=false)
     {
      if(!force && m_statsReady && TimeCurrent()-m_statsStamp<3600) return true;

      MqlRates r[]; ArraySetAsSeries(r,true);
      int got=CopyRates(m_sym,m_p.tf,0,m_p.statBars,r);
      if(got<200) { m_note="not enough history for spike stats"; return false; }

      //--- median candle range as the baseline
      double ranges[]; ArrayResize(ranges,got-1);
      for(int i=1;i<got;i++) ranges[i-1]=r[i].high-r[i].low;
      m_medRange=KfxMedian(ranges);
      if(m_medRange<=0) { m_note="degenerate candle ranges"; return false; }

      double thresh=m_medRange*m_p.spikeMultiple;

      //--- On a flip symbol the spike direction alternates, so it has to be
      //    measured rather than read off the name. Count spikes both ways over
      //    the recent half of the window and trade whichever currently
      //    dominates; getting this backwards means selling into the spike,
      //    which is the one thing that reliably destroys these accounts.
      if(m_flip)
        {
         int recent=MathMax(200,got/2);
         int up=0, dn=0;
         double upSize=0, dnSize=0;
         for(int i=1;i<recent;i++)
           {
            double exUp=r[i].high-r[i].open;
            double exDn=r[i].open-r[i].low;
            if(exUp>=thresh) { up++;  upSize+=exUp; }
            if(exDn>=thresh) { dn++;  dnSize+=exDn; }
           }
         ENUM_KFX_DIR was=m_dir;
         if(up==0 && dn==0) { m_note="no spikes either way on this flip symbol"; return false; }
         m_dir=(upSize>=dnSize ? KFX_DIR_LONG : KFX_DIR_SHORT);
         if(was!=m_dir)
            KFX_INFO(StringFormat("%s flip regime: spikes %s (up %d/%.1f vs down %d/%.1f)",
                     m_sym,KfxDirStr(m_dir),up,upSize,dn,dnSize));
        }

      //--- collect spikes in the traded direction
      double sizes[]; int spikeBars[];
      ArrayResize(sizes,0); ArrayResize(spikeBars,0);
      for(int i=got-1;i>=1;i--)
        {
         double excursion=(m_dir==KFX_DIR_LONG ? r[i].high-r[i].open
                                               : r[i].open-r[i].low);
         if(excursion<thresh) continue;
         int n=ArraySize(sizes);
         ArrayResize(sizes,n+1);      sizes[n]=excursion;
         ArrayResize(spikeBars,n+1);  spikeBars[n]=i;
        }

      m_spikeCount=ArraySize(sizes);
      if(m_spikeCount<5)
        {
         m_note=StringFormat("only %d spikes in %d bars - lower SpikeMultiple",
                             m_spikeCount,got);
         return false;
        }

      m_medSpike=KfxMedian(sizes);
      m_p25Spike=KfxPercentile(sizes,0.25);

      //--- intervals, in bars, between consecutive spikes
      double iv[]; ArrayResize(iv,MathMax(0,m_spikeCount-1));
      for(int i=0;i<m_spikeCount-1;i++)
         iv[i]=(double)MathAbs(spikeBars[i]-spikeBars[i+1]);
      if(ArraySize(iv)>0)
        {
         m_medInterval=KfxMedian(iv);
         m_armInterval=KfxPercentile(iv,m_p.dueQuantile);
        }
      else { m_medInterval=0; m_armInterval=0; }

      //--- most recent spike
      m_lastSpikeTime=r[spikeBars[0]].time;
      m_barsSinceSpike=spikeBars[0];

      m_statsReady=true;
      m_statsStamp=TimeCurrent();
      KFX_INFO(StringFormat("%s spike stats: n=%d medSize=%.2f (%.1fx range) "
                            "medInterval=%.0f bars armAt=%.0f lastSpike=%d bars ago",
               m_sym,m_spikeCount,m_medSpike,m_medSpike/m_medRange,
               m_medInterval,m_armInterval,m_barsSinceSpike));
      return true;
     }

   //--- refresh bars-since-spike without a full rebuild
   void TouchRecent(void)
     {
      if(!m_statsReady) return;
      MqlRates r[]; ArraySetAsSeries(r,true);
      int look=(int)MathMin(2000,MathMax(200,m_medInterval*5));
      int got=CopyRates(m_sym,m_p.tf,0,look,r);
      if(got<10) return;
      double thresh=m_medRange*m_p.spikeMultiple;
      for(int i=1;i<got;i++)
        {
         double ex=(m_dir==KFX_DIR_LONG ? r[i].high-r[i].open : r[i].open-r[i].low);
         if(ex>=thresh)
           {
            if(r[i].time!=m_lastSpikeTime) m_attemptsThisDrip=0;  // new drip cycle
            m_lastSpikeTime=r[i].time;
            m_barsSinceSpike=i;
            return;
           }
        }
      m_barsSinceSpike=got;
     }

   //+---------------------------------------------------------------+
   bool Evaluate(const KfxSymbolProfile &sp,KfxSignal &sig)
     {
      KfxSignalReset(sig);
      m_note="";

      if(!BuildStats()) return false;
      TouchRecent();

      double atr=Buf(m_atrH);
      if(atr<=0) { m_note="no ATR"; return false; }

      double spread=SymbolInfoDouble(m_sym,SYMBOL_ASK)-SymbolInfoDouble(m_sym,SYMBOL_BID);
      if(m_p.maxSpreadATR>0 && spread>atr*m_p.maxSpreadATR)
        { m_note="spread too wide"; return false; }

      //--- stand aside right after a spike: price usually gives it back
      if(m_barsSinceSpike<m_p.postSpikeCooldown)
        { m_note=StringFormat("post-spike cooldown (%d/%d bars)",
                 m_barsSinceSpike,m_p.postSpikeCooldown); return false; }

      //--- a spike must be statistically "due"
      if(m_armInterval>0 && m_barsSinceSpike<m_armInterval)
        { m_note=StringFormat("spike not due yet (%d bars, arm at %.0f)",
                 m_barsSinceSpike,m_armInterval); return false; }

      if(m_p.maxAttemptsPerDrip>0 && m_attemptsThisDrip>=m_p.maxAttemptsPerDrip)
        { m_note=StringFormat("%d attempts already in this drip",m_attemptsThisDrip);
          return false; }

      datetime lbar=(datetime)SeriesInfoInteger(m_sym,m_p.tf,SERIES_LASTBAR_DATE);
      if(lbar==m_lastSignalBar) { m_note="already evaluated this bar"; return false; }

      MqlRates r[]; ArraySetAsSeries(r,true);
      if(CopyRates(m_sym,m_p.tf,0,5,r)<4) { m_note="no rates"; return false; }

      double ma=Buf(m_maH);
      if(ma<=0) { m_note="no MA"; return false; }
      double rsi=Buf(m_rsiH);

      //--- how deep are we into the drip, measured against the slow EMA
      double dripATR=(m_dir==KFX_DIR_LONG ? (ma-r[1].close)/atr : (r[1].close-ma)/atr);
      if(dripATR<m_p.minDripATR)
        { m_note=StringFormat("drip only %.2f ATR from EMA (need %.2f)",
                 dripATR,m_p.minDripATR); return false; }

      //--- momentum extreme
      if(m_dir==KFX_DIR_LONG && rsi>m_p.rsiTrigger)
        { m_note=StringFormat("RSI %.1f not oversold (<%.0f)",rsi,m_p.rsiTrigger);
          return false; }
      if(m_dir==KFX_DIR_SHORT && rsi<(100.0-m_p.rsiTrigger))
        { m_note=StringFormat("RSI %.1f not overbought (>%.0f)",
                 rsi,100.0-m_p.rsiTrigger); return false; }

      //--- trigger: the drip has stalled on the last closed bar
      bool stall=false;
      if(m_dir==KFX_DIR_LONG)
         stall=(r[1].close>r[1].open && r[1].low<=r[2].low);
      else
         stall=(r[1].close<r[1].open && r[1].high>=r[2].high);
      if(!stall) { m_note="drip has not stalled yet"; return false; }

      //--- geometry
      double entry=(m_dir==KFX_DIR_LONG ? SymbolInfoDouble(m_sym,SYMBOL_ASK)
                                        : SymbolInfoDouble(m_sym,SYMBOL_BID));
      double stopDist=atr*m_p.slAtrMult;
      double minStop=(double)sp.stopsLevel*sp.point;
      if(minStop>0 && stopDist<minStop*1.5) stopDist=minStop*1.5;

      double sl=(m_dir==KFX_DIR_LONG ? entry-stopDist : entry+stopDist);
      double tpDist=m_medSpike*m_p.tpSpikeFraction;
      if(tpDist<stopDist*m_p.minRR) tpDist=stopDist*m_p.minRR;
      double tp=(m_dir==KFX_DIR_LONG ? entry+tpDist : entry-tpDist);

      //--- cost gate: spread as a share of one R (see SmcEngine for why)
      double costR=(stopDist>0 ? spread/stopDist : 1.0);
      if(m_p.maxCostR>0 && costR>m_p.maxCostR)
        {
         m_note=StringFormat("cost %.2f%%R exceeds cap %.2f%%R",
                             costR*100.0,m_p.maxCostR*100.0);
         return false;
        }

      double rr=tpDist/stopDist;
      if(rr<m_p.minRR)
        { m_note=StringFormat("RR %.2f below %.2f",rr,m_p.minRR); return false; }

      m_lastSignalBar=lbar;
      m_attemptsThisDrip++;

      double q=45.0;
      q+=MathMin(20.0,(dripATR-m_p.minDripATR)*8.0);
      if(m_armInterval>0)
         q+=MathMin(15.0,(m_barsSinceSpike/MathMax(1.0,m_armInterval)-1.0)*15.0);
      q+=MathMin(10.0,(rr-m_p.minRR)*3.0);
      q=MathMax(0.0,MathMin(100.0,q));

      sig.valid=true;
      sig.dir=m_dir;
      sig.entry=0;
      sig.sl=NormalizeDouble(sl,sp.digits);
      sig.tp=NormalizeDouble(tp,sp.digits);
      sig.tp1=0;                       // spikes are one-shot: no partial
      sig.quality=q;
      sig.setupBar=lbar;
      sig.reason=StringFormat("SPIKE %s | drip=%.1fATR | %d bars since spike "
                              "(med %.0f) | RR=%.1f | attempt %d/%d | Q=%.0f",
                   KfxDirStr(m_dir),dripATR,m_barsSinceSpike,m_medInterval,
                   rr,m_attemptsThisDrip,m_p.maxAttemptsPerDrip,q);
      m_note=sig.reason;
      return true;
     }
  };
