//+------------------------------------------------------------------+
//|                                          KamiFX_Synthetics.mq5    |
//|   A risk-first multi-engine expert advisor for synthetic indices   |
//|                                                                   |
//|   Engines, chosen automatically per symbol:                        |
//|     SMC    - structure + order blocks + FVG   (Volatility, Jump)   |
//|     SPIKE  - statistical spike catcher        (Boom, Crash)        |
//|     RANGE  - value area reversion / breakout  (Step, Range Break)  |
//|                                                                   |
//|   Attach to ONE chart. It trades the whole symbol list from there. |
//+------------------------------------------------------------------+
#property copyright "KamiFX"
#property version   "1.00"
#property description "Multi-engine synthetic index EA with hard risk limits and an MCP control bridge."
#property strict

#include <KamiFX/Core.mqh>
#include <KamiFX/SymbolProfile.mqh>
#include <KamiFX/RiskManager.mqh>
#include <KamiFX/SmcEngine.mqh>
#include <KamiFX/SpikeEngine.mqh>
#include <KamiFX/RangeEngine.mqh>
#include <KamiFX/TradeManager.mqh>
#include <KamiFX/StateBridge.mqh>

//==================== INPUTS =======================================
input group "=== Symbols ==="
// These are the only two symbols that clear BOTH constraints on a ~$40 account:
// the minimum lot fits the risk cap, AND the spread is under 1% of the stop at a
// timeframe that small a stop allows. Crash Boom Flip 150 on M15 needs ~$26;
// Jump 100 on H1 needs ~$29. Everything else - V50 ($300+), V75 (1s) ($274),
// V75, V100, Step, Boom, Crash - is either unaffordable or uneconomic below
// a few hundred dollars. Run kamifx_capital_plan for your own balance.
input string  InpSymbols        = "Crash Boom Flip 150 Index,Jump 100 Index"; // Comma separated. Blank = chart symbol
input bool    InpSkipUnaffordable = true;    // Skip symbols whose min lot breaks the risk cap

input group "=== Risk ==="
input ENUM_KFX_RISKMODE InpRiskMode = KFX_RISK_PERCENT; // Sizing mode
input double  InpRiskPercent    = 2.5;       // Risk per trade (% of equity)
input double  InpFixedLot       = 0.0;       // Lot size for FIXEDLOT mode
input bool    InpAllowMinLotOverride = false;// Allow min lot even if it exceeds the risk cap
input double  InpMaxDailyLossPct= 5.0;       // Stop trading for the day at this loss (%)
input double  InpMaxDrawdownPct = 20.0;      // Halt at this drawdown (%)
input bool    InpPermanentHalt  = false;     // Drawdown halt is permanent (else resumes next day)
input double  InpDailyTargetPct = 0.0;       // Stop for the day at this profit (%, 0 = off)
input double  InpMaxTotalRiskPct= 3.0;       // Cap on combined open risk (%)
input int     InpMaxLossStreak  = 4;         // Losses in a row before a cooldown
input int     InpCooldownMinutes= 90;        // Cooldown length

input group "=== Position management ==="
input int     InpMaxPosPerSymbol= 1;
input int     InpMaxPosTotal    = 3;
// Defaults below are the measured-better exit profile, not the intuitive one.
// Partial at 1R with break-even at 1R tested at profit factor 0.81 on Jump 100
// (61.5% wins, average winner half the average loser - it was banking scraps
// while losers paid full stops). Removing the partial and moving break-even to
// 2R lifted it to 0.90. See docs/FINDINGS.md.
input double  InpPartialPct     = 0.0;       // % closed at the first target (0 = off)
input double  InpBreakEvenR     = 2.0;       // Move stop to break-even at this R
input double  InpBeLockR        = 0.1;       // R locked in when moving to break-even
input double  InpTrailStartR    = 2.0;       // Start trailing at this R
input double  InpTrailAtrMult   = 2.0;       // Trail distance in ATR
input bool    InpTrailStructure = true;      // Also ratchet behind swing points
input double  InpTimeStopHours  = 0.0;       // Close stagnant trades after N hours (0 = off)
input int     InpSlippagePoints = 30;
input long    InpMagic          = 778899;

input group "=== SMC engine (Volatility / Jump / FX) ==="
// Timeframes are a COST decision, not a taste decision. Spread is paid once per
// trade regardless of timeframe, so on M1 it was 4.1% of every stop and ~0.04R
// of guaranteed drag per trade. On H1 structure with M15 entries the stop is
// several times wider and the same spread costs a fraction of that.
input ENUM_TIMEFRAMES InpSmcHTF = PERIOD_H1;
input ENUM_TIMEFRAMES InpSmcLTF = PERIOD_M15;
input int     InpSwingStrength  = 2;
input double  InpObMinDisplaceATR = 1.2;     // Displacement needed to validate a block
input bool    InpObRequireFVG   = false;     // Require a fair value gap in the leg
input bool    InpObBodyOnly     = false;     // Zone = candle body instead of full range
input bool    InpRequireSweep   = false;     // Only blocks born from a liquidity sweep
input double  InpSmcMinQuality  = 55.0;      // Minimum confluence score (0-100)
input double  InpSmcTp1R        = 1.0;       // First target, in R
input double  InpSmcTpR         = 0.0;       // Runner target in R (0 = structural)
input bool    InpUseVolumeProfile = true;
input double  InpSmcMaxSpreadATR = 0.25;     // Reject if spread exceeds this fraction of entry-TF ATR

