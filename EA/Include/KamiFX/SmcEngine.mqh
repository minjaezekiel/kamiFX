//+------------------------------------------------------------------+
//|  SmcEngine.mqh - structure + order block + FVG entries            |
//|  Target instruments: Volatility 10..100 (incl. 1s), Jump, forex   |
//+------------------------------------------------------------------+
#include "Core.mqh"
#include "SymbolProfile.mqh"
#include "MarketStructure.mqh"
#include "OrderBlocks.mqh"
#include "VolumeProfile.mqh"

//+------------------------------------------------------------------+
struct KfxSmcParams
  {
   ENUM_TIMEFRAMES   htf;             // bias timeframe
   ENUM_TIMEFRAMES   ltf;             // entry timeframe
   int               swingStrength;
   int               structDepth;
   int               obDepth;
   int               obImpulseBars;
   double            obMinDisplaceATR;
   bool              obBodyOnly;
   bool              obRequireFVG;
   int               atrPeriod;
   double            slAtrBuffer;      // extra stop room, in ATR
   double            tp1R;             // partial target, in R
   double            tpR;              // runner target, in R (0 = structure based)
   double            minQuality;       // 0..100
   bool              requireSweep;     // only take zones born from a liquidity sweep
   bool              useVolumeProfile;
   int               vpBars;
   int               vpBins;
   double            vpValueArea;
   int               rsiPeriod;
   double            rsiLongMax;       // don't buy above this RSI
   double            rsiShortMin;      // don't sell below this RSI
   double            maxSpreadATR;     // reject if spread > this fraction of ATR
   double            maxCostR;         // reject if spread/stopDistance exceeds this
   int               maxTradesPerDay;  // 0 = unlimited
  };

void KfxSmcDefaults(KfxSmcParams &p)
  {
   p.htf=PERIOD_M15; p.ltf=PERIOD_M1;
   p.swingStrength=2; p.structDepth=300;
   p.obDepth=250; p.obImpulseBars=5; p.obMinDisplaceATR=1.2;
   p.obBodyOnly=false; p.obRequireFVG=false;
   p.atrPeriod=14; p.slAtrBuffer=0.35;
   p.tp1R=1.0; p.tpR=0.0;
   p.minQuality=55.0; p.requireSweep=false;
   p.useVolumeProfile=true; p.vpBars=240; p.vpBins=60; p.vpValueArea=70.0;
   p.rsiPeriod=14; p.rsiLongMax=72.0; p.rsiShortMin=28.0;
   p.maxSpreadATR=0.25;
   p.maxCostR=0.010;      // pay at most 1% of the stop in spread
   p.maxTradesPerDay=0;
  }

