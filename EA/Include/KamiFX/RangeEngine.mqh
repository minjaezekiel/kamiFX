//+------------------------------------------------------------------+
//|  RangeEngine.mqh - value-area reversion / range breakout           |
//|  Target instruments: Step Index, Range Break 100/200               |
//|                                                                    |
//|  Step Index is close to a pure random walk with a fixed step size  |
//|  and a very tight spread, so there is no directional edge to mine. |
//|  What there IS: distributional structure - price spends most of     |
//|  its time inside the value area and reverts from its edges. That    |
//|  gives a high hit-rate, low-R engine, the mirror image of the       |
//|  spike engine. It is included for smoothness of the equity curve,   |
//|  not for the bulk of the profit, and the regime filter stops it     |
//|  fading a genuine trend.                                           |
//+------------------------------------------------------------------+
#include "Core.mqh"
#include "SymbolProfile.mqh"
#include "VolumeProfile.mqh"
#include "MarketStructure.mqh"

//+------------------------------------------------------------------+
struct KfxRangeParams
  {
   ENUM_TIMEFRAMES   tf;
   int               atrPeriod;
   int               adxPeriod;
   double            adxTrendLevel;     // above this = trending regime
   int               vpBars;
   int               vpBins;
   double            vpValueArea;
   double            edgeAtrPush;       // how far past the VA edge before fading
   double            slAtrMult;
   double            tpPocFraction;     // target = this much of the way to POC
   double            minRR;
   int               rsiPeriod;
   double            rsiLongMax;
   double            rsiShortMin;
   bool              allowBreakout;     // trade continuation in trending regime
   double            breakoutAtr;       // close beyond range edge by N ATR
   double            maxSpreadATR;
   double            maxCostR;         // reject if spread/stopDistance exceeds this
  };

void KfxRangeDefaults(KfxRangeParams &p)
  {
   p.tf=PERIOD_M5; p.atrPeriod=14; p.adxPeriod=14; p.adxTrendLevel=28.0;
   p.vpBars=288; p.vpBins=60; p.vpValueArea=70.0;
   p.edgeAtrPush=0.4; p.slAtrMult=1.4; p.tpPocFraction=0.8; p.minRR=1.0;
   p.rsiPeriod=14; p.rsiLongMax=35.0; p.rsiShortMin=65.0;
   p.allowBreakout=true; p.breakoutAtr=1.0; p.maxSpreadATR=0.3;
  }