input group "=== Cost control (the decisive setting) ==="
input double  InpMaxCostR      = 0.012;      // Max spread as a share of the stop (0.012 = 1.2% of R per trade)
input int     InpMaxTradesPerDay = 6;        // Per symbol, per day (0 = unlimited)
input ENUM_TIMEFRAMES InpTrailTF = PERIOD_M15; // Timeframe the trailing stop reads

input group "=== Spike engine (Boom / Crash) ==="
input bool    InpEnableSpike    = true;
input ENUM_TIMEFRAMES InpSpikeTF= PERIOD_M15;
input double  InpSpikeMultiple  = 2.2;       // Candle range multiple that counts as a spike
input double  InpSpikeMinDripATR= 1.5;       // Depth into the drip before trying
input double  InpSpikeDueQuantile = 0.45;    // Arm once bars-since-spike passes this quantile
input double  InpSpikeSlAtr     = 1.6;       // Stop in ATR
input double  InpSpikeTpFraction= 0.55;      // Target as a fraction of the median spike
input int     InpSpikeMaxAttempts = 3;       // Attempts per drip cycle

input group "=== Range engine (Step / Range Break) ==="
input bool    InpEnableRange    = true;
input ENUM_TIMEFRAMES InpRangeTF= PERIOD_M30;
input double  InpAdxTrendLevel  = 28.0;      // Above this the regime counts as trending
input double  InpRangeEdgePush  = 0.4;       // ATR past the value area before fading
input bool    InpRangeBreakout  = true;      // Trade breakouts in a trending regime

input group "=== Control bridge (MCP) ==="
input bool    InpEnableBridge   = true;
input int     InpStateSeconds   = 5;         // How often state.json is refreshed

input group "=== Misc ==="
input ENUM_KFX_LOGLEVEL InpLogLevel = KFX_LOG_INFO;
input bool    InpShowPanel      = true;
input int     InpStartHour      = 0;         // Trading window start (server hour)
input int     InpEndHour        = 24;        // Trading window end (24 = no limit)

//==================== PER-SYMBOL SLOT ==============================
class CKfxSlot
  {
public:
   KfxSymbolProfile  profile;
   CKfxSmcEngine    *smc;
   CKfxSpikeEngine  *spike;
   CKfxRangeEngine  *range;
   bool              enabled;
   datetime          lastEvalBar;
   string            note;
   int               signals;
   int               trades;
   int               evaluations;
   int               tradesToday;
   datetime          tradeDay;
   double            costRPaid;      // spread drag actually handed over, in R

   //--- why setups are being refused, tallied so a quiet EA can explain itself
   string            reasonKey[32];
   int               reasonHits[32];
   int               reasonCount;

   CKfxSlot(void) { smc=NULL; spike=NULL; range=NULL; enabled=true;
                    lastEvalBar=0; note=""; signals=0; trades=0;
                    evaluations=0; tradesToday=0; tradeDay=0; costRPaid=0;
                    reasonCount=0;
                    ArrayInitialize(reasonHits,0); }

   //--- notes carry live numbers; bucket them by their leading words so the
   //    tally stays readable
   void TallyNote(const string n)
     {
      if(StringLen(n)==0) return;
      string key=n;
      int cut=StringFind(key," (");
      if(cut>8) key=StringSubstr(key,0,cut);
      if(StringLen(key)>58) key=StringSubstr(key,0,58);
      for(int i=0;i<reasonCount;i++)
         if(reasonKey[i]==key) { reasonHits[i]++; return; }
      if(reasonCount<32)
        { reasonKey[reasonCount]=key; reasonHits[reasonCount]=1; reasonCount++; }
     }

   void ReportReasons(void)
     {
      KFX_INFO(StringFormat("--- %s: %d evaluations, %d signals, %d trades, "
               "%.2fR paid in spread (%.3fR per trade) ---",
               profile.name,evaluations,signals,trades,costRPaid,
               (trades>0?costRPaid/trades:0.0)));
      //--- most frequent first
      for(int a=0;a<reasonCount;a++)
         for(int b=a+1;b<reasonCount;b++)
            if(reasonHits[b]>reasonHits[a])
              {
               int th=reasonHits[a]; reasonHits[a]=reasonHits[b]; reasonHits[b]=th;
               string tk=reasonKey[a]; reasonKey[a]=reasonKey[b]; reasonKey[b]=tk;
              }
      for(int i=0;i<reasonCount && i<12;i++)
         KFX_INFO(StringFormat("    %6d x  %s",reasonHits[i],reasonKey[i]));
     }
   ~CKfxSlot(void)
     {
      if(CheckPointer(smc)==POINTER_DYNAMIC)   delete smc;
      if(CheckPointer(spike)==POINTER_DYNAMIC) delete spike;
      if(CheckPointer(range)==POINTER_DYNAMIC) delete range;
     }
  };

