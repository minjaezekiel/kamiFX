//+------------------------------------------------------------------+
//|  MarketStructure.mqh - swings, BOS / CHOCH, bias, liquidity       |
//+------------------------------------------------------------------+
#include "Core.mqh"

#define KFX_MAX_SWINGS 64

//+------------------------------------------------------------------+
//| Reads a timeframe and maintains the swing skeleton of price.      |
//| Swings are fractals: a high with `strength` lower highs on both   |
//| sides (and the mirror for lows). Confirmed swings only - the last |
//| `strength` bars are never treated as finished swings.             |
//+------------------------------------------------------------------+
class CKfxStructure
  {
private:
   string            m_sym;
   ENUM_TIMEFRAMES   m_tf;
   int               m_strength;
   int               m_depth;         // bars to analyse

   KfxSwing          m_highs[KFX_MAX_SWINGS];
   KfxSwing          m_lows [KFX_MAX_SWINGS];
   int               m_nHigh, m_nLow;

   ENUM_KFX_DIR      m_bias;
   datetime          m_lastBOS;
   ENUM_KFX_DIR      m_lastBOSDir;
   bool              m_lastWasCHOCH;

   //--- most recent confirmed values
   double            m_lastHigh, m_prevHigh, m_lastLow, m_prevLow;
   datetime          m_lastHighT, m_lastLowT;

   void PushHigh(const datetime t,const double pr,const int bar)
     {
      for(int i=KFX_MAX_SWINGS-1;i>0;i--) m_highs[i]=m_highs[i-1];
      m_highs[0].time=t; m_highs[0].price=pr; m_highs[0].bar=bar; m_highs[0].isHigh=true;
      if(m_nHigh<KFX_MAX_SWINGS) m_nHigh++;
     }
   void PushLow(const datetime t,const double pr,const int bar)
     {
      for(int i=KFX_MAX_SWINGS-1;i>0;i--) m_lows[i]=m_lows[i-1];
      m_lows[0].time=t; m_lows[0].price=pr; m_lows[0].bar=bar; m_lows[0].isHigh=false;
      if(m_nLow<KFX_MAX_SWINGS) m_nLow++;
     }

public:
   CKfxStructure(void)
     {
      m_sym=""; m_tf=PERIOD_M15; m_strength=2; m_depth=400;
      m_nHigh=0; m_nLow=0; m_bias=KFX_DIR_NONE;
      m_lastBOS=0; m_lastBOSDir=KFX_DIR_NONE; m_lastWasCHOCH=false;
      m_lastHigh=0; m_prevHigh=0; m_lastLow=0; m_prevLow=0;
      m_lastHighT=0; m_lastLowT=0;
     }

   void Configure(const string sym,const ENUM_TIMEFRAMES tf,
                  const int strength,const int depth)
     { m_sym=sym; m_tf=tf; m_strength=MathMax(1,strength); m_depth=MathMax(60,depth); }

   //--- rebuild the skeleton from scratch; cheap enough per closed bar
   bool Update(void)
     {
      int need=m_depth+m_strength*2+2;
      MqlRates r[];
      ArraySetAsSeries(r,true);
      int got=CopyRates(m_sym,m_tf,0,need,r);
      if(got<m_strength*2+10) return false;

      m_nHigh=0; m_nLow=0;
      int last=got-m_strength-1;

      // walk from oldest to newest so index 0 ends up newest
      for(int i=last;i>=m_strength;i--)
        {
         bool isH=true,isL=true;
         for(int k=1;k<=m_strength;k++)
           {
            if(r[i].high <= r[i+k].high || r[i].high <= r[i-k].high) isH=false;
            if(r[i].low  >= r[i+k].low  || r[i].low  >= r[i-k].low ) isL=false;
            if(!isH && !isL) break;
           }
         if(isH) PushHigh(r[i].time,r[i].high,i);
         if(isL) PushLow (r[i].time,r[i].low ,i);
        }

      m_lastHigh = (m_nHigh>0 ? m_highs[0].price : 0);
      m_prevHigh = (m_nHigh>1 ? m_highs[1].price : 0);
      m_lastLow  = (m_nLow >0 ? m_lows [0].price : 0);
      m_prevLow  = (m_nLow >1 ? m_lows [1].price : 0);
      m_lastHighT= (m_nHigh>0 ? m_highs[0].time  : 0);
      m_lastLowT = (m_nLow >0 ? m_lows [0].time  : 0);

      EvaluateBias(r,got);
      return (m_nHigh>=2 && m_nLow>=2);
     }

private:
   //--- bias from the sequence of highs and lows + the latest break
   void EvaluateBias(MqlRates &r[],const int got)
     {
      if(m_nHigh<2 || m_nLow<2) { m_bias=KFX_DIR_NONE; return; }

      bool hh = (m_highs[0].price>m_highs[1].price);
      bool hl = (m_lows [0].price>m_lows [1].price);
      bool lh = (m_highs[0].price<m_highs[1].price);
      bool ll = (m_lows [0].price<m_lows [1].price);

      ENUM_KFX_DIR structural=KFX_DIR_NONE;
      if(hh && hl)      structural=KFX_DIR_LONG;
      else if(lh && ll) structural=KFX_DIR_SHORT;

      //--- a close beyond the last confirmed swing is a break
      double c=r[1].close;   // last closed bar
      ENUM_KFX_DIR brk=KFX_DIR_NONE;
      if(m_lastHigh>0 && c>m_lastHigh) brk=KFX_DIR_LONG;
      if(m_lastLow >0 && c<m_lastLow ) brk=KFX_DIR_SHORT;

      if(brk!=KFX_DIR_NONE)
        {
         m_lastWasCHOCH = (m_lastBOSDir!=KFX_DIR_NONE && m_lastBOSDir!=brk);
         m_lastBOSDir   = brk;
         m_lastBOS      = r[1].time;
        }

      // the break is the stronger statement; fall back to the swing sequence
      m_bias = (brk!=KFX_DIR_NONE ? brk : structural);
     }

public:
   //--- queries -------------------------------------------------------
   ENUM_KFX_DIR Bias(void)       const { return m_bias; }
   bool     LastWasCHOCH(void)   const { return m_lastWasCHOCH; }
   datetime LastBreakTime(void)  const { return m_lastBOS; }
   ENUM_KFX_DIR LastBreakDir(void) const { return m_lastBOSDir; }

   double   LastHigh(void) const { return m_lastHigh; }
   double   PrevHigh(void) const { return m_prevHigh; }
   double   LastLow (void) const { return m_lastLow;  }
   double   PrevLow (void) const { return m_prevLow;  }
   int      SwingHighCount(void) const { return m_nHigh; }
   int      SwingLowCount (void) const { return m_nLow;  }

   bool SwingHigh(const int i,KfxSwing &out) const
     { if(i<0 || i>=m_nHigh) return false; out=m_highs[i]; return true; }
   bool SwingLow(const int i,KfxSwing &out) const
     { if(i<0 || i>=m_nLow) return false; out=m_lows[i]; return true; }

   //--- nearest untouched liquidity pool above / below a price
   double LiquidityAbove(const double price) const
     {
      double best=0;
      for(int i=0;i<m_nHigh;i++)
         if(m_highs[i].price>price && (best==0 || m_highs[i].price<best))
            best=m_highs[i].price;
      return best;
     }
   double LiquidityBelow(const double price) const
     {
      double best=0;
      for(int i=0;i<m_nLow;i++)
         if(m_lows[i].price<price && (best==0 || m_lows[i].price>best))
            best=m_lows[i].price;
      return best;
     }

   //--- did the last `window` bars take out a prior swing and close back inside?
   //    (stop hunt / liquidity sweep - a strong reversal tell)
   bool SweptHighRecently(const int window) const
     {
      MqlRates r[]; ArraySetAsSeries(r,true);
      if(CopyRates(m_sym,m_tf,0,window+2,r)<window+1) return false;
      for(int i=1;i<=window;i++)
         for(int s=0;s<m_nHigh;s++)
           {
            if(m_highs[s].time>=r[i].time) continue;
            if(r[i].high>m_highs[s].price && r[i].close<m_highs[s].price) return true;
           }
      return false;
     }
   bool SweptLowRecently(const int window) const
     {
      MqlRates r[]; ArraySetAsSeries(r,true);
      if(CopyRates(m_sym,m_tf,0,window+2,r)<window+1) return false;
      for(int i=1;i<=window;i++)
         for(int s=0;s<m_nLow;s++)
           {
            if(m_lows[s].time>=r[i].time) continue;
            if(r[i].low<m_lows[s].price && r[i].close>m_lows[s].price) return true;
           }
      return false;
     }

   string Describe(void) const
     {
      return StringFormat("bias=%s lastBreak=%s%s H=%.*f L=%.*f",
               KfxDirStr(m_bias),KfxDirStr(m_lastBOSDir),
               (m_lastWasCHOCH?"(CHOCH)":"(BOS)"),
               (int)SymbolInfoInteger(m_sym,SYMBOL_DIGITS),m_lastHigh,
               (int)SymbolInfoInteger(m_sym,SYMBOL_DIGITS),m_lastLow);
     }
  };