//+------------------------------------------------------------------+
class CKfxRangeEngine
  {
private:
   string            m_sym;
   KfxRangeParams    m_p;
   CKfxVolumeProfile m_vp;
   CKfxStructure     m_st;
   int               m_atrH, m_adxH, m_rsiH;
   datetime          m_lastBuild, m_lastSignalBar;
   string            m_note;

   double Buf(const int h,const int buf=0,const int shift=1)
     {
      double a[];
      if(h==INVALID_HANDLE) return 0;
      if(CopyBuffer(h,buf,shift,1,a)<1) return 0;
      return a[0];
     }

public:
   CKfxRangeEngine(void)
     { m_sym=""; m_atrH=INVALID_HANDLE; m_adxH=INVALID_HANDLE; m_rsiH=INVALID_HANDLE;
       m_lastBuild=0; m_lastSignalBar=0; m_note=""; KfxRangeDefaults(m_p); }
   ~CKfxRangeEngine(void)
     {
      if(m_atrH!=INVALID_HANDLE) IndicatorRelease(m_atrH);
      if(m_adxH!=INVALID_HANDLE) IndicatorRelease(m_adxH);
      if(m_rsiH!=INVALID_HANDLE) IndicatorRelease(m_rsiH);
     }

   string Note(void) const { return m_note; }
   CKfxVolumeProfile *Profile(void) { return GetPointer(m_vp); }

   bool Init(const string sym,const KfxRangeParams &p)
     {
      m_sym=sym; m_p=p;
      m_vp.Configure(sym,p.tf,p.vpBars,p.vpBins,p.vpValueArea);
      m_st.Configure(sym,p.tf,2,200);
      m_atrH=iATR(sym,p.tf,p.atrPeriod);
      m_adxH=iADX(sym,p.tf,p.adxPeriod);
      m_rsiH=iRSI(sym,p.tf,p.rsiPeriod,PRICE_CLOSE);
      if(m_atrH==INVALID_HANDLE||m_adxH==INVALID_HANDLE||m_rsiH==INVALID_HANDLE)
        { KFX_ERR("Range: indicator handles failed on "+sym); return false; }
      return true;
     }

   void Rebuild(void)
     {
      datetime bt=(datetime)SeriesInfoInteger(m_sym,m_p.tf,SERIES_LASTBAR_DATE);
      if(bt==m_lastBuild) return;
      m_lastBuild=bt;
      m_vp.Build();
      m_st.Update();
     }

   //+---------------------------------------------------------------+
   bool Evaluate(const KfxSymbolProfile &sp,KfxSignal &sig)
     {
      KfxSignalReset(sig);
      m_note="";
      Rebuild();

      if(!m_vp.Ready()) { m_note="volume profile not ready"; return false; }

      double atr=Buf(m_atrH);
      if(atr<=0) { m_note="no ATR"; return false; }

      double spread=SymbolInfoDouble(m_sym,SYMBOL_ASK)-SymbolInfoDouble(m_sym,SYMBOL_BID);
      if(m_p.maxSpreadATR>0 && spread>atr*m_p.maxSpreadATR)
        { m_note="spread too wide"; return false; }

      datetime lbar=(datetime)SeriesInfoInteger(m_sym,m_p.tf,SERIES_LASTBAR_DATE);
      if(lbar==m_lastSignalBar) { m_note="already evaluated this bar"; return false; }

      MqlRates r[]; ArraySetAsSeries(r,true);
      if(CopyRates(m_sym,m_p.tf,0,5,r)<4) { m_note="no rates"; return false; }

      double adx=Buf(m_adxH,0);
      double rsi=Buf(m_rsiH,0);
      double bid=SymbolInfoDouble(m_sym,SYMBOL_BID);
      double ask=SymbolInfoDouble(m_sym,SYMBOL_ASK);
      double poc=m_vp.POC(), vah=m_vp.VAH(), val=m_vp.VAL();
      bool trending=(adx>=m_p.adxTrendLevel);

      ENUM_KFX_DIR dir=KFX_DIR_NONE;
      double entry=0,sl=0,tp=0;
      string mode="";

      //================= mean reversion (quiet regime) ==============
      if(!trending)
        {
         double push=atr*m_p.edgeAtrPush;

         // price pushed above value and rejected -> fade back to POC
         if(r[1].high>vah+push && r[1].close<vah && rsi>m_p.rsiShortMin)
           {
            dir=KFX_DIR_SHORT; entry=bid; mode="fade VAH";
            sl=MathMax(r[1].high,vah+push)+atr*m_p.slAtrMult;
            tp=entry-(entry-poc)*m_p.tpPocFraction;
           }
         else if(r[1].low<val-push && r[1].close>val && rsi<m_p.rsiLongMax)
           {
            dir=KFX_DIR_LONG; entry=ask; mode="fade VAL";
            sl=MathMin(r[1].low,val-push)-atr*m_p.slAtrMult;
            tp=entry+(poc-entry)*m_p.tpPocFraction;
           }
        }
      //================= breakout continuation (trending) ===========
      else if(m_p.allowBreakout)
        {
         double rh=m_vp.RangeHigh(), rl=m_vp.RangeLow();
         if(r[1].close>rh-atr*0.1 && r[1].close>r[2].close
            && (r[1].close-vah)>atr*m_p.breakoutAtr && m_st.Bias()==KFX_DIR_LONG)
           {
            dir=KFX_DIR_LONG; entry=ask; mode="breakout up";
            sl=MathMin(r[1].low,r[2].low)-atr*m_p.slAtrMult;
            tp=entry+(entry-sl)*2.0;
           }
         else if(r[1].close<rl+atr*0.1 && r[1].close<r[2].close
            && (val-r[1].close)>atr*m_p.breakoutAtr && m_st.Bias()==KFX_DIR_SHORT)
           {
            dir=KFX_DIR_SHORT; entry=bid; mode="breakout down";
            sl=MathMax(r[1].high,r[2].high)+atr*m_p.slAtrMult;
            tp=entry-(sl-entry)*2.0;
           }
        }

      if(dir==KFX_DIR_NONE)
        {
         m_note=StringFormat("no setup | ADX=%.1f (%s) | %s",
                 adx,(trending?"trending":"quiet"),m_vp.Describe());
         return false;
        }

      double stopDist=MathAbs(entry-sl);
      double minStop=(double)sp.stopsLevel*sp.point;
      if(minStop>0 && stopDist<minStop*1.5)
        {
         sl=(dir==KFX_DIR_LONG ? entry-minStop*1.5 : entry+minStop*1.5);
         stopDist=MathAbs(entry-sl);
        }
      if(stopDist<=0) { m_note="degenerate stop"; return false; }

      //--- cost gate: spread as a share of one R (see SmcEngine for why)
      double costR=(stopDist>0 ? spread/stopDist : 1.0);
      if(m_p.maxCostR>0 && costR>m_p.maxCostR)
        {
         m_note=StringFormat("cost %.2f%%R exceeds cap %.2f%%R",
                             costR*100.0,m_p.maxCostR*100.0);
         return false;
        }

      double tpDist=MathAbs(tp-entry);
      double rr=tpDist/stopDist;
      if(rr<m_p.minRR)
        { m_note=StringFormat("%s RR %.2f below %.2f",mode,rr,m_p.minRR); return false; }

      m_lastSignalBar=lbar;

      double q=50.0;
      q+=MathMin(15.0,(rr-m_p.minRR)*10.0);
      if(!trending) q+=MathMin(12.0,(m_p.adxTrendLevel-adx)*0.8);
      else          q+=MathMin(12.0,(adx-m_p.adxTrendLevel)*0.5);
      q=MathMax(0.0,MathMin(100.0,q));

      sig.valid=true;
      sig.dir=dir;
      sig.entry=0;
      sig.sl=NormalizeDouble(sl,sp.digits);
      sig.tp=NormalizeDouble(tp,sp.digits);
      sig.tp1=0;
      sig.quality=q;
      sig.setupBar=lbar;
      sig.reason=StringFormat("RANGE %s | %s | ADX=%.1f RSI=%.0f | RR=%.2f | Q=%.0f",
                              KfxDirStr(dir),mode,adx,rsi,rr,q);
      m_note=sig.reason;
      return true;
     }
  };