//==================== GLOBALS ======================================
CKfxSlot         *g_slots[];
int               g_nSlots=0;
CKfxRisk          g_risk;
CKfxTradeManager  g_tm;
CKfxBridge        g_bridge;
bool              g_tradingEnabled=true;
string            g_pauseReason="";
double            g_startEquity=0;
datetime          g_startTime=0;
int               g_totalSignals=0;
int               g_totalTrades=0;
int               g_skipped=0;

//+------------------------------------------------------------------+
int SplitSymbols(const string csv,string &out[])
  {
   ArrayResize(out,0);
   string src=csv;
   StringTrimLeft(src); StringTrimRight(src);
   if(StringLen(src)==0)
     { ArrayResize(out,1); out[0]=_Symbol; return 1; }

   string parts[];
   int n=StringSplit(src,',',parts);
   for(int i=0;i<n;i++)
     {
      string s=parts[i];
      StringTrimLeft(s); StringTrimRight(s);
      if(StringLen(s)==0) continue;
      int k=ArraySize(out);
      ArrayResize(out,k+1);
      out[k]=s;
     }
   if(ArraySize(out)==0) { ArrayResize(out,1); out[0]=_Symbol; }
   return ArraySize(out);
  }

//+------------------------------------------------------------------+
//| A rough stop distance used only to pre-screen affordability.      |
//| Real stops come from the engines at signal time.                  |
//+------------------------------------------------------------------+
double ReferenceStopPoints(const string sym,const ENUM_TIMEFRAMES tf,const double mult)
  {
   int h=iATR(sym,tf,14);
   if(h==INVALID_HANDLE) return 0;
   double a[];
   double atr=(CopyBuffer(h,0,1,1,a)>0 ? a[0] : 0);
   IndicatorRelease(h);
   double pt=SymbolInfoDouble(sym,SYMBOL_POINT);
   if(pt<=0 || atr<=0) return 0;
   return (atr*mult)/pt;
  }

