//+------------------------------------------------------------------+
//|  OrderBlocks.mqh - order blocks, fair value gaps, mitigation      |
//+------------------------------------------------------------------+
#include "Core.mqh"
#include "MarketStructure.mqh"

#define KFX_MAX_ZONES 24

//+------------------------------------------------------------------+
//| An order block here is strictly defined:                          |
//|   1. a candle against the coming move (down candle for a bullish  |
//|      OB) that is the LAST such candle before the impulse,         |
//|   2. followed by displacement - a move of at least                |
//|      `minDisplaceATR` ATRs away from the block,                   |
//|   3. that displacement breaks a prior swing (BOS), and            |
//|   4. ideally leaves a fair value gap behind it.                   |
//| Blocks are mitigated (retired) once price closes through the far  |
//| side of the zone.                                                 |
//+------------------------------------------------------------------+
class CKfxOrderBlocks
  {
private:
   string            m_sym;
   ENUM_TIMEFRAMES   m_tf;
   int               m_depth;
   int               m_impulseBars;      // bars allowed for the displacement leg
   double            m_minDisplaceATR;
   bool              m_useBodyOnly;      // zone = body, else full candle range
   bool              m_requireFVG;
   int               m_atrHandle;

   KfxZone           m_zones[KFX_MAX_ZONES];
   int               m_count;
   datetime          m_lastBuild;

   double ATR(void)
     {
      double a[];
      if(m_atrHandle==INVALID_HANDLE) return 0;
      if(CopyBuffer(m_atrHandle,0,1,1,a)<1) return 0;
      return a[0];
     }

   void Add(const KfxZone &z)
     {
      // drop duplicates that overlap heavily with an existing zone
      for(int i=0;i<m_count;i++)
        {
         if(m_zones[i].dir!=z.dir) continue;
         double ov=MathMin(m_zones[i].top,z.top)-MathMax(m_zones[i].bottom,z.bottom);
         double h =MathMax(1e-12,z.top-z.bottom);
         if(ov>0 && ov/h>0.6) return;
        }
      if(m_count<KFX_MAX_ZONES) { m_zones[m_count]=z; m_count++; return; }
      // replace the oldest
      int oldest=0;
      for(int i=1;i<m_count;i++) if(m_zones[i].created<m_zones[oldest].created) oldest=i;
      m_zones[oldest]=z;
     }

public:
   CKfxOrderBlocks(void)
     {
      m_sym=""; m_tf=PERIOD_M15; m_depth=250; m_impulseBars=5;
      m_minDisplaceATR=1.2; m_useBodyOnly=false; m_requireFVG=false;
      m_atrHandle=INVALID_HANDLE; m_count=0; m_lastBuild=0;
      for(int i=0;i<KFX_MAX_ZONES;i++) KfxZoneReset(m_zones[i]);
     }
   ~CKfxOrderBlocks(void)
     { if(m_atrHandle!=INVALID_HANDLE) IndicatorRelease(m_atrHandle); }

   bool Configure(const string sym,const ENUM_TIMEFRAMES tf,const int depth,
                  const int impulseBars,const double minDisplaceATR,
                  const bool bodyOnly,const bool requireFVG,const int atrPeriod)
     {
      m_sym=sym; m_tf=tf; m_depth=MathMax(60,depth);
      m_impulseBars=MathMax(2,impulseBars);
      m_minDisplaceATR=minDisplaceATR; m_useBodyOnly=bodyOnly; m_requireFVG=requireFVG;
      if(m_atrHandle!=INVALID_HANDLE) IndicatorRelease(m_atrHandle);
      m_atrHandle=iATR(sym,tf,atrPeriod);
      return (m_atrHandle!=INVALID_HANDLE);
     }

   int  Count(void) const { return m_count; }
   bool Zone(const int i,KfxZone &out) const
     { if(i<0||i>=m_count) return false; out=m_zones[i]; return true; }

   //+---------------------------------------------------------------+
   //| Rebuild the zone list. Call once per closed bar.                |
   //+---------------------------------------------------------------+
   bool Build(CKfxStructure &st)
     {
      double atr=ATR();
      if(atr<=0) return false;

      MqlRates r[]; ArraySetAsSeries(r,true);
      int need=m_depth+m_impulseBars+6;
      int got=CopyRates(m_sym,m_tf,0,need,r);
      if(got<m_impulseBars+10) return false;

      m_count=0;
      for(int i=0;i<KFX_MAX_ZONES;i++) KfxZoneReset(m_zones[i]);

      int limit=MathMin(got-m_impulseBars-3,m_depth);

      for(int i=limit;i>=m_impulseBars+1;i--)
        {
         bool down = (r[i].close<r[i].open);
         bool up   = (r[i].close>r[i].open);
         if(!down && !up) continue;

         //--- measure the displacement leg that follows
         double legHigh=r[i-1].high, legLow=r[i-1].low;
         for(int k=2;k<=m_impulseBars && (i-k)>=1;k++)
           {
            legHigh=MathMax(legHigh,r[i-k].high);
            legLow =MathMin(legLow ,r[i-k].low );
           }

         //================= bullish order block =======================
         if(down)
           {
            double disp=(legHigh-r[i].low)/atr;
            if(disp>=m_minDisplaceATR)
              {
               // the leg must not have first destroyed the block
               bool intact=true;
               for(int k=1;k<=m_impulseBars && (i-k)>=1;k++)
                  if(r[i-k].close<r[i].low) { intact=false; break; }

               // displacement must break a prior swing high (BOS)
               bool bos=false;
               KfxSwing sh;
               for(int s=0;s<st.SwingHighCount();s++)
                  if(st.SwingHigh(s,sh) && sh.time<r[i].time && legHigh>sh.price)
                    { bos=true; break; }

               // fair value gap inside the leg: low[i-2] > high[i]
               bool fvg=false;
               if((i-2)>=0) fvg=(r[i-2].low>r[i].high);
               for(int k=1;k+2<=m_impulseBars && (i-k-2)>=0;k++)
                  if(r[i-k-2].low>r[i-k].high) { fvg=true; break; }

               if(intact && bos && (!m_requireFVG || fvg))
                 {
                  KfxZone z; KfxZoneReset(z);
                  z.active=true; z.dir=KFX_DIR_LONG;
                  z.top    = (m_useBodyOnly? MathMax(r[i].open,r[i].close) : r[i].high);
                  z.bottom = (m_useBodyOnly? MathMin(r[i].open,r[i].close) : r[i].low);
                  z.created=r[i].time; z.hasFVG=fvg; z.impulse=disp;
                  z.sweptLiq=WasSweep(r,got,i,false);
                  if(!Mitigated(r,got,i,z)) Add(z);
                 }
              }
           }

         //================= bearish order block =======================
         if(up)
           {
            double disp=(r[i].high-legLow)/atr;
            if(disp>=m_minDisplaceATR)
              {
               bool intact=true;
               for(int k=1;k<=m_impulseBars && (i-k)>=1;k++)
                  if(r[i-k].close>r[i].high) { intact=false; break; }

               bool bos=false;
               KfxSwing sl;
               for(int s=0;s<st.SwingLowCount();s++)
                  if(st.SwingLow(s,sl) && sl.time<r[i].time && legLow<sl.price)
                    { bos=true; break; }

               bool fvg=false;
               if((i-2)>=0) fvg=(r[i-2].high<r[i].low);
               for(int k=1;k+2<=m_impulseBars && (i-k-2)>=0;k++)
                  if(r[i-k-2].high<r[i-k].low) { fvg=true; break; }

               if(intact && bos && (!m_requireFVG || fvg))
                 {
                  KfxZone z; KfxZoneReset(z);
                  z.active=true; z.dir=KFX_DIR_SHORT;
                  z.top    = (m_useBodyOnly? MathMax(r[i].open,r[i].close) : r[i].high);
                  z.bottom = (m_useBodyOnly? MathMin(r[i].open,r[i].close) : r[i].low);
                  z.created=r[i].time; z.hasFVG=fvg; z.impulse=disp;
                  z.sweptLiq=WasSweep(r,got,i,true);
                  if(!Mitigated(r,got,i,z)) Add(z);
                 }
              }
           }
        }
      m_lastBuild=TimeCurrent();
      return (m_count>0);
     }

private:
   //--- has price closed through the far side of the zone since it formed?
   bool Mitigated(MqlRates &r[],const int got,const int formedAt,const KfxZone &z) const
     {
      for(int j=formedAt-1;j>=1;j--)
        {
         if(z.dir==KFX_DIR_LONG  && r[j].close<z.bottom) return true;
         if(z.dir==KFX_DIR_SHORT && r[j].close>z.top   ) return true;
        }
      return false;
     }

   //--- did the candles just before the block take out a local extreme
   //    and close back inside? marks engineered liquidity.
   bool WasSweep(MqlRates &r[],const int got,const int at,const bool highSide) const
     {
      int look=6;
      if(at+look+1>=got) return false;
      if(highSide)
        {
         double ref=r[at+1].high;
         for(int k=2;k<=look;k++) ref=MathMax(ref,r[at+k].high);
         return (r[at].high>ref && r[at].close<ref);
        }
      double ref=r[at+1].low;
      for(int k=2;k<=look;k++) ref=MathMin(ref,r[at+k].low);
      return (r[at].low<ref && r[at].close>ref);
     }

public:
   //+---------------------------------------------------------------+
   //| Best zone price is currently trading into, for a given bias.    |
   //| Returns index or -1. `tolerance` widens the zone slightly.      |
   //+---------------------------------------------------------------+
   int ZoneAtPrice(const double price,const ENUM_KFX_DIR bias,const double tolerance) const
     {
      int best=-1; double bestScore=-1;
      for(int i=0;i<m_count;i++)
        {
         if(!m_zones[i].active) continue;
         if(bias!=KFX_DIR_NONE && m_zones[i].dir!=bias) continue;
         double top=m_zones[i].top+tolerance;
         double bot=m_zones[i].bottom-tolerance;
         if(price>top || price<bot) continue;
         double score=m_zones[i].impulse
                    + (m_zones[i].hasFVG  ? 1.0:0.0)
                    + (m_zones[i].sweptLiq? 1.0:0.0);
         if(score>bestScore) { bestScore=score; best=i; }
        }
      return best;
     }

   //--- nearest unmitigated zone in a direction (for context / targets)
   bool NearestZone(const double price,const ENUM_KFX_DIR dir,KfxZone &out) const
     {
      double bestDist=DBL_MAX; bool found=false;
      for(int i=0;i<m_count;i++)
        {
         if(!m_zones[i].active || m_zones[i].dir!=dir) continue;
         double mid=(m_zones[i].top+m_zones[i].bottom)*0.5;
         double d=MathAbs(mid-price);
         if(d<bestDist) { bestDist=d; out=m_zones[i]; found=true; }
        }
      return found;
     }
  };
