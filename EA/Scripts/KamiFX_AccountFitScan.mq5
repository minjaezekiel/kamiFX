//+------------------------------------------------------------------+
//|  KamiFX_AccountFitScan.mq5                                        |
//|  Run this from the Navigator to find out which synthetic indices   |
//|  your account size can actually trade inside a sane risk cap.      |
//|  On a small account the broker's minimum lot, not the strategy,    |
//|  decides what is tradeable.                                        |
//|                                                                    |
//|  Output: Experts log + MQL5/Files/kamifx/account_fit.csv           |
//+------------------------------------------------------------------+
#property copyright "KamiFX"
#property version   "1.00"
#property script_show_inputs

#include <KamiFX/FitScan.mqh>

input double InpEquity        = 20.0;    // Account size to test against
input double InpRiskPct       = 2.0;     // Risk cap per trade (%)
input double InpStopAtrMult   = 1.5;     // Typical stop, in ATR
input ENUM_TIMEFRAMES InpAtrTf= PERIOD_M15;
input int    InpAtrPeriod     = 14;
input bool   InpOnlySynthetic = true;    // Skip forex / metals
input bool   InpWatchlistOnly = false;   // Only Market Watch symbols

void OnStart(void)
  {
   g_kfxLogLevel=KFX_LOG_INFO;
   g_kfxLogTag="FitScan";
   KfxRunFitScan(InpEquity,InpRiskPct,InpStopAtrMult,InpAtrTf,
                 InpAtrPeriod,InpOnlySynthetic,InpWatchlistOnly);
  }