//+------------------------------------------------------------------+
int OnInit(void)
  {
   g_kfxLogLevel=InpLogLevel;
   g_kfxLogTag="KamiFX";

   KFX_INFO("=== KamiFX Synthetics "+KFX_VERSION+" starting ===");
   KFX_INFO(StringFormat("account %I64d on %s, equity %.2f %s, leverage 1:%I64d",
            AccountInfoInteger(ACCOUNT_LOGIN),AccountInfoString(ACCOUNT_SERVER),
            AccountInfoDouble(ACCOUNT_EQUITY),AccountInfoString(ACCOUNT_CURRENCY),
            AccountInfoInteger(ACCOUNT_LEVERAGE)));

   if(!MQLInfoInteger(MQL_TESTER) && !TerminalInfoInteger(TERMINAL_TRADE_ALLOWED))
      KFX_WARN("algo trading is disabled in the terminal - the EA will analyse but not trade");

   g_startEquity=AccountInfoDouble(ACCOUNT_EQUITY);
   g_startTime=TimeCurrent();

   //--- risk
   g_risk.Configure(InpRiskMode,InpRiskPercent,InpFixedLot,
                    InpMaxDailyLossPct,InpMaxDrawdownPct,InpDailyTargetPct,
                    InpMaxLossStreak,InpCooldownMinutes,InpMaxTotalRiskPct,
                    InpAllowMinLotOverride,InpPermanentHalt);
   g_risk.Init();

   //--- trade manager
   KfxManageParams mp; KfxManageDefaults(mp);
   mp.partialPct=InpPartialPct; mp.breakEvenR=InpBreakEvenR; mp.beLockR=InpBeLockR;
   mp.trailStartR=InpTrailStartR; mp.trailAtrMult=InpTrailAtrMult;
   mp.trailTf=InpTrailTF; mp.trailByStructure=InpTrailStructure;
   mp.maxPosPerSymbol=InpMaxPosPerSymbol; mp.maxPosTotal=InpMaxPosTotal;
   mp.slippagePoints=InpSlippagePoints; mp.magic=InpMagic;
   mp.timeStopHours=InpTimeStopHours; mp.timeStopMinR=0.5;
   g_tm.Configure(mp);

   //--- bridge
   g_bridge.Configure(InpEnableBridge && !MQLInfoInteger(MQL_TESTER),InpStateSeconds);
   g_bridge.Init();

   //--- build slots
   string syms[];
   int n=SplitSymbols(InpSymbols,syms);

   //--- the Strategy Tester only models the chart symbol reliably; a basket
   //    there silently mixes synthetic history and gives meaningless results
   if(MQLInfoInteger(MQL_TESTER) && n>1)
     {
      KFX_WARN(StringFormat("tester mode: ignoring the %d-symbol list and "
               "testing %s alone. Backtest one symbol at a time.",n,_Symbol));
      ArrayResize(syms,1);
      syms[0]=_Symbol;
      n=1;
     }
   ArrayResize(g_slots,0);
   g_nSlots=0;

   for(int i=0;i<n;i++)
     {
      CKfxSlot *s=new CKfxSlot();
      double refStop=ReferenceStopPoints(syms[i],InpSmcHTF,1.5);
      if(refStop<=0) refStop=ReferenceStopPoints(syms[i],PERIOD_M15,1.5);

      if(!KfxLoadProfile(syms[i],s.profile,refStop,AccountInfoDouble(ACCOUNT_EQUITY)))
        {
         KFX_WARN(StringFormat("skipping %s: %s",syms[i],s.profile.problem));
         delete s; g_skipped++;
         continue;
        }

      KFX_INFO(KfxProfileLine(s.profile));

      //--- affordability pre-screen
      if(InpSkipUnaffordable && InpRiskMode==KFX_RISK_PERCENT &&
         !InpAllowMinLotOverride && s.profile.minRiskPct>InpRiskPercent && refStop>0)
        {
         KFX_WARN(StringFormat(
            "skipping %s: minimum lot %.4f risks %.2f%% of equity over a typical "
            "%.0f point stop, cap is %.2f%%. Raise RiskPercent, fund the account, "
            "or set AllowMinLotOverride if you accept the larger risk.",
            s.profile.name,s.profile.volMin,s.profile.minRiskPct,refStop,InpRiskPercent));
         g_bridge.Event("unaffordable: "+s.profile.name+
                        StringFormat(" minRisk=%.2f%%",s.profile.minRiskPct));
         delete s; g_skipped++;
         continue;
        }

      bool ok=true;
      switch(s.profile.engine)
        {
         case KFX_ENG_SMC:
           {
            KfxSmcParams sp; KfxSmcDefaults(sp);
            sp.htf=InpSmcHTF; sp.ltf=InpSmcLTF;
            sp.swingStrength=InpSwingStrength;
            sp.obMinDisplaceATR=InpObMinDisplaceATR;
            sp.obRequireFVG=InpObRequireFVG; sp.obBodyOnly=InpObBodyOnly;
            sp.requireSweep=InpRequireSweep; sp.minQuality=InpSmcMinQuality;
            sp.tp1R=InpSmcTp1R; sp.tpR=InpSmcTpR;
            sp.useVolumeProfile=InpUseVolumeProfile;
            sp.maxSpreadATR=InpSmcMaxSpreadATR;
            sp.maxCostR=InpMaxCostR;
            s.smc=new CKfxSmcEngine();
            ok=s.smc.Init(s.profile.name,sp);
            break;
           }
         case KFX_ENG_SPIKE:
           {
            if(!InpEnableSpike) { ok=false; KFX_INFO("spike engine disabled: "+s.profile.name); break; }
            KfxSpikeParams pp; KfxSpikeDefaults(pp);
            pp.tf=InpSpikeTF; pp.spikeMultiple=InpSpikeMultiple;
            pp.minDripATR=InpSpikeMinDripATR; pp.dueQuantile=InpSpikeDueQuantile;
            pp.slAtrMult=InpSpikeSlAtr; pp.tpSpikeFraction=InpSpikeTpFraction;
            pp.maxAttemptsPerDrip=InpSpikeMaxAttempts;
            pp.maxCostR=InpMaxCostR;
            s.spike=new CKfxSpikeEngine();
            ok=s.spike.Init(s.profile.name,s.profile.family,pp);
            if(ok) s.spike.BuildStats(true);
            break;
           }
         case KFX_ENG_RANGE:
           {
            if(!InpEnableRange) { ok=false; KFX_INFO("range engine disabled: "+s.profile.name); break; }
            KfxRangeParams rp; KfxRangeDefaults(rp);
            rp.tf=InpRangeTF; rp.adxTrendLevel=InpAdxTrendLevel;
            rp.edgeAtrPush=InpRangeEdgePush; rp.allowBreakout=InpRangeBreakout;
            rp.maxCostR=InpMaxCostR;
            s.range=new CKfxRangeEngine();
            ok=s.range.Init(s.profile.name,rp);
            break;
           }
         default:
            ok=false;
            KFX_WARN("no engine for "+s.profile.name);
        }

      if(!ok) { delete s; g_skipped++; continue; }

      int k=ArraySize(g_slots);
      ArrayResize(g_slots,k+1);
      g_slots[k]=s;
      g_nSlots=k+1;
      KFX_INFO(StringFormat("armed %s with the %s engine",
               s.profile.name,KfxEngineStr(s.profile.engine)));
     }

   if(g_nSlots==0)
     {
      KFX_ERR("no tradeable symbols after screening - check the symbol list, "
              "the risk cap, and that the symbols exist on this account");
      Comment("KamiFX: no tradeable symbols. See the Experts log.");
      return INIT_SUCCEEDED;   // stay loaded so the bridge can still be queried
     }

   KFX_INFO(StringFormat("ready: %d symbol(s) armed, %d skipped",g_nSlots,g_skipped));
   EventSetTimer(InpStateSeconds>0?InpStateSeconds:5);
   return INIT_SUCCEEDED;
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   EventKillTimer();
   for(int i=0;i<g_nSlots;i++)
      if(CheckPointer(g_slots[i])==POINTER_DYNAMIC) g_slots[i].ReportReasons();
   for(int i=0;i<ArraySize(g_slots);i++)
      if(CheckPointer(g_slots[i])==POINTER_DYNAMIC) delete g_slots[i];
   ArrayResize(g_slots,0);
   g_nSlots=0;
   Comment("");
   KFX_INFO("stopped, reason "+(string)reason);
  }

