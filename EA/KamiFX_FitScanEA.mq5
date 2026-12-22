//+------------------------------------------------------------------+
//|  KamiFX_FitScanEA.mq5                                             |
//|  The account-fit scan as an EA, so it can be driven unattended     |
//|  from the MCP server instead of needing someone to click a script. |
//|  It places no trades. It scans, writes the CSV, and stops.         |
//|                                                                    |
//|  Timer driven on purpose: a tick-driven scan depends on the chart   |
//|  symbol quoting, and a long scan inside OnTick blocks the whole     |
//|  expert thread so nothing - not even its own log - comes out until  |
//|  it finishes.                                                      |
//+------------------------------------------------------------------+
#property copyright "KamiFX"
#property version   "1.01"
#property description "Reports which synthetic indices a given account size can trade. Places no orders."

#include <KamiFX/FitScan.mqh>

input double InpEquity        = 20.0;    // Account size to test against
input double InpRiskPct       = 2.0;     // Risk cap per trade (%)
input double InpStopAtrMult   = 1.5;     // Typical stop, in ATR
input ENUM_TIMEFRAMES InpAtrTf= PERIOD_M15;
input int    InpAtrPeriod     = 14;
input bool   InpOnlySynthetic = true;    // Skip forex / metals
input bool   InpWatchlistOnly = false;   // Only Market Watch symbols
input int    InpStartDelaySec = 8;       // Let the terminal settle and connect first

bool g_done=false;

//--- a breadcrumb an external launcher can see without parsing logs
void Marker(const string file,const string body)
  {
   FolderCreate("kamifx",0);
   int h=FileOpen("kamifx\\"+file,FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_SHARE_READ);
   if(h==INVALID_HANDLE) { KFX_ERR("cannot write marker "+file); return; }
   FileWriteString(h,body);
   FileClose(h);
  }

int OnInit(void)
  {
   g_kfxLogLevel=KFX_LOG_INFO;
   g_kfxLogTag="FitScan";
   Print("FitScan: OnInit reached, equity=",InpEquity," risk=",InpRiskPct);
   Marker("account_fit.started",
          StringFormat("{\"at\":\"%s\",\"equity\":%.2f,\"risk_pct\":%.2f}\n",
                       TimeToString(TimeCurrent(),TIME_DATE|TIME_SECONDS),
                       InpEquity,InpRiskPct));
   Comment("KamiFX FitScan: starting...");
   EventSetTimer(MathMax(2,InpStartDelaySec));
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason) { EventKillTimer(); Comment(""); }

void OnTimer(void)
  {
   if(g_done) return;
   g_done=true;
   EventKillTimer();

   Comment("KamiFX FitScan: scanning, this takes a few minutes...");
   int n=KfxRunFitScan(InpEquity,InpRiskPct,InpStopAtrMult,InpAtrTf,
                       InpAtrPeriod,InpOnlySynthetic,InpWatchlistOnly);
   Comment(StringFormat("KamiFX FitScan: done, %d symbols fit",n));
   if(!MQLInfoInteger(MQL_TESTER)) ExpertRemove();
  }

void OnTick(void) { }
