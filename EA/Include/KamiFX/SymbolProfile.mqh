//+------------------------------------------------------------------+
//|  SymbolProfile.mqh - detect what we are trading and what it costs |
//+------------------------------------------------------------------+
#include "Core.mqh"

//+------------------------------------------------------------------+
//| Runtime description of one tradeable symbol                      |
//+------------------------------------------------------------------+
struct KfxSymbolProfile
  {
   string            name;
   bool              ok;
   string            problem;

   ENUM_KFX_FAMILY   family;
   ENUM_KFX_ENGINE   engine;
   int               tag;            // 300/500/1000 for boom-crash, 10..100 for vol/jump
   bool              oneSecond;      // "(1s)" variant -> ~10x faster tick rate

   //--- broker contract specs
   int               digits;
   double            point;
   double            tickSize;
   double            tickValue;      // account currency per tickSize per 1.0 lot
   double            contractSize;
   double            volMin;
   double            volMax;
   double            volStep;
   long              stopsLevel;     // in points
   long              freezeLevel;
   double            marginPerLot;   // initial margin for 1.0 lot

   //--- derived
   double            valuePerPointPerLot;  // account currency per 1 point per 1.0 lot
   double            minRiskMoney;         // $ risked at volMin over a reference stop
   double            minRiskPct;           // same, as % of equity
  };

//+------------------------------------------------------------------+
void KfxProfileReset(KfxSymbolProfile &p)
  {
   p.name=""; p.ok=false; p.problem="";
   p.family=KFX_FAM_UNKNOWN; p.engine=KFX_ENG_NONE; p.tag=0; p.oneSecond=false;
   p.digits=0; p.point=0; p.tickSize=0; p.tickValue=0; p.contractSize=0;
   p.volMin=0; p.volMax=0; p.volStep=0; p.stopsLevel=0; p.freezeLevel=0;
   p.marginPerLot=0; p.valuePerPointPerLot=0; p.minRiskMoney=0; p.minRiskPct=0;
  }

//+------------------------------------------------------------------+
//| Pull the trailing number out of a symbol name, e.g. "Boom 500"    |
//+------------------------------------------------------------------+
int KfxExtractNumber(const string s)
  {
   int best=0, cur=0; bool in=false;
   int n=StringLen(s);
   for(int i=0;i<n;i++)
     {
      ushort c=StringGetCharacter(s,i);
      if(c>='0' && c<='9') { cur=cur*10+(int)(c-'0'); in=true; }
      else { if(in && cur>best) best=cur; cur=0; in=false; }
     }
   if(in && cur>best) best=cur;
   return best;
  }

//+------------------------------------------------------------------+
//| Classify by name. Deriv names look like:                          |
//|  "Volatility 75 Index", "Volatility 75 (1s) Index",               |
//|  "Boom 1000 Index", "Crash 500 Index", "Step Index",              |
//|  "Jump 100 Index", "Range Break 200 Index"                        |
//+------------------------------------------------------------------+
ENUM_KFX_FAMILY KfxClassify(const string sym,int &tag,bool &oneSec)
  {
   tag=0; oneSec=KfxHas(sym,"(1s)") || KfxHas(sym,"1s ");
   ENUM_KFX_FAMILY f=KFX_FAM_UNKNOWN;

   // "Crash Boom Flip" names contain both words and must be caught first:
   // its spike direction alternates, so it cannot be assigned a fixed bias
   if(KfxHas(sym,"BOOM") && KfxHas(sym,"CRASH")) f=KFX_FAM_FLIP;
   else if(KfxHas(sym,"BOOM"))       f=KFX_FAM_BOOM;
   else if(KfxHas(sym,"CRASH"))      f=KFX_FAM_CRASH;
   else if(KfxHas(sym,"RANGE BREAK")) f=KFX_FAM_RANGEBREAK;
   else if(KfxHas(sym,"STEP"))       f=KFX_FAM_STEP;
   else if(KfxHas(sym,"JUMP"))       f=KFX_FAM_JUMP;
   else if(KfxHas(sym,"VOLATILITY")) f=KFX_FAM_VOLATILITY;
   else                              f=KFX_FAM_FOREX;

   if(f!=KFX_FAM_FOREX) tag=KfxExtractNumber(sym);
   // "Volatility 75 (1s)" -> extract would also see the 1; guard it
   if(oneSec && tag==1) tag=KfxExtractNumber(StringSubstr(sym,0,StringFind(sym,"(")));
   return f;
  }

ENUM_KFX_ENGINE KfxEngineFor(const ENUM_KFX_FAMILY f)
  {
   switch(f)
     {
      case KFX_FAM_BOOM:
      case KFX_FAM_CRASH:
      case KFX_FAM_FLIP:        return KFX_ENG_SPIKE;
      case KFX_FAM_STEP:
      case KFX_FAM_RANGEBREAK:  return KFX_ENG_RANGE;
      case KFX_FAM_VOLATILITY:
      case KFX_FAM_JUMP:
      case KFX_FAM_FOREX:       return KFX_ENG_SMC;
      default:                  return KFX_ENG_NONE;
     }
  }

string KfxFamilyStr(const ENUM_KFX_FAMILY f)
  {
   switch(f)
     {
      case KFX_FAM_VOLATILITY: return "VOLATILITY";
      case KFX_FAM_BOOM:       return "BOOM";
      case KFX_FAM_CRASH:      return "CRASH";
      case KFX_FAM_FLIP:       return "FLIP";
      case KFX_FAM_STEP:       return "STEP";
      case KFX_FAM_JUMP:       return "JUMP";
      case KFX_FAM_RANGEBREAK: return "RANGEBREAK";
      case KFX_FAM_FOREX:      return "FOREX";
      default:                 return "UNKNOWN";
     }
  }