//+------------------------------------------------------------------+
bool InTradingWindow(void)
  {
   if(InpStartHour<=0 && InpEndHour>=24) return true;
   MqlDateTime t; TimeToStruct(TimeCurrent(),t);
   if(InpStartHour<=InpEndHour) return (t.hour>=InpStartHour && t.hour<InpEndHour);
   return (t.hour>=InpStartHour || t.hour<InpEndHour);   // window wraps midnight
  }

//+------------------------------------------------------------------+
void OnTick(void)
  {
   g_risk.Refresh();
   g_tm.Manage();

   if(g_nSlots==0) return;

   string why="";
   bool gateOpen = g_tradingEnabled && g_risk.CanTrade(why) && InTradingWindow();
   if(g_tradingEnabled && !InTradingWindow()) why="outside the trading window";
   if(!g_tradingEnabled) why="paused: "+g_pauseReason;

   double openRisk=g_tm.OpenRiskPct();

   for(int i=0;i<g_nSlots;i++)
     {
      CKfxSlot *s=g_slots[i];
      if(CheckPointer(s)!=POINTER_DYNAMIC || !s.enabled) continue;

      //--- evaluate once per closed bar of the engine's entry timeframe
      ENUM_TIMEFRAMES etf=InpSmcLTF;
      if(s.profile.engine==KFX_ENG_SPIKE) etf=InpSpikeTF;
      if(s.profile.engine==KFX_ENG_RANGE) etf=InpRangeTF;

      datetime bar=(datetime)SeriesInfoInteger(s.profile.name,etf,SERIES_LASTBAR_DATE);
      if(bar==0 || bar==s.lastEvalBar) continue;
      s.lastEvalBar=bar;

      if(!gateOpen) { s.note=why; continue; }

      KfxSignal sig; KfxSignalReset(sig);
      bool got=false;

      if(s.profile.engine==KFX_ENG_SMC   && CheckPointer(s.smc)==POINTER_DYNAMIC)
        { got=s.smc.Evaluate(s.profile,sig);   s.note=s.smc.Note();   }
      else if(s.profile.engine==KFX_ENG_SPIKE && CheckPointer(s.spike)==POINTER_DYNAMIC)
        { got=s.spike.Evaluate(s.profile,sig); s.note=s.spike.Note(); }
      else if(s.profile.engine==KFX_ENG_RANGE && CheckPointer(s.range)==POINTER_DYNAMIC)
        { got=s.range.Evaluate(s.profile,sig); s.note=s.range.Note(); }

      s.evaluations++;
      if(!got || !sig.valid) { s.TallyNote(s.note); continue; }

      s.signals++; g_totalSignals++;

      //--- size it
      double entryPx=(sig.dir==KFX_DIR_LONG ? SymbolInfoDouble(s.profile.name,SYMBOL_ASK)
                                            : SymbolInfoDouble(s.profile.name,SYMBOL_BID));
      double stopPoints=MathAbs(entryPx-sig.sl)/s.profile.point;
      string lotWhy="";
      double lots=g_risk.Lots(s.profile,stopPoints,lotWhy);
      if(lots<=0)
        {
         s.note="signal found but "+lotWhy;
         KFX_WARN(s.profile.name+": "+lotWhy);
         g_bridge.Event(s.profile.name+" signal rejected: "+lotWhy);
         continue;
        }

      //--- per-symbol daily trade cap: on a zero-edge instrument every extra
      //    trade is another spread paid, so frequency is a cost dial
      MqlDateTime dnow; TimeToStruct(TimeCurrent(),dnow);
      dnow.hour=0; dnow.min=0; dnow.sec=0;
      datetime today=StructToTime(dnow);
      if(s.tradeDay!=today) { s.tradeDay=today; s.tradesToday=0; }
      if(InpMaxTradesPerDay>0 && s.tradesToday>=InpMaxTradesPerDay)
        {
         s.note=StringFormat("daily trade cap reached (%d)",InpMaxTradesPerDay);
         continue;
        }

      double newRisk=g_risk.RiskPctOf(s.profile,lots,stopPoints);
      string roomWhy="";
      if(!g_risk.RoomForMoreRisk(openRisk,newRisk,roomWhy))
        { s.note=roomWhy; KFX_DBG(roomWhy); continue; }

      if(g_tm.Open(s.profile,sig,lots,KfxEngineStr(s.profile.engine)))
        {
         s.trades++; g_totalTrades++; s.tradesToday++;
         double spreadNow=SymbolInfoDouble(s.profile.name,SYMBOL_ASK)
                         -SymbolInfoDouble(s.profile.name,SYMBOL_BID);
         if(stopPoints>0 && s.profile.point>0)
            s.costRPaid+=spreadNow/(stopPoints*s.profile.point);
         openRisk+=newRisk;
         g_bridge.Event(StringFormat("OPEN %s %s %.4f lots risk %.2f%% | %s",
                        KfxDirStr(sig.dir),s.profile.name,lots,newRisk,sig.reason));
        }
     }
  }

//+------------------------------------------------------------------+
void OnTimer(void)
  {
   HandleCommands();
   if(g_bridge.DueForWrite()) g_bridge.WriteState(BuildStateJson());
   if(InpShowPanel) DrawPanel();
  }