//+------------------------------------------------------------------+
class CKfxSmcEngine
  {
private:
   string            m_sym;
   KfxSmcParams      m_p;
   CKfxStructure     m_htf;
   CKfxStructure     m_ltf;
   CKfxOrderBlocks   m_ob;
   CKfxVolumeProfile m_vp;
   int               m_atrH, m_atrL, m_rsiH;
   datetime          m_lastBuildBar;
   datetime          m_lastSignalBar;
   string            m_note;
   double            m_lastCostR;

   double Buf(const int h,const int shift=1)
     {
      double a[];
      if(h==INVALID_HANDLE) return 0;
      if(CopyBuffer(h,0,shift,1,a)<1) return 0;
      return a[0];
     }

public:
   CKfxSmcEngine(void)
     { m_sym=""; m_atrH=INVALID_HANDLE; m_atrL=INVALID_HANDLE; m_rsiH=INVALID_HANDLE;
       m_lastBuildBar=0; m_lastSignalBar=0; m_note=""; m_lastCostR=0;
       KfxSmcDefaults(m_p); }
   ~CKfxSmcEngine(void)
     {
      if(m_atrH!=INVALID_HANDLE) IndicatorRelease(m_atrH);
      if(m_atrL!=INVALID_HANDLE) IndicatorRelease(m_atrL);
      if(m_rsiH!=INVALID_HANDLE) IndicatorRelease(m_rsiH);
     }

   string Note(void) const { return m_note; }
   double LastCostR(void) const { return m_lastCostR; }
   double AtrHTF(void) { return Buf(m_atrH); }
   double AtrLTF(void) { return Buf(m_atrL); }
   CKfxStructure *StructureHTF(void) { return GetPointer(m_htf); }
   CKfxVolumeProfile *Profile(void)  { return GetPointer(m_vp); }
   CKfxOrderBlocks *Blocks(void)     { return GetPointer(m_ob); }

   bool Init(const string sym,const KfxSmcParams &p)
     {
      m_sym=sym; m_p=p;
      m_htf.Configure(sym,p.htf,p.swingStrength,p.structDepth);
      m_ltf.Configure(sym,p.ltf,MathMax(1,p.swingStrength-1),200);
      if(!m_ob.Configure(sym,p.htf,p.obDepth,p.obImpulseBars,p.obMinDisplaceATR,
                         p.obBodyOnly,p.obRequireFVG,p.atrPeriod))
        { KFX_ERR("SMC: ATR handle failed on "+sym); return false; }
      m_vp.Configure(sym,p.htf,p.vpBars,p.vpBins,p.vpValueArea);
      m_atrH=iATR(sym,p.htf,p.atrPeriod);
      m_atrL=iATR(sym,p.ltf,p.atrPeriod);
      m_rsiH=iRSI(sym,p.ltf,p.rsiPeriod,PRICE_CLOSE);
      if(m_atrH==INVALID_HANDLE || m_atrL==INVALID_HANDLE || m_rsiH==INVALID_HANDLE)
        { KFX_ERR("SMC: indicator handles failed on "+sym); return false; }
      return true;
     }

   //--- heavy rebuild, once per closed HTF bar
   void Rebuild(void)
     {
      datetime bt=(datetime)SeriesInfoInteger(m_sym,m_p.htf,SERIES_LASTBAR_DATE);
      if(bt==m_lastBuildBar) return;
      m_lastBuildBar=bt;
      m_htf.Update();
      m_ob.Build(m_htf);
      if(m_p.useVolumeProfile) m_vp.Build();
     }

   //+---------------------------------------------------------------+
   //| Evaluate for a new entry. Call on each closed LTF bar.          |
   //+---------------------------------------------------------------+
   bool Evaluate(const KfxSymbolProfile &sp,KfxSignal &sig)
     {
      KfxSignalReset(sig);
      m_note="";

      Rebuild();
      m_ltf.Update();

      double atrH=AtrHTF(), atrL=AtrLTF();
      if(atrH<=0 || atrL<=0) { m_note="no ATR"; return false; }

      //--- spread gate
      double spread=(SymbolInfoDouble(m_sym,SYMBOL_ASK)-SymbolInfoDouble(m_sym,SYMBOL_BID));
      if(m_p.maxSpreadATR>0 && spread>atrL*m_p.maxSpreadATR)
        { m_note=StringFormat("spread %.*f too wide vs ATR %.*f",
                 sp.digits,spread,sp.digits,atrL); return false; }

      ENUM_KFX_DIR bias=m_htf.Bias();
      if(bias==KFX_DIR_NONE) { m_note="no HTF bias"; return false; }

      //--- price trading into an aligned order block?
      double px=(bias==KFX_DIR_LONG ? SymbolInfoDouble(m_sym,SYMBOL_ASK)
                                    : SymbolInfoDouble(m_sym,SYMBOL_BID));
      double tol=atrH*0.15;
      int zi=m_ob.ZoneAtPrice(px,bias,tol);
      if(zi<0) { m_note="price not in an aligned order block"; return false; }

      KfxZone z; m_ob.Zone(zi,z);
      if(m_p.requireSweep && !z.sweptLiq)
        { m_note="zone did not form on a liquidity sweep"; return false; }

      //--- one setup per LTF bar
      datetime lbar=(datetime)SeriesInfoInteger(m_sym,m_p.ltf,SERIES_LASTBAR_DATE);
      if(lbar==m_lastSignalBar) { m_note="already evaluated this bar"; return false; }

      //--- LTF confirmation on the last closed bar
      MqlRates r[]; ArraySetAsSeries(r,true);
      if(CopyRates(m_sym,m_p.ltf,0,5,r)<4) { m_note="no LTF rates"; return false; }

      bool confirm=false; string ctype="";
      double body=MathAbs(r[1].close-r[1].open);
      double rng =MathMax(1e-12,r[1].high-r[1].low);

      if(bias==KFX_DIR_LONG)
        {
         bool engulf = (r[1].close>r[1].open && r[1].close>r[2].high && r[2].close<r[2].open);
         bool reject = ((MathMin(r[1].open,r[1].close)-r[1].low)/rng>0.5 && r[1].close>r[1].open);
         bool shift  = (r[1].close>r[2].high && body/rng>0.55);
         confirm=(engulf||reject||shift);
         ctype=(engulf?"engulfing":(reject?"rejection wick":(shift?"momentum shift":"")));
        }
      else
        {
         bool engulf = (r[1].close<r[1].open && r[1].close<r[2].low && r[2].close>r[2].open);
         bool reject = ((r[1].high-MathMax(r[1].open,r[1].close))/rng>0.5 && r[1].close<r[1].open);
         bool shift  = (r[1].close<r[2].low && body/rng>0.55);
         confirm=(engulf||reject||shift);
         ctype=(engulf?"engulfing":(reject?"rejection wick":(shift?"momentum shift":"")));
        }
      if(!confirm) { m_note="in zone, waiting for LTF confirmation"; return false; }

      //--- momentum guard: do not buy into exhaustion
      double rsi=Buf(m_rsiH);
      if(bias==KFX_DIR_LONG  && rsi>m_p.rsiLongMax)
        { m_note=StringFormat("RSI %.1f too hot to buy",rsi); return false; }
      if(bias==KFX_DIR_SHORT && rsi<m_p.rsiShortMin)
        { m_note=StringFormat("RSI %.1f too cold to sell",rsi); return false; }

      //--- stop beyond the zone
      double buffer=atrH*m_p.slAtrBuffer;
      double entry=px;
      double sl=(bias==KFX_DIR_LONG ? z.bottom-buffer : z.top+buffer);
      double stopDist=MathAbs(entry-sl);
      if(stopDist<=0) { m_note="degenerate stop"; return false; }

      //--- broker minimum stop distance
      double minStop=(double)sp.stopsLevel*sp.point;
      if(minStop>0 && stopDist<minStop*1.5)
        {
         sl=(bias==KFX_DIR_LONG ? entry-minStop*1.5 : entry+minStop*1.5);
         stopDist=MathAbs(entry-sl);
        }

      //--- COST GATE -------------------------------------------------
      //    On a zero-drift instrument the only certainty is what you pay to
      //    get in. spread/stopDistance is the share of one R handed over on
      //    every single trade; multiplied by trade count it IS the expected
      //    loss. Refusing wide-cost trades is the highest-value filter here,
      //    far more than any entry pattern.
      double costR=(stopDist>0 ? spread/stopDist : 1.0);
      if(m_p.maxCostR>0 && costR>m_p.maxCostR)
        {
         m_note=StringFormat("cost %.2f%% of R too high (cap %.2f%%) - "
                             "stop %.*f is too tight for a %.*f spread",
                 costR*100.0,m_p.maxCostR*100.0,
                 sp.digits,stopDist,sp.digits,spread);
         return false;
        }
      m_lastCostR=costR;

      //--- targets
      double tp1=(bias==KFX_DIR_LONG ? entry+stopDist*m_p.tp1R : entry-stopDist*m_p.tp1R);
      double tp=0;
      if(m_p.tpR>0)
         tp=(bias==KFX_DIR_LONG ? entry+stopDist*m_p.tpR : entry-stopDist*m_p.tpR);
      else
        {
         // structural target: the liquidity pool the move is hunting
         double liq=(bias==KFX_DIR_LONG ? m_htf.LiquidityAbove(entry)
                                        : m_htf.LiquidityBelow(entry));
         if(liq>0 && MathAbs(liq-entry)>stopDist*1.5) tp=liq;
         if(tp==0 && m_p.useVolumeProfile && m_vp.Ready())
           {
            double lvn=m_vp.NextLVN(entry,bias);
            if(lvn>0 && MathAbs(lvn-entry)>stopDist*1.5) tp=lvn;
           }
        }

      //--- quality score -------------------------------------------
      double q=35.0;
      q+=MathMin(20.0,z.impulse*8.0);                 // displacement strength
      if(z.hasFVG)   q+=10.0;
      if(z.sweptLiq) q+=12.0;
      if(m_htf.LastBreakDir()==bias) q+=8.0;
      if(m_htf.LastWasCHOCH() && m_htf.LastBreakDir()==bias) q+=5.0;
      if(ctype=="engulfing") q+=6.0; else if(ctype=="momentum shift") q+=4.0;
      if(m_p.useVolumeProfile && m_vp.Ready())
         q+=(m_vp.Confluence(entry,bias)-0.5)*24.0;   // -12 .. +12
      if(tp>0 && MathAbs(tp-entry)/stopDist>=2.0) q+=6.0;
      q=MathMax(0.0,MathMin(100.0,q));

      if(q<m_p.minQuality)
        { m_note=StringFormat("setup quality %.0f below %.0f",q,m_p.minQuality); return false; }

      m_lastSignalBar=lbar;

      sig.valid=true;
      sig.dir=bias;
      sig.entry=0;              // market
      sig.sl=NormalizeDouble(sl,sp.digits);
      sig.tp=(tp>0?NormalizeDouble(tp,sp.digits):0);
      sig.tp1=NormalizeDouble(tp1,sp.digits);
      sig.quality=q;
      sig.setupBar=lbar;
      sig.reason=StringFormat("SMC %s | OB[%s%s%s] disp=%.1fATR | %s | RSI=%.0f | Q=%.0f"
                              " | cost=%.2f%%R",
                   KfxDirStr(bias),
                   (z.hasFVG?"FVG ":""),(z.sweptLiq?"SWEEP ":""),
                   (m_htf.LastWasCHOCH()?"CHOCH":"BOS"),
                   z.impulse,ctype,rsi,q,costR*100.0);
      m_note=sig.reason;
      return true;
     }
  };
