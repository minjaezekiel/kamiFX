//+------------------------------------------------------------------+
//|  VolumeProfile.mqh - fixed range volume profile (POC / VA / LVN)  |
//+------------------------------------------------------------------+
#include "Core.mqh"

#define KFX_MAX_BINS 240

//+------------------------------------------------------------------+
//| Builds a fixed-range profile over the last N bars: each bar's      |
//| tick volume is spread uniformly across the price bins its range    |
//| covers. Gives POC, value area high/low, and the low volume nodes   |
//| price tends to travel through quickly.                             |
//|                                                                    |
//| Note: synthetic indices have no real traded volume - MT5 reports   |
//| tick volume. That still maps where price spent time, which is       |
//| what we use it for (acceptance vs rejection), so the profile is    |
//| really a time-at-price profile here. It is used as confluence,     |
//| never as a standalone signal.                                      |
//+------------------------------------------------------------------+
class CKfxVolumeProfile
  {
private:
   string            m_sym;
   ENUM_TIMEFRAMES   m_tf;
   int               m_bars;
   int               m_bins;
   double            m_valueAreaPct;

   double            m_vol[KFX_MAX_BINS];
   double            m_binLow[KFX_MAX_BINS];
   double            m_binSize;
   double            m_rangeLow, m_rangeHigh;
   int               m_pocIdx;
   double            m_poc, m_vah, m_val;
   double            m_total;
   bool              m_ready;

public:
   CKfxVolumeProfile(void)
     {
      m_sym=""; m_tf=PERIOD_M15; m_bars=200; m_bins=60; m_valueAreaPct=70.0;
      m_binSize=0; m_rangeLow=0; m_rangeHigh=0; m_pocIdx=-1;
      m_poc=0; m_vah=0; m_val=0; m_total=0; m_ready=false;
      ArrayInitialize(m_vol,0.0);
     }

   void Configure(const string sym,const ENUM_TIMEFRAMES tf,const int bars,
                  const int bins,const double valueAreaPct)
     {
      m_sym=sym; m_tf=tf;
      m_bars=MathMax(30,bars);
      m_bins=MathMax(10,MathMin(KFX_MAX_BINS,bins));
      m_valueAreaPct=MathMax(50.0,MathMin(95.0,valueAreaPct));
     }

   bool Ready(void) const { return m_ready; }
   double POC(void)  const { return m_poc; }
   double VAH(void)  const { return m_vah; }
   double VAL(void)  const { return m_val; }
   double RangeHigh(void) const { return m_rangeHigh; }
   double RangeLow (void) const { return m_rangeLow;  }

   //+---------------------------------------------------------------+
   bool Build(void)
     {
      m_ready=false;
      MqlRates r[]; ArraySetAsSeries(r,true);
      int got=CopyRates(m_sym,m_tf,0,m_bars+2,r);
      if(got<20) return false;

      m_rangeHigh=r[1].high; m_rangeLow=r[1].low;
      for(int i=1;i<got;i++)
        { m_rangeHigh=MathMax(m_rangeHigh,r[i].high); m_rangeLow=MathMin(m_rangeLow,r[i].low); }
      if(m_rangeHigh<=m_rangeLow) return false;

      m_binSize=(m_rangeHigh-m_rangeLow)/m_bins;
      if(m_binSize<=0) return false;

      ArrayInitialize(m_vol,0.0);
      for(int b=0;b<m_bins;b++) m_binLow[b]=m_rangeLow+b*m_binSize;

      m_total=0;
      for(int i=1;i<got;i++)
        {
         double v=(double)r[i].tick_volume;
         if(v<=0) v=1.0;
         int b0=(int)MathFloor((r[i].low -m_rangeLow)/m_binSize);
         int b1=(int)MathFloor((r[i].high-m_rangeLow)/m_binSize);
         b0=MathMax(0,MathMin(m_bins-1,b0));
         b1=MathMax(0,MathMin(m_bins-1,b1));
         int span=b1-b0+1;
         double share=v/span;
         for(int b=b0;b<=b1;b++) m_vol[b]+=share;
         m_total+=v;
        }
      if(m_total<=0) return false;

      //--- point of control
      m_pocIdx=0;
      for(int b=1;b<m_bins;b++) if(m_vol[b]>m_vol[m_pocIdx]) m_pocIdx=b;
      m_poc=m_binLow[m_pocIdx]+m_binSize*0.5;

      //--- value area: grow out from the POC, always taking the richer side
      double target=m_total*m_valueAreaPct/100.0;
      double acc=m_vol[m_pocIdx];
      int lo=m_pocIdx, hi=m_pocIdx;
      while(acc<target && (lo>0 || hi<m_bins-1))
        {
         double below=(lo>0        ? m_vol[lo-1] : -1.0);
         double above=(hi<m_bins-1 ? m_vol[hi+1] : -1.0);
         if(above>=below && above>=0) { hi++; acc+=m_vol[hi]; }
         else if(below>=0)            { lo--; acc+=m_vol[lo]; }
         else break;
        }
      m_val=m_binLow[lo];
      m_vah=m_binLow[hi]+m_binSize;

      m_ready=true;
      return true;
     }

   //--- volume at a price, normalised 0..1 against the POC
   double RelVolumeAt(const double price) const
     {
      if(!m_ready || m_binSize<=0) return 0;
      int b=(int)MathFloor((price-m_rangeLow)/m_binSize);
      if(b<0 || b>=m_bins) return 0;
      if(m_vol[m_pocIdx]<=0) return 0;
      return m_vol[b]/m_vol[m_pocIdx];
     }

   bool InValueArea(const double price) const
     { return (m_ready && price<=m_vah && price>=m_val); }

   //--- a low volume node: thin shelf price slices through.
   //    Entering toward an LVN is a tailwind for runners.
   bool IsLowVolumeNode(const double price,const double thresh=0.30) const
     { return (m_ready && RelVolumeAt(price)<thresh); }

   bool IsHighVolumeNode(const double price,const double thresh=0.75) const
     { return (m_ready && RelVolumeAt(price)>=thresh); }

   //+---------------------------------------------------------------+
   //| Next thin shelf in a direction - a natural runner target.       |
   //+---------------------------------------------------------------+
   double NextLVN(const double from,const ENUM_KFX_DIR dir,const double thresh=0.30) const
     {
      if(!m_ready) return 0;
      int b=(int)MathFloor((from-m_rangeLow)/m_binSize);
      b=MathMax(0,MathMin(m_bins-1,b));
      double pocV=m_vol[m_pocIdx];
      if(pocV<=0) return 0;
      if(dir==KFX_DIR_LONG)
        {
         for(int i=b+1;i<m_bins;i++)
            if(m_vol[i]/pocV<thresh) return m_binLow[i]+m_binSize*0.5;
         return m_rangeHigh;
        }
      if(dir==KFX_DIR_SHORT)
        {
         for(int i=b-1;i>=0;i--)
            if(m_vol[i]/pocV<thresh) return m_binLow[i]+m_binSize*0.5;
         return m_rangeLow;
        }
      return 0;
     }

   //--- confluence score 0..1 for taking `dir` at `price`
   double Confluence(const double price,const ENUM_KFX_DIR dir) const
     {
      if(!m_ready) return 0.5;
      double s=0.0;
      // entering at a value-area edge is better than mid-range noise
      double edgeDist=MathMin(MathAbs(price-m_vah),MathAbs(price-m_val));
      double rng=MathMax(1e-12,m_vah-m_val);
      if(edgeDist/rng<0.15) s+=0.35;
      // long from below value / short from above value = reversion tailwind
      if(dir==KFX_DIR_LONG  && price<=m_val) s+=0.30;
      if(dir==KFX_DIR_SHORT && price>=m_vah) s+=0.30;
      // clear runway toward the target
      double lvn=NextLVN(price,dir);
      if(lvn>0 && MathAbs(lvn-price)>rng*0.2) s+=0.25;
      // entering straight into a high volume shelf is a headwind
      if(IsHighVolumeNode(price)) s-=0.15;
      return MathMax(0.0,MathMin(1.0,s+0.3));
     }

   string Describe(void) const
     {
      int d=(int)SymbolInfoInteger(m_sym,SYMBOL_DIGITS);
      if(!m_ready) return "profile not ready";
      return StringFormat("POC=%.*f VAH=%.*f VAL=%.*f",d,m_poc,d,m_vah,d,m_val);
     }
  };