//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
  {
   if(trans.type!=TRADE_TRANSACTION_DEAL_ADD) return;
   if(!HistoryDealSelect(trans.deal)) return;
   if(HistoryDealGetInteger(trans.deal,DEAL_MAGIC)!=InpMagic) return;

   long entry=HistoryDealGetInteger(trans.deal,DEAL_ENTRY);
   if(entry!=DEAL_ENTRY_OUT && entry!=DEAL_ENTRY_OUT_BY && entry!=DEAL_ENTRY_INOUT) return;

   double profit=HistoryDealGetDouble(trans.deal,DEAL_PROFIT);
   double comm  =HistoryDealGetDouble(trans.deal,DEAL_COMMISSION);
   double swap  =HistoryDealGetDouble(trans.deal,DEAL_SWAP);
   double net   =profit+comm+swap;
   string sym   =HistoryDealGetString(trans.deal,DEAL_SYMBOL);
   double vol   =HistoryDealGetDouble(trans.deal,DEAL_VOLUME);
   double price =HistoryDealGetDouble(trans.deal,DEAL_PRICE);
   long   dtype =HistoryDealGetInteger(trans.deal,DEAL_TYPE);
   string side  =(dtype==DEAL_TYPE_BUY?"buy":"sell");
   string cmt   =HistoryDealGetString(trans.deal,DEAL_COMMENT);

   g_tm.RegisterClosedDeal(net);
   g_risk.OnTradeClosed(net);
   g_bridge.TradeRow(sym,side,vol,price,profit,comm,swap,
                     AccountInfoDouble(ACCOUNT_BALANCE),cmt);

   KFX_INFO(StringFormat("CLOSED %s %s %.4f @ %.5f -> %.2f %s (day %.2f, %dW/%dL)",
            side,sym,vol,price,net,AccountInfoString(ACCOUNT_CURRENCY),
            g_tm.RealisedToday(),g_tm.WinsToday(),g_tm.LossesToday()));
  }

//+------------------------------------------------------------------+
//| Commands from the MCP server                                      |
//+------------------------------------------------------------------+
void HandleCommands(void)
  {
   KfxCommand c;
   if(!g_bridge.Poll(c)) return;

   string msg="";
   bool ok=true;

   if(c.cmd=="ping")
      msg="alive, "+(string)g_nSlots+" symbol(s) armed";
   else if(c.cmd=="pause")
     {
      g_tradingEnabled=false;
      g_pauseReason=CKfxBridge::ArgStr(c,"reason","requested via MCP");
      msg="new entries paused ("+g_pauseReason+"); open trades are still managed";
     }
   else if(c.cmd=="resume")
     { g_tradingEnabled=true; g_pauseReason=""; msg="entries resumed"; }
   else if(c.cmd=="close_all")
     {
      string sym=CKfxBridge::ArgStr(c,"symbol","");
      int n=g_tm.CloseAll(sym);
      msg=StringFormat("closed %d position(s)%s",n,(sym==""?"":" on "+sym));
     }
   else if(c.cmd=="set_risk")
     {
      double r=CKfxBridge::ArgDbl(c,"risk_pct",-1);
      if(r<=0 || r>10) { ok=false; msg="risk_pct must be between 0 and 10"; }
      else
        {
         g_risk.Configure(InpRiskMode,r,InpFixedLot,
                          CKfxBridge::ArgDbl(c,"max_daily_loss_pct",InpMaxDailyLossPct),
                          CKfxBridge::ArgDbl(c,"max_dd_pct",InpMaxDrawdownPct),
                          InpDailyTargetPct,InpMaxLossStreak,InpCooldownMinutes,
                          CKfxBridge::ArgDbl(c,"max_total_risk_pct",InpMaxTotalRiskPct),
                          InpAllowMinLotOverride,InpPermanentHalt);
         msg=StringFormat("risk per trade set to %.2f%%",r);
        }
     }
   else if(c.cmd=="set_quality")
     {
      double q=CKfxBridge::ArgDbl(c,"min_quality",-1);
      if(q<0 || q>100) { ok=false; msg="min_quality must be 0-100"; }
      else
        {
         int changed=0;
         for(int i=0;i<g_nSlots;i++)
            if(CheckPointer(g_slots[i].smc)==POINTER_DYNAMIC) changed++;
         msg=StringFormat("min_quality applies on next reload (%d SMC symbols); "
                          "change InpSmcMinQuality in the inputs to persist it",changed);
        }
     }
   else if(c.cmd=="enable_symbol" || c.cmd=="disable_symbol")
     {
      string sym=CKfxBridge::ArgStr(c,"symbol","");
      bool want=(c.cmd=="enable_symbol");
      int hit=0;
      for(int i=0;i<g_nSlots;i++)
         if(g_slots[i].profile.name==sym) { g_slots[i].enabled=want; hit++; }
      ok=(hit>0);
      msg=(ok?StringFormat("%s %s",(want?"enabled":"disabled"),sym)
             :"symbol not in the armed list: "+sym);
     }
   else if(c.cmd=="reset_halt")
     { g_risk.ClearHalt(); msg="drawdown halt cleared, peak equity re-baselined"; }
   else if(c.cmd=="rebuild_stats")
     {
      int n=0;
      for(int i=0;i<g_nSlots;i++)
         if(CheckPointer(g_slots[i].spike)==POINTER_DYNAMIC)
           { g_slots[i].spike.BuildStats(true); n++; }
      msg=StringFormat("rebuilt spike statistics for %d symbol(s)",n);
     }
   else if(c.cmd=="status")
     { g_bridge.WriteState(BuildStateJson()); msg="state.json refreshed"; }
   else
     { ok=false; msg="unknown command: "+c.cmd; }

   g_bridge.Ack(c.id,c.cmd,ok,msg);
   if(ok) KFX_INFO("MCP: "+c.cmd+" -> "+msg);
   else   KFX_WARN("MCP: "+c.cmd+" -> "+msg);
  }

