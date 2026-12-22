#!/usr/bin/env bash
# Copy the EA sources into the MetaTrader 5 data folder (Wine wrapper on macOS).
set -euo pipefail

PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MT5_ROOT="${MT5_ROOT:-$HOME/Library/Application Support/net.metaquotes.wine.metatrader5/drive_c/Program Files/MetaTrader 5}"
MQL5="$MT5_ROOT/MQL5"

if [[ ! -d "$MQL5" ]]; then
  echo "MQL5 folder not found at: $MQL5" >&2
  echo "Set MT5_ROOT to your terminal's data folder and retry." >&2
  exit 1
fi

mkdir -p "$MQL5/Experts/KamiFX" "$MQL5/Scripts/KamiFX" "$MQL5/Include/KamiFX" "$MQL5/Files/kamifx"

cp -f  "$PROJ/EA/KamiFX_Synthetics.mq5"               "$MQL5/Experts/KamiFX/"
cp -f  "$PROJ/EA/KamiFX_FitScanEA.mq5"                 "$MQL5/Experts/KamiFX/"
cp -f  "$PROJ/EA/Scripts/KamiFX_AccountFitScan.mq5"   "$MQL5/Scripts/KamiFX/"
cp -f  "$PROJ/EA/Scripts/KamiFX_BrokerSpecAudit.mq5"  "$MQL5/Scripts/KamiFX/"
cp -f  "$PROJ/EA/Include/KamiFX/"*.mqh                "$MQL5/Include/KamiFX/"

echo "Deployed to: $MQL5"
echo "  Experts/KamiFX/KamiFX_Synthetics.mq5"
echo "  Scripts/KamiFX/KamiFX_AccountFitScan.mq5"
echo "  Include/KamiFX/*.mqh"