string KfxEngineStr(const ENUM_KFX_ENGINE e)
  {
   switch(e)
     {
      case KFX_ENG_SMC:   return "SMC";
      case KFX_ENG_SPIKE: return "SPIKE";
      case KFX_ENG_RANGE: return "RANGE";
      default:            return "NONE";
     }
  }

//+------------------------------------------------------------------+
//| Load broker specs and work out what one point actually costs.     |
//| refStopPoints: the stop distance we expect to use, in points -    |
//| used to decide whether minimum lot already blows the risk cap.    |
//+------------------------------------------------------------------+
bool KfxLoadProfile(const string sym,KfxSymbolProfile &p,
                    const double refStopPoints,const double equity)
  {
   KfxProfileReset(p);
   p.name=sym;

   if(!SymbolSelect(sym,true))
     { p.problem="symbol not available in Market Watch"; return false; }

   p.digits       = (int)SymbolInfoInteger(sym,SYMBOL_DIGITS);
   p.point        = SymbolInfoDouble(sym,SYMBOL_POINT);
   p.tickSize     = SymbolInfoDouble(sym,SYMBOL_TRADE_TICK_SIZE);
   p.tickValue    = SymbolInfoDouble(sym,SYMBOL_TRADE_TICK_VALUE);
   p.contractSize = SymbolInfoDouble(sym,SYMBOL_TRADE_CONTRACT_SIZE);
   p.volMin       = SymbolInfoDouble(sym,SYMBOL_VOLUME_MIN);
   p.volMax       = SymbolInfoDouble(sym,SYMBOL_VOLUME_MAX);
   p.volStep      = SymbolInfoDouble(sym,SYMBOL_VOLUME_STEP);
   p.stopsLevel   = SymbolInfoInteger(sym,SYMBOL_TRADE_STOPS_LEVEL);
   p.freezeLevel  = SymbolInfoInteger(sym,SYMBOL_TRADE_FREEZE_LEVEL);

   if(p.point<=0 || p.tickSize<=0)
     { p.problem="broker returned zero point/tick size"; return false; }

   //--- What one point of movement is worth, per 1.0 lot.
   //
   //    Deriving this from SYMBOL_TRADE_TICK_VALUE / TICK_SIZE is unreliable:
   //    brokers populate those fields inconsistently and on Deriv synthetics it
   //    comes out orders of magnitude wrong, which silently destroys position
   //    sizing. So ask the terminal to price a one-point move directly - that
   //    is the same routine the server uses to settle the trade, so it cannot
   //    disagree with reality.
   p.valuePerPointPerLot=0;
   double refPrice=SymbolInfoDouble(sym,SYMBOL_ASK);
   if(refPrice<=0) refPrice=SymbolInfoDouble(sym,SYMBOL_BID);
   if(refPrice<=0) refPrice=SymbolInfoDouble(sym,SYMBOL_LAST);

   if(refPrice>0)
     {
      double profit=0;
      // price a 1000-point move and scale back down: a single point can round
      // to zero in the account currency on low-digit symbols
      double span=p.point*1000.0;
      if(OrderCalcProfit(ORDER_TYPE_BUY,sym,1.0,refPrice,refPrice+span,profit)
         && profit>0)
         p.valuePerPointPerLot=profit/1000.0;
     }

   //--- fallbacks, in descending order of trustworthiness
   if(p.valuePerPointPerLot<=0 && p.tickValue>0 && p.tickSize>0)
      p.valuePerPointPerLot = p.tickValue*(p.point/p.tickSize);
   if(p.valuePerPointPerLot<=0 && p.contractSize>0)
      p.valuePerPointPerLot = p.contractSize*p.point;

   if(p.valuePerPointPerLot<=0)
     { p.problem="cannot determine what a point is worth"; return false; }

   double marg=0;
   if(OrderCalcMargin(ORDER_TYPE_BUY,sym,p.volMin,
                      SymbolInfoDouble(sym,SYMBOL_ASK),marg) && p.volMin>0)
      p.marginPerLot = marg/p.volMin;

   p.family  = KfxClassify(sym,p.tag,p.oneSecond);
   p.engine  = KfxEngineFor(p.family);

   if(refStopPoints>0)
     {
      p.minRiskMoney = p.volMin*refStopPoints*p.valuePerPointPerLot;
      if(equity>0) p.minRiskPct = 100.0*p.minRiskMoney/equity;
     }

   p.ok=true;
   return true;
  }

//+------------------------------------------------------------------+
//| Pretty one-line description                                      |
//+------------------------------------------------------------------+
string KfxProfileLine(const KfxSymbolProfile &p)
  {
   double legacy=(p.tickSize>0 ? p.tickValue*(p.point/p.tickSize) : 0);
   return StringFormat("%s | %s/%s | digits=%d point=%g minLot=%g step=%g "
                       "contract=%g tickVal=%g tickSize=%g | $/pt/lot=%.8f "
                       "(tickValue method would say %.8f) | stopsLvl=%d "
                       "minRisk=$%.4f (%.2f%%)",
                       p.name,KfxFamilyStr(p.family),KfxEngineStr(p.engine),
                       p.digits,p.point,p.volMin,p.volStep,
                       p.contractSize,p.tickValue,p.tickSize,
                       p.valuePerPointPerLot,legacy,(int)p.stopsLevel,
                       p.minRiskMoney,p.minRiskPct);
  }