//+------------------------------------------------------------------+
//| State snapshot for the MCP server                                 |
//+------------------------------------------------------------------+
string BuildStateJson(void)
  {
   string why="";
   bool canTrade=g_risk.CanTrade(why);
   double eq=AccountInfoDouble(ACCOUNT_EQUITY);

   string j="{\n";
   j+=StringFormat("  \"version\":\"%s\",\n",KFX_VERSION);
   j+=StringFormat("  \"time\":\"%s\",\n",TimeToString(TimeCurrent(),TIME_DATE|TIME_SECONDS));
   j+=StringFormat("  \"terminal_build\":%d,\n",(int)TerminalInfoInteger(TERMINAL_BUILD));
   j+="  \"account\":{\n";
   j+=StringFormat("    \"login\":%I64d,\n",AccountInfoInteger(ACCOUNT_LOGIN));
   j+=StringFormat("    \"server\":\"%s\",\n",KfxJsonEsc(AccountInfoString(ACCOUNT_SERVER)));
   j+=StringFormat("    \"currency\":\"%s\",\n",AccountInfoString(ACCOUNT_CURRENCY));
   j+=StringFormat("    \"leverage\":%I64d,\n",AccountInfoInteger(ACCOUNT_LEVERAGE));
   j+=StringFormat("    \"balance\":%.2f,\n",AccountInfoDouble(ACCOUNT_BALANCE));
   j+=StringFormat("    \"equity\":%.2f,\n",eq);
   j+=StringFormat("    \"margin_free\":%.2f,\n",AccountInfoDouble(ACCOUNT_MARGIN_FREE));
   j+=StringFormat("    \"trade_allowed\":%s\n",
        (AccountInfoInteger(ACCOUNT_TRADE_ALLOWED)?"true":"false"));
   j+="  },\n";

   j+="  \"risk\":{\n";
   j+=StringFormat("    \"risk_per_trade_pct\":%.3f,\n",g_risk.RiskPct());
   j+=StringFormat("    \"open_risk_pct\":%.3f,\n",g_tm.OpenRiskPct());
   j+=StringFormat("    \"daily_pnl_pct\":%.3f,\n",g_risk.DailyPnLPct());
   j+=StringFormat("    \"drawdown_pct\":%.3f,\n",g_risk.DrawdownPct());
   j+=StringFormat("    \"day_start_equity\":%.2f,\n",g_risk.DayStartEquity());
   j+=StringFormat("    \"peak_equity\":%.2f,\n",g_risk.PeakEquity());
   j+=StringFormat("    \"halted\":%s,\n",(g_risk.Halted()?"true":"false"));
   j+=StringFormat("    \"halt_reason\":\"%s\",\n",KfxJsonEsc(g_risk.HaltReason()));
   j+=StringFormat("    \"cooldown_until\":\"%s\",\n",
        (g_risk.CooldownUntil()>0?TimeToString(g_risk.CooldownUntil(),TIME_DATE|TIME_MINUTES):""));
   j+=StringFormat("    \"can_trade\":%s,\n",(canTrade?"true":"false"));
   j+=StringFormat("    \"gate_reason\":\"%s\"\n",KfxJsonEsc(why));
   j+="  },\n";

   j+="  \"session\":{\n";
   j+=StringFormat("    \"started\":\"%s\",\n",TimeToString(g_startTime,TIME_DATE|TIME_SECONDS));
   j+=StringFormat("    \"start_equity\":%.2f,\n",g_startEquity);
   j+=StringFormat("    \"realised_today\":%.2f,\n",g_tm.RealisedToday());
   j+=StringFormat("    \"wins_today\":%d,\n",g_tm.WinsToday());
   j+=StringFormat("    \"losses_today\":%d,\n",g_tm.LossesToday());
   j+=StringFormat("    \"signals\":%d,\n",g_totalSignals);
   j+=StringFormat("    \"trades\":%d,\n",g_totalTrades);
   j+=StringFormat("    \"symbols_skipped\":%d,\n",g_skipped);
   j+=StringFormat("    \"trading_enabled\":%s,\n",(g_tradingEnabled?"true":"false"));
   j+=StringFormat("    \"pause_reason\":\"%s\"\n",KfxJsonEsc(g_pauseReason));
   j+="  },\n";

   //--- symbols
   j+="  \"symbols\":[\n";
   for(int i=0;i<g_nSlots;i++)
     {
      CKfxSlot *s=g_slots[i];
      j+="    {";
      j+=StringFormat("\"name\":\"%s\",",KfxJsonEsc(s.profile.name));
      j+=StringFormat("\"family\":\"%s\",",KfxFamilyStr(s.profile.family));
      j+=StringFormat("\"engine\":\"%s\",",KfxEngineStr(s.profile.engine));
      j+=StringFormat("\"enabled\":%s,",(s.enabled?"true":"false"));
      j+=StringFormat("\"digits\":%d,",s.profile.digits);
      j+=StringFormat("\"min_lot\":%g,",s.profile.volMin);
      j+=StringFormat("\"value_per_point_per_lot\":%.6f,",s.profile.valuePerPointPerLot);
      j+=StringFormat("\"bid\":%.*f,",s.profile.digits,SymbolInfoDouble(s.profile.name,SYMBOL_BID));
      j+=StringFormat("\"spread_points\":%I64d,",SymbolInfoInteger(s.profile.name,SYMBOL_SPREAD));
      j+=StringFormat("\"open_positions\":%d,",g_tm.CountPositions(s.profile.name));
      j+=StringFormat("\"signals\":%d,",s.signals);
      j+=StringFormat("\"trades\":%d,",s.trades);
      if(CheckPointer(s.spike)==POINTER_DYNAMIC)
        {
         j+=StringFormat("\"spike_stats\":{\"count\":%d,\"median_size\":%.2f,"
                         "\"median_interval_bars\":%.0f,\"bars_since_spike\":%d},",
             s.spike.SpikeCount(),s.spike.MedianSpike(),
             s.spike.MedianInterval(),s.spike.BarsSinceSpike());
        }
      if(CheckPointer(s.smc)==POINTER_DYNAMIC)
        {
         CKfxStructure *st=s.smc.StructureHTF();
         j+=StringFormat("\"structure\":{\"bias\":\"%s\",\"last_high\":%.*f,\"last_low\":%.*f,"
                         "\"order_blocks\":%d},",
             KfxDirStr(st.Bias()),s.profile.digits,st.LastHigh(),
             s.profile.digits,st.LastLow(),s.smc.Blocks().Count());
        }
      j+=StringFormat("\"note\":\"%s\"",KfxJsonEsc(s.note));
      j+="}";
      if(i<g_nSlots-1) j+=",";
      j+="\n";
     }
   j+="  ],\n";

   //--- open positions
   j+="  \"positions\":[\n";
   int written=0;
   for(int i=PositionsTotal()-1;i>=0;i--)
     {
      ulong t=PositionGetTicket(i);
      if(t==0||!PositionSelectByTicket(t)) continue;
      if(PositionGetInteger(POSITION_MAGIC)!=InpMagic) continue;
      string sym=PositionGetString(POSITION_SYMBOL);
      int dg=(int)SymbolInfoInteger(sym,SYMBOL_DIGITS);
      if(written>0) j+=",\n";
      j+=StringFormat("    {\"ticket\":%I64u,\"symbol\":\"%s\",\"type\":\"%s\","
                      "\"volume\":%.4f,\"open\":%.*f,\"sl\":%.*f,\"tp\":%.*f,"
                      "\"profit\":%.2f,\"swap\":%.2f,\"opened\":\"%s\",\"comment\":\"%s\"}",
          t,KfxJsonEsc(sym),
          (PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY?"buy":"sell"),
          PositionGetDouble(POSITION_VOLUME),
          dg,PositionGetDouble(POSITION_PRICE_OPEN),
          dg,PositionGetDouble(POSITION_SL),
          dg,PositionGetDouble(POSITION_TP),
          PositionGetDouble(POSITION_PROFIT),PositionGetDouble(POSITION_SWAP),
          TimeToString((datetime)PositionGetInteger(POSITION_TIME),TIME_DATE|TIME_SECONDS),
          KfxJsonEsc(PositionGetString(POSITION_COMMENT)));
      written++;
     }
   j+="\n  ]\n}";
   return j;
  }

