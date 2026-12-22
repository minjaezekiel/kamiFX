//+------------------------------------------------------------------+
//|  Core.mqh  -  KamiFX Synthetics EA : shared types and utilities   |
//+------------------------------------------------------------------+
#property copyright "KamiFX"
#property strict

#define KFX_VERSION "1.0.0"

//--- Symbol family classification -----------------------------------
enum ENUM_KFX_FAMILY
  {
   KFX_FAM_UNKNOWN = 0,
   KFX_FAM_VOLATILITY,     // Volatility 10/25/50/75/100 (+ 1s variants)
   KFX_FAM_BOOM,           // Boom 300/500/1000
   KFX_FAM_CRASH,          // Crash 300/500/1000
   KFX_FAM_FLIP,           // Crash Boom Flip - spike direction alternates
   KFX_FAM_STEP,           // Step Index / Step 200/500
   KFX_FAM_JUMP,           // Jump 10/25/50/75/100
   KFX_FAM_RANGEBREAK,     // Range Break 100/200
   KFX_FAM_FOREX           // anything else (majors, metals)
  };

//--- Which engine drives a symbol ------------------------------------
enum ENUM_KFX_ENGINE
  {
   KFX_ENG_NONE = 0,
   KFX_ENG_SMC,            // structure + order blocks + FVG  (volatility, jump, forex)
   KFX_ENG_SPIKE,          // statistical spike catcher       (boom / crash)
   KFX_ENG_RANGE           // value-area mean reversion       (step, range break)
  };

enum ENUM_KFX_DIR { KFX_DIR_NONE = 0, KFX_DIR_LONG = 1, KFX_DIR_SHORT = -1 };

//--- Risk model ------------------------------------------------------
enum ENUM_KFX_RISKMODE
  {
   KFX_RISK_PERCENT = 0,   // % of equity per trade
   KFX_RISK_MINLOT,        // always minimum lot (for tiny accounts)
   KFX_RISK_FIXEDLOT       // user-fixed lot
  };

//--- A detected trade opportunity ------------------------------------
struct KfxSignal
  {
   bool              valid;
   ENUM_KFX_DIR      dir;
   double            entry;        // intended entry price (0 = market)
   double            sl;
   double            tp;           // final / runner target (0 = trail only)
   double            tp1;          // partial target
   double            quality;      // 0..100 confluence score
   string            reason;       // human readable
   datetime          setupBar;     // bar time the setup was born on
  };

void KfxSignalReset(KfxSignal &s)
  {
   s.valid=false; s.dir=KFX_DIR_NONE; s.entry=0; s.sl=0; s.tp=0; s.tp1=0;
   s.quality=0; s.reason=""; s.setupBar=0;
  }

//--- Swing point -----------------------------------------------------
struct KfxSwing
  {
   datetime          time;
   double            price;
   int               bar;      // shift at detection time
   bool              isHigh;
  };

//--- Order block / FVG zone -----------------------------------------
struct KfxZone
  {
   bool              active;
   ENUM_KFX_DIR      dir;        // direction the zone is expected to push price
   double            top;
   double            bottom;
   datetime          created;
   int               touches;
   bool              hasFVG;     // impulse out of the zone left an imbalance
   bool              sweptLiq;   // zone formed after a liquidity sweep
   double            impulse;    // size of the displacement leg, in ATR units
  };

void KfxZoneReset(KfxZone &z)
  {
   z.active=false; z.dir=KFX_DIR_NONE; z.top=0; z.bottom=0; z.created=0;
   z.touches=0; z.hasFVG=false; z.sweptLiq=false; z.impulse=0;
  }

//+------------------------------------------------------------------+
//| Logging                                                          |
//+------------------------------------------------------------------+
enum ENUM_KFX_LOGLEVEL { KFX_LOG_ERROR=0, KFX_LOG_WARN=1, KFX_LOG_INFO=2, KFX_LOG_DEBUG=3 };

int    g_kfxLogLevel = KFX_LOG_INFO;
string g_kfxLogTag   = "KamiFX";

void KfxLog(const ENUM_KFX_LOGLEVEL lvl,const string msg)
  {
   if(lvl>g_kfxLogLevel) return;
   string p;
   switch(lvl)
     {
      case KFX_LOG_ERROR: p="[ERR ] "; break;
      case KFX_LOG_WARN : p="[WARN] "; break;
      case KFX_LOG_INFO : p="[INFO] "; break;
      default           : p="[DBG ] "; break;
     }
   Print(p,g_kfxLogTag,": ",msg);
  }

#define KFX_ERR(m)  KfxLog(KFX_LOG_ERROR,(m))
#define KFX_WARN(m) KfxLog(KFX_LOG_WARN ,(m))
#define KFX_INFO(m) KfxLog(KFX_LOG_INFO ,(m))
#define KFX_DBG(m)  KfxLog(KFX_LOG_DEBUG,(m))

//+------------------------------------------------------------------+
//| Small helpers                                                    |
//+------------------------------------------------------------------+
double KfxD(const double v,const int digits=2) { return NormalizeDouble(v,digits); }

string KfxDirStr(const ENUM_KFX_DIR d)
  { return (d==KFX_DIR_LONG ? "LONG" : (d==KFX_DIR_SHORT ? "SHORT" : "NONE")); }

//--- JSON-safe string
string KfxJsonEsc(const string s)
  {
   string o=s;
   StringReplace(o,"\\","\\\\");
   StringReplace(o,"\"","\\\"");
   StringReplace(o,"\n"," ");
   StringReplace(o,"\r"," ");
   StringReplace(o,"\t"," ");
   return o;
  }

//--- does haystack contain needle (case insensitive)
bool KfxHas(const string haystack,const string needle)
  {
   string h=haystack; string n=needle;
   StringToUpper(h); StringToUpper(n);
   return (StringFind(h,n)>=0);
  }

//--- percentile of an unsorted double array (p in 0..1)
double KfxPercentile(double &arr[],const double p)
  {
   int n=ArraySize(arr);
   if(n<=0) return 0.0;
   double tmp[]; ArrayResize(tmp,n); ArrayCopy(tmp,arr);
   ArraySort(tmp);
   double idx=p*(n-1);
   int lo=(int)MathFloor(idx), hi=(int)MathCeil(idx);
   if(lo<0) lo=0; if(hi>n-1) hi=n-1;
   if(lo==hi) return tmp[lo];
   double w=idx-lo;
   return tmp[lo]*(1.0-w)+tmp[hi]*w;
  }

double KfxMedian(double &arr[]) { return KfxPercentile(arr,0.5); }

double KfxMean(double &arr[])
  {
   int n=ArraySize(arr); if(n<=0) return 0.0;
   double s=0; for(int i=0;i<n;i++) s+=arr[i];
   return s/n;
  }