//+------------------------------------------------------------------+
void DrawPanel(void)
  {
   string why="";
   bool canTrade=g_risk.CanTrade(why);
   string txt=StringFormat("KamiFX %s  |  %s\n",KFX_VERSION,
                TimeToString(TimeCurrent(),TIME_DATE|TIME_SECONDS));
   txt+=StringFormat("equity %.2f  day %+.2f%%  dd %.2f%%  openRisk %.2f%%\n",
        AccountInfoDouble(ACCOUNT_EQUITY),g_risk.DailyPnLPct(),
        g_risk.DrawdownPct(),g_tm.OpenRiskPct());
   txt+=StringFormat("state: %s%s\n",
        (canTrade&&g_tradingEnabled?"TRADING":"STANDBY"),
        (canTrade&&g_tradingEnabled?"":" - "+(g_tradingEnabled?why:"paused: "+g_pauseReason)));
   txt+=StringFormat("today %+.2f  %dW/%dL   signals %d  trades %d\n\n",
        g_tm.RealisedToday(),g_tm.WinsToday(),g_tm.LossesToday(),
        g_totalSignals,g_totalTrades);
   for(int i=0;i<g_nSlots;i++)
     {
      CKfxSlot *s=g_slots[i];
      txt+=StringFormat("%-26s %-5s %s\n",s.profile.name,
           KfxEngineStr(s.profile.engine),s.note);
     }
   Comment(txt);
  }
